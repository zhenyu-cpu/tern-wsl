--!strict
-- Block `wsl.distros`: a WSL dashboard. Lists distros, refreshes them,
-- sets the plugin default, stops a distro after a second confirmation and
-- opens a WSL tab through the window's `tern-wsl://open/...` route.

local State = require("./state")
local Wsl = require("./wsl")

local ui = tern.ui

export type Distro = Wsl.Distro

export type State = {
	distros: { Distro },
	sel: number,
	loading: boolean,
	confirm: string?,
	note: string?,
}

local function running(pane: number): boolean
	for _, p in tern.pane.list() do
		if p.pane == pane then
			return true
		end
	end
	return false
end

local function current(state: State): Distro?
	return state.distros[state.sel]
end

local function refresh(state: State, cx: BlockCx)
	if state.loading or not Wsl.available() then
		return
	end
	state.loading = true
	Wsl.list(function(items)
		state.loading = false
		if items ~= nil then
			state.distros = items
			if state.sel > #items then
				state.sel = math.max(#items, 1)
			end
		end
		if running(cx.pane) then
			cx:render()
		end
	end)
end

local function terminate(state: State, cx: BlockCx, name: string)
	state.note = "Stopping " .. name
	cx:render()
	local ok = pcall(function()
		tern.process.run({ Wsl.exe(), "--terminate", name }, { timeout_ms = 15000 }, function(r)
			state.note = if r.status == 0 then "Stopped " .. name else "Could not stop " .. name
			refresh(state, cx)
			if running(cx.pane) then
				cx:render()
			end
		end)
	end)
	if not ok then
		state.note = "wsl.exe is not available"
	end
end

local function open_tab(cx: BlockCx, name: string)
	cx:open("tern-wsl://open/" .. tern.base64.encode(name, { url = true }))
end

local dashboard: BlockDef<State> = {
	init = function(cx, _args, saved)
		local state: State = { distros = {}, sel = 1, loading = false, confirm = nil, note = nil }
		if type(saved) == "table" then
			if type(saved.sel) == "number" then
				state.sel = saved.sel
			end
			if type(saved.distros) == "table" then
				state.distros = saved.distros
			end
		end
		if Wsl.available() then
			refresh(state, cx)
		else
			state.note = "WSL is only available on Windows"
		end
		return state
	end,

	title = function(state)
		local d = current(state)
		return if d ~= nil then "WSL · " .. d.name else "WSL"
	end,

	view = function(state, _cx)
		local items: { Item } = {}
		for i, d in state.distros do
			local detail = d.state or "unknown"
			if d.version ~= nil then
				detail = detail .. " · WSL" .. d.version
			end
			if d.default then
				detail = detail .. " · default"
			end
			items[i] = {
				label = d.name,
				detail = detail,
				icon = "terminal",
				tone = if string.lower(d.state or "") == "running" then "success" else nil,
			}
		end

		local listing = ui.list(items)
		local children: { Node } = listing.c or {}
		for i, child in children do
			local p: { [string]: any } = child.p or {}
			p.key = "d" .. i
			p.actions = { click = "open=" .. i, activate = "open=" .. i }
			child.p = p
		end
		listing.p = {
			key = "distros",
			selected = if #state.distros > 0 then "main.distros.d" .. state.sel else nil,
			empty = { ui.span("No distributions found", "muted") },
		}

		local dock: { Node } = {
			ui.text({ ui.span("r refresh · enter open · d default · s stop · q close", "muted") }),
		}
		if state.confirm ~= nil then
			table.insert(dock, ui.text({ ui.span("Press s again to stop " .. state.confirm, "warning") }))
		end
		if state.note ~= nil then
			table.insert(dock, ui.text({ ui.span(state.note, "muted") }))
		end

		return {
			main = ui.col({
				ui.row({
					ui.text({ ui.span("WSL distributions", "strong") }),
					ui.badge(tostring(#state.distros), "accent"),
				}),
				listing,
			}),
			dock = ui.col(dock),
		}
	end,

	key = function(state, key, cx)
		local n = #state.distros
		if key.name == "r" then
			state.note = "Refreshing…"
			refresh(state, cx)
			return true
		elseif key.name == "j" or key.name == "down" then
			state.sel = math.min(state.sel + 1, math.max(n, 1))
			state.confirm = nil
			return true
		elseif key.name == "k" or key.name == "up" then
			state.sel = math.max(state.sel - 1, 1)
			state.confirm = nil
			return true
		elseif key.name == "enter" then
			local d = current(state)
			if d ~= nil then
				open_tab(cx, d.name)
			end
			return true
		elseif key.name == "d" then
			local d = current(state)
			if d ~= nil then
				State.set_option("defaultDistro", d.name)
				state.note = "Plugin default: " .. d.name
				refresh(state, cx)
			end
			return true
		elseif key.name == "s" then
			local d = current(state)
			if d == nil then
				return true
			end
			if state.confirm == d.name then
				state.confirm = nil
				terminate(state, cx, d.name)
			else
				state.confirm = d.name
			end
			return true
		elseif key.name == "escape" then
			if state.confirm ~= nil then
				state.confirm = nil
			else
				cx:exit(0)
			end
			return true
		elseif key.name == "q" then
			cx:exit(0)
			return true
		end
		return false
	end,

	event = function(state, ev, cx)
		if ev.ev ~= "action" or ev.act ~= "open" then
			return
		end
		local i = tonumber(ev.value)
		local d = if i ~= nil then state.distros[i] else nil
		if d ~= nil then
			open_tab(cx, d.name)
		end
	end,

	save = function(state)
		return { sel = state.sel, distros = tern.json.array(state.distros) }
	end,
}

return dashboard
