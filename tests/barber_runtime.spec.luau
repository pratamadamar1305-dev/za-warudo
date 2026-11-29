-- SCRIPT_SOURCE is the actual standalone file, supplied by run_barber_tests.py.
-- Lightweight mocks validate our integration/lifecycle, not Roblox server behavior.
local baseEnvironment = getfenv()
local realLoadstring = loadstring
local passed, failed = 0, 0
local function eq(actual, expected, message)
	assert(actual == expected, (message or "Unexpected value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local function test(name, callback)
	local ok, err = pcall(callback)
	if ok then passed = passed + 1; print("PASS runtime | " .. name)
	else failed = failed + 1; print("FAIL runtime | " .. name .. " | " .. tostring(err)) end
end
local function signal()
	local event = { listeners = {} }
	function event:Connect(callback)
		local connection = { Connected = true, callback = callback }
		function connection:Disconnect() self.Connected = false end
		table.insert(self.listeners, connection)
		return connection
	end
	function event:Fire(...)
		for _, connection in ipairs(table.clone(self.listeners)) do
			if connection.Connected then connection.callback(...) end
		end
	end
	return event
end
local function vector(x, y, z)
	local value = { X = x or 0, Y = y or 0, Z = z or 0 }
	return setmetatable(value, {
		__sub = function(a, b) return vector(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end,
		__add = function(a, b) return vector(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end,
		__index = function(t, key) if key == "Magnitude" then return math.sqrt(t.X ^ 2 + t.Y ^ 2 + t.Z ^ 2) end end
	})
end
-- Minimal rigid transforms (yaw only) suffice for projection/lifecycle fixtures.
-- This is deliberately not a Roblox renderer or an order-schema emulator.
local function cframe(position, yaw)
	position, yaw = position or vector(), yaw or 0
	local frame = { Position = position }
	local cosine, sine = math.cos(yaw), math.sin(yaw)
	function frame:PointToWorldSpace(point)
		return position + vector(cosine * point.X + sine * point.Z, point.Y, -sine * point.X + cosine * point.Z)
	end
	function frame:PointToObjectSpace(point)
		local delta = point - position
		return vector(cosine * delta.X - sine * delta.Z, delta.Y, sine * delta.X + cosine * delta.Z)
	end
	return frame
end
local inheritance = {
	Part = { BasePart = true }, MeshPart = { BasePart = true },
	TextButton = { GuiButton = true, GuiObject = true }, ImageButton = { GuiButton = true, GuiObject = true },
	TextLabel = { GuiObject = true }, Frame = { GuiObject = true }, CanvasGroup = { GuiObject = true },
	ScrollingFrame = { GuiObject = true }, ViewportFrame = { GuiObject = true }
}
local function instance(class, name, parent)
	local data = {
		ClassName = class, Name = name or class, Parent = nil, children = {}, attributes = {},
		Visible = true, Enabled = true, Active = true, Interactable = true, AbsoluteSize = class == "ScreenGui" and vector(1280, 720) or vector(100, 30),
		AbsolutePosition = vector(), AbsoluteRotation = 0, Size = vector(2, 2, 2), CFrame = cframe(), TextTransparency = 0, ClipsDescendants = false,
		CanCollide = true, Position = vector(), WorldPosition = vector(), Text = "", ActionText = "", ObjectText = "",
		MaxActivationDistance = 10, Health = 100, WalkSpeed = 16, GroupTransparency = 0,
		Activated = signal(), MouseButton1Click = signal(), OnClientEvent = signal(), scans = 0
	}
	local methods = {}
	function methods:IsA(wanted) return wanted == class or wanted == "Instance" or (inheritance[class] and inheritance[class][wanted]) == true end
	function methods:GetAttribute(key) return data.attributes[key] end
	function methods:GetAttributes() return table.clone(data.attributes) end
	function methods:SetAttribute(key, value) data.attributes[key] = value end
	function methods:GetChildren() return table.clone(data.children) end
	function methods:GetDescendants()
		data.scans = data.scans + 1
		local result = {}
		local function visit(node)
			for _, child in ipairs(node:GetChildren()) do table.insert(result, child); visit(child) end
		end
		visit(self)
		return result
	end
	function methods:FindFirstChild(wanted, recursive)
		for _, child in ipairs(data.children) do if child.Name == wanted then return child end end
		if recursive then for _, child in ipairs(data.children) do local result = child:FindFirstChild(wanted, true); if result then return result end end end
		return nil
	end
	function methods:FindFirstChildOfClass(wanted)
		for _, child in ipairs(data.children) do if child:IsA(wanted) then return child end end
		return nil
	end
	function methods:FindFirstAncestorOfClass(wanted)
		local node = self.Parent
		while node do if node:IsA(wanted) then return node end; node = node.Parent end
		return nil
	end
	function methods:IsDescendantOf(ancestor)
		local node = self.Parent
		while node do if node == ancestor then return true end; node = node.Parent end
		return false
	end
	function methods:GetFullName() return (self.Parent and self.Parent:GetFullName() .. "." or "") .. self.Name end
	function methods:GetPivot() return { Position = data.Position } end
	function methods:WaitForChild(wanted) return self:FindFirstChild(wanted) end
	function methods:ChangeState(state) data.lastState = state end
	function methods:Destroy()
		data.destroyed = true
		for _, child in ipairs(self:GetChildren()) do child:Destroy() end
		self.Parent = nil
	end
	local object = setmetatable({}, {
		__index = function(_, key) return methods[key] or data[key] end,
		__newindex = function(self, key, value)
			if key == "Parent" then
				if data.Parent then
					for i, child in ipairs(data.Parent.children) do if child == self then table.remove(data.Parent.children, i); break end end
				end
				data.Parent = value
				if value then table.insert(value.children, self) end
			else data[key] = value end
		end
	})
	if parent then object.Parent = parent end
	return object
end

-- Small deterministic serializer so diagnostics tests examine real fields,
-- rather than passing with an always-{} mock that hides adapter failures.
local function json(value)
	local kind = type(value)
	if kind == "string" then return string.format("%q", value) end
	if kind == "number" or kind == "boolean" then return tostring(value) end
	if kind == "nil" then return "null" end
	assert(kind == "table", "unexpected report value: " .. kind)
	local items = {}
	for key, child in pairs(value) do table.insert(items, json(tostring(key)) .. ":" .. json(child)) end
	table.sort(items)
	return "{" .. table.concat(items, ",") .. "}"
end

local function fixture(options)
	options = options or {}
	local f = { time = 0, remoteCalls = {}, prompts = {}, signals = {}, logs = {}, threads = {}, httpRequests = 0, serviceCalls = 0, elements = {}, uiDestroyed = 0 }
	f.game = instance("DataModel", "game")
	f.game.PlaceId = options.wrongGame and 1 or 129516203408961
	f.workspace = instance("Workspace", "Workspace", f.game)
	f.workspace.DescendantAdded, f.workspace.DescendantRemoving = signal(), signal()
	f.camera = instance("Camera", "Camera", f.workspace)
	f.camera.CFrame, f.camera.FieldOfView = cframe(vector(0, 1, -10), math.pi), 90
	f.camera.WorldToViewportPoint = function(self, point)
		local value = self.CFrame:PointToObjectSpace(point)
		if value.Z >= -0.05 then return vector(0, 0, -1), false end
		local x, y = 640 + value.X / -value.Z * 360, 360 - value.Y / -value.Z * 360
		return vector(x, y, -value.Z), x >= 0 and x <= 1280 and y >= 0 and y <= 720
	end
	f.camera.WorldToScreenPoint = f.camera.WorldToViewportPoint
	f.workspace.CurrentCamera = f.camera
	f.workspace.Raycast = function(_, origin, direction, params)
		f.raycasts = (f.raycasts or 0) + 1; f.lastRaycastParams = params
		return f.raycastHit
	end
	f.rs = instance("ReplicatedStorage", "ReplicatedStorage", f.game)
	f.players = instance("Players", "Players", f.game)
	f.player = instance("Player", "LocalPlayer", f.players); f.player.UserId = 123; f.player.Idled = signal()
	f.players.LocalPlayer = f.player
	f.otherPlayers = {}
	f.players.GetPlayerFromCharacter = function(_, model)
		return model == f.player.Character and f.player or f.otherPlayers[model]
	end
	f.playerGui = instance("PlayerGui", "PlayerGui", f.player)
	f.character = instance("Model", "Character", f.workspace)
	f.humanoid = instance("Humanoid", "Humanoid", f.character)
	f.root = instance("Part", "HumanoidRootPart", f.character); f.root.CanCollide = false
	f.torso = instance("Part", "Torso", f.character); f.torso.CanCollide = true
	f.player.Character = f.character
	f.stats = instance("Folder", "leaderstats", f.player)
	f.cash = instance("NumberValue", "Cash", f.stats); f.cash.Value = 10000
	f.clients = instance("IntValue", "Cuts", f.stats); f.clients.Value = 0
	f.hud = instance("ScreenGui", "CutHUD", f.playerGui); f.hud.Enabled = false
	f.lab = instance("Folder", "HairLab", f.rs)
	f.remotes = instance("Folder", "Remotes", f.lab)
	f.newCustomer = instance(options.wrongClass and "RemoteEvent" or "RemoteFunction", "NewCustomer", f.remotes)
	f.cutStart = instance("RemoteEvent", "CutStart", f.remotes)
	f.payCut = instance("RemoteEvent", "PayCut", f.remotes)
	f.tip = instance("RemoteFunction", "TipJar", f.remotes)
	f.nextCustomer = { token = 71, coop = true }
	f.newCustomer.InvokeServer = function()
		table.insert(f.remoteCalls, { name = "NewCustomer", at = f.time })
		if options.hangRequest then coroutine.yield() end
		return f.nextCustomer
	end
	for _, remote in ipairs({ f.cutStart, f.payCut }) do
		remote.FireServer = function(_, ...)
			table.insert(f.remoteCalls, { name = remote.Name, args = table.pack(...), at = f.time })
		end
	end
	f.tip.InvokeServer = function(_, ...)
		table.insert(f.remoteCalls, { name = "TipJar", args = table.pack(...), at = f.time })
		if options.hangTip then coroutine.yield() end
		return true
	end
	local distractor = instance("RemoteEvent", "CutHairChairClipTokUpgrade", f.rs)
	distractor.FireServer = function() error("Unknown remote must never be fired") end
	f.keys, f.holds = {}, {}
	f.guiService = { MenuIsOpen = false, SelectedObject = nil }
	f.keyInput = { SendKeyEvent = function(_, down, key)
		table.insert(f.keys, { down = down, key = key, at = f.time })
		if options.keyError == (down and "down" or "up") then error("virtual input rejected " .. tostring(down)) end
		if down then
			assert(f.cutActive, "Return outside actual cut fixture")
			-- This simulates the separate public profile's native Return binding;
			-- it is not a real Roblox keyboard/gameplay test.
			f.env.task.spawn(f.doneHandler)
		end
	end }
	f.runService = { Heartbeat = signal() }
	f.uis = { WindowFocused = signal(), WindowFocusReleased = signal(), JumpRequest = signal(), GetFocusedTextBox = function() return f.typing end }
	local services = {
		Players = f.players, ReplicatedStorage = f.rs, Workspace = f.workspace,
		RunService = f.runService, UserInputService = f.uis, GuiService = f.guiService,
		VirtualInputManager = options.virtualInput and f.keyInput or nil,
		HttpService = { JSONEncode = function(_, value) return json(value) end },
		VirtualUser = { CaptureController = function() end, ClickButton2 = function() f.afkClicks = (f.afkClicks or 0) + 1 end }
	}
	f.game.GetService = function(_, name) f.serviceCalls = f.serviceCalls + 1; assert(services[name], name); return services[name] end
	f.game.HttpGet = function() f.httpFallback = (f.httpFallback or 0) + 1; if options.httpFails then error("offline") end; return "mock Rayfield" end
	-- Fabricated native module exports follow the independently observed public
	-- CutStation/ClipTok profile. They are not a capture from the live game.
	f.nativeCalls, f.requires = {}, 0
	f.clientFolder = instance("Folder", "Client", f.lab)
	f.cutModule = instance(options.wrongNativeClass and "Folder" or "ModuleScript", "CutStation", f.clientFolder)
	f.clipModule = instance("ModuleScript", "ClipTok", f.clientFolder)
	f.finishModule = instance("ModuleScript", "Finish", f.clientFolder)
	f.finishOpen = false; f.finishApi = { choose = function() end }
	f.doneFrame = instance("Frame", "Done", f.hud)
	f.doneButton = instance("TextButton", "Face", f.doneFrame); f.doneButton.Text = "Done"
	f.cutActive, f.videoOpen = false, false
	f.cutUi, f.videoUi = { done = f.doneFrame }, { ready = false, posted = false }
	local function record(kind)
		table.insert(f.nativeCalls, { kind = kind, at = f.time })
	end
	f.cutApi = {
		isActive = function() if options.nilInactive and not f.cutActive then return nil end; return f.cutActive end,
		ui = function() return f.cutUi end,
		autoPerfect = function()
			record("SOLVE")
			if options.hangSolver then coroutine.yield() end
			if options.solverError then error("native solver failed") end
			if options.solverFalse then return false end
		end
	}
	f.clipApi = {
		isOpen = function() return f.videoOpen end,
		ui = function() return f.videoUi end,
		_press = function(command)
			eq(command, "post"); record("POST")
			if options.autoPosted ~= false then f.videoUi.posted = true end
		end,
		_closeResults = function() record("CLOSE"); f.videoOpen = false end
	}
	f.coordinator = { nextCustomer = function()
		record("NEXT")
		if options.hangNext then coroutine.yield() end
		if options.autoCustomer ~= false then
			f.cutActive, f.hud.Enabled, f.videoOpen = true, true, false
			f.videoUi.ready, f.videoUi.posted = false, false
		end
	end }
	f.doneHandler = function()
		record("DONE")
		if options.yieldDone then
			f.doneThread, f.finishOpen = coroutine.running(), true
			coroutine.yield()
			f.finishOpen = false
		end
		if not options.holdResult then
			f.cutActive, f.hud.Enabled, f.videoOpen = false, false, true
			f.videoUi.ready, f.videoUi.posted = true, false
			f.clients.Value = f.clients.Value + 1
		end
	end
	f.doneButton.Activated:Connect(f.doneHandler)
	local tab = {}
	f.tabs = {}
	function tab:CreateSection() end
	function tab:CreateTab(name)
		local created = setmetatable({ name = name }, { __index = tab })
		f.tabs[name] = created
		return created
	end
	local function element(settings, tabName, kind)
		local result = { settings = settings, CurrentValue = settings.CurrentValue, tab = tabName, kind = kind }
		function result:Set(value)
			if type(value) == "table" and value.Content then self.settings = value
			else self.CurrentValue = value; if settings.Callback then settings.Callback(value) end end
		end
		if settings.Flag then f.elements[settings.Flag] = result end
		if settings.Name then f.elements[settings.Name] = result end
		if settings.Title then f.elements[settings.Title] = result end
		if options.initialCallbacks and settings.Callback and settings.CurrentValue ~= nil then settings.Callback(settings.CurrentValue) end
		return result
	end
	function tab:CreateToggle(settings) return element(settings, self.name, "toggle") end
	function tab:CreateSlider(settings) return element(settings, self.name, "slider") end
	function tab:CreateButton(settings) return element(settings, self.name, "button") end
	function tab:CreateParagraph(settings) return element(settings, self.name, "paragraph") end
	f.rayfield = { CreateWindow = function() return tab end, Destroy = function() f.uiDestroyed = f.uiDestroyed + 1 end }
	f.shared = options.shared or {}
	local osMock = table.clone(os); osMock.clock = function() return f.time end
	f.env = setmetatable({
		game = f.game, shared = f.shared, os = osMock,
		typeof = function(value) if type(value) == "table" and value.ClassName and value.IsA then return "Instance" end; return typeof(value) end,
		warn = function(value) table.insert(f.logs, tostring(value)) end,
		print = function(value) table.insert(f.logs, tostring(value)) end,
		request = function()
			f.httpRequests = f.httpRequests + 1
			if options.httpFails then error("offline") end
			return { StatusCode = 200, Body = "mock Rayfield" } -- no Success field, like some executors
		end,
		require = function(module)
			f.requires = f.requires + 1
			if options.hangRequire then coroutine.yield() end
			if module == f.cutModule then return f.cutApi end
			if module == f.clipModule then if options.hangClip then coroutine.yield() end; return f.clipApi end
			if module == f.finishModule then if options.hangFinish then coroutine.yield() end; return f.finishApi end
			error("Unexpected module require")
		end,
		debug = {
			getupvalue = function(fn, index)
				local value
				if fn == f.finishApi.choose and index == 11 then value = f.finishOpen
				elseif fn == f.clipApi._press and index == 2 and not options.noBridge then value = f.coordinator
				elseif fn == f.doneHandler and index == 1 then value = false
				elseif fn == f.doneHandler and index == 2 then value = f.doneHandler end
				if options.luaUpvalues then return "slot", value end
				return value
			end,
			getinfo = function(fn) return { nups = fn == f.doneHandler and 2 or 0 } end
		},
		loadstring = function() return function() return f.rayfield end end,
		firesignal = function(event) table.insert(f.signals, event); event:Fire() end,
		fireproximityprompt = function(prompt) table.insert(f.prompts, prompt) end,
		firetouchinterest = function(_, _, phase) f.touchCount = (f.touchCount or 0) + 1; f.lastTouchPhase = phase end,
		setclipboard = function(text) f.clipboard = text end,
		Instance = { new = function(class) return instance(class) end },
		UDim2 = { fromOffset = function(...) return { ... } end, new = function(...) return { ... } end },
		Color3 = { new = function(...) return { ... } end, fromRGB = function(...) return { ... } end },
		Vector2 = { new = vector }, Vector3 = { new = vector }, RaycastParams = { new = function() return {} end },
		Enum = { KeyCode = { Return = "Return" }, HumanoidStateType = { Jumping = "Jumping" }, AutomaticSize = { Y = "Y" },
			TextXAlignment = { Left = "Left" }, TextYAlignment = { Top = "Top" }, ScreenInsets = { None = "None" },
			HighlightDepthMode = { Occluded = "Occluded" }, RaycastFilterType = { Exclude = "Exclude" } },
		task = {
			spawn = function(callback)
				local thread = coroutine.create(callback); table.insert(f.threads, thread)
				local ok, err = coroutine.resume(thread); assert(ok, err); return thread
			end,
			cancel = function(thread) if coroutine.status(thread) ~= "dead" then coroutine.close(thread) end end,
			wait = function(dt)
				if options.pauseInput then f.inputWait, f.inputThread = dt, coroutine.running(); coroutine.yield(); return dt end
				f.time = f.time + (dt or 0.03); return dt
			end
		}
	}, { __index = baseEnvironment })
	if options.noFireSignal then
		f.env.firesignal = nil
		if not options.noConnections then
			f.env.getconnections = function(event)
				if event == f.doneButton.Activated then return { { Function = f.doneHandler, Enabled = true } } end
				return {}
			end
		end
	end
	function f.nativeCount(kind)
		local count = 0; for _, call in ipairs(f.nativeCalls) do if call.kind == kind then count = count + 1 end end
		return count
	end
	function f.start()
		local chunk, err = realLoadstring(SCRIPT_SOURCE, "BarberEmpire.lua"); assert(chunk, err)
		setfenv(chunk, f.env); f.script = chunk(); return f.script
	end
	function f.tick(dt) f.time = f.time + (dt or 0.1); f.runService.Heartbeat:Fire() end
	function f.toCutting()
		f.cutActive, f.hud.Enabled = true, true
		f.script.setAutoCut(true); for _ = 1, 7 do f.tick() end
		eq(f.script.controller.phase, "CUTTING"); eq(f.nativeCount("SOLVE"), 1)
	end
	function f.makeStrand(model, region, tool, guard, position, current, target)
		local strand = instance("Part", "Hair", model)
		strand.Position = position or vector(0, 1.4, 0)
		strand:SetAttribute("Region", region or "top"); strand:SetAttribute("RequiredTool", tool or "Scissors")
		if guard ~= nil then strand:SetAttribute("RequiredGuard", guard) end
		strand:SetAttribute("CurrentLength", current or 3); strand:SetAttribute("TargetLength", target or 2)
		return strand
	end
	function f.makePrompt(action, object, cost, owner, position, asAttachment)
		local part = instance("Part", "Station", f.workspace); part.Position = position or vector(3, 0, 0)
		if owner ~= nil then part:SetAttribute("OwnerUserId", owner) end
		local parent = part
		if asAttachment then parent = instance("Attachment", "PromptAttachment", part); parent.WorldPosition = part.Position end
		local prompt = instance("ProximityPrompt", "Action", parent)
		prompt.ActionText, prompt.ObjectText = action, object
		prompt.HoldDuration = options.holdDuration or 0
		prompt.InputHoldBegin = function()
			table.insert(f.holds, { kind = "begin", prompt = prompt, at = f.time })
			prompt.beganAt = f.time
		end
		prompt.InputHoldEnd = function()
			table.insert(f.holds, { kind = "end", prompt = prompt, at = f.time })
			if prompt.beganAt and f.time - prompt.beganAt >= prompt.HoldDuration then f.cutActive, f.hud.Enabled = true, true end
		end
		if cost ~= nil then prompt:SetAttribute("CashCost", cost) end
		f.workspace.DescendantAdded:Fire(prompt)
		return prompt, part
	end
	function f.makePost(text, screenName, hiddenParent)
		local screen = instance("ScreenGui", screenName or "ClipTok", f.playerGui)
		local parent = instance("Frame", "Result", screen); parent.Visible = not hiddenParent
		local button = instance("TextButton", "Face", parent); button.Text = text or "Post Video"
		return button, screen, parent
	end
	function f.makeOrder(text, name)
		local label = instance("TextLabel", name or "Order", f.hud); label.Text = text
		f.hud.Enabled = true
		return label
	end
	function f.makeCustomer(options)
		options = options or {}
		local model = instance("Model", options.name or "Customer", options.parent or f.workspace)
		model:SetAttribute("IsCustomer", true)
		if options.owner ~= false then model:SetAttribute("OwnerUserId", options.owner or 123) end
		local humanoid = instance("Humanoid", "Humanoid", model)
		if options.seated ~= false then model:SetAttribute("State", "inChair") end
		local head = instance("Part", "Head", model)
		head.Position = options.position or vector()
		head.CFrame = cframe(head.Position, options.yaw)
		if head:IsDescendantOf(f.workspace) then f.workspace.DescendantAdded:Fire(head) end
		local reference
		if options.bind ~= false then
			reference = instance("ObjectValue", options.referenceName or "Customer", f.hud); reference.Value = model
		end
		return model, head, reference, humanoid
	end
	function f.guideObjects(name, class)
		local gui = f.playerGui:FindFirstChild("BarberEmpireManualGuide")
		local found = {}
		if gui then
			for _, object in ipairs(gui:GetDescendants()) do
				if (not name or object.Name == name) and (not class or object:IsA(class)) then table.insert(found, object) end
			end
		end
		return found
	end
	function f.measuredManual(text)
		local model, head, reference = f.makeCustomer()
		local order = f.makeOrder(text or "Top scissors; Sides clippers guard #2; Hairline razor")
		f.makeStrand(model, "top", "Scissors", nil, vector(0, 1.4, 0))
		f.makeStrand(model, "left", "Clippers", 2, vector(-1.2, 0.2, 0))
		f.makeStrand(model, "right", "Clippers", 2, vector(1.2, 0.2, 0))
		f.makeStrand(model, "hairline", "Razor", nil, vector(0, 0.7, -1.2))
		f.script.setManualGuide(true); f.tick(0.5)
		return model, head, reference, order
	end
	function f.manual(text)
		local model, head, reference = f.makeCustomer()
		local order = f.makeOrder(text or "Top scissors; Sides clippers guard #2; Hairline razor")
		f.script.setManualGuide(true); f.tick(0.5)
		return model, head, reference, order
	end
	return f
end

test("wrong game has no side effects or old-instance detach", function()
	local oldDetached = false
	local f = fixture({ wrongGame = true, shared = { BarberEmpire = { detach = function() oldDetached = true end } } })
	eq(f.start(), nil); eq(f.serviceCalls, 0); eq(f.httpRequests, 0); eq(oldDetached, false)
end)
test("executor HTTP without Success=true still loads Rayfield", function()
	local f = fixture(); f.start(); eq(f.httpRequests, 1); eq(f.httpFallback, nil); eq(f.script.enabled, true); assert(f.elements.AutoCut)
end)
test("http_request alias works", function()
	local f = fixture(); f.env.http_request = f.env.request; f.env.request = nil
	f.start(); eq(f.httpRequests, 1); eq(f.httpFallback, nil)
end)
test("missing shared global no longer prevents initialization", function()
	local f = fixture(); f.env.shared = nil; f.start(); eq(f.script.enabled, true); eq(f.env.BarberEmpire, f.script)
end)
test("malformed old singleton cannot break initialization", function()
	local f = fixture({ shared = { BarberEmpire = { detach = 42 } } }); f.start(); eq(f.script.enabled, true)
end)
test("native single-toggle UI is available when Rayfield HTTP fails", function()
	local f = fixture({ httpFails = true }); f.start(); eq(f.script.enabled, true)
	local gui = f.playerGui:FindFirstChild("BarberEmpireFallback"); assert(gui)
	local toggle
	for _, child in ipairs(gui:GetDescendants()) do if child:IsA("TextButton") and child.Text == "Auto Cut: OFF" then toggle = child end end
	assert(toggle); toggle.Activated:Fire(); eq(f.script.autoCut, true)
	f.script.detach(); eq(gui.Parent, nil)
end)
test("native solver and original Done run once; raw token remotes are never used", function()
	local f = fixture(); f.start(); f.toCutting(); eq(#f.remoteCalls, 0)
	for _ = 1, 100 do f.tick(0.01) end; eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 0)
	f.tick(1.81); eq(f.nativeCount("DONE"), 1); eq(f.signals[1], f.doneButton.Activated); eq(#f.remoteCalls, 0)
	eq(f.script.controller.metrics.fiveStar, nil)
end)
test("wrong native ModuleScript class blocks with an actionable status", function()
	local f = fixture({ wrongNativeClass = true }); f.start(); f.script.setAutoCut(true)
	for _ = 1, 25 do f.tick(1) end
	eq(f.script.controller.phase, "BLOCKED"); eq(#f.remoteCalls, 0); eq(f.requires, 0)
	assert(f.script.getDiagnostics():find("MISSING_CUTSTATION", 1, true))
end)
test("unverified PayCut events no longer fabricate five-star counters", function()
	local f = fixture(); f.start(); f.toCutting(); f.tick(3)
	f.payCut.OnClientEvent:Fire({ token = 71, stars = 5 }); f.tick()
	eq(f.script.controller.metrics.fiveStar, nil); eq(#f.payCut.OnClientEvent.listeners, 0); eq(#f.remoteCalls, 0)
	eq(f.script.controller.metrics.completed, 1)
end)
test("unload cancels hanging module loading and disconnects owned callbacks", function()
	local f = fixture({ hangRequire = true }); f.start(); f.script.setAutoCut(true); f.tick(); f.tick()
	eq(f.script.controller.phase, "INITIALIZING"); eq(f.requires, 1)
	f.script.detach(); f.tick(20); eq(#f.remoteCalls, 0); eq(f.shared.BarberEmpire, nil); eq(f.uiDestroyed, 1)
	for _, listener in ipairs(f.runService.Heartbeat.listeners) do eq(listener.Connected, false) end
	for _, thread in ipairs(f.threads) do eq(coroutine.status(thread), "dead") end
	f.script.detach(); eq(f.uiDestroyed, 1)
end)
test("native solver timeout does not pile up work or call Done", function()
	local f = fixture({ hangSolver = true }); f.start(); f.cutActive = true; f.hud.Enabled = true; f.script.setAutoCut(true)
	for _ = 1, 7 do f.tick() end; f.tick(9)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 0)
	for _ = 1, 30 do f.tick(1) end; eq(f.nativeCount("SOLVE"), 1); eq(#f.remoteCalls, 0)
end)
test("noclip restores original collision flags including false HRP", function()
	local f = fixture(); f.start(); f.script.noclip = true; f.tick(); eq(f.root.CanCollide, false); eq(f.torso.CanCollide, false)
	f.script.noclip = false; f.tick(); eq(f.root.CanCollide, false); eq(f.torso.CanCollide, true)
	f.script.noclip = true; f.tick(); f.script.detach(); eq(f.root.CanCollide, false); eq(f.torso.CanCollide, true)
end)
test("default script does not overwrite game WalkSpeed", function()
	local f = fixture({ initialCallbacks = true }); f.humanoid.WalkSpeed = 24; f.start(); f.tick(); eq(f.script.walkSpeed, nil); eq(f.humanoid.WalkSpeed, 24)
	f.humanoid.WalkSpeed = 30; f.tick(); eq(f.humanoid.WalkSpeed, 30)
end)
test("custom WalkSpeed restores to original on unload", function()
	local f = fixture(); f.humanoid.WalkSpeed = 24; f.start(); f.script.walkSpeed = 50; f.tick(); eq(f.humanoid.WalkSpeed, 50)
	f.script.detach(); eq(f.humanoid.WalkSpeed, 24)
end)
test("cleanup doesn't overwrite newer game movement change", function()
	local f = fixture(); f.start(); f.script.walkSpeed = 50; f.tick(); f.humanoid.WalkSpeed = 8
	f.script.detach(); eq(f.humanoid.WalkSpeed, 8)
end)
test("no full Workspace scan on every heartbeat", function()
	local f = fixture(); f.start(); local before = f.workspace.scans
	for _ = 1, 200 do f.tick(0.01) end; eq(f.workspace.scans, before)
end)
test("hidden ancestors block GUI post, even when Button.Visible=true", function()
	local f = fixture(); f.start(); f.makePost("Post Video", "ClipTok", true)
	f.script.autoPostVideo = true; f.tick(2); eq(#f.signals, 0)
end)
test("disabled ScreenGui and inactive button are excluded", function()
	local f = fixture(); f.start(); local button, screen = f.makePost(); screen.Enabled = false
	f.script.autoPostVideo = true; f.tick(2); eq(#f.signals, 0)
	screen.Enabled = true; button.Active = false; f.tick(2); eq(#f.signals, 0)
end)
test("only one GUI event, never Click plus Activated", function()
	local f = fixture(); f.start(); local button = f.makePost()
	f.script.autoPostVideo = true; f.tick(2); eq(#f.signals, 1); eq(f.signals[1], button.Activated)
end)
test("unrelated/own GUI or generic finish buttons are not clicked", function()
	local f = fixture(); f.start(); f.makePost("Post Video", "Rayfield"); f.makePost("Finish", "CutHUD"); f.makePost("Post Video", "RandomShop")
	f.script.autoPostVideo = true; f.tick(2); eq(#f.signals, 0)
end)
test("nearby owned Attachment prompt works and obeys cash reserve", function()
	local f = fixture(); f.start(); local prompt = f.makePrompt("Refill", "Product", 8000, 123, vector(5, 0, 0), true)
	f.script.autoRestock, f.script.reserveCash = true, 3000; f.tick(2); eq(#f.prompts, 0)
	f.script.reserveCash = 2000; f.tick(2); eq(#f.prompts, 1); eq(f.prompts[1], prompt)
end)
test("unknown ownership and other player's prompts are skipped", function()
	local f = fixture(); f.start(); f.makePrompt("Refill", "Product", 1, 999); f.makePrompt("Refill", "Product", 1, nil)
	f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0)
end)
test("no fake range extension or world teleport", function()
	local f = fixture(); f.start(); f.makePrompt("Refill", "Product", 1, 123, vector(11, 0, 0))
	local originalPosition = f.root.Position; f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0); eq(f.root.Position, originalPosition)
end)
test("unknown prices and premium actions are not purchased", function()
	local f = fixture(); f.start(); f.makePrompt("Refill", "Product", nil, 123); f.makePrompt("Refill Robux", "Product", 1, 123)
	f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0)
end)
test("streamed-in prompts are indexed without world rescans", function()
	local f = fixture(); f.start(); local prompt = f.makePrompt("Sweep", "Floor hair", nil, 123)
	f.script.autoSweep = true; f.tick(2); eq(f.prompts[1], prompt)
	f.workspace.DescendantRemoving:Fire(prompt); prompt.Parent = nil; f.tick(2); eq(#f.prompts, 1)
end)
test("infinite jump respects chat focus and window focus", function()
	local f = fixture(); f.start(); f.script.infiniteJump = true; f.typing = {}; f.uis.JumpRequest:Fire(); eq(f.humanoid.lastState, nil)
	f.typing = nil; f.uis.WindowFocusReleased:Fire(); f.uis.JumpRequest:Fire(); eq(f.humanoid.lastState, nil)
	f.uis.WindowFocused:Fire(); f.uis.JumpRequest:Fire(); eq(f.humanoid.lastState, "Jumping")
end)
test("Main report contains native binding and worker evidence but no token values", function()
	local f = fixture(); f.nextCustomer.token = 1234567890123; f.start(); f.toCutting()
	local text = f.script.getDiagnostics()
	assert(text:find("Engine=native-client", 1, true)); assert(text:find("Heartbeat=7", 1, true))
	assert(text:find("HairLab.Client.CutStation=ModuleScript", 1, true)); eq(text:find("1234567890123", 1, true), nil)
	f.elements["Salin Laporan Auto Cut"].settings.Callback(); assert(f.clipboard); eq(#f.remoteCalls, 0)
end)
test("auxiliary spending is paused while a cut is active", function()
	local f = fixture(); f.start(); f.makePrompt("Upgrade", "Chair", 1, 123)
	f.script.autoUpgradeChair = true; f.toCutting(); f.tick(1.6); eq(#f.prompts, 0)
end)
test("parent premium currency overrides a misleading CashCost", function()
	local f = fixture(); f.start(); local _, part = f.makePrompt("Refill", "Product", 1, 123)
	part:SetAttribute("Currency", "Robux"); f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0)
end)
test("Attachment wrapper cannot hide a premium currency declaration", function()
	local f = fixture(); f.start(); local _, part = f.makePrompt("Refill", "Product", 1, 123, vector(3, 0, 0), true)
	part:SetAttribute("Currency", "Robux"); f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0)
end)
test("generic Price attribute requires an explicit cash currency", function()
	local f = fixture(); f.start(); local prompt = f.makePrompt("Refill", "Product", nil, 123)
	prompt:SetAttribute("Price", 100); f.script.autoRestock = true; f.tick(2); eq(#f.prompts, 0)
	prompt:SetAttribute("Currency", "Cash"); f.tick(2); eq(f.prompts[1], prompt)
end)
test("standalone tip collection binds exact protocol without starting a cut", function()
	local f = fixture(); f.start(); f.script.autoCollect = true; f.tick(2)
	eq(#f.remoteCalls, 1); eq(f.remoteCalls[1].name, "TipJar"); eq(f.remoteCalls[1].args[1], "collect")
end)
test("hanging TipJar is quarantined, not invoked repeatedly", function()
	local f = fixture({ hangTip = true }); f.start(); f.script.autoCollect = true; f.tick(2); f.tick(9)
	for _ = 1, 20 do f.tick(2) end
	eq(#f.remoteCalls, 1); eq(f.remoteCalls[1].name, "TipJar")
	for _, thread in ipairs(f.threads) do eq(coroutine.status(thread), "dead") end
end)
test("programmatic toggle changes are reflected by Rayfield", function()
	local f = fixture(); f.start(); f.script.setAutoCut(true); eq(f.elements.AutoCut.CurrentValue, true)
	f.script.setAutoCut(false); eq(f.elements.AutoCut.CurrentValue, false)
end)
test("WalkSpeed slider can return to its initial value", function()
	local f = fixture(); f.start(); f.elements.WalkSpeed:Set(40); f.tick(); eq(f.humanoid.WalkSpeed, 40)
	f.elements.WalkSpeed:Set(16); f.tick(); eq(f.humanoid.WalkSpeed, 16)
end)
test("detached/replaced native modules are not used through stale references", function()
	local f = fixture(); f.start(); f.toCutting(); f.lab.Parent = nil; f.tick(3)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0); eq(#f.remoteCalls, 0)
end)
test("re-execution cleans the old UI and connections", function()
	local f = fixture(); f.start(); local first = f.script; f.start()
	eq(first.enabled, false); eq(first.controller.alive, false); eq(f.uiDestroyed, 1)
	local active = 0
	for _, listener in ipairs(f.runService.Heartbeat.listeners) do if listener.Connected then active = active + 1 end end
	eq(active, 1); eq(f.shared.BarberEmpire, f.script)
end)
test("getgenv provides singleton storage when shared is absent", function()
	local f = fixture(); local env = {}; f.env.shared = nil; f.env.getgenv = function() return env end
	f.start(); eq(env.BarberEmpire, f.script); local old = f.script; f.start(); eq(old.enabled, false)
end)
test("HTTP string status codes are accepted", function()
	local f = fixture(); f.env.request = function() return { StatusCode = "200", Body = "mock Rayfield" } end
	f.start(); eq(f.httpFallback, nil); assert(f.elements.AutoCut)
end)
test("wrongly typed request global falls back to http_request", function()
	local f = fixture(); f.env.http_request = f.env.request; f.env.request = {}
	f.start(); eq(f.httpRequests, 1); eq(f.httpFallback, nil)
end)
test("hung Rayfield initialization uses fallback and cancels the loader", function()
	local f = fixture(); f.env.loadstring = function() return function() coroutine.yield(); return f.rayfield end end
	f.start(); eq(f.script.enabled, true); assert(f.playerGui:FindFirstChild("BarberEmpireFallback"))
	for _, thread in ipairs(f.threads) do eq(coroutine.status(thread), "dead") end
end)
test("rescan requires OFF and a genuinely closed native session, not just disabled HUD", function()
	local f = fixture(); f.start(); f.script.setAutoCut(true); f.script.retry(); eq(f.script.controller.phase, "DISCOVER")
	f.toCutting(); f.script.setAutoCut(false); f.hud.Enabled = false; f.script.retry(); eq(f.script.controller.phase, "CUTTING")
	f.cutActive = false; f.script.retry(); eq(f.script.controller.phase, "DISCOVER")
end)
test("re-execution during an active cut blocks instead of creating a replacement", function()
	local f = fixture(); f.start(); f.toCutting(); local old = f.script; f.start()
	eq(old.enabled, false); eq(f.script.controller.phase, "BLOCKED")
	f.script.setAutoCut(true); f.tick(20); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("NEXT"), 0); eq(#f.remoteCalls, 0)
end)
test("same-engine rerun preserves observation counters, not fake rating receipts", function()
	local f = fixture(); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick()
	eq(f.script.controller.metrics.completed, 1); eq(f.nativeCount("POST"), 1)
	f.script.setAutoCut(false); f.start(); eq(f.script.controller.metrics.completed, 1); eq(f.script.controller.metrics.fiveStar, nil)
	eq(f.nativeCount("DONE"), 1); eq(#f.remoteCalls, 0)
end)

-- Manual integration fixtures are fabricated data shapes, not captured game data.
test("Manual tab has exactly one toggle, default OFF", function()
	local f = fixture({ initialCallbacks = true }); f.start(); assert(f.tabs.Manual)
	eq(f.script.manualGuide, false); eq(f.elements.ManualGuide.CurrentValue, false)
	local count, seen = 0, {}
	for _, element in pairs(f.elements) do
		if element.tab == "Manual" and element.kind == "toggle" and not seen[element] then count = count + 1; seen[element] = true end
	end
	eq(count, 1); eq(f.elements.ManualGuide.tab, "Manual"); eq(f.script.manualController.plan.state, "OFF")
end)
test("enable before service waits with no game actions or AFK click", function()
	local f = fixture(); f.start(); f.elements.ManualGuide:Set(true); f.tick(2); f.player.Idled:Fire()
	eq(f.script.manualController.plan.state, "WAIT_CUSTOMER"); eq(#f.remoteCalls, 0); eq(#f.signals, 0); eq(#f.prompts, 0); eq(f.afkClicks, nil)
	assert(f.playerGui:FindFirstChild("BarberEmpireManualGuide")); eq(f.elements.ManualGuide.CurrentValue, true)
end)
test("text-only orders do not get guessed head-area markers", function()
	local f = fixture(); f.start(); f.manual()
	eq(f.script.manualController.plan.state, "TARGET_UNAVAILABLE"); eq(#f.guideObjects("StrandMarker"), 0)
	eq(#f.guideObjects(nil, "Highlight"), 0)
	local text = f.guideObjects("Instructions")[1].Text
	assert(text:find("Scissors", 1, true)); assert(text:find("Razor", 1, true)); assert(text:find("Guard #2", 1, true))
end)
test("manual guidance never equips, cuts, pays, posts or buys", function()
	local f = fixture(); f.start(); local tool = instance("Tool", "Razor", f.character)
	f.script.autoRestock, f.script.autoCollect, f.script.autoPostVideo = true, true, true
	f.makePrompt("Refill", "Product", 1, 123); f.makePost()
	f.manual(); for _ = 1, 50 do f.tick(0.1) end; f.player.Idled:Fire()
	eq(#f.remoteCalls, 0); eq(#f.prompts, 0); eq(#f.signals, 0); eq(f.afkClicks, nil); eq(tool.Parent, f.character)
end)
test("auxiliary actions pause even while Manual is waiting for a customer", function()
	local f = fixture(); f.start(); f.makePrompt("Refill", "Product", 1, 123)
	f.script.autoRestock = true; f.script.setManualGuide(true); f.tick(2); eq(#f.prompts, 0)
	f.script.setManualGuide(false); f.tick(2); eq(#f.prompts, 1)
end)
test("idle Auto Cut turns OFF when Manual is enabled", function()
	local f = fixture(); f.start(); f.script.setAutoCut(true); eq(f.script.autoCut, true)
	eq(f.script.setManualGuide(true), true); eq(f.script.autoCut, false); eq(f.elements.AutoCut.CurrentValue, false)
	f.tick(3); eq(#f.remoteCalls, 0)
end)
test("Manual selection pauses an active or paused cut without rejecting read-only handoff", function()
	local f = fixture(); f.start(); f.toCutting()
	eq(f.script.setManualGuide(true), true); eq(f.script.manualGuide, true); eq(f.elements.ManualGuide.CurrentValue, true)
	eq(f.script.autoCut, false); f.tick(10); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("SOLVE"), 1)
	f.script.setManualGuide(false); f.script.setAutoCut(false); eq(f.script.setManualGuide(true), true); eq(#f.remoteCalls, 0)
end)
test("Auto timeout remains blocked but Manual can be selected without resetting Auto", function()
	local f = fixture({ hangRequire = true }); f.start(); f.script.setAutoCut(true); f.tick(); f.tick(); f.tick(9)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.script.setManualGuide(true), true)
	eq(f.script.autoCut, false); f.tick(); eq(f.script.controller.phase, "BLOCKED"); eq(f.script.manualGuide, true)
	eq(f.nativeCount("NEXT"), 0); eq(f.nativeCount("DONE"), 0)
end)
test("Manual can be selected after observed completion before Next is dispatched", function()
	local f = fixture(); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick()
	eq(f.script.controller.phase, "WAIT_NEXT"); assert(f.script.setManualGuide(true))
	local before = f.nativeCount("NEXT"); f.tick(20); eq(f.nativeCount("NEXT"), before); eq(f.script.autoCut, false)
end)
test("choosing Auto Cut clears Manual and processes the already-active haircut", function()
	local f = fixture(); f.start(); f.manual(); f.cutActive = true; f.script.setAutoCut(true)
	eq(f.script.manualGuide, false); eq(f.elements.ManualGuide.CurrentValue, false)
	eq(f.playerGui:FindFirstChild("BarberEmpireManualGuide"), nil)
	for _ = 1, 7 do f.tick() end
	eq(f.script.controller.phase, "CUTTING"); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("NEXT"), 0); eq(#f.remoteCalls, 0)
end)
test("raw flags cannot run both modes on the same heartbeat", function()
	local f = fixture(); f.start(); f.script.manualGuide, f.script.autoCut = true, true; f.tick()
	eq(f.script.manualGuide, true); eq(f.script.autoCut, false); eq(f.script.controller.enabled, false); eq(#f.remoteCalls, 0)
end)
test("OFF immediately destroys guide GUI and all markers", function()
	local f = fixture(); f.start(); f.manual(); local gui = f.playerGui:FindFirstChild("BarberEmpireManualGuide")
	f.script.setManualGuide(false); eq(gui.Parent, nil); eq(#f.guideObjects(), 0); eq(f.elements.ManualGuide.CurrentValue, false)
end)
test("new order/customer replaces measured strands and their tool/guard binding", function()
	local f = fixture(); f.start(); local _, oldHead, reference, order = f.measuredManual()
	local model, head = f.makeCustomer({ bind = false, position = vector(3, 0, 0) })
	f.makeStrand(model, "top", "Razor"); f.makeStrand(model, "sides", "Clippers", 4)
	reference.Value, order.Text = model, "Top Razor; Sides Clippers guard #4"; f.tick(0.3)
	eq(f.script.manualController.plan.snapshot.head, head); assert(head ~= oldHead)
	local hasNewGuard = false
	for _, marker in ipairs(f.guideObjects("StrandMarker")) do
		eq(marker.Text:find("Scissors", 1, true), nil); eq(marker.Text:find("Clippers #2", 1, true), nil)
		hasNewGuard = hasNewGuard or marker.Text:find("Clippers #4", 1, true) ~= nil
	end
	assert(hasNewGuard)
end)
test("clipper missing guard visibly shows ? and zero cutting-location guesses", function()
	local f = fixture(); f.start(); f.manual("Sides Clippers")
	eq(f.script.manualController.plan.state, "PARTIAL"); eq(#f.guideObjects("StrandMarker"), 0)
	assert(f.guideObjects("Instructions")[1].Text:find("Guard ?", 1, true))
end)
test("readable order without a bound customer gives text only", function()
	local f = fixture(); f.start(); f.makeOrder("Top Scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.state, "PARTIAL"); eq(#f.guideObjects("StrandMarker"), 0)
	assert(f.guideObjects("Instructions")[1].Text:find("Scissors", 1, true))
end)
test("two owned seated customers never fall back to nearest", function()
	local f = fixture(); f.start(); f.makeCustomer({ bind = false }); f.makeCustomer({ bind = false, position = vector(1, 0, 0) })
	f.makeOrder("Top Scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.state, "PARTIAL"); eq(#f.guideObjects("StrandMarker"), 0)
end)
test("one owned seated customer works without a HUD reference, no world rescan", function()
	local f = fixture(); f.start(); local _, head = f.makeCustomer({ bind = false }); f.makeOrder("Top scissors")
	local scans = f.workspace.scans; f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, head); eq(f.workspace.scans, scans)
end)
test("unknown owner or unseated nearby NPC is not assumed to be the customer", function()
	local f = fixture(); f.start(); f.makeCustomer({ bind = false, owner = false }); f.makeCustomer({ bind = false, seated = false })
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, nil); eq(#f.guideObjects("StrandMarker"), 0)
end)
test("invalid explicit reference cannot silently choose a different valid NPC", function()
	local f = fixture(); f.start(); f.makeCustomer({ bind = false }); f.makeCustomer({ owner = 999 })
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, nil); eq(#f.guideObjects("StrandMarker"), 0)
end)
test("nil/unreplicated reference waits instead of binding a substitute", function()
	local f = fixture(); f.start(); f.makeCustomer({ bind = false }); instance("ObjectValue", "Customer", f.hud)
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, nil)
end)
test("a local or other player's character is never the guide target", function()
	local f = fixture(); f.start(); instance("Part", "Head", f.character)
	local reference = instance("ObjectValue", "Customer", f.hud); reference.Value = f.character
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5); eq(f.script.manualController.plan.snapshot.head, nil)
	local model = f.makeCustomer({ bind = false }); f.otherPlayers[model] = {}; reference.Value = model
	f.tick(0.3); eq(f.script.manualController.plan.snapshot.head, nil)
end)
test("conflicting HUD customer references do not pick the first", function()
	local f = fixture(); f.start(); f.makeCustomer(); f.makeCustomer({ referenceName = "ActiveCustomer" })
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, nil)
end)
local function viewport(f, name, parent)
	local view = instance("ViewportFrame", name or "CustomerViewport", parent or f.hud)
	view.AbsolutePosition, view.AbsoluteSize = vector(100, 50), vector(400, 300)
	local camera = instance("Camera", "ViewCamera", view); camera.CFrame, camera.FieldOfView = cframe(vector(0, 0, 10)), 90
	view.CurrentCamera = camera
	local model, head = f.makeCustomer({ bind = false, parent = view, owner = false })
	f.makeStrand(model)
	return view, head, camera, model
end
test("current-customer viewport binds but request/reference preview does not", function()
	local f = fixture(); f.start(); viewport(f, "RequestPreview"); local view, head = viewport(f)
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, head); eq(f.script.manualController.plan.snapshot.viewport, view)
	eq(#f.guideObjects("StrandMarker"), 1); eq(f.guideObjects("StrandMarker")[1].Visible, true)
end)
test("viewport marker uses GUI rectangle/FOV, not Camera.ViewportSize", function()
	local f = fixture(); f.start(); local view = viewport(f)
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	local marker = f.guideObjects("StrandMarker")[1]
	assert(math.abs(marker.Position[1] - 300) < 0.00001); assert(math.abs(marker.Position[2] + 8 - 179) < 0.00001)
	eq(marker.Parent.ClassName, "ScreenGui"); eq(marker:IsDescendantOf(view), false)
end)
test("camera movement updates projection without polling all order data", function()
	local f = fixture(); f.start(); local _, _, camera = viewport(f)
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	local marker = f.guideObjects("StrandMarker")[1]; local x, scans = marker.Position[1], f.hud.scans
	camera.CFrame = cframe(vector(1, 0, 10)); f.tick(0.04)
	assert(marker.Position[1] ~= x); eq(f.hud.scans, scans)
end)
test("multiple current viewports or multiple heads do not bind ambiguously", function()
	local f = fixture(); f.start(); viewport(f); viewport(f, "CurrentViewport")
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, nil)
	f = fixture(); f.start(); local view = viewport(f)
	f.makeCustomer({ bind = false, parent = view, owner = false }); f.makeOrder("Top scissors")
	f.script.setManualGuide(true); f.tick(0.5); eq(f.script.manualController.plan.snapshot.head, nil)
end)
test("viewport behind-camera and ancestor clipping hide rather than misplace markers", function()
	local f = fixture(); f.start(); local clip = instance("Frame", "Crop", f.hud)
	clip.ClipsDescendants, clip.AbsolutePosition, clip.AbsoluteSize = true, vector(), vector(50, 50)
	local view, _, camera = viewport(f, nil, clip); f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.guideObjects("StrandMarker")[1].Visible, false)
	clip.ClipsDescendants = false; camera.CFrame = cframe(vector(0, 0, -10)); f.tick(0.3)
	eq(f.guideObjects("StrandMarker")[1].Visible, false)
end)
test("measured world-strand markers do not show through an unrelated wall", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors"); f.makeStrand(model); f.tick(0.3)
	local marker = f.guideObjects("StrandMarker")[1]; eq(marker.Visible, true)
	f.raycastHit = { Instance = instance("Part", "Wall", f.workspace) }; f.tick(0.04); eq(marker.Visible, false)
	eq(f.lastRaycastParams.FilterType, "Exclude"); eq(f.lastRaycastParams.FilterDescendantsInstances[1], f.character)
end)
test("world marker position compensates GUI inset exactly once", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors"); f.makeStrand(model); f.tick(0.3)
	local gui = f.playerGui:FindFirstChild("BarberEmpireManualGuide")
	local marker = f.guideObjects("StrandMarker")[1]; local before = marker.Position[2]
	gui.AbsolutePosition = vector(0, -36)
	f.camera.WorldToScreenPoint = function(self, point)
		local value, onScreen = self:WorldToViewportPoint(point)
		return vector(value.X, value.Y - 36, value.Z), onScreen
	end
	f.tick(0.04); assert(math.abs(marker.Position[2] - before) < 0.00001)
end)
test("rotated viewport hides markers instead of using wrong screen geometry", function()
	local f = fixture(); f.start(); local view = viewport(f)
	f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	view.AbsoluteRotation = 30; f.tick(0.04); eq(f.guideObjects("StrandMarker")[1].Visible, false)
end)
test("back-strand projection uses the measured part, not a head-offset marker", function()
	local f = fixture(); f.start(); local model, head = f.manual("Back Clippers guard 2")
	local strand = f.makeStrand(model, "back", "Clippers", 2, vector(0, 1, 1.2)); f.raycastHit = { Instance = head }; f.tick(0.3)
	local marker = f.guideObjects("StrandMarker")[1]; eq(marker.Visible, false)
	f.camera.CFrame = cframe(vector(0, 1, 10)); f.raycastHit = { Instance = strand }; f.tick(0.04); eq(marker.Visible, true)
end)
test("numeric strand data highlights need, stop-at-target and overcut", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors")
	local strand = instance("Part", "TopStrand", model)
	strand:SetAttribute("Region", "top"); strand:SetAttribute("RequiredTool", "Scissors")
	strand:SetAttribute("CurrentLength", 3); strand:SetAttribute("TargetLength", 2); f.tick(0.3)
	eq(f.script.manualController.plan.steps[1].measured, true); eq(#f.guideObjects(nil, "Highlight"), 1)
	local highlight = f.guideObjects(nil, "Highlight")[1]; eq(highlight.Adornee, strand); eq(highlight.DepthMode, "Occluded")
	strand:SetAttribute("CurrentLength", 2); f.tick(0.3); eq(f.script.manualController.plan.steps[1].state, "DONE"); eq(highlight.FillColor[1], 80)
	assert(f.guideObjects("StrandMarker")[1].Text:find("STOP", 1, true))
	strand:SetAttribute("CurrentLength", 1); f.tick(0.3); eq(f.script.manualController.plan.state, "CAUTION"); eq(highlight.FillColor[1], 255)
end)
test("same-named strands retain separate identity and Highlight count is bounded", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors")
	for _ = 1, 30 do
		local strand = instance("Part", "Hair", model); strand:SetAttribute("Region", "top")
		strand:SetAttribute("RequiredTool", "Scissors"); strand:SetAttribute("CurrentLength", 3); strand:SetAttribute("TargetLength", 2)
	end
	f.tick(0.3); eq(#f.script.manualController.plan.steps, 30); eq(#f.guideObjects(nil, "Highlight"), 24)
	for _ = 1, 20 do f.tick(0.3) end; eq(#f.guideObjects(nil, "Highlight"), 24); eq(#f.guideObjects("StrandMarker"), 1)
end)
test("conflicting attribute aliases and units are flagged rather than overridden", function()
	local f = fixture(); f.start(); local model = f.manual("Sides Clippers guard 2")
	local strand = instance("Part", "Hair", model); strand:SetAttribute("Region", "sides")
	strand:SetAttribute("RequiredTool", "Clippers"); strand:SetAttribute("RequiredGuard", 2); strand:SetAttribute("TargetGuard", 3)
	strand:SetAttribute("CurrentLength", 3); strand:SetAttribute("TargetLength", 2); f.tick(0.3)
	eq(f.script.manualController.plan.state, "CAUTION")
	strand:SetAttribute("TargetGuard", nil); strand:SetAttribute("LengthUnit", "mm"); strand:SetAttribute("TargetLengthUnit", "stud")
	f.tick(0.3); eq(f.script.manualController.plan.state, "CAUTION")
end)
test("tool selector controls, chat, hidden/transparent labels are not customer orders", function()
	local f = fixture(); f.start(); f.makeCustomer(); f.hud.Enabled = true
	local order = instance("Frame", "Order", f.hud)
	local button = instance("TextButton", "ScissorsButton", order)
	instance("TextLabel", "Label", button).Text = "Top Scissors"
	local tools = instance("Frame", "ToolSelector", order); instance("TextLabel", "Label", tools).Text = "Sides guard 1"
	local hidden = instance("Frame", "Hidden", order); hidden.Visible = false
	instance("TextLabel", "Label", hidden).Text = "Hairline Razor"
	local transparent = instance("TextLabel", "Label", order); transparent.Text, transparent.TextTransparency = "Back guard 3", 1
	local chat = instance("ScreenGui", "Chat", f.playerGui); instance("TextLabel", "Order", chat).Text = "Top razor"
	f.script.setManualGuide(true); f.tick(0.5); eq(f.script.manualController.plan.state, "UNSUPPORTED")
end)
test("explicit structured order row and CutHUD text attributes are supported", function()
	local f = fixture(); f.start(); f.makeCustomer(); f.hud.Enabled = true
	local order = instance("Frame", "Order", f.hud); local row = instance("Frame", "Sides", order)
	row:SetAttribute("Tool", "Clippers"); row:SetAttribute("Guard", "#2")
	f.hud:SetAttribute("OrderText", "Hairline Razor")
	f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.state, "TARGET_UNAVAILABLE"); eq(#f.script.manualController.plan.steps, 2)
	eq(#f.guideObjects("StrandMarker"), 0)
	for _, label in ipairs(f.guideObjects("StrandMarker")) do
		eq(label:FindFirstChild("TargetDot").Active, false); eq(label:FindFirstChild("Leader").Active, false)
	end
end)
test("separate row labels are combined only with an unambiguous region", function()
	local f = fixture(); f.start(); f.makeCustomer(); f.hud.Enabled = true
	local order = instance("Frame", "Order", f.hud); local row = instance("Frame", "Top", order)
	instance("TextLabel", "Tool", row).Text = "Clippers"; instance("TextLabel", "Guard", row).Text = "Guard #3"
	f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.state, "TARGET_UNAVAILABLE"); eq(f.script.manualController.plan.steps[1].guard, 3)
end)
test("unassociated headings/tools in a broad order panel are not paired arbitrarily", function()
	local f = fixture(); f.start(); f.makeCustomer(); f.hud.Enabled = true
	local order = instance("Frame", "Order", f.hud)
	for _, text in ipairs({ "Top", "Sides", "Clippers", "Guard #2" }) do instance("TextLabel", "Label", order).Text = text end
	f.script.setManualGuide(true); f.tick(0.5); eq(f.script.manualController.plan.state, "UNSUPPORTED")
end)
test("style image/name alone stays unsupported and exposes a useful status", function()
	local f = fixture(); f.start(); f.manual("Low Fade")
	eq(f.script.manualController.plan.state, "UNSUPPORTED"); eq(#f.guideObjects("StrandMarker"), 0)
	assert(f.elements["Status Manual"].settings.Content:find("UNSUPPORTED", 1, true))
	assert(f.guideObjects("Instructions")[1].Text:find("tidak menebak", 1, true))
end)
test("closing HUD removes markers immediately before the next 4Hz read", function()
	local f = fixture(); f.start(); f.measuredManual(); f.hud.Enabled = false; f.tick(0.01)
	eq(#f.guideObjects("StrandMarker"), 0); f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_CUSTOMER")
	f.hud.Enabled = true; f.tick(0.3); eq(#f.guideObjects("StrandMarker"), 4)
end)
test("respawn with a nil-character gap cannot keep guiding an old HUD", function()
	local f = fixture(); f.start(); f.measuredManual(); f.player.Character = nil; f.tick(0.01)
	eq(#f.guideObjects("StrandMarker"), 0); f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_CHARACTER")
	local character = instance("Model", "NewCharacter", f.workspace)
	instance("Humanoid", "Humanoid", character); instance("Part", "HumanoidRootPart", character); f.player.Character = character
	f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_NEW_SESSION"); eq(#f.guideObjects("StrandMarker"), 0)
	f.hud.Enabled = false; f.tick(0.3); f.hud.Enabled = true; f.tick(0.3); eq(f.script.manualController.plan.state, "GUIDING")
end)
test("streaming out a bound customer clears old markers instead of targeting another NPC", function()
	local f = fixture(); f.start(); local model = f.measuredManual(); model.Parent = nil
	f.tick(0.01); eq(#f.guideObjects("StrandMarker"), 0); f.tick(0.3)
	eq(f.script.manualController.plan.snapshot.head, nil); eq(f.script.manualGuide, true)
end)
test("externally removed guide GUI is rebuilt without a second toggle", function()
	local f = fixture(); f.start(); f.measuredManual(); local old = f.playerGui:FindFirstChild("BarberEmpireManualGuide"); old:Destroy()
	f.tick(0.3); local new = f.playerGui:FindFirstChild("BarberEmpireManualGuide"); assert(new and new ~= old); eq(#f.guideObjects("StrandMarker"), 4)
end)
test("render failure clears partial GUI, reports ERROR and can recover", function()
	local f = fixture(); f.start(); local create = f.env.Instance.new
	f.env.Instance.new = function(class) if class == "ScrollingFrame" then error("simulated UI failure") end; return create(class) end
	f.measuredManual(); eq(f.script.manualController.plan.state, "ERROR"); eq(f.playerGui:FindFirstChild("BarberEmpireManualGuide"), nil)
	eq(f.script.enabled, true); eq(#f.remoteCalls, 0)
	f.env.Instance.new = create; f.tick(0.3); eq(f.script.manualController.plan.state, "GUIDING")
end)
test("Manual polls are throttled and never repeat a global Workspace scan", function()
	local f = fixture(); f.start(); f.measuredManual(); local scans, hudScans = f.workspace.scans, f.hud.scans
	for _ = 1, 200 do f.tick(0.01) end
	eq(f.workspace.scans, scans); assert(f.hud.scans - hudScans <= 8); eq(#f.guideObjects("StrandMarker"), 4)
end)
test("native fallback includes Manual tab and one working Manual toggle", function()
	local f = fixture({ httpFails = true }); f.start()
	local gui = f.playerGui:FindFirstChild("BarberEmpireFallback"); local tab, toggle, count = nil, nil, 0
	for _, object in ipairs(gui:GetDescendants()) do
		if object:IsA("TextButton") and object.Text == "Manual" then tab = object end
		if object:IsA("TextButton") and object.Text == "Manual Guide: OFF" then toggle = object; count = count + 1 end
	end
	assert(tab and toggle); eq(count, 1); tab.Activated:Fire(); eq(toggle.Parent.Visible, true)
	local model = f.makeCustomer(); f.makeStrand(model); f.makeOrder("Top scissors"); toggle.Activated:Fire(); f.tick(0.5)
	eq(toggle.Text, "Manual Guide: ON"); eq(f.script.manualGuide, true); eq(#f.guideObjects("StrandMarker"), 1)
	toggle.Activated:Fire(); eq(f.playerGui:FindFirstChild("BarberEmpireManualGuide"), nil)
end)
test("re-execution/unload cleans Manual GUI, markers and old controller", function()
	local f = fixture(); f.start(); f.manual(); local old = f.script; local gui = f.playerGui:FindFirstChild("BarberEmpireManualGuide")
	f.start(); eq(old.enabled, false); eq(old.manualController.alive, false); eq(gui.Parent, nil)
	eq(f.script.manualGuide, false); eq(f.script.controller.phase, "DISCOVER")
	f.script.setManualGuide(true); f.tick(0.5); f.script.detach(); eq(f.playerGui:FindFirstChild("BarberEmpireManualGuide"), nil)
end)
test("migration from the remote engine does not import its unverified five-star counters", function()
	local oldDetached = false
	local f = fixture({ shared = { BarberEmpire = { controller = { metrics = { fiveStar = 9, submitted = 9 }, ledger = { [71] = {} } },
		detach = function() oldDetached = true end } } })
	f.start(); eq(oldDetached, true); eq(f.script.controller.metrics.submitted, 0); eq(f.script.controller.metrics.fiveStar, nil)
end)
test("Manual diagnostics/dump are opt-in and do not cut or upload", function()
	local f = fixture(); f.start(); f.manual()
	local requests = f.httpRequests; f.elements["Dump Manual Guide (read-only)"].settings.Callback()
	f.elements["Copy Diagnostics"].settings.Callback()
	assert(f.clipboard:find("ManualGuide=true", 1, true)); assert(f.clipboard:find("Manual=TARGET_UNAVAILABLE", 1, true))
	eq(#f.remoteCalls, 0); eq(f.httpRequests, requests)
end)

test("hidden stale customer reference does not override the visible current viewport", function()
	local f = fixture(); f.start(); local _, _, reference = f.makeCustomer()
	local hidden = instance("Frame", "Previous", f.hud); hidden.Visible = false; reference.Parent = hidden
	local _, head = viewport(f); f.makeOrder("Top scissors"); f.script.setManualGuide(true); f.tick(0.5)
	eq(f.script.manualController.plan.snapshot.head, head)
end)
test("an empty current viewport does not silently select a world NPC", function()
	local f = fixture(); f.start(); f.makeCustomer({ bind = false })
	instance("ViewportFrame", "CustomerViewport", f.hud); f.makeOrder("Top scissors")
	f.script.setManualGuide(true); f.tick(0.5); eq(f.script.manualController.plan.snapshot.head, nil)
end)
test("partially removed guide card/marker is recreated without another toggle", function()
	local f = fixture(); f.start(); f.measuredManual(); f.guideObjects("GuideCard")[1]:Destroy(); f.tick(0.3)
	eq(f.script.manualController.plan.state, "GUIDING"); eq(#f.guideObjects("StrandMarker"), 4)
	f.guideObjects("StrandMarker")[1]:Destroy(); f.tick(0.3); eq(#f.guideObjects("StrandMarker"), 4)
end)
-- Native regression profile: assertions are about this implementation only.
test("Main keeps exactly one Auto Cut toggle for solve/Done/post/next", function()
	local f = fixture(); f.start(); local count, seen = 0, {}
	for _, element in pairs(f.elements) do
		if element.tab == "Main" and element.kind == "toggle" and not seen[element] then count = count + 1; seen[element] = true end
	end
	eq(count, 1); eq(f.requires, 0); eq(#f.nativeCalls, 0)
end)
test("missing native export reports its actual shape and never runs the old remote shortcut", function()
	local f = fixture(); f.cutApi.autoPerfect = nil; f.start(); f.script.setAutoCut(true); f.tick(); f.tick()
	eq(f.script.controller.phase, "BLOCKED"); eq(#f.remoteCalls, 0); eq(f.nativeCount("SOLVE"), 0)
	local report = f.script.getDiagnostics(); assert(report:find("isActive:function", 1, true)); assert(report:find("autoPerfect", 1, true))
end)
test("getconnections fallback dispatches one matching Done callback, including Lua-style false upvalue", function()
	local f = fixture({ noFireSignal = true, luaUpvalues = true }); f.start(); f.toCutting(); f.tick(3); f.tick()
	eq(f.nativeCount("DONE"), 1); eq(f.script.controller.metrics.submitted, 1); eq(#f.signals, 0); eq(#f.remoteCalls, 0)
end)
test("repeated entries for the same Done callback are invoked once, not twice", function()
	local f = fixture({ noFireSignal = true }); f.start(); f.toCutting()
	f.env.getconnections = function() return { { Function = f.doneHandler }, { Function = f.doneHandler } } end
	f.tick(3); f.tick(); eq(f.nativeCount("DONE"), 1); eq(#f.signals, 0)
end)
test("missing Done activation capability does not prevent the native solver from cutting", function()
	local f = fixture({ noFireSignal = true, noConnections = true }); f.start(); f.toCutting()
	f.tick(3); f.tick(); eq(f.script.controller.phase, "WAIT_DONE"); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 0)
	assert(f.script.getDiagnostics():find("Tidak ada route Done", 1, true)); eq(#f.remoteCalls, 0)
	f.tick(26); eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0)
end)
test("nil inactive flags and not-yet-created UI are valid idle states", function()
	local f = fixture({ nilInactive = true, autoCustomer = false }); f.cutUi = nil; f.videoUi = nil
	f.clipApi.isOpen = function() return nil end
	f.start(); f.script.setAutoCut(true); for _ = 1, 4 do f.tick() end
	eq(f.nativeCount("NEXT"), 1); eq(f.script.controller.phase, "WAIT_CUSTOMER"); eq(f.nativeCount("DONE"), 0)
end)
test("active CutStation waits for native ui() before solving", function()
	local f = fixture(); local saved = f.cutUi; f.cutUi = nil; f.cutActive = true
	f.start(); f.script.setAutoCut(true); for _ = 1, 4 do f.tick() end
	eq(f.script.controller.phase, "WAIT_UI"); eq(f.nativeCount("SOLVE"), 0)
	f.cutUi = saved; f.tick(); f.tick(0.3); f.tick(); eq(f.script.controller.phase, "CUTTING"); eq(f.nativeCount("SOLVE"), 1)
end)
test("invisible native Done button waits then dispatches only when usable", function()
	local f = fixture(); f.start(); f.toCutting(); f.doneButton.Visible = false; f.tick(3)
	eq(f.script.controller.phase, "WAIT_DONE"); eq(f.nativeCount("DONE"), 0)
	f.doneButton.Visible = true; f.tick(); f.tick(); eq(f.nativeCount("DONE"), 1)
end)
test("wrong type from native getter is diagnosed instead of a silent idle", function()
	local f = fixture(); f.cutApi.isActive = function() return {} end; f.start(); f.script.setAutoCut(true)
	for _ = 1, 3 do f.tick() end
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("SOLVE"), 0)
	assert(f.script.getDiagnostics():find("bukan boolean/nil", 1, true))
end)
test("an already-open Finish dialog is not bypassed by client Next", function()
	local f = fixture(); f.finishOpen = true; f.start(); f.script.setAutoCut(true)
	for _ = 1, 10 do f.tick() end
	eq(f.script.controller.phase, "WAIT_FINISH"); eq(f.nativeCount("NEXT"), 0); eq(#f.remoteCalls, 0)
	f.finishOpen = false; f.tick(); eq(f.nativeCount("NEXT"), 1)
end)
test("original Done handler can wait in Finish beyond our timeout; OFF/unload cannot cancel game work", function()
	local f = fixture({ noFireSignal = true, yieldDone = true }); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick(40)
	eq(f.script.controller.phase, "WAIT_FINISH"); eq(f.nativeCount("DONE"), 1); eq(coroutine.status(f.doneThread), "suspended")
	f.script.setAutoCut(false); f.script.detach(); eq(coroutine.status(f.doneThread), "suspended")
	local ok, err = coroutine.resume(f.doneThread); assert(ok, err); eq(coroutine.status(f.doneThread), "dead"); eq(f.videoOpen, true)
	eq(f.nativeCount("NEXT"), 0); eq(f.nativeCount("POST"), 0)
end)
test("missing debug bridge can still solve an already-active haircut", function()
	local f = fixture({ noBridge = true }); f.start(); f.toCutting(); f.tick(3); f.tick()
	eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("NEXT"), 0); eq(#f.remoteCalls, 0)
end)
test("without a bridge only an exact nearby owned Call interaction can start a customer", function()
	local f = fixture({ noBridge = true }); f.start()
	f.makePrompt("Call", "Customer chair", nil, 999)
	f.makePrompt("Call", "Customer chair", nil, 123, vector(20, 0, 0))
	f.makePrompt("Call", "Random shop", nil, 123)
	local valid = f.makePrompt("Call", "Customer chair", nil, 123)
	f.script.setAutoCut(true); for _ = 1, 4 do f.tick() end
	eq(#f.prompts, 1); eq(f.prompts[1], valid); eq(#f.remoteCalls, 0)
end)
test("unknown Finish probe prevents idle coordinator Next, not solving an active session", function()
	local f = fixture(); f.finishOpen = nil; f.start(); f.script.setAutoCut(true)
	for _ = 1, 5 do f.tick() end; eq(f.nativeCount("NEXT"), 0); eq(f.script.controller.phase, "WAIT_CUSTOMER")
	f.cutActive = true; f.hud.Enabled = true; f.tick(); f.tick(0.3); f.tick(); eq(f.nativeCount("SOLVE"), 1)
end)
test("actual result Next button is preferred and invoked only once after post confirmation", function()
	local f = fixture({ noBridge = true }); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick()
	local nextButton = f.makePost("Next Customer", "ClipTokResults")
	nextButton.Activated:Connect(function() f.coordinator.nextCustomer() end)
	f.tick(1.3); f.tick(); f.tick(0.3); f.tick()
	eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("POST"), 1); eq(f.nativeCount("SOLVE"), 2); eq(#f.remoteCalls, 0)
end)
test("client Next bridge waits, rather than errors, while Finish state is explicitly open", function()
	local f = fixture(); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick()
	f.finishOpen = true; f.tick(1.3); f.tick()
	eq(f.script.controller.phase, "WAIT_FINISH"); eq(f.nativeCount("NEXT"), 0)
	f.finishOpen = false; f.tick(); eq(f.nativeCount("NEXT"), 1)
end)
test("a changed Cut counter before Done invalidates the old solver session", function()
	local f = fixture(); f.start(); f.toCutting(); f.clients.Value = 1; f.tick(3)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("SOLVE"), 1)
end)
test("replaced Done UI cannot receive an action from the old session", function()
	local f = fixture(); f.start(); f.toCutting()
	local newFrame = instance("Frame", "Done", f.hud); instance("TextButton", "Face", newFrame)
	f.cutUi = { done = newFrame }; f.tick(3)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0)
end)
test("a cut closed while OFF requires a fresh solver before any new Done", function()
	local f = fixture(); f.start(); f.toCutting(); f.script.setAutoCut(false)
	f.cutActive = false; f.tick(); f.cutActive = true; f.clients.Value = 1; f.script.setAutoCut(true); f.tick(3)
	eq(f.script.controller.phase, "WAIT_SOLVER"); eq(f.nativeCount("DONE"), 0)
	f.tick(0.3); f.tick(); eq(f.nativeCount("SOLVE"), 2); eq(f.nativeCount("DONE"), 0)
	f.tick(3); eq(f.nativeCount("DONE"), 1)
end)
test("rescan refuses to discard a still-open Finish or ClipTok result", function()
	local f = fixture(); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick(); f.script.setAutoCut(false)
	f.script.retry(); eq(f.script.controller.phase, "WAIT_NEXT")
	f.videoOpen, f.finishOpen = false, true; f.script.retry(); eq(f.script.controller.phase, "WAIT_NEXT")
	f.finishOpen = false; f.script.retry(); eq(f.script.controller.phase, "DISCOVER")
end)
test("rerun with an uncertain posted flag cannot dispatch the same Post twice", function()
	local f = fixture({ autoPosted = false }); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick()
	eq(f.nativeCount("POST"), 1); f.start(); eq(f.script.controller.phase, "BLOCKED")
	f.script.setAutoCut(true); f.tick(10); eq(f.nativeCount("POST"), 1)
end)
test("movement exceptions cannot prevent the native controller's first useful tick", function()
	local f = fixture(); f.start(); f.script.walkSpeed = 32
	-- GetDescendants is used only by optional noclip; force that path to error.
	f.script.noclip = true; f.character.GetDescendants = function() error("movement unsupported") end
	f.cutActive, f.hud.Enabled = true, true; f.script.setAutoCut(true)
	for _ = 1, 7 do f.tick() end
	eq(f.script.controller.phase, "CUTTING"); eq(f.nativeCount("SOLVE"), 1); eq(f.script.autoCut, true)
end)
test("manual diagnostic schema capture is opt-in, bounded and does not require or mutate game modules", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors")
	local strand = f.makeStrand(model); strand:SetAttribute("UnknownSecret", "do-not-copy-this-value")
	for _ = 1, 150 do instance("Frame", "Nested", f.hud) end
	local report = f.script.getManualEvidence(); assert(#report < 16000)
	assert(report:find("UnknownSecret:string", 1, true)); eq(report:find("do-not-copy-this-value", 1, true), nil)
	eq(f.requires, 0); eq(#f.remoteCalls, 0); eq(#f.signals, 0); eq(f.nativeCount("SOLVE"), 0)
end)
test("missing numeric target never produces a precise cut line from text, part centre or guard", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors")
	local strand = f.makeStrand(model); strand:SetAttribute("TargetLength", nil); f.tick(0.3)
	eq(f.script.manualController.plan.state, "TARGET_UNAVAILABLE"); eq(#f.guideObjects("StrandMarker"), 0); eq(#f.guideObjects(nil, "Highlight"), 0)
end)
test("synchronous error inside spawned original Done callback cannot overwrite BLOCKED", function()
	local f = fixture({ noFireSignal = true }); f.start(); f.toCutting()
	f.doneHandler = function() error("original Done failed") end
	f.tick(3); eq(f.script.controller.phase, "BLOCKED"); eq(f.script.controller.request, nil)
	f.tick(30); eq(f.nativeCount("NEXT"), 0); eq(f.nativeCount("POST"), 0)
	assert(f.script.getDiagnostics():find("original Done failed", 1, true))
end)
test("staff/passive Clients counter is not treated as native haircut identity", function()
	local f = fixture(); local clients = instance("IntValue", "Clients", f.stats); clients.Value = 10
	f.start(); f.toCutting(); clients.Value = 11; f.tick(3)
	eq(f.nativeCount("DONE"), 1); eq(f.script.controller.phase, "SUBMITTING")
end)
test("optional Finish module timeout does not disable a valid active-cut solver", function()
	local f = fixture({ hangFinish = true }); f.start(); f.toCutting(); eq(f.nativeCount("SOLVE"), 1)
	f.tick(9); f.tick(); eq(f.nativeCount("DONE"), 1); eq(#f.remoteCalls, 0)
	assert(f.script.controller.phase ~= "BLOCKED")
	assert(f.script.getDiagnostics():find("\"FinishState\":\"TIMEOUT\"", 1, true))
end)
test("Manual clears a hidden HUD even if the bound native active flag has not reset yet", function()
	local f = fixture({ noBridge = true }); f.start(); f.script.setAutoCut(true)
	for _ = 1, 4 do f.tick() end; f.script.setAutoCut(false); f.cutActive = true
	f.measuredManual(); eq(#f.guideObjects("StrandMarker"), 4)
	f.hud.Enabled = false; f.tick(0.01); eq(#f.guideObjects("StrandMarker"), 0)
	f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_CUSTOMER")
	f.hud.Parent = nil; f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_CUSTOMER")
end)
test("a numeric part moved out of the bound customer cannot keep its old location label", function()
	local f = fixture(); f.start(); local model = f.manual("Top scissors"); local strand = f.makeStrand(model); f.tick(0.3)
	local label = f.guideObjects("StrandMarker")[1]; eq(label.Visible, true)
	strand.Parent = f.workspace; f.tick(0.04); eq(label.Visible, false)
end)
-- v3.3 executor/dependency regressions. Optional/keyboard/prompt fixtures below
-- intentionally vary the public profile; none is a live Roblox input test.
local function bulkProfile(f, fn)
	if fn == f.finishApi.choose then return { [11] = f.finishOpen } end
	if fn == f.clipApi._press then return { [2] = f.coordinator } end
	if fn == f.doneHandler then return { false, f.doneHandler } end
	return {}
end
local function awaitResults(f)
	f.tick(3); f.tick(); f.tick()
end
for _, mode in ipairs({ "missing", "wrong class", "require error", "bad exports", "getter error", "bad getter" }) do
	test("optional ClipTok " .. mode .. " cannot disable an active native haircut", function()
		local f = fixture()
		if mode == "missing" then f.clipModule.Parent = nil
		elseif mode == "wrong class" then f.clipModule.Parent = nil; instance("Folder", "ClipTok", f.clientFolder)
		elseif mode == "require error" then
			local original = f.env.require
			f.env.require = function(module) if module == f.clipModule then error("video require rejected") end; return original(module) end
		elseif mode == "bad exports" then f.clipApi = {}
		elseif mode == "getter error" then f.clipApi.isOpen = function() error("video getter rejected") end
		else f.clipApi.isOpen = function() return "open?" end end
		f.start(); f.toCutting(); awaitResults(f)
		eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 0); eq(f.nativeCount("NEXT"), 0)
		eq(f.script.controller.phase, "WAIT_VIDEO"); eq(#f.remoteCalls, 0)
		local report = f.script.getDiagnostics(); assert(report:find("ClipTokState", 1, true))
	end)
end
test("hanging ClipTok require is quarantined independently without cancelling the solver", function()
	local f = fixture({ hangClip = true }); f.start(); f.toCutting(); awaitResults(f)
	f.tick(5); f.tick(); eq(f.script.controller.phase, "WAIT_VIDEO"); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 1)
	assert(f.script.getDiagnostics():find('"ClipTokState":"TIMEOUT"', 1, true))
	local count = f.requires; for _ = 1, 20 do f.tick(0.05) end; eq(f.requires, count); eq(f.nativeCount("DONE"), 1)
end)
test("late ClipTok discovery can resume results without repeating solve or Done", function()
	local f = fixture(); f.clipModule.Parent = nil; f.start(); f.toCutting(); awaitResults(f)
	eq(f.script.controller.phase, "WAIT_VIDEO"); f.clipModule.Parent = f.clientFolder; f.tick(); f.tick(); f.tick(1.3)
	eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 1); eq(f.nativeCount("NEXT"), 1)
	eq(#f.remoteCalls, 0)
end)
test("replacing only the video ModuleScript does not invalidate the active CutStation", function()
	local f = fixture(); f.start(); f.toCutting(); f.clipModule.Parent = nil
	f.clipModule = instance("ModuleScript", "ClipTok", f.clientFolder); awaitResults(f)
	eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 1)
	assert(f.script.controller.phase ~= "BLOCKED")
end)
test("missing video post API waits for the player's real Post instead of breaking cutting", function()
	local f = fixture(); f.clipApi._press = nil; f.start(); f.toCutting(); awaitResults(f)
	eq(f.script.controller.phase, "WAIT_POST"); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 0)
	local nextButton = f.makePost("Next Customer", "ClipTokResults")
	nextButton.Activated:Connect(f.coordinator.nextCustomer)
	f.videoUi.posted = true; f.tick(); f.tick(1.3); eq(f.nativeCount("NEXT"), 1)
	eq(f.script.controller.metrics.posted, 0); eq(#f.remoteCalls, 0)
end)
test("unknown video state never authorizes idle coordinator Next", function()
	local f = fixture(); f.clipModule.Parent = nil; f.start(); f.script.setAutoCut(true)
	for _ = 1, 12 do f.tick() end; eq(f.script.controller.phase, "WAIT_CUSTOMER"); eq(f.nativeCount("NEXT"), 0)
	f.cutActive, f.hud.Enabled = true, true; f.tick(); f.tick(0.3); f.tick(); eq(f.nativeCount("SOLVE"), 1)
end)
for _, mode in ipairs({ "bulk only", "global bulk alias", "global single alias" }) do
	test("executor " .. mode .. " supports false Finish state and the original Done callback", function()
		local f = fixture({ noFireSignal = true })
		if mode == "bulk only" then f.env.debug = { getupvalues = function(fn) return bulkProfile(f, fn) end }
		elseif mode == "global bulk alias" then
			f.env.debug = {}; f.env.getupvalues = function(fn) return bulkProfile(f, fn) end
		else
			f.env.getupvalue, f.env.getinfo = f.env.debug.getupvalue, f.env.debug.getinfo; f.env.debug = {}
		end
		f.start(); f.script.setAutoCut(true); for _ = 1, 7 do f.tick() end
		eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("SOLVE"), 1); awaitResults(f)
		eq(f.nativeCount("DONE"), 1); eq(#f.keys, 0); eq(#f.signals, 0); eq(#f.remoteCalls, 0)
	end)
end
test("different matching Done callbacks are ambiguous and cannot fall through to Return", function()
	local f = fixture({ noFireSignal = true, virtualInput = true }); local unrelated = 0
	local other = function() unrelated = unrelated + 1 end
	local original = f.env.debug.getupvalue
	f.env.debug.getupvalue = function(fn, index)
		if fn == other then if index == 1 then return false else return other end end
		return original(fn, index)
	end
	f.env.debug.getinfo = function() return { nups = 2 } end
	f.env.getconnections = function() return { { Function = f.doneHandler }, { Function = other } } end
	f.start(); f.toCutting(); awaitResults(f)
	eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0); eq(unrelated, 0); eq(#f.keys, 0)
end)
test("unsupported connection profile is not invoked; guarded Return is independent", function()
	local f = fixture({ noFireSignal = true, virtualInput = true }); local unrelated = 0
	local other = function() unrelated = unrelated + 1 end
	f.env.getconnections = function() return { { Function = other } } end
	f.start(); f.toCutting(); awaitResults(f)
	eq(unrelated, 0); eq(f.nativeCount("DONE"), 1); eq(#f.keys, 2)
end)
test("disabled original Done callback is not invoked directly", function()
	local f = fixture({ noFireSignal = true }); f.env.getconnections = function() return { { Function = f.doneHandler, Enabled = false } } end
	f.start(); f.toCutting(); f.tick(3); eq(f.nativeCount("DONE"), 0); eq(#f.keys, 0)
end)
test("matching callback is preferred over keyboard and invoked once", function()
	local f = fixture({ noFireSignal = true, virtualInput = true }); f.start(); f.toCutting(); awaitResults(f)
	eq(f.nativeCount("DONE"), 1); eq(#f.keys, 0); eq(#f.signals, 0)
	assert(f.script.getDiagnostics():find("Original CutStation Done callback", 1, true))
end)
test("Return fallback is one down/up pair only after solve and visible native Done", function()
	local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true }); f.start(); f.toCutting()
	eq(#f.keys, 0); f.doneButton.Visible = false; f.tick(3); eq(f.script.controller.phase, "WAIT_DONE"); eq(#f.keys, 0)
	f.doneButton.Visible = true; awaitResults(f)
	eq(#f.keys, 2); eq(f.keys[1].down, true); eq(f.keys[2].down, false); eq(f.keys[1].key, "Return"); eq(f.keys[2].key, "Return")
	eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("SOLVE"), 1); eq(#f.signals, 0); eq(#f.remoteCalls, 0)
end)
for _, reason in ipairs({ "chat", "menu", "unfocused" }) do
	test("Auto Cut waits for " .. reason .. " to clear before sending any action", function()
		local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true }); f.start()
		if reason == "chat" then f.typing = {} elseif reason == "menu" then f.guiService.MenuIsOpen = true
		else f.uis.WindowFocusReleased:Fire() end
		f.cutActive, f.hud.Enabled = true, true; f.script.setAutoCut(true)
		for _ = 1, 10 do f.tick() end
		eq(f.script.controller.phase, "WAIT_INPUT"); eq(f.nativeCount("SOLVE"), 0); eq(f.nativeCount("DONE"), 0); eq(#f.keys, 0)
		f.typing, f.guiService.MenuIsOpen = nil, false; f.uis.WindowFocused:Fire()
		f.tick(); f.tick(0.3); f.tick(); awaitResults(f); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 1)
	end)
end
test("Return is not sent while a different GUI object is selected", function()
	local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true }); f.start(); f.toCutting()
	f.guiService.SelectedObject = instance("TextButton", "ChatSend", f.playerGui); f.tick(3); f.tick()
	eq(#f.keys, 0); eq(f.nativeCount("DONE"), 0); eq(f.script.controller.phase, "WAIT_DONE")
	f.guiService.SelectedObject = nil; f.tick(); f.tick(); eq(f.nativeCount("DONE"), 1); eq(#f.keys, 2)
end)
test("unknown Core menu state cannot authorize Return", function()
	local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true }); f.guiService.MenuIsOpen = nil
	f.start(); f.toCutting(); f.tick(3); f.tick(); eq(#f.keys, 0); eq(f.nativeCount("DONE"), 0)
end)
test("a signal dispatch that errors after side effects cannot fall back to Return", function()
	local f = fixture({ noConnections = true, virtualInput = true, holdResult = true }); local original = f.env.firesignal
	f.env.firesignal = function(event) original(event); error("signal failed after send") end
	f.start(); f.toCutting(); awaitResults(f); eq(f.script.controller.phase, "BLOCKED")
	eq(f.nativeCount("DONE"), 1); eq(#f.keys, 0); eq(#f.signals, 1)
end)
for _, edge in ipairs({ "down", "up" }) do
	test("Return " .. edge .. " error releases once and never retries Done", function()
		local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true, keyError = edge, holdResult = true })
		f.start(); f.toCutting(); awaitResults(f); eq(f.script.controller.phase, "BLOCKED")
		eq(#f.keys, 2); eq(f.keys[2].down, false); f.tick(50); eq(#f.keys, 2); eq(#f.remoteCalls, 0)
	end)
end
for _, action in ipairs({ "OFF", "unload", "timeout", "focus loss", "chat", "menu", "death" }) do
	test("pending Return releases on " .. action .. " without cancelling the game's yielding Done", function()
		local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true, pauseInput = true, yieldDone = true })
		f.start(); f.toCutting(); f.tick(3); eq(#f.keys, 1); eq(f.keys[1].down, true)
		if action == "OFF" then f.script.setAutoCut(false)
		elseif action == "unload" then f.script.detach()
		elseif action == "timeout" then f.tick(9)
		elseif action == "focus loss" then f.uis.WindowFocusReleased:Fire(); f.tick()
		elseif action == "chat" then f.typing = {}; f.tick()
		elseif action == "menu" then f.guiService.MenuIsOpen = true; f.tick()
		else f.humanoid.Health = 0; f.tick() end
		eq(#f.keys, 2); eq(f.keys[2].down, false); eq(f.nativeCount("DONE"), 1)
		eq(coroutine.status(f.doneThread), "suspended"); f.script.detach(); eq(#f.keys, 2)
		eq(coroutine.status(f.doneThread), "suspended"); local ok, err = coroutine.resume(f.doneThread); assert(ok, err)
		eq(f.videoOpen, true); eq(f.nativeCount("POST"), 0)
	end)
end
test("owned Call in the observed Customers container does not require ObjectText", function()
	local f = fixture({ noBridge = true }); f.start(); local prompt, part = f.makePrompt("Call", "", nil)
	local customers = instance("Folder", "Customers", f.workspace); part.Parent = customers; part:SetAttribute("OwnerId", 123)
	f.script.setAutoCut(true); for _ = 1, 5 do f.tick() end
	eq(#f.prompts, 1); eq(f.prompts[1], prompt); eq(#f.remoteCalls, 0)
end)
test("actual Town.Plots OwnerId can authorize a nearby Call-to-chair prompt", function()
	local f = fixture({ noBridge = true }); f.start(); local prompt, part = f.makePrompt("Call", "Chair", nil)
	local town = instance("Folder", "Town", f.workspace); local plots = instance("Folder", "Plots", town)
	local plot = instance("Model", "Plot", plots); plot:SetAttribute("OwnerId", 123); part.Parent = plot
	f.script.setAutoCut(true); for _ = 1, 5 do f.tick() end; eq(f.prompts[1], prompt)
end)
test("unknown/foreign Customers ownership is still rejected", function()
	local f = fixture({ noBridge = true }); f.start(); local customers = instance("Folder", "Customers", f.workspace)
	local _, part = f.makePrompt("Call", "", nil); part.Parent = customers
	local _, foreign = f.makePrompt("Call", "", nil); foreign.Parent = customers; foreign:SetAttribute("OwnerId", 999)
	f.script.setAutoCut(true); for _ = 1, 8 do f.tick() end; eq(#f.prompts, 0); eq(#f.holds, 0); eq(#f.remoteCalls, 0)
end)
test("Call uses real hold duration when fireproximityprompt is unavailable", function()
	local f = fixture({ noBridge = true, holdDuration = 1.5 }); f.env.fireproximityprompt = nil; f.start()
	local prompt = f.makePrompt("Call", "Customer chair", nil, 123)
	f.script.setAutoCut(true); for _ = 1, 8 do f.tick() end
	eq(#f.prompts, 0); eq(#f.holds, 2); eq(f.holds[1].kind, "begin"); eq(f.holds[2].kind, "end")
	assert(f.holds[2].at - f.holds[1].at >= prompt.HoldDuration); eq(f.nativeCount("SOLVE"), 1); eq(#f.remoteCalls, 0)
end)
for _, duration in ipairs({ -1, 7, math.huge }) do
	test("unsafe native Call hold duration is rejected: " .. tostring(duration), function()
		local f = fixture({ noBridge = true, holdDuration = duration }); f.env.fireproximityprompt = nil; f.start()
		f.makePrompt("Call", "Chair", nil, 123); f.script.setAutoCut(true); for _ = 1, 5 do f.tick() end
		eq(#f.holds, 0); eq(#f.prompts, 0); eq(f.script.controller.phase, "WAIT_CUSTOMER")
	end)
end
for _, action in ipairs({ "OFF", "unload", "focus loss", "out of range", "removed" }) do
	test("owned Call hold is released early on " .. action, function()
		local f = fixture({ noBridge = true, holdDuration = 2, pauseInput = true }); f.env.fireproximityprompt = nil; f.start()
		local prompt, part = f.makePrompt("Call", "Chair", nil, 123)
		f.script.setAutoCut(true); for _ = 1, 4 do f.tick() end; eq(#f.holds, 1)
		if action == "OFF" then f.script.setAutoCut(false)
		elseif action == "unload" then f.script.detach()
		elseif action == "focus loss" then f.uis.WindowFocusReleased:Fire(); f.tick()
		elseif action == "out of range" then f.root.Position = vector(50, 0, 0); f.tick()
		else part.Parent = nil; f.tick() end
		eq(#f.holds, 2); eq(f.holds[2].kind, "end"); eq(f.cutActive, false)
		f.script.detach(); eq(#f.holds, 2); eq(#f.remoteCalls, 0)
	end)
end
test("cached but detached Call and Done objects cannot receive input", function()
	local f = fixture({ noBridge = true }); f.start(); local _, part = f.makePrompt("Call", "Chair", nil, 123); part.Parent = nil
	f.script.setAutoCut(true); for _ = 1, 5 do f.tick() end; eq(#f.prompts, 0)
	local cut = fixture({ virtualInput = true }); cut.start(); cut.toCutting(); cut.hud.Parent = nil; cut.tick(3)
	eq(#cut.signals, 0); eq(#cut.keys, 0); eq(cut.nativeCount("DONE"), 0)
end)
test("manual Done after the solver is observed without submitting a second Done", function()
	local f = fixture({ noFireSignal = true, noConnections = true }); f.start(); f.toCutting()
	f.doneButton.Activated:Fire(); f.tick(); f.tick()
	eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("POST"), 1)
	eq(f.script.controller.metrics.submitted, 0); eq(f.script.controller.metrics.completed, 1); eq(#f.signals, 0)
end)
test("waiting without an automatic Done route still accepts the player's original Done", function()
	local f = fixture({ noFireSignal = true, noConnections = true }); f.start(); f.toCutting(); f.tick(3); f.tick()
	eq(f.script.controller.phase, "WAIT_DONE"); eq(f.nativeCount("DONE"), 0)
	f.doneButton.Activated:Fire(); f.tick(); f.tick()
	eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 1); eq(f.nativeCount("SOLVE"), 1)
	eq(f.script.controller.metrics.submitted, 0); eq(f.script.controller.metrics.completed, 1); eq(#f.keys, 0)
end)
test("opt-in Manual schema report also supports sparse bulk-only debug without copying values", function()
	local f = fixture({ noFireSignal = true })
	f.env.debug = { getupvalues = function(fn)
		if fn ~= f.cutApi.autoPerfect then return bulkProfile(f, fn) end
		return { [1] = { TargetSchema = "SECRET_NOT_TO_COPY" }, [3] = false, [24] = "DO_NOT_COPY_24", [25] = "NEVER_CAPTURE_25" }
	end }
	f.start(); f.toCutting(); local solves = f.nativeCount("SOLVE")
	local report = f.script.getManualEvidence()
	assert(report:find("slot 1={TargetSchema:string}", 1, true)); assert(report:find("slot 3=boolean", 1, true)); assert(report:find("slot 24=string", 1, true))
	eq(report:find("SECRET_NOT_TO_COPY", 1, true), nil); eq(report:find("DO_NOT_COPY_24", 1, true), nil)
	eq(report:find("slot 25=", 1, true), nil); eq(report:find("NEVER_CAPTURE_25", 1, true), nil)
	eq(f.nativeCount("SOLVE"), solves); eq(f.nativeCount("DONE"), 0); eq(#f.remoteCalls, 0)
end)
test("yielding firesignal Done handlers remain game-owned across timeout and unload", function()
	local f = fixture({ yieldDone = true }); f.start(); f.toCutting(); f.tick(3); f.tick(); f.tick(40)
	eq(f.nativeCount("DONE"), 1); eq(f.script.controller.phase, "WAIT_FINISH")
	eq(coroutine.status(f.doneThread), "suspended"); f.script.setAutoCut(false); f.script.detach()
	eq(coroutine.status(f.doneThread), "suspended"); local ok, err = coroutine.resume(f.doneThread); assert(ok, err)
	eq(f.videoOpen, true); eq(f.nativeCount("POST"), 0); eq(f.nativeCount("NEXT"), 0)
end)
test("optional requires still time out while Auto is OFF before any managed session", function()
	local f = fixture({ hangClip = true, hangFinish = true }); f.start(); f.script.setAutoCut(true); f.tick(); f.tick()
	eq(f.script.controller.ready, true); eq(f.script.controller.session, nil); f.script.setAutoCut(false); f.tick(9)
	local pending = 0; for _, thread in ipairs(f.threads) do if coroutine.status(thread) == "suspended" then pending = pending + 1 end end
	eq(pending, 0); eq(f.nativeCount("SOLVE"), 0); eq(f.nativeCount("DONE"), 0)
	local report = f.script.getDiagnostics(); assert(report:find('"ClipTokState":"TIMEOUT"', 1, true)); assert(report:find('"FinishState":"TIMEOUT"', 1, true))
end)
test("optional require completed after its deadline is not accepted just because polling was paused", function()
	local f = fixture({ hangClip = true }); f.start(); f.script.setAutoCut(true); f.tick(); f.tick(); f.script.setAutoCut(false)
	f.time = 9
	for _, thread in ipairs(f.threads) do
		if coroutine.status(thread) == "suspended" then local ok, err = coroutine.resume(thread); assert(ok, err) end
	end
	f.tick(); assert(f.script.getDiagnostics():find('"ClipTokState":"TIMEOUT"', 1, true))
	eq(f.nativeCount("SOLVE"), 0); eq(f.nativeCount("DONE"), 0); eq(f.script.controller.phase, "READY")
end)
test("an optional module appearing during a paused active cut is not required until Auto resumes", function()
	local f = fixture(); f.clipModule.Parent = nil; f.start(); f.toCutting(); f.script.setAutoCut(false)
	local count = f.requires; f.clipModule.Parent = f.clientFolder; f.tick()
	eq(f.requires, count); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("SOLVE"), 1)
	f.script.setAutoCut(true); f.tick(); eq(f.requires, count + 1); eq(f.nativeCount("SOLVE"), 1)
end)
test("unreadable GUI selection cannot authorize Return but does not stop solving", function()
	local f = fixture({ noFireSignal = true, noConnections = true, virtualInput = true })
	setmetatable(f.guiService, { __index = function(_, key) if key == "SelectedObject" then error("selection unreadable") end end })
	f.start(); f.toCutting(); f.tick(3); f.tick()
	eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 0); eq(#f.keys, 0); eq(f.script.controller.phase, "WAIT_DONE")
	setmetatable(f.guiService, nil); f.tick(); f.tick(); eq(f.nativeCount("DONE"), 1); eq(#f.keys, 2)
end)
-- Regression derived from the user's v3.3.0 diagnostics (solver -> Done ->
-- Finish -> idle while OFF). Hair geometry/ratings are deliberately not mocked
-- as proof of successful gameplay.
local function reportedPauseFixture()
	local f = fixture({ noFireSignal = true, yieldDone = true })
	f.start(); f.toCutting(); f.tick(3); f.tick(); eq(f.script.controller.phase, "WAIT_FINISH")
	f.tick(4.8); local ok, err = coroutine.resume(f.doneThread); assert(ok, err)
	-- The supplied report observed Finish close but no open ClipTok at this time.
	f.videoOpen, f.videoUi.ready, f.videoUi.posted = false, false, false; f.tick(0.2)
	f.script.setAutoCut(false); return f
end
test("user report: OFF after Finish and then ON opens the next cut without Rescan", function()
	local f = reportedPauseFixture(); local actions = #f.nativeCalls
	f.tick(); f.tick(1.3); eq(f.script.controller.session, nil); eq(f.script.controller.phase, "READY")
	eq(#f.nativeCalls, actions); eq(f.script.controller.metrics.completed, 0)
	f.script.setAutoCut(true); for _ = 1, 7 do f.tick() end
	eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("SOLVE"), 2); eq(f.nativeCount("DONE"), 1); eq(#f.remoteCalls, 0)
end)
test("user report: Manual enables after OFF without being rejected by stale Auto state", function()
	local f = reportedPauseFixture(); f.tick(1.3)
	eq(f.script.setManualGuide(true), true); eq(f.script.manualGuide, true); eq(f.elements.ManualGuide.CurrentValue, true)
	f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_CUSTOMER")
	local before = #f.nativeCalls; f.tick(30); eq(#f.nativeCalls, before); eq(f.script.autoCut, false)
end)
test("selecting Manual during an active solved cut pauses Auto and hands off read-only", function()
	local f = fixture(); f.start(); f.toCutting(); local before = #f.nativeCalls
	eq(f.script.setManualGuide(true), true); eq(f.script.autoCut, false); eq(f.script.manualGuide, true)
	f.makeCustomer(); f.makeOrder("Top scissors"); f.tick(0.3)
	assert(f.script.manualController.plan.state ~= "WAIT_AUTO_CUT"); f.tick(10); eq(#f.nativeCalls, before)
	eq(f.elements.AutoCut.CurrentValue, false); eq(f.elements.ManualGuide.CurrentValue, true)
end)
test("Manual stays armed during the yielding original Done and starts after it settles", function()
	local f = fixture({ noFireSignal = true, yieldDone = true }); f.start(); f.toCutting(); f.tick(3); f.tick()
	eq(f.script.setManualGuide(true), true); f.tick(0.3); eq(f.script.manualController.plan.state, "WAIT_AUTO_OPERATION")
	eq(f.script.autoCut, false); eq(coroutine.status(f.doneThread), "suspended")
	local ok, err = coroutine.resume(f.doneThread); assert(ok, err); f.tick(0.3)
	assert(f.script.manualController.plan.state ~= "WAIT_AUTO_OPERATION"); eq(f.script.manualGuide, true)
	eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("POST"), 0); eq(f.nativeCount("NEXT"), 0)
end)
test("a genuine Auto failure stays blocked but no longer disables read-only Manual", function()
	local f = fixture({ solverFalse = true }); f.start(); f.cutActive, f.hud.Enabled = true, true; f.script.setAutoCut(true)
	for _ = 1, 7 do f.tick() end; eq(f.script.controller.phase, "BLOCKED")
	eq(f.script.setManualGuide(true), true); eq(f.script.autoCut, false); eq(f.script.manualGuide, true)
	f.tick(10); eq(f.script.controller.phase, "BLOCKED"); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("SOLVE"), 1)
end)
test("Manual finishing and closing the posted result while OFF does not poison the next cut", function()
	local f = fixture(); f.start(); f.toCutting(); awaitResults(f); eq(f.script.controller.phase, "WAIT_NEXT")
	f.script.setAutoCut(false); f.videoOpen, f.cutActive, f.hud.Enabled = false, true, true; f.tick()
	f.script.setAutoCut(true); for _ = 1, 6 do f.tick() end
	eq(f.nativeCount("NEXT"), 0); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("SOLVE"), 2)
	assert(f.script.controller.phase ~= "BLOCKED")
end)
local function legacyPauseFixture(detail)
	local f = fixture()
	f.clients.Value = 1
	f.shared.BarberEmpire = { version = "3.3.0", controller = {
		engine = "native-client", phase = "BLOCKED", blocked = true, busy = false,
		detail = detail or "Sesi berubah/selesai saat Auto Cut OFF. Tidak melanjutkan Done ke pelanggan lain; pastikan kosong lalu Rescan.",
		session = { id = 1, since = -10, solveIssued = true, solved = true, solvedAt = -5, doneIssued = true, doneAt = -1,
			baselineCuts = 0, doneButton = f.doneButton }, character = f.character, cutSerial = 1,
		metrics = { started = 1, solved = 1, submitted = 1, completed = 0, posted = 0, errors = 1 }
	} }
	return f
end
test("installing the fix migrates the exact reported 3.3.0 pause block without replaying Done", function()
	local f = legacyPauseFixture(); f.start(); assert(f.script.controller.phase ~= "BLOCKED")
	f.script.setAutoCut(true); for _ = 1, 10 do f.tick(0.3) end
	eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("SOLVE"), 1); eq(f.nativeCount("DONE"), 0)
	eq(f.script.controller.metrics.submitted, 1); eq(f.script.controller.metrics.completed, 0)
end)
test("legacy pause migration retains the Done latch through a still-open Finish", function()
	local f = legacyPauseFixture(); f.finishOpen, f.cutActive, f.hud.Enabled = true, true, true
	f.start(); f.script.setAutoCut(true); for _ = 1, 10 do f.tick(0.3) end
	eq(f.script.controller.phase, "WAIT_FINISH"); eq(f.nativeCount("SOLVE"), 0); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("NEXT"), 0)
	f.finishOpen, f.cutActive, f.hud.Enabled = false, false, false; f.tick(); f.tick(1.3)
	eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("DONE"), 0)
end)
test("legacy recovery is not a blanket reset for other BLOCKED errors", function()
	local f = legacyPauseFixture("SOLVE timeout; actual operation outcome unknown"); f.start(); eq(f.script.controller.phase, "BLOCKED")
	f.script.setAutoCut(true); f.tick(20); eq(f.script.controller.phase, "BLOCKED"); eq(#f.nativeCalls, 0)
	eq(f.script.setManualGuide(true), true); eq(f.script.autoCut, false); eq(f.script.manualGuide, true)
end)
test("Manual waits for an in-flight solver then starts without another toggle", function()
	local f = fixture({ hangSolver = true }); f.start(); f.cutActive, f.hud.Enabled = true, true; f.script.setAutoCut(true)
	for _ = 1, 6 do f.tick() end; eq(f.nativeCount("SOLVE"), 1)
	f.makeCustomer(); f.makeOrder("Top scissors"); eq(f.script.setManualGuide(true), true); f.tick(0.3)
	eq(f.script.manualController.plan.state, "WAIT_AUTO_OPERATION"); eq(f.script.autoCut, false)
	local resumed = 0
	for _, thread in ipairs(f.threads) do
		if coroutine.status(thread) == "suspended" then local ok, err = coroutine.resume(thread); assert(ok, err); resumed = resumed + 1 end
	end
	eq(resumed, 1); f.tick(0.3); eq(f.script.manualController.plan.state, "TARGET_UNAVAILABLE")
	eq(f.script.manualGuide, true); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("SOLVE"), 1); eq(#f.remoteCalls, 0)
end)
test("fresh Auto ON with both active CutStation and an open Finish waits without re-solving", function()
	local f = fixture(); f.finishOpen, f.cutActive, f.hud.Enabled = true, true, true
	f.start(); f.script.setAutoCut(true); for _ = 1, 10 do f.tick() end
	eq(f.script.controller.phase, "WAIT_FINISH"); eq(f.nativeCount("SOLVE"), 0); eq(f.nativeCount("DONE"), 0); eq(f.nativeCount("NEXT"), 0)
end)
test("reported OFF ON also works when the UI toggles happen between Heartbeats", function()
	local f = reportedPauseFixture(); f.script.setAutoCut(true); f.tick(); f.tick(1.3)
	for _ = 1, 6 do f.tick() end
	eq(f.nativeCount("NEXT"), 1); eq(f.nativeCount("SOLVE"), 2); eq(f.nativeCount("DONE"), 1); assert(f.script.controller.phase ~= "BLOCKED")
end)
test("fallback UI also supports direct Auto to Manual handoff with one toggle per mode", function()
	local f = fixture({ httpFails = true }); f.start(); f.toCutting(); eq(f.script.setManualGuide(true), true)
	f.tick(10); eq(f.script.autoCut, false); eq(f.script.manualGuide, true); eq(f.nativeCount("DONE"), 0)
	local gui = f.playerGui:FindFirstChild("BarberEmpireFallback"); local auto, manual = 0, 0
	for _, object in ipairs(gui:GetDescendants()) do
		if object:IsA("TextButton") and object.Text == "Auto Cut: OFF" then auto = auto + 1 end
		if object:IsA("TextButton") and object.Text == "Manual Guide: ON" then manual = manual + 1 end
	end
	eq(auto, 1); eq(manual, 1); eq(#f.remoteCalls, 0)
end)
test("legacy false-pause migration is restricted to the affected 3.3.0 version", function()
	local f = legacyPauseFixture(); f.shared.BarberEmpire.version = "3.2.0"; f.start()
	eq(f.script.controller.phase, "BLOCKED"); f.script.setAutoCut(true); f.tick(30); eq(#f.nativeCalls, 0)
end)
test("Rescan cannot discard a tracked yielding Done merely because all UI is closed", function()
	local f = fixture({ noFireSignal = true, yieldDone = true }); f.start(); f.toCutting(); f.tick(3); f.tick(); f.script.setAutoCut(false)
	f.finishOpen, f.cutActive, f.hud.Enabled, f.videoOpen = false, false, false, false
	f.script.retry(); eq(f.script.controller.ready, true); assert(f.script.controller.session)
	eq(coroutine.status(f.doneThread), "suspended"); eq(f.nativeCount("DONE"), 1); eq(f.nativeCount("NEXT"), 0)
	local ok, err = coroutine.resume(f.doneThread); assert(ok, err); f.videoOpen = false; f.script.retry()
	eq(f.script.controller.ready, false); eq(f.script.controller.session, nil); eq(f.script.controller.phase, "DISCOVER")
end)
print(string.format("Runtime tests (mocked): %d passed, %d failed", passed, failed))
assert(failed == 0, tostring(failed) .. " runtime test(s) failed")
