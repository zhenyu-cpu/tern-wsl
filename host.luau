--!strict
-- Host half: shape WSL spawns and carry Tern's pane context into WSL.

local State = require("./lib/state")
local Dashboard = require("./lib/dashboard")
local Path = require("./lib/path")

local FORWARD: { string } = {
	"TERN_PANE/u",
	"TERN_PANE_SOCKET/u",
	"TERN_WINDOW_KEY/u",
	"TERN_IDENTITY/u",
	"TERN_LENSES/u",
	"TERN_LENSES_OFF/u",
	"TERN_COMPLETE/u",
	"TERN_ACP/p",
	"TERN_EXE/p",
	"TERN_BLOB_DIR/p",
	"TERM_PROGRAM/u",
	"TERM_PROGRAM_VERSION/u",
	"COLORTERM/u",
	"KITTY_WINDOW_ID/u",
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

-- One armed request at a time; `seq` matches the kv pending it replaced, so a
-- disarm only clears the arm it was sent for, never a newer one.
local armed: { distro: string?, seq: number? }? = nil

if tern.runtime.os == "windows" then
	State.refresh()

	-- The window half arms the filter over `message` before it builds the
	-- pane, so the request lives in this worker's memory: a kv cache that
	-- has not re-read the file yet cannot hide it from the spawn filter.
	tern.on("message", function(ev, _cx)
		if type(ev.data) ~= "table" then
			return nil
		end
		if ev.data.op == "arm" then
			-- Drop the kv copy of this request: the memory copy wins, and a
			-- stale kv entry must not rewrite a later ordinary pane.
			local seq = if type(ev.data.seq) == "number" then ev.data.seq else nil
			if seq ~= nil then
				State.clear_pending(seq)
			else
				State.take_pending()
			end
			armed = { distro = if type(ev.data.distro) == "string" then ev.data.distro else nil, seq = seq }
			return { armed = true }
		end
		if ev.data.op == "disarm" then
			-- Only the arm this disarm names: a timer for an older request
			-- must not undo a newer arm still waiting on its spawn.
			if type(ev.data.seq) ~= "number" or armed == nil or armed.seq == nil or armed.seq == ev.data.seq then
				armed = nil
			end
			return { armed = false }
		end
		return nil
	end)

	tern.on("spawn", function(spec: SpawnSpec): SpawnSpec?
		local pending = armed
		armed = nil
		if pending == nil then
			-- No message arrived (old Tern, or a pane opened without one):
			-- fall back to the kv handoff.
			pending = State.take_pending()
		end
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
				if type(spec.cwd) == "string" and spec.cwd ~= "" then
					-- wsl.exe rejects the extended `\\?\UNC\...` form (issue
					-- stencil-hq/tern-sdk#63): strip it before passing --cd.
					table.insert(spec.args, "--cd")
					table.insert(spec.args, Path.strip_extended(spec.cwd))
				end
			else
				-- The user's shell is already wsl.exe: only fill in what is missing.
				if distro ~= nil and not has_opt(spec.args, "-d", "--distribution") then
					table.insert(spec.args, 1, distro)
					table.insert(spec.args, 1, "-d")
				end
				if type(spec.cwd) == "string" and spec.cwd ~= "" and not has_opt(spec.args, "--cd", "--cd") then
					table.insert(spec.args, 1, Path.strip_extended(spec.cwd))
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
