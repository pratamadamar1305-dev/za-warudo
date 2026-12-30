-- D Hub | Forsaken — Rayfield hub
-- Client-side utilities for Forsaken. Use an alt account; ESP/stamina are
-- low-risk, automation/teleport features are obvious to spectators.
if getgenv().ForsakenDHub then
	getgenv().ForsakenDHub.stop()
	task.wait(0.4)
end

-- Services.
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera
local origFov = Camera and Camera.FieldOfView or 70
-- The Camera instance is replaced on every respawn, so never cache it blindly.
local function getCamera()
	local cam = Workspace.CurrentCamera
	if cam then Camera = cam end
	return Camera
end

-- Newer Forsaken builds send RemoteEvent arguments as buffers (Roblox "buffer"
-- library). Older builds take plain strings. Build BOTH forms once so every
-- ability call can fire the proven payload and fall back to the other if the
-- game silently ignores it.
local HAS_BUFFER = type(buffer) == "table" and type(buffer.fromstring) == "function"
local function encodeAbilityName(name)
	-- Wire form captured from a working script: {3, 5, 0, 0, 0, <ascii bytes>}
	-- i.e. buffer "\3\5\0\0\0" .. name  (tag 3, length 5, u32 length, bytes).
	if not HAS_BUFFER then return nil end
	local ok, b = pcall(buffer.fromstring, "\3\5\0\0\0" .. name)
	if ok then return b end
	return nil
end
local ABILITY_PAYLOADS = {}
local function abilityPayload(name)
	local p = ABILITY_PAYLOADS[name]
	if not p then
		p = { plain = { "UseActorAbility", name } }
		local enc = encodeAbilityName(name)
		if enc then p.buffered = { "UseActorAbility", { enc } } end
		ABILITY_PAYLOADS[name] = p
	end
	return p
end

-- Config (read live by the loops).
local Config = {
	PlayerEsp = false,
	EspSurvivors = true,
	EspKillers = true,
	ShowName = true,
	ShowDistance = true,
	ShowHealth = true,
	SurvivorColor = Color3.fromRGB(0, 255, 0),
	KillerColor = Color3.fromRGB(255, 40, 40),

	GeneratorEsp = false,
	GeneratorColor = Color3.fromRGB(255, 165, 0),

	ItemEsp = false,
	ItemColor = Color3.fromRGB(0, 191, 255),

	-- Generator system.
	-- "Open a generator and let the hub draw the wires for you, at whatever speed
	-- you set." SolveStepDelay is the pause between one drawn cell and the next,
	-- so a bigger number = slower and more human-looking, smaller = instant.
	AutoSolve = false,      -- legacy: fire the repair remote while standing close
	SolveRange = 9,
	GenAutoOpen = false,     -- walk to the nearest generator and open it (prompt)
	GenAutoFarm = false,     -- do every generator on the map, one after another
	GenAutoSolve = false,    -- solve the Numberlink puzzle once it is open
	GenStepDelay = 0.08,     -- seconds between drawn cells (0.02 = near instant)
	GenPairDelay = 0.25,     -- seconds between one finished wire and the next
	GenLegitSpeed = false,   -- switch to GenLegitDelay when someone is near/watching
	GenLegitDelay = 0.6,
	GenHidePuzzle = false,   -- hide the puzzle window while it solves
	GenTeleport = true,      -- teleport to the generator instead of walking
	GenAvoidKiller = true,   -- don't start/continue while the killer is close
	GenKillerRange = 30,
	GenStopWhenHit = true,   -- abandon the generator when you take damage

	-- Which of the four generator minigames to solve (each is independent, because
	-- they are completely different games and you may only want some of them).
	GenSolveFlow = true,     -- Dot Numberlink  (7x7 wires)
	GenSolveBlob = true,     -- Blob Numberlink (drag blobs to their twin)
	GenSolveGear = true,     -- Gears           (collect + spin to seat)
	GenSolveLock = true,     -- Locks           (hit the needle on the white mark)
	-- Gears
	GenGearTurnDegrees = 15, -- degrees per turn step (1-90)
	GenGearTurnDelay = 6,    -- ms between turn steps (0-200)
	GenGearAutoCollect = true, -- fetch gears off the map before using the machine
	-- Locks
	GenLockAntiMiss = true,  -- swallow badly-timed presses so progress never resets
	GenLockLead = 0.02,      -- seconds of lead when judging the needle position
	AutoPickup = false,
	PickupRange = 20,

	InfiniteStamina = false,
	SpeedEnabled = false,
	WalkSpeed = 26,
	Noclip = false,
	TpWalk = false,
	TpWalkSpeed = 30,

	HitboxExpander = false,
	HitboxSize = 6,
	AutoBlock = false,
	AutoBlockRange = 18,   -- reference detection range for working auto-block scripts
	AutoBlockPing = 0.05,  -- extra lead time before the hit lands (0 - 0.4s)
	AutoBlockFacing = false, -- optional: only block when the killer faces you (OFF by default —
	-- --- timing (added because auto-block was landing too late) ---
	-- The old code waited a per-killer 0.1-0.5s AFTER spotting the swing before
	-- firing, which is longer than a Forsaken swing takes to land. Blocking a
	-- little EARLY is nearly free; blocking a little LATE costs you the hit.
	AutoBlockUseSwingDelay = false, -- false = fire the instant a swing is seen (recommended)
	AutoBlockLeadMs = 0,     -- fire this many ms EARLIER still (0-150), subtracted from any delay
	AutoBlockHold = true,    -- raise the block BEFORE the swing when a killer is a threat
	AutoBlockHoldRange = 15, -- how close a killer must be for the pre-emptive block
	AutoBlockHoldRefresh = 0.25, -- re-raise the block if it drops while the threat is still there
	AutoBlockOnStepped = true,   -- react before the physics step instead of after it
	AutoBlockStrictReady = false, -- true = never fire while the cooldown label says so
	                       -- in Forsaken a swing lands even if you are behind the killer)
	AutoBlockPredictive = true, -- timing fallback when the swing animation is unknown
	AutoBlockMode = "Hybrid", -- "Hybrid" | "Button" | "Remote" | "KeyPress"
	AutoBlockPunch = false, -- guest 1337 parry: punch right after a successful block
	AntiKnockback = false,
	KillAura = false,
	KillAuraRange = 20,

	Fov = 70,
	SkipCutscene = false,
	AutoLobby = false,
}

-- Known character names for role detection (fallback heuristic).
local KILLER_NAMES = {
	["John Doe"] = true, ["1x1x1x1"] = true, ["c00lkidd"] = true, ["Coolkidd"] = true,
	["Jason"] = true, ["Slasher"] = true, ["Noli"] = true, ["Guest 666"] = true,
	["Azure"] = true, ["Nosferatu"] = true, ["Jane Doe"] = true, ["Vapor"] = true,
	["Rosemary"] = true, ["WYST"] = true, ["Niloticus"] = true, ["Springtrap"] = true,
	["Jeff The Killer"] = true, ["Inkfell"] = true, ["PCX"] = true, ["Baldi"] = true,
}
local SURVIVOR_NAMES = {
	["Noob"] = true, ["Elliot"] = true, ["Guest 1337"] = true, ["Builderman"] = true,
	["Shedletsky"] = true, ["Two Time"] = true, ["Dusekkar"] = true, ["Chance"] = true,
	["Taph"] = true, ["007n7"] = true, ["Veeronica"] = true, ["Dummy"] = true,
}
local ITEM_NAMES = {
	["medkit"] = true, ["bloxy cola"] = true, ["cola"] = true, ["pizza"] = true,
	["pizzabox"] = true, ["potion"] = true, ["boombox"] = true, ["cake"] = true,
	["pizza box"] = true,
}

-- State / cleanup registries.
local connections = {}
local espPlayers = {}
local playerChars = {} -- always-tracked characters (independent of ESP toggle)
local espGenerators = {}
local espItems = {}
local cachedGenerators = {}
local cachedItems = {}
local originalSizes = {}
local lastScan = 0
local lastUi = 0
local lastRemoteFlush = 0

-- Helpers.
-- some executors do not provide typeof(); fall back to a type check
local function isVector3(v)
	if v == nil then return false end
	if type(typeof) == "function" then
		local ok, res = pcall(typeof, v)
		if ok then return res == "Vector3" end
	end
	return type(v) == "table" and type(v.X) == "number" and type(v.Y) == "number" and type(v.Z) == "number"
end

local function getHRP()
	local char = LocalPlayer.Character
	return char and char:FindFirstChild("HumanoidRootPart")
end

local Rayfield
local function notify(title, content, duration)
	pcall(function()
		Rayfield:Notify({ Title = title, Content = content, Duration = duration or 4 })
	end)
end

local function getPrimary(obj)
	if not obj then return nil end
	local part
	pcall(function()
		if obj:IsA("BasePart") then part = obj; return end
		if obj:IsA("Model") then
			if obj.PrimaryPart then part = obj.PrimaryPart; return end
			part = obj:FindFirstChildWhichIsA("BasePart")
		end
	end)
	return part
end

-- Safe debug name: some instances (and mocked/proxied ones) may not answer
-- GetFullName(); diagnostics must never be the thing that throws.
local function fullName(obj)
	local name = "?"
	pcall(function()
		if not obj then name = "nil"; return end
		if type(obj.GetFullName) == "function" then name = obj:GetFullName(); return end
		name = tostring(obj.Name or obj)
	end)
	return tostring(name)
end

-- Remote lookup: build a name->RemoteEvent index once (cheap) and query it,
-- instead of walking all of ReplicatedStorage on every call. The index is
-- rebuilt on each 15s cache flush (espUpdate) and at startup.
local remoteCache = {}
local remoteIndex = {}
local remoteIndexBuiltAt = 0
local function rebuildRemoteIndex()
	remoteIndex = {}
	remoteIndexBuiltAt = tick()
	pcall(function()
		for _, v in ipairs(ReplicatedStorage:GetDescendants()) do
			if v:IsA("RemoteEvent") then
				table.insert(remoteIndex, { name = v.Name:lower(), remote = v })
			end
		end
	end)
end
local function getRemote(sub)
	if remoteCache[sub] ~= nil then return remoteCache[sub] end
	-- Don't get stuck with a stale "not found" answer: if the index is empty or
	-- older than 10s, rebuild before concluding the remote doesn't exist.
	if #remoteIndex == 0 or tick() - remoteIndexBuiltAt > 10 then rebuildRemoteIndex() end
	local subL = sub:lower()
	local found
	for _, entry in ipairs(remoteIndex) do
		if entry.name:find(subL, 1, true) then
			found = entry.remote
			break
		end
	end
	if found then remoteCache[sub] = found end -- only cache positive hits
	return found
end
-- Like getRemote, but prints the resolved remote once for diagnostics.
local loggedRemotes = {}
local function findRemoteLog(sub)
	local r = getRemote(sub)
	if r and not loggedRemotes[sub] then
		loggedRemotes[sub] = true
		print("[D Hub] Remote resolved:", sub, "->", fullName(r))
	end
	return r
end

-- Role detection: attribute checks first, then name heuristic.
local function isKiller(player, char)
	char = char or player.Character
	local ok1, a = pcall(function() return player:GetAttribute("Killer") end)
	if ok1 and a == true then return true end
	local ok2, b = pcall(function() return char and char:GetAttribute("Killer") end)
	if ok2 and b == true then return true end
	if char and char.Name and KILLER_NAMES[char.Name] then return true end
	if char and char.Name and SURVIVOR_NAMES[char.Name] then return false end
	return false
end

-- ============================================================
-- ESP: players
-- ============================================================
local function createPlayerEsp(player)
	if player == LocalPlayer then return end
	local char = player.Character
	if not char then return end
	local hl = Instance.new("Highlight")
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.FillTransparency = 0.6
	hl.OutlineTransparency = 0
	hl.Parent = char
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.new(0, 220, 0, 60)
	bb.StudsOffset = Vector3.new(0, 3.2, 0)
	bb.AlwaysOnTop = true
	bb.Parent = char
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.TextStrokeTransparency = 0.2
	label.TextScaled = true
	label.Font = Enum.Font.Code
	label.Parent = bb
	espPlayers[player] = { hl = hl, bb = bb, label = label }
end

local function removePlayerEsp(player)
	local v = espPlayers[player]
	if v then
		pcall(function()
			if v.hl then v.hl:Destroy() end
			if v.bb then v.bb:Destroy() end
		end)
		espPlayers[player] = nil
	end
end

local function refreshPlayerEsp()
	for player, char in pairs(playerChars) do
		if Config.PlayerEsp and not espPlayers[player] then
			createPlayerEsp(player)
		elseif not Config.PlayerEsp and espPlayers[player] then
			removePlayerEsp(player)
		end
	end
end

local function updatePlayerEsp()
	local myHrp = getHRP()
	for player, char in pairs(playerChars) do
		if Config.PlayerEsp then
			if not espPlayers[player] then createPlayerEsp(player) end
		else
			if espPlayers[player] then removePlayerEsp(player) end
		end
		local v = espPlayers[player]
		if v and char then
			pcall(function()
			local hrp = char:FindFirstChild("HumanoidRootPart")
			local hum = char:FindFirstChildOfClass("Humanoid")
			if not hrp or not hum then
				removePlayerEsp(player)
			else
				local killer = isKiller(player, char)
				local show = (killer and Config.EspKillers) or (not killer and Config.EspSurvivors)
				if not show then
					if v.hl then v.hl.Enabled = false end
					if v.bb then v.bb.Enabled = false end
				else
					local color = killer and Config.KillerColor or Config.SurvivorColor
					if v.hl then
						v.hl.Enabled = true
						v.hl.Adornee = char
						v.hl.FillColor = color
						v.hl.OutlineColor = color
					end
					if v.bb then
						v.bb.Enabled = true
						v.bb.Adornee = hrp
					end
					if v.label then
						v.label.TextColor3 = color
						local text = ""
						if Config.ShowName then
							text = text .. (player.DisplayName or player.Name) .. "\n"
						end
						if Config.ShowDistance and myHrp then
							text = text .. math.floor((hrp.Position - myHrp.Position).Magnitude) .. "m\n"
						end
						if Config.ShowHealth then
							text = text .. math.floor(hum.Health) .. "/" .. math.floor(hum.MaxHealth)
						end
						v.label.Text = text
					end
				end
			end
			end)
		end
	end
	-- Drop stale esp entries whose player left.
	for player in pairs(espPlayers) do
		if not playerChars[player] then removePlayerEsp(player) end
	end
end

local function setupPlayer(player)
	if player == LocalPlayer then return end
	local function onChar(c)
		if c then playerChars[player] = c end
		removePlayerEsp(player)
		if Config.PlayerEsp then createPlayerEsp(player) end
	end
	local function onRem()
		playerChars[player] = nil
		removePlayerEsp(player)
	end
	pcall(function()
		if player.Character then
			playerChars[player] = player.Character
			onChar(player.Character)
		end
		-- Disconnect any previous handlers for this player first so a double
		-- setup can't leak connections that stop() would never clean up.
		for _, key in ipairs({ "char_" .. player.UserId, "rem_" .. player.UserId }) do
			if connections[key] then pcall(function() connections[key]:Disconnect() end) end
		end
		connections["char_" .. player.UserId] = player.CharacterAdded:Connect(onChar)
		connections["rem_" .. player.UserId] = player.CharacterRemoving:Connect(onRem)
	end)
end

-- ============================================================
-- ESP: generators + items (periodic scan)
-- ============================================================
local function createGenEsp(obj)
	local hl = Instance.new("Highlight")
	hl.Adornee = obj
	hl.FillColor = Config.GeneratorColor
	hl.OutlineColor = Config.GeneratorColor
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.FillTransparency = 0.7
	hl.Parent = obj
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.new(0, 160, 0, 40)
	bb.StudsOffset = Vector3.new(0, 3, 0)
	bb.AlwaysOnTop = true
	bb.Adornee = getPrimary(obj)
	bb.Parent = obj
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.TextColor3 = Config.GeneratorColor
	label.TextStrokeTransparency = 0.2
	label.TextScaled = true
	label.Text = "Generator"
	label.Parent = bb
	espGenerators[obj] = { hl = hl, bb = bb, label = label }
end

local function createItemEsp(obj)
	local ad = getPrimary(obj)
	if not ad then return end
	local hl = Instance.new("Highlight")
	hl.Adornee = ad
	hl.FillColor = Config.ItemColor
	hl.OutlineColor = Config.ItemColor
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.FillTransparency = 0.7
	hl.Parent = ad
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.new(0, 160, 0, 40)
	bb.StudsOffset = Vector3.new(0, 3, 0)
	bb.AlwaysOnTop = true
	bb.Adornee = ad
	bb.Parent = ad
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.TextColor3 = Config.ItemColor
	label.TextStrokeTransparency = 0.2
	label.TextScaled = true
	label.Text = obj.Name
	label.Parent = bb
	espItems[obj] = { hl = hl, bb = bb, label = label }
end

local function scanWorld()
	local gens = {}
	local items = {}
	for _, obj in ipairs(Workspace:GetDescendants()) do
		local lname
		pcall(function() lname = obj.Name:lower() end)
		if lname then
			if obj:IsA("Model") and lname:find("generator", 1, true) then
				gens[obj] = true
			elseif (obj:IsA("Model") or obj:IsA("BasePart")) and ITEM_NAMES[lname] then
				items[obj] = true
			end
		end
	end

	cachedGenerators = {}
	for obj in pairs(gens) do table.insert(cachedGenerators, obj) end
	cachedItems = {}
	for obj in pairs(items) do table.insert(cachedItems, obj) end

	if Config.GeneratorEsp then
		for obj in pairs(gens) do
			if not espGenerators[obj] then pcall(createGenEsp, obj) end
		end
	end
	for obj, v in pairs(espGenerators) do
		if not gens[obj] or not Config.GeneratorEsp then
			pcall(function()
				if v.hl then v.hl:Destroy() end
				if v.bb then v.bb:Destroy() end
			end)
			espGenerators[obj] = nil
		end
	end

	if Config.ItemEsp then
		for obj in pairs(items) do
			if not espItems[obj] then pcall(createItemEsp, obj) end
		end
	end
	for obj, v in pairs(espItems) do
		if not items[obj] or not Config.ItemEsp then
			pcall(function()
				if v.hl then v.hl:Destroy() end
				if v.bb then v.bb:Destroy() end
			end)
			espItems[obj] = nil
		end
	end
end

local isGeneratorDone -- forward-declared; assigned below (nearestGenerator uses it)
local function nearestGenerator()
	local hrp = getHRP()
	if not hrp then return nil end
	local best, bestDist = nil, math.huge
	for _, obj in ipairs(cachedGenerators) do
		if obj:IsDescendantOf(Workspace) and not (isGeneratorDone and isGeneratorDone(obj)) then
			local d = (obj:GetPivot().Position - hrp.Position).Magnitude
			if d < bestDist then bestDist = d; best = obj end
		end
	end
	return best
end

local function getNearestKiller()
	local hrp = getHRP()
	if not hrp then return nil, math.huge end
	-- kept for the API + diagnostics; Auto Block does its own per-killer scan
	local best, bd = nil, math.huge
	for p, char in pairs(playerChars) do
		if isKiller(p, char) then
			local h = char:FindFirstChild("HumanoidRootPart")
			local hum = char:FindFirstChildOfClass("Humanoid")
			if h and hum and hum.Health > 0 then
				local d = (h.Position - hrp.Position).Magnitude
				if d < bd then bd = d; best = p end
			end
		end
	end
	return best, bd
end

-- ============================================================
-- Forsaken ability engine (Block / Punch / Slash ...)
-- ============================================================
-- HOW FORSAKEN ACTUALLY WORKS (verified against several working public
-- scripts, not guessed):
--
--  * There is NO dedicated "Block" remote. Every survivor/killer ability goes
--    through ONE central RemoteEvent and is named by its arguments:
--        ReplicatedStorage.Modules.Network.RemoteEvent:FireServer("UseActorAbility", "Block")
--    Older builds take the plain string; current builds take a buffer:
--        :FireServer("UseActorAbility", { buffer.fromstring("\3\5\0\0\0Block") })
--    (identical for "Punch", "Slash", "Charge", "Clone", "Dagger", "CoinFlip").
--
--  * Because that remote gets patched from time to time, the most durable way
--    to use an ability is the game's OWN ability button:
--        LocalPlayer.PlayerGui.MainUI.AbilityContainer[abilityName]
--    (it carries a "CooldownTime" TextLabel; empty text = ability ready).
--    Working "no remote" scripts simply fire that button's MouseButton1Click
--    handlers. We do the same, and only fall back to the remote.
--
-- The previous code did `findRemoteLog("Block"):FireServer()` — a remote that
-- does not exist, fired with no arguments. That is why Auto Block never worked.
local abilityRemote
local abilityRemoteWarned = false
local abilityPayloadMode = {} -- ability -> "buffer" | "plain" | nil (unknown)

-- Resolve the central remote by its real path first, then by its real name,
-- then (last resort) by the "network" substring inside the index.
local function getAbilityRemote()
	if abilityRemote and abilityRemote.Parent then return abilityRemote end
	local found
	pcall(function()
		local mods = ReplicatedStorage:FindFirstChild("Modules")
		local net = mods and mods:FindFirstChild("Network")
		found = net and (net:FindFirstChild("RemoteEvent")
			or (net:FindFirstChild("Network") and net.Network:FindFirstChild("RemoteEvent")))
	end)
	if not found then
		pcall(function() found = ReplicatedStorage:WaitForChild("Modules", 3):WaitForChild("Network", 3):WaitForChild("RemoteEvent", 3) end)
	end
	if not found then
		-- Fallback: exact name match, then a network-ish RemoteEvent. NEVER a
		-- remote merely *named* after the ability (there is no such remote).
		pcall(function()
			for _, entry in ipairs(remoteIndex) do
				if entry.name == "remoteevent" then found = entry.remote; break end
			end
			if not found then
				for _, entry in ipairs(remoteIndex) do
					if entry.name:find("network", 1, true) then found = entry.remote; break end
				end
			end
		end)
	end
	if found then
		abilityRemote = found
		print("[D Hub] Ability remote -> " .. fullName(found))
	elseif not abilityRemoteWarned then
		abilityRemoteWarned = true
		warn("[D Hub] Forsaken ability remote (ReplicatedStorage.Modules.Network.RemoteEvent) not found — Auto Block / Kill Aura will use the on-screen ability buttons only.")
	end
	return found
end

local function fireAbilityRemote(name)
	local remote = getAbilityRemote()
	if not remote then return false end
	local payload = abilityPayload(name)
	local order
	local mode = abilityPayloadMode[name]
	if mode == "plain" then
		order = { payload.plain, payload.buffered }
	elseif mode == "buffer" then
		order = { payload.buffered, payload.plain }
	else
		-- Unknown: current builds use the buffer form, so try it first.
		order = { payload.buffered, payload.plain }
	end
	local fired = false
	for i, args in ipairs(order) do
		if args then
			local ok = pcall(function() remote:FireServer(unpack(args)) end)
			if ok then
				abilityPayloadMode[name] = (i == 1 and order[1] == payload.plain) and "plain" or "buffer"
				fired = true
				break
			end
		end
	end
	return fired
end

-- PlayerGui is exposed as a direct property and only sometimes as a child, and it
-- is recreated on respawn — so resolve it robustly instead of one FindFirstChild.
local function getPlayerGui()
	local pg
	pcall(function() pg = LocalPlayer.PlayerGui end)
	if pg then return pg end
	pcall(function() pg = LocalPlayer:FindFirstChild("PlayerGui") end)
	if pg then return pg end
	pcall(function() pg = LocalPlayer:WaitForChild("PlayerGui", 2) end)
	return pg
end

-- The game's own ability button (MainUI.AbilityContainer).
-- The container is also looked up by property/name fallbacks, because the UI is
-- rebuilt between rounds and the exact nesting differs across Forsaken updates.
local function getAbilityButton(name)
	local found
	pcall(function()
		local pg = getPlayerGui()
		local main = pg and (pg:FindFirstChild("MainUI") or pg:FindFirstChild("Main")
			or pg:FindFirstChildWhichIsA("ScreenGui"))
		local container = main and main:FindFirstChild("AbilityContainer")
		if not container then return end
		local exact = container:FindFirstChild(name)
		if exact then found = exact; return end
		local lower = name:lower()
		for _, child in ipairs(container:GetChildren()) do
			if child.Name:lower() == lower then found = child; return end
		end
		for _, child in ipairs(container:GetChildren()) do
			if child.Name:lower():find(lower, 1, true) and child:IsA("GuiButton") then found = child; return end
		end
	end)
	return found
end

-- true = ready, false = still on cooldown, nil = unknown (no button/label yet).
local function isAbilityReady(name)
	local btn = getAbilityButton(name)
	if not btn then return nil end
	local cd = btn:FindFirstChild("CooldownTime") or btn:FindFirstChild("Cooldown")
	if cd and (cd:IsA("TextLabel") or cd:IsA("TextButton")) then
		return cd.Text == "" or cd.Text == "0"
	end
	return nil
end

-- Fire the game's real button handlers (works even when the remote is patched).
local function activateAbilityButton(name)
	local btn = getAbilityButton(name)
	if not btn then return false end
	local used = false
	pcall(function() if btn:IsA("GuiButton") then btn:Activate(); used = true end end)
	pcall(function()
		if type(getconnections) == "function" and btn:IsA("GuiButton") then
			for _, conn in ipairs(getconnections(btn.MouseButton1Click)) do
				pcall(function()
					local fn = conn.Function or conn.func
					if type(fn) == "function" then fn() used = true end
				end)
			end
		end
	end)
	return used
end

-- Use an ability: real button first, correct remote second.
local function useAbility(name, skipCooldownCheck)
	if not skipCooldownCheck and isAbilityReady(name) == false then return false end
	if activateAbilityButton(name) then return true end
	return fireAbilityRemote(name)
end

-- Optional keyboard/mouse press of the button's bound key (last resort).
local function pressAbilityKey(name)
	local key
	pcall(function()
		local btn = getAbilityButton(name)
		if not btn then return end
		local kb = btn:FindFirstChild("Keybind") or btn:FindFirstChild("KeybindLabel") or btn:FindFirstChildWhichIsA("TextLabel")
		if not kb then return end
		local t = tostring(kb.Text or ""):gsub("%s", ""):upper()
		if #t == 1 then key = Enum.KeyCode[t] elseif #t > 1 then key = Enum.KeyCode[t] end
	end)
	if not key then return false end
	local vim
	pcall(function() vim = game:GetService("VirtualInputManager") end)
	if not vim then return false end
	return (pcall(function()
		vim:SendKeyEvent(true, key, false, game)
		task.wait()
		vim:SendKeyEvent(false, key, false, game)
	end))
end

-- ---------- Auto Block detection data ----------
-- Killer attack animation ids (matched against playing tracks). Taken from
-- working public auto-block scripts; extra ids are harmless, and unknown
-- killers are still handled by the timing fallback below.
local BLOCK_TRIGGER_ANIMS = {}
for _, id in ipairs({
	"126830014841198", "126355327951215", "121086746534252", "18885909645",
	"98456918873918", "105458270463374", "83829782357897", "125403313786645",
	"118298475669935", "82113744478546", "70371667919898", "99135633258223",
	"97167027849946", "109230267448394", "139835501033932", "126896426760253",
	"109667959938617", "126681776859538", "129976080405072", "121293883585738",
	"81639435858902", "137314737492715", "92173139187970", "122709416391", "879895330952",
}) do BLOCK_TRIGGER_ANIMS[id] = true end

-- Sound ids that play when a killer swings (second, faster signal).
local BLOCK_TRIGGER_SOUNDS = {}
for _, id in ipairs({
	"12222216", "12222225", "12222242", "12222208", "12222206", "12222210",
	"92676610906289", "92866540561314", "10497141588", "112633629047206",
	"114081022257689", "104990383775188", "104909384633910", "128470376981951",
	"11734595985", "116907715189722", "131742150054486", "109800005667855",
	"11862849523", "12453699332", "112382989203247", "12304429723", "12304429299",
	"11435720846", "11435719312", "11524415300", "11636598716", "11502684723",
	"11502686703", "11502685673", "11502680454", "11502684992", "11502686554",
	"11502683478", "11474232289", "11474230018", "11474229520", "11352293525",
	"11352292075", "11352290907", "11352289513", "110368524385411", "117220441464152",
	"12297884333", "12297883579", "12297882735", "12297882033", "11296350970",
	"11296350432", "11296349957", "11296349526", "11296349018", "11963158857",
	"11963158294", "11963157685", "11963156983", "11963156523", "75932955331684",
	"131406927389838", "76744876632501", "133539486064826", "76697050500726",
}) do BLOCK_TRIGGER_SOUNDS[id] = true end

-- Small delay between spotting a swing and blocking (per-killer values from a
-- working hub; anything unlisted uses 0.18s, which is inside every swing).
local BLOCK_ANIM_DELAYS = {
	["slasher"] = 0.2, ["c00lkidd"] = 0.1, ["coolkidd"] = 0.1, ["johndoe"] = 0.4,
	["sixer"] = 0.3, ["noli"] = 0.35, ["1x1x1x1"] = 0.4, ["nosferatu"] = 0.3,
	["azure"] = 0.22, ["shedletsky"] = 0.5, ["jason"] = 0.2,
}

local function animIdOf(track)
	local id
	pcall(function() id = tostring(track.Animation and track.Animation.AnimationId or ""):match("%d+") end)
	return id
end

-- Collect the tracks currently playing on a character.
-- IMPORTANT: do NOT require an Animator instance. In current Roblox builds the
-- Animator of *another* player's character is frequently not replicated as a
-- child, so requiring it made this function always return nil — and Auto Block
-- never triggered at all. Humanoid:GetPlayingAnimationTracks() works on its own.
local function playingTracksOf(char)
	local tracks = {}
	pcall(function()
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not hum then return end
		local animator = hum:FindFirstChildOfClass("Animator") or hum:FindFirstChild("Animator")
		local source = (animator and animator.GetPlayingAnimationTracks) and animator or hum
		if source and type(source.GetPlayingAnimationTracks) == "function" then
			tracks = source:GetPlayingAnimationTracks() or {}
		end
		-- If the Animator exists but reports nothing, ask the Humanoid as well:
		-- different builds answer on different objects.
		if #tracks == 0 and source ~= hum and type(hum.GetPlayingAnimationTracks) == "function" then
			tracks = hum:GetPlayingAnimationTracks() or {}
		end
	end)
	return tracks
end

-- Returns the id of the attack animation currently playing, plus how far into it the
-- track is. TimePosition matters: when a killer swings twice with the SAME animation
-- id, the second swing restarts the track so TimePosition drops back toward zero.
-- Comparing that is the only reliable way to tell a new swing from the tail of the
-- previous one, and the old fixed time window simply dropped the second swing.
local function killerIsSwinging(char)
	local swingId, timePos
	for _, track in ipairs(playingTracksOf(char)) do
		local id = animIdOf(track)
		if id and BLOCK_TRIGGER_ANIMS[id] then
			swingId = id
			pcall(function() timePos = track.TimePosition end)
			break
		end
	end
	return swingId, tonumber(timePos)
end

local function nearbyKillerSwingSound(root, range)
	local hrp = getHRP()
	if not hrp then return false end
	local hit = false
	pcall(function()
		local container = root or Workspace
		for _, obj in ipairs(container:GetDescendants()) do
			if obj:IsA("Sound") and obj.IsPlaying then
				local id = tostring(obj.SoundId):match("%d+")
				if id and BLOCK_TRIGGER_SOUNDS[id] then
					local pos
					local parent = obj.Parent
					if parent and parent:IsA("BasePart") then pos = parent.Position
					elseif parent and parent:IsA("Model") then pos = parent:GetPivot().Position end
					if not pos or (pos - hrp.Position).Magnitude <= range then hit = true; return end
				end
			end
		end
	end)
	return hit
end

-- Killer is pointing at us (dot product on the look vector).
local function killerIsFacingMe(killerRoot)
	local myRoot = getHRP()
	if not (myRoot and killerRoot) then return true end
	local ok, facing = pcall(function()
		local toMe = (myRoot.Position - killerRoot.Position)
		if toMe.Magnitude < 0.01 then return true end
		return killerRoot.CFrame.LookVector:Dot(toMe.Unit) > -0.1
	end)
	return (not ok) or facing
end



-- ============================================================
-- Movement / stamina / hitbox
-- ============================================================
-- Infinite Stamina (Forsaken): stamina state lives in the client Sprinting
-- module (ReplicatedStorage.Systems.Character.Game.Sprinting), NOT in a
-- NumberValue on the character. Require it once and disable loss + top up.
local sprintModule
local sprintWarned = false
local lastSprintTry = 0
-- Snapshot the module's real defaults so release() restores them exactly.
local origSprintSpeed, origSpeedMult = 26, 26 / 16
-- Require the Sprinting module, retrying (throttled) until it exists instead of
-- caching the first failure forever. Returns true once the module is available.
local function loadSprintModule()
	if sprintModule then return true end
	local now = tick()
	if now - lastSprintTry < 1.5 then return false end
	lastSprintTry = now
	local ok, mod = pcall(function()
		local s = ReplicatedStorage:FindFirstChild("Systems")
		local c = s and s:FindFirstChild("Character")
		local g = c and c:FindFirstChild("Game")
		local sp = g and g:FindFirstChild("Sprinting")
		if not sp then return nil end
		return require(sp)
	end)
	if ok and type(mod) == "table" then
		sprintModule = mod
		pcall(function()
			if sprintModule.SprintSpeed then origSprintSpeed = sprintModule.SprintSpeed end
			local m = sprintModule.__speedMultiplier
			if m and m:IsA("ValueBase") then origSpeedMult = m.Value end
		end)
		sprintWarned = false
		return true
	else
		sprintModule = nil
		if not sprintWarned then
			sprintWarned = true
			warn("[D Hub] Sprinting module not found — Infinite Stamina needs an executor that supports require (Delta/KRNL/CodeX/Velocity).")
		end
		return false
	end
end
-- Disable loss + fully refill. We also neutralise the module's own clamps/penalty
-- (StaminaCap, timeUntilStaminaRecovers, isSpeedLocked, StaminaPenaltyActive) so
-- the refill is NOT immediately capped back down — that cap is what made stamina
-- appear to "decrease" when the toggle was on.
local function applyStamina()
	if not sprintModule then return end
	pcall(function()
		local char = LocalPlayer.Character
		sprintModule.StaminaLossDisabled = true
		sprintModule.timeUntilStaminaRecovers = 0
		sprintModule.StaminaCap = nil
		sprintModule.isSpeedLocked = false
		sprintModule.Stamina = sprintModule.MaxStamina or 100
		if char then pcall(function() char:SetAttribute("StaminaPenaltyActive", nil) end) end
		if sprintModule.StaminaChanged then pcall(function() sprintModule.StaminaChanged:Fire() end) end
	end)
end
local function tryStamina()
	if loadSprintModule() then
		applyStamina()
		notify("Infinite Stamina", "Sprinting module hooked — stamina locked.", 4)
	else
		notify("Infinite Stamina", "Sprinting module not found (executor may not support require).", 6)
	end
end
local function releaseStamina()
	pcall(function()
		if sprintModule then
			sprintModule.StaminaLossDisabled = false
			sprintModule.StaminaCap = nil
			sprintModule.timeUntilStaminaRecovers = nil
		end
		local char = LocalPlayer.Character
		if char then pcall(function() char:SetAttribute("StaminaPenaltyActive", nil) end) end
	end)
end
local function releaseSpeed()
	pcall(function()
		if sprintModule then
			if sprintModule.SprintSpeed then sprintModule.SprintSpeed = origSprintSpeed end
			local mult = sprintModule.__speedMultiplier
			if mult and mult:IsA("ValueBase") then mult.Value = origSpeedMult end
		end
		-- The speed loop also pins Humanoid.WalkSpeed directly; restore that too
		-- or the boosted speed sticks forever after toggling off.
		local char = LocalPlayer.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if hum then hum.WalkSpeed = 16 end
	end)
end

local function applyHitbox()
	-- Recompute from the recorded ORIGINAL size every call so changing the
	-- Hitbox Size slider actually resizes already-expanded parts (previously
	-- only newly-seen parts grew; slider changes did nothing).
	local delta = Vector3.new(Config.HitboxSize, Config.HitboxSize, Config.HitboxSize)
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= LocalPlayer then
			local char = p.Character
			if char then
				for _, part in ipairs(char:GetDescendants()) do
					if part:IsA("BasePart") then
						if not originalSizes[part] then
							originalSizes[part] = part.Size
						end
						local target = originalSizes[part] + delta
						if part.Size ~= target then
							local ok = pcall(function() part.Size = target end)
							if not ok then originalSizes[part] = nil end -- destroyed part: prune
						end
					end
				end
			end
		end
	end
end

local function restoreHitbox()
	for part, size in pairs(originalSizes) do
		pcall(function() part.Size = size end)
	end
	originalSizes = {}
end

local function clickButtons(sub)
	pcall(function()
		local pg = getPlayerGui()
		if not pg then return end
		local subL = sub:lower()
		for _, gui in ipairs(pg:GetDescendants()) do
			if gui:IsA("TextButton") and gui.Visible then
				local n = gui.Name:lower()
				local hit = n:find(subL, 1, true)
				if sub == "skip" then
					hit = hit or n:find("continue", 1, true) or n:find("resume", 1, true)
				elseif sub == "lobby" then
					hit = hit or n:find("leave", 1, true) or n:find("menu", 1, true)
				end
				if hit then pcall(function() gui:Activate() end) end
			end
		end
	end)
end

-- ============================================================
-- Loops
-- ============================================================
connections.espUpdate = RunService.Heartbeat:Connect(function()
	updatePlayerEsp()
	if tick() - lastScan > 1.5 then
		lastScan = tick()
		scanWorld()
	end
	if tick() - lastRemoteFlush > 15 then
		lastRemoteFlush = tick()
		remoteCache = {}
		rebuildRemoteIndex()
	end
end)

connections.speed = RunService.Heartbeat:Connect(function()
	if not Config.SpeedEnabled then return end
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum then
		pcall(function()
			if hum.WalkSpeed ~= Config.WalkSpeed then hum.WalkSpeed = Config.WalkSpeed end
		end)
	end
	-- Also drive the Sprinting module so sprint speed actually sticks (survivor).
	if loadSprintModule() and sprintModule then
		pcall(function()
			if sprintModule.SprintSpeed then sprintModule.SprintSpeed = Config.WalkSpeed end
			local mult = sprintModule.__speedMultiplier
			local base = hum and hum:GetAttribute("BaseSpeed") or 16
			if mult and mult:IsA("ValueBase") then
				mult.Value = Config.WalkSpeed / math.max(base, 0.01)
			end
		end)
	end
end)

local noclipOrig = {}
local function restoreNoclip()
	for part, orig in pairs(noclipOrig) do
		pcall(function() part.CanCollide = orig end)
	end
	noclipOrig = {}
end
connections.noclip = RunService.Stepped:Connect(function()
	if not Config.Noclip then return end
	local char = LocalPlayer.Character
	if not char then return end
	for _, part in ipairs(char:GetDescendants()) do
		if part:IsA("BasePart") and part.CanCollide then
			noclipOrig[part] = part.CanCollide
			part.CanCollide = false
		end
	end
end)

connections.stamina = RunService.Heartbeat:Connect(function()
	if not Config.InfiniteStamina then return end
	if not loadSprintModule() then return end
	applyStamina()
end)

-- Re-apply the client-side tweaks after every respawn: the character (and with
-- it the Humanoid, the block stance, the collision state) is rebuilt from
-- scratch, so anything pinned on the old one is gone.
connections.localRespawn = LocalPlayer.CharacterAdded:Connect(function(char)
	if not char then return end
	pcall(function() char:WaitForChild("Humanoid", 5) end)
	task.wait(0.6)
	local cam = getCamera()
	if cam and Config.Fov ~= 70 then pcall(function() cam.FieldOfView = Config.Fov end) end
	if Config.InfiniteStamina then
		sprintModule = nil -- module reference can go stale across rounds
		loadSprintModule()
		applyStamina()
	end
	if Config.SpeedEnabled then
		pcall(function()
			local hum = char:FindFirstChildOfClass("Humanoid")
			if hum then hum.WalkSpeed = Config.WalkSpeed end
		end)
	end
end)

connections.tpwalk = RunService.Heartbeat:Connect(function()
	if not Config.TpWalk then return end
	local hrp = getHRP()
	local gen = nearestGenerator()
	if hrp and gen then
		local target
		pcall(function() target = gen:GetPivot().Position end)
		if not target then return end
		local dir = Vector3.new(target.X - hrp.Position.X, 0, target.Z - hrp.Position.Z)
		local dist = dir.Magnitude
		if dist > 5 and dist < 400 then
			local step = math.min(Config.TpWalkSpeed * 0.1, dist - 4)
			if step > 0 then hrp.CFrame = hrp.CFrame + (dir.Unit * step) end
		end
	end
end)


-- ============================================================
-- GENERATOR SYSTEM (open + Numberlink solver)
-- ============================================================
-- HOW FORSAKEN GENERATORS ACTUALLY WORK (verified against a working hub's
-- source, not guessed):
--
--  * A generator is a Model named "Generator". You do NOT repair it by firing a
--    remote — you open it with its ProximityPrompt:
--        gen.Main.Prompt                       (the ProximityPrompt)
--        gen.Positions.Center / .Right / .Left (the three usable sides; a side
--                                               already taken by another player
--                                               is not usable)
--    Standing at one of those Positions and firing the prompt crouches you at
--    the machine and opens PlayerGui.PuzzleUI. There is NO hold-to-repair and
--    NO skill check: the puzzle itself is the whole task.
--
--  * The puzzle is a 7x7 Numberlink ("Flow Free") board, five layers per
--    generator. It is implemented client-side in modules:
--        ReplicatedStorage.Modules.Minigames.FlowBoard           (Board class)
--        ReplicatedStorage.Modules.Minigames.FlowClientMinigame.FlowInput
--    and the live board object exposes:
--        board.Size                    -> grid edge (7)
--        board.Pairs                   -> { [pairIndex] = {startCell, endCell} }
--        board.Dots                    -> cell -> pair index (endpoint cells)
--        board.Paths                   -> [pairIndex] = { cell, cell, ... }
--        board:Begin(cell)             -> start drawing a wire from that dot
--        board:Step(pair, cell, 0)     -> extend it one cell (returns "connected")
--        board:Release(pair, false)    -> finish that wire
--        board:IsSolved()              -> true when every pair is joined
--        board:__rebuild() / board:__finish()
--        renderer:Render() / renderer:Pulse(cell) / renderer.Colors / renderer.Grid
--
--  * So a "generator solver" is: read board.Size + board.Pairs, compute one
--    non-crossing path per pair, then replay those paths through
--    Begin/Step/Release with a delay between cells — which is exactly what the
--    in-game mouse drag does. That is what this file implements.
local genState = {
	active = false,          -- a generator run is in progress
	current = nil,           -- the generator Model being worked on
	phase = "idle",          -- idle | moving | opening | solving | waiting
	layersSolved = 0,
	generatorsDone = 0,
	lastError = "-",
	board = nil,             -- the live board of whatever puzzle is open
	solver = nil,
	statusText = "idle",
	puzzleType = nil,        -- "flow" | "blob" | "gear" | "lock" | nil
	lastPuzzleType = "-",
	lastSolvedAt = 0,        -- when a layer was last completed (for honest status)
	-- per-type counters, so you can see which solvers are actually doing work
	solved = { flow = 0, blob = 0, gear = 0, lock = 0 },
}

-- Forsaken has FOUR generator minigames since update 5.3.0. Each generator model
-- declares which one it carries through its "Puzzle" attribute, and each one has
-- its own client module + board API (verified against a working hub's source):
--   FlowServerMinigame    -> Dot Numberlink  (7x7 grid, draw wires)      [flow]
--   ConnectServerMinigame -> Blob Numberlink (drag each blob to its twin)[blob]
--   GearServerMinigame    -> Gears           (collect + spin to seat)    [gear]
--   LockServerMinigame    -> Locks           (click needle on white mark)[lock]
local PUZZLE_ATTR_TO_TYPE = {
	FlowServerMinigame = "flow",
	ConnectServerMinigame = "blob",
	GearServerMinigame = "gear",
	LockServerMinigame = "lock",
}
local PUZZLE_LABEL = {
	flow = "Dot Numberlink",
	blob = "Blob Numberlink",
	gear = "Gears",
	lock = "Locks",
}
local function generatorPuzzleType(gen)
	local t
	pcall(function()
		local attr = gen and gen:GetAttribute("Puzzle")
		if type(attr) == "string" then t = PUZZLE_ATTR_TO_TYPE[attr] end
	end)
	return t
end

local function genSetStatus(text)
	genState.statusText = text
end

-- ---------- module lookup ----------
-- Forsaken splits its generator code across TWO folders:
--   boards  -> ReplicatedStorage.Modules.Minigames.<Name>
--   inputs  -> ReplicatedStorage.Systems.Player.Game.Minigames.<Name>
-- (verified against a working hub). The old lookup only checked the first one, so
-- every FlowInput/ConnectInput/GearInput/LockClientMinigame lookup returned nil
-- and the session hook could never install. Both paths are now searched.
local minigameModules = {}
local function findMinigameInstance(name, sub)
	local found
	pcall(function()
		local candidates = {}
		local function addFolder(parent, childName)
			local folder = parent and parent:FindFirstChild(childName)
			if folder then table.insert(candidates, folder) end
		end
		local mods = ReplicatedStorage:FindFirstChild("Modules")
		addFolder(mods, "Minigames")
		local systems = ReplicatedStorage:FindFirstChild("Systems")
		local player = systems and systems:FindFirstChild("Player")
		local gameFolder = player and player:FindFirstChild("Game")
		addFolder(gameFolder, "Minigames")
		-- some builds keep them directly under Systems, or one level deeper
		addFolder(systems, "Minigames")
		addFolder(player, "Minigames")
		addFolder(mods, "MinigamesClient")
		for _, folder in ipairs(candidates) do
			local m = folder:FindFirstChild(name)
			if m then
				if sub then m = m:FindFirstChild(sub) end
				if m then found = m; return end
			end
		end
	end)
	return found
end
local minigameMissUntil = {}   -- key -> tick() before which we don't look again
local minigameWarned = {}
local function getMinigameModule(name, sub)
	local key = name .. (sub or "")
	local cached = minigameModules[key]
	if cached then return cached end
	-- A miss is NOT cached forever: the minigame modules may not exist yet when the
	-- script starts (they load with the round). Caching the miss used to disable the
	-- flow hook and the module solvers for the rest of the session.
	if minigameMissUntil[key] and tick() < minigameMissUntil[key] then return nil end
	local mod
	local inst = findMinigameInstance(name, sub)
	if inst then pcall(function() mod = require(inst) end) end
	if mod then
		minigameModules[key] = mod
		minigameMissUntil[key] = nil
		print("[D Hub] Minigame module loaded: " .. name .. (sub and ("." .. sub) or "") .. "  <- " .. fullName(inst))
	else
		minigameMissUntil[key] = tick() + 2
		if not minigameWarned[key] then
			minigameWarned[key] = true
			warn("[D Hub] Minigame module not found yet: " .. name .. (sub and ("." .. sub) or "") .. " (will keep looking)")
		end
	end
	return mod
end
local function resetMinigameModules()
	minigameModules = {}
	minigameMissUntil = {}
	genState.solver = nil
end

-- ---------- generator discovery ----------
local function generatorProgress(gen)
	-- The real generators carry a 0-100 progress attribute/bar. Returns a number
	-- or nil when this model isn't a live round generator.
	local value
	pcall(function()
		local v = gen:GetAttribute("Progress")
			or gen:GetAttribute("RepairProgress")
			or gen:GetAttribute("Percent")
		if type(v) == "number" then value = v; return end
		for _, child in ipairs(gen:GetChildren()) do
			if child:IsA("ValueBase") and type(child.Value) == "number" then value = child.Value; return end
		end
	end)
	if value then return value end
	if isGeneratorDone and isGeneratorDone(gen) then return 100 end
	return nil
end

local function generatorIsFake(gen)
	-- Noli spawns fake generators (Prankster). They pay nothing and give
	-- Hallucination, and they look different: no number of a given colour, darker
	-- bar, broken wires, a smiling face on top. Cheap reliable tells:
	local fake = false
	pcall(function()
		if gen:GetAttribute("Fake") == true then fake = true; return end
		if gen:GetAttribute("IsFake") == true then fake = true; return end
		local n = gen.Name:lower()
		if n:find("fake", 1, true) then fake = true; return end
		-- Fake generators are the ones Noli spawns with a Noli face/decal.
		if gen:FindFirstChild("NoliFace") or gen:FindFirstChild("Noli") then fake = true; return end
	end)
	return fake
end

local function usableGeneratorSide(gen)
	-- A generator can be repaired from Center, Right and Left. A side is taken if
	-- another survivor is already standing on it, and some generators sit against
	-- a wall. Return the CFrame of a free side (prefer Center).
	local hrp = getHRP()
	if not hrp then return nil end
	local best
	pcall(function()
		local positions = gen:FindFirstChild("Positions")
		if not positions then return end
		local others = {}
		for _, pl in ipairs(Players:GetPlayers()) do
			if pl ~= LocalPlayer and pl.Character then
				local r = pl.Character:FindFirstChild("HumanoidRootPart")
				if r then table.insert(others, r.Position) end
			end
		end
		for _, sideName in ipairs({ "Center", "Right", "Left" }) do
			local side = positions:FindFirstChild(sideName)
			local pos = side and (side:IsA("BasePart") and side.Position or side.Position)
			if pos then
				local taken = false
				for _, p in ipairs(others) do
					if (p - pos).Magnitude < 3.5 then taken = true; break end
				end
				if not taken then
					best = side.CFrame or CFrame.new(pos)
					return
				end
			end
		end
	end)
	return best
end

local function generatorPrompt(gen)
	local prompt
	pcall(function()
		local main = gen:FindFirstChild("Main")
		prompt = main and main:FindFirstChild("Prompt")
		if not prompt then prompt = gen:FindFirstChildWhichIsA("ProximityPrompt", true) end
	end)
	return prompt
end

-- All generators currently in the round, nearest first.
local function listGenerators()
	local hrp = getHRP()
	local out = {}
	local seen = {}
	local function addGen(obj)
		if seen[obj] then return end
		if not obj:IsDescendantOf(Workspace) then return end
		seen[obj] = true
		local progress = generatorProgress(obj)
		if progress and progress >= 100 then return end
		local pos
		pcall(function() pos = obj:GetPivot().Position end)
		if not pos then return end
		table.insert(out, {
			obj = obj,
			pos = pos,
			progress = progress or 0,
			fake = generatorIsFake(obj),
			dist = hrp and (pos - hrp.Position).Magnitude or math.huge,
		})
	end
	for _, obj in ipairs(cachedGenerators) do addGen(obj) end
	-- Round generators live in workspace.Map.Ingame in current builds.
	pcall(function()
		local map = Workspace:FindFirstChild("Map")
		local ingame = map and map:FindFirstChild("Ingame")
		if not ingame then return end
		for _, obj in ipairs(ingame:GetDescendants()) do
			if obj:IsA("Model") and obj.Name:lower():find("generator", 1, true) then addGen(obj) end
		end
	end)
	table.sort(out, function(a, b) return a.dist < b.dist end)
	return out
end

local function nearestGeneratorEntry(skipFake)
	for _, entry in ipairs(listGenerators()) do
		if not (skipFake and entry.fake) then return entry end
	end
	return nil
end

local function killerIsNear(range)
	local killer, dist = getNearestKiller()
	return (killer ~= nil and dist <= (range or Config.GenKillerRange)), dist
end

-- ============================================================
-- Numberlink solver
-- ============================================================
-- The board is a Size x Size grid numbered 1..Size*Size row-major. board.Pairs
-- maps a pair index to {startCell, endCell}. Two wires may never share a cell,
-- and a wire may not run through another pair's dot. Find one valid path per
-- pair; random restarts with pair shuffling solve every board the game deals
-- (the game always deals solvable boards).
--
-- Returns { [pairIndex] = { cell, cell, ... } } or nil.
local function buildSolver(size, pairList, dots)
	local neighbours = {}
	for cell = 1, size * size do
		local row = (cell - 1) // size + 1
		local col = (cell - 1) % size + 1
		local list = {}
		if row > 1 then table.insert(list, cell - size) end
		if row < size then table.insert(list, cell + size) end
		if col > 1 then table.insert(list, cell - 1) end
		if col < size then table.insert(list, cell + 1) end
		neighbours[cell] = list
	end
	local function manhattan(a, b)
		return math.abs((a - 1) // size - (b - 1) // size) + math.abs((a - 1) % size - (b - 1) % size)
	end
	-- shortest path from `from` to `to` avoiding `blocked`, never entering a cell
	-- that is another pair's dot (except the destination itself)
	local function findPath(from, to, blocked)
		local prev = { [from] = false }
		local queue = { from }
		local head = 1
		while head <= #queue do
			local cell = queue[head]; head = head + 1
			if cell == to then
				local path = {}
				while cell do
					table.insert(path, 1, cell)
					cell = prev[cell]
				end
				return path
			end
			local list = neighbours[cell]
			local start = math.random(#list)
			for i = 0, #list - 1 do
				local nb = list[(i + start) % #list + 1]
				if prev[nb] == nil and not blocked[nb] then
					local isDot = dots[nb]
					if isDot == nil or nb == to then
						prev[nb] = cell
						table.insert(queue, nb)
					end
				end
			end
		end
		return nil
	end
	-- Solve one pair order; returns the path set or nil.
	local function tryOrder(order)
		local used = {}
		local result = {}
		for _, pairIndex in ipairs(order) do
			local ends = pairList[pairIndex]
			if not ends then return nil end
			local path = findPath(ends[1], ends[2], used)
			if not path then return nil end
			for _, cell in ipairs(path) do used[cell] = true end
			result[pairIndex] = path
		end
		return result
	end
	-- Constrained pairs first (fewest free routes) — the same advice the wiki
	-- gives for solving it by hand. Then randomise and retry.
	local function solve(yieldEvery)
		local order = {}
		for pairIndex in pairs(pairList) do table.insert(order, pairIndex) end
		table.sort(order, function(a, b)
			local pa, pb = pairList[a], pairList[b]
			if not (pa and pb) then return false end
			return manhattan(pa[1], pa[2]) < manhattan(pb[1], pb[2])
		end)
		local solved = tryOrder(order)
		if solved then return solved end
		for attempt = 1, 300 do
			if yieldEvery and attempt % yieldEvery == 0 then task.wait() end
			for i = #order, 2, -1 do
				local j = math.random(i)
				order[i], order[j] = order[j], order[i]
			end
			solved = tryOrder(order)
			if solved then return solved end
		end
		return nil
	end
	return solve
end

-- Read the live board from the Flow board object, whatever shape it is in.
-- NOTE: never name a local here "pairs" — that shadows the global iterator and
-- makes `for k,v in pairs(t)` crash with "attempt to call a table value".
local function readBoard(board)
	local size, pairList, dots
	pcall(function() size = board.Size end)
	pcall(function() pairList = board.Pairs end)
	pcall(function() dots = board.Dots end)
	if not (size and pairList) then return nil end
	if not dots then
		-- derive dots from the pairs
		dots = {}
		for pairIndex, ends in pairs(pairList) do
			if type(ends) == "table" then
				if ends[1] then dots[ends[1]] = pairIndex end
				if ends[2] then dots[ends[2]] = pairIndex end
			end
		end
	end
	return size, pairList, dots
end

-- ---------- capturing the live board ----------
-- The board object only exists while the puzzle is open, and the game builds it
-- through the FlowInput module. We grab it by hooking that module's `new` when
-- the executor supports hookfunction, and otherwise by scanning the module's own
-- tables. Both routes are wrapped in pcall: if neither works we can still solve
-- by clicking the GUI (below).
local capturedBoard, capturedRenderer, capturedSession
local flowHooked = false        -- true only when hookfunction actually installed it
local flowHookAttempted = false -- we already tried (possibly without hookfunction)
local flowHookWarned = false

-- ============================================================
-- Session capture for ALL FOUR minigames
-- ============================================================
-- Every generator minigame is started through its own client input module, and
-- each one hands back a "session" table that owns the live board:
--   flow -> FlowClientMinigame.FlowInput.new(...)          (session.Board)
--   blob -> ConnectClientMinigame.ConnectInput.new(...)    (session.Board)
--   gear -> GearClientMinigame.GearInput.new(a, b, c)      (c.OnTurn(degrees))
--   lock -> LockClientMinigame["MinigameKey(ClassValues)"].Start(session)
-- We hook those constructors, so whichever minigame the game deals us, we end up
-- holding the real session and can drive it. All of this is optional: each solver
-- also has a fallback that finds the board without a hook.
local sessions = { flow = nil, blob = nil, gear = nil, lock = nil }
local sessionHooksDone = {}
local sessionHookWarned = false

local function storeSession(kind, session, board, renderer)
	if not session then return false end
	sessions[kind] = session
	genState.puzzleType = kind
	genState.lastPuzzleType = PUZZLE_LABEL[kind] or kind
	if board then genState.board = board end
	print("[D Hub] " .. (PUZZLE_LABEL[kind] or kind) .. " session captured" ..
		(board and " (board attached)" or ""))
	return true
end

-- Grab the lock session: unlike the others it is created by a Start() method on
-- the class table rather than a plain .new constructor.
local function findLockStart()
	local lockModule = getMinigameModule("LockClientMinigame")
	if type(lockModule) ~= "table" then return nil end
	local start
	pcall(function()
		for key, value in pairs(lockModule) do
			if tostring(key) == "MinigameKey(ClassValues)" and type(value) == "table" then
				start = value.Start
				return
			end
		end
		-- some builds expose Start directly
		if not start and type(lockModule.Start) == "function" then start = lockModule.Start end
	end)
	return start
end

-- Install hooks for every minigame input module we can find. Safe to call often:
-- each kind is only hooked once.
local function hookAllMinigames()
	if type(hookfunction) ~= "function" then
		if not sessionHookWarned then
			sessionHookWarned = true
			warn("[D Hub] This executor has no hookfunction. Generator auto-solve needs hookfunction (or getgc) to read the open puzzle, so solving will NOT work here.")
		end
		return false
	end
	local any = false

	-- Blob Numberlink (Connect)
	if not sessionHooksDone.blob then
		local connectInput = getMinigameModule("ConnectClientMinigame", "ConnectInput")
		if type(connectInput) == "table" and type(connectInput.new) == "function" then
			local ok = pcall(function()
				local original = connectInput.new
				hookfunction(original, function(...)
					local session = original(...)
					pcall(function()
						storeSession("blob", session, session and session.Board, session and session.Renderer)
					end)
					return session
				end)
			end)
			sessionHooksDone.blob = ok
			any = any or ok
		end
	end

	-- Gears
	if not sessionHooksDone.gear then
		local gearInput = getMinigameModule("GearClientMinigame", "GearInput")
		if type(gearInput) == "table" and type(gearInput.new) == "function" then
			local ok = pcall(function()
				local original = gearInput.new
				hookfunction(original, function(a, b, c)
					local session = original(a, b, c)
					-- the third argument carries OnTurn(degrees); keep it, it IS the solver
					pcall(function()
						if session then
							session.__dhubOnTurn = (type(c) == "table" and c.OnTurn) or (type(b) == "table" and b.OnTurn)
							storeSession("gear", session, session.Board or (session.__renderer and session.__renderer.Board), session.__renderer)
						end
					end)
					return session
				end)
			end)
			sessionHooksDone.gear = ok
			any = any or ok
		end
	end

	-- Locks
	if not sessionHooksDone.lock then
		local start = findLockStart()
		if type(start) == "function" then
			local ok = pcall(function()
				hookfunction(start, function(session)
					local result = start(session)
					pcall(function()
						if session then
							local renderer = session.__renderer
							local board = renderer and renderer.Board
							storeSession("lock", session, board, renderer)
						end
					end)
					return result
				end)
			end)
			sessionHooksDone.lock = ok
			any = any or ok
		end
	end

	return any
end

local function hookFlowInput()
	if flowHooked then return true end
	if flowHookAttempted and type(hookfunction) ~= "function" then return false end
	local flowInput = getMinigameModule("FlowClientMinigame", "FlowInput")
	if not flowInput then return false end
	if type(hookfunction) ~= "function" then
		-- No hookfunction (weaker executor). Board discovery still works through the
		-- module scan / getgc routes in findLiveBoard(), so this is not fatal.
		if not flowHookWarned then
			flowHookWarned = true
			warn("[D Hub] No hookfunction on this executor: the Dot Numberlink board cannot be read, so auto-solve will NOT work here. Use an executor with hookfunction.")
		end
		flowHookAttempted = true -- don't retry every frame; the hook is NOT installed
		return false
	end
	local ok = pcall(function()
		local original = flowInput.new
		if type(original) ~= "function" then error("FlowInput.new missing") end
		hookfunction(original, function(...)
			local session = original(...)
			pcall(function()
				if session and captureSession(session) then
					print("[D Hub] Flow board captured through the hook (size " .. tostring(capturedBoard.Size) .. ")")
				end
			end)
			return session
		end)
	end)
	flowHooked = ok
	if not ok then warn("[D Hub] Could not hook FlowInput.new — falling back to GUI solving.") end
	return ok
end

local function puzzleGuiOpen()
	local open = false
	pcall(function()
		local pg = getPlayerGui()
		if not pg then return end
		if pg:FindFirstChild("PuzzleUI") then open = true; return end
		for _, gui in ipairs(pg:GetChildren()) do
			if gui:IsA("ScreenGui") and gui.Enabled then
				local n = gui.Name:lower()
				if n:find("puzzle", 1, true) or n:find("minigame", 1, true) or n:find("generator", 1, true) then
					open = true; return
				end
			end
		end
	end)
	return open
end

local function applyPuzzleVisibility()
	pcall(function()
		local pg = getPlayerGui()
		if not pg then return end
		local ui = pg:FindFirstChild("PuzzleUI")
		if ui and ui:IsA("ScreenGui") then ui.Enabled = not Config.GenHidePuzzle end
	end)
end

local function looksLikeBoard(t)
	return type(t) == "table" and type(t.Size) == "number"
		and type(t.Pairs) == "table" and type(t.Step) == "function"
end

-- Remember a session/board we managed to get our hands on.
-- (used by the FlowInput hook and the module scan below)
function captureSession(session)
	if type(session) ~= "table" then return false end
	local board = (looksLikeBoard(session) and session) or session.Board
	if not looksLikeBoard(board) and session.Renderer and session.Renderer.Board then
		board = session.Renderer.Board
	end
	if not looksLikeBoard(board) then return false end
	capturedSession = session
	capturedBoard = board
	capturedRenderer = session.Renderer or capturedRenderer
	genState.board = board
	return true
end

-- A board that is still on screen is the only one worth solving; drop it once
-- the puzzle is gone so we never replay a stale board.
-- Is this dot-grid board actually still in play? A board that already reports
-- IsSolved() is FINISHED — Forsaken keeps a reference to the last session, so
-- without this check the solved grid was handed back forever and stole the
-- dispatcher from every minigame that came after it.
local function flowBoardInPlay(board)
	if not looksLikeBoard(board) then return false end
	local solved = false
	pcall(function()
		if type(board.IsSolved) == "function" then solved = board:IsSolved() == true end
	end)
	return not solved
end

local function liveBoardStillValid()
	if not capturedBoard then return false end
	if not puzzleGuiOpen() then return false end
	local ok, alive = pcall(function()
		if capturedSession and capturedSession.Ended then return false end
		if capturedSession and capturedSession.UI and capturedSession.UI.Parent == nil then return false end
		if not looksLikeBoard(capturedBoard) then return false end
		if not flowBoardInPlay(capturedBoard) then
			-- that grid is done; drop it so it can never hijack the next minigame
			capturedBoard = nil
			capturedSession = nil
			return false
		end
		return true
	end)
	if not ok then return false end
	return alive
end

-- Find the live board. Four independent routes, because which one works depends
-- on the executor and on how recently the hub hooked the game:
--   1. the board we already captured through the FlowInput hook
--   2. a session sitting in the FlowInput module (some builds keep it there)
--   3. a live board reachable from the FlowBoard module table
--   4. a board reachable from the PuzzleUI / PlayerGui via the module registry
local function findLiveBoard(deep)
	if liveBoardStillValid() then return capturedBoard, capturedRenderer end
	local found, renderer

	-- 2 + 3: scan the minigame modules for anything board-shaped
	local roots = {}
	local flowInput = getMinigameModule("FlowClientMinigame", "FlowInput")
	if type(flowInput) == "table" then table.insert(roots, flowInput) end
	local boardModule = getMinigameModule("FlowBoard")
	if type(boardModule) == "table" then table.insert(roots, boardModule) end
	if type(capturedSession) == "table" then table.insert(roots, capturedSession) end

	pcall(function()
		local seen = {}
		local function scan(t, depth)
			if found or depth > 4 or type(t) ~= "table" or seen[t] then return end
			seen[t] = true
			if looksLikeBoard(t) then found = t; return end
			-- a session table: { Board = <board>, Renderer = <renderer> }
			if type(t.Board) == "table" and looksLikeBoard(t.Board) then
				found = t.Board
				renderer = t.Renderer
				capturedSession = t
				return
			end
			for _, v in pairs(t) do
				if type(v) == "table" then
					scan(v, depth + 1)
					if found then return end
				end
			end
		end
		for _, root in ipairs(roots) do
			scan(root, 0)
			if found then return end
		end
	end)

	-- Deep search (later retries only): the game can start a Dot puzzle whose
	-- session errors inside :Start() before our hook stores it. The board may
	-- still be alive in memory, so look through the executor's object list.
	if not found and deep then
		local getgcFn = getgc or (debug and debug.getgc)
		if type(getgcFn) == "function" then
			local ok, list = pcall(getgcFn, true)
			if ok and type(list) == "table" then
				for _, obj in ipairs(list) do
					local hit, r = nil, nil
					pcall(function()
						if type(obj) ~= "table" then return end
						if looksLikeBoard(obj) and flowBoardInPlay(obj) then hit = obj
						elseif type(obj.Board) == "table" and looksLikeBoard(obj.Board) and flowBoardInPlay(obj.Board) then
							hit = obj.Board; r = obj.Renderer
						end
					end)
					if hit then found = hit; renderer = r; break end
				end
			end
		end
	end

	if found and not flowBoardInPlay(found) then
		-- the scan turned up a grid that is already finished — ignore it instead of
		-- adopting it as "the puzzle on screen"
		found = nil
		renderer = nil
	end
	if found then
		capturedBoard = found
		capturedRenderer = renderer or capturedRenderer
		genState.board = found
		print("[D Hub] Live flow board found by scanning (size " .. tostring(found.Size) .. ")")
		return found, renderer
	end

	if found then return found, capturedRenderer end
	return nil
end


-- ============================================================
-- Drawing the solution
-- ============================================================
local function currentStepDelay()
	-- "Legit" mode: go slower when another player is close, because a wire that
	-- appears instantly on every tile is the obvious tell.
	if Config.GenLegitSpeed then
		local nearby = false
		pcall(function()
			local hrp = getHRP()
			if not hrp then return end
			for _, pl in ipairs(Players:GetPlayers()) do
				if pl ~= LocalPlayer and pl.Character then
					local r = pl.Character:FindFirstChild("HumanoidRootPart")
					if r and (r.Position - hrp.Position).Magnitude < 25 then nearby = true; break end
				end
			end
		end)
		if nearby then return math.max(0.05, Config.GenLegitDelay) end
	end
	return math.max(0.01, Config.GenStepDelay)
end

-- Solve one already-open puzzle. Returns true when the board was completed.
local function solveOpenPuzzle()
	local previousPhase = genState.phase
	local function restorePhase()
		if genState.phase == "solving" then genState.phase = previousPhase ~= "solving" and previousPhase or "idle" end
	end
	-- The puzzle UI and the board object do not always appear in the same frame.
	-- Wait up to ~2 s for the board instead of giving up on the first look.
	local board, renderer
	for attempt = 1, 30 do
		board, renderer = findLiveBoard(attempt >= 8)
		if board then break end
		task.wait(0.1)
	end
	if not board then
		genState.lastError = "no live board found (executor may not support hookfunction)"
		warn("[D Hub] " .. genState.lastError)
		restorePhase()
		return false
	end
	local size, pairList, dots = readBoard(board)
	if not size then
		genState.lastError = "board has no Size/Pairs"
		restorePhase()
		return false
	end
	genSetStatus("solving " .. size .. "x" .. size)
	genState.phase = "solving"
	local solve = buildSolver(size, pairList, dots)
	local solution = solve(100)
	if not solution then
		-- Retry a couple more times: the search is randomised, and a rare ordering
		-- can miss a solution that exists.
		for _ = 1, 4 do
			task.wait()
			solution = solve(100)
			if solution then break end
		end
	end
	if not solution then
		genState.lastError = "no solution found for this board"
		warn("[D Hub] Numberlink: " .. genState.lastError)
		restorePhase()
		return false
	end
	local startedAt = tick()
	-- Wipe anything already drawn so we always start from a clean board. A wire the
	-- player dragged halfway (or a previous failed attempt) occupies cells the
	-- solution needs, which is the usual reason a board "has no solution".
	pcall(function()
		for pairIndex in pairs(pairList) do board.Paths[pairIndex] = {} end
		if type(board.__rebuild) == "function" then board:__rebuild() end
		if renderer then renderer:Render() end
	end)
	local steps = 0
	-- Stop early only if the user turned everything off mid-run. A manual
	-- "solve this puzzle now" call must still draw the wires even when the
	-- auto toggles are off (genState.active is false in that case).
	for pairIndex, path in pairs(solution) do
		if genState.active == false and not Config.GenAutoSolve and genState.phase ~= "solving" then
			genState.lastError = "stopped (generator features were switched off)"
			restorePhase()
			return false
		end
		if not puzzleGuiOpen() and genState.phase ~= "solving" then break end
		pcall(function()
			if board.Begin then board:Begin(path[1]) end
			if renderer then renderer:Render() end
		end)
		for i = 2, #path do
			if not puzzleGuiOpen() then break end
			local result
			pcall(function()
				result = board:Step(pairIndex, path[i], 0)
				if renderer then renderer:Render() end
			end)
			steps = steps + 1
			if result == "connected" and renderer and renderer.Pulse then
				pcall(function() renderer:Pulse(path[i]) end)
			end
			task.wait(currentStepDelay())
		end
		pcall(function()
			if board.Release then board:Release(pairIndex, false) end
			if renderer then renderer:Render() end
		end)
		task.wait(math.max(0, Config.GenPairDelay))
	end
	-- Did the wires actually land?
	local solved = false
	local checkedOk = false
	pcall(function()
		if type(board.IsSolved) == "function" then
			solved = board:IsSolved() == true
			checkedOk = true
		end
	end)
	-- Some builds' Begin() does not write the starting dot into Paths, so their
	-- own IsSolved() can say false even when every wire is drawn correctly.
	-- Verify by hand before believing a "not solved" answer.
	if checkedOk and not solved then
		local allJoined = true
		local anyPath = false
		pcall(function()
			for pairIndex, ends in pairs(pairList) do
				local path = board.Paths and board.Paths[pairIndex]
				if type(path) == "table" and #path > 0 then
					anyPath = true
					local first, last = path[1], path[#path]
					-- accept the pair's dots in either order, and accept a path that is
					-- one cell short because Begin() did not record the dot
					local fwd = (first == ends[1] and last == ends[2])
					local rev = (first == ends[2] and last == ends[1])
					local shortEnd = ((#path >= 2) and (
						(last == ends[2] and path[1] == ends[1]) or
						(last == ends[1] and path[1] == ends[2]) or
						(#path == 2 and (first == ends[1] or first == ends[2]) and (last == ends[1] or last == ends[2]))
					))
					if not (fwd or rev or shortEnd) then allJoined = false end
				else
					allJoined = false
				end
			end
		end)
		if anyPath and allJoined then
			solved = true
			print("[D Hub] board.IsSolved() said false but every wire joins its two dots — treating as solved")
		end
	end
	if solved then
		-- Genuinely solved: now close the session the way the game does, so the
		-- server registers the layer instead of us just walking away from it.
		pcall(function()
			if capturedSession and type(capturedSession.__finish) == "function" then
				capturedSession:__finish()
				if capturedSession.Callbacks and type(capturedSession.Callbacks.OnSolved) == "function" then
					capturedSession.Callbacks.OnSolved()
				end
			end
		end)
		genState.layersSolved = genState.layersSolved + 1
		genState.solved.flow = genState.solved.flow + 1
		genState.lastSolvedAt = tick()
		genState.lastError = "-"
		print(string.format("[D Hub] Puzzle solved in %.2fs (%d cells, %d layers total)",
			tick() - startedAt, steps, genState.layersSolved))
		restorePhase()
		return true
	end
	-- NOT solved. Do NOT call __finish()/OnSolved() here — finishing an unsolved
	-- board throws the layer away and (on some builds) silently eats progress.
	if not checkedOk then
		-- The board never exposed IsSolved, so we cannot verify. Report honestly
		-- instead of claiming success; the caller decides what to do.
		genState.lastError = "drew the wires but the board reports no IsSolved()"
		warn("[D Hub] " .. genState.lastError)
		restorePhase()
		return false
	end
	genState.lastError = "wires drawn but board still reports unsolved"
	warn("[D Hub] " .. genState.lastError)
	restorePhase()
	return false
end


-- ============================================================
-- SOLVER 2/4 — Blob Numberlink (Connect)
-- ============================================================
-- The blob puzzle is much simpler than the grid one: board.Blobs maps every blob
-- to a colour id, and each colour appears exactly twice. Completing it means
-- connecting the two blobs of each colour:
--     for id, color in pairs(board.Blobs) do group[color] += id end
--     board:Connect(a, b)  -> true when the link was accepted
--     board:IsSolved()     -> true when every colour is joined
local function groupBlobsByColour(board)
	local byColour, order = {}, {}
	local ok = pcall(function()
		for blobId, colour in pairs(board.Blobs) do
			local key = tostring(colour)
			if not byColour[key] then
				byColour[key] = {}
				table.insert(order, key)
			end
			table.insert(byColour[key], blobId)
		end
	end)
	if not ok then return {}, {} end
	return byColour, order
end

-- Works whether we hold a hooked session or only found the board.
-- ---------- forward declarations ----------
-- These helpers are DEFINED further down but CALLED from the solvers below. In Lua
-- a plain `local function foo` declared later is invisible to an earlier function —
-- the call resolves to a nil GLOBAL and throws at runtime (verified by executing
-- this file). Declaring the locals here and defining them without `local` fixes it.
local captureSession, discoverSession, boardModuleHandle, looksLikeBlobBoard

local function solveBlobPuzzle()
	local session = sessions.blob or discoverSession("blob")
	local board = session and session.Board
	local renderer = session and (session.Renderer or session.__renderer)
	if not board then
		-- last resort on weak executors: the board module may hold the active game
		local handle = boardModuleHandle(getMinigameModule("ConnectBoard"))
		if handle then
			if looksLikeBlobBoard(handle) then board = handle
			elseif looksLikeBlobBoard(handle.Board) then
				board = handle.Board
				renderer = handle.Renderer or handle.__renderer
				session = session or handle
			end
		end
	end
	if not (board and type(board.Blobs) == "table") then
		-- fall back to scanning the ConnectBoard module
		local boardModule = getMinigameModule("ConnectBoard")
		pcall(function()
			local function looksLikeConnectBoard(t)
				return type(t) == "table" and type(t.Blobs) == "table" and type(t.Connect) == "function"
			end
			if looksLikeConnectBoard(boardModule) then board = boardModule; return end
			local function scan(t, depth, seen)
				if depth > 3 or type(t) ~= "table" or seen[t] then return end
				seen[t] = true
				if looksLikeConnectBoard(t) then board = t; return end
				if type(t.Board) == "table" and looksLikeConnectBoard(t.Board) then
					board = t.Board; renderer = t.Renderer; session = t; return
				end
				for _, v in pairs(t) do
					if type(v) == "table" then scan(v, depth + 1, seen) end
					if board then return end
				end
			end
			scan(boardModule, 0, {})
		end)
	end
	if not board then
		genState.lastError = "no live blob board found"
		return false
	end
	genState.phase = "solving"
	genState.puzzleType = "blob"
	genState.lastPuzzleType = PUZZLE_LABEL.blob
	genSetStatus("solving blobs")
	local startedAt = tick()
	local byColour, order = groupBlobsByColour(board)
	if #order == 0 then
		genState.lastError = "blob board has no Blobs"
		return false
	end
	-- clear any links the player already made, so we start from a clean board
	pcall(function()
		if type(board.Disconnect) == "function" then
			for blobId in pairs(board.Blobs) do board:Disconnect(blobId) end
		end
		if type(board.__rebuild) == "function" then board:__rebuild() end
		if renderer then renderer:Render() end
	end)
	local linked = 0
	local bailReason = nil
	for _, key in ipairs(order) do
		local group = byColour[key]
		if group and #group >= 2 then
			if not puzzleGuiOpen() then bailReason = "the blob UI closed before it was finished"; break end
			local a, b = group[1], group[#group]
			local accepted = false
			pcall(function() accepted = board:Connect(a, b) and true or false end)
			if accepted then
				linked = linked + 1
				pcall(function()
					if renderer then
						renderer:Render()
						if type(renderer.Pulse) == "function" then renderer:Pulse(b) end
					end
				end)
			end
			task.wait(currentStepDelay())
		end
	end
	local solved = false
	local checkedOk = false
	pcall(function()
		if type(board.IsSolved) == "function" then
			solved = board:IsSolved() == true
			checkedOk = true
		end
	end)
	if not solved then
		-- same tolerance as the flow solver: verify by hand before believing a "no"
		local allLinked = (linked >= #order and linked > 0)
		if allLinked then solved = true end
	end
	if solved then
		pcall(function()
			if session and type(session.__finish) == "function" then
				session:__finish()
				if session.Callbacks and type(session.Callbacks.OnSolved) == "function" then
					session.Callbacks.OnSolved()
				end
			end
		end)
		genState.solved.blob = genState.solved.blob + 1
		genState.lastSolvedAt = tick()
		genState.layersSolved = genState.layersSolved + 1
		genState.lastError = "-"
		print(string.format("[D Hub] Blob Numberlink solved in %.2fs (%d links)", tick() - startedAt, linked))
		return true
	end
	genState.lastError = bailReason or (checkedOk and "blobs linked but the board still reports unsolved" or "could not link the blobs")
	warn("[D Hub] " .. genState.lastError)
	return false
end

-- ============================================================
-- SOLVER 3/4 — Gears
-- ============================================================
-- The gear generator is two separate jobs, and Forsaken splits them:
--   (a) gears lie around the map as Models named "Gear" inside
--       workspace.Map.Ingame.GearsTest; each has a .Root part and a
--       .ProximityPrompt. Walking to one and firing the prompt picks it up.
--       LocalPlayer:GetAttribute("Gears") is how many you are carrying.
--   (b) with the machine open, a gear sits in the middle of the screen and has to
--       be SPUN to seat it. The session exposes an OnTurn(degrees) callback and a
--       table of input connections; disconnecting those takes the wheel away from
--       the player and lets us turn it ourselves:
--           for _, c in pairs(session.__connections) do c:Disconnect() end
--           while not session.Ended and gears > 0 do onTurn(degrees); wait() end
-- forward declaration: firePrompt() is defined further down with the generator
-- prompt helpers, but the gear collector above needs it. Without this, the call
-- resolved to a nil global and gear pickup crashed.
local firePrompt

local function findGearModels()
	local out = {}
	pcall(function()
		local map = Workspace:FindFirstChild("Map")
		local ingame = map and map:FindFirstChild("Ingame")
		if not ingame then return end
		local holder = ingame:FindFirstChild("GearsTest") or ingame:FindFirstChild("Gears")
		if holder then
			for _, obj in ipairs(holder:GetDescendants()) do
				if obj:IsA("Model") and obj.Name == "Gear" then table.insert(out, obj) end
			end
		end
		-- some maps name them differently; fall back to any model called Gear
		if #out == 0 then
			for _, obj in ipairs(ingame:GetDescendants()) do
				if obj:IsA("Model") and obj.Name == "Gear" then table.insert(out, obj) end
			end
		end
	end)
	return out
end

local function gearsHeld()
	local n = 0
	pcall(function() n = LocalPlayer:GetAttribute("Gears") or 0 end)
	return tonumber(n) or 0
end

-- Walk/teleport to gears on the map and pick them up until we carry enough.
local function collectGears(want)
	want = want or 5
	if gearsHeld() >= want then return true end
	local collected = 0
	local deadline = tick() + 25
	while gearsHeld() < want and tick() < deadline do
		if not Config.GenGearAutoCollect then break end
		if Config.GenAvoidKiller and killerIsNear(Config.GenKillerRange) then
			genState.lastError = "killer too close while collecting gears"
			break
		end
		local hrp = getHRP()
		if not hrp then break end
		local gears = findGearModels()
		-- nearest first
		table.sort(gears, function(a, b)
			local pa, pb
			pcall(function() pa = a:GetPivot().Position end)
			pcall(function() pb = b:GetPivot().Position end)
			if not (pa and pb) then return false end
			return (pa - hrp.Position).Magnitude < (pb - hrp.Position).Magnitude
		end)
		local target = gears[1]
		if not target then
			genState.lastError = "no gears found on the map"
			break
		end
		local before = gearsHeld()
		local root, prompt
		pcall(function()
			root = target:FindFirstChild("Root") or target.PrimaryPart or target:FindFirstChildWhichIsA("BasePart")
			prompt = target:FindFirstChildWhichIsA("ProximityPrompt", true)
		end)
		if root then
			pcall(function()
				if Config.GenTeleport then hrp.CFrame = CFrame.new(root.Position + Vector3.new(0, 2, 0))
				else
					local hum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
					if hum then hum:MoveTo(root.Position) end
				end
			end)
			task.wait(Config.GenTeleport and 0.25 or 0.6)
		end
		if prompt then firePrompt(prompt) end
		task.wait(0.35)
		if gearsHeld() > before then collected = collected + 1 end
	end
	if collected > 0 then
		print("[D Hub] Picked up " .. collected .. " gear(s) — now carrying " .. tostring(gearsHeld()))
	end
	return gearsHeld() > 0
end

-- Spin the gear currently in front of us until it seats.
local function solveGearPuzzle()
	local session = sessions.gear or discoverSession("gear")
	if not session then
		genState.lastError = "no live gear session (open a gear generator first)"
		return false
	end
	genState.phase = "solving"
	genState.puzzleType = "gear"
	genState.lastPuzzleType = PUZZLE_LABEL.gear
	genSetStatus("turning gears")
	local startedAt = tick()
	-- find the turn callback; hooked at session creation, but look again in case
	-- the session was found some other way
	local onTurn = session.__dhubOnTurn
	if type(onTurn) ~= "function" then
		pcall(function()
			local input = session.__input
			if input and type(input.OnTurn) == "function" then onTurn = function(d) return input:OnTurn(d) end end
		end)
	end
	if type(onTurn) ~= "function" then
		genState.lastError = "gear session exposes no OnTurn callback"
		return false
	end
	-- take the wheel off the player so our turning is not fought by their mouse
	pcall(function()
		if type(session.__connections) == "table" then
			for _, conn in pairs(session.__connections) do
				pcall(function() conn:Disconnect() end)
			end
		end
	end)
	task.wait(0.4)
	local degrees = math.clamp(tonumber(Config.GenGearTurnDegrees) or 15, 1, 90)
	local delayS = math.clamp(tonumber(Config.GenGearTurnDelay) or 6, 0, 200) / 1000
	local turns = 0
	local deadline = tick() + 30
	local bailReason = nil
	-- Watch the gear count so we can tell when one has actually seated. Without
	-- this the loop had no way to notice progress and would hammer OnTurn
	-- thousands of times until the timeout — 5000 turns in 30s in testing.
	local startGears = gearsHeld()
	local lastGears = startGears
	local turnsSinceSeat = 0
	local seats = 0
	local maxTurnsPerGear = 600   -- generous, but a hard stop on hammering
	while tick() < deadline do
		local ended = false
		pcall(function() ended = session.Ended == true end)
		if ended then break end
		if gearsHeld() < 1 then bailReason = "ran out of gears"; break end
		if not puzzleGuiOpen() then bailReason = "the gear UI closed before it was finished"; break end
		if Config.GenAvoidKiller and killerIsNear(Config.GenKillerRange) then
			bailReason = "killer too close while turning gears"
			genState.lastError = bailReason
			break
		end
		pcall(function() onTurn(degrees) end)
		turns = turns + 1
		turnsSinceSeat = turnsSinceSeat + 1
		-- did a gear just seat itself? (the count we are carrying goes down)
		local nowGears = gearsHeld()
		if nowGears < lastGears then
			seats = seats + (lastGears - nowGears)
			lastGears = nowGears
			turnsSinceSeat = 0
		elseif nowGears > lastGears then
			lastGears = nowGears  -- picked one up mid-solve; just resync
		end
		if turnsSinceSeat >= maxTurnsPerGear then
			bailReason = "the gear did not seat after " .. tostring(maxTurnsPerGear) .. " turns"
			genState.lastError = bailReason
			break
		end
		task.wait(math.max(0.001, delayS))
	end
	-- Only call it solved if a gear actually seated, or the session genuinely
	-- finished. Turning 600 times with nothing seating is a FAILURE, and reporting
	-- it as a solved layer was simply lying to the player.
	local sessionEndedCleanly = false
	pcall(function() sessionEndedCleanly = session.Ended == true end)
	if seats < 1 and not sessionEndedCleanly then
		genState.lastError = bailReason or ("turned the gear " .. tostring(turns) .. " times but it never seated")
		warn("[D Hub] " .. genState.lastError)
		return false
	end
	genState.solved.gear = genState.solved.gear + 1
	genState.lastSolvedAt = tick()
	genState.layersSolved = genState.layersSolved + 1
	genState.lastError = "-"
	print(string.format("[D Hub] Gears: %d turn(s), %d seated, in %.2fs (%d gear(s) left)",
		turns, seats, tick() - startedAt, gearsHeld()))
	return true
end

-- ============================================================
-- SOLVER 4/4 — Locks (Lockpick)
-- ============================================================
-- The lock is a reaction test: a needle sweeps a circle and you must press while
-- it sits on the white mark. The board exposes exactly what is needed:
--   board.State.AnchorTime                 the anchor the sweep is measured from
--   board:AngleAt(serverTime)              where the needle points at that time
--   board:IsOnTarget(angle)                is that angle inside the white mark?
--   board:Press(time)                      -> true when the press counted
--   board:IsBroken()                       -> true when the layer is done
-- and the press has to be reported to the server:
--   session.Network:FireServer("Press", time)
-- Pressing at the wrong time resets the count, so we only ever press when
-- IsOnTarget() says yes — and with GenLockAntiMiss on we also swallow badly timed
-- presses coming from the player's own mouse/spacebar.
-- The lock's needle position is measured against the SERVER clock, but not every
-- build exposes Workspace:GetServerTimeNow() and a few of them throw. Falling
-- back to the local clock keeps the solver working instead of silently never
-- pressing anything (which is what happened before this helper existed).
local function serverNow()
	local t
	pcall(function() t = Workspace:GetServerTimeNow() end)
	if type(t) == "number" and t > 0 then return t end
	return tick()
end

-- ---------- minigame shape predicates ----------
-- Declared up here because several solvers below call them. In Lua, calling a
-- `local function` before its declaration resolves to a nil GLOBAL and throws at
-- runtime ("attempt to call a nil value") — which is exactly what happened to
-- looksLikeLockBoard inside solveLockPuzzle.
function looksLikeBlobBoard(t)
	return type(t) == "table" and type(t.Blobs) == "table" and type(t.Connect) == "function"
end
local function looksLikeLockBoard(t)
	return type(t) == "table" and type(t.IsOnTarget) == "function"
		and type(t.AngleAt) == "function" and type(t.Press) == "function"
end
local function looksLikeGearSession(t)
	return type(t) == "table"
		and (type(t.__connections) == "table" or type(t.OnTurn) == "function" or type(t.__dhubOnTurn) == "function")
		and t.Ended ~= nil
end
local function looksLikeMinigameSession(t)
	return type(t) == "table" and (t.__renderer ~= nil or t.Renderer ~= nil)
end

local function solveLockPuzzle()
	local session = sessions.lock or discoverSession("lock")
	local board = session and ((session.__renderer and session.__renderer.Board) or genState.board)
	local renderer = session and session.__renderer
	if not board then
		local handle = boardModuleHandle(getMinigameModule("LockBoard"))
		if handle then
			if looksLikeLockBoard(handle) then board = handle
			elseif handle.Board and looksLikeLockBoard(handle.Board) then
				board = handle.Board
				renderer = renderer or handle
			end
		end
	end
	if not board then
		-- fall back to scanning the LockBoard module for a live instance
		local lockModule = getMinigameModule("LockBoard")
		pcall(function()
			if looksLikeLockBoard(lockModule) then board = lockModule; return end
			local seen = {}
			local function scan(t, depth)
				if depth > 3 or type(t) ~= "table" or seen[t] then return end
				seen[t] = true
				if looksLikeLockBoard(t) then board = t; return end
				for _, v in pairs(t) do
					if type(v) == "table" then scan(v, depth + 1) end
					if board then return end
				end
			end
			scan(lockModule, 0)
		end)
	end
	if not board then
		genState.lastError = "no live lock board found"
		return false
	end
	genState.phase = "solving"
	genState.puzzleType = "lock"
	genState.lastPuzzleType = PUZZLE_LABEL.lock
	genSetStatus("picking lock")
	local startedAt = tick()
	local lead = tonumber(Config.GenLockLead) or 0.02
	-- If this lock is already open there is nothing to do; bail out immediately so
	-- we never steal the dispatcher from the minigame that IS on screen.
	local alreadyBroken = false
	pcall(function() alreadyBroken = type(board.IsBroken) == "function" and board:IsBroken() == true end)
	if alreadyBroken then
		genState.lastError = "lock already broken"
		sessions.lock = nil
		return false
	end
	local presses = 0
	local deadline = tick() + 40
	local bailReason = nil   -- why we stopped, if we stopped early
	while tick() < deadline do
		if not puzzleGuiOpen() then bailReason = "the lock UI closed before it was finished"; break end
		if Config.GenAvoidKiller and killerIsNear(Config.GenKillerRange) then
			bailReason = "killer too close while picking the lock"
			genState.lastError = bailReason
			break
		end
		local broken = false
		pcall(function() broken = type(board.IsBroken) == "function" and board:IsBroken() == true end)
		if broken then break end
		local onTarget = false
		local now = serverNow()
		pcall(function()
			local anchor = 0
			if board.State and type(board.State.AnchorTime) == "number" then anchor = board.State.AnchorTime end
			local t = math.max(now, anchor)
			if lead > 0 then t = t + lead end
			onTarget = board:IsOnTarget(board:AngleAt(t)) == true
		end)
		if onTarget then
			local accepted = false
			pcall(function() accepted = board:Press(now) and true or false end)
			if accepted then
				presses = presses + 1
				pcall(function()
					if session and session.Network then session.Network:FireServer("Press", now) end
					if renderer and type(renderer.Play) == "function" then renderer:Play() end
				end)
			end
		end
		RunService.RenderStepped:Wait()
	end
	local broken = false
	pcall(function() broken = type(board.IsBroken) == "function" and board:IsBroken() == true end)
	if broken and presses == 0 then
		-- The lock was already finished before we touched it. Don't claim a solve.
		genState.lastError = "lock was already broken (nothing to do)"
		return false
	end
	if broken or presses > 0 then
		genState.solved.lock = genState.solved.lock + 1
		genState.lastSolvedAt = tick()
		genState.layersSolved = genState.layersSolved + 1
		genState.lastError = "-"
		print(string.format("[D Hub] Lock picked in %.2fs (%d press(es), broken=%s)",
			tick() - startedAt, presses, tostring(broken)))
		return true
	end
	-- keep the real reason if we already know it, instead of replacing it
	genState.lastError = bailReason or "lock never reached the mark (or the board was never found)"
	return false
end

-- Prevent the player's own mistimed presses from resetting the lock, by wrapping
-- LockBoard.Press and dropping any press that would not have landed.
local lockAntiMissInstalled = false
local function installLockAntiMiss()
	if lockAntiMissInstalled then return true end
	if type(hookfunction) ~= "function" then return false end
	local lockModule = getMinigameModule("LockBoard")
	if type(lockModule) ~= "table" or type(lockModule.Press) ~= "function" then return false end
	local ok = pcall(function()
		local original = lockModule.Press
		hookfunction(original, function(self, t)
			if Config.GenLockAntiMiss then
				local safe = false
				pcall(function()
					local anchor = (self.State and self.State.AnchorTime) or 0
					safe = self:IsOnTarget(self:AngleAt(math.max(t or 0, anchor))) == true
				end)
				if not safe then return nil end -- swallow the mistimed press
			end
			return original(self, t)
		end)
	end)
	lockAntiMissInstalled = ok
	if ok then print("[D Hub] Lock anti-miss installed — mistimed presses will not reset the lock.") end
	return ok
end

-- ============================================================
-- Session discovery that does NOT need hookfunction
-- ============================================================
-- Hooking the input modules is the cleanest way to get the live session, but it is
-- not available everywhere, and the session can be created before our hook is
-- armed or through a code path we do not see. So each minigame also gets a
-- structural scan: look through loaded Lua objects for something that has the
-- exact shape of that minigame's session/board. This is the same idea as
-- findLiveBoard() does for the flow puzzle, generalised to all four.
local function gcObjects()
	local out = {}
	pcall(function()
		local getgcFn = (getgc or (debug and debug.getgc))
		if type(getgcFn) ~= "function" then return end
		local ok, list = pcall(getgcFn, true)
		if ok and type(list) == "table" then out = list end
	end)
	return out
end



-- Board modules often hold on to the active game. Look for that handle so we can
-- still solve the puzzle on an executor with no hookfunction and no getgc.
function boardModuleHandle(moduleTable)
	if type(moduleTable) ~= "table" then return nil end
	local found
	-- NOTE: the inner function is wrapped in pcall, so it must ASSIGN to `found`
	-- rather than return — a plain `return` there came out of the pcall closure
	-- and this helper used to hand back nil every single time.
	pcall(function()
		local holders = { "Current", "CurrentBoard", "LastSession", "Session", "Active", "Board", "Instance" }
		for _, key in ipairs(holders) do
			if found then return end
			local ok, v = pcall(function() return moduleTable[key] end)
			if not ok then v = nil end
			if type(v) == "function" then
				local ok2, res = pcall(v)
				if ok2 and type(res) == "table" then found = res end
			elseif type(v) == "table" then
				found = v
			end
		end
	end)
	return found
end

-- Find the live session/board for a given minigame without any hook.
-- A blob board that already reports IsSolved() is finished and must never be
-- returned as the live one.
local function blobBoardInPlay(b)
	if not looksLikeBlobBoard(b) then return false end
	local solved = false
	pcall(function()
		if type(b.IsSolved) == "function" then solved = b:IsSolved() == true end
	end)
	return not solved
end
-- A gear session that has ended, or one we can no longer feed with gears, is done.
local function gearSessionInPlay(s)
	if not looksLikeGearSession(s) then return false end
	local ended = false
	pcall(function() ended = s.Ended == true end)
	return not ended
end

function discoverSession(kind)
	if kind == "blob" then
		if sessions.blob and blobBoardInPlay(sessions.blob.Board) then return sessions.blob end
		sessions.blob = nil
		for _, obj in ipairs(gcObjects()) do
			if blobBoardInPlay(obj) then
				return { Board = obj, Renderer = nil, __finish = nil, Callbacks = nil }
			end
			if looksLikeMinigameSession(obj) and blobBoardInPlay(obj.Board) then
				sessions.blob = obj
				return obj
			end
		end
		return nil
	elseif kind == "lock" then
		-- a lock that reports IsBroken() is finished — never treat it as live
		local function lockBoardLive(b)
			if not looksLikeLockBoard(b) then return false end
			local broken = false
			pcall(function() broken = type(b.IsBroken) == "function" and b:IsBroken() == true end)
			return not broken
		end
		if sessions.lock and lockBoardLive((sessions.lock.__renderer or {}).Board) then return sessions.lock end
		for _, obj in ipairs(gcObjects()) do
			if looksLikeMinigameSession(obj) and obj.__renderer and lockBoardLive(obj.__renderer.Board) then
				sessions.lock = obj
				return obj
			end
			if lockBoardLive(obj) then
				return { __renderer = { Board = obj }, Network = nil }
			end
		end
		return nil
	elseif kind == "gear" then
		if sessions.gear and gearSessionInPlay(sessions.gear) then return sessions.gear end
		sessions.gear = nil
		-- prefer the MOST RECENT live gear session: older ones belong to gears that
		-- have already been seated
		local foundGear
		for _, obj in ipairs(gcObjects()) do
			if gearSessionInPlay(obj) then
				if type(obj.OnTurn) == "function" then obj.__dhubOnTurn = function(d) return obj:OnTurn(d) end end
				foundGear = obj
			end
		end
		if foundGear then sessions.gear = foundGear; return foundGear end
		return nil
	end
	return nil
end

-- ============================================================
-- Dispatcher — solve WHATEVER minigame is on screen
-- ============================================================
-- Decide which minigame is open, from (in order of trust):
--   1. a live session we captured through a hook
--   2. the "Puzzle" attribute of the generator we are working on
--   3. what the modules we can find look like
-- Is a stored session still the live one? A session survives in our table after
-- its puzzle closes, so "we have a session" is not the same as "that minigame is
-- on screen right now".
local function sessionAlive(kind)
	local s = sessions[kind]
	if not s then return false end
	local alive = false
	pcall(function()
		-- an explicitly ended session is never live
		if s.Ended == true then alive = false; return end
		if kind == "lock" then
			-- Ask the BOARD, not the UI handle: a lock that reports IsBroken() is
			-- finished and must stop claiming to be "the puzzle on screen" (that
			-- hijacked every later minigame). Otherwise it is live whenever a puzzle
			-- UI is up — checking UI.Parent here used to declare a perfectly live
			-- lock dead on builds where that reference does not replicate.
			local renderer = s.__renderer
			local board = renderer and renderer.Board
			if not board then alive = false; return end
			if type(board.IsBroken) == "function" and board:IsBroken() == true then
				alive = false; return
			end
			alive = puzzleGuiOpen()
		elseif kind == "gear" then
			if s.Ended == true then alive = false; return end
			-- The gear window being open is what makes this session live. Do NOT
			-- also require gears in hand: a freshly opened gear generator starts
			-- with 0 gears (the collector fetches them AFTER the window is up), and
			-- dropping the session at that moment threw away the only handle to the
			-- open puzzle, so the solver never ran and the generator was abandoned.
			-- Running out of gears is handled by the solve loop (it re-collects).
			alive = puzzleGuiOpen()
		elseif kind == "blob" then
			local board = s.Board
			if not board then alive = false; return end
			if type(board.IsSolved) == "function" and board:IsSolved() == true then
				alive = false; return
			end
			alive = puzzleGuiOpen()
		else
			alive = puzzleGuiOpen()
		end
	end)
	return alive
end

local function detectOpenPuzzleType(gen)
	-- 0) Always look for a live session, WITHOUT needing hooks. Do this even when we
	--    still hold a session of some OTHER type from a puzzle we already finished,
	--    and keep going until we find one that is genuinely ALIVE: finding a dead
	--    session must not end the search, or the minigame actually on screen is
	--    never reached.
	pcall(function()
		local kinds = { "lock", "blob", "gear" }
		for _, kind in ipairs(kinds) do
			if not sessionAlive(kind) then
				sessions[kind] = nil
				discoverSession(kind)
			end
		end
	end)
	-- 1) hooked or discovered sessions
	if sessionAlive("lock") then return "lock" end
	if sessionAlive("gear") then return "gear" end
	if sessionAlive("blob") then return "blob" end
	-- A captured dot-grid board is only "the open puzzle" while it is genuinely
	-- unfinished. This used to accept a solved/leftover board forever, which made
	-- every later lock, gear and blob puzzle get reported as "flow".
	if capturedBoard and puzzleGuiOpen() then
		local usable = false
		pcall(function()
			if type(capturedBoard.Size) ~= "number" or type(capturedBoard.Pairs) ~= "table" then return end
			if type(capturedBoard.IsSolved) == "function" and capturedBoard:IsSolved() == true then
				-- that grid is finished; forget it so it cannot hijack the dispatcher
				capturedBoard = nil
				capturedSession = nil
				return
			end
			usable = true
		end)
		if usable then return "flow" end
	end
	if capturedBoard and not puzzleGuiOpen() then
		capturedBoard = nil
		capturedSession = nil
	end
	-- 1b) On a weak executor (no hookfunction, no getgc) none of the session routes
	--     can find anything, so ask the BOARD MODULES themselves whether they are
	--     holding an active game. Without this, a perfectly solvable blob or lock
	--     puzzle was reported as "could not tell which minigame is open".
	pcall(function()
		if not sessions.blob then
			local handle = boardModuleHandle(getMinigameModule("ConnectBoard"))
			if handle and (looksLikeBlobBoard(handle) or looksLikeBlobBoard(handle.Board)) then
				sessions.blob = looksLikeBlobBoard(handle) and { Board = handle } or handle
				if not sessions.blob.Board then sessions.blob.Board = handle end
			end
		end
		if not sessions.lock then
			local handle = boardModuleHandle(getMinigameModule("LockBoard"))
			local lb = handle and (looksLikeLockBoard(handle) and handle or (handle.Board and looksLikeLockBoard(handle.Board) and handle.Board))
			if lb then
				local broken = false
				pcall(function() broken = type(lb.IsBroken) == "function" and lb:IsBroken() == true end)
				if not broken then sessions.lock = handle.__renderer and handle or { __renderer = { Board = lb }, Network = nil } end
			end
		end
		if not sessions.gear then
			local handle = boardModuleHandle(getMinigameModule("GearClientMinigame"))
				or boardModuleHandle(getMinigameModule("GearClientMinigame", "GearInput"))
			if handle then
				if looksLikeGearSession(handle) then
					if type(handle.OnTurn) == "function" then handle.__dhubOnTurn = function(d) return handle:OnTurn(d) end end
					sessions.gear = handle
				elseif looksLikeGearSession(handle.__session) then
					local inner = handle.__session
					if type(inner.OnTurn) == "function" then inner.__dhubOnTurn = function(d) return inner:OnTurn(d) end end
					sessions.gear = inner
				end
			end
		end
	end)
	if sessionAlive("blob") then return "blob" end
	if sessionAlive("lock") then return "lock" end
	if sessionAlive("gear") then return "gear" end
	-- 2) the generator's declared type
	local declared = gen and generatorPuzzleType(gen)
	if declared then return declared end
	declared = genState.current and generatorPuzzleType(genState.current)
	if declared then return declared end
	-- 3) a flow board we can find by scanning
	local board = findLiveBoard()
	if board then return "flow" end
	return nil
end

local function puzzleTypeEnabled(kind)
	if kind == "flow" then return Config.GenSolveFlow end
	if kind == "blob" then return Config.GenSolveBlob end
	if kind == "gear" then return Config.GenSolveGear end
	if kind == "lock" then return Config.GenSolveLock end
	return true
end

-- Solve whatever puzzle is currently open. Returns true if a layer was completed.
local function solveAnyOpenPuzzle(gen)
	hookAllMinigames()
	if Config.GenSolveLock then installLockAntiMiss() end
	local kind = detectOpenPuzzleType(gen)
	if not kind then
		-- Nothing recognisable is on screen. If we just solved something, that is
		-- simply the puzzle being finished — report it as idle, not as a failure.
		local justSolved = (genState.lastSolvedAt or 0) > 0 and (tick() - (genState.lastSolvedAt or 0)) < 2
		if justSolved then
			genState.lastError = "-"
			genSetStatus("idle")
		else
			genState.lastError = "could not tell which minigame is open"
		end
		return false
	end
	if not puzzleTypeEnabled(kind) then
		genState.lastError = (PUZZLE_LABEL[kind] or kind) .. " solving is turned off in the UI"
		return false
	end
	genState.puzzleType = kind
	genState.lastPuzzleType = PUZZLE_LABEL[kind] or kind
	if kind == "blob" then return solveBlobPuzzle() end
	if kind == "gear" then return solveGearPuzzle() end
	if kind == "lock" then return solveLockPuzzle() end
	return solveOpenPuzzle() -- "flow" (the original Dot Numberlink solver)
end

-- ============================================================
-- Opening a generator
-- ============================================================
function firePrompt(prompt)
	if not prompt then return false end
	local fired = false
	-- Executor built-in, most reliable (skips the hold).
	if type(fireproximityprompt) == "function" then
		fired = pcall(function() fireproximityprompt(prompt) end) or fired
	end
	if not fired then
		-- Roblox's own API
		fired = pcall(function() prompt:InputHoldBegin(); task.wait(0.1); prompt:InputHoldEnd() end) or fired
	end
	if not fired then
		-- Last resort: make it instant and press the real key.
		pcall(function()
			local old = prompt.HoldDuration
			prompt.HoldDuration = 0
			task.wait(0.05)
			if type(fireproximityprompt) == "function" then fireproximityprompt(prompt) end
			prompt.HoldDuration = old
			fired = true
		end)
	end
	return fired
end

-- Move to a free side of the generator and fire its prompt until the puzzle is
-- open (or the generator finished / timed out).
local function openGenerator(gen)
	local hrp = getHRP()
	if not (hrp and gen) then return false end
	local side = usableGeneratorSide(gen)
	local prompt = generatorPrompt(gen)
	if not prompt then
		genState.lastError = "generator has no prompt"
		return false
	end
	genSetStatus("moving to generator")
	genState.phase = "moving"
	local targetCFrame = side or CFrame.new(gen:GetPivot().Position + Vector3.new(0, 2, 0))
	if Config.GenTeleport then
		pcall(function() hrp.CFrame = targetCFrame end)
		task.wait(0.25)
	else
		-- walk there
		local hum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
		if hum then pcall(function() hum:MoveTo(targetCFrame.Position) end) end
		local deadline = tick() + 8
		while tick() < deadline do
			hrp = getHRP()
			if not hrp then return false end
			if (hrp.Position - targetCFrame.Position).Magnitude < 5 then break end
			task.wait(0.2)
		end
	end
	genSetStatus("opening generator")
	genState.phase = "opening"
	local startedAt = tick()
	local attempts = 0
	repeat
		if not getHRP() then return false end
		attempts = attempts + 1
		firePrompt(prompt)
		task.wait(0.45)
		local done = generatorProgress(gen)
		if done and done >= 100 then
			genState.generatorsDone = genState.generatorsDone + 1
			return false
		end
		if puzzleGuiOpen() then break end
		if killerIsNear(Config.GenKillerRange) and Config.GenAvoidKiller then
			genState.lastError = "killer too close, aborted"
			return false
		end
	until (tick() - startedAt) >= 8 or attempts >= 16
	if not puzzleGuiOpen() then
		genState.lastError = "puzzle never opened (prompt didn't register)"
		return false
	end
	genState.phase = "solving"
	genState.lastError = "-"
	applyPuzzleVisibility()
	return true
end

-- Work one generator from start to finish: open, solve every layer until the
-- generator is done or we get interrupted.
local function workGenerator(gen)
	genState.current = gen
	genState.active = true
	genState.puzzleType = generatorPuzzleType(gen)
	if genState.puzzleType then
		genState.lastPuzzleType = PUZZLE_LABEL[genState.puzzleType] or genState.puzzleType
	end
	-- Install every minigame hook BEFORE the puzzle opens, whichever type this
	-- generator happens to be dealing us.
	hookFlowInput()
	hookAllMinigames()
	if Config.GenSolveLock then installLockAntiMiss() end

	-- A gear generator is useless without gears in hand: fetch them first.
	if genState.puzzleType == "gear" and Config.GenSolveGear and Config.GenGearAutoCollect then
		if gearsHeld() < 1 then
			genSetStatus("collecting gears")
			genState.phase = "moving"
			collectGears(5)
		end
	end

	if not openGenerator(gen) then
		genState.phase = "idle"
		genState.current = nil
		genState.active = false
		return false
	end
	local deadline = tick() + 90
	while genState.active and tick() < deadline do
		if generatorProgress(gen) == 100 then break end
		if Config.GenStopWhenHit and LocalPlayer.Character then
			local hum = LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
			if hum and hum.Health < (hum.MaxHealth or 100) then
				genState.lastError = "took damage, left the generator"
				break
			end
		end
		if Config.GenAvoidKiller and killerIsNear(Config.GenKillerRange) then
			genState.lastError = "killer came close, left the generator"
			break
		end
		if not puzzleGuiOpen() then
			-- finished (or interrupted) — re-open if the generator isn't done yet
			local p = generatorProgress(gen)
			if p and p >= 100 then break end
			if not openGenerator(gen) then break end
		else
			if Config.GenAutoSolve then
				-- dispatch to whichever of the four minigames this generator is
				local ok = solveAnyOpenPuzzle(gen)
				if not ok then
					-- A gear generator runs out of gears; go and fetch more and retry
					if genState.puzzleType == "gear" and Config.GenGearAutoCollect and gearsHeld() < 1 then
						genSetStatus("out of gears — collecting more")
						collectGears(5)
						if gearsHeld() >= 1 then
							task.wait(0.3)
						else
							break
						end
					else
						break
					end
				end
				task.wait(0.6)
			else
				genState.phase = "waiting"
				genSetStatus("puzzle open — turn on Auto Solve Puzzle")
				task.wait(0.5)
			end
		end
	end
	local p = generatorProgress(gen)
	if p and p >= 100 then genState.generatorsDone = genState.generatorsDone + 1 end
	genState.current = nil
	genState.phase = "idle"
	genState.active = false
	genSetStatus("idle")
	return true
end

-- ============================================================
-- Generator loops
-- ============================================================
local genBusy = false
local lastGenHookTick = 0

-- "Open the generator I am standing at / nearest, then solve it."
local genRetryAt = {} -- generator Model -> tick() before which we won't retry it
connections.genautoopen = RunService.Heartbeat:Connect(function()
	if not (Config.GenAutoOpen or Config.GenAutoFarm) then return end
	if genBusy then return end
	if isKiller(LocalPlayer, LocalPlayer.Character) then return end -- killers can't repair
	if not getHRP() then return end
	if not puzzleGuiOpen() then
		if Config.GenAvoidKiller and killerIsNear(Config.GenKillerRange) then return end
	end
	-- Prefer a generator whose minigame we are willing to solve; skip Noli's fakes.
	local entry
	local now = tick()
	for _, candidate in ipairs(listGenerators()) do
		local coolingDown = genRetryAt[candidate.obj] and now < genRetryAt[candidate.obj]
		if not candidate.fake and not coolingDown then
			local kind = generatorPuzzleType(candidate.obj)
			if not kind or puzzleTypeEnabled(kind) then
				entry = candidate
				break
			end
		end
	end
	if not entry then return end
	if Config.GenAutoOpen and not Config.GenAutoFarm then
		-- only the nearest one, and only if we're already close to it
		local hrp = getHRP()
		if hrp and (hrp.Position - entry.pos).Magnitude > Config.SolveRange and not Config.GenTeleport then
			return
		end
	end
	genBusy = true
	task.spawn(function()
		local ok, err = pcall(function() return workGenerator(entry.obj) end)
		-- Always clear the run state, whatever happened inside, so the next
		-- generator can be picked up. (Previously an error or any early return
		-- left genState.active = true and auto-open never ran again.)
		genState.active = false
		genState.current = nil
		genState.phase = "idle"
		if not ok then
			genState.lastError = "generator run errored: " .. tostring(err)
			warn("[D Hub] " .. genState.lastError)
		end
		local okRun = ok and err
		-- Cool down when the run failed OR the puzzle is still open but nothing could
		-- solve it: re-pressing the prompt every frame in that state is pure spam.
		if not okRun or puzzleGuiOpen() then genRetryAt[entry.obj] = tick() + 6 end
		genBusy = false
	end)
end)

-- Solve whatever puzzle is on screen, whenever it appears — even if the player
-- opened the generator themselves. This is the "solution can be set for how many
-- seconds" feature: the delay between cells is GenStepDelay.
local lastAutoSolveTry = -math.huge
connections.genautosolve = RunService.Heartbeat:Connect(function()
	if not Config.GenAutoSolve then return end
	-- genBusy is the single re-entrancy guard; a stale phase must never block us,
	-- otherwise auto-solve works once and then silently stops forever.
	if genBusy then return end
	if not puzzleGuiOpen() then return end
	-- throttle: a puzzle we cannot read must not trigger a full board scan every frame
	if tick() - lastAutoSolveTry < 0.75 then return end
	lastAutoSolveTry = tick()
	genBusy = true
	task.spawn(function()
		local ok, err = pcall(function()
			applyPuzzleVisibility()
			-- re-arm every minigame hook, then solve whatever is actually on screen
			hookFlowInput()
			hookAllMinigames()
			if Config.GenSolveLock then installLockAntiMiss() end
			solveAnyOpenPuzzle(genState.current)
			genSetStatus("idle")
		end)
		if not ok then
			genState.lastError = "auto-solve errored: " .. tostring(err)
			warn("[D Hub] " .. genState.lastError)
		end
		genState.phase = "idle"
		genBusy = false
	end)
end)

-- Keep the minigame hooks armed from the moment the script loads, so whichever of
-- the four puzzles the game deals us — even one the player opened by hand — is
-- captured and solvable.
connections.genhooks = RunService.Heartbeat:Connect(function()
	if tick() - (lastGenHookTick or 0) < 3 then return end
	lastGenHookTick = tick()
	hookFlowInput()
	hookAllMinigames()
	if Config.GenSolveLock then installLockAntiMiss() end
end)

local solveFailures = 0
local lastSolveFire = 0
isGeneratorDone = function(gen)
	local ok, done = pcall(function()
		if gen:GetAttribute("Done") == true then return true end
		if gen:GetAttribute("Completed") == true then return true end
		local d = gen:FindFirstChild("Done") or gen:FindFirstChild("Completed")
		return d and d:IsA("BoolValue") and d.Value == true
	end)
	return ok and done == true
end
local repairRemote
local repairRemoteLogged = false
local function getRepairRemote()
	if repairRemote and repairRemote.Parent then return repairRemote end
	-- Real path in Forsaken: ReplicatedStorage.Systems.Interaction.Repair
	pcall(function()
		local systems = ReplicatedStorage:FindFirstChild("Systems")
		local interaction = systems and systems:FindFirstChild("Interaction")
		repairRemote = interaction and (interaction:FindFirstChild("Repair")
			or interaction:FindFirstChild("RepairGenerator")
			or interaction:FindFirstChildWhichIsA("RemoteEvent"))
	end)
	if not repairRemote then
		-- Fallbacks, most specific name first.
		repairRemote = findRemoteLog("RepairGenerator") or findRemoteLog("RepairGen")
			or findRemoteLog("CompleteGenerator") or findRemoteLog("SolveGenerator")
			or findRemoteLog("Repair")
	end
	if repairRemote and not repairRemoteLogged then
		repairRemoteLogged = true
		print("[D Hub] Repair remote -> " .. fullName(repairRemote))
	end
	return repairRemote
end
-- Auto Solve: fire the repair remote while you stand next to a generator. No teleport.
connections.autosolve = RunService.Heartbeat:Connect(function()
	if not Config.AutoSolve then return end
	local hrp = getHRP()
	if not hrp then return end
	local target
	for _, gen in ipairs(cachedGenerators) do
		if gen:IsDescendantOf(Workspace) and not isGeneratorDone(gen) then
			local d = (gen:GetPivot().Position - hrp.Position).Magnitude
			if d <= Config.SolveRange then target = gen; break end
		end
	end
	if not target then return end
	if tick() - lastSolveFire < 1.2 then return end
	lastSolveFire = tick()
	local remote = getRepairRemote()
	if not remote then
		solveFailures = solveFailures + 1
		if solveFailures >= 5 then
			Config.AutoSolve = false
			notify("Auto Solve", "Repair remote not found — disabled.", 6)
		end
		return
	end
	-- Both call shapes exist in the wild: Repair:FireServer(generator) and
	-- Repair:FireServer() with the generator already "in use". Try the first,
	-- then the second if it errors.
	local ok = pcall(function() remote:FireServer(target) end)
	if not ok then ok = pcall(function() remote:FireServer(target.Name) end) end
	if not ok then ok = pcall(function() remote:FireServer() end) end
	if not ok then
		solveFailures = solveFailures + 1
		if solveFailures >= 8 then
			Config.AutoSolve = false
			notify("Auto Solve", "Remote errored repeatedly — disabled.", 6)
		end
	else
		solveFailures = 0
	end
end)

connections.autopickup = RunService.Heartbeat:Connect(function()
	if not Config.AutoPickup then return end
	local hrp = getHRP()
	if not hrp then return end
	local nearest, nd = nil, Config.PickupRange
	for _, item in ipairs(cachedItems) do
		local pos
		pcall(function()
			if item:IsDescendantOf(Workspace) then
				pos = (item:IsA("Model") and item:GetPivot().Position) or item.Position
			end
		end)
		if pos then
			local d = (pos - hrp.Position).Magnitude
			if d < nd then nd = d; nearest = item end
		end
	end
	if nearest then
		local pos
		pcall(function() pos = (nearest:IsA("Model") and nearest:GetPivot().Position) or nearest.Position end)
		if not pos then return end
		if nd > 4 then
			local dir = Vector3.new(pos.X - hrp.Position.X, 0, pos.Z - hrp.Position.Z)
			hrp.CFrame = hrp.CFrame + (dir.Unit * math.min(Config.TpWalkSpeed * 0.1, nd))
		else
			hrp.CFrame = CFrame.new(pos)
		end
	end
end)

-- ============================================================
-- Auto Block (Guest 1337)
-- ============================================================
-- Guest 1337's "Block" is a normal ability. It is activated either by firing the
-- game's own ability button (most durable — works even when remotes are
-- patched) or by the central remote:
--     ReplicatedStorage.Modules.Network.RemoteEvent:FireServer("UseActorAbility", "Block")
-- (buffer-wrapped on current builds). The old code fired a non-existent remote
-- named "Block" with no arguments, which is exactly why nothing ever blocked.
--
-- Detection: a killer within range is "swinging" when it plays one of the known
-- attack animations or plays one of the known swing sounds. If neither is
-- recognised (new/renamed animation ids) we fall back to a timing model: a
-- killer that is facing you and inside melee range hits every ~0.95s, so we
-- block on that cadence instead of never blocking at all.
-- Negative-infinity style init: with tick() being seconds-since-epoch, a plain 0
-- already works, but init it explicitly so the FIRST swing is always blockable
-- even in environments where tick() starts near zero.
local lastBlockFire = -math.huge
local lastHoldFire = -math.huge   -- pre-emptive raises, tracked apart from real blocks
local blockStats = { fired = 0, lastReason = "-", lastKiller = "-" }
local lastPunchFire = -math.huge
local killerPresence = {} -- player -> { t = time entered range, lastAuto = time }
local pendingBlockAt = 0   -- a delayed block has been scheduled for this time
local lastSwingSeen = {}  -- player -> { id = anim/sound id, at = tick() }

local function localBlockingAnimPlaying()
	local char = LocalPlayer.Character
	if not char then return false end
	local found = false
	for _, track in ipairs(playingTracksOf(char)) do
		local id = animIdOf(track)
		-- 72722244508749 / 96959123077498 are Guest 1337's block-stance anims.
		if id == "72722244508749" or id == "96959123077498" then found = true; break end
	end
	return found
end

-- Fire the block once, through every mechanism we have, in the configured mode.
-- minimum gap between two block activations. Kept small on purpose: the whole
-- point is to be early, and a long gap was swallowing real swings.
local BLOCK_REFIRE_GAP = 0.22

local function doAutoBlock(killerName, reason, imminent)
	local now = tick()
	-- `imminent` = a swing is actually in flight right now. In that case we stop
	-- being fussy: every gate below that could cost us the hit gets relaxed.
	imminent = imminent and true or false
	-- For an actual swing, only guard against firing twice in the same instant.
	-- A pre-emptive hold that fired moments earlier must never delay this.
	local gap = imminent and 0.02 or BLOCK_REFIRE_GAP
	if now - lastBlockFire < gap then return false end

	-- The cooldown label is a HINT, not a veto. It lags behind the real ability,
	-- and treating it as gospel meant we refused to block swings we could have
	-- blocked. Only obey it when the user explicitly asks for strict behaviour,
	-- and never while a swing is already in flight.
	if Config.AutoBlockStrictReady and not imminent then
		if isAbilityReady("Block") == false then return false end
	elseif isAbilityReady("Block") == false and not imminent and not Config.AutoBlockHold then
		return false
	end

	-- Already in the block stance? Firing again can eat the block — but the stance
	-- of a PREVIOUS block is slow to replicate, and that used to suppress the new
	-- one and get us hit. Only trust this guard when nothing is imminent.
	if localBlockingAnimPlaying() and not imminent then return false end

	local mode = Config.AutoBlockMode
	local ok = false
	if mode ~= "Remote" and mode ~= "KeyPress" then
		ok = activateAbilityButton("Block")
	end
	if not ok and mode ~= "Button" and mode ~= "KeyPress" then
		ok = fireAbilityRemote("Block")
	end
	if not ok and mode == "KeyPress" then
		ok = pressAbilityKey("Block") or ok
	end

	-- REAL BUG (late blocking): lastBlockFire was set BEFORE the attempt and never
	-- rolled back, so one failed activation locked blocking out for 0.55s and the
	-- next real swing landed unblocked. Only a block that actually went through
	-- starts the cooldown.
	if not ok then
		blockStats.failed = (blockStats.failed or 0) + 1
		blockStats.lastFailReason = reason
		if blockStats.failed <= 3 then
			notify("Auto Block", "Couldn't trigger Block — are you playing Guest 1337?", 5)
		end
		return false
	end

	if imminent then
		lastBlockFire = now
	else
		-- A pre-emptive raise is recorded separately. It still counts as a block
		-- for the stats, but it must not start the reactive cooldown window.
		lastHoldFire = now
	end
	blockStats.fired = blockStats.fired + 1
	blockStats.lastReason = reason
	blockStats.lastKiller = killerName or "-"
	blockStats.lastAt = now

	-- Optional parry: Guest 1337 can punch immediately after a block lands.
	if Config.AutoBlockPunch and now - lastPunchFire > 1.2 then
		lastPunchFire = now
		task.delay(0.12, function()
			pcall(function() useAbility("Punch", true) end)
		end)
	end
	return true
end

-- How long to wait between seeing a swing and blocking it.
--
-- This used to return 0.1-0.5s of deliberate wait. That is longer than a Forsaken
-- swing takes to land, so the block went up AFTER the hit — which is exactly the
-- "it blocked, but too late" report. Blocking slightly early costs almost
-- nothing (the block is a stance with a window); blocking slightly late costs the
-- hit. So the default is now ZERO wait, and the per-killer table only applies if
-- you explicitly opt back in.
local function blockDelayFor(killerChar)
	local lead = (tonumber(Config.AutoBlockLeadMs) or 0) / 1000
	if not Config.AutoBlockUseSwingDelay then
		return math.max(0, 0 - lead)   -- fire immediately
	end
	local base = BLOCK_ANIM_DELAYS[(tostring(killerChar and killerChar.Name or "")):lower()] or 0.18
	local extra = tonumber(Config.AutoBlockPing) or 0.05
	return math.max(0, base - extra - lead)
end

-- ============================================================
-- Auto Block — timing rewrite
-- ============================================================
-- Why it used to be late, measured end to end:
--   * the loop ran on Heartbeat, which fires AFTER the physics step        (+1 frame)
--   * on spotting a swing it then WAITED blockDelayFor() = 0.1-0.5s        (+100-500ms)
--   * task.delay() pushed the block to a later frame again                 (+1 frame)
--   * isAbilityReady()==false vetoed the block even mid-swing              (skipped entirely)
--   * a failed activation still burned the 0.55s refire window              (next swing lost)
--   * the block stance of the PREVIOUS block suppressed the new one         (skipped entirely)
-- A Forsaken swing lands well inside that budget, so the block went up after the hit.
--
-- What it does now:
--   * runs on Stepped (BEFORE physics) and PreRender, whichever comes first
--   * fires the instant a swing is seen (delay is opt-in, default 0)
--   * raises the block BEFORE the swing when a killer is a genuine threat
--     ("hold" mode) so there is no frame-perfect timing to get wrong
--   * never burns the refire window on a failed activation

local lastWorldSoundScan = 0
local wasInBlockStance = false
local holdActive = false

-- Is this killer an immediate threat to us right now?
local function killerIsThreat(char, hrp, myRoot, dist, facingOk)
	if dist > (Config.AutoBlockHoldRange or 15) then return false end
	if not facingOk then return false end
	-- closing distance is a threat even before the swing animation starts
	local closing = false
	pcall(function()
		local v = hrp.AssemblyLinearVelocity or hrp.Velocity
		if v then
			local toMe = (myRoot.Position - hrp.Position)
			if toMe.Magnitude > 0.01 then
				local approach = v:Dot(toMe.Unit)
				-- killer moving toward us at any real speed
				if approach > 2 then closing = true end
			end
		end
	end)
	if closing then return true end
	-- or simply standing on top of us, facing us
	return dist <= math.max(6, (Config.AutoBlockHoldRange or 15) * 0.5)
end

local function autoBlockTick()
	if not Config.AutoBlock then holdActive = false; return end
	-- Block is Guest 1337's ability. Don't try to fire it as another character.
	local myChar = LocalPlayer.Character
	if myChar and myChar.Name and SURVIVOR_NAMES[myChar.Name] and myChar.Name ~= "Guest 1337" then
		return
	end
	if isAbilityReady("Block") == nil and not getAbilityButton("Block") and not getAbilityRemote() then
		return -- no way to activate it at all (e.g. lobby)
	end
	local myRoot = getHRP()
	if not myRoot then return end
	local range = Config.AutoBlockRange or 18

	local seen = {}
	local threatKiller, threatDist
	for p, char in pairs(playerChars) do
		if isKiller(p, char) and char then
			local hrp = char:FindFirstChild("HumanoidRootPart")
			local hum = char:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 then
				local dist = (hrp.Position - myRoot.Position).Magnitude
				if dist <= range then
					seen[p] = true
					-- facing is only used to *reduce* false triggers when the user opts in;
					-- by default any swing inside range is blocked, from any direction.
					local facingOk = (not Config.AutoBlockFacing) or killerIsFacingMe(hrp)

					-- ---- 1) definite swing: known attack animation ----
					local swingId, swingTimePos = killerIsSwinging(char)
					-- ---- 2) definite swing: known swing sound ----
					local swingSound = false
					if not swingId then
						swingSound = nearbyKillerSwingSound(char, range + 6)
						-- REAL PERF BUG: scanning Workspace:GetDescendants() every frame is
						-- expensive and was adding measurable frame time, which itself made
						-- the block late. Throttle the whole-world scan.
						if not swingSound and tick() - lastWorldSoundScan > 0.15 then
							lastWorldSoundScan = tick()
							swingSound = nearbyKillerSwingSound(Workspace, range + 4)
						end
					end
					if (swingId or swingSound) and facingOk then
						local now = tick()
						local tag = swingId or "sound"
						local prev = lastSwingSeen[p]
						-- A single swing stays "playing" for ~0.4s (the whole anim) and the
						-- sound plays for ~1s, so only schedule ONE block per swing.
						-- Is this the tail of the swing we already blocked, or a new one?
						-- A restarted track (TimePosition went backwards) is a NEW swing even
						-- though the animation id is identical. Only treat it as the same
						-- swing if the id matches, TimePosition did NOT restart, and we are
						-- still within a short window.
						local sameSwing = false
						if prev and prev.id == tag then
							local withinWindow = (now - prev.at) < 0.35
							local restarted = false
							if swingTimePos and prev.tp then
								if swingTimePos < prev.tp - 0.02 then restarted = true end
							end
							sameSwing = withinWindow and not restarted
						end
						-- No `now - lastBlockFire` gate here: this is a real, new swing and
						-- it gets blocked right now no matter what fired a moment ago.
						if not sameSwing then
							lastSwingSeen[p] = { id = tag, at = now, tp = swingTimePos }
							local reason = swingId and ("attack anim " .. tostring(swingId)) or "swing sound"
							local delay = blockDelayFor(char)
							if delay <= 0.005 then
								-- FIRE IMMEDIATELY. This is the whole fix.
								doAutoBlock(p.Name, reason, true)
							else
								pendingBlockAt = now + delay
								task.delay(delay, function()
									pendingBlockAt = 0
									if Config.AutoBlock then doAutoBlock(p.Name, reason, true) end
								end)
							end
						end
					end

					-- ---- 3) pre-emptive threat tracking ----
					if Config.AutoBlockHold and facingOk and killerIsThreat(char, hrp, myRoot, dist, facingOk) then
						if not threatDist or dist < threatDist then
							threatDist = dist
							threatKiller = p
						end
					end

					-- ---- 4) legacy cadence fallback ----
					if Config.AutoBlockPredictive and not Config.AutoBlockHold and facingOk and dist <= 11 then
						local st = killerPresence[p]
						local now = tick()
						if not st then
							st = { t = now, lastAuto = now - 0.6 }
							killerPresence[p] = st
						end
						if now - st.t > 0.25 and now - st.lastAuto > 0.95 then
							st.lastAuto = now
							doAutoBlock(p.Name, "predictive (in melee range, facing)", false)
						end
					elseif not Config.AutoBlockPredictive or Config.AutoBlockHold then
						killerPresence[p] = nil
					end
				end
			end
		end
	end

	-- ---- pre-emptive hold: raise the block BEFORE any swing ----
	if Config.AutoBlockHold then
		if threatKiller then
			local blockingNow = localBlockingAnimPlaying()
			local droppedSinceLast = wasInBlockStance and not blockingNow
			local sinceHold = tick() - lastHoldFire
			local sinceRealBlock = tick() - lastBlockFire
			-- fire when: we are not blocking and the refresh interval elapsed, or the
			-- stance just dropped. Use whichever raise happened last.
			local sinceAnyRaise = math.min(sinceHold, sinceRealBlock)
			if (not blockingNow and sinceAnyRaise >= (Config.AutoBlockHoldRefresh or 0.25))
				or (droppedSinceLast and sinceAnyRaise >= 0.12) then
				if doAutoBlock(threatKiller.Name, "pre-emptive (killer in threat range)", false) then
					holdActive = true
					blockStats.holds = (blockStats.holds or 0) + 1
				end
			end
			wasInBlockStance = blockingNow
		else
			wasInBlockStance = false
			holdActive = false
		end
	end

	for p in pairs(killerPresence) do
		if not seen[p] then killerPresence[p] = nil end
	end
	for p, st in pairs(lastSwingSeen) do
		if tick() - st.at > 2 then lastSwingSeen[p] = nil end
	end
end

-- Run as EARLY in the frame as possible. Stepped fires before the physics step;
-- PreRender fires before the frame is drawn. Heartbeat fires after physics and is
-- kept only as a safety net for builds that do not raise the other two.
if RunService.Stepped then
	connections.autoblockstepped = RunService.Stepped:Connect(function()
		if Config.AutoBlockOnStepped then autoBlockTick() end
	end)
end
if RunService.PreRender then
	connections.autoblockprerender = RunService.PreRender:Connect(function()
		if Config.AutoBlockOnStepped then autoBlockTick() end
	end)
elseif RunService.RenderStepped then
	connections.autoblockrender = RunService.RenderStepped:Connect(function()
		if Config.AutoBlockOnStepped then autoBlockTick() end
	end)
end
connections.autoblock = RunService.Heartbeat:Connect(function()
	if Config.AutoBlockOnStepped then return end   -- already handled earlier in the frame
	autoBlockTick()
end)

connections.antikb = RunService.Stepped:Connect(function()
	if not Config.AntiKnockback then return end
	local hrp = getHRP()
	if not hrp then return end
	local v
	local got = pcall(function() v = hrp.Velocity end)
	-- Velocity can legitimately be nil (fresh character, or a build/executor that
	-- does not expose it). Indexing it unguarded threw once per frame.
	if not got or not isVector3(v) then return end
	local ok, heavy = pcall(function() return (v.X * v.X + v.Z * v.Z) > 3600 end)
	if ok and heavy then
		pcall(function() hrp.Velocity = Vector3.new(0, v.Y, 0) end)
	end
end)

connections.hitbox = RunService.Heartbeat:Connect(function()
	if not Config.HitboxExpander then return end
	applyHitbox()
end)

local lastAuraFire = 0
local lastAuraButtonTry = 0
connections.killaura = RunService.Heartbeat:Connect(function()
	if not Config.KillAura then return end
	-- Only attack when WE are the killer, otherwise this would hit our own
	-- survivor teammates.
	if not isKiller(LocalPlayer, LocalPlayer.Character) then return end
	local hrp = getHRP()
	if not hrp then return end
	if tick() - lastAuraFire <= 0.4 then return end
	for p, char in pairs(playerChars) do
		if not isKiller(p, char) then
			local h = char:FindFirstChild("HumanoidRootPart")
			local hum = char:FindFirstChildOfClass("Humanoid")
			if h and hum and hum.Health > 0 and (h.Position - hrp.Position).Magnitude <= Config.KillAuraRange then
				lastAuraFire = tick()
				-- Forsaken's killer M1 is the "Slash" ability: the game's own attack
				-- button first, then the central remote
				-- (RemoteEvent:FireServer("UseActorAbility", "Slash")).
				local done = false
				if isAbilityReady("Slash") ~= false then
					done = activateAbilityButton("Slash")
				end
				if not done then done = fireAbilityRemote("Slash") end
				if not done and tick() - lastAuraButtonTry > 2 then
					lastAuraButtonTry = tick()
					done = pressAbilityKey("Slash")
				end
				if not done then
					-- Unknown build: last-ditch legacy guesses.
					pcall(function()
						local atk = findRemoteLog("Attack") or findRemoteLog("M1")
						if atk then atk:FireServer() end
					end)
				end
				break
			end
		end
	end
end)

local genStatusParagraph -- created by the UI further down
local lastGenStatusUpdate = 0
connections.genstatus = RunService.Heartbeat:Connect(function()
	if tick() - lastGenStatusUpdate < 1 then return end
	lastGenStatusUpdate = tick()
	local para = genStatusParagraph
	if not para or type(para.Set) ~= "function" then return end
	pcall(function()
		local gens = listGenerators()
		local nearest = gens[1]
		local s = genState.solved
		local line = "phase: " .. tostring(genState.phase)
			.. " | " .. tostring(genState.statusText)
			.. " | puzzle: " .. tostring(genState.lastPuzzleType)
			.. " | layers: " .. tostring(genState.layersSolved)
			.. "\nsolved -> wires: " .. tostring(s.flow)
			.. " | blobs: " .. tostring(s.blob)
			.. " | gears: " .. tostring(s.gear)
			.. " | locks: " .. tostring(s.lock)
			.. " | generators done: " .. tostring(genState.generatorsDone)
			.. "\npuzzle open: " .. tostring(puzzleGuiOpen())
			.. " | gears held: " .. tostring(gearsHeld())
			.. " | speed: " .. tostring(Config.GenStepDelay) .. "s/step"
			.. " | last error: " .. tostring(genState.lastError)
			.. "\ngenerators found: " .. tostring(#gens)
			.. (nearest and (" | nearest: " .. math.floor(nearest.dist) .. " studs, " .. math.floor(nearest.progress) .. "%" .. (nearest.fake and " (FAKE)" or "") .. (generatorPuzzleType(nearest.obj) and (" [" .. (PUZZLE_LABEL[generatorPuzzleType(nearest.obj)] or "?") .. "]") or "")) or "")
		para:Set({ Title = "Generator status", Content = line })
	end)
end)

local blockStatusParagraph -- created by the UI further down
local lastBlockStatusUpdate = 0
connections.blockstatus = RunService.Heartbeat:Connect(function()
	if tick() - lastBlockStatusUpdate < 1 then return end
	lastBlockStatusUpdate = tick()
	local para = blockStatusParagraph
	if not para or type(para.Set) ~= "function" then return end
	pcall(function()
		local btn = getAbilityButton("Block")
		local ready = isAbilityReady("Block")
		local line = (Config.AutoBlock and "ON" or "OFF")
			.. " | blocks fired: " .. tostring(blockStats.fired)
			.. " | pre-emptive: " .. tostring(blockStats.holds or 0)
			.. " | failed: " .. tostring(blockStats.failed or 0)
			.. " | last: " .. tostring(blockStats.lastReason)
			.. " (" .. tostring(blockStats.lastKiller) .. ")"
			.. "\nreacts on: " .. (Config.AutoBlockOnStepped and "Stepped/PreRender (early)" or "Heartbeat (late)")
			.. " | swing delay: " .. (Config.AutoBlockUseSwingDelay and "ON (old, late)" or "OFF (instant)")
			.. " | pre-emptive hold: " .. (Config.AutoBlockHold and "ON" or "OFF")
			.. (Config.AutoBlockLeadMs ~= 0 and (" | lead " .. tostring(Config.AutoBlockLeadMs) .. "ms") or "")
			.. " | Block button: " .. (btn and "yes" or "no")
			.. " | remote: " .. (abilityRemote and "yes" or "no")
			.. " | ready: " .. tostring(ready)
			.. " | method: " .. tostring(Config.AutoBlockMode)
			.. " | payload: " .. tostring(abilityPayloadMode.Block or "untried")
		para:Set({ Title = "Auto Block status", Content = line })
	end)
end)

connections.uiassist = RunService.Heartbeat:Connect(function()
	if (Config.SkipCutscene or Config.AutoLobby) and tick() - lastUi > 1 then
		lastUi = tick()
		if Config.SkipCutscene then clickButtons("skip") end
		if Config.AutoLobby then clickButtons("lobby") end
	end
end)

-- ============================================================
-- UI (Rayfield)
-- ============================================================
local _rfOk, _rf = pcall(function()
	local f = loadstring(game:HttpGet("https://sirius.menu/rayfield"))
	if not f then error("Rayfield loadstring failed") end
	return f()
end)
if _rfOk and _rf then
	Rayfield = _rf
else
	-- Loops above already started; don't die here. Fall back to a no-op UI so
	-- setup + the getgenv API still register (features remain toggleable via
	-- getgenv().ForsakenDHub.Config) and unload still works.
	warn("[D Hub] Rayfield failed to load (" .. tostring(_rf) .. ") - UI disabled, core loops + API still active. Check internet/executor HttpGet access.")
	local _stubTab = {}
	for _, _m in ipairs({ "CreateSection", "CreateToggle", "CreateSlider", "CreateButton", "CreateColorPicker", "CreateParagraph", "CreateDropdown" }) do
		_stubTab[_m] = function() return { Set = function() end, Refresh = function() end } end
	end
	local _stubWindow = { CreateTab = function() return _stubTab end }
	Rayfield = {
		Notify = function() end,
		CreateWindow = function() return _stubWindow end,
	}
end

local Window = Rayfield:CreateWindow({
	Name = "D Hub | Forsaken",
	LoadingTitle = "D Hub Forsaken",
	LoadingSubtitle = "Rayfield Hub",
	ConfigurationSaving = { Enabled = true, FolderName = "DHubForsaken", FileName = "Config" },
	KeySystem = false,
})

local function add(tab, method, props)
	local ok, el = pcall(function() return tab[method](tab, props) end)
	if not ok then warn("Rayfield " .. method .. " failed: " .. tostring(el)) end
	return el
end

local VisualsTab = Window:CreateTab("Visuals", 4483362458)
local AutomationTab = Window:CreateTab("Automation", 4483362458)
local MovementTab = Window:CreateTab("Movement", 4483362458)
local DefenseTab = Window:CreateTab("Defense", 4483362458)
local MiscTab = Window:CreateTab("Misc", 4483362458)

-- Visuals.
add(VisualsTab, "CreateSection", { Name = "Player ESP" })
add(VisualsTab, "CreateToggle", {
	Name = "Player ESP", CurrentValue = false, Flag = "PlayerEsp",
	Callback = function(v) Config.PlayerEsp = v; refreshPlayerEsp() end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Show Survivors", CurrentValue = true, Flag = "EspSurvivors",
	Callback = function(v) Config.EspSurvivors = v end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Show Killers", CurrentValue = true, Flag = "EspKillers",
	Callback = function(v) Config.EspKillers = v end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Show Name", CurrentValue = true, Flag = "ShowName",
	Callback = function(v) Config.ShowName = v end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Show Distance", CurrentValue = true, Flag = "ShowDistance",
	Callback = function(v) Config.ShowDistance = v end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Show Health", CurrentValue = true, Flag = "ShowHealth",
	Callback = function(v) Config.ShowHealth = v end,
})
add(VisualsTab, "CreateColorPicker", {
	Name = "Survivor Color", Color = Config.SurvivorColor, Flag = "SurvivorColor",
	Callback = function(c) Config.SurvivorColor = c end,
})
add(VisualsTab, "CreateColorPicker", {
	Name = "Killer Color", Color = Config.KillerColor, Flag = "KillerColor",
	Callback = function(c) Config.KillerColor = c end,
})

add(VisualsTab, "CreateSection", { Name = "World ESP" })
add(VisualsTab, "CreateToggle", {
	Name = "Generator ESP", CurrentValue = false, Flag = "GeneratorEsp",
	Callback = function(v) Config.GeneratorEsp = v end,
})
add(VisualsTab, "CreateColorPicker", {
	Name = "Generator Color", Color = Config.GeneratorColor, Flag = "GeneratorColor",
	Callback = function(c) Config.GeneratorColor = c end,
})
add(VisualsTab, "CreateToggle", {
	Name = "Item ESP", CurrentValue = false, Flag = "ItemEsp",
	Callback = function(v) Config.ItemEsp = v end,
})
add(VisualsTab, "CreateColorPicker", {
	Name = "Item Color", Color = Config.ItemColor, Flag = "ItemColor",
	Callback = function(c) Config.ItemColor = c end,
})

-- Automation.
-- Generator solver ------------------------------------------------------
add(AutomationTab, "CreateSection", { Name = "Generator Solver" })
add(AutomationTab, "CreateToggle", {
	Name = "Auto Solve Puzzle", CurrentValue = false, Flag = "GenAutoSolve",
	Callback = function(v)
		Config.GenAutoSolve = v
		if v then
			flowHooked = false
			flowHookAttempted = false
			flowHookWarned = false
			capturedBoard = nil
			capturedSession = nil
			minigameModules = {}
			notify("Generator", "Open a generator — the hub draws the wires for you.", 5)
			print("[D Hub] Auto Solve Puzzle ON. Step delay = " .. tostring(Config.GenStepDelay) .. "s per cell")
		end
	end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Seconds Per Step", Range = {0.01, 2}, Increment = 0.01, Suffix = "s",
	CurrentValue = Config.GenStepDelay, Flag = "GenStepDelay",
	Callback = function(v)
		Config.GenStepDelay = v
		print("[D Hub] Generator solve speed: " .. tostring(v) .. "s per cell")
	end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Delay Between Wires", Range = {0, 2}, Increment = 0.05, Suffix = "s",
	CurrentValue = Config.GenPairDelay, Flag = "GenPairDelay",
	Callback = function(v) Config.GenPairDelay = v end,
})
add(AutomationTab, "CreateSection", { Name = "Which Minigames To Solve" })
add(AutomationTab, "CreateParagraph", {
	Title = "Forsaken has 4 generator minigames",
	Content = "Since update 5.3.0 each generator deals one of four: Dot Numberlink (7x7 wires), Blob Numberlink (drag blobs to their twin), Gears (collect + spin) and Locks (hit the needle on the mark). Each has its own solver — turn off any you don't want.",
})
add(AutomationTab, "CreateToggle", {
	Name = "Solve Dot Numberlink (wires)", CurrentValue = true, Flag = "GenSolveFlow",
	Callback = function(v) Config.GenSolveFlow = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Solve Blob Numberlink (blobs)", CurrentValue = true, Flag = "GenSolveBlob",
	Callback = function(v) Config.GenSolveBlob = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Solve Gears (collect + spin)", CurrentValue = true, Flag = "GenSolveGear",
	Callback = function(v) Config.GenSolveGear = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Solve Locks (lockpick)", CurrentValue = true, Flag = "GenSolveLock",
	Callback = function(v)
		Config.GenSolveLock = v
		if v then installLockAntiMiss() end
	end,
})
add(AutomationTab, "CreateSection", { Name = "Gears & Locks" })
add(AutomationTab, "CreateToggle", {
	Name = "Auto Collect Gears", CurrentValue = true, Flag = "GenGearAutoCollect",
	Callback = function(v) Config.GenGearAutoCollect = v end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Gear Turn Degrees", Range = {1, 90}, Increment = 1, Suffix = "°",
	CurrentValue = Config.GenGearTurnDegrees, Flag = "GenGearTurnDegrees",
	Callback = function(v) Config.GenGearTurnDegrees = v end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Gear Turn Delay", Range = {0, 200}, Increment = 1, Suffix = " ms",
	CurrentValue = Config.GenGearTurnDelay, Flag = "GenGearTurnDelay",
	Callback = function(v) Config.GenGearTurnDelay = v end,
})
add(AutomationTab, "CreateButton", {
	Name = "Collect Gears Now",
	Callback = function()
		task.spawn(function()
			local ok = collectGears(5)
			notify("Gears", ok and ("Carrying " .. tostring(gearsHeld()) .. " gear(s)") or "No gears found on the map", 4)
		end)
	end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Lock: No Fail Penalty", CurrentValue = true, Flag = "GenLockAntiMiss",
	Callback = function(v)
		Config.GenLockAntiMiss = v
		if v then installLockAntiMiss() end
	end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Lock Lead Time", Range = {0, 0.1}, Increment = 0.005, Suffix = "s",
	CurrentValue = Config.GenLockLead, Flag = "GenLockLead",
	Callback = function(v) Config.GenLockLead = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Open Nearest Generator", CurrentValue = false, Flag = "GenAutoOpen",
	Callback = function(v)
		Config.GenAutoOpen = v
		if v then
			resetMinigameModules()
			notify("Generator", "Walking/teleporting to the nearest generator and opening it.", 5)
		end
	end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Generator Auto Farm (all)", CurrentValue = false, Flag = "GenAutoFarm",
	Callback = function(v)
		Config.GenAutoFarm = v
		if v then
			Config.GenAutoSolve = true
			Config.GenAutoOpen = true
			resetMinigameModules()
			notify("Generator", "Farming every generator on the map.", 5)
		end
	end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Teleport To Generator", CurrentValue = true, Flag = "GenTeleport",
	Callback = function(v) Config.GenTeleport = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Slower When Players Are Near", CurrentValue = false, Flag = "GenLegitSpeed",
	Callback = function(v) Config.GenLegitSpeed = v end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Legit Speed (per step)", Range = {0.1, 3}, Increment = 0.05, Suffix = "s",
	CurrentValue = Config.GenLegitDelay, Flag = "GenLegitDelay",
	Callback = function(v) Config.GenLegitDelay = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Hide Puzzle Window", CurrentValue = false, Flag = "GenHidePuzzle",
	Callback = function(v) Config.GenHidePuzzle = v; applyPuzzleVisibility() end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Stop If Killer Is Close", CurrentValue = true, Flag = "GenAvoidKiller",
	Callback = function(v) Config.GenAvoidKiller = v end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Killer Danger Range", Range = {10, 60}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.GenKillerRange, Flag = "GenKillerRange",
	Callback = function(v) Config.GenKillerRange = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Stop When Damaged", CurrentValue = true, Flag = "GenStopWhenHit",
	Callback = function(v) Config.GenStopWhenHit = v end,
})
add(AutomationTab, "CreateButton", {
	Name = "Open + Solve This Generator",
	Callback = function()
		if genBusy then notify("Generator", "Already working a generator.", 3); return end
		local entry = nearestGeneratorEntry(true)
		if not entry then notify("Generator", "No unfinished generator found.", 4); return end
		resetMinigameModules()
		notify("Generator", "Opening nearest generator (" .. math.floor(entry.dist) .. " studs)", 4)
		genBusy = true
		task.spawn(function()
			local ok, err = pcall(function() return workGenerator(entry.obj) end)
			genBusy = false
			notify("Generator", ok and ("Done — layers solved: " .. genState.layersSolved) or ("Failed: " .. tostring(err)), 4)
		end)
	end,
})
add(AutomationTab, "CreateButton", {
	Name = "Solve The Open Puzzle Now",
	Callback = function()
		if not puzzleGuiOpen() then
			notify("Generator", "No puzzle is open right now — repair a generator first.", 4)
			return
		end
		task.spawn(function()
			hookFlowInput()
			hookAllMinigames()
			local kind = detectOpenPuzzleType(genState.current)
			local ok = solveAnyOpenPuzzle(genState.current)
			notify("Generator", ok
				and ((PUZZLE_LABEL[kind] or "Puzzle") .. " solved")
				or ("Couldn't solve " .. (PUZZLE_LABEL[kind] or "puzzle") .. ": " .. tostring(genState.lastError)), 5)
		end)
	end,
})
add(AutomationTab, "CreateButton", {
	Name = "Solve All 4 Minigame Types (test)",
	Callback = function()
		-- Arms every hook and reports which minigames this server is running.
		hookFlowInput()
		local hooked = hookAllMinigames()
		if Config.GenSolveLock then installLockAntiMiss() end
		local types = {}
		for _, g in ipairs(listGenerators()) do
			local kind = generatorPuzzleType(g.obj)
			local label = kind and (PUZZLE_LABEL[kind] or kind) or "unknown"
			types[label] = (types[label] or 0) + 1
		end
		local parts = {}
		for label, count in pairs(types) do table.insert(parts, label .. " x" .. count) end
		table.sort(parts)
		local text = (#parts > 0) and table.concat(parts, ", ") or "no generators found"
		notify("Generator", "Minigames in this round: " .. text .. " | hooks armed: " .. tostring(hooked or flowHooked), 6)
		print("[D Hub] Minigame types this round: " .. text)
		print("[D Hub] Hooks — flow:" .. tostring(flowHooked)
			.. " blob:" .. tostring(sessionHooksDone.blob == true)
			.. " gear:" .. tostring(sessionHooksDone.gear == true)
			.. " lock:" .. tostring(sessionHooksDone.lock == true))
	end,
})
local genStatusParagraph
genStatusParagraph = add(AutomationTab, "CreateParagraph", {
	Title = "Generator status", Content = "idle",
})
add(AutomationTab, "CreateSection", { Name = "Other Objectives" })
add(AutomationTab, "CreateToggle", {
	Name = "Legacy: Fire Repair Remote", CurrentValue = false, Flag = "AutoSolve",
	Callback = function(v)
		Config.AutoSolve = v
		if v then
			lastSolveFire = 0
			solveFailures = 0
			notify("Generator", "Legacy remote mode on — the puzzle solver above is the reliable one.", 5)
		end
	end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Interact Range", Range = {4, 20}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.SolveRange, Flag = "SolveRange",
	Callback = function(v) Config.SolveRange = v end,
})
add(AutomationTab, "CreateToggle", {
	Name = "Auto Pickup Items", CurrentValue = false, Flag = "AutoPickup",
	Callback = function(v) Config.AutoPickup = v end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Pickup Range", Range = {5, 40}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.PickupRange, Flag = "PickupRange",
	Callback = function(v) Config.PickupRange = v end,
})
add(AutomationTab, "CreateButton", {
	Name = "Teleport to Nearest Generator",
	Callback = function()
		local hrp = getHRP()
		local gen = nearestGenerator()
		if hrp and gen then
			hrp.CFrame = CFrame.new(gen:GetPivot().Position + Vector3.new(0, 3, 0))
			notify("Teleport", "Moved to nearest generator", 3)
		else
			notify("Teleport", "No generator found", 3)
		end
	end,
})
add(AutomationTab, "CreateButton", {
	Name = "Collect Nearest Item",
	Callback = function()
		local hrp = getHRP()
		if not hrp then notify("Collect", "No character (respawn first)", 3); return end
		local nearest, nd = nil, math.huge
		for _, item in ipairs(cachedItems) do
			local pos
			pcall(function()
				if item:IsDescendantOf(Workspace) then
					pos = (item:IsA("Model") and item:GetPivot().Position) or item.Position
				end
			end)
			if pos then
				local d = (pos - hrp.Position).Magnitude
				if d < nd then nd = d; nearest = item end
			end
		end
		local pos
		if nearest then pcall(function() pos = (nearest:IsA("Model") and nearest:GetPivot().Position) or nearest.Position end) end
		if hrp and pos then
			hrp.CFrame = CFrame.new(pos)
			notify("Collect", "Moved to item", 3)
		else
			notify("Collect", "No item found", 3)
		end
	end,
})

-- Movement.
add(MovementTab, "CreateSection", { Name = "Speed & Collision" })
add(MovementTab, "CreateToggle", {
	Name = "Speed Modifier", CurrentValue = false, Flag = "SpeedEnabled",
	Callback = function(v)
		Config.SpeedEnabled = v
		if not v then releaseSpeed() end
	end,
})
add(MovementTab, "CreateSlider", {
	Name = "Walk Speed", Range = {12, 50}, Increment = 1, Suffix = " sps",
	CurrentValue = Config.WalkSpeed, Flag = "WalkSpeed",
	Callback = function(v) Config.WalkSpeed = v end,
})
add(MovementTab, "CreateToggle", {
	Name = "Noclip", CurrentValue = false, Flag = "Noclip",
	Callback = function(v)
		Config.Noclip = v
		if not v then restoreNoclip() end
	end,
})
add(MovementTab, "CreateToggle", {
	Name = "TP Walk to Generator", CurrentValue = false, Flag = "TpWalk",
	Callback = function(v) Config.TpWalk = v end,
})
add(MovementTab, "CreateSlider", {
	Name = "TP Walk Speed", Range = {10, 60}, Increment = 1, Suffix = " sps",
	CurrentValue = Config.TpWalkSpeed, Flag = "TpWalkSpeed",
	Callback = function(v) Config.TpWalkSpeed = v end,
})
add(MovementTab, "CreateToggle", {
	Name = "Infinite Stamina", CurrentValue = false, Flag = "InfiniteStamina",
	Callback = function(v)
		Config.InfiniteStamina = v
		if v then tryStamina() else releaseStamina() end
	end,
})

-- Defense.
add(DefenseTab, "CreateSection", { Name = "Combat" })
add(DefenseTab, "CreateToggle", {
	Name = "Auto Block (Guest 1337)", CurrentValue = false, Flag = "AutoBlock",
	Callback = function(v)
		Config.AutoBlock = v
		if v then
			blockStats.fired = 0
			blockStats.failed = 0
			blockStats.holds = 0
			lastBlockFire = -math.huge
			lastHoldFire = -math.huge
			pendingBlockAt = 0
			lastSwingSeen = {}
			wasInBlockStance = false
			holdActive = false
			abilityRemote = nil
			abilityPayloadMode = {}
			local hasBtn = getAbilityButton("Block") ~= nil
			local hasRemote = getAbilityRemote() ~= nil
			notify("Auto Block", "On — button: " .. (hasBtn and "found" or "not found")
				.. ", remote: " .. (hasRemote and "found" or "not found")
				.. ". Play Guest 1337. Watch the console for [D Hub] lines.", 6)
		end
	end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Auto Block Range", Range = {5, 30}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.AutoBlockRange, Flag = "AutoBlockRange",
	Callback = function(v) Config.AutoBlockRange = v end,
})
add(DefenseTab, "CreateDropdown", {
	Name = "Block Method", Options = { "Hybrid", "Button", "Remote", "KeyPress" },
	CurrentOption = Config.AutoBlockMode, Flag = "AutoBlockMode",
	Callback = function(v)
		Config.AutoBlockMode = type(v) == "table" and v[1] or v
		abilityRemote = nil
		abilityPayloadMode = {}
		notify("Auto Block", "Method: " .. tostring(Config.AutoBlockMode), 3)
	end,
})
add(DefenseTab, "CreateSlider", {
	-- Only used when "Wait Before Blocking (old behaviour)" is switched ON. With the
	-- new instant reaction there is no wait to shorten, so use "Fire Even Earlier By".
	Name = "Block Lead Time (old delay mode only)", Range = {0, 0.4}, Increment = 0.01, Suffix = "s",
	CurrentValue = Config.AutoBlockPing, Flag = "AutoBlockPing",
	Callback = function(v) Config.AutoBlockPing = v end,
})
add(DefenseTab, "CreateSection", { Name = "Auto Block Timing" })
add(DefenseTab, "CreateParagraph", {
	Title = "Why it used to be late",
	Content = "Auto Block used to wait 0.1-0.5s after spotting a swing before blocking, which is longer than a Forsaken swing takes to land. It now blocks the instant it sees a swing, and can also raise the block BEFORE the swing when a killer is on top of you.",
})
add(DefenseTab, "CreateToggle", {
	Name = "Block Early (pre-emptive hold)", CurrentValue = true, Flag = "AutoBlockHold",
	Callback = function(v) Config.AutoBlockHold = v end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Pre-emptive Range", Range = {5, 25}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.AutoBlockHoldRange, Flag = "AutoBlockHoldRange",
	Callback = function(v) Config.AutoBlockHoldRange = v end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Pre-emptive Refresh", Range = {0.05, 1}, Increment = 0.05, Suffix = "s",
	CurrentValue = Config.AutoBlockHoldRefresh, Flag = "AutoBlockHoldRefresh",
	Callback = function(v) Config.AutoBlockHoldRefresh = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "React Before Physics Step", CurrentValue = true, Flag = "AutoBlockOnStepped",
	Callback = function(v) Config.AutoBlockOnStepped = v end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Fire Even Earlier By", Range = {0, 150}, Increment = 5, Suffix = " ms",
	CurrentValue = Config.AutoBlockLeadMs, Flag = "AutoBlockLeadMs",
	Callback = function(v) Config.AutoBlockLeadMs = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Wait Before Blocking (old behaviour)", CurrentValue = false, Flag = "AutoBlockUseSwingDelay",
	Callback = function(v) Config.AutoBlockUseSwingDelay = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Strict Cooldown Check", CurrentValue = false, Flag = "AutoBlockStrictReady",
	Callback = function(v) Config.AutoBlockStrictReady = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Only Block When Killer Faces You", CurrentValue = false, Flag = "AutoBlockFacing",
	Callback = function(v) Config.AutoBlockFacing = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Predictive Block (unknown swings)", CurrentValue = true, Flag = "AutoBlockPredictive",
	Callback = function(v) Config.AutoBlockPredictive = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Auto Parry (punch after block)", CurrentValue = false, Flag = "AutoBlockPunch",
	Callback = function(v) Config.AutoBlockPunch = v end,
})
blockStatusParagraph = add(DefenseTab, "CreateParagraph", {
	Title = "Auto Block status",
	Content = "Off. Turn it on while playing Guest 1337.",
})
add(DefenseTab, "CreateButton", {
	Name = "Test Block Now",
	Callback = function()
		if not getAbilityButton("Block") and not getAbilityRemote() then
			notify("Auto Block", "No Block button and no ability remote found (join a round as Guest 1337).", 5)
			return
		end
		local ready = isAbilityReady("Block")
		local ok = useAbility("Block", true)
		notify("Auto Block", ok and ("Block fired (ability ready: " .. tostring(ready) .. ")")
			or "Block call failed — see console", 5)
		print("[D Hub] test block ->", ok, "ready:", ready, "remote:", abilityPayloadMode.Block, "btn:", getAbilityButton("Block"))
	end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Anti Knockback", CurrentValue = false, Flag = "AntiKnockback",
	Callback = function(v) Config.AntiKnockback = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Hitbox Expander", CurrentValue = false, Flag = "HitboxExpander",
	Callback = function(v)
		Config.HitboxExpander = v
		if not v then restoreHitbox() end
	end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Hitbox Size", Range = {2, 15}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.HitboxSize, Flag = "HitboxSize",
	Callback = function(v) Config.HitboxSize = v end,
})
add(DefenseTab, "CreateToggle", {
	Name = "Kill Aura (Killer)", CurrentValue = false, Flag = "KillAura",
	Callback = function(v) Config.KillAura = v end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Kill Aura Range", Range = {5, 40}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.KillAuraRange, Flag = "KillAuraRange",
	Callback = function(v) Config.KillAuraRange = v end,
})

-- Misc.
add(MiscTab, "CreateSection", { Name = "Quality of Life" })
add(MiscTab, "CreateSlider", {
	Name = "Field of View", Range = {50, 120}, Increment = 1, Suffix = " deg",
	CurrentValue = Config.Fov, Flag = "Fov",
	Callback = function(v)
		Config.Fov = v
		pcall(function() local cam = getCamera(); if cam then cam.FieldOfView = v end end)
	end,
})
add(MiscTab, "CreateToggle", {
	Name = "Skip Cutscene", CurrentValue = false, Flag = "SkipCutscene",
	Callback = function(v) Config.SkipCutscene = v end,
})
add(MiscTab, "CreateToggle", {
	Name = "Auto Lobby (after round)", CurrentValue = false, Flag = "AutoLobby",
	Callback = function(v) Config.AutoLobby = v end,
})
add(MiscTab, "CreateButton", {
	Name = "Clear ESP",
	Callback = function()
		for p in pairs(espPlayers) do removePlayerEsp(p) end
		for obj, v in pairs(espGenerators) do
			pcall(function() if v.hl then v.hl:Destroy() end if v.bb then v.bb:Destroy() end end)
		end
		for k in pairs(espGenerators) do espGenerators[k] = nil end
		for obj, v in pairs(espItems) do
			pcall(function() if v.hl then v.hl:Destroy() end if v.bb then v.bb:Destroy() end end)
		end
		for k in pairs(espItems) do espItems[k] = nil end
		notify("ESP", "Cleared all highlights", 3)
	end,
})
add(MiscTab, "CreateParagraph", {
	Title = "D Hub | Forsaken",
	Content = "Rayfield hub. ESP + stamina are low-risk; automation, noclip, teleport and kill-aura are obvious. Use an alt + private server.",
})
add(MiscTab, "CreateButton", {
	Name = "Unload Script",
		Callback = function()
			notify("Unload", "Forsaken script stopped", 4)
			if getgenv().ForsakenDHub then getgenv().ForsakenDHub.stop() end
		end,
})

-- ============================================================
-- Player setup + lifecycle
-- ============================================================
for _, p in ipairs(Players:GetPlayers()) do setupPlayer(p) end
connections.playerAdded = Players.PlayerAdded:Connect(setupPlayer)
connections.localChar = LocalPlayer.CharacterAdded:Connect(loadSprintModule)

scanWorld()
rebuildRemoteIndex()
loadSprintModule()
-- Start listening for the generator board immediately: the hub can then solve a
-- puzzle the player opened themselves, not just ones it opened.
task.spawn(function()
	task.wait(1)
	hookFlowInput()
end)

local stopped = false
getgenv().ForsakenDHub = {
	Config = Config,
	-- Print how Auto Block is wired in this server. Run in the executor console:
	--   getgenv().ForsakenDHub.diag()
	diag = function()
		local btn = getAbilityButton("Block")
		local remote = getAbilityRemote()
		local lines = {
			"--- D Hub diagnostics ---",
			"character: " .. tostring(LocalPlayer.Character and LocalPlayer.Character.Name),
			"Block button: " .. (btn and fullName(btn) or "NOT FOUND"),
			"Block ready: " .. tostring(isAbilityReady("Block")),
			"ability remote: " .. (remote and fullName(remote) or "NOT FOUND"),
			"payload mode: " .. tostring(abilityPayloadMode.Block or "untried"),
			"buffer lib available: " .. tostring(HAS_BUFFER),
			"repair remote: " .. (getRepairRemote() and fullName(getRepairRemote()) or "NOT FOUND"),
			"FlowBoard module: " .. (getMinigameModule("FlowBoard") and "loaded" or "NOT FOUND"),
			"FlowInput hook installed: " .. tostring(flowHooked) .. " | hookfunction available: " .. tostring(type(hookfunction) == "function"),
			"minigame hooks -> blob:" .. tostring(sessionHooksDone.blob == true)
				.. " gear:" .. tostring(sessionHooksDone.gear == true)
				.. " lock:" .. tostring(sessionHooksDone.lock == true)
				.. " anti-miss:" .. tostring(lockAntiMissInstalled),
			"minigame modules -> FlowBoard:" .. tostring(getMinigameModule("FlowBoard") ~= nil)
				.. " ConnectBoard:" .. tostring(getMinigameModule("ConnectBoard") ~= nil)
				.. " LockBoard:" .. tostring(getMinigameModule("LockBoard") ~= nil)
				.. " LockClient:" .. tostring(getMinigameModule("LockClientMinigame") ~= nil),
			"puzzle detected: " .. tostring(detectOpenPuzzleType(genState.current) or "none")
				.. " | generator type: " .. tostring(genState.current and generatorPuzzleType(genState.current) or "n/a"),
			"solved so far -> wires:" .. tostring(genState.solved.flow) .. " blobs:" .. tostring(genState.solved.blob)
				.. " gears:" .. tostring(genState.solved.gear) .. " locks:" .. tostring(genState.solved.lock),
			"live board captured: " .. tostring(capturedBoard ~= nil) .. (capturedBoard and (" size=" .. tostring(capturedBoard.Size)) or ""),
			"PuzzleUI open: " .. tostring(puzzleGuiOpen()),
			"generators in round: " .. tostring(#listGenerators()) .. " | layers solved: " .. tostring(genState.layersSolved),
			"step delay: " .. tostring(Config.GenStepDelay) .. "s | last generator error: " .. tostring(genState.lastError),
			"sprint module: " .. (sprintModule and "loaded" or "not loaded"),
			"Auto Block fired: " .. tostring(blockStats.fired) .. " (last: " .. tostring(blockStats.lastReason) .. ")",
			"Auto Block timing -> react on: " .. (Config.AutoBlockOnStepped and "Stepped/PreRender (before physics)" or "Heartbeat (after physics)")
				.. " | swing delay: " .. (Config.AutoBlockUseSwingDelay and "ON" or "OFF (instant)")
				.. " | pre-emptive hold: " .. (Config.AutoBlockHold and ("ON @" .. tostring(Config.AutoBlockHoldRange) .. " studs") or "OFF")
				.. " | lead: " .. tostring(Config.AutoBlockLeadMs) .. "ms",
			"Auto Block stats -> blocks: " .. tostring(blockStats.fired)
				.. " | pre-emptive raises: " .. tostring(blockStats.holds or 0)
				.. " | failed attempts: " .. tostring(blockStats.failed or 0)
				.. (blockStats.lastAt and (" | last at " .. string.format("%.2f", blockStats.lastAt)) or ""),
		}
		local killer, dist = getNearestKiller()
		table.insert(lines, "nearest killer: " .. (killer and (killer.Name .. " @ " .. math.floor(dist) .. " studs") or "none"))
		for _, l in ipairs(lines) do print("[D Hub] " .. l) end
		return lines
	end,
	-- Generator helpers, callable from the executor console:
	gen = {
		-- getgenv().ForsakenDHub.gen.open()  -> open the nearest generator
		open = function()
			local entry = nearestGeneratorEntry(true)
			if not entry then print("[D Hub] no unfinished generator found"); return false end
			resetMinigameModules()
			flowHooked = false
			return workGenerator(entry.obj)
		end,
		-- getgenv().ForsakenDHub.gen.solve(0.05) -> solve the open puzzle at 0.05s per cell
		solve = function(secondsPerStep)
			if secondsPerStep then Config.GenStepDelay = math.max(0.01, tonumber(secondsPerStep) or 0.08) end
			if not puzzleGuiOpen() then print("[D Hub] no puzzle open — repair a generator first"); return false end
			return solveOpenPuzzle()
		end,
		-- getgenv().ForsakenDHub.gen.speed(0.2) -> set seconds per step
		speed = function(secondsPerStep)
			Config.GenStepDelay = math.max(0.01, tonumber(secondsPerStep) or 0.08)
			print("[D Hub] generator step delay = " .. Config.GenStepDelay .. "s")
			return Config.GenStepDelay
		end,
		list = function()
			for _, e in ipairs(listGenerators()) do
				print(string.format("[D Hub] generator %s | %.0f%% | %.0f studs%s", fullName(e.obj), e.progress, e.dist, e.fake and " FAKE" or ""))
			end
			return listGenerators()
		end,
		-- getgenv().ForsakenDHub.gen.solveAny()  -> solve whatever puzzle is on screen
		solveAny = function()
			hookFlowInput()
			hookAllMinigames()
			return solveAnyOpenPuzzle(genState.current)
		end,
		-- getgenv().ForsakenDHub.gen.gears()     -> go and collect gears from the map
		gears = function(count) return collectGears(count or 5) end,
		-- getgenv().ForsakenDHub.gen.puzzleType() -> which minigame is open right now
		puzzleType = function() return detectOpenPuzzleType(genState.current) end,
		-- getgenv().ForsakenDHub.gen.minigames()  -> which minigames this round is using
		minigames = function()
			local out = {}
			for _, g in ipairs(listGenerators()) do
				local kind = generatorPuzzleType(g.obj) or "unknown"
				out[kind] = (out[kind] or 0) + 1
			end
			for k, v in pairs(out) do print("[D Hub] " .. (PUZZLE_LABEL[k] or k) .. " x" .. v) end
			return out
		end,
		state = function() return genState end,
	},
	-- Fire one block manually (same code path the auto-blocker uses).
	block = function()
		local ok = useAbility("Block", true)
		print("[D Hub] manual block ->", ok, "ready:", isAbilityReady("Block"))
		return ok
	end,
	stop = function()
		if stopped then return end -- safe to call twice
		stopped = true
		Config.AutoBlock = false
		Config.GenAutoOpen = false
		Config.GenAutoFarm = false
		Config.GenAutoSolve = false
		genState.active = false
		pcall(function() if Window and Window.Destroy then Window:Destroy() end end)
		for _, c in pairs(connections) do
			pcall(function() if c and c.Disconnect then c:Disconnect() end end)
		end
		for k in pairs(connections) do connections[k] = nil end
		for p in pairs(espPlayers) do removePlayerEsp(p) end
		for obj, v in pairs(espGenerators) do
			pcall(function() if v.hl then v.hl:Destroy() end if v.bb then v.bb:Destroy() end end)
		end
		for k in pairs(espGenerators) do espGenerators[k] = nil end
		for obj, v in pairs(espItems) do
			pcall(function() if v.hl then v.hl:Destroy() end if v.bb then v.bb:Destroy() end end)
		end
		for k in pairs(espItems) do espItems[k] = nil end
		restoreHitbox()
		pcall(function()
			releaseStamina()
			releaseSpeed()
			restoreNoclip()
			local cam = getCamera()
			if cam then cam.FieldOfView = origFov end
		end)
		-- Keep a harmless stub so a second stop() call (or a stray toggle from a
		-- destroyed UI) can't throw "attempt to index nil".
		getgenv().ForsakenDHub = {
			stopped = true,
			Config = Config,
			stop = function() end,
			diag = function() print("[D Hub] script is unloaded — re-execute it.") end,
		}
		print("[D Hub] unloaded.")
	end,
}

notify("D Hub | Forsaken", "Loaded. Toggle features in the tabs.", 5)
print("[D Hub] Forsaken loaded. API: getgenv().ForsakenDHub")
