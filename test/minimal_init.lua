vim.opt.runtimepath:append("~/Projects/dired.lua")

require("dired").setup()

vim.keymap.set("n", "<leader>fd", ":Dired<CR>")
vim.keymap.set("n", "<M-e>", ":DiredJump<CR>")
