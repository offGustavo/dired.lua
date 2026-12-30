-- Key tables of the current config and the keybind listing shown by `?`.

local unpack = table.unpack or unpack

local M = {}

-- lhs -> action name for `which` ("keys" | "wdired_keys").
function M.get(which)
	return require("dired").config[which]
end

-- Keybind rows { keys, desc, action } of `which`, aligned into lines.
-- Actions without a key get "(none)".
function M.lines(which)
	local actions, order
	if which == "wdired_keys" then
		actions, order = require("dired.wdired").actions, { "commit", "abort" }
	else
		local a = require("dired.actions")
		actions, order = a.A, a.ORDER
	end
	local by = {}
	for lhs, name in pairs(M.get(which)) do
		if name and actions[name] then
			by[name] = by[name] or {}
			table.insert(by[name], lhs)
		end
	end
	local rows, w = {}, { 0, 0 }
	for _, name in ipairs(order) do
		local keys = by[name] or { "(none)" }
		table.sort(keys)
		rows[#rows + 1] = { table.concat(keys, " "), actions[name].desc, name }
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
