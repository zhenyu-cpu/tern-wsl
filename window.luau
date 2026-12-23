--!strict
-- Window half: palette commands that ask the host half for a real wsl.exe
-- pane, plus path copying. The host half arms its spawn filter in memory over
-- `message`; `tern.kv` remains as a fallback for older Tern builds.

local State = require("./lib/state")
local Wsl = require("./lib/wsl")
local Path = require("./lib/path")

local function focused_pane(cx: WindowCx): PaneInfo?
	local id = cx.session:focused()
	if id == nil then
		return nil
	end
	for _, pane in cx.session:panes() do
		if pane.pane == id then
			return pane
		end
	end
	return nil
end

local function distro_items(include_default: boolean): { PickItem }
	local items: { PickItem } = {}
	if include_default then
		table.insert(items, {
			label = "WSL default",
			detail = "let wsl.exe choose",
			icon = "terminal",
			value = false,
		})
	end
	for _, d in State.distros() do
		local detail = d.state or ""
		if d.default then
			detail = "default" .. (d.state and (" · " .. d.state) or "")
		end
		if d.version then
			detail = detail .. " · WSL" .. d.version
		end
		table.insert(items, { label = d.name, detail = detail, icon = "terminal", value = d.name })
	end
	if #items == 0 then
		table.insert(items, {
			label = "WSL default",
			detail = "run `wsl -l -v` once to fill the list",
			icon = "terminal",
			value = false,
		})
	end
	return items
end

local function pick_distro(
	cx: WindowCx,
	include_default: boolean,
	then_fn: (distro: string?, cx: WindowCx) -> ()
)
	cx:pick({ placeholder = "WSL distribution", icon = "terminal", items = distro_items(include_default) }):next(
		function(item, _err, cx2)
			if item == nil or cx2 == nil then
				return
			end
			local value = item.value
			then_fn(if value == false then nil else value, cx2)
		end
	)
end

-- Ask the host half to arm its spawn filter for this distro, then build the
-- pane only once it has answered. The host keeps the request in memory, so
-- the filter sees it even if the kv file has not been re-read yet.
local function disarm_wsl(cx: WindowCx, seq: number?)
	local data: { [string]: any } = { op = "disarm" }
	if seq ~= nil then
		data.seq = seq
	end
	pcall(function()
		cx.hosts:send(nil, data, { timeout_ms = 2000 }):next(function() end)
	end)
end

local function arm_wsl(cx: WindowCx, distro: string?, done: (ok: boolean, cx: WindowCx?, seq: number?) -> ())
	local seq = State.begin_pending(distro)
	local answered: boolean? = nil
	local function finish(ok: boolean, cx2: WindowCx?)
		if answered ~= nil then
			return
		end
		answered = true
		if not ok then
			-- The host may have armed before the answer was lost: undo it.
			if cx2 ~= nil then
				disarm_wsl(cx2, seq)
			end
			State.clear_pending(seq)
		end
		done(ok, cx2, seq)
	end
	local ok = pcall(function()
		cx.hosts:send(nil, { op = "arm", seq = seq, distro = distro }):next(function(_answer, send_err, cx2)
			if send_err ~= nil then
				if cx2 ~= nil then
					cx2:toast("error", "WSL", "Could not arm the WSL spawn")
				end
				finish(false, cx2)
			else
				finish(true, cx2)
			end
		end)
	end)
	if not ok then
		cx:toast("error", "WSL", "Could not arm the WSL spawn")
		finish(false, nil)
	end
end

local function open_wsl(cx: WindowCx, distro: string?, how: string)
	local pane = focused_pane(cx)
	local cwd = tern.getenv("USERPROFILE") or "C:\\"
	if pane ~= nil and pane.cwd ~= nil and pane.cwd ~= "" then
		cwd = pane.cwd
	end

	arm_wsl(cx, distro, function(ok, cx2, seq)
		if not ok or cx2 == nil then
			return
		end
		local opened: number? = nil
		if how == "split" and pane ~= nil then
			opened = cx2.layout:split(pane.pane, "right", { cwd = cwd })
		else
			opened = cx2.layout:new_tab({ cwd = cwd })
		end
		if opened == nil then
			-- The pane never started, so the armed filter would rewrite the
			-- next ordinary pane: undo it.
			disarm_wsl(cx2, seq)
			if seq ~= nil then
				State.clear_pending(seq)
			end
			cx2:toast("error", "WSL", "Could not open a pane")
			return
		end
		local chosen = distro or State.default_distro()
		State.set_pane_distro(opened, chosen)
		tern.chrome.refresh()
		-- The distro is running now, so reading its /etc/wsl.conf is cheap.
		tern.timer(3000, function(cx3)
			if cx3 ~= nil and chosen ~= nil then
				State.refresh_mount(chosen)
			end
		end)
		-- If the spawn never reached the filter, don't leave a pending request
		-- behind for an unrelated later pane.
		tern.timer(5000, function(cx2)
			if seq ~= nil then
				State.clear_pending(seq)
				if cx2 ~= nil then
					disarm_wsl(cx2, seq)
				end
			end
		end)
	end)
end

if tern.runtime.os == "windows" then
	tern.command({
		id = "new-tab",
		title = "WSL: New tab…",
		icon = "terminal",
		run = function(cx)
			pick_distro(cx, false, function(distro, cx2)
				open_wsl(cx2, distro, "tab")
			end)
		end,
	})

	tern.command({
		id = "split",
		title = "WSL: Split right…",
		icon = "terminal",
		run = function(cx)
			pick_distro(cx, false, function(distro, cx2)
				open_wsl(cx2, distro, "split")
			end)
		end,
	})

	tern.command({
		id = "set-default",
		title = "WSL: Set default distribution…",
		icon = "terminal",
		run = function(cx)
			local function choose(cx2: WindowCx)
				pick_distro(cx2, true, function(distro, cx3)
					State.set_option("defaultDistro", distro)
					tern.chrome.refresh()
					cx3:toast("success", "WSL", distro and ("Default: " .. distro) or "Default: WSL's own")
				end)
			end
			if #State.distros() == 0 then
				State.refresh(function(_, cx2)
					if cx2 ~= nil then
						choose(cx2)
					end
				end)
			else
				choose(cx)
			end
		end,
	})

	tern.command({
		id = "refresh",
		title = "WSL: Refresh distributions",
		icon = "terminal",
		run = function(cx)
			cx:toast("info", "WSL", "Refreshing distributions…")
			State.refresh(function(items, cx2)
				if cx2 == nil then
					return
				end
				if items == nil then
					cx2:toast("error", "WSL", "Could not list distributions")
				else
					cx2:toast("success", "WSL", string.format("%d distribution(s)", #items))
				end
				State.refresh_mounts()
			end)
		end,
	})

	tern.command({
		id = "copy-path",
		title = "WSL: Copy focused path as…",
		icon = "file",
		run = function(cx)
			local pane = focused_pane(cx)
			local cwd = pane and pane.cwd or nil
			if cwd == nil or cwd == "" then
				cx:toast("error", "WSL", "This pane has no directory")
				return
			end
			local items: { PickItem } = {
				{ label = "Linux path", detail = "for commands inside WSL", icon = "terminal", value = "linux" },
				{ label = "Windows path", detail = "for Explorer and Windows programs", icon = "file", value = "windows" },
			}
			cx:pick({ placeholder = "Copy as", icon = "file", items = items }):next(function(item, _err, cx2)
				if item == nil or cx2 == nil then
					return
				end
				local unc_distro = Path.wsl_unc(cwd)
				local distro = unc_distro or State.default_distro()
				local converted: string?
				local mount = State.mount(distro)
				if item.value == "linux" then
					converted = Path.win_to_wsl(cwd, mount.root)
				else
					converted = Path.wsl_to_win(cwd, distro, mount.root, mount.enabled)
				end
				if converted == nil then
					cx2:toast("error", "WSL", "Could not convert this path", cwd)
					return
				end
				cx2:copy(converted)
				cx2:toast("success", "Copied", converted)
			end)
		end,
	})

	tern.command({
		id = "dashboard",
		title = "WSL: Open dashboard",
		icon = "terminal",
		run = function(cx)
			cx:new_block("wsl.distros")
		end,
	})
	-- Routing: turn Linux paths from WSL panes into paths Windows can open,
	-- and leave everything else to Tern.
	local function pane_by_id(cx: WindowCx, id: number?): PaneInfo?
		if id == nil then
			return nil
		end
		for _, p in cx.session:panes() do
			if p.pane == id then
				return p
			end
		end
		return nil
	end

	local function is_wsl_pane(p: PaneInfo?): boolean
		if p == nil then
			return false
		end
		if p.program ~= nil then
			local base = string.lower(string.match(p.program, "[^\\/]+$") or p.program)
			if base == "wsl.exe" then
				return true
			end
		end
		if p.cwd ~= nil then
			if string.sub(p.cwd, 1, 1) == "/" then
				return true
			end
			if Path.wsl_unc(p.cwd) ~= nil then
				return true
			end
		end
		return false
	end

	local function host_is_local(cx: WindowCx, name: string?): boolean
		if name == nil then
			return cx.hosts:current().kind == "local"
		end
		for _, h in cx.hosts:list() do
			if h.name == name then
				return h.kind == "local"
			end
		end
		return cx.hosts:current().kind == "local"
	end

	local function distro_for(cx: WindowCx, pane: number?, path: string?): string?
		local known = State.pane_distro(pane)
		if known ~= nil then
			return known
		end
		if path ~= nil then
			local from_unc = Path.wsl_unc(path)
			if from_unc ~= nil then
				return from_unc
			end
		end
		local p = pane_by_id(cx, pane)
		if p ~= nil and p.cwd ~= nil then
			local from_pane = Path.wsl_unc(p.cwd)
			if from_pane ~= nil then
				return from_pane
			end
		end
		return State.default_distro()
	end

	local function drive_path(path: string, mount: State.Mount): boolean
		if not mount.enabled then
			return false
		end
		local root = mount.root
		if string.sub(path, 1, #root + 1) ~= root .. "/" then
			return false
		end
		local rest = string.sub(path, #root + 2)
		return string.match(rest, "^[A-Za-z]/") ~= nil or string.match(rest, "^[A-Za-z]$") ~= nil
	end

	local function wsl_context(cx: WindowCx, pane: number?, path: string): boolean
		if State.pane_distro(pane) ~= nil then
			return true
		end
		if is_wsl_pane(pane_by_id(cx, pane)) then
			return true
		end
		return drive_path(path, State.mount(distro_for(cx, pane, path)))
	end

	tern.route.open(function(req: OpenRequest, cx: WindowCx): RouteDecision?
		if not host_is_local(cx, req.host) then
			return nil
		end
		if not Path.is_linux(req.path) then
			return nil
		end
		local pane = cx.session:focused()
		if not wsl_context(cx, pane, req.path) then
			return nil
		end
		local distro = distro_for(cx, pane, req.path)
		local mount = State.mount(distro)
		local target = Path.wsl_to_win(req.path, distro, mount.root, mount.enabled)
		if target == nil then
			return nil
		end
		return { path = target }
	end)

	tern.route.link(function(link: LinkRequest, cx: WindowCx): RouteDecision?
		if cx.hosts:current().kind ~= "local" then
			return nil
		end
		local encoded = string.match(link.url, "^tern%-wsl://open/([A-Za-z0-9_%-=]+)$")
		if encoded ~= nil then
			local ok, name = pcall(tern.base64.decode, encoded)
			if ok and type(name) == "string" and name ~= "" then
				open_wsl(cx, name, "tab")
				return { handled = true }
			end
		end
		local path = Path.file_url_path(link.url)
		if path == nil or not Path.is_linux(path) then
			return nil
		end
		if not wsl_context(cx, link.pane, path) then
			return nil
		end
		local distro = distro_for(cx, link.pane, path)
		local mount = State.mount(distro)
		local target = Path.wsl_to_win(path, distro, mount.root, mount.enabled)
		if target == nil then
			return nil
		end
		local decision: RouteDecision = { path = target }
		if link.mods.alt then
			decision.how = "beside"
		end
		return decision
	end)

	-- A WSL shell started by hand (PowerShell: wsl.exe) is a child process,
	-- not a native WSL pane. Remember it and offer to reopen it natively.
	local non_shell: { string } = {
		"--shutdown", "--status", "--list", "-l", "--terminate", "-t",
		"--set-default", "--import", "--export", "--unregister",
		"--mount", "--unmount", "--update", "--install", "--help", "--version",
	}

	local nested: { [number]: boolean } = {}

	tern.on("command_started", function(ev, cx)
		local line = string.match(string.lower(ev.line), "^%s*(.-)%s*$") or ""
		local rest = string.match(line, "^wsl%.exe%s+(.*)$") or string.match(line, "^wsl%s+(.*)$")
		if rest == nil then
			if line == "wsl" or line == "wsl.exe" then
				rest = ""
			else
				return
			end
		end
		for _, flag in non_shell do
			if string.sub(rest, 1, #flag) == flag then
				return
			end
		end
		if not nested[ev.pane] then
			nested[ev.pane] = true
			cx:toast("info", "WSL detected", "Run “WSL: Open native WSL pane here” to upgrade.")
		end
	end)

	tern.on("pane_closed", function(ev)
		nested[ev.pane] = nil
	end)

	tern.command({
		id = "native-here",
		title = "WSL: Open native WSL pane here",
		icon = "terminal",
		available = function(cx)
			local id = cx.session:focused()
			return id ~= nil and nested[id] == true and pane_by_id(cx, id) ~= nil
		end,
		run = function(cx)
			local id = cx.session:focused()
			if id == nil then
				return
			end
			local distro = distro_for(cx, id, nil)
			nested[id] = nil
			open_wsl(cx, distro, "tab")
		end,
	})

	-- Chrome: say which distro a WSL tab or the focused WSL pane belongs to.
	local function wsl_label(program: string, cwd: string, pane: number?): string?
		local distro = State.pane_distro(pane)
		if distro ~= nil then
			return distro
		end
		local from_cwd = Path.wsl_unc(cwd)
		if from_cwd ~= nil then
			return from_cwd
		end
		local base = string.lower(string.match(program, "[^\\/]+$") or program)
		if base == "wsl.exe" then
			return State.default_distro() or "WSL"
		end
		return nil
	end

	tern.chrome.tab_title(function(tab: TabInfo): string?
		if tab.name ~= nil then
			return nil -- keep names the user gave
		end
		local label = wsl_label(tab.program, tab.cwd or "", tab.pane)
		if label == nil then
			return nil
		end
		local base = tab.title
		if base == "" then
			base = tab.cwd or ""
		end
		if base == "" then
			return "WSL · " .. label
		end
		return "WSL · " .. label .. " · " .. base
	end)

	tern.chrome.status(function(pane: StatusPaneInfo): { StatusSegment }?
		local label = wsl_label(pane.program, pane.cwd or "", pane.pane)
		if label == nil then
			return nil
		end
		return { { text = label, icon = "terminal", tone = "accent", command = "plugin.wsl.dashboard" } }
	end)
end
