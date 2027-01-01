--[[
	Velo Hub — bike racing utility
	PlaceId: 140143617091915
	Target: Delta (mobile + PC)
]]

if _G.VeloHubLoaded then return end
_G.VeloHubLoaded = true

-- Services.
local playersService = game:GetService("Players")
local runService = game:GetService("RunService")
local virtualInputManager = game:GetService("VirtualInputManager")
local virtualUser = game:GetService("VirtualUser")
local httpService = game:GetService("HttpService")

-- State.
local State = {
	Connected = true,
	EnergyTargets = {},
	ButtonCooldown = {},
	EspMarkers = {},
	HeldKeys = {},
}

-- Constants.
local CONFIG = {
	ScanInterval = 1.2,
	SprintSpeedMin = 4,
	MaxBoostSpeed = 420,
	BoostSmooth = 0.35,
	EspColor = Color3.fromRGB(120, 220, 255),
	EnergyKeywords = { "energy", "stamina", "boost", "power", "fuel" },
	UiKeywords = {
		Queue = { "queue", "play", "find", "match", "join", "ready" },
		LockIn = { "lock", "confirm", "ready", "select", "continue" },
		Vote = { "vote", "map", "track" },
	},
	RemoteUrl = "",
}

local KEY = {
	Sprint = Enum.KeyCode.LeftShift,
	Tuck = Enum.KeyCode.C,
	Wheelie = Enum.KeyCode.Z,
}

local ACCENT = Color3.fromRGB(120, 220, 255)

-- Custom request wrapper.
local function request(options)
	local opts = options or {}
	local payload = {
		Url = opts.Url,
		Method = opts.Method or "GET",
		Headers = opts.Headers or {},
		Body = opts.Body,
	}
	local ok, response = pcall(function()
		return httpService:RequestAsync(payload)
	end)
	if not ok then return { Success = false, StatusCode = 0, Body = "" } end
	return response
end

local function log(message)
	print(("[Velo] %s"):format(tostring(message)))
end

local function waitForChild(parent, name, timeout)
	local deadline = os.clock() + (timeout or 5)
	while os.clock() < deadline do
		local child = parent:FindFirstChild(name)
		if child then return child end
		task.wait(0.1)
	end
	return nil
end

local function getCharacter()
	local player = playersService.LocalPlayer
	local character = player and player.Character
	if not character then return nil, nil, nil end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local rootPart = character.PrimaryPart or character:FindFirstChild("HumanoidRootPart")
	if not rootPart then
		for _, descendant in ipairs(character:GetChildren()) do
			if descendant:IsA("BasePart") then
				rootPart = descendant
				break
			end
		end
	end
	return character, humanoid, rootPart
end

local function dispatchKey(down, keyCode)
	local ok = pcall(function()
		virtualInputManager:SendKeyEvent(down, keyCode, false, game)
	end)
	if ok then return end
	pcall(function()
		if down then
			keypress(keyCode)
		else
			keyrelease(keyCode)
		end
	end)
end

local function pressKey(keyCode)
	if State.HeldKeys[keyCode] then return end
	State.HeldKeys[keyCode] = true
	dispatchKey(true, keyCode)
end

local function releaseKey(keyCode)
	if not State.HeldKeys[keyCode] then return end
	State.HeldKeys[keyCode] = nil
	dispatchKey(false, keyCode)
end

local function releaseAllKeys()
	for keyCode in pairs(State.HeldKeys) do
		releaseKey(keyCode)
	end
end

local function containsKeyword(text, keywords)
	local lowered = string.lower(tostring(text or ""))
	for _, keyword in ipairs(keywords) do
		if string.find(lowered, keyword, 1, true) then return true end
	end
	return false
end

-- Energy scan, reflective so it survives layout changes.
local function collectEnergyTargets()
	local targets = {}
	local player = playersService.LocalPlayer
	if not player then return targets end

	local previousMax = {}
	for _, entry in ipairs(State.EnergyTargets) do
		previousMax[entry.Key] = entry.Max
	end

	local function push(key, entry)
		entry.Key = key
		entry.Max = math.max(previousMax[key] or 0, entry.Max or 0)
		table.insert(targets, entry)
	end

	for name, value in pairs(player:GetAttributes()) do
		if type(value) == "number" and containsKeyword(name, CONFIG.EnergyKeywords) then
			push(tostring(player) .. name, {
				Kind = "Attribute",
				Object = player,
				Attribute = name,
				Max = value,
			})
		end
	end

	local character = player.Character
	if character then
		for name, value in pairs(character:GetAttributes()) do
			if type(value) == "number" and containsKeyword(name, CONFIG.EnergyKeywords) then
				push(tostring(character) .. name, {
					Kind = "Attribute",
					Object = character,
					Attribute = name,
					Max = value,
				})
			end
		end
		for _, descendant in ipairs(character:GetDescendants()) do
			if descendant:IsA("ValueBase") and containsKeyword(descendant.Name, CONFIG.EnergyKeywords) then
				local current = tonumber(descendant.Value)
				if current then
					push(tostring(descendant) .. "value", {
						Kind = "ValueBase",
						Object = descendant,
						Max = current,
					})
				end
			end
		end
	end

	for _, descendant in ipairs(player:GetDescendants()) do
		if descendant:IsA("ValueBase") and containsKeyword(descendant.Name, CONFIG.EnergyKeywords) then
			local current = tonumber(descendant.Value)
			if current then
				push(tostring(descendant) .. "value", {
					Kind = "ValueBase",
					Object = descendant,
					Max = current,
				})
			end
		end
	end

	State.EnergyTargets = targets
	return targets
end

local function enforceEnergy()
	for _, entry in ipairs(State.EnergyTargets) do
		pcall(function()
			if not entry.Object or entry.Max <= 0 then return end
			if entry.Kind == "Attribute" then
				entry.Object:SetAttribute(entry.Attribute, entry.Max)
			elseif entry.Object.Parent then
				entry.Object.Value = entry.Max
			end
		end)
	end
end

-- Movement boost: shape-based, only while already rolling.
local function applyBoost(multiplier)
	local _, _, rootPart = getCharacter()
	if not rootPart then return end
	local velocity = rootPart.AssemblyLinearVelocity
	local horizontal = Vector3.new(velocity.X, 0, velocity.Z)
	local speed = horizontal.Magnitude
	if speed < CONFIG.SprintSpeedMin then return end

	local direction = horizontal / speed
	local wanted = math.min(speed * multiplier, CONFIG.MaxBoostSpeed)
	local delta = (wanted - speed) * CONFIG.BoostSmooth
	if delta <= 0 then return end

	rootPart.AssemblyLinearVelocity = Vector3.new(
		velocity.X + direction.X * delta,
		velocity.Y,
		velocity.Z + direction.Z * delta
	)
end

-- GUI button activation for queue / lock in / vote.
local function activateButton(button)
	if firesignal then
		local ok = pcall(firesignal, button.Activated)
		if ok then return true end
	end
	local ok = pcall(function()
		local point = button.AbsolutePosition + button.AbsoluteSize / 2
		virtualInputManager:SendMouseButtonEvent(point.X, point.Y, 0, true, game, 1)
		task.wait(0.05)
		virtualInputManager:SendMouseButtonEvent(point.X, point.Y, 0, false, game, 1)
	end)
	if ok then return true end
	return pcall(function()
		clickButton(button)
	end)
end

local function scanClickable(keywords, callback)
	local player = playersService.LocalPlayer
	local playerGui = player and player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then return end

	for _, descendant in ipairs(playerGui:GetDescendants()) do
		if (descendant:IsA("TextButton") or descendant:IsA("ImageButton")) and descendant.Visible then
			local label = tostring(descendant.Name) .. " " .. tostring(descendant.Text or "")
			if containsKeyword(label, keywords) then
				local now = os.clock()
				local last = State.ButtonCooldown[tostring(descendant)]
				if not last or now - last > 4 then
					State.ButtonCooldown[tostring(descendant)] = now
					callback(descendant)
				end
			end
		end
	end
end

-- Rider ESP.
local function clearEsp()
	for _, marker in pairs(State.EspMarkers) do
		pcall(function() marker:Destroy() end)
	end
	State.EspMarkers = {}
end

local function refreshEsp()
	local active = {}
	for _, player in ipairs(playersService:GetPlayers()) do
		if player ~= playersService.LocalPlayer and player.Character then
			local character = player.Character
			active[character] = true
			local highlight = State.EspMarkers[character]
			if not highlight or highlight.Parent ~= character then
				highlight = Instance.new("Highlight")
				highlight.Adornee = character
				highlight.FillColor = CONFIG.EspColor
				highlight.FillTransparency = 0.65
				highlight.OutlineColor = CONFIG.EspColor
				highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
				highlight.Parent = character
				State.EspMarkers[character] = highlight
			end
		end
	end
	for character, highlight in pairs(State.EspMarkers) do
		if not active[character] then
			pcall(function() highlight:Destroy() end)
			State.EspMarkers[character] = nil
		end
	end
end

-- Rayfield UI.
local Rayfield = nil
do
	local ok, result = pcall(function()
		local chunk = loadstring(game:HttpGet("https://sirius.menu/rayfield"))
		if not chunk then error("loader returned nil") end
		return chunk()
	end)
	if ok and type(result) == "table" then
		Rayfield = result
	else
		warn("[Velo] Rayfield failed to load: " .. tostring(result))
		local stubTab = {}
		for _, methodName in ipairs({ "CreateSection", "CreateToggle", "CreateSlider", "CreateButton", "CreateParagraph", "CreateDropdown", "CreateDivider" }) do
			stubTab[methodName] = function() return { Set = function() end, Refresh = function() end } end
		end
		Rayfield = {
			Notify = function() end,
			Destroy = function() end,
			CreateWindow = function()
				return {
					CreateTab = function() return stubTab end,
					Notify = function() end,
				}
			end,
		}
	end
end

local Window = Rayfield:CreateWindow({
	Name = "Velo Hub",
	name = "Velo Hub",
	LoadingTitle = "Velo Hub",
	LoadingSubtitle = "bike racing utility",
	subtitle = "bike racing utility",
	ConfigurationSaving = {
		Enabled = true,
		FolderName = "VeloHub",
		FileName = "Config",
	},
	configuration = {
		enabled = true,
		folder = "VeloHub",
		fileName = "Config",
	},
	Discord = { Enabled = false, enabled = false },
	KeySystem = false,
	keySystem = false,
})

-- Create a tab whether the loader expects a string or a table.
local function createTab(title, icon)
	local ok, tab = pcall(function()
		return Window:CreateTab(title, icon)
	end)
	if ok and tab then return tab end
	ok, tab = pcall(function()
		return Window:CreateTab({ name = title, icon = icon })
	end)
	if ok and tab then return tab end
	error("Rayfield CreateTab failed: " .. tostring(tab))
end

-- Merge classic + Gen2 keys so either loader style picks up every field.
local function createElement(tab, methodName, classic, gen2)
	local merged = {}
	for key, value in pairs(classic) do merged[key] = value end
	for key, value in pairs(gen2) do merged[key] = value end
	local ok, err = pcall(function()
		tab[methodName](tab, merged)
	end)
	if not ok then warn("Rayfield " .. methodName .. " failed: " .. tostring(err)) end
end

local function notify(title, content, duration)
	local payload = {
		Title = title,
		title = title,
		Content = content,
		content = content,
		Duration = duration or 4,
		duration = duration or 4,
	}
	pcall(function() Window:Notify(payload) end)
	pcall(function() Rayfield:Notify(payload) end)
end

-- Persistent feature state, hooked by UI rows.
local Features = {
	SpeedMultiplier = 1,
	InfiniteEnergy = false,
	AutoSprint = false,
	AutoTuck = false,
	AutoWheelie = false,
	AutoQueue = false,
	AutoLockIn = false,
	AutoVote = false,
	RiderEsp = false,
	AntiAfk = false,
}

local ridingTab = createTab("Riding", 4556421911)
local raceTab = createTab("Race", 4483362458)
local visualTab = createTab("Visuals", 4483362458)
local miscTab = createTab("Misc", 4483362458)

ridingTab:CreateSection("Riding")

createElement(ridingTab, "CreateSlider", {
	Name = "Speed Multiplier",
	Range = { 1, 6 },
	Increment = 0.5,
	Suffix = "x",
	CurrentValue = 1,
	Flag = "SpeedMultiplier",
	Callback = function(value)
		Features.SpeedMultiplier = tonumber(value) or 1
	end,
}, {
	name = "Speed Multiplier",
	range = { 1, 6 },
	increment = 0.5,
	suffix = "x",
	currentValue = 1,
	flag = "SpeedMultiplier",
	callback = function(value)
		Features.SpeedMultiplier = tonumber(value) or 1
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Infinite Energy",
	CurrentValue = false,
	Flag = "InfiniteEnergy",
	Callback = function(enabled)
		Features.InfiniteEnergy = enabled
		if enabled then collectEnergyTargets() end
	end,
}, {
	name = "Infinite Energy",
	currentValue = false,
	flag = "InfiniteEnergy",
	callback = function(enabled)
		Features.InfiniteEnergy = enabled
		if enabled then collectEnergyTargets() end
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Auto Sprint",
	CurrentValue = false,
	Flag = "AutoSprint",
	Callback = function(enabled)
		Features.AutoSprint = enabled
		if not enabled then releaseKey(KEY.Sprint) end
	end,
}, {
	name = "Auto Sprint",
	currentValue = false,
	flag = "AutoSprint",
	callback = function(enabled)
		Features.AutoSprint = enabled
		if not enabled then releaseKey(KEY.Sprint) end
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Auto Tuck",
	CurrentValue = false,
	Flag = "AutoTuck",
	Callback = function(enabled)
		Features.AutoTuck = enabled
		if not enabled then releaseKey(KEY.Tuck) end
	end,
}, {
	name = "Auto Tuck",
	currentValue = false,
	flag = "AutoTuck",
	callback = function(enabled)
		Features.AutoTuck = enabled
		if not enabled then releaseKey(KEY.Tuck) end
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Auto Wheelie",
	CurrentValue = false,
	Flag = "AutoWheelie",
	Callback = function(enabled)
		Features.AutoWheelie = enabled
		if not enabled then releaseKey(KEY.Wheelie) end
	end,
}, {
	name = "Auto Wheelie",
	currentValue = false,
	flag = "AutoWheelie",
	callback = function(enabled)
		Features.AutoWheelie = enabled
		if not enabled then releaseKey(KEY.Wheelie) end
	end,
})

raceTab:CreateSection("Lobby")

createElement(raceTab, "CreateToggle", {
	Name = "Auto Queue",
	CurrentValue = false,
	Flag = "AutoQueue",
	Callback = function(enabled)
		Features.AutoQueue = enabled
	end,
}, {
	name = "Auto Queue",
	currentValue = false,
	flag = "AutoQueue",
	callback = function(enabled)
		Features.AutoQueue = enabled
	end,
})

createElement(raceTab, "CreateToggle", {
	Name = "Auto Lock In",
	CurrentValue = false,
	Flag = "AutoLockIn",
	Callback = function(enabled)
		Features.AutoLockIn = enabled
	end,
}, {
	name = "Auto Lock In",
	currentValue = false,
	flag = "AutoLockIn",
	callback = function(enabled)
		Features.AutoLockIn = enabled
	end,
})

createElement(raceTab, "CreateToggle", {
	Name = "Auto Vote Map",
	CurrentValue = false,
	Flag = "AutoVote",
	Callback = function(enabled)
		Features.AutoVote = enabled
	end,
}, {
	name = "Auto Vote Map",
	currentValue = false,
	flag = "AutoVote",
	callback = function(enabled)
		Features.AutoVote = enabled
	end,
})

visualTab:CreateSection("Riders")

createElement(visualTab, "CreateToggle", {
	Name = "Rider ESP",
	CurrentValue = false,
	Flag = "RiderEsp",
	Callback = function(enabled)
		Features.RiderEsp = enabled
		if enabled then refreshEsp() else clearEsp() end
	end,
}, {
	name = "Rider ESP",
	currentValue = false,
	flag = "RiderEsp",
	callback = function(enabled)
		Features.RiderEsp = enabled
		if enabled then refreshEsp() else clearEsp() end
	end,
})

miscTab:CreateSection("Session")

createElement(miscTab, "CreateToggle", {
	Name = "Anti AFK",
	CurrentValue = false,
	Flag = "AntiAfk",
	Callback = function(enabled)
		Features.AntiAfk = enabled
	end,
}, {
	name = "Anti AFK",
	currentValue = false,
	flag = "AntiAfk",
	callback = function(enabled)
		Features.AntiAfk = enabled
	end,
})

createElement(miscTab, "CreateButton", {
	Name = "Destroy Hub",
	Callback = function()
		State.Connected = false
		releaseAllKeys()
		clearEsp()
		_G.VeloHubLoaded = false
		pcall(function() Rayfield:Destroy() end)
	end,
}, {
	name = "Destroy Hub",
	callback = function()
		State.Connected = false
		releaseAllKeys()
		clearEsp()
		_G.VeloHubLoaded = false
		pcall(function() Rayfield:Destroy() end)
	end,
})

notify("Velo Hub", "Loaded — riding utilities ready", 4)

-- Loops.
local function isRolling()
	local _, humanoid, rootPart = getCharacter()
	if not humanoid or not rootPart or humanoid.Health <= 0 then return false end
	local velocity = rootPart.AssemblyLinearVelocity
	return Vector3.new(velocity.X, 0, velocity.Z).Magnitude > CONFIG.SprintSpeedMin
end

local function heartbeat()
	if Features.SpeedMultiplier > 1 then
		applyBoost(Features.SpeedMultiplier)
	end
	if Features.InfiniteEnergy then
		enforceEnergy()
	end

	local rolling = isRolling()
	local function sync(keyCode, enabled)
		if enabled and rolling then
			pressKey(keyCode)
		else
			releaseKey(keyCode)
		end
	end

	sync(KEY.Sprint, Features.AutoSprint)
	sync(KEY.Tuck, Features.AutoTuck)
	sync(KEY.Wheelie, Features.AutoWheelie)
end

local function maintainLoop()
	while State.Connected do
		local ok, err = pcall(function()
			if Features.InfiniteEnergy then
				collectEnergyTargets()
			end
			if Features.RiderEsp then
				refreshEsp()
			end
			if Features.AntiAfk then
				local _, humanoid = getCharacter()
				if humanoid and humanoid.Health > 0 then
					virtualUser:CaptureController()
					virtualUser:ClickButton1(Vector2.new(0, 0), workspace.CurrentCamera.CFrame)
				end
			end
			if Features.AutoQueue then
				scanClickable(CONFIG.UiKeywords.Queue, activateButton)
			end
			if Features.AutoLockIn then
				scanClickable(CONFIG.UiKeywords.LockIn, activateButton)
			end
			if Features.AutoVote then
				scanClickable(CONFIG.UiKeywords.Vote, activateButton)
			end
		end)
		if not ok then log(err) end
		task.wait(CONFIG.ScanInterval)
	end
end

if CONFIG.RemoteUrl ~= "" then
	task.spawn(function()
		local ok, response = pcall(request, { Url = CONFIG.RemoteUrl, Method = "GET" })
		if ok and response then
			log("remote config loaded")
		end
	end)
end

task.spawn(function()
	local player = playersService.LocalPlayer or playersService:GetPropertyChangedSignal("LocalPlayer"):Wait()
	waitForChild(player, "PlayerGui", 10)
	player.CharacterAdded:Connect(function()
		State.EnergyTargets = {}
		task.wait(1.5)
		if Features.InfiniteEnergy then collectEnergyTargets() end
	end)
end)

runService.Heartbeat:Connect(function()
	local ok, err = xpcall(heartbeat, debug.traceback)
	if not ok then log(err) end
end)

task.spawn(function()
	local ok, err = xpcall(maintainLoop, debug.traceback)
	if not ok then log(err) end
end)

log("loaded")

return Features
