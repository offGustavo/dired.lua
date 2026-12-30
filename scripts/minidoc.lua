-- Generate doc/dired.txt (vimdoc) with mini.doc and sync the keybinds block of
-- README.org. Run with `make docs`; mini.doc sources this file by convention.
require("mini.doc").generate({ "lua/dired/init.lua" }, "doc/dired.txt")

-- README.org: replace the source block right after `#+NAME: <name>`
local km = require("dired.keymaps")
local blocks = {
	keybinds = require("dired").keymap_doc(), -- default (Emacs) preset
	["evil-keybinds"] = vim.list_extend({ "Dired (use_evil_keymaps = true):" }, km.lines("keys", km.presets.evil)),
}
local out, skipping = {}, nil
for _, l in ipairs(vim.fn.readfile("README.org")) do
	if skipping then
		if l == "#+END_SRC" then
			vim.list_extend(out, blocks[skipping])
			out[#out + 1] = l
			skipping = nil
		end
	else
		out[#out + 1] = l
		local name = (out[#out - 1] or ""):match("^#%+NAME: (.+)$")
		if name and blocks[name] and l:match("^#%+BEGIN_SRC") then
			skipping = name
		end
	end
end
vim.fn.writefile(out, "README.org")
