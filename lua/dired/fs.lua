-- File system operations: listing, recursive copy and move.

local api, fn, fs = vim.api, vim.fn, vim.fs
local uv = vim.uv or vim.loop
local band = require("bit").band
local join = require("dired.util").join

local M = {}

-- Entries of `st.dir`, sorted. `st`: { dir, hidden, sort, group_dirs }.
function M.read_dir(st)
	local h, err = uv.fs_scandir(st.dir)
	if not h then
		return nil, err
	end
	local out = {}
	for name in
		function()
			return uv.fs_scandir_next(h)
		end
	do
		if st.hidden or name:sub(1, 1) ~= "." then
			local path = join(st.dir, name)
			local l = uv.fs_lstat(path) or {}
			local s = l.type == "link" and uv.fs_stat(path) or l
			out[#out + 1] = {
				name = name,
				type = l.type or "file",
				is_dir = s.type == "directory",
				target = l.type == "link" and uv.fs_readlink(path) or nil,
				size = l.size or 0,
				mtime = l.mtime and l.mtime.sec or 0,
				mode = band(l.mode or 0, 4095),
				exec = band(l.mode or 0, 73) ~= 0,
				uid = l.uid,
				gid = l.gid,
			}
		end
	end
	table.sort(out, function(a, b)
		if st.group_dirs and a.is_dir ~= b.is_dir then
			return a.is_dir
		end
		if st.sort == "time" and a.mtime ~= b.mtime then
			return a.mtime > b.mtime
		end
		local an, bn = a.name:lower(), b.name:lower()
		if an ~= bn then
			return an < bn
		end
		return a.name < b.name
	end)
	return out
end

-- Recursive copy (files, dirs, symlinks).
function M.copy_rec(src, dst)
	local s = uv.fs_lstat(src)
	if not s then
		return false, "missing: " .. src
	end
	if s.type == "directory" then
		fn.mkdir(dst, "p")
		local h, err = uv.fs_scandir(src)
		if not h then
			return false, err
		end
		for n in
			function()
				return uv.fs_scandir_next(h)
			end
		do
			local ok, err = M.copy_rec(join(src, n), join(dst, n))
			if not ok then
				return false, err
			end
		end
		return true
	elseif s.type == "link" then
		return uv.fs_symlink(uv.fs_readlink(src), dst)
	end
	return uv.fs_copyfile(src, dst)
end

-- Keep open buffers pointing at renamed files.
function M.retarget(old, new)
	for _, b in ipairs(api.nvim_list_bufs()) do
		if api.nvim_buf_is_loaded(b) and vim.bo[b].buftype == "" then
			local name = fs.normalize(api.nvim_buf_get_name(b))
			if name == old or vim.startswith(name, old .. "/") then
				pcall(api.nvim_buf_set_name, b, new .. name:sub(#old + 1))
			end
		end
	end
end

function M.move(src, dst)
	fn.mkdir(fs.dirname(dst), "p")
	local ok, err = uv.fs_rename(src, dst)
	if ok then
		M.retarget(src, dst)
		return true
	end
	if err and err:find("EXDEV") then -- across filesystems: copy + delete
		ok, err = M.copy_rec(src, dst)
		if not ok then
			return false, err
		end
		if fn.delete(src, "rf") ~= 0 then
			return false, "copied, but could not remove " .. src
		end
		M.retarget(src, dst)
		return true
	end
	return false, err
end

return M
