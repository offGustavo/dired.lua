-- wdired: edit the buffer as text, then apply the changed names,
-- permissions and symlink targets to the disk.

local api, fn, fs = vim.api, vim.fn, vim.fs
local uv = vim.uv or vim.loop

local u = require("dired.util")
local dfs = require("dired.fs")
local B = require("dired.buffer")
local notify, report, join, resolve, L = u.notify, u.report, u.join, u.resolve, u.L
local case_insensitive = u.case_insensitive
local move, retarget = dfs.move, dfs.retarget
local states, render, refresh_all, cur_entry = B.states, B.render, B.refresh_all, B.cur_entry
local map, unmap_all, map_normal = B.map, B.unmap_all, B.map_normal

local M = {}

-- wdired actions, bound through `wdired_keys`
M.actions = {}

function M.stop(buf)
	states[buf].wdired = false
	unmap_all(buf)
	map_normal(buf)
	render(buf)
end

-- Split one listing line into permissions (nil without details) and name.
local DATE = "%d%d%d%d%-%d%d%-%d%d %d%d:%d%d"
local function parse_line(st, line)
	local rest = line:match("^. (.*)$")
	if rest and st.details then
		return rest:match("^(%S+)%s+%S+%s+%S+%s+%S+%s+" .. DATE .. " (.*)$")
	end
	return nil, rest
end

function M.commit(buf)
	local st = states[buf]
	local lines = api.nvim_buf_get_lines(buf, 1, -1, false)
	if #lines ~= #st.entries then
		return notify(("line count changed (%d → %d); fix it or abort"):format(#st.entries, #lines), L.ERROR)
	end

	local chmods, relinks, renames, sources = {}, {}, {}, {}
	for i, e in ipairs(st.entries) do
		local lnum = i + 1
		local perms, name = parse_line(st, lines[i])
		if not name then
			return notify(("line %d: cannot parse"):format(lnum), L.ERROR)
		end
		local target
		if e.target then
			name, target = name:match("^(.-) %-> (.*)$")
			if not name then
				return notify(("line %d: symlink must keep ' -> target'"):format(lnum), L.ERROR)
			end
		end
		if name == "" then
			return notify(("line %d: empty file name"):format(lnum), L.ERROR)
		end
		local from = join(st.dir, e.name)
		if perms and e.type ~= "link" then
			local mode = u.parse_perms(perms)
			if not mode then
				return notify(("line %d: invalid permissions '%s'"):format(lnum, perms), L.ERROR)
			end
			if mode ~= e.mode then
				chmods[#chmods + 1] = { path = from, mode = mode }
			end
		end
		if target and target ~= e.target then
			relinks[#relinks + 1] = { path = from, target = target }
		end
		if name ~= e.name then
			renames[#renames + 1] = { from = from, to = resolve(st.dir, name) }
			sources[from] = true
		end
	end
	if #chmods + #relinks + #renames == 0 then
		M.stop(buf)
		return notify("no changes")
	end

	-- validate renames before touching the disk
	local seen = {}
	for _, p in ipairs(renames) do
		if seen[p.to] then
			return notify("duplicate target: " .. p.to, L.ERROR)
		end
		seen[p.to] = true
		local same = case_insensitive and p.to:lower() == p.from:lower()
		if uv.fs_lstat(p.to) and not sources[p.to] and not same then
			return notify("target exists: " .. p.to, L.ERROR)
		end
	end

	local errs = {}
	local function try(what, ok, err)
		if not ok then
			errs[#errs + 1] = fs.basename(what) .. ": " .. tostring(err)
		end
		return ok
	end
	for _, c in ipairs(chmods) do
		try(c.path, uv.fs_chmod(c.path, c.mode))
	end
	for _, r in ipairs(relinks) do
		if try(r.path, uv.fs_unlink(r.path)) then
			try(r.path, uv.fs_symlink(r.target, r.path))
		end
	end
	-- renames, phase 1: move everything aside so swaps and cycles (a<->b) work
	for i, p in ipairs(renames) do
		p.tmp = ("%s.dired-tmp-%d-%d"):format(p.from, uv.os_getpid(), i)
		local ok, err = uv.fs_rename(p.from, p.tmp)
		if not ok then
			for j = 1, i - 1 do
				uv.fs_rename(renames[j].tmp, renames[j].from)
			end
			errs[#errs + 1] = "rename failed (rolled back): " .. tostring(err)
			renames = {}
			break
		end
	end
	-- phase 2: to the final names (creating parent dirs if the name had a "/")
	for _, p in ipairs(renames) do
		local ok, err = move(p.tmp, p.to)
		if ok then
			retarget(p.from, p.to)
		else
			uv.fs_rename(p.tmp, p.from)
			try(p.from, false, err)
		end
	end

	st.marks = {}
	M.stop(buf)
	refresh_all()
	report(errs)
end

M.actions.commit = { desc = "Apply changes", run = M.commit }
M.actions.abort = { desc = "Discard changes", run = M.stop }

-- Make the buffer editable and switch to the wdired keys.
function M.start(buf)
	local st = states[buf]
	if st.wdired then
		return
	end
	st.wdired = true
	unmap_all(buf)
	vim.bo[buf].modifiable = true
	for lhs, name in pairs(require("dired.keymaps").get("wdired_keys")) do
		local w = name and M.actions[name]
		if w then
			map(buf, "n", lhs, w.desc, function()
				w.run(buf)
			end)
		end
	end
	local e = cur_entry(buf)
	if e then
		api.nvim_win_set_cursor(0, { fn.line("."), e.col })
	end
	notify("wdired: edit names/permissions/link targets, :w or <C-c><C-c> applies, <C-c><C-k> aborts")
end

return M
