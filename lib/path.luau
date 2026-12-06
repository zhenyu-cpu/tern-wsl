--!strict
-- Pure Windows <-> WSL path conversion. No Tern API, so it is easy to test
-- and cheap enough for a spawn filter or a UI thread.

local Path = {}

local function to_forward(p: string): string
	return (string.gsub(p, "\\", "/"))
end

local function trim_trailing(p: string): string
	if #p > 1 and string.sub(p, -1) == "/" then
		return string.sub(p, 1, -2)
	end
	return p
end

-- \\?\C:\x -> C:\x, \\?\UNC\server\share -> \\server\share
function Path.strip_extended(p: string): string
	if string.sub(p, 1, 4) == "\\\\?\\" then
		local rest = string.sub(p, 5)
		if string.sub(rest, 1, 4) == "UNC\\" then
			return "\\\\" .. string.sub(rest, 5)
		end
		return rest
	end
	return p
end

-- Distro and POSIX path for \\wsl.localhost\D\... or \\wsl$\D\...
function Path.wsl_unc(p: string): (string?, string?)
	local q = to_forward(Path.strip_extended(p))
	local host, distro, rest = string.match(q, "^//([^/]+)/([^/]+)/?(.*)$")
	if host == nil or distro == nil then
		return nil, nil
	end
	local h = string.lower(host)
	if h ~= "wsl.localhost" and h ~= "wsl$" then
		return nil, nil
	end
	if rest == nil or rest == "" then
		return distro, "/"
	end
	return distro, "/" .. rest
end

function Path.win_to_wsl(p: string, mount_root: string?): string?
	if p == "" then
		return nil
	end
	local q = to_forward(Path.strip_extended(p))
	local _, inner = Path.wsl_unc(p)
	if inner ~= nil then
		return inner
	end
	if string.sub(q, 1, 1) == "/" then
		return q
	end
	local drive, tail = string.match(q, "^([A-Za-z]):/?(.*)$")
	if drive == nil or tail == nil then
		return nil
	end
	local root = trim_trailing(mount_root or "/mnt")
	if tail == "" then
		return root .. "/" .. string.lower(drive)
	end
	return root .. "/" .. string.lower(drive) .. "/" .. tail
end

function Path.wsl_to_win(p: string, distro: string?, mount_root: string?, mount_enabled: boolean?): string?
	if p == "" then
		return nil
	end
	local q = to_forward(p)
	if string.match(q, "^[A-Za-z]:/") ~= nil or string.sub(q, 1, 2) == "//" then
		return (string.gsub(p, "/", "\\"))
	end
	if string.sub(q, 1, 1) ~= "/" then
		return nil
	end
	local root = trim_trailing(mount_root or "/mnt")
	if mount_enabled ~= false and string.sub(q, 1, #root + 1) == root .. "/" then
		local rest = string.sub(q, #root + 2)
		local drive, tail = string.match(rest, "^([A-Za-z])(/.*)$")
		if drive ~= nil and tail ~= nil then
			return string.upper(drive) .. ":" .. string.gsub(tail, "/", "\\")
		end
		local only = string.match(rest, "^([A-Za-z])$")
		if only ~= nil then
			return string.upper(only) .. ":\\"
		end
	end
	if distro == nil then
		return nil
	end
	return "\\\\wsl.localhost\\" .. distro .. string.gsub(q, "/", "\\")
end
local function url_decode(s: string): string
	return (string.gsub(s, "%%(%x%x)", function(hex: string): string
		return string.char(tonumber(hex, 16) or 0)
	end))
end

-- The local path of a file:// URL, percent-decoded; nil for other schemes.
function Path.file_url_path(url: string): string?
	if string.sub(url, 1, 7) ~= "file://" then
		return nil
	end
	local rest = string.sub(url, 8)
	if string.sub(rest, 1, 1) ~= "/" then
		local slash = string.find(rest, "/", 1, true)
		if slash == nil then
			return nil
		end
		rest = string.sub(rest, slash)
	end
	local drive = string.match(rest, "^/([A-Za-z]:/.*)$")
	if drive ~= nil then
		rest = drive
	end
	return url_decode(rest)
end

function Path.is_windows(p: string): boolean
	local q = to_forward(Path.strip_extended(p))
	return string.match(q, "^[A-Za-z]:/") ~= nil or string.sub(q, 1, 2) == "//"
end

function Path.is_linux(p: string): boolean
	return string.sub(p, 1, 1) == "/" and string.sub(p, 1, 2) ~= "//"
end
return Path
