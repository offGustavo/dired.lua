-- Small helpers shared by the Dired modules: notifications, paths, prompts,
-- sizes, uid/gid names and permission strings.

local fn, fs = vim.fn, vim.fs
local bit = require("bit")
local band, bor, bnot, lshift = bit.band, bit.bor, bit.bnot, bit.lshift

local M = {}

M.L = vim.log.levels
M.is_win = fn.has("win32") == 1
M.case_insensitive = M.is_win or fn.has("mac") == 1

-- messages ===================================================================

local level_name = {}
for k, v in pairs(M.L) do
	level_name[v] = k
end

function M.notify(msg, level)
	level = level or M.L.INFO
	vim.notify(("[%s] Dired: %s"):format(level_name[level], msg), level)
end

-- Notify a list of error messages, if any.
function M.report(errs)
	if #errs > 0 then
		M.notify(table.concat(errs, "\n"), M.L.ERROR)
	end
end

-- paths ======================================================================

function M.join(a, b)
	return fs.normalize(fs.joinpath(a, b))
end

function M.is_abs(p)
	return p:match("^/") ~= nil or p:match("^%a:[/\\]") ~= nil
end

-- `p` relative to `dir`, unless it is absolute.
function M.resolve(dir, p)
	p = fs.normalize(p)
	return M.is_abs(p) and p or M.join(dir, p)
end

-- Relative path from directory `from` to `to` (both absolute), with "..".
function M.relpath(from, to)
	local a = vim.split(from, "/", { trimempty = true })
	local b = vim.split(to, "/", { trimempty = true })
	local i = 1
	while a[i] and a[i] == b[i] do
		i = i + 1
	end
	local out = {}
	for _ = i, #a do
		out[#out + 1] = ".."
	end
	for j = i, #b do
		out[#out + 1] = b[j]
	end
	return #out == 0 and "." or table.concat(out, "/")
end

-- prompts ====================================================================

-- vim.ui.input that only calls `cb` with a non-empty answer.
function M.input(opts, cb)
	vim.ui.input(opts, function(s)
		if s and s ~= "" then
			cb(s)
		end
	end)
end

-- formatting =================================================================

function M.human(n)
	if n < 1024 then
		return tostring(n)
	end
	local units, i, v = { "K", "M", "G", "T" }, 0, n
	while v >= 1024 and i < #units do
		v, i = v / 1024, i + 1
	end
	return (v < 10 and "%.1f%s" or "%.0f%s"):format(v, units[i])
end

-- uid/gid -> name, read once from /etc/passwd and /etc/group
local id_cache = {}
function M.id_name(kind, id)
	if not id then
		return "-"
	end
	if not id_cache[kind] then
		id_cache[kind] = {}
		local f = not M.is_win and io.open(kind == "user" and "/etc/passwd" or "/etc/group")
		if f then
			for l in f:lines() do
				local n, i = l:match("^([^:]*):[^:]*:(%d+):")
				if n then
					id_cache[kind][tonumber(i)] = n
				end
			end
			f:close()
		end
	end
	return id_cache[kind][id] or tostring(id)
end

-- permissions ================================================================

-- special bits: { bit, position in "drwxrwxrwx", letter }
local SPECIAL = { { 2048, 4, "s" }, { 1024, 7, "s" }, { 512, 10, "t" } }

-- "drwsr-xr-t" style string for an entry.
function M.modestr(e)
	local s = { e.type == "directory" and "d" or e.type == "link" and "l" or "-" }
	local rwx = "rwxrwxrwx"
	for i = 1, 9 do
		s[i + 1] = band(e.mode, lshift(1, 9 - i)) ~= 0 and rwx:sub(i, i) or "-"
	end
	for _, sp in ipairs(SPECIAL) do
		if band(e.mode, sp[1]) ~= 0 then
			s[sp[2]] = s[sp[2]] == "x" and sp[3] or sp[3]:upper()
		end
	end
	return table.concat(s)
end

-- Inverse of modestr: permission bits, or nil if `str` is not valid.
function M.parse_perms(str)
	if not str:match("^.[-r][-w][-xsS][-r][-w][-xsS][-r][-w][-xtT]$") then
		return nil
	end
	local mode = 0
	for i = 2, 10 do
		if not str:sub(i, i):match("[-ST]") then
			mode = bor(mode, lshift(1, 10 - i))
		end
	end
	for _, sp in ipairs(SPECIAL) do
		if str:sub(sp[2], sp[2]):lower() == sp[3] then
			mode = bor(mode, sp[1])
		end
	end
	return mode
end

local CLASS = {
	u = { r = 256, w = 128, x = 64, special = 2048, all = 448 }, -- setuid
	g = { r = 32, w = 16, x = 8, special = 1024, all = 56 }, -- setgid
	o = { r = 4, w = 2, x = 1, special = 512, all = 7 }, -- sticky
}

-- Octal ("755") or symbolic ("+x", "u+x,g-w", "a=rX") chmod mode.
function M.parse_mode(s, cur, is_dir)
	s = vim.trim(s)
	if s:match("^[0-7]+$") then
		return tonumber(s, 8)
	end
	local mode = cur
	for clause in s:gmatch("[^,]+") do
		local who, op, perms = clause:match("^([ugoa]*)([-+=])([rwxXst]*)$")
		if not op then
			return nil
		end
		if who == "" or who:find("a") then
			who = "ugo"
		end
		local bits, clear = 0, 0
		for c in who:gmatch(".") do
			local cl = CLASS[c]
			clear = bor(clear, cl.all, cl.special)
			for p in perms:gmatch(".") do
				if p == "r" or p == "w" or p == "x" or (p == "X" and (is_dir or band(cur, 73) ~= 0)) then
					bits = bor(bits, cl[p:lower()])
				elseif (p == "s" and c ~= "o") or (p == "t" and c == "o") then
					bits = bor(bits, cl.special)
				end
			end
		end
		if op == "+" then
			mode = bor(mode, bits)
		elseif op == "-" then
			mode = band(mode, bnot(bits))
		else
			mode = bor(band(mode, bnot(clear)), bits)
		end
	end
	return mode
end

return M
