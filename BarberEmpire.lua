-- Barber Empire (PlaceId 129516203408961) - https://www.roblox.com/games/129516203408961/Barber-Empire
-- Tycoon barber shop: cut hair strand by strand, match style/dye/design, 5-star tips,
-- followers + ClipTok, hire barbers/sweepers, build shop, skill tree, tool tiers.
-- Check for table that is shared between executions.
if not shared then
	return warn("No shared, no script.")
end

-- Initialize Luraph globals if they do not exist.
loadstring("getfenv().LPH_NO_VIRTUALIZE = function(...) return ... end")()

getfenv().PP_SCRAMBLE_NUM = function(...) return ... end
getfenv().PP_SCRAMBLE_STR = function(...) return ... end
getfenv().PP_SCRAMBLE_RE_NUM = function(...) return ... end

local BarberEmpire = {
	enabled = true,
	autoCall = false,
	autoCut = false,
	autoCutMode = "Perfect",
	cutDelay = 0.2,
	autoTeleportToCustomer = true,
	mouseDrag = true,
	exactStyle = true,
	applyHairDye = true,
	carveDesign = true,
	finishingProduct = "Auto",
	autoServe = false,
	autoSweep = false,
	autoRestock = false,
	autoCollect = false,
	autoPostVideo = false,
	autoUpgradeChair = false,
	autoUpgradeStations = false,
	autoBuildShop = false,
	autoSkillTree = false,
	autoToolTiers = false,
	autoHireBarbers = false,
	autoHireSweepers = false,
	autoClaimRewards = false,
	reserveCash = 0,
	antiAfk = true,
	infiniteJump = false,
	noclip = false,
	walkSpeed = 16
}

-- Constants.
local BARBER_EMPIRE_PLACE_ID = 129516203408961
local LOOP_INTERVAL = 0.2
local SLOW_LOOP_INTERVAL = 2.0
local RAYFIELD_URL = "https://sirius.menu/rayfield"
local CUT_KEYWORDS = { "cut", "trim", "shave", "clip", "clippers", "trimmer", "scissors", "razor", "sponge", "strand", "hair" }
local CALL_KEYWORDS = { "call", "greet", "seat", "assign", "chair", "customer" }
local STYLE_KEYWORDS = { "style", "pattern", "design", "carve", "dye", "color", "colour", "finish", "finishing", "product", "complete", "done" }
local SERVE_KEYWORDS = { "serve", "seat", "chair", "clean", "sweep", "restock", "refill", "customer", "broom", "floor" }
local COLLECT_KEYWORDS = { "cash", "tip", "tipjar", "money", "coin", "drop", "welcome", "safe", "collect" }
local VIDEO_KEYWORDS = { "video", "cliptok", "post", "upload", "record", "followers" }
local UPGRADE_KEYWORDS = { "upgrade", "buy", "hire", "build", "tool", "chair", "station", "skill", "tier", "equip", "decoration", "paint" }
local REWARD_KEYWORDS = { "claim", "reward", "daily", "quest", "playtime", "gift", "index", "safe" }
local SWEEP_KEYWORDS = { "sweep", "broom", "clean", "floor" }
local RESTOCK_KEYWORDS = { "restock", "refill", "supply", "stock", "product" }
local HIRE_KEYWORDS = { "hire", "barber", "sweeper", "staff", "recruit" }
local BUILD_KEYWORDS = { "build", "shop", "decoration", "paint", "piece", "section" }
local SKILL_KEYWORDS = { "skill", "tree", "node", "unlock" }
local TOOL_KEYWORDS = { "tool", "tier", "equip", "buy", "clippers", "trimmer", "scissors", "razor" }
local TOOL_PRIORITY = { "clippers", "trimmer", "scissors", "razor", "sponge" }
local CUSTOMER_KEYWORDS = { "customer", "npc", "client", "visitor", "person" }

-- Services.
local playersService = game:GetService("Players")
local replicatedStorage = game:GetService("ReplicatedStorage")
local runService = game:GetService("RunService")
local userInputService = game:GetService("UserInputService")
local virtualUser = game:GetService("VirtualUser")
local workspaceService = game:GetService("Workspace")

-- State.
local localPlayer = playersService.LocalPlayer
local heartbeatConnection = nil
local jumpConnection = nil
local noclipConnection = nil
local idledConnection = nil
local rayfieldWindow = nil

---Check if a string matches any keyword in a list.
---@param text string
---@param keywords table
---@return boolean
local function matchesKeyword(text, keywords)
	local lowerText = text:lower()
	for _, keyword in ipairs(keywords) do
		if lowerText:find(keyword, 1, true) then
			return true
		end
	end
	return false
end

---Fire RemoteEvents in ReplicatedStorage matching any keyword.
---@param keywords table
local function fireMatchingRemotes(keywords)
	for _, descendant in ipairs(replicatedStorage:GetDescendants()) do
		if descendant:IsA("RemoteEvent") and matchesKeyword(descendant.Name, keywords) then
			pcall(function()
				descendant:FireServer()
			end)
		end
	end
end

---Trigger nearby ProximityPrompts matching keywords (or all if keywords is nil).
---@param keywords table?
---@param extraRange number?
local function triggerMatchingPrompts(keywords, extraRange)
	local character = localPlayer.Character
	if not character then return end

	local hrp = character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	local rangeBonus = extraRange or 12

	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("ProximityPrompt") and descendant.Enabled then
			local shouldTrigger = true
			if keywords then
				local promptText = (descendant.ActionText or "") .. " " .. (descendant.ObjectText or "") .. " " .. descendant.Name
				shouldTrigger = matchesKeyword(promptText, keywords)
			end

			if shouldTrigger then
				local parent = descendant.Parent
				if parent and parent:IsA("BasePart") then
					local dist = (parent.Position - hrp.Position).Magnitude
					if dist <= descendant.MaxActivationDistance + rangeBonus then
						fireproximityprompt(descendant)
					end
				end
			end
		end
	end
end

---Get local character parts for interaction checks.
---@return Model?, BasePart?, Humanoid?
local function getLocalParts()
	local character = localPlayer.Character
	if not character then return nil, nil, nil end
	local hrp = character:FindFirstChild("HumanoidRootPart")
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	return character, hrp, humanoid
end

---Find nearest NPC customer with a Head in Workspace.
---@return Model?, BasePart?, number?
local function findNearestCustomer()
	local character, hrp = getLocalParts()
	if not hrp then return nil, nil, nil end

	local bestModel, bestHead, bestDist = nil, nil, math.huge

	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("Model") and descendant ~= character then
			local humanoid = descendant:FindFirstChildOfClass("Humanoid")
			local head = descendant:FindFirstChild("Head")
			if humanoid and head and head:IsA("BasePart") and humanoid.Health > 0 then
				local isPlayer = false
				for _, player in ipairs(playersService:GetPlayers()) do
					if player.Character == descendant then
						isPlayer = true
						break
					end
				end
				if not isPlayer then
					local dist = (head.Position - hrp.Position).Magnitude
					if dist < bestDist then
						bestDist = dist
						bestModel = descendant
						bestHead = head
					end
				end
			end
		end
	end

	return bestModel, bestHead, bestDist
end

---Equip best cutting tool by priority (clippers first).
---@return Tool?
local function equipBestTool()
	local character = localPlayer.Character
	if not character then return nil end

	local equippedTool = character:FindFirstChildOfClass("Tool")
	if equippedTool and matchesKeyword(equippedTool.Name, CUT_KEYWORDS) then
		return equippedTool
	end

	local backpack = localPlayer:FindFirstChildOfClass("Backpack")
	if not backpack then return equippedTool end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then return equippedTool end

	for _, priority in ipairs(TOOL_PRIORITY) do
		for _, item in ipairs(backpack:GetChildren()) do
			if item:IsA("Tool") and item.Name:lower():find(priority, 1, true) then
				humanoid:EquipTool(item)
				return item
			end
		end
	end

	for _, item in ipairs(backpack:GetChildren()) do
		if item:IsA("Tool") and matchesKeyword(item.Name, CUT_KEYWORDS) then
			humanoid:EquipTool(item)
			return item
		end
	end

	return equippedTool
end

---Simulate click-drag on customer Head (game mechanic: drag tool on head).
---@param head BasePart
local function simulateDragOnHead(head)
	if not BarberEmpire.mouseDrag then return end
	if not head then return end

	local camera = workspaceService.CurrentCamera
	if not camera then return end

	local screenPos, onScreen = camera:WorldToViewportPoint(head.Position)
	if not onScreen then return end

	local hasMouse = type(mousemoveabs) == "function" and type(mouse1press) == "function" and type(mouse1release) == "function"
	if not hasMouse then return end

	pcall(function()
		mousemoveabs(screenPos.X, screenPos.Y)
		task.wait(0.02)
		mouse1press()
		task.wait(0.05)
		for i = 1, 5 do
			mousemoveabs(screenPos.X + (i - 3) * 8, screenPos.Y + (i % 2 == 0 and 4 or -4))
			task.wait(0.02)
		end
		mouse1release()
	end)
end

---Try cutting via tool touch + remote args (multiple patterns for unknown API).
---@param customer Model?
---@param head BasePart?
---@param tool Tool?
local function tryCutMethods(customer, head, tool)
	local toolHandle = tool and tool:FindFirstChild("Handle")

	if tool then
		pcall(function()
			tool:Activate()
		end)
	end

	if toolHandle and head then
		pcall(function()
			firetouchinterest(toolHandle, head, 0)
			firetouchinterest(toolHandle, head, 1)
		end)
	end

	if toolHandle and customer then
		for _, descendant in ipairs(customer:GetDescendants()) do
			if descendant:IsA("BasePart") and (matchesKeyword(descendant.Name, CUT_KEYWORDS) or descendant.Name == "Head") then
				pcall(function()
					firetouchinterest(toolHandle, descendant, 0)
					firetouchinterest(toolHandle, descendant, 1)
				end)
			end
		end
	end

	if head then
		for _, descendant in ipairs(head:GetDescendants()) do
			if descendant:IsA("ClickDetector") then
				pcall(function()
					fireclickdetector(descendant)
				end)
			end
		end
	end

	-- Fire cut remotes with plausible args (game needs args, not empty FireServer).
	for _, descendant in ipairs(replicatedStorage:GetDescendants()) do
		if descendant:IsA("RemoteEvent") and matchesKeyword(descendant.Name, CUT_KEYWORDS) then
			pcall(function()
				descendant:FireServer(customer, tool and tool.Name or "Clippers")
			end)
			pcall(function()
				descendant:FireServer(head)
			end)
			pcall(function()
				descendant:FireServer("Cut", customer)
			end)
		end
	end
end

---Attempt to cut hair: find customer, equip tool, teleport close, drag on head, touch + remote fallback.
local function performAutoCut()
	local character, hrp = getLocalParts()
	if not character or not hrp then return end

	local customer, head, dist = findNearestCustomer()

	local tool = equipBestTool()
	if not tool then return end

	-- Teleport near customer so drag/touch actually reaches.
	if BarberEmpire.autoTeleportToCustomer and head and dist and dist > 10 then
		local targetPos = head.Position + Vector3.new(0, 3, 4)
		pcall(function()
			hrp.CFrame = CFrame.new(targetPos)
		end)
		task.wait(0.05)
	end

	simulateDragOnHead(head)
	tryCutMethods(customer, head, tool)

	triggerMatchingPrompts(CUT_KEYWORDS, 14)

	-- ClickDetectors on hair/strand parts near player.
	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("ClickDetector") then
			local parent = descendant.Parent
			if parent and parent:IsA("BasePart") and (parent.Position - hrp.Position).Magnitude <= 20 then
				if matchesKeyword(parent.Name, CUT_KEYWORDS) or (customer and parent:IsDescendantOf(customer)) then
					pcall(function()
						fireclickdetector(descendant)
					end)
				end
			end
		end
	end

	-- Trigger visible cut/finish/confirm buttons in PlayerGui if the cutting UI is open.
	local playerGui = localPlayer:FindFirstChildOfClass("PlayerGui")
	if playerGui then
		for _, descendant in ipairs(playerGui:GetDescendants()) do
			if (descendant:IsA("TextButton") or descendant:IsA("ImageButton")) and descendant.Visible then
				local screenGui = descendant:FindFirstAncestorOfClass("ScreenGui")
				if screenGui and screenGui.Name == "Rayfield" then continue end

				local btnText = descendant.Name .. " " .. (descendant:IsA("TextButton") and descendant.Text or "")
				if matchesKeyword(btnText, CUT_KEYWORDS) then
					pcall(function()
						firesignal(descendant.MouseButton1Click)
						firesignal(descendant.Activated)
					end)
				end
			end
		end
	end
end

---Call/greet next customer and assign them a chair.
local function performAutoCall()
	triggerMatchingPrompts(CALL_KEYWORDS, 12)
	fireMatchingRemotes(CALL_KEYWORDS)
end

---Apply style, dye, carve design, and finishing product steps.
local function performAutoStyle()
	if BarberEmpire.exactStyle then
		fireMatchingRemotes(STYLE_KEYWORDS)
		triggerMatchingPrompts(STYLE_KEYWORDS, 12)
	end
	if BarberEmpire.applyHairDye then
		fireMatchingRemotes({ "dye", "color", "colour" })
	end
	if BarberEmpire.carveDesign then
		fireMatchingRemotes({ "carve", "design", "pattern" })
	end
	if BarberEmpire.finishingProduct ~= "None" then
		fireMatchingRemotes({ "finishing", "product" })
	end
end

---Serve customers, clean stations, and restock supplies.
local function performAutoServe()
	triggerMatchingPrompts(SERVE_KEYWORDS, 12)
	fireMatchingRemotes(SERVE_KEYWORDS)
end

---Sweep floor hair with broom.
local function performAutoSweep()
	triggerMatchingPrompts(SWEEP_KEYWORDS, 12)
	fireMatchingRemotes(SWEEP_KEYWORDS)
end

---Restock selected product when empty.
local function performAutoRestock()
	triggerMatchingPrompts(RESTOCK_KEYWORDS, 12)
	fireMatchingRemotes(RESTOCK_KEYWORDS)
end

---Collect cash, tips, tipjar, drops, and welcome cash.
local function performAutoCollect()
	local character, hrp = getLocalParts()
	if not hrp then return end

	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("BasePart") and matchesKeyword(descendant.Name, COLLECT_KEYWORDS) then
			if descendant:FindFirstChildOfClass("TouchTransmitter") then
				firetouchinterest(hrp, descendant, 0)
				firetouchinterest(hrp, descendant, 1)
			end
		end
	end

	fireMatchingRemotes(COLLECT_KEYWORDS)
end

---Post ClipTok video after perfect cut.
local function performAutoClipTok()
	triggerMatchingPrompts(VIDEO_KEYWORDS, 12)
	fireMatchingRemotes(VIDEO_KEYWORDS)
end

---Upgrade main chair and barber stations.
local function performAutoUpgrade()
	if BarberEmpire.autoUpgradeChair then
		fireMatchingRemotes({ "chair", "upgrade" })
		triggerMatchingPrompts({ "chair", "upgrade" }, 12)
	end
	if BarberEmpire.autoUpgradeStations then
		fireMatchingRemotes({ "station", "upgrade" })
		triggerMatchingPrompts({ "station", "upgrade" }, 12)
	end
end

---Build next shop piece / decoration.
local function performAutoBuild()
	triggerMatchingPrompts(BUILD_KEYWORDS, 12)
	fireMatchingRemotes(BUILD_KEYWORDS)
end

---Unlock affordable skill tree nodes.
local function performAutoSkill()
	fireMatchingRemotes(SKILL_KEYWORDS)
	triggerMatchingPrompts(SKILL_KEYWORDS, 12)
end

---Buy and equip unlocked tool tiers.
local function performAutoToolTiers()
	fireMatchingRemotes(TOOL_KEYWORDS)
	triggerMatchingPrompts(TOOL_KEYWORDS, 12)
end

---Hire barbers and sweepers.
local function performAutoHire()
	if BarberEmpire.autoHireBarbers then
		fireMatchingRemotes({ "hire", "barber", "staff" })
		triggerMatchingPrompts({ "hire", "barber" }, 12)
	end
	if BarberEmpire.autoHireSweepers then
		fireMatchingRemotes({ "hire", "sweeper", "staff" })
		triggerMatchingPrompts({ "hire", "sweeper" }, 12)
	end
end

---Claim ready safe rewards.
local function performAutoClaim()
	fireMatchingRemotes(REWARD_KEYWORDS)
	triggerMatchingPrompts(REWARD_KEYWORDS, 12)
end

---Dump all RemoteEvents/Functions in ReplicatedStorage to output for mapping.
local function dumpRemotes()
	print("[BarberEmpire] Remotes in ReplicatedStorage:")
	for _, descendant in ipairs(replicatedStorage:GetDescendants()) do
		if descendant:IsA("RemoteEvent") or descendant:IsA("RemoteFunction") then
			print(descendant.ClassName .. " | " .. descendant:GetFullName())
		end
	end
end

---Dump all ProximityPrompts in Workspace to output for mapping.
local function dumpPrompts()
	print("[BarberEmpire] Prompts in Workspace:")
	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("ProximityPrompt") then
			local parentName = descendant.Parent and descendant.Parent:GetFullName() or "nil"
			print("Prompt | " .. descendant.Name .. " | Action:" .. (descendant.ActionText or "") .. " | Object:" .. (descendant.ObjectText or "") .. " | Parent:" .. parentName)
		end
	end
end

---Dump PlayerGui buttons to output for mapping.
local function dumpGui()
	local playerGui = localPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then return end
	print("[BarberEmpire] GUI buttons in PlayerGui:")
	for _, descendant in ipairs(playerGui:GetDescendants()) do
		if descendant:IsA("TextButton") or descendant:IsA("ImageButton") then
			local txt = descendant:IsA("TextButton") and descendant.Text or ""
			print(descendant.ClassName .. " | " .. descendant:GetFullName() .. " | Text:" .. txt)
		end
	end
end

---Dump NPC customers in Workspace to output for mapping.
local function dumpCustomers()
	print("[BarberEmpire] Customers in Workspace:")
	for _, descendant in ipairs(workspaceService:GetDescendants()) do
		if descendant:IsA("Model") then
			local humanoid = descendant:FindFirstChildOfClass("Humanoid")
			local head = descendant:FindFirstChild("Head")
			if humanoid and head then
				print("Customer | " .. descendant.Name .. " | " .. descendant:GetFullName() .. " | Health:" .. tostring(humanoid.Health))
			end
		end
	end
end

---Dump tools in Backpack/Character to output for mapping.
local function dumpTools()
	print("[BarberEmpire] Tools:")
	local character = localPlayer.Character
	local backpack = localPlayer:FindFirstChildOfClass("Backpack")
	local function listTools(container, label)
		if not container then return end
		for _, item in ipairs(container:GetChildren()) do
			if item:IsA("Tool") then
				print(label .. " | " .. item.Name .. " | " .. item:GetFullName())
			end
		end
	end
	listTools(character, "Character")
	listTools(backpack, "Backpack")
end

---Apply configured walk speed to the local humanoid.
local function updateMovement()
	local character = localPlayer.Character
	if not character then return end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid and humanoid.WalkSpeed ~= BarberEmpire.walkSpeed then
		humanoid.WalkSpeed = BarberEmpire.walkSpeed
	end
end

---Clean up active connections, UI, and state.
function BarberEmpire.detach()
	BarberEmpire.enabled = false

	if heartbeatConnection then
		heartbeatConnection:Disconnect()
		heartbeatConnection = nil
	end
	if jumpConnection then
		jumpConnection:Disconnect()
		jumpConnection = nil
	end
	if noclipConnection then
		noclipConnection:Disconnect()
		noclipConnection = nil
	end
	if idledConnection then
		idledConnection:Disconnect()
		idledConnection = nil
	end
	if rayfieldWindow then
		pcall(function()
			rayfieldWindow:Destroy()
		end)
		rayfieldWindow = nil
	end
end

---Build and configure the Rayfield user interface.
local function createRayfieldUI()
	local response = request({
		Url = RAYFIELD_URL,
		Method = "GET"
	})
	if not response or not response.Success or not response.Body then
		return error("Failed to fetch Rayfield UI.")
	end

	local rayfield = loadstring(response.Body)()

	rayfieldWindow = rayfield:CreateWindow({
		Name = "Barber Empire",
		LoadingTitle = "Barber Empire",
		LoadingSubtitle = "by Byte | PlaceId 129516203408961",
		ConfigurationSaving = {
			Enabled = false
		}
	})

	local mainTab = rayfieldWindow:CreateTab("Main", 4483362458)

	mainTab:CreateSection("Customer Workflow")

	mainTab:CreateToggle({
		Name = "Auto Call Customer",
		CurrentValue = BarberEmpire.autoCall,
		Flag = "AutoCall",
		Callback = function(value)
			BarberEmpire.autoCall = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Cut",
		CurrentValue = BarberEmpire.autoCut,
		Flag = "AutoCut",
		Callback = function(value)
			BarberEmpire.autoCut = value
		end
	})

	mainTab:CreateDropdown({
		Name = "Auto Cut Mode",
		Options = { "Perfect", "Fast" },
		CurrentOption = { BarberEmpire.autoCutMode },
		MultipleOptions = false,
		Flag = "AutoCutMode",
		Callback = function(option)
			BarberEmpire.autoCutMode = type(option) == "table" and option[1] or option
			BarberEmpire.cutDelay = BarberEmpire.autoCutMode == "Fast" and 0.05 or 0.2
		end
	})

	mainTab:CreateSlider({
		Name = "Cut Delay",
		Range = { 0.05, 1.0 },
		Increment = 0.05,
		Suffix = "s",
		CurrentValue = BarberEmpire.cutDelay,
		Flag = "CutDelay",
		Callback = function(value)
			BarberEmpire.cutDelay = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Teleport to Customer",
		CurrentValue = BarberEmpire.autoTeleportToCustomer,
		Flag = "AutoTeleportToCustomer",
		Callback = function(value)
			BarberEmpire.autoTeleportToCustomer = value
		end
	})

	mainTab:CreateToggle({
		Name = "Mouse Drag Simulation",
		CurrentValue = BarberEmpire.mouseDrag,
		Flag = "MouseDrag",
		Callback = function(value)
			BarberEmpire.mouseDrag = value
		end
	})

	mainTab:CreateSection("Style & Finish")

	mainTab:CreateToggle({
		Name = "Exact Style Match",
		CurrentValue = BarberEmpire.exactStyle,
		Flag = "ExactStyle",
		Callback = function(value)
			BarberEmpire.exactStyle = value
		end
	})

	mainTab:CreateToggle({
		Name = "Apply Hair Dye",
		CurrentValue = BarberEmpire.applyHairDye,
		Flag = "ApplyHairDye",
		Callback = function(value)
			BarberEmpire.applyHairDye = value
		end
	})

	mainTab:CreateToggle({
		Name = "Carve Design",
		CurrentValue = BarberEmpire.carveDesign,
		Flag = "CarveDesign",
		Callback = function(value)
			BarberEmpire.carveDesign = value
		end
	})

	mainTab:CreateDropdown({
		Name = "Finishing Product",
		Options = { "Auto", "None" },
		CurrentOption = { BarberEmpire.finishingProduct },
		MultipleOptions = false,
		Flag = "FinishingProduct",
		Callback = function(option)
			BarberEmpire.finishingProduct = type(option) == "table" and option[1] or option
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Serve & Clean",
		CurrentValue = BarberEmpire.autoServe,
		Flag = "AutoServe",
		Callback = function(value)
			BarberEmpire.autoServe = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Sweep Floor",
		CurrentValue = BarberEmpire.autoSweep,
		Flag = "AutoSweep",
		Callback = function(value)
			BarberEmpire.autoSweep = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Restock",
		CurrentValue = BarberEmpire.autoRestock,
		Flag = "AutoRestock",
		Callback = function(value)
			BarberEmpire.autoRestock = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Collect Tips & Cash",
		CurrentValue = BarberEmpire.autoCollect,
		Flag = "AutoCollect",
		Callback = function(value)
			BarberEmpire.autoCollect = value
		end
	})

	mainTab:CreateToggle({
		Name = "Auto Post Videos (ClipTok)",
		CurrentValue = BarberEmpire.autoPostVideo,
		Flag = "AutoPostVideo",
		Callback = function(value)
			BarberEmpire.autoPostVideo = value
		end
	})

	local shopTab = rayfieldWindow:CreateTab("Shop & Staff", 4483362458)

	shopTab:CreateSection("Upgrades")

	shopTab:CreateToggle({
		Name = "Auto Upgrade Main Chair",
		CurrentValue = BarberEmpire.autoUpgradeChair,
		Flag = "AutoUpgradeChair",
		Callback = function(value)
			BarberEmpire.autoUpgradeChair = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Upgrade Stations",
		CurrentValue = BarberEmpire.autoUpgradeStations,
		Flag = "AutoUpgradeStations",
		Callback = function(value)
			BarberEmpire.autoUpgradeStations = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Build Next Shop Piece",
		CurrentValue = BarberEmpire.autoBuildShop,
		Flag = "AutoBuildShop",
		Callback = function(value)
			BarberEmpire.autoBuildShop = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Unlock Skill Nodes",
		CurrentValue = BarberEmpire.autoSkillTree,
		Flag = "AutoSkillTree",
		Callback = function(value)
			BarberEmpire.autoSkillTree = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Buy Tool Tiers",
		CurrentValue = BarberEmpire.autoToolTiers,
		Flag = "AutoToolTiers",
		Callback = function(value)
			BarberEmpire.autoToolTiers = value
		end
	})

	shopTab:CreateSection("Staff")

	shopTab:CreateToggle({
		Name = "Auto Hire Barbers",
		CurrentValue = BarberEmpire.autoHireBarbers,
		Flag = "AutoHireBarbers",
		Callback = function(value)
			BarberEmpire.autoHireBarbers = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Hire Sweepers",
		CurrentValue = BarberEmpire.autoHireSweepers,
		Flag = "AutoHireSweepers",
		Callback = function(value)
			BarberEmpire.autoHireSweepers = value
		end
	})

	shopTab:CreateToggle({
		Name = "Auto Claim Rewards",
		CurrentValue = BarberEmpire.autoClaimRewards,
		Flag = "AutoClaimRewards",
		Callback = function(value)
			BarberEmpire.autoClaimRewards = value
		end
	})

	shopTab:CreateSlider({
		Name = "Reserve Cash Buffer",
		Range = { 0, 100000 },
		Increment = 100,
		Suffix = "$",
		CurrentValue = BarberEmpire.reserveCash,
		Flag = "ReserveCash",
		Callback = function(value)
			BarberEmpire.reserveCash = value
		end
	})

	local playerTab = rayfieldWindow:CreateTab("Player", 4483362458)

	playerTab:CreateSection("Movement")

	playerTab:CreateSlider({
		Name = "Walk Speed",
		Range = { 16, 120 },
		Increment = 1,
		Suffix = "studs",
		CurrentValue = BarberEmpire.walkSpeed,
		Flag = "WalkSpeed",
		Callback = function(value)
			BarberEmpire.walkSpeed = value
		end
	})

	playerTab:CreateToggle({
		Name = "Infinite Jump",
		CurrentValue = BarberEmpire.infiniteJump,
		Flag = "InfiniteJump",
		Callback = function(value)
			BarberEmpire.infiniteJump = value
		end
	})

	playerTab:CreateToggle({
		Name = "Noclip",
		CurrentValue = BarberEmpire.noclip,
		Flag = "Noclip",
		Callback = function(value)
			BarberEmpire.noclip = value
		end
	})

	playerTab:CreateSection("Misc")

	playerTab:CreateToggle({
		Name = "Anti AFK",
		CurrentValue = BarberEmpire.antiAfk,
		Flag = "AntiAfk",
		Callback = function(value)
			BarberEmpire.antiAfk = value
		end
	})

	playerTab:CreateButton({
		Name = "Unload Script",
		Callback = function()
			BarberEmpire.detach()
		end
	})

	local debugTab = rayfieldWindow:CreateTab("Debug", 4483362458)

	debugTab:CreateSection("Scanner - cek output executor")

	debugTab:CreateButton({
		Name = "Dump Remotes",
		Callback = dumpRemotes
	})

	debugTab:CreateButton({
		Name = "Dump Prompts",
		Callback = dumpPrompts
	})

	debugTab:CreateButton({
		Name = "Dump GUI Buttons",
		Callback = dumpGui
	})

	debugTab:CreateButton({
		Name = "Dump Tools",
		Callback = dumpTools
	})

	debugTab:CreateButton({
		Name = "Dump Customers",
		Callback = dumpCustomers
	})
end

---Initialize the main automation loops, movement helpers, and UI.
local function initializeScript()
	if game.PlaceId ~= BARBER_EMPIRE_PLACE_ID then
		warn("[BarberEmpire] Wrong game. PlaceId " .. tostring(game.PlaceId) .. " != " .. tostring(BARBER_EMPIRE_PLACE_ID))
	end

	createRayfieldUI()

	local lastCutTick = 0
	local lastFastTick = 0
	local lastSlowTick = 0

	heartbeatConnection = runService.Heartbeat:Connect(function()
		if not BarberEmpire.enabled then return end

		updateMovement()

		local now = os.clock()
		if BarberEmpire.autoCut and now - lastCutTick >= BarberEmpire.cutDelay then
			lastCutTick = now
			performAutoCut()
			performAutoStyle()
		end

		if now - lastFastTick >= LOOP_INTERVAL then
			lastFastTick = now

			if BarberEmpire.autoCall then
				performAutoCall()
			end
			if BarberEmpire.autoServe then
				performAutoServe()
			end
			if BarberEmpire.autoSweep then
				performAutoSweep()
			end
			if BarberEmpire.autoRestock then
				performAutoRestock()
			end
			if BarberEmpire.autoCollect then
				performAutoCollect()
			end
		end

		if now - lastSlowTick >= SLOW_LOOP_INTERVAL then
			lastSlowTick = now

			if BarberEmpire.autoPostVideo then
				performAutoClipTok()
			end
			if BarberEmpire.autoUpgradeChair or BarberEmpire.autoUpgradeStations then
				performAutoUpgrade()
			end
			if BarberEmpire.autoBuildShop then
				performAutoBuild()
			end
			if BarberEmpire.autoSkillTree then
				performAutoSkill()
			end
			if BarberEmpire.autoToolTiers then
				performAutoToolTiers()
			end
			if BarberEmpire.autoHireBarbers or BarberEmpire.autoHireSweepers then
				performAutoHire()
			end
			if BarberEmpire.autoClaimRewards then
				performAutoClaim()
			end
		end
	end)

	jumpConnection = userInputService.JumpRequest:Connect(function()
		if not BarberEmpire.enabled or not BarberEmpire.infiniteJump then return end

		local character = localPlayer.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		end
	end)

	noclipConnection = runService.Stepped:Connect(function()
		if not BarberEmpire.enabled then return end

		local character = localPlayer.Character
		if not character then return end

		for _, part in ipairs(character:GetDescendants()) do
			if part:IsA("BasePart") then
				if BarberEmpire.noclip then
					if part.CanCollide then
						part.CanCollide = false
					end
				elseif part.Name == "HumanoidRootPart" or part.Name == "Torso" or part.Name == "UpperTorso" or part.Name == "LowerTorso" then
					part.CanCollide = true
				end
			end
		end
	end)

	idledConnection = localPlayer.Idled:Connect(function()
		if not BarberEmpire.enabled or not BarberEmpire.antiAfk then return end

		virtualUser:CaptureController()
		virtualUser:ClickButton2(Vector2.new())
	end)
end

---This is called when initialization errors.
---@param err string
local function onInitializeError(err)
	warn("Failed to initialize BarberEmpire.")
	warn(err)
	warn(debug.traceback())
	BarberEmpire.detach()
end

if shared.BarberEmpire then
	shared.BarberEmpire.detach()
end

shared.BarberEmpire = BarberEmpire

-- Safely initialize the script and handle errors.
xpcall(initializeScript, onInitializeError)

return BarberEmpire
