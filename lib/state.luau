--!strict
-- Persistent plugin state: options, the cached distro list and the one-shot
-- handoff between the window half (which asks for a pane) and the host half
-- (whose spawn filter rewrites that pane).

local Wsl = require("./wsl")

local State = {}

local K_OPTIONS = "options"
local K_DISTROS = "distros"
local K_PENDING = "pending"
local K_SEQ = "pending_seq"
local K_PANE_DISTRO = "pane_distro"
local K_MOUNTS = "mounts"

export type Options = {
	defaultDistro: string?,
	autoForward: boolean,
	forwardInAllShells: boolean,
	forward: { string }?,
}

function State.options(): Options
	local raw = tern.kv.get(K_OPTIONS)
	if type(raw) ~= "table" then
		raw = {}
	end
	local forward = raw.forward
	if type(forward) ~= "table" then
		forward = nil
	end
	return {
		defaultDistro = if type(raw.defaultDistro) == "string" then raw.defaultDistro else nil,
		autoForward = raw.autoForward ~= false,
		forwardInAllShells = raw.forwardInAllShells ~= false,
		forward = forward,
	}
end

function State.set_option(key: string, value: any)
	local raw = tern.kv.get(K_OPTIONS)
	if type(raw) ~= "table" then
		raw = {}
	end
	raw[key] = value
	tern.kv.set(K_OPTIONS, raw)
end

function State.distros(): { Wsl.Distro }
	local raw = tern.kv.get(K_DISTROS)
	if type(raw) ~= "table" or type(raw.items) ~= "table" then
		return {}
	end
	return raw.items
end

function State.default_distro(): string?
	local options = State.options()
	if options.defaultDistro ~= nil then
		return options.defaultDistro
	end
	for _, d in State.distros() do
		if d.default then
			return d.name
		end
	end
	return nil
end

function State.refresh(cb: ((distros: { Wsl.Distro }?, cx: WindowCx?) -> ())?)
	Wsl.list(function(items, cx)
		if items ~= nil then
			tern.kv.set(K_DISTROS, { items = items })
		end
		if cb ~= nil then
			cb(items, cx)
		end
	end)
end

-- Returns the sequence number of this request; the spawn filter consumes it.
function State.begin_pending(distro: string?): number
	local seq = (tern.kv.get(K_SEQ) or 0) + 1
	tern.kv.set(K_SEQ, seq)
	local pending = { kind = "wsl", seq = seq }
	if distro ~= nil then
		pending.distro = distro
	end
	tern.kv.set(K_PENDING, pending)
	return seq
end

function State.clear_pending(seq: number?)
	local pending = tern.kv.get(K_PENDING)
	if type(pending) == "table" and (seq == nil or pending.seq == seq) then
		tern.kv.set(K_PENDING, nil)
	end
end

function State.take_pending(): any
	local pending = tern.kv.get(K_PENDING)
	if type(pending) ~= "table" or pending.kind ~= "wsl" then
		return nil
	end
	tern.kv.set(K_PENDING, nil)
	return pending
end

export type Mount = { root: string, enabled: boolean }

function State.set_pane_distro(pane: number, distro: string?)
	local map = tern.kv.get(K_PANE_DISTRO)
	if type(map) ~= "table" then
		map = {}
	end
	map[tostring(pane)] = distro
	tern.kv.set(K_PANE_DISTRO, map)
end

function State.pane_distro(pane: number?): string?
	if pane == nil then
		return nil
	end
	local map = tern.kv.get(K_PANE_DISTRO)
	if type(map) ~= "table" then
		return nil
	end
	local value = map[tostring(pane)]
	return if type(value) == "string" then value else nil
end

function State.mount(distro: string?): Mount
	local mounts = tern.kv.get(K_MOUNTS)
	if distro ~= nil and type(mounts) == "table" and type(mounts[distro]) == "table" then
		local m = mounts[distro]
		return {
			root = if type(m.root) == "string" then m.root else "/mnt",
			enabled = m.enabled ~= false,
		}
	end
	return { root = "/mnt", enabled = true }
end

function State.set_mount(distro: string, mount: Mount)
	local mounts = tern.kv.get(K_MOUNTS)
	if type(mounts) ~= "table" then
		mounts = {}
	end
	mounts[distro] = mount
	tern.kv.set(K_MOUNTS, mounts)
end

-- Reads /etc/wsl.conf from one distro. Call only when the distro is running
-- (or was just started by a pane), because wsl.exe starts a stopped distro.
function State.refresh_mount(distro: string, cb: ((mount: Mount?, cx: WindowCx?) -> ())?)
	local ok = pcall(function()
		tern.process.run({ Wsl.exe(), "-d", distro, "--", "cat", "/etc/wsl.conf" }, { timeout_ms = 5000 }, function(result, cx)
			local mount = Wsl.parse_wsl_conf(result.stdout)
			State.set_mount(distro, mount)
			if cb ~= nil then
				cb(mount, cx)
			end
		end)
	end)
	if not ok and cb ~= nil then
		cb(nil, nil)
	end
end

function State.refresh_mounts()
	for _, d in State.distros() do
		local state = string.lower(d.state or "")
		if string.find(state, "run", 1, true) ~= nil then
			State.refresh_mount(d.name)
		end
	end
end

return State
