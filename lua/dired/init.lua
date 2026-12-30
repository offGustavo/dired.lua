--- *dired.txt*  Emacs Dired (with wdired) for Neovim
--- *dired.lua* *dired*
---
--- Pure Lua, no dependencies, Neovim >= 0.10.
---
--- Every line of a Dired buffer is plain text, laid out like `ls -l` in Emacs:
--- >text
---     /home/me/project:
---   * drwxr-xr-x me users    - 2026-12-19 10:00 lua
---   D -rw-r--r-- me users 1.2K 2026-12-19 10:00 old.txt
---     lrwxrwxrwx me users    5 2026-12-19 10:00 link -> a.txt
--- <
--- The first column is the mark: `*` marked, `D` flagged for deletion.
--- Directory buffers are named `dired:///path/to/dir/` and re-read every time
--- they are entered.
---
--- # Setup ~
--- No setup is needed: `plugin/dired.lua` calls |dired.setup()|. Options
--- (see |dired.config|) go in `vim.g.dired`, set before plugins load, or in
--- `require("dired").setup()`:
--- >lua
---   vim.g.dired = { sort = "time" }
---   -- or
---   require("dired").setup({ sort = "time" })
---   vim.keymap.set("n", "<C-x><C-j>", "<Cmd>DiredJump<CR>")
--- <
--- Set `vim.g.loaded_dired_plugin = true` to disable the plugin.
---
--- With `hijack_netrw` (the default) |dired.setup()| stops netrw and the
--- builtin `nvim.dir` listing, so `:edit some/dir` and `nvim some/dir` open
--- Dired.
---
--- # Commands ~
---
--- *:Dired*  [dir]  Open Dired on [dir] (default: current directory).
--- *:DiredJump*     Open the directory of the current file with the cursor
---                  on it (Emacs `dired-jump`).
---
--- # Contents ~
---
---@toc

--- Default keybinds follow Emacs dired. Keys that would shadow core Vim
--- motions (`h j k l w b n p v g G <Space> <C-o>`) are left to Vim: Emacs `g`
--- (revert) is `gr` and Emacs `w` (copy file name) is `gw`.
---
--- File operations (rename, copy, delete, chmod, shell, ...) act on the
--- `*`-marked files if there are any, else on the file under the cursor, or
--- on the Visual selection.
---
--- Every key is configurable through `keys` in |dired.config|, using the
--- action names of the last column. Actions without a default key show
--- `(none)`.
---
---@eval return require("dired")._help_section("keys")
---@tag dired-keybinds
---@toc_entry Keybinds

--- `C-x C-q` makes the whole buffer editable. When the changes are committed:
---
--- - a changed name renames the file; a name with `/` moves it, creating the
---   missing directories. Swaps and cycles (`a` <-> `b`) work.
--- - a changed permission string (`-rw-r--r--` -> `-rwxr-xr-x`, including
---   `s`, `S`, `t` and `T`) runs chmod.
--- - a changed symlink target (the text after ` -> `) relinks the symlink.
---
--- Everything is validated before the disk is touched. The number of lines
--- must not change, and the mark, owner, group, size and date columns are
--- ignored.
---
--- Keys, configurable through `wdired_keys` in |dired.config|:
---
---@eval return require("dired")._help_section("wdired_keys")
---@tag dired-wdired
---@toc_entry wdired

--- All groups are linked by default, so colorschemes can override them.
---
--- - `DiredHeader`  directory line (`Title`)
--- - `DiredDir`     directory names (`Directory`)
--- - `DiredSymlink` symlink names (`Keyword`)
--- - `DiredMeta`    permissions, owner, group, size and date (`Comment`)
--- - `DiredMark`    the mark column (`WarningMsg`)
--- - `DiredMarked`  names of `*`-marked files (`WarningMsg`)
--- - `DiredFlagged` mark and name of `D`-flagged files (`ErrorMsg`)
---@tag dired-highlights
---@toc_entry Highlight groups

local api, fn = vim.api, vim.fn

local M = {}

---@signature dired.config
---@text
--- Options, merged into these defaults by |dired.setup()|.
---
--- `keys` and `wdired_keys` map a {lhs} to an action name from
--- |dired-keybinds| and |dired-wdired|. Set a {lhs} to `false` to disable it.
--- Example: >lua
---   require("dired").setup({
---     keys = {
---       gr = false,          -- disable a default
---       g = "revert",        -- remap
---       N = "create_file",   -- bind an action without a default key
---       gh = "toggle_hidden",
---     },
---     wdired_keys = { ZZ = "commit", ZQ = "abort" },
---   })
--- <
--- Default values:
---@eval return (MiniDoc.afterlines_to_code(MiniDoc.current.eval_section):gsub("\t", "  "))
---@tag dired.config
---@toc_entry Options
--minidoc_replace_start {
local defaults = {
	--minidoc_replace_end
	show_hidden = true, -- list dotfiles
	group_dirs = true, -- directories first
	sort = "name", -- "name" | "time"
	details = true, -- show permissions/owner/group/size/date
	hijack_netrw = true, -- open directories in Dired, not netrw / nvim.dir
	-- lhs -> action name, see |dired-keybinds|
	keys = {
		["<CR>"] = "find_file",
		e = "find_file",
		f = "find_file",
		o = "find_file_other_window",
		["^"] = "up_directory",
		gr = "revert", -- Emacs: g
		s = "sort",
		["("] = "toggle_details",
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
		d = "flag",
		["%d"] = "flag_regex",
		["~"] = "flag_backups",
		["#"] = "flag_autosaves",
		x = "execute",
		D = "delete",
		R = "rename",
		C = "copy",
		S = "symlink",
		H = "hardlink",
		["%R"] = "rename_regex",
		["%C"] = "copy_regex",
		["+"] = "mkdir",
		M = "chmod",
		O = "chown",
		T = "touch",
		["!"] = "shell",
		X = "shell",
		["&"] = "async_shell",
		["="] = "diff",
		W = "open_external",
		gw = "copy_filename", -- Emacs: w
		q = "quit",
		["?"] = "help",
		["<C-x><C-q>"] = "wdired",
	},
	wdired_keys = {
		["<C-c><C-c>"] = "commit",
		["<C-x><C-s>"] = "commit",
		["<C-c><C-k>"] = "abort",
		["<C-c><Esc>"] = "abort",
	},
}
--minidoc_afterlines_end

---@signature dired.gen_default_config()
---@text
--- A fresh copy of the default |dired.config|, safe to modify.
---
---@return table
---@tag dired.gen_default_config()
function M.gen_default_config()
	return vim.deepcopy(defaults)
end

-- The current config, see |dired.config|.
---@private
M.config = M.gen_default_config()

-- The last {opts} given to setup(), kept when setup() is called again without
-- them (plugin/dired.lua calls it after the user's init.lua).
local user_opts

---@signature dired.setup(opts)
---@text
--- Set up Dired: build |dired.config| from the defaults, `vim.g.dired` and
--- {opts} (later ones win), create |:Dired| and |:DiredJump|, define
--- |dired-highlights| and hijack directory buffers.
---
--- Safe to call again: {opts} replaces the previous ones, without {opts} the
--- previous ones are kept, and open Dired buffers get the new keys.
---
---@param opts table|nil Options, see |dired.config|.
---@tag dired.setup()
---@toc_entry Lua API
function M.setup(opts)
	user_opts = opts or user_opts
	M.config = vim.tbl_deep_extend("force", M.gen_default_config(), vim.g.dired or {}, user_opts or {})
	if package.loaded["dired.buffer"] then
		require("dired.buffer").remap_all()
	end
	local g = api.nvim_create_augroup("dired", { clear = true })

	local define_hl = require("dired.buffer").define_hl
	define_hl()
	api.nvim_create_autocmd("ColorScheme", { group = g, callback = define_hl })

	api.nvim_create_user_command("Dired", function(o)
		M.open(o.args ~= "" and o.args or nil)
	end, { nargs = "?", complete = "dir", desc = "Open Dired" })
	api.nvim_create_user_command("DiredJump", M.jump, { desc = "Dired at current file" })

	if M.config.hijack_netrw then
		-- stop netrw and the builtin nvim.dir (plugin/dir.lua) from loading, or
		-- remove their autocmds if they already did
		vim.g.loaded_netrw, vim.g.loaded_netrwPlugin, vim.g.loaded_nvim_dir_plugin = 1, 1, true
		pcall(api.nvim_del_augroup_by_name, "nvim.dir")
		pcall(api.nvim_clear_autocmds, { group = "FileExplorer" })
		api.nvim_create_autocmd("BufEnter", {
			group = g,
			nested = true,
			callback = function(a)
				local name = api.nvim_buf_get_name(a.buf)
				if name == "" or vim.bo[a.buf].filetype == "dired" or fn.isdirectory(name) == 0 then
					return
				end
				if vim.bo[a.buf].buftype ~= "" and vim.b[a.buf].nvim_dir == nil then
					return
				end
				vim.schedule(function()
					if api.nvim_buf_is_valid(a.buf) and api.nvim_get_current_buf() == a.buf then
						M.open(name)
						pcall(api.nvim_buf_delete, a.buf, { force = true })
					end
				end)
			end,
		})
	end
end

---@signature dired.open(dir, name)
---@text
--- Open Dired in the current window.
---
---@param dir string|nil Directory to list. Default: current directory.
---@param name string|nil Entry to put the cursor on.
---@tag dired.open()
function M.open(dir, name)
	require("dired.buffer").open(dir, name)
end

---@signature dired.jump()
---@text
--- Open the directory of the current file with the cursor on it, like Emacs
--- `dired-jump`. In a Dired buffer, go to the parent directory.
---
---@tag dired.jump()
function M.jump()
	require("dired.buffer").jump()
end

---@signature dired.keymap_doc()
---@text
--- Keybinds of the current config, as shown by `?` in a Dired buffer.
---
---@return string[] Lines of `keys  description  action`.
---@tag dired.keymap_doc()
function M.keymap_doc()
	local out = { "Dired:" }
	vim.list_extend(out, require("dired.keymaps").lines("keys"))
	out[#out + 1] = ""
	out[#out + 1] = "wdired:"
	vim.list_extend(out, require("dired.keymaps").lines("wdired_keys"))
	return out
end

-- Used by `@eval` in the help file (scripts/minidoc.lua).
---@private
function M._help_section(which)
	return ">text\n" .. table.concat(require("dired.keymaps").lines(which), "\n") .. "\n<"
end

return M
