--[[
	Velo Hub — bike racing utility
	PlaceId: 140143617091915
	Target: Delta Android / mobile first
]]

if _G.VeloHubLoaded then return end
_G.VeloHubLoaded = true

-- Services.
local playersService = game:GetService("Players")
local runService = game:GetService("RunService")
local virtualInputManager = game:GetService("VirtualInputManager")
local virtualUser = game:GetService("VirtualUser")
local httpService = game:GetService("HttpService")
local workspaceService = workspace

-- State.
local State = {
	Connected = true,
	EnergyTargets = {},
	ButtonCooldown = {},
	EspMarkers = {},
	HeldKeys = {},
	BaseSpeed = 0,
	PedalPeak = 0,
	LastAssistAt = 0,
	VelocityPart = nil,
	BodyCache = nil,
	BodyCacheAt = 0,
	LastReportSpeed = 0,
	LastReportAt = 0,
	LastEspRefresh = 0,
	LastFrameAt = 0,
	FrameGapMax = 0,
	FrameCostAvg = 0,
	FrameSpikes = 0,
	SprintTarget = 0,
	SprintAssist = false,
	SprintTapped = false,
	SprintWatchStart = 0,
	LastEnergyScan = 0,
	LastGcScan = 0,
	SprintButton = nil,
	SprintButtonScanAt = 0,
	Connections = {},
	Diagnostics = { energyTargets = 0, sprintAssist = false },
}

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

-- Constants.
local CONFIG = {
	ScanInterval = 1.2,
	SprintSpeedMin = 4,
	MaxBoostSpeed = 420,
	BoostSmooth = 0.35,
	BoostStepRatio = 0.18,
	BoostMinSpeed = 3,
	BaseSpeedAlpha = 0.06,
	BaseSpeedHold = 0.5,
	BodyScanInterval = 0.35,
	BodyScanRadius = 40,
	ReportInterval = 1.5,
	ButtonScanInterval = 0.6,
	EspInterval = 0.5,
	FrameBudget = 0.0025,
	GapWarn = 0.15,
	EspColor = Color3.fromRGB(120, 220, 255),
	EnergyScanInterval = 1.5,
	GcScanInterval = 2.5,
	SprintDetectWindow = 1.4,
	SprintDetectRatio = 1.06,
	SprintAssistMultiplier = 1.3,
	SprintAssistSmooth = 0.25,
	SprintAssistMaxStep = 2.5,
	EnergyKeywords = { "energy", "stamina", "boost", "endurance", "nitro", "turbo", "fuel" },
	GcEnergyKeywords = { "stamina", "energy", "nitro", "turbo", "endurance", "boost" },
	EnergySkipTokens = { "max", "min", "maximum", "minimum", "rate", "regen", "recovery", "loss", "cost", "drain", "duration", "delay", "cap", "speed", "multiplier", "mult", "percent" },
	SprintButtonKeywords = { "sprint", "boost", "nitro", "turbo", "dash" },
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

local energySkipSet = {}
for _, token in ipairs(CONFIG.EnergySkipTokens) do
	energySkipSet[token] = true
end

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

-- Forward declarations so the Destroy button can call shutdown before the
-- later helpers exist.
local clearEspRef, releaseAllKeysRef

local function shutdown()
	State.Connected = false
	for _, connection in ipairs(State.Connections) do
		pcall(function() connection:Disconnect() end)
	end
	State.Connections = {}
	if releaseAllKeysRef then releaseAllKeysRef() end
	if clearEspRef then clearEspRef() end
	_G.VeloHubLoaded = false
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

local function velocityOf(basePart)
	if not basePart then return 0, 0, 0, nil end
	local ok, velocity = pcall(function()
		return basePart.AssemblyLinearVelocity
	end)
	if ok and type(velocity) == "Vector3" then
		return velocity.X, velocity.Z, velocity.Y, velocity
	end
	ok, velocity = pcall(function()
		return basePart.Velocity
	end)
	if ok and type(velocity) == "Vector3" then
		return velocity.X, velocity.Z, velocity.Y, velocity
	end
	return 0, 0, 0, nil
end

local function getPlayer()
	return playersService.LocalPlayer
end

local function isPartUsable(part)
	if not part or not part.Parent then return false end
	local ok, isBasePart = pcall(function() return part:IsA("BasePart") end)
	return ok and isBasePart
end

local function partSpeed(part)
	local _, _, _, velocity = velocityOf(part)
	if not velocity then return 0 end
	return velocity.Magnitude
end

-- The bike, not the character, is the body that actually moves. It may live
-- outside the character, so fall back to a spatial scan around the rider.
local function resolveBodyPart()
	local character, humanoid = getCharacter()
	if not character then return nil end

	local seat = humanoid and humanoid.SeatPart
	if isPartUsable(seat) then
		State.BodyCache = seat
		State.BodyCacheAt = os.clock()
		return seat
	end

	local cached = State.BodyCache
	if isPartUsable(cached) and partSpeed(cached) > 0 then
		return cached
	end

	local okSeat, vehicleSeat = pcall(function()
		return character:FindFirstChildWhichIsA("VehicleSeat", true)
	end)
	if okSeat and isPartUsable(vehicleSeat) then
		State.BodyCache = vehicleSeat
		State.BodyCacheAt = os.clock()
		return vehicleSeat
	end

	local current = State.VelocityPart
	if isPartUsable(current) and partSpeed(current) > 0 then
		return current
	end

	-- Spatial scan: nearest moving part around the rider, not just inside it.
	local anchor = character.PrimaryPart or character:FindFirstChild("HumanoidRootPart")
	local origin = anchor and anchor.Position or nil
	local best, bestDistance = nil, CONFIG.BodyScanRadius
	if origin then
		local okPivot, pivot = pcall(function() return character:GetPivot() end)
		if okPivot and pivot then origin = pivot.Position end
		local params = nil
		if OverlapParams ~= nil then
			local okParams, created = pcall(function()
				return OverlapParams.new()
			end)
			if okParams and type(created) ~= "string" then params = created end
		end
		local okParts, parts = pcall(function()
			if params then
				return workspaceService:GetPartBoundsInRadius(origin, CONFIG.BodyScanRadius, params)
			end
			return workspaceService:GetPartBoundsInRadius(origin, CONFIG.BodyScanRadius)
		end)
		if okParts and type(parts) == "table" then
			for _, part in ipairs(parts) do
				if isPartUsable(part) then
					local okDist, distance = pcall(function() return (part.Position - origin).Magnitude end)
					if okDist and distance < bestDistance and partSpeed(part) > 0 then
						best, bestDistance = part, distance
					end
				end
			end
		end
	end
	if best then
		State.VelocityPart = best
		State.BodyCache = best
		State.BodyCacheAt = os.clock()
		return best
	end

	-- Last resort: the fastest part that belongs to the character.
	local okParts, descendants = pcall(function()
		return character:GetDescendants()
	end)
	local fastest, fastestSpeed = nil, 0
	if okParts then
		for _, descendant in ipairs(descendants) do
			if isPartUsable(descendant) then
				local speed = partSpeed(descendant)
				if speed > fastestSpeed then
					fastest, fastestSpeed = descendant, speed
				end
			end
		end
	end
	if fastest then
		State.BodyCache = fastest
		State.BodyCacheAt = os.clock()
		return fastest
	end

	return anchor
end

local function getBodyPart()
	local now = os.clock()
	local cached = State.BodyCache
	if cached and isPartUsable(cached) and now - State.BodyCacheAt < CONFIG.BodyScanInterval then
		local character, humanoid = getCharacter()
		local seat = humanoid and humanoid.SeatPart
		if seat and seat == cached then return cached end
		if seat and isPartUsable(seat) then
			State.BodyCache = seat
			State.BodyCacheAt = now
			return seat
		end
		return cached
	end
	return resolveBodyPart()
end

local function currentSpeed(part)
	part = part or getBodyPart()
	if not part then return 0 end
	local vx, vz = velocityOf(part)
	return math.sqrt(vx * vx + vz * vz)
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
releaseAllKeysRef = releaseAllKeys

local function containsKeyword(text, keywords)
	local lowered = string.lower(tostring(text or ""))
	for _, keyword in ipairs(keywords) do
		if string.find(lowered, keyword, 1, true) then return true end
	end
	return false
end

-- Split a field/attribute name into lowercase tokens on case and separators so
-- "MaxStamina" is a cap while "Stamina" is the value we actually want to pin.
local function splitTokens(name)
	local spaced = string.gsub(name, "(%l)(%u)", "%1 %2")
	spaced = string.gsub(spaced, "[^%w]+", " ")
	local tokens = {}
	for token in string.gmatch(spaced, "%S+") do
		table.insert(tokens, string.lower(token))
	end
	return tokens
end

local function isEnergyName(name)
	if type(name) ~= "string" or name == "" then return false end
	local tokens = splitTokens(name)
	if #tokens == 0 then tokens = { string.lower(name) } end

	local skipSet = energySkipSet
	local hasKeyword = false
	local keywordIndex = nil
	for index, token in ipairs(tokens) do
		if skipSet[token] then return false end
		if not hasKeyword and containsKeyword(token, CONFIG.EnergyKeywords) then
			hasKeyword = true
			keywordIndex = index
		end
	end
	if not hasKeyword then return false end
	-- a keyword token must be the whole token, not a substring of a longer word
	local token = tokens[keywordIndex]
	for _, keyword in ipairs(CONFIG.EnergyKeywords) do
		if token == keyword then return true end
	end
	return containsKeyword(token, CONFIG.EnergyKeywords)
end

-- Energy: instances (attributes, ValueBase) + a table scan for the client state.
local function bikeModelFor(character, humanoid)
	if not character then return nil end
	local seat = humanoid and humanoid.SeatPart
	if seat and seat.Parent and seat.Parent ~= character then
		return seat.Parent
	end
	local ok, vehicleSeat = pcall(function()
		return character:FindFirstChildWhichIsA("VehicleSeat", true)
	end)
	if ok and vehicleSeat and vehicleSeat.Parent then
		return vehicleSeat.Parent
	end
	return nil
end

local function mergeTargets(previous, collected)
	local previousMax = {}
	for _, entry in ipairs(previous) do
		previousMax[entry.Key] = entry.Max
	end
	local merged = {}
	for _, entry in ipairs(collected) do
		entry.Max = math.max(previousMax[entry.Key] or 0, entry.Max or 0)
		merged[entry.Key] = entry
	end
	-- keep previously known targets that the scan did not see this pass
	for _, entry in ipairs(previous) do
		if not merged[entry.Key] then
			local alive = true
			if entry.Kind == "ValueBase" and not entry.Object.Parent then
				alive = false
			end
			if alive then
				merged[entry.Key] = entry
			end
		end
	end
	local list = {}
	for _, entry in pairs(merged) do
		table.insert(list, entry)
	end
	return list
end

local function scanInstances()
	local targets = {}
	local player = playersService.LocalPlayer
	if not player then return targets end

	local function push(entry)
		local parts = { tostring(entry.Object), tostring(entry.Attribute or ""), tostring(entry.Field or "") }
		entry.Key = table.concat(parts, "|")
		table.insert(targets, entry)
	end

	local function scanAttributes(object)
		if not object then return end
		local attributes = object:GetAttributes()
		-- "<Name>Max"/"Max<Name>" siblings give the real cap when present
		local lowerMap = {}
		for key, value in pairs(attributes) do
			if type(key) == "string" and type(value) == "number" then
				lowerMap[string.lower(key)] = value
			end
		end
		for name, value in pairs(attributes) do
			if type(value) == "number" and isEnergyName(name) then
				local base = string.lower(name)
				local cap = lowerMap["max" .. base] or lowerMap[base .. "max"] or lowerMap[base .. "cap"]
				push({
					Kind = "Attribute",
					Object = object,
					Attribute = name,
					Max = math.max(value, (type(cap) == "number" and cap) or 0),
				})
			end
		end
	end

	local function scanValues(container)
		if not container then return end
		for _, descendant in ipairs(container:GetDescendants()) do
			if descendant:IsA("ValueBase") and isEnergyName(descendant.Name) then
				local current = tonumber(descendant.Value)
				if current then
					push({ Kind = "ValueBase", Object = descendant, Max = current })
				end
			end
		end
	end

	scanAttributes(player)
	scanValues(player)

	local character, humanoid = getCharacter()
	scanAttributes(character)
	scanValues(character)

	local bike = bikeModelFor(character, humanoid)
	if bike then
		scanAttributes(bike)
		scanValues(bike)
		-- the bike may hold the rider stats on its parts
		if bike == character then
			scanAttributes(bike)
		end
	end

	return targets
end

local function scanGc()
	if type(getgc) ~= "function" then return {} end
	local targets = {}
	pcall(function()
		local pool = getgc(true)
		if type(pool) ~= "table" then return end
		for _, item in ipairs(pool) do
			if type(item) == "table" then
				local matches
				for key, value in pairs(item) do
					if type(key) == "string" and type(value) == "number" and isEnergyName(key) and containsKeyword(key, CONFIG.GcEnergyKeywords) then
						matches = matches or {}
						table.insert(matches, { key = key, value = value })
					end
				end
				if matches then
					local lower = {}
					for key, value in pairs(item) do
						if type(key) == "string" then lower[string.lower(key)] = value end
					end
					for _, match in ipairs(matches) do
						local base = string.lower(match.key)
						local cap
						local patterns = {
							"max" .. base,
							base .. "max",
							base .. "cap",
							"max" .. base .. "value",
							base .. "_max",
						}
						for _, pattern in ipairs(patterns) do
							local candidate = lower[pattern]
							if type(candidate) == "number" and candidate > 0 then
								cap = candidate
								break
							end
						end
						table.insert(targets, {
							Key = "gc|" .. tostring(item) .. "|" .. match.key,
							Kind = "Field",
							Object = item,
							Field = match.key,
							Max = cap or match.value,
						})
					end
				end
			end
		end
	end)
	return targets
end

local function collectEnergyTargets(force)
	local now = os.clock()
	local collected = {}

	for _, entry in ipairs(scanInstances()) do
		table.insert(collected, entry)
	end

	if now - State.LastGcScan >= CONFIG.GcScanInterval or force then
		State.LastGcScan = now
		for _, entry in ipairs(scanGc()) do
			table.insert(collected, entry)
		end
	end

	State.EnergyTargets = mergeTargets(State.EnergyTargets, collected)
	State.Diagnostics.energyTargets = #State.EnergyTargets
	return State.EnergyTargets
end

local function enforceEnergy()
	for _, entry in ipairs(State.EnergyTargets) do
		pcall(function()
			if not entry.Object or not entry.Max or entry.Max <= 0 then return end
			if entry.Kind == "Attribute" then
				entry.Object:SetAttribute(entry.Attribute, entry.Max)
			elseif entry.Kind == "ValueBase" then
				if entry.Object.Parent then
					entry.Object.Value = entry.Max
				end
			elseif entry.Kind == "Field" then
				if entry.Object[entry.Field] ~= entry.Max then
					entry.Object[entry.Field] = entry.Max
				end
			end
		end)
	end
end

-- Movement shaping: only while already rolling.
local function applyTargetSpeed(wanted, smooth, maxStep, part)
	part = part or getBodyPart()
	if not part then return false end
	local vx, vz, vy, velocity = velocityOf(part)
	if not velocity then return false end
	local speed = math.sqrt(vx * vx + vz * vz)
	if speed < CONFIG.BoostMinSpeed then return false end

	wanted = math.min(wanted, CONFIG.MaxBoostSpeed)
	if speed >= wanted then return false end

	local unit = speed > 0 and (vx / speed) or 0
	local unitZ = speed > 0 and (vz / speed) or 1
	local delta = (wanted - speed) * (smooth or CONFIG.BoostSmooth)
	if maxStep and delta > maxStep then delta = maxStep end

	local ok = pcall(function()
		part.AssemblyLinearVelocity = Vector3.new(
			velocity.X + unit * delta,
			velocity.Y,
			velocity.Z + unitZ * delta
		)
	end)
	if not ok then
		ok = pcall(function()
			part.Velocity = Vector3.new(
				velocity.X + unit * delta,
				velocity.Y,
				velocity.Z + unitZ * delta
			)
		end)
	end
	if ok then
		State.LastAssistAt = os.clock()
		State.LastReportAt = os.clock()
		State.LastReportSpeed = wanted
	end
	return ok
end

-- Speed Multiplier: compared against the rolling baseline, never against the
-- current speed, so it cannot chase its own decay and stall.
local function applyBoost(multiplier)
	local part = getBodyPart()
	if not part then return false end
	local speed = currentSpeed()
	if speed < CONFIG.BoostMinSpeed then return false end

	local baseline = State.BaseSpeed
	if baseline <= 0 then
		-- first frame after toggling on: this speed is still the un-boosted one
		baseline = speed
		State.BaseSpeed = speed
	elseif speed > baseline and (os.clock() - State.LastAssistAt) > CONFIG.BaseSpeedHold then
		-- the baseline may only rise, and only from a speed the script did not
		-- produce itself: a game-side slowdown can never drag the target down,
		-- and the boost cannot inflate its own baseline to the cap
		baseline = baseline + (speed - baseline) * CONFIG.BaseSpeedAlpha
		State.BaseSpeed = baseline
	end

	local wanted = math.min(baseline * multiplier, CONFIG.MaxBoostSpeed)
	if speed >= wanted then return false end

	local delta = (wanted - speed) * CONFIG.BoostSmooth
	local maxStep = math.max(1, baseline * CONFIG.BoostStepRatio)
	if delta > maxStep then delta = maxStep end

	local ok = applyTargetSpeed(speed + delta, 1, nil, part)
	if ok then
		State.LastAssistAt = os.clock()
	end
	return ok
end

-- GUI activation for queue / lock in / vote / sprint.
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

local function findSprintButton()
	local player = playersService.LocalPlayer
	local playerGui = player and player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then return nil end

	local cached = State.SprintButton
	if cached and cached.Parent then
		local ok, inside = pcall(function() return cached:IsDescendantOf(playerGui) end)
		if ok and inside then return cached end
	end

	-- throttled: a full PlayerGui walk every frame is too heavy on mobile
	local now = os.clock()
	if now - State.SprintButtonScanAt < CONFIG.ButtonScanInterval then return nil end
	State.SprintButtonScanAt = now
	State.SprintButton = nil

	for _, descendant in ipairs(playerGui:GetDescendants()) do
		if (descendant:IsA("TextButton") or descendant:IsA("ImageButton")) and descendant.Visible then
			local label = tostring(descendant.Name) .. " " .. tostring(descendant.Text or "")
			if containsKeyword(label, CONFIG.SprintButtonKeywords) then
				State.SprintButton = descendant
				return descendant
			end
		end
	end
	return nil
end

-- Sprint: key hold, one mobile touch-button tap, then a fixed-target speed assist.
-- The sprint button on mobile is a toggle, so it is tapped once per session;
-- re-tapping it is what made speed jump down and up.
local function resetSprintAssist()
	State.SprintAssist = false
	State.SprintTapped = false
	State.SprintTarget = 0
	State.SprintWatchStart = 0
	State.Diagnostics.sprintAssist = false
end

local function tapSprintButton()
	if State.SprintTapped then return end
	local button = findSprintButton()
	if not button then return end
	State.SprintTapped = true
	pcall(activateButton, button)
end

local function updateSprint(rolling, speed)
	if not Features.AutoSprint then
		releaseKey(KEY.Sprint)
		resetSprintAssist()
		return
	end

	if not rolling then
		releaseKey(KEY.Sprint)
		State.SprintWatchStart = 0
		if State.SprintAssist then
			applyTargetSpeed(State.SprintTarget, CONFIG.SprintAssistSmooth, CONFIG.SprintAssistMaxStep)
		end
		return
	end

	pressKey(KEY.Sprint)
	tapSprintButton()

	local now = os.clock()
	if State.SprintWatchStart == 0 then
		State.SprintWatchStart = now
	end

	if not State.SprintAssist and now - State.SprintWatchStart >= CONFIG.SprintDetectWindow then
		local baseline = State.BaseSpeed
		if baseline > CONFIG.SprintSpeedMin and speed <= baseline * CONFIG.SprintDetectRatio then
			State.SprintAssist = true
			State.Diagnostics.sprintAssist = true
			log("sprint input not detected — speed assist enabled")
		end
	end

	if State.SprintAssist then
		-- holding the assist counts as "script is driving", so the baseline
		-- is not re-learned from the speed the assist itself produced
		State.LastAssistAt = os.clock()
		-- Target is a floor that only ever rises, so a game-side slowdown
		-- cannot drag the target down with it.
		local candidate = State.BaseSpeed * CONFIG.SprintAssistMultiplier
		if candidate > State.SprintTarget then State.SprintTarget = candidate end
		if State.SprintTarget > CONFIG.BoostMinSpeed then
			applyTargetSpeed(State.SprintTarget, CONFIG.SprintAssistSmooth, CONFIG.SprintAssistMaxStep)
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
clearEspRef = clearEsp

local function refreshEsp()
	local now = os.clock()
	if now - State.LastEspRefresh < CONFIG.EspInterval then return end
	State.LastEspRefresh = now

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
	LoadingSubtitle = "mobile / Delta build",
	subtitle = "mobile / Delta build",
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
		State.BaseSpeed = 0
		State.PedalPeak = 0
		State.SprintTarget = 0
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
		State.BaseSpeed = 0
		State.PedalPeak = 0
		State.SprintTarget = 0
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Infinite Stamina",
	CurrentValue = false,
	Flag = "InfiniteEnergy",
	Callback = function(enabled)
		Features.InfiniteEnergy = enabled
		if enabled then
			State.LastGcScan = 0
			collectEnergyTargets(true)
			notify("Infinite Stamina", ("tracking %d values"):format(#State.EnergyTargets), 4)
		else
			State.EnergyTargets = {}
		end
	end,
}, {
	name = "Infinite Stamina",
	currentValue = false,
	flag = "InfiniteEnergy",
	callback = function(enabled)
		Features.InfiniteEnergy = enabled
		if enabled then
			State.LastGcScan = 0
			collectEnergyTargets(true)
			notify("Infinite Stamina", ("tracking %d values"):format(#State.EnergyTargets), 4)
		else
			State.EnergyTargets = {}
		end
	end,
})

createElement(ridingTab, "CreateToggle", {
	Name = "Auto Sprint",
	CurrentValue = false,
	Flag = "AutoSprint",
	Callback = function(enabled)
		Features.AutoSprint = enabled
		if not enabled then
			releaseKey(KEY.Sprint)
			resetSprintAssist()
		end
	end,
}, {
	name = "Auto Sprint",
	currentValue = false,
	flag = "AutoSprint",
	callback = function(enabled)
		Features.AutoSprint = enabled
		if not enabled then
			releaseKey(KEY.Sprint)
			resetSprintAssist()
		end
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
	Name = "Diagnostics",
	Callback = function()
		collectEnergyTargets(true)
		local kinds = {}
		for _, entry in ipairs(State.EnergyTargets) do
			kinds[entry.Kind] = (kinds[entry.Kind] or 0) + 1
		end
		local button = findSprintButton()
		local body = getBodyPart()
		log(("body=%s path=%s speed=%.1f"):format(
			body and body.Name or "none",
			body and tostring(body:GetFullName()) or "none",
			currentSpeed()
		))
		-- nearby candidates, so we can see what the spatial scan could pick
		local character, humanoid = getCharacter()
		local anchor = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
		local origin = anchor and anchor.Position or nil
		if origin then
			local params = nil
			if OverlapParams ~= nil then
				local okParams, created = pcall(function() return OverlapParams.new() end)
				if okParams then params = created end
			end
			local okParts, parts = pcall(function()
				if params then
					return workspaceService:GetPartBoundsInRadius(origin, CONFIG.BodyScanRadius, params)
				end
				return workspaceService:GetPartBoundsInRadius(origin, CONFIG.BodyScanRadius)
			end)
			if okParts and type(parts) == "table" then
				local shown = 0
				for _, part in ipairs(parts) do
					if isPartUsable(part) then
						local seater = nil
						local okSeat = pcall(function() return part:FindFirstChild("SeatWeld") end)
						log(("  part %s vel=%.1f seat=%s"):format(
							tostring(part:GetFullName()),
							partSpeed(part),
							tostring(humanoid and humanoid.SeatPart == part)
						))
						shown = shown + 1
						if shown >= 8 then break end
					end
				end
			end
		end
		log(("targets=%d (attr=%d value=%d field=%d) getgc=%s sprintButton=%s assist=%s tapped=%s peak=%.1f target=%.1f"):format(
			#State.EnergyTargets,
			kinds.Attribute or 0,
			kinds.ValueBase or 0,
			kinds.Field or 0,
			tostring(type(getgc) == "function"),
			button and button.Name or "none",
			tostring(State.SprintAssist),
			tostring(State.SprintTapped),
			State.PedalPeak,
			State.SprintTarget
		))
		for index, entry in ipairs(State.EnergyTargets) do
			if index > 12 then break end
			local label = entry.Attribute or entry.Field or (entry.Object and entry.Object.Name) or "?"
			log(("  %s %s max=%s"):format(entry.Kind, tostring(label), tostring(entry.Max)))
		end
		log(("cost=%.2fms gap=%.0fms spikes=%d"):format(
			State.FrameCostAvg * 1000,
			State.FrameGapMax * 1000,
			State.FrameSpikes
		))
		notify("Diagnostics", ("%d values tracked, sprint button: %s"):format(#State.EnergyTargets, button and button.Name or "none"), 6)
	end,
}, {
	name = "Diagnostics",
	callback = function()
		collectEnergyTargets(true)
		local button = findSprintButton()
		notify("Diagnostics", ("%d values tracked, sprint button: %s"):format(#State.EnergyTargets, button and button.Name or "none"), 6)
	end,
})

createElement(miscTab, "CreateButton", {
	Name = "Destroy Hub",
	Callback = function()
		shutdown()
		pcall(function() Rayfield:Destroy() end)
	end,
}, {
	name = "Destroy Hub",
	callback = function()
		shutdown()
		pcall(function() Rayfield:Destroy() end)
	end,
})

notify("Velo Hub", "Loaded — mobile build", 4)

-- Loops.
local function isRolling(part)
	local _, humanoid = getCharacter()
	if not humanoid or humanoid.Health <= 0 then return false end
	return currentSpeed(part) > CONFIG.BoostMinSpeed
end

local function heartbeat()
	-- Frame-gap watch: a gap bigger than GapWarn means the game stalled, not us.
	local now = os.clock()
	local gap = State.LastFrameAt > 0 and (now - State.LastFrameAt) or 0
	State.LastFrameAt = now
	if gap > State.FrameGapMax then State.FrameGapMax = gap end
	if gap > CONFIG.GapWarn then State.FrameSpikes = State.FrameSpikes + 1 end

	local startedAt = os.clock()
	local body = getBodyPart()
	local speed = currentSpeed(body)
	local rolling = isRolling(body)
	local boosting = Features.SpeedMultiplier > 1

	-- Rolling baseline: smoothed and nudged up fast, eased down slowly.
	-- Only learn from frames the script is not driving. A write we
	-- just made counts as script-driven for BaseSpeedHold seconds after it.
	local driven = (os.clock() - State.LastAssistAt <= CONFIG.BaseSpeedHold) or boosting
	if rolling and not Features.AutoSprint and not driven then
		local baseline = State.BaseSpeed
		if baseline <= 0 then
			baseline = speed
		else
			local alpha = speed > baseline and CONFIG.BaseSpeedAlpha * 3 or CONFIG.BaseSpeedAlpha
			baseline = baseline + (speed - baseline) * alpha
		end
		State.BaseSpeed = baseline
		if speed > State.PedalPeak then State.PedalPeak = speed end
	end

	if boosting then
		applyBoost(Features.SpeedMultiplier)
	end

	if os.clock() - startedAt > CONFIG.FrameBudget then
		-- over budget: do the cheap part only, skip the rest of this frame
		State.FrameCostAvg = State.FrameCostAvg * 0.9 + (os.clock() - startedAt) * 0.1
		return
	end

	if Features.InfiniteEnergy then
		enforceEnergy()
	end

	updateSprint(rolling, speed)

	local function sync(keyCode, enabled)
		if enabled and rolling then
			pressKey(keyCode)
		else
			releaseKey(keyCode)
		end
	end

	sync(KEY.Tuck, Features.AutoTuck)
	sync(KEY.Wheelie, Features.AutoWheelie)

	State.FrameCostAvg = State.FrameCostAvg * 0.9 + (os.clock() - startedAt) * 0.1
end

local function maintainLoop()
	while State.Connected do
		local ok, err = pcall(function()
			local now = os.clock()
			local reportOn = Features.SpeedMultiplier > 1 or Features.AutoSprint
			if reportOn and now - State.LastReportAt >= CONFIG.ReportInterval then
				State.LastReportAt = now
				local part = getBodyPart()
				local speed = currentSpeed()
				local last = tonumber(State.LastReportSpeed) or 0
				State.LastReportSpeed = speed
				local drop = last > 0 and speed < last * 0.9
				log(("speed=%.1f last=%.1f part=%s written=%s base=%.1f target=%.1f cost=%.2fms gap=%.0fms spikes=%d%s"):format(
					speed,
					last,
					part and part.Name or "none",
					tostring(now - State.LastAssistAt < CONFIG.BaseSpeedHold),
					State.BaseSpeed,
					State.SprintTarget,
					State.FrameCostAvg * 1000,
					State.FrameGapMax * 1000,
					State.FrameSpikes,
					drop and "  <-- DROP" or ""
				))
				State.FrameGapMax = 0
			end
			if Features.InfiniteEnergy and now - State.LastEnergyScan >= CONFIG.EnergyScanInterval then
				State.LastEnergyScan = now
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
		State.BaseSpeed = 0
		State.PedalPeak = 0
		State.VelocityPart = nil
		resetSprintAssist()
		State.SprintButton = nil
		State.EnergyTargets = {}
		task.wait(1.5)
		if Features.InfiniteEnergy then collectEnergyTargets(true) end
	end)
end)

table.insert(State.Connections, runService.Heartbeat:Connect(function()
	local ok, err = xpcall(heartbeat, debug.traceback)
	if not ok then log(err) end
end))

task.spawn(function()
	local ok, err = xpcall(maintainLoop, debug.traceback)
	if not ok then log(err) end
end)

log("loaded")

return Features
