-- Generate doc/dired.txt (vimdoc) with mini.doc and sync the keybinds block of
-- README.org. Run with `make docs`; mini.doc sources this file by convention.
require("mini.doc").generate({ "lua/dired/init.lua" }, "doc/dired.txt")

-- README.org: replace the source block right after `#+NAME: keybinds`
local doc = require("dired").keymap_doc()
local out, skipping = {}, false
for _, l in ipairs(vim.fn.readfile("README.org")) do
	if skipping then
		if l == "#+END_SRC" then
			skipping = false
			vim.list_extend(out, doc)
			out[#out + 1] = l
		end
	else
		out[#out + 1] = l
		skipping = out[#out - 1] == "#+NAME: keybinds" and l:match("^#%+BEGIN_SRC") ~= nil
	end
end
vim.fn.writefile(out, "README.org")
