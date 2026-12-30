-- Dired: Emacs dired (with wdired) for Neovim. See `:help dired`.
--
-- Configure it with `vim.g.dired = { ... }` before this file runs, or with
-- `require("dired").setup({ ... })` anywhere. To disable it set
-- `vim.g.loaded_dired_plugin = true`.
if vim.g.loaded_dired_plugin then
	return
end
vim.g.loaded_dired_plugin = true

require("dired").setup()
