-- Dired actions: everything a key can be bound to. Each action is
-- { desc, run(buf), visual }, registered in display order.

local api, fn, fs = vim.api, vim.fn, vim.fs
local uv = vim.uv or vim.loop
local band = require("bit").band
local unpack = table.unpack or unpack

local u = require("dired.util")
local dfs = require("dired.fs")
local B = require("dired.buffer")
local notify, report, join, resolve, input, L = u.notify, u.report, u.join, u.resolve, u.input, u.L
local copy_rec, move = dfs.copy_rec, dfs.move
local states, draw, render, refresh_all = B.states, B.draw, B.render, B.refresh_all
local cursor_to, goto_name, cur_entry, range, targets, default_dest =
	B.cursor_to, B.goto_name, B.cur_entry, B.range, B.targets, B.default_dest

local M = {}

M.A, M.ORDER = {}, {}
local A, ORDER = M.A, M.ORDER

-- Register an action. `visual` = also mapped in Visual mode (acts on the range).
local function action(name, desc, run, visual)
	A[name] = { desc = desc, run = run, visual = visual }
	ORDER[#ORDER + 1] = name
end

-- Open a file (with `cmd`, default "edit") or a directory (in Dired).
local function open_path(path, is_dir, cmd)
	if is_dir then
		B.open(path)
	else
		vim.cmd((cmd or "edit") .. " " .. fn.fnameescape(path))
	end
end

local function visit(buf, other)
	local e = cur_entry(buf)
	if not e then
		return
	end
	local path = join(states[buf].dir, e.name)
	if other then
		B.other_window()
	end
	open_path(path, e.is_dir)
end

action("find_file", "Visit file or directory", function(buf)
	visit(buf, false)
end)
action("find_file_other_window", "Visit in other window", function(buf)
	visit(buf, true)
end)
action("find_alternate_file", "Visit, replacing this Dired buffer", function(buf)
	local e = cur_entry(buf)
	if e then
		open_path(join(states[buf].dir, e.name), e.is_dir)
		if api.nvim_get_current_buf() ~= buf then
			pcall(api.nvim_buf_delete, buf, { force = true })
		end
	end
end)
action("view_file", "View file (read-only)", function(buf)
	local e = cur_entry(buf)
	if e then
		open_path(join(states[buf].dir, e.name), e.is_dir, "view")
	end
end)
action("display_file", "Show in other window, stay here", function(buf)
	local e = cur_entry(buf)
	if e then
		local win = api.nvim_get_current_win()
		visit(buf, true)
		api.nvim_set_current_win(win)
	end
end)
action("find_marked_files", "Visit marked files ([count]: in the background)", function(buf)
	local st, files = states[buf], {}
	for _, e in ipairs(targets(buf)) do
		if not e.is_dir then
			files[#files + 1] = join(st.dir, e.name)
		end
	end
	for i, path in ipairs(files) do
		if vim.v.count > 0 then
			fn.bufadd(path)
			vim.bo[fn.bufnr(path)].buflisted = true
		else
			open_path(path, false, i == 1 and "edit" or "split")
		end
	end
	notify(("%d file(s) visited"):format(#files))
end, true)
action("up_directory", "Parent directory", function(buf)
	local dir = states[buf].dir
	B.open(fs.dirname(dir), fs.basename(dir))
end)
action("revert", "Re-read directory (shows killed lines)", function(buf)
	states[buf].killed = {}
	render(buf)
end)
action("redisplay", "Re-read files, keep killed lines", render)
action("kill_lines", "Hide lines until revert", function(buf)
	local st = states[buf]
	for _, e in ipairs(targets(buf)) do
		st.killed[e.name], st.marks[e.name] = true, nil
	end
	render(buf)
end, true)
local SORTS = { "name", "time", "size", "extension", "reverse" }
action("sort", "Toggle sort by name/date ([count]: choose)", function(buf)
	local st = states[buf]
	local function done()
		notify("sorted by " .. st.sort .. (st.reverse and " (reversed)" or ""))
		render(buf)
	end
	if vim.v.count == 0 then
		st.sort = st.sort == "name" and "time" or "name"
		return done()
	end
	vim.ui.select(SORTS, { prompt = "Sort by:" }, function(choice)
		if choice == "reverse" then
			st.reverse = not st.reverse
		elseif choice then
			st.sort = choice
		else
			return
		end
		done()
	end)
end)
action("toggle_details", "Show/hide details", function(buf)
	local st = states[buf]
	local e = cur_entry(buf)
	st.details = not st.details
	draw(buf)
	if e then
		goto_name(buf, e.name)
	end
end)
action("toggle_omit", "Show/hide omitted files (omit_files)", function(buf)
	local st = states[buf]
	st.omit = not st.omit
	notify("omit " .. (st.omit and "on" or "off"))
	render(buf)
end)
action("toggle_hidden", "Show/hide dotfiles", function(buf)
	states[buf].hidden = not states[buf].hidden
	render(buf)
end)

action("goto_file", "Go to file", function(buf)
	local st = states[buf]
	input({ prompt = "Goto file: ", default = st.dir .. "/", completion = "file" }, function(p)
		local path = resolve(st.dir, p)
		if fs.dirname(path) == st.dir then
			for i, e in ipairs(st.entries) do
				if e.name == fs.basename(path) then
					return cursor_to(buf, i)
				end
			end
		end
		notify("not listed here: " .. p, L.WARN)
	end)
end)

-- Move [count] entries down (step 1) or up (step -1), onto the file name.
local function move_line(buf, step)
	local n = #states[buf].entries
	local i = fn.line(".") - 1 + step * math.max(vim.v.count, 1)
	cursor_to(buf, math.max(1, math.min(i, n)))
end
action("next_line", "Next line", function(buf)
	move_line(buf, 1)
end)
action("previous_line", "Previous line", function(buf)
	move_line(buf, -1)
end)

local function dirline(buf, step)
	local st = states[buf]
	local i = fn.line(".") - 1 + step
	while st.entries[i] do
		if st.entries[i].is_dir then
			return cursor_to(buf, i)
		end
		i = i + step
	end
end
action("prev_dirline", "Previous directory line", function(buf)
	dirline(buf, -1)
end)
action("next_dirline", "Next directory line", function(buf)
	dirline(buf, 1)
end)

-- marks --------------------------------------------------------------------

local function set_mark(buf, ch)
	local st = states[buf]
	local a, b, visual = range()
	for l = a, b do
		local e = st.entries[l - 1]
		if e then
			st.marks[e.name] = ch
		end
	end
	draw(buf)
	if not visual then
		cursor_to(buf, math.min(b, #st.entries))
	end
end

-- Mark every entry for which pred(entry) is true with `ch`.
local function mark_if(buf, ch, pred)
	local st, n = states[buf], 0
	for _, e in ipairs(st.entries) do
		if pred(e) then
			st.marks[e.name], n = ch, n + 1
		end
	end
	draw(buf)
	notify(("%d file(s) %s"):format(n, ch == "D" and "flagged" or ch and "marked" or "unmarked"))
end

local function mark_regex(buf, ch)
	input({ prompt = (ch == "D" and "Flag" or "Mark") .. " files (regexp): " }, function(re)
		local ok, rx = pcall(vim.regex, re)
		if not ok then
			return notify("bad regexp: " .. re, L.ERROR)
		end
		mark_if(buf, ch, function(e)
			return rx:match_str(e.name) ~= nil
		end)
	end)
end

action("mark", "Mark", function(buf)
	set_mark(buf, "*")
end, true)
action("unmark", "Unmark", function(buf)
	set_mark(buf, nil)
end, true)
action("unmark_backward", "Move up and unmark", function(buf)
	local i = fn.line(".") - 2
	if states[buf].entries[i] then
		states[buf].marks[states[buf].entries[i].name] = nil
		draw(buf)
		cursor_to(buf, i)
	end
end)
action("unmark_all", "Unmark all", function(buf)
	mark_if(buf, nil, function()
		return true
	end)
end)
action("toggle_marks", "Toggle marks", function(buf)
	local st = states[buf]
	for _, e in ipairs(st.entries) do
		local m = st.marks[e.name]
		if m ~= "D" then
			st.marks[e.name] = not m and "*" or nil
		end
	end
	draw(buf)
end)
action("mark_executables", "Mark executables", function(buf)
	mark_if(buf, "*", function(e)
		return e.exec and e.type == "file"
	end)
end)
action("mark_directories", "Mark directories", function(buf)
	mark_if(buf, "*", function(e)
		return e.is_dir
	end)
end)
action("mark_symlinks", "Mark symlinks", function(buf)
	mark_if(buf, "*", function(e)
		return e.type == "link"
	end)
end)
action("mark_regex", "Mark files matching regexp", function(buf)
	mark_regex(buf, "*")
end)
action("flag", "Flag for deletion", function(buf)
	set_mark(buf, "D")
end, true)
action("flag_regex", "Flag files matching regexp", function(buf)
	mark_regex(buf, "D")
end)
action("flag_backups", "Flag backup files (~)", function(buf)
	mark_if(buf, "D", function(e)
		return e.name:sub(-1) == "~"
	end)
end)
action("flag_autosaves", "Flag auto-save files (#...#)", function(buf)
	mark_if(buf, "D", function(e)
		return e.name:match("^#.+#$") ~= nil
	end)
end)

action("change_marks", "Change mark character (*c)", function(buf)
	input({ prompt = "Change mark (SPC = unmarked files): " }, function(old)
		input({ prompt = ("Change %q marks to (SPC = unmark): "):format(old) }, function(new)
			if #old ~= 1 or #new ~= 1 then
				return notify("a mark is one character", L.ERROR)
			end
			local st = states[buf]
			for _, e in ipairs(st.entries) do
				if (st.marks[e.name] or " ") == old then
					st.marks[e.name] = new ~= " " and new or nil
				end
			end
			draw(buf)
		end)
	end)
end)
action("mark_extension", "Mark files by extension", function(buf)
	input({ prompt = "Mark extension(s): " }, function(s)
		local exts = vim.split(s, "%s+", { trimempty = true })
		mark_if(buf, "*", function(e)
			for _, x in ipairs(exts) do
				if vim.endswith(e.name, "." .. x:gsub("^%.", "")) then
					return true
				end
			end
		end)
	end)
end)

-- Move to the [count]th next (step 1) or previous (step -1) marked line,
-- wrapping around.
local function marked_line(buf, step)
	local st = states[buf]
	local n, i = #st.entries, math.max(fn.line(".") - 1, 1)
	if n == 0 then
		return
	end
	for _ = 1, math.max(vim.v.count, 1) do
		local j = i
		repeat
			j = (j - 1 + step) % n + 1
		until st.marks[st.entries[j].name] or j == i
		if not st.marks[st.entries[j].name] then
			return notify("no marked files")
		end
		i = j
	end
	cursor_to(buf, i)
end
action("next_marked", "Next marked file", function(buf)
	marked_line(buf, 1)
end)
action("prev_marked", "Previous marked file", function(buf)
	marked_line(buf, -1)
end)

action("mark_containing", "Mark files containing regexp", function(buf)
	input({ prompt = "Mark files containing (regexp): " }, function(re)
		local ok, rx = pcall(vim.regex, re)
		if not ok then
			return notify("bad regexp: " .. re, L.ERROR)
		end
		local dir = states[buf].dir
		mark_if(buf, "*", function(e)
			local f = not e.is_dir and io.open(join(dir, e.name), "rb")
			if not f then
				return false
			end
			local data = f:read("*a") or ""
			f:close()
			for l in data:gmatch("[^\n]+") do
				local hit_ok, hit = pcall(rx.match_str, rx, l)
				if hit_ok and hit then
					return true
				end
			end
			return false
		end)
	end)
end)
action("flag_garbage", "Flag garbage files (garbage_files)", function(buf)
	local rx = vim.regex(require("dired").config.garbage_files)
	mark_if(buf, "D", function(e)
		return rx:match_str(e.name) ~= nil
	end)
end)
action("clean_directory", "Flag excess numbered backups (file.~N~)", function(buf)
	local c = require("dired").config
	local new, old = c.kept_versions, c.kept_old_versions
	local groups = {}
	for _, e in ipairs(states[buf].entries) do
		local base, n = e.name:match("^(.*)%.~(%d+)~$")
		if base then
			groups[base] = groups[base] or {}
			table.insert(groups[base], { n = tonumber(n), name = e.name })
		end
	end
	local excess = {}
	for _, list in pairs(groups) do
		table.sort(list, function(a, b)
			return a.n < b.n
		end)
		for i = old + 1, #list - new do
			excess[list[i].name] = true
		end
	end
	mark_if(buf, "D", function(e)
		return excess[e.name] or false
	end)
end)

action("undo", "Undo mark changes and killed lines", B.undo)

-- operations ---------------------------------------------------------------

local function delete_entries(buf, list)
	if #list == 0 then
		return
	end
	local st, names = states[buf], {}
	for i = 1, math.min(#list, 8) do
		names[i] = list[i].name
	end
	local more = #list > 8 and ("\n… and %d more"):format(#list - 8) or ""
	local msg = ("Delete %d item(s)?\n%s%s"):format(#list, table.concat(names, "\n"), more)
	if fn.confirm(msg, "&Yes\n&No", 2) ~= 1 then
		return
	end
	local errs = {}
	for _, e in ipairs(list) do
		if fn.delete(join(st.dir, e.name), "rf") ~= 0 then
			errs[#errs + 1] = e.name .. ": could not delete"
		end
		st.marks[e.name] = nil
	end
	refresh_all()
	report(errs)
end

action("execute", "Delete flagged files", function(buf)
	local st, list = states[buf], {}
	for _, e in ipairs(st.entries) do
		if st.marks[e.name] == "D" then
			list[#list + 1] = e
		end
	end
	if #list == 0 then
		return notify("no files flagged for deletion")
	end
	delete_entries(buf, list)
end)
action("delete", "Delete", function(buf)
	delete_entries(buf, targets(buf))
end, true)

-- Apply `op(src, dst)` to `list`; `dest` is a directory or (one file) a path.
local function transfer(buf, list, verb, op)
	if #list == 0 then
		return
	end
	local st = states[buf]
	input({
		prompt = ("%s %d item(s) to: "):format(verb, #list),
		default = default_dest(buf),
		completion = "file",
	}, function(dest)
		dest = resolve(st.dir, dest)
		local into_dir = fn.isdirectory(dest) == 1
		if #list > 1 and not into_dir then
			fn.mkdir(dest, "p")
			into_dir = true
		end
		local errs = {}
		for _, e in ipairs(list) do
			local src = join(st.dir, e.name)
			local dst = into_dir and join(dest, e.name) or dest
			if dst == src or vim.startswith(dst, src .. "/") then
				errs[#errs + 1] = e.name .. ": cannot " .. verb:lower() .. " onto/into itself"
			elseif uv.fs_lstat(dst) then
				errs[#errs + 1] = e.name .. ": target exists, skipped"
			else
				local ok, err = op(src, dst)
				if not ok then
					errs[#errs + 1] = e.name .. ": " .. tostring(err)
				end
			end
			st.marks[e.name] = nil
		end
		refresh_all()
		report(errs)
	end)
end

local OPS = {
	rename = { "Rename", move },
	copy = { "Copy", copy_rec },
	symlink = { "Symlink", uv.fs_symlink },
	hardlink = { "Hardlink", uv.fs_link },
	relsymlink = {
		"Relative symlink",
		function(src, dst)
			return uv.fs_symlink(u.relpath(fs.dirname(dst), src), dst)
		end,
	},
}
for _, name in ipairs({ "rename", "copy", "symlink", "hardlink", "relsymlink" }) do
	local verb, op = unpack(OPS[name])
	action(name, verb .. " (to directory or new name)", function(buf)
		transfer(buf, targets(buf), verb, op)
	end, true)
end

-- %R / %C / %S / %H / %Y: rename/copy/link marked files by Vim regexp
-- substitution.
local function regex_op(buf, name)
	local st, verb, op = states[buf], unpack(OPS[name])
	local list = targets(buf)
	input({ prompt = verb .. " from (regexp): " }, function(re)
		input({ prompt = verb .. " " .. re .. " to: " }, function(rep)
			local errs = {}
			for _, e in ipairs(list) do
				local new = fn.substitute(e.name, re, rep, "")
				if new ~= e.name then
					local dst = resolve(st.dir, new)
					local ok, err = not uv.fs_lstat(dst) and op(join(st.dir, e.name), dst)
					if not ok then
						errs[#errs + 1] = e.name .. ": " .. tostring(err or "target exists")
					end
				end
				st.marks[e.name] = nil
			end
			refresh_all()
			report(errs)
		end)
	end)
end
action("rename_regex", "Rename marked files by regexp", function(buf)
	regex_op(buf, "rename")
end)
action("copy_regex", "Copy marked files by regexp", function(buf)
	regex_op(buf, "copy")
end)
action("symlink_regex", "Symlink marked files by regexp", function(buf)
	regex_op(buf, "symlink")
end)
action("hardlink_regex", "Hardlink marked files by regexp", function(buf)
	regex_op(buf, "hardlink")
end)
action("relsymlink_regex", "Relative symlink marked files by regexp", function(buf)
	regex_op(buf, "relsymlink")
end)

-- %l / %u: rename the targets with `f(name)`.
local function rename_case(buf, f)
	local st, errs = states[buf], {}
	for _, e in ipairs(targets(buf)) do
		local new = f(e.name)
		if new ~= e.name then
			local dst = join(st.dir, new)
			local ok, err = false, "target exists"
			if u.case_insensitive or not uv.fs_lstat(dst) then
				ok, err = move(join(st.dir, e.name), dst)
			end
			if not ok then
				errs[#errs + 1] = e.name .. ": " .. tostring(err)
			end
		end
		st.marks[e.name] = nil
	end
	refresh_all()
	report(errs)
end
action("downcase", "Rename to lower case", function(buf)
	rename_case(buf, string.lower)
end, true)
action("upcase", "Rename to upper case", function(buf)
	rename_case(buf, string.upper)
end, true)

action("mkdir", "Create directory", function(buf)
	local st = states[buf]
	input({ prompt = "Create directory: ", completion = "dir" }, function(name)
		fn.mkdir(resolve(st.dir, name), "p")
		refresh_all()
		goto_name(buf, name:match("^[^/\\]+"))
	end)
end)

action("create_file", "Create empty file", function(buf)
	local st = states[buf]
	input({ prompt = "Create file: ", completion = "file" }, function(name)
		local path = resolve(st.dir, name)
		fn.mkdir(fs.dirname(path), "p")
		local fd, err = uv.fs_open(path, "wx", 420) -- 0644, fail if it exists
		if not fd then
			return notify(tostring(err), L.ERROR)
		end
		uv.fs_close(fd)
		refresh_all()
		goto_name(buf, name:match("^[^/\\]+"))
	end)
end)

local function describe(list)
	return #list == 1 and list[1].name or (#list .. " files")
end

action("chmod", "Change mode (755, u+x,go-w, ...)", function(buf)
	local st, list = states[buf], targets(buf)
	if #list == 0 then
		return
	end
	local hint = #list == 1 and (" (%o)"):format(list[1].mode) or ""
	input({ prompt = ("Change mode of %s%s to: "):format(describe(list), hint) }, function(s)
		local errs = {}
		for _, e in ipairs(list) do
			local path = join(st.dir, e.name)
			local stat = uv.fs_stat(path)
			local mode = stat and u.parse_mode(s, band(stat.mode, 4095), stat.type == "directory")
			local ok, err = false, "invalid mode '" .. s .. "'"
			if mode then
				ok, err = uv.fs_chmod(path, mode)
			end
			if not ok then
				errs[#errs + 1] = e.name .. ": " .. tostring(err)
			end
		end
		refresh_all()
		report(errs)
	end)
end, true)

-- Run argv (with the target paths appended) synchronously; report failures.
local function run_on(buf, list, argv)
	for _, e in ipairs(list) do
		argv[#argv + 1] = join(states[buf].dir, e.name)
	end
	local res = vim.system(argv, { text = true }):wait()
	refresh_all()
	if res.code ~= 0 then
		notify(vim.trim(res.stderr or ""), L.ERROR)
	end
end

action("chown", "Change owner", function(buf)
	local list = targets(buf)
	if #list > 0 then
		input({ prompt = "Change owner of " .. describe(list) .. " to: " }, function(s)
			run_on(buf, list, { "chown", s })
		end)
	end
end, true)
action("chgrp", "Change group", function(buf)
	local list = targets(buf)
	if #list > 0 then
		input({ prompt = "Change group of " .. describe(list) .. " to: " }, function(s)
			run_on(buf, list, { "chgrp", s })
		end)
	end
end, true)
action("touch", "Set modification time to now", function(buf)
	local st, now, errs = states[buf], os.time(), {}
	for _, e in ipairs(targets(buf)) do
		local ok, err = uv.fs_utime(join(st.dir, e.name), now, now)
		if not ok then
			errs[#errs + 1] = e.name .. ": " .. tostring(err)
		end
	end
	refresh_all()
	report(errs)
end, true)

-- search -------------------------------------------------------------------

local function slash(s)
	return (s:gsub("/", "\\/"))
end

-- :vimgrep the Vim regexp `re` in the targets (directories recursively) into
-- the quickfix list. Returns true if anything matched.
local function grep_targets(buf, list, re, flags)
	local st, files = states[buf], {}
	for _, e in ipairs(list) do
		local p = fn.fnameescape(join(st.dir, e.name))
		files[#files + 1] = e.is_dir and (p .. "/**") or p
	end
	if #files == 0 then
		return false
	end
	local ok, err =
		pcall(vim.cmd, ("silent noautocmd vimgrep /%s/%s %s"):format(slash(re), flags, table.concat(files, " ")))
	if not ok then
		notify(tostring(err):match("E%d+:.*") or tostring(err), L.WARN)
	end
	return ok
end

action("find_regexp", "Search marked files (Vim regexp), into quickfix", function(buf)
	local list = targets(buf)
	input({ prompt = "Search marked files (regexp): " }, function(re)
		if grep_targets(buf, list, re, "gj") then
			vim.cmd("copen")
		end
	end)
end, true)

action("find_regexp_and_replace", "Replace in marked files ([count]: without asking)", function(buf)
	local list, all = targets(buf), vim.v.count > 0
	input({ prompt = "Replace in marked files (regexp): " }, function(re)
		input({ prompt = "Replace " .. re .. " with: " }, function(rep)
			if grep_targets(buf, list, re, "j") then
				pcall(
					vim.cmd,
					("%scdo s/%s/%s/%s"):format(all and "silent " or "", slash(re), slash(rep), all and "ge" or "gce")
				)
				vim.cmd("silent cfdo update")
				refresh_all()
			end
		end)
	end)
end, true)

-- compression --------------------------------------------------------------

-- Uncompress / extract commands by suffix, tried in order (like Emacs
-- dired-compress-file-suffixes). `%s` is the file name.
local UNCOMPRESS = {
	{ "%.tar%.gz$", { "tar", "-xzf" } },
	{ "%.tgz$", { "tar", "-xzf" } },
	{ "%.tar%.xz$", { "tar", "-xJf" } },
	{ "%.tar%.bz2$", { "tar", "-xjf" } },
	{ "%.tar%.zst$", { "tar", "--zstd", "-xf" } },
	{ "%.tar$", { "tar", "-xf" } },
	{ "%.zip$", { "unzip", "-o" } },
	{ "%.gz$", { "gunzip" } },
	{ "%.xz$", { "unxz" } },
	{ "%.bz2$", { "bunzip2" } },
	{ "%.zst$", { "zstd", "-d", "--rm" } },
}

-- Archive commands by suffix of the archive name, for compress_to.
local ARCHIVE = {
	{ "%.tar%.gz$", { "tar", "-czf" } },
	{ "%.tgz$", { "tar", "-czf" } },
	{ "%.tar%.xz$", { "tar", "-cJf" } },
	{ "%.tar%.bz2$", { "tar", "-cjf" } },
	{ "%.tar%.zst$", { "tar", "--zstd", "-cf" } },
	{ "%.tar$", { "tar", "-cf" } },
	{ "%.zip$", { "zip", "-r" } },
}

local function by_suffix(tbl, name)
	for _, r in ipairs(tbl) do
		if name:lower():match(r[1]) then
			return vim.deepcopy(r[2])
		end
	end
end

-- Run argv in `dir`; returns an error message or nil.
local function run_in(dir, argv)
	local ok, res = pcall(function()
		return vim.system(argv, { cwd = dir, text = true }):wait()
	end)
	if not ok then
		return tostring(res)
	end
	return res.code ~= 0 and vim.trim(res.stderr or "") or nil
end

action("compress", "Compress / uncompress (gzip, tar.gz for dirs, extract archives)", function(buf)
	local st, list = states[buf], targets(buf)
	if #list == 0 or fn.confirm(("Compress or uncompress %s?"):format(describe(list)), "&Yes\n&No", 2) ~= 1 then
		return
	end
	local errs = {}
	for _, e in ipairs(list) do
		local argv = by_suffix(UNCOMPRESS, e.name)
		if argv then
			argv[#argv + 1] = e.name
		elseif e.is_dir then
			argv = { "tar", "-czf", e.name .. ".tar.gz", e.name }
		else
			argv = { "gzip", e.name }
		end
		local err = run_in(st.dir, argv)
		if err then
			errs[#errs + 1] = e.name .. ": " .. err
		end
		st.marks[e.name] = nil
	end
	refresh_all()
	report(errs)
end, true)

action("compress_to", "Compress files into an archive (.tar.gz, .zip, ...)", function(buf)
	local st, list = states[buf], targets(buf)
	if #list == 0 then
		return
	end
	input({ prompt = ("Compress %s to: "):format(describe(list)), completion = "file" }, function(dest)
		local argv = by_suffix(ARCHIVE, dest)
		if not argv then
			return notify("unknown archive type: " .. dest, L.ERROR)
		end
		local archive = resolve(st.dir, dest)
		if uv.fs_lstat(archive) then
			return notify("target exists: " .. dest, L.ERROR)
		end
		argv[#argv + 1] = archive
		for _, e in ipairs(list) do
			argv[#argv + 1] = e.name
			st.marks[e.name] = nil
		end
		local err = run_in(st.dir, argv)
		refresh_all()
		report(err and { err } or {})
	end)
end, true)

-- Emacs dired-do-shell-command rules: a lone `*` gets all files (one run);
-- else a lone `?` gets each file (one run per file); else each file is appended.
local function shell_cmds(cmd, list)
	local q = {}
	for i, e in ipairs(list) do
		q[i] = fn.shellescape(e.name)
	end
	local padded = " " .. cmd .. " "
	local function sub(ch, val)
		return vim.trim((padded:gsub("(%s)%" .. ch .. "(%s)", function(a, b)
			return a .. val .. b
		end)))
	end
	if padded:find("%s%*%s") then
		return { sub("*", table.concat(q, " ")) }
	end
	local out = {}
	for i, f in ipairs(q) do
		out[i] = padded:find("%s%?%s") and sub("?", f) or (cmd .. " " .. f)
	end
	return out
end

local function shell(buf, async)
	local st, list = states[buf], targets(buf)
	if #list == 0 then
		return
	end
	local prompt = ("%s on %s (* = all, ? = each): "):format(async and "&" or "!", describe(list))
	input({ prompt = prompt, completion = "shellcmd" }, function(cmd)
		for _, line in ipairs(shell_cmds(cmd, list)) do
			local argv = { vim.o.shell }
			vim.list_extend(argv, vim.split(vim.o.shellcmdflag, "%s+", { trimempty = true }))
			argv[#argv + 1] = line
			local function done(res)
				local out = vim.trim((res.stdout or "") .. (res.stderr or ""))
				if out ~= "" then
					notify(out, res.code ~= 0 and L.ERROR or nil)
				end
				refresh_all()
			end
			if async then
				vim.system(argv, { cwd = st.dir, text = true }, vim.schedule_wrap(done))
			else
				done(vim.system(argv, { cwd = st.dir, text = true }):wait())
			end
		end
	end)
end
action("shell", "Shell command on files", function(buf)
	shell(buf, false)
end, true)
action("async_shell", "Async shell command on files", function(buf)
	shell(buf, true)
end, true)

local function diff_files(a, b)
	vim.cmd("tabedit " .. fn.fnameescape(a))
	vim.cmd("vert diffsplit " .. fn.fnameescape(b))
end

action("diff", "Diff file with another", function(buf)
	local st, e = states[buf], cur_entry(buf)
	if not e then
		return
	end
	input({ prompt = "Diff " .. e.name .. " with: ", default = default_dest(buf), completion = "file" }, function(o)
		diff_files(join(st.dir, e.name), resolve(st.dir, o))
	end)
end)
action("backup_diff", "Diff file with its backup (file~)", function(buf)
	local e = cur_entry(buf)
	if not e then
		return
	end
	local path = join(states[buf].dir, e.name)
	local backup = vim.endswith(path, "~") and path:sub(1, -2) or path .. "~"
	if not uv.fs_stat(backup) then
		return notify("no backup: " .. fs.basename(backup), L.WARN)
	end
	diff_files(path, backup)
end)
action("show_file_type", "Show file type", function(buf)
	local e = cur_entry(buf)
	if not e then
		return
	end
	local path = join(states[buf].dir, e.name)
	local ok, res = pcall(function()
		return vim.system({ "file", "-b", path }, { text = true }):wait()
	end)
	if ok and res.code == 0 then
		notify(e.name .. ": " .. vim.trim(res.stdout))
	else -- no `file` command: describe it from the stat
		local kind = e.type == "link" and ("symbolic link to " .. e.target)
			or e.type == "file" and (e.exec and "executable" or "regular file")
			or e.type
		notify(e.name .. ": " .. kind)
	end
end)

action("man", "Show file as a man page", function(buf)
	local e = cur_entry(buf)
	if not e or e.is_dir then
		return
	end
	local path = join(states[buf].dir, e.name)
	local width = tostring(math.min(api.nvim_win_get_width(0), 80))
	local env = { MANPAGER = "cat", MANWIDTH = width, MAN_KEEP_FORMATTING = "" }
	local ok, res = pcall(function()
		return vim.system({ "man", "-l", path }, { env = env, text = true }):wait()
	end)
	if not ok or res.code ~= 0 then
		return notify("man: " .. (ok and vim.trim(res.stderr or "") or tostring(res)), L.ERROR)
	end
	vim.cmd("vnew")
	local out = res.stdout:gsub(".\b", "") -- drop overstrike bold/underline
	api.nvim_buf_set_lines(0, 0, -1, false, vim.split(out, "\n"))
	vim.bo.buftype, vim.bo.bufhidden, vim.bo.modifiable = "nofile", "wipe", false
	vim.bo.filetype = "man"
	pcall(api.nvim_buf_set_name, 0, "man://" .. e.name)
end)
action("open_external", "Open with system app", function(buf)
	local e = cur_entry(buf)
	if e then
		vim.ui.open(join(states[buf].dir, e.name))
	end
end)

action("copy_filename", "Copy file name ([count]: absolute path)", function(buf)
	local e = cur_entry(buf)
	if not e then
		return
	end
	local text = vim.v.count > 0 and join(states[buf].dir, e.name) or e.name
	fn.setreg('"', text)
	pcall(fn.setreg, "+", text)
	notify(text)
end)

action("quit", "Quit", function(buf)
	pcall(api.nvim_buf_delete, buf, { force = true })
end)

action("help", "Show keybinds", function()
	vim.lsp.util.open_floating_preview(
		require("dired").keymap_doc(),
		"",
		{ border = "rounded", focus_id = "dired_help" }
	)
end)

action("wdired", "Edit names/permissions as text (wdired)", function(buf)
	require("dired.wdired").start(buf)
end)

return M
