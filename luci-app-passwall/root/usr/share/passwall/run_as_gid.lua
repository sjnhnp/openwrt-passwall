#!/usr/bin/lua
local gid = tonumber(arg[1])
local bin = arg[2]
if not bin or bin == "" then os.exit(1) end
local ok, nixio = pcall(require, "nixio")
if ok and nixio then
	if gid and gid > 0 then
		pcall(nixio.setgid, gid)
	end
	local u = table.unpack or unpack
	nixio.exec(bin, u(arg, 3))
end
os.exit(127)
