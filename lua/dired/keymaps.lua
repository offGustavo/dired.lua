-- Key tables of the current config and the keybind listing shown by `?`.

local unpack = table.unpack or unpack

local M = {}

-- Keys shared by both presets: Emacs dired keys that don't clash with Vim.
local common = {
	["<CR>"] = "find_file",
	e = "find_file",
	f = "find_file",
	o = "find_file_other_window",
	a = "find_alternate_file",
	F = "find_marked_files",
	["^"] = "up_directory",
	s = "sort",
	["("] = "toggle_details",
	["<C-x><M-o>"] = "toggle_omit",
	["<"] = "prev_dirline",
	[">"] = "next_dirline",
	m = "mark",
	u = "unmark",
	["<BS>"] = "unmark_backward",
	U = "unmark_all",
	["*!"] = "unmark_all",
	t = "toggle_marks",
	["*t"] = "toggle_marks",
	["**"] = "mark_executables",
	["*/"] = "mark_directories",
	["*@"] = "mark_symlinks",
	["%m"] = "mark_regex",
	["*%"] = "mark_regex",
	["*c"] = "change_marks",
	["*."] = "mark_extension",
	["<M-}>"] = "next_marked",
	["*<C-n>"] = "next_marked",
	["<M-{>"] = "prev_marked",
	["*<C-p>"] = "prev_marked",
	["<C-x>u"] = "undo",
	["<C-_>"] = "undo",
	["<C-/>"] = "undo",
	d = "flag",
	["%d"] = "flag_regex",
	["~"] = "flag_backups",
	["#"] = "flag_autosaves",
	["%g"] = "mark_containing",
	["%&"] = "flag_garbage",
	["."] = "clean_directory",
	x = "execute",
	D = "delete",
	R = "rename",
	C = "copy",
	S = "symlink",
	H = "hardlink",
	["%R"] = "rename_regex",
	["%C"] = "copy_regex",
	Y = "relsymlink",
	["%S"] = "symlink_regex",
	["%H"] = "hardlink_regex",
	["%Y"] = "relsymlink_regex",
	["%l"] = "downcase",
	["%u"] = "upcase",
	["+"] = "mkdir",
	M = "chmod",
	O = "chown",
	T = "touch",
	Z = "compress",
	c = "compress_to",
	["!"] = "shell",
	X = "shell",
	["&"] = "async_shell",
	["="] = "diff",
	["<M-=>"] = "backup_diff",
	A = "find_regexp",
	Q = "find_regexp_and_replace",
	W = "open_external",
	N = "man",
	q = "quit",
	["?"] = "help",
	["<C-x><C-q>"] = "wdired",
}

M.presets = {
	-- Emacs dired keys, including the ones that shadow Vim motions.
	emacs = vim.tbl_extend("error", common, {
		g = "revert",
		w = "copy_filename",
		G = "chgrp",
		n = "next_line",
		["<Space>"] = "next_line",
		p = "previous_line",
		j = "goto_file",
		v = "view_file",
		["<C-o>"] = "display_file",
		y = "show_file_type",
		k = "kill_lines",
		l = "redisplay",
	}),
	-- Keeps Vim motions; the clashing Emacs keys move under `g`.
	evil = vim.tbl_extend("error", common, {
		gr = "revert",
		gw = "copy_filename",
		gG = "chgrp",
		["-"] = "up_directory",
		J = "goto_file",
		go = "view_file",
		gO = "display_file",
		gy = "show_file_type",
		K = "kill_lines",
		gl = "redisplay",
	}),
}

M.wdired = {
	["<C-c><C-c>"] = "commit",
	["<C-x><C-s>"] = "commit",
	["<C-c><C-k>"] = "abort",
	["<C-c><Esc>"] = "abort",
}

-- lhs -> action name for `which` ("keys" | "wdired_keys"): the preset of the
-- current config with the user's keys merged over it.
function M.get(which)
	local c = require("dired").config
	if not c.default_keymaps then
		return c[which]
	end
	local preset = which == "wdired_keys" and M.wdired or M.presets[c.use_evil_keymaps and "evil" or "emacs"]
	return vim.tbl_extend("force", preset, c[which])
end

-- Keybind rows { keys, desc, action } of `which`, aligned into lines.
-- Actions without a key get "(none)". `keys` defaults to M.get(which).
function M.lines(which, keys)
	local actions, order
	if which == "wdired_keys" then
		actions, order = require("dired.wdired").actions, { "commit", "abort" }
	else
		local a = require("dired.actions")
		actions, order = a.A, a.ORDER
	end
	local by = {}
	for lhs, name in pairs(keys or M.get(which)) do
		if name and actions[name] then
			by[name] = by[name] or {}
			table.insert(by[name], lhs)
		end
	end
	local rows, w = {}, { 0, 0 }
	for _, name in ipairs(order) do
		local lhs = by[name] or { "(none)" }
		table.sort(lhs)
		rows[#rows + 1] = { table.concat(lhs, " "), actions[name].desc, name }
	end
	if which == "wdired_keys" then
		rows[#rows + 1] = { ":w", actions.commit.desc, "" }
	end
	for _, r in ipairs(rows) do
		w[1], w[2] = math.max(w[1], #r[1]), math.max(w[2], #r[2])
	end
	local fmt = ("  %%-%ds  %%-%ds  %%s"):format(w[1], w[2])
	return vim.tbl_map(function(r)
		return (fmt:format(unpack(r)):gsub("%s+$", ""))
	end, rows)
end

return M
