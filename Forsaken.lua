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

	AutoSolve = false,
	SolveRange = 9,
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
	AutoBlockRange = 14,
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
	if obj:IsA("BasePart") then return obj end
	if obj:IsA("Model") then
		if obj.PrimaryPart then return obj.PrimaryPart end
		return obj:FindFirstChildWhichIsA("BasePart")
	end
	return nil
end

-- Remote lookup: build a name->RemoteEvent index once (cheap) and query it,
-- instead of walking all of ReplicatedStorage on every call. The index is
-- rebuilt on each 15s cache flush (espUpdate) and at startup.
local remoteCache = {}
local remoteIndex = {}
local function rebuildRemoteIndex()
	remoteIndex = {}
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
	local subL = sub:lower()
	local found
	for _, entry in ipairs(remoteIndex) do
		if entry.name:find(subL, 1, true) then
			found = entry.remote
			break
		end
	end
	remoteCache[sub] = found
	return found
end
-- Like getRemote, but prints the resolved remote once for diagnostics.
local loggedRemotes = {}
local function findRemoteLog(sub)
	local r = getRemote(sub)
	if r and not loggedRemotes[sub] then
		loggedRemotes[sub] = true
		print("[D Hub] Remote resolved:", sub, "->", r:GetFullName())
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
		if v then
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
		if obj:IsA("Model") and obj.Name:lower():find("generator", 1, true) then
			gens[obj] = true
		elseif (obj:IsA("Model") or obj:IsA("BasePart")) and ITEM_NAMES[obj.Name:lower()] then
			items[obj] = true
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
	pcall(function() if sprintModule then sprintModule.StaminaLossDisabled = false end end)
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
		local pg = LocalPlayer:FindFirstChild("PlayerGui")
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
	for part in pairs(noclipOrig) do
		pcall(function() part.CanCollide = true end)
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

connections.tpwalk = RunService.Heartbeat:Connect(function()
	if not Config.TpWalk then return end
	local hrp = getHRP()
	local gen = nearestGenerator()
	if hrp and gen then
		local target = gen:GetPivot().Position
		local dir = Vector3.new(target.X - hrp.Position.X, 0, target.Z - hrp.Position.Z)
		local dist = dir.Magnitude
		if dist > 4 then
			hrp.CFrame = hrp.CFrame + (dir.Unit * math.min(Config.TpWalkSpeed * 0.1, dist))
		end
	end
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
local function getRepairRemote()
	-- Specific names only: a bare "Generator" substring could match an
	-- unrelated remote and firing it with a generator would be wrong/no-op.
	return findRemoteLog("RepairGenerator") or findRemoteLog("RepairGen")
		or findRemoteLog("CompleteGenerator") or findRemoteLog("SolveGenerator")
		or findRemoteLog("Repair")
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
	local ok = pcall(function() remote:FireServer(target) end)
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
		if item:IsDescendantOf(Workspace) then
			local pos = (item:IsA("Model") and item:GetPivot().Position) or item.Position
			local d = (pos - hrp.Position).Magnitude
			if d < nd then nd = d; nearest = item end
		end
	end
	if nearest then
		local pos = (nearest:IsA("Model") and nearest:GetPivot().Position) or nearest.Position
		if nd > 4 then
			local dir = Vector3.new(pos.X - hrp.Position.X, 0, pos.Z - hrp.Position.Z)
			hrp.CFrame = hrp.CFrame + (dir.Unit * math.min(Config.TpWalkSpeed * 0.1, nd))
		else
			hrp.CFrame = CFrame.new(pos)
		end
	end
end)

local lastBlockFire = 0
connections.autoblock = RunService.Heartbeat:Connect(function()
	if not Config.AutoBlock then return end
	local killer, dist = getNearestKiller()
	if killer and dist <= Config.AutoBlockRange and tick() - lastBlockFire > 0.4 then
		lastBlockFire = tick()
		pcall(function()
			local block = findRemoteLog("Block")
			if block then block:FireServer() end
		end)
	end
end)

connections.antikb = RunService.Stepped:Connect(function()
	if not Config.AntiKnockback then return end
	local hrp = getHRP()
	if hrp then
		local v = hrp.Velocity
		if (v.X * v.X + v.Z * v.Z) > 3600 then
			pcall(function() hrp.Velocity = Vector3.new(0, v.Y, 0) end)
		end
	end
end)

connections.hitbox = RunService.Heartbeat:Connect(function()
	if not Config.HitboxExpander then return end
	applyHitbox()
end)

local lastAuraFire = 0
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
				pcall(function()
					local atk = findRemoteLog("Attack") or findRemoteLog("Slash") or findRemoteLog("M1")
					if atk then atk:FireServer(p) end
				end)
				break
			end
		end
	end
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
	for _, _m in ipairs({ "CreateSection", "CreateToggle", "CreateSlider", "CreateButton", "CreateColorPicker", "CreateParagraph" }) do
		_stubTab[_m] = function() end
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
add(AutomationTab, "CreateSection", { Name = "Objectives" })
add(AutomationTab, "CreateToggle", {
	Name = "Auto Solve Generator", CurrentValue = false, Flag = "AutoSolve",
	Callback = function(v)
		Config.AutoSolve = v
		if v then
			lastSolveFire = 0
			solveFailures = 0
			notify("Auto Solve", "Walk up to a generator — it auto-solves (no teleport).", 5)
		end
	end,
})
add(AutomationTab, "CreateSlider", {
	Name = "Solve Range", Range = {4, 20}, Increment = 1, Suffix = " studs",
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
			if item:IsDescendantOf(Workspace) then
				local pos = (item:IsA("Model") and item:GetPivot().Position) or item.Position
				local d = (pos - hrp.Position).Magnitude
				if d < nd then nd = d; nearest = item end
			end
		end
		if hrp and nearest then
			local pos = (nearest:IsA("Model") and nearest:GetPivot().Position) or nearest.Position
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
	Name = "Auto Block", CurrentValue = false, Flag = "AutoBlock",
	Callback = function(v) Config.AutoBlock = v end,
})
add(DefenseTab, "CreateSlider", {
	Name = "Auto Block Range", Range = {5, 30}, Increment = 1, Suffix = " studs",
	CurrentValue = Config.AutoBlockRange, Flag = "AutoBlockRange",
	Callback = function(v) Config.AutoBlockRange = v end,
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
		pcall(function() Camera.FieldOfView = v end)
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

getgenv().ForsakenDHub = {
	Config = Config,
	stop = function()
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
			Camera.FieldOfView = origFov
		end)
		getgenv().ForsakenDHub = nil
	end,
}

notify("D Hub | Forsaken", "Loaded. Toggle features in the tabs.", 5)
print("[D Hub] Forsaken loaded. API: getgenv().ForsakenDHub")
