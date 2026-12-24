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
	AutoBlockRange = 18,   -- reference detection range for working auto-block scripts
	AutoBlockPing = 0.05,  -- extra lead time before the hit lands (0 - 0.4s)
	AutoBlockFacing = false, -- optional: only block when the killer faces you (OFF by default —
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
		print("[D Hub] Ability remote -> " .. found:GetFullName())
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

-- The game's own ability button (MainUI.AbilityContainer).
local function getAbilityButton(name)
	local found
	pcall(function()
		local pg = LocalPlayer:FindFirstChild("PlayerGui")
		local main = pg and pg:FindFirstChild("MainUI")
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

local function killerIsSwinging(char)
	local swingId
	pcall(function()
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local animator = hum and (hum:FindFirstChildOfClass("Animator") or hum:FindFirstChild("Animator"))
		if not animator then return end
		for _, track in ipairs(animator:GetPlayingAnimationTracks()) do
			local id = animIdOf(track)
			if id and BLOCK_TRIGGER_ANIMS[id] then swingId = id; return end
		end
	end)
	return swingId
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
	char:WaitForChild("Humanoid", 5)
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
		local target = gen:GetPivot().Position
		local dir = Vector3.new(target.X - hrp.Position.X, 0, target.Z - hrp.Position.Z)
		local dist = dir.Magnitude
		if dist > 5 and dist < 400 then
			local step = math.min(Config.TpWalkSpeed * 0.1, dist - 4)
			if step > 0 then hrp.CFrame = hrp.CFrame + (dir.Unit * step) end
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
		print("[D Hub] Repair remote -> " .. repairRemote:GetFullName())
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
local lastBlockFire = 0
local blockStats = { fired = 0, lastReason = "-", lastKiller = "-" }
local lastPunchFire = 0
local killerPresence = {} -- player -> { t = time entered range, lastAuto = time }
local pendingBlockAt = 0   -- a delayed block has been scheduled for this time
local lastSwingSeen = {}  -- player -> { id = anim/sound id, at = tick() }

local function localBlockingAnimPlaying()
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then return false end
	local found = false
	pcall(function()
		for _, track in ipairs(hum:GetPlayingAnimationTracks()) do
			local id = animIdOf(track)
			-- 72722244508749 / 96959123077498 are Guest 1337's block-stance anims.
			if id == "72722244508749" or id == "96959123077498" then found = true; return end
		end
	end)
	return found
end

-- Fire the block once, through every mechanism we have, in the configured mode.
local function doAutoBlock(killerName, reason)
	local now = tick()
	if now - lastBlockFire < 0.55 then return end
	if isAbilityReady("Block") == false then return end -- genuinely on cooldown
	-- Already in the block stance? Firing again cancels/extends it badly in
	-- Forsaken — the block just gets eaten. Wait for the stance to finish.
	if localBlockingAnimPlaying() then return end
	lastBlockFire = now
	blockStats.fired = blockStats.fired + 1
	blockStats.lastReason = reason
	blockStats.lastKiller = killerName or "-"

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
	if not ok then
		-- Nothing worked: don't burn the cooldown window, and say why once in a while.
		if blockStats.fired <= 3 then
			notify("Auto Block", "Couldn't trigger Block — are you playing Guest 1337?", 5)
		end
	end

	-- Optional parry: Guest 1337 can punch immediately after a block lands.
	if Config.AutoBlockPunch and now - lastPunchFire > 1.2 then
		lastPunchFire = now
		task.delay(0.12, function()
			pcall(function() useAbility("Punch", true) end)
		end)
	end
end

local function blockDelayFor(killerChar)
	local base = BLOCK_ANIM_DELAYS[(tostring(killerChar and killerChar.Name or "")):lower()] or 0.18
	local extra = tonumber(Config.AutoBlockPing) or 0.05
	return math.max(0, base - extra)
end

connections.autoblock = RunService.Heartbeat:Connect(function()
	if not Config.AutoBlock then return end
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
					-- 1) definite swing: known attack animation
					local swingId = killerIsSwinging(char)
					-- 2) definite swing: known swing sound near us
					local swingSound = false
					if not swingId then
						swingSound = nearbyKillerSwingSound(char, range + 6)
						if not swingSound and tick() - lastBlockFire > 0.5 then
							swingSound = nearbyKillerSwingSound(Workspace, range + 4)
						end
					end
					if (swingId or swingSound) and facingOk then
						local now = tick()
						local tag = swingId or "sound"
						local prev = lastSwingSeen[p]
						-- A single swing stays "playing" for ~0.4s (the whole anim) and the
						-- sound plays for ~1s, so only schedule ONE block per swing.
						local sameSwing = prev and prev.id == tag and (now - prev.at) < 0.5
						if not sameSwing and now - lastBlockFire > 0.3 and now >= pendingBlockAt then
							lastSwingSeen[p] = { id = tag, at = now }
							local reason = swingId and ("attack anim " .. tostring(swingId)) or "swing sound"
							local delay = blockDelayFor(char)
							if delay <= 0.01 then
								doAutoBlock(p.Name, reason)
							else
								pendingBlockAt = now + delay
								task.delay(delay, function()
									pendingBlockAt = 0
									if Config.AutoBlock then doAutoBlock(p.Name, reason) end
								end)
							end
						end
					elseif Config.AutoBlockPredictive and facingOk and dist <= 11 then
						-- 3) fallback: killer glued to us and facing us => melee cadence
						local st = killerPresence[p]
						local now = tick()
						if not st then
							st = { t = now, lastAuto = now - 0.6 }
							killerPresence[p] = st
						end
						if now - st.t > 0.25 and now - st.lastAuto > 0.95 then
							st.lastAuto = now
							doAutoBlock(p.Name, "predictive (in melee range, facing)")
						end
					else
						killerPresence[p] = nil
					end
				end
			end
		end
	end
	for p in pairs(killerPresence) do
		if not seen[p] then killerPresence[p] = nil end
	end
	for p, st in pairs(lastSwingSeen) do
		if tick() - st.at > 2 then lastSwingSeen[p] = nil end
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
			.. " | last: " .. tostring(blockStats.lastReason)
			.. " (" .. tostring(blockStats.lastKiller) .. ")"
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
	Name = "Auto Block (Guest 1337)", CurrentValue = false, Flag = "AutoBlock",
	Callback = function(v)
		Config.AutoBlock = v
		if v then
			blockStats.fired = 0
			lastBlockFire = 0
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
	Name = "Block Lead Time", Range = {0, 0.4}, Increment = 0.01, Suffix = "s",
	CurrentValue = Config.AutoBlockPing, Flag = "AutoBlockPing",
	Callback = function(v) Config.AutoBlockPing = v end,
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
			"Block button: " .. (btn and btn:GetFullName() or "NOT FOUND"),
			"Block ready: " .. tostring(isAbilityReady("Block")),
			"ability remote: " .. (remote and remote:GetFullName() or "NOT FOUND"),
			"payload mode: " .. tostring(abilityPayloadMode.Block or "untried"),
			"buffer lib available: " .. tostring(HAS_BUFFER),
			"repair remote: " .. tostring((getRepairRemote() and getRepairRemote():GetFullName()) or "NOT FOUND"),
			"sprint module: " .. (sprintModule and "loaded" or "not loaded"),
			"Auto Block fired: " .. tostring(blockStats.fired) .. " (last: " .. tostring(blockStats.lastReason) .. ")",
		}
		local killer, dist = getNearestKiller()
		table.insert(lines, "nearest killer: " .. (killer and (killer.Name .. " @ " .. math.floor(dist) .. " studs") or "none"))
		for _, l in ipairs(lines) do print("[D Hub] " .. l) end
		return lines
	end,
	-- Fire one block manually (same code path the auto-blocker uses).
	block = function()
		local ok = useAbility("Block", true)
		print("[D Hub] manual block ->", ok, "ready:", isAbilityReady("Block"))
		return ok
	end,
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
			local cam = getCamera()
			if cam then cam.FieldOfView = origFov end
		end)
		getgenv().ForsakenDHub = nil
	end,
}

notify("D Hub | Forsaken", "Loaded. Toggle features in the tabs.", 5)
print("[D Hub] Forsaken loaded. API: getgenv().ForsakenDHub")
