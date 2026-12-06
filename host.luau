--!strict
-- Host half: shape WSL spawns and carry Tern's pane context into WSL.

local State = require("./lib/state")
local Dashboard = require("./lib/dashboard")

local FORWARD: { string } = {
	"TERN_PANE/u",
	"TERN_PANE_SOCKET/u",
	"TERN_WINDOW_KEY/u",
	"TERN_EXE/p",
	"TERN_BLOB_DIR/p",
}

local function basename(p: string): string
	return string.match(p, "[^\\/]+$") or p
end

local function is_wsl_program(program: string): boolean
	return string.lower(basename(program)) == "wsl.exe"
end

-- Declared block types must be defined on every platform, even where WSL
-- is unavailable: the dashboard explains that instead of failing the plugin.
tern.block.define("distros", Dashboard)

local function merge_wslenv(existing: string?, extra: { string }): string
	local entries: { string } = {}
	local names: { [string]: boolean } = {}
	for entry in string.gmatch(existing or "", "[^:]+") do
		local name = string.match(entry, "^([^/]+)") or entry
		if not names[name] then
			names[name] = true
			table.insert(entries, entry)
		end
	end
	for _, entry in extra do
		local name = string.match(entry, "^([^/]+)") or entry
		if not names[name] then
			names[name] = true
			table.insert(entries, entry)
		end
	end
	return table.concat(entries, ":")
end

local function has_opt(args: { string }, short: string, long: string): boolean
	for _, a in args do
		if a == short or a == long or string.sub(a, 1, #long + 1) == long .. "=" then
			return true
		end
	end
	return false
end

if tern.runtime.os == "windows" then
	State.refresh()

	tern.on("spawn", function(spec: SpawnSpec): SpawnSpec?
		local pending = State.take_pending()
		local native_wsl = is_wsl_program(spec.program)
		local options = State.options()

		if pending ~= nil or native_wsl then
			local distro: string? = options.defaultDistro
			if pending ~= nil and type(pending.distro) == "string" then
				distro = pending.distro
			end
			if distro == nil then
				distro = State.default_distro()
			end

			if pending ~= nil then
				-- Replace the requested shell with wsl.exe itself: this is what
				-- makes Tern bootstrap shell integration inside the distro.
				spec.program = (tern.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\wsl.exe"
				spec.args = {}
				if distro ~= nil then
					table.insert(spec.args, "-d")
					table.insert(spec.args, distro)
				end
				if spec.cwd ~= "" then
					table.insert(spec.args, "--cd")
					table.insert(spec.args, spec.cwd)
				end
			else
				-- The user's shell is already wsl.exe: only fill in what is missing.
				if distro ~= nil and not has_opt(spec.args, "-d", "--distribution") then
					table.insert(spec.args, 1, distro)
					table.insert(spec.args, 1, "-d")
				end
				if spec.cwd ~= "" and not has_opt(spec.args, "--cd", "--cd") then
					table.insert(spec.args, 1, spec.cwd)
					table.insert(spec.args, 1, "--cd")
				end
			end
		end

		-- In every shell when asked: WSLENV only matters once wsl.exe runs,
		-- so a PowerShell/cmd pane can enter WSL later and keep the context.
		if options.autoForward and (pending ~= nil or native_wsl or options.forwardInAllShells) then
			spec.env.WSLENV = merge_wslenv(spec.env.WSLENV or tern.getenv("WSLENV"), options.forward or FORWARD)
			return spec
		end
		return nil
	end)

	-- `wsl --shutdown`, `wsl --set-default`, imports and installs change the
	-- cached list; refresh after any wsl command without blocking the hook.
	tern.on("command_finished", function(ev: CommandFinishedEvent)
		local line = string.lower(ev.line)
		if string.match(line, "^%s*wsl%.exe%s") ~= nil or string.match(line, "^%s*wsl%s") ~= nil then
			State.refresh()
		end
	end)
end
