--!strict
-- WSL bridge shared by both halves: locate wsl.exe, decode its UTF-16LE output
-- and parse `wsl -l -v`.

local Wsl = {}

export type Distro = {
	name: string,
	state: string?,
	version: string?,
	default: boolean,
}

function Wsl.exe(): string
	local root = tern.getenv("SystemRoot") or "C:\\Windows"
	return root .. "\\System32\\wsl.exe"
end

function Wsl.available(): boolean
	return tern.runtime.os == "windows"
end

local function utf8_char(cp: number): string
	if cp < 0x80 then
		return string.char(cp)
	end
	if cp < 0x800 then
		return string.char(0xC0 + cp // 0x40, 0x80 + cp % 0x40)
	end
	if cp < 0x10000 then
		return string.char(0xE0 + cp // 0x1000, 0x80 + (cp // 0x40) % 0x40, 0x80 + cp % 0x40)
	end
	return string.char(
		0xF0 + cp // 0x40000,
		0x80 + (cp // 0x1000) % 0x40,
		0x80 + (cp // 0x40) % 0x40,
		0x80 + cp % 0x40
	)
end

-- wsl.exe writes UTF-16LE (with a BOM on some versions). Invalid surrogate
-- pairs become U+FFFD instead of raising.
function Wsl.decode_utf16le(bytes: string): string
	local out = {}
	local i = 1
	local n = #bytes
	if n >= 2 and string.byte(bytes, 1) == 0xFF and string.byte(bytes, 2) == 0xFE then
		i = 3
	end
	while i + 1 <= n do
		local cp = string.byte(bytes, i) + string.byte(bytes, i + 1) * 256
		i += 2
		if cp >= 0xD800 and cp <= 0xDBFF and i + 1 <= n then
			local lo = string.byte(bytes, i) + string.byte(bytes, i + 1) * 256
			if lo >= 0xDC00 and lo <= 0xDFFF then
				cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
				i += 2
			end
		end
		if cp >= 0xD800 and cp <= 0xDFFF then
			cp = 0xFFFD
		end
		table.insert(out, utf8_char(cp))
	end
	return table.concat(out)
end

-- Parses the table `wsl -l -v` prints. Header lines and localized state words
-- are tolerated: a row is only taken when its last token is a version number,
-- the state is the token before it and the name is everything before that.
function Wsl.parse_list(text: string): { Distro }
	local result: { Distro } = {}
	local seen: { [string]: boolean } = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		local trimmed = string.match(line, "^%s*(.-)%s*$") or ""
		if trimmed ~= "" then
			local is_default = string.sub(trimmed, 1, 1) == "*"
			if is_default then
				trimmed = string.match(string.sub(trimmed, 2), "^%s*(.-)%s*$") or ""
			end
			local version = string.match(trimmed, "(%d+)%s*$")
			if version ~= nil then
				local before = string.match(trimmed, "^(.-)%s*%d+%s*$") or ""
				local state = string.match(before, "(%S+)%s*$")
				local name = string.match(before, "^(.-)%s*%S+%s*$") or before
				name = string.match(name, "^%s*(.-)%s*$") or name
				if name ~= "" and not seen[name] then
					seen[name] = true
					table.insert(result, {
						name = name,
						state = state,
						version = version,
						default = is_default,
					})
				end
			end
		end
	end
	return result
end

-- Lists distros asynchronously. `cb` gets nil when WSL is missing or the
-- command failed; in a window half `cx` is the fresh window cx.
function Wsl.list(cb: (distros: { Distro }?, cx: WindowCx?) -> ())
	local ok = pcall(function()
		tern.process.run({ Wsl.exe(), "-l", "-v" }, { timeout_ms = 5000 }, function(result, cx)
			if result.status ~= 0 then
				cb(nil, cx)
				return
			end
			cb(Wsl.parse_list(Wsl.decode_utf16le(result.stdout)), cx)
		end)
	end)
	if not ok then
		cb(nil, nil)
	end
end

-- Reads the [automount] section of /etc/wsl.conf. Missing file or section
-- means WSL's defaults: drives under /mnt, automount enabled.
function Wsl.parse_wsl_conf(text: string): { root: string, enabled: boolean }
	local root = "/mnt"
	local enabled = true
	local section = ""
	for line in string.gmatch(text, "[^\r\n]+") do
		local s = string.match(line, "^%s*(.-)%s*$") or ""
		s = string.match(s, "^([^#]*)") or s
		s = string.match(s, "^%s*(.-)%s*$") or ""
		if string.sub(s, 1, 1) == "[" then
			section = string.lower(string.match(s, "^%[([^%]]+)%]") or "")
		elseif section == "automount" then
			local key, value = string.match(s, "^([^=]+)=(.*)$")
			if key ~= nil and value ~= nil then
				key = string.lower(string.match(key, "^%s*(.-)%s*$") or "")
				value = string.match(value, "^%s*(.-)%s*$") or ""
				if key == "root" and value ~= "" then
					root = value
				elseif key == "enabled" then
					enabled = string.lower(value) ~= "false"
				end
			end
		end
	end
	return { root = root, enabled = enabled }
end

return Wsl
