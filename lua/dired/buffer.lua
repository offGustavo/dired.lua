-- Dired buffers: per-buffer state, rendering, cursor and selection helpers,
-- keymaps and opening directories.

local api, fn, fs = vim.api, vim.fn, vim.fs
local unpack = table.unpack or unpack

local u = require("dired.util")
local dfs = require("dired.fs")
local notify, L = u.notify, u.L

local M = {}

local function config()
	return require("dired").config
end

M.ns = api.nvim_create_namespace("dired")
-- [bufnr] = { dir, entries, marks, killed, sort, hidden, details, wdired, mapped }
M.states = {}
local states = M.states

-- rendering =================================================================

function M.define_hl()
	for name, target in pairs({
		DiredHeader = "Title",
		DiredDir = "Directory",
		DiredSymlink = "Keyword",
		DiredMeta = "Comment",
		DiredMark = "WarningMsg",
		DiredMarked = "WarningMsg",
		DiredFlagged = "ErrorMsg",
	}) do
		api.nvim_set_hl(0, name, { link = target, default = true })
	end
end

-- Highlights are defined when the first Dired buffer opens, not at startup.
M.define_hl()
api.nvim_create_autocmd("ColorScheme", {
	group = api.nvim_create_augroup("dired_hl", { clear = true }),
	callback = M.define_hl,
})

-- undo of marks and killed lines --------------------------------------------

local function snapshot(st)
	return { marks = vim.deepcopy(st.marks), killed = vim.deepcopy(st.killed) }
end

local function same(a, b)
	for k, v in pairs(a) do
		if b[k] ~= v then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- Push the previous marks/killed lines to the undo history if they changed.
local function record(st)
	local last = st.last
	if last and not st.no_record and not (same(last.marks, st.marks) and same(last.killed, st.killed)) then
		table.insert(st.history, last)
		if #st.history > 100 then
			table.remove(st.history, 1)
		end
	end
	st.last = snapshot(st)
end

-- Restore the marks and killed lines before the last change.
function M.undo(buf)
	local st = states[buf]
	local prev = table.remove(st.history)
	if not prev then
		return notify("no further undo information")
	end
	st.marks, st.killed = prev.marks, prev.killed
	st.no_record = true
	M.render(buf)
	st.no_record = false
end

-- Write the listing of st.entries into the buffer (no disk access).
function M.draw(buf)
	local st = states[buf]
	record(st)
	local lines = { "  " .. st.dir .. ":" }
	local hls = { { 0, 0, #lines[1], "DiredHeader" } }

	local rows, w = {}, { 1, 1, 1 }
	if st.details then
		for i, e in ipairs(st.entries) do
			local r = {
				u.modestr(e),
				u.id_name("user", e.uid),
				u.id_name("group", e.gid),
				e.is_dir and "-" or u.human(e.size),
				os.date("%Y-%m-%d %H:%M", e.mtime),
			}
			for k = 1, 3 do
				w[k] = math.max(w[k], #r[k + 1])
			end
			rows[i] = r
		end
	end
	local fmt = ("%%s %%-%ds %%-%ds %%%ds %%s "):format(w[1], w[2], w[3])

	for i, e in ipairs(st.entries) do
		local mark = st.marks[e.name]
		local prefix = (mark or " ") .. " " .. (st.details and fmt:format(unpack(rows[i])) or "")
		lines[i + 1] = prefix .. e.name .. (e.target and (" -> " .. e.target) or "")
		e.col = #prefix
		if mark then
			hls[#hls + 1] = { i, 0, 1, mark == "D" and "DiredFlagged" or "DiredMark" }
		end
		if st.details then
			hls[#hls + 1] = { i, 2, e.col - 1, "DiredMeta" }
		end
		local name_hl = (mark == "D" and "DiredFlagged")
			or (mark and "DiredMarked")
			or (e.type == "link" and "DiredSymlink")
			or (e.is_dir and "DiredDir")
		if name_hl then
			hls[#hls + 1] = { i, e.col, e.col + #e.name, name_hl }
		end
	end

	local wins = fn.win_findbuf(buf)
	local curs = vim.tbl_map(api.nvim_win_get_cursor, wins)
	local bo = vim.bo[buf]
	local ul = bo.undolevels
	bo.modifiable, bo.undolevels = true, -1 -- the listing is not undoable
	api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	bo.modifiable, bo.undolevels, bo.modified = st.wdired, ul, false
	for k, win in ipairs(wins) do
		pcall(api.nvim_win_set_cursor, win, { math.min(curs[k][1], #lines), curs[k][2] })
	end

	api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
	for _, h in ipairs(hls) do
		api.nvim_buf_set_extmark(buf, M.ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
	end
end

-- The window showing `buf` that cursor moves act on: the current one when it
-- shows `buf` (|bufwinid()| would give the first one), or -1.
function M.win(buf)
	local cur = api.nvim_get_current_win()
	return api.nvim_win_get_buf(cur) == buf and cur or fn.bufwinid(buf)
end

-- Move the cursor of `win` (default: |dired-buffer.win()|) to entry `i`, on
-- its name.
function M.cursor_to(buf, i, win)
	win = win or M.win(buf)
	local e = states[buf].entries[i]
	if win ~= -1 and e then
		api.nvim_win_set_cursor(win, { i + 1, e.col })
	end
end

function M.goto_name(buf, name)
	for i, e in ipairs(states[buf].entries) do
		if e.name == name then
			return M.cursor_to(buf, i)
		end
	end
end

-- Re-read the directory and redraw, keeping the cursor on the same file.
function M.render(buf)
	local st = states[buf]
	if not st then
		return
	end
	st.group_dirs = config().group_dirs
	local entries, err = dfs.read_dir(st)
	if not entries then
		notify("cannot read " .. st.dir .. ": " .. tostring(err), L.ERROR)
		entries = {}
	end
	-- lines hidden with kill_lines stay hidden until revert
	local omit = st.omit and vim.regex(config().omit_files)
	entries = vim.tbl_filter(function(e)
		return not st.killed[e.name] and not (omit and omit:match_str(e.name))
	end, entries)
	-- every window showing the buffer keeps its own file under the cursor
	local keep = {}
	for _, win in ipairs(fn.win_findbuf(buf)) do
		local e = st.entries[api.nvim_win_get_cursor(win)[1] - 1]
		keep[win] = e and e.name
	end

	st.entries = entries
	local index = {}
	for i, e in ipairs(entries) do
		index[e.name] = i
	end
	for n in pairs(st.marks) do
		if not index[n] then
			st.marks[n] = nil
		end
	end
	M.draw(buf)
	for win, name in pairs(keep) do
		if index[name] then
			M.cursor_to(buf, index[name], win)
		end
	end
end

function M.refresh_all()
	for b in pairs(states) do
		if api.nvim_buf_is_valid(b) then
			M.render(b)
		end
	end
end

-- selection helpers =========================================================

function M.cur_entry(buf)
	return states[buf].entries[fn.line(".") - 1]
end

-- Line range of the current command: the visual selection, or the cursor line.
function M.range()
	local mode = fn.mode()
	if mode == "v" or mode == "V" or mode == "\22" then
		local a, b = fn.line("v"), fn.line(".")
		vim.cmd("normal! \27")
		return math.min(a, b), math.max(a, b), true
	end
	local l = fn.line(".")
	return l, l, false
end

-- '*'-marked entries if any, otherwise the entries in range().
function M.targets(buf)
	local st, list = states[buf], {}
	for _, e in ipairs(st.entries) do
		if st.marks[e.name] == "*" then
			list[#list + 1] = e
		end
	end
	if #list == 0 then
		local a, b = M.range()
		for l = a, b do
			list[#list + 1] = st.entries[l - 1]
		end
	end
	return list
end

-- Like dired-dwim-target: the directory of another visible Dired window.
function M.default_dest(buf)
	for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
		local b = api.nvim_win_get_buf(w)
		if b ~= buf and states[b] then
			return states[b].dir .. "/"
		end
	end
	return states[buf].dir .. "/"
end

-- keymaps ===================================================================

function M.map(buf, modes, lhs, desc, rhs)
	vim.keymap.set(modes, lhs, rhs, { buffer = buf, silent = true, nowait = #lhs == 1, desc = "Dired: " .. desc })
	table.insert(states[buf].mapped, { modes, lhs })
end

function M.unmap_all(buf)
	for _, m in ipairs(states[buf].mapped) do
		pcall(vim.keymap.del, m[1], m[2], { buffer = buf })
	end
	states[buf].mapped = {}
end

-- Map the Dired keys (`keys` in the config) in `buf`.
function M.map_normal(buf)
	local A = require("dired.actions").A
	for lhs, name in pairs(require("dired.keymaps").get("keys")) do
		local a = name and A[name]
		if a then
			M.map(buf, a.visual and { "n", "x" } or "n", lhs, a.desc, function()
				a.run(buf)
			end)
		elseif name then
			notify(("unknown action %q for key %s"):format(name, lhs), L.WARN)
		end
	end
end

-- Re-apply the keymaps of every Dired buffer (after the config changed).
function M.remap_all()
	for b, st in pairs(states) do
		if api.nvim_buf_is_valid(b) and not st.wdired then
			M.unmap_all(b)
			M.map_normal(b)
		end
	end
end

-- buffers ===================================================================

-- A buffer that already has `dir` as its name and can become the listing:
-- the empty one `:edit dir` makes.
local function dir_buffer(dir)
	for _, b in ipairs(api.nvim_list_bufs()) do
		if not states[b] and fs.normalize(api.nvim_buf_get_name(b)) == dir then
			local empty = api.nvim_buf_line_count(b) == 1 and api.nvim_buf_get_lines(b, 0, 1, false)[1] == ""
			if vim.bo[b].buftype == "" and not vim.bo[b].modified and empty then
				return b
			end
			return nil, true
		end
	end
end

-- Like the builtin nvim.dir, the buffer is named after the directory (so `%`,
-- CTRL-G and the statusline show it) and its |:bcd| is the directory.
local function new_buffer(dir)
	local buf, taken = dir_buffer(dir)
	if not buf then
		buf = api.nvim_create_buf(true, false)
		-- a modified buffer already holds the name: fall back to a URI
		api.nvim_buf_set_name(buf, taken and "dired://" .. dir or dir)
	else
		-- `:edit .` names it `.`: show the full path, like a new buffer
		api.nvim_buf_set_name(buf, dir)
	end
	local c = config()
	states[buf] = {
		dir = dir,
		entries = {},
		marks = {},
		killed = {},
		history = {}, -- undo of marks and killed lines
		mapped = {},
		sort = c.sort,
		hidden = c.show_hidden,
		details = c.details,
		omit = c.omit,
		wdired = false,
	}
	local bo = vim.bo[buf]
	bo.buftype = "acwrite"
	bo.swapfile = false
	bo.bufhidden = "hide"
	bo.filetype = "dired"
	bo.modifiable = false
	bo.buflisted = true
	api.nvim_buf_call(buf, function()
		pcall(api.nvim_cmd, { cmd = "bcd", args = { dir }, magic = { file = false, bar = false } }, {})
	end)
	M.map_normal(buf)

	local g = api.nvim_create_augroup("dired_buf_" .. buf, { clear = true })
	api.nvim_create_autocmd("BufEnter", {
		group = g,
		buffer = buf,
		callback = function()
			if not states[buf].wdired then
				M.render(buf) -- auto-revert when re-entering
			end
			vim.opt_local.cursorline = true
			vim.opt_local.wrap = false
			vim.opt_local.foldenable = false
		end,
	})
	api.nvim_create_autocmd("BufReadCmd", { -- :edit re-reads the listing
		group = g,
		buffer = buf,
		callback = function()
			if not states[buf].wdired then
				M.render(buf)
			end
		end,
	})
	api.nvim_create_autocmd("BufWriteCmd", {
		group = g,
		buffer = buf,
		callback = function()
			if states[buf].wdired then
				require("dired.wdired").commit(buf)
			else
				notify("not in wdired mode")
			end
		end,
	})
	api.nvim_create_autocmd("BufWipeout", {
		group = g,
		buffer = buf,
		callback = function()
			states[buf] = nil
			pcall(api.nvim_del_augroup_by_id, g)
		end,
	})
	return buf
end

-- See |dired.open()|.
function M.open(dir, name)
	dir = fs.normalize(fn.fnamemodify(fn.expand(dir or "."), ":p"))
	if fn.isdirectory(dir) == 0 then
		return notify("not a directory: " .. dir, L.ERROR)
	end
	local existing
	for b, st in pairs(states) do
		if st.dir == dir then
			existing = b
		end
	end
	local buf = existing or new_buffer(dir)
	if api.nvim_get_current_buf() == buf then
		M.render(buf)
	else
		api.nvim_set_current_buf(buf) -- BufEnter renders
	end
	if name then
		M.goto_name(buf, name)
	elseif existing ~= buf then
		M.cursor_to(buf, 1)
	end
end

-- Go to the next window, splitting first if there is only one.
function M.other_window()
	vim.cmd(#api.nvim_tabpage_list_wins(0) == 1 and "vsplit" or "wincmd w")
end

-- See |dired.jump()|. `other`: open it in the other window.
function M.jump(other)
	local st = states[api.nvim_get_current_buf()]
	local file = api.nvim_buf_get_name(0)
	local dir, name
	if st then
		dir, name = fs.dirname(st.dir), fs.basename(st.dir)
	elseif file == "" then
		dir = fn.getcwd()
	else
		dir, name = fs.dirname(file), fs.basename(file)
	end
	if other then
		M.other_window()
	end
	M.open(dir, name)
end

return M
