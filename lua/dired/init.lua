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
--- Directory buffers are named after the directory, like the builtin
--- `nvim.dir` listing, have it as their buffer-local directory (|:bcd|), and
--- are re-read every time they are entered.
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
--- *:DiredOtherWindow*  [dir]  |:Dired| in the other window.
--- *:DiredOtherTab*     [dir]  |:Dired| in a new tab.
--- *:DiredJumpOtherWindow*     |:DiredJump| in the other window.
---
--- # Contents ~
---
---@toc

--- Keybinds come from a preset, chosen in |dired.config|:
---
--- - Emacs (default): the Emacs dired keys, including the ones that shadow
---   Vim motions (`g` revert, `w` copy file name, `G` chgrp, `n`/`p`/`<Space>`
---   move by line).
--- - Evil (`use_evil_keymaps = true`): keeps Vim motions, the clashing keys
---   move under `g` (`gr`, `gw`, `gG`) and `-` goes to the parent directory.
---
--- `keys` is merged over the preset; `default_keymaps = false` maps only
--- `keys`. Keys use the action names of the last column; actions without a
--- key show `(none)`.
---
--- File operations (rename, copy, delete, chmod, shell, ...) act on the
--- `*`-marked files if there are any, else on the file under the cursor, or
--- on the Visual selection.
---
--- Emacs preset:
---@eval return require("dired")._help_section("keys", "emacs")
---@tag dired-keybinds
---@toc_entry Keybinds

--- Evil preset (`use_evil_keymaps = true`):
---@eval return require("dired")._help_section("keys", "evil")
---@tag dired-keybinds-evil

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
--- |dired-keybinds| and |dired-wdired|, over the preset. Set a {lhs} to
--- `false` to disable it. Example: >lua
---   require("dired").setup({
---     use_evil_keymaps = true,
---     keys = {
---       gr = false,          -- disable a default
---       g = "revert",        -- remap
---       gN = "create_file",  -- bind an action without a default key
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
	sort = "name", -- "name" | "time" | "size" | "extension"
	details = true, -- show permissions/owner/group/size/date
	hijack_netrw = true, -- open directories in Dired, not netrw / nvim.dir
	omit = false, -- hide the files matching `omit_files` (toggle: `C-x M-o`)
	omit_files = [[\v^\.?#|\~$|\.(o|so|a|elc|pyc|class)$]], -- Vim regexp
	-- Vim regexp of the files flagged by `%&` (flag_garbage)
	garbage_files = [[\v\.(aux|bak|dvi|log|orig|rej|toc)$]],
	-- numbered backups (`file.~N~`) kept by `.` (clean_directory): newest, oldest
	kept_versions = 2,
	kept_old_versions = 2,
	-- keymaps of |dired-keybinds|: the Emacs preset, or the Vim friendly one
	-- with `use_evil_keymaps`. `default_keymaps = false` maps only `keys` and
	-- `wdired_keys`.
	default_keymaps = true,
	use_evil_keymaps = false,
	-- lhs -> action name, merged over the preset, see |dired-keybinds|
	keys = {},
	-- lhs -> action name, merged over the preset, see |dired-wdired|
	wdired_keys = {},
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
--- {opts} (later ones win), create the commands and hijack directory
--- buffers. Nothing else is loaded until the first Dired buffer opens (the
--- |dired-highlights| are defined then).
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

	api.nvim_create_user_command("Dired", function(o)
		M.open(o.args ~= "" and o.args or nil)
	end, { nargs = "?", complete = "dir", desc = "Open Dired" })
	api.nvim_create_user_command("DiredJump", function()
		M.jump()
	end, { desc = "Dired at current file" })
	api.nvim_create_user_command("DiredOtherWindow", function(o)
		M.open_other_window(o.args ~= "" and o.args or nil)
	end, { nargs = "?", complete = "dir", desc = "Open Dired in the other window" })
	api.nvim_create_user_command("DiredOtherTab", function(o)
		M.open_other_tab(o.args ~= "" and o.args or nil)
	end, { nargs = "?", complete = "dir", desc = "Open Dired in a new tab" })
	api.nvim_create_user_command("DiredJumpOtherWindow", function()
		M.jump_other_window()
	end, { desc = "Dired at current file, in the other window" })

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
						-- the listing reuses the buffer when it can
						if vim.bo[a.buf].filetype ~= "dired" then
							pcall(api.nvim_buf_delete, a.buf, { force = true })
						end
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

---@signature dired.open_other_window(dir)
---@text
--- Like |dired.open()|, in the other window (split if there is only one),
--- like Emacs `dired-other-window`.
---
---@param dir string|nil Directory to list. Default: current directory.
---@tag dired.open_other_window()
function M.open_other_window(dir)
	local b = require("dired.buffer")
	b.other_window()
	b.open(dir)
end

---@signature dired.open_other_tab(dir)
---@text
--- Like |dired.open()|, in a new tab, like Emacs `dired-other-tab`.
---
---@param dir string|nil Directory to list. Default: current directory.
---@tag dired.open_other_tab()
function M.open_other_tab(dir)
	dir = fn.fnamemodify(fn.expand(dir or "."), ":p") -- against this window's cwd
	vim.cmd("tab split")
	require("dired.buffer").open(dir)
end

---@signature dired.jump_other_window()
---@text
--- Like |dired.jump()|, in the other window, like Emacs
--- `dired-jump-other-window`.
---
---@tag dired.jump_other_window()
function M.jump_other_window()
	require("dired.buffer").jump(true)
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

-- Used by `@eval` in the help file (scripts/minidoc.lua): the keybinds of
-- `which`, of the given preset (default: the current config).
---@private
function M._help_section(which, preset)
	local km = require("dired.keymaps")
	local keys = preset and km.presets[preset]
	return ">text\n" .. table.concat(km.lines(which, keys), "\n") .. "\n<"
end

return M
