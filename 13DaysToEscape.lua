-- Services.
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

-- State.
local state = {
	autoPotato = false,
	autoLibrary = false,
	acceptHit = false,
	bringTarget = false,
	espBooks = false,
	espMoney = false,
}

-- Rayfield.
local Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

local Window = Rayfield:CreateWindow({
	Name = "13 Days to Escape",
	LoadingTitle = "Byte",
	LoadingSubtitle = "13 Days to Escape Hub",
	ConfigurationSaving = {
		Enabled = true,
		FolderName = "Byte13Days",
		FileName = "Config",
	},
	Discord = { Enabled = false },
	KeySystem = false,
})

local FarmTab = Window:CreateTab("Auto Farm", 4483362458)
local EspTab = Window:CreateTab("ESP", 4483362458)
local QuestTab = Window:CreateTab("Quests", 4483362458)

-- Helpers.
local function getHRP()
	local char = LocalPlayer.Character
	return char and char:FindFirstChild("HumanoidRootPart")
end

local function promptPos(prompt)
	local adornee = prompt.Adornee
	if adornee then
		if adornee:IsA("BasePart") then return adornee.Position end
		if adornee:IsA("Model") then return adornee:GetPivot().Position end
	end
	local part = prompt:FindFirstAncestorWhichIsA("BasePart")
	return part and part.Position
end

local function firePromptNear(prompt, maxDist)
	if not prompt then return false end
	local pos = promptPos(prompt)
	local root = getHRP()
	if not (pos and root) then return false end
	if (pos - root.Position).Magnitude > (maxDist or 12) then
		root.CFrame = CFrame.new(pos + Vector3.new(0, 3, 0))
		task.wait(0.1)
	end
	fireproximityprompt(prompt)
	return true
end

local function promptMatches(prompt, needle)
	local action = (prompt.ActionText or ""):lower()
	local object = (prompt.ObjectText or ""):lower()
	return action:find(needle, 1, true) ~= nil or object:find(needle, 1, true) ~= nil
end

local function findPrompt(matchText)
	local needle = matchText:lower()
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("ProximityPrompt") and promptMatches(desc, needle) then
			return desc
		end
	end
	return nil
end

local function findPromptIn(root, matchText)
	if not root then return nil end
	local needle = matchText:lower()
	if root:IsA("ProximityPrompt") then return promptMatches(root, needle) and root or nil end
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("ProximityPrompt") and promptMatches(desc, needle) then
			return desc
		end
	end
	return nil
end

local function findNearestPrompt(pos, matchText, maxDist)
	local needle = matchText:lower()
	local best, bestDist = nil, maxDist or 60
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("ProximityPrompt") and promptMatches(desc, needle) then
			local p = promptPos(desc)
			if p then
				local dist = (p - pos).Magnitude
				if dist < bestDist then
					best, bestDist = desc, dist
				end
			end
		end
	end
	return best
end

-- Read the book number the desk guard asks for (HUD text or NPC billboard).
local function getRequestedNumber()
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if playerGui then
		for _, desc in ipairs(playerGui:GetDescendants()) do
			if desc:IsA("TextLabel") or desc:IsA("TextButton") then
				local num = (desc.Text or ""):match("#(%d+)")
				if num then return num end
			end
		end
	end
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("BillboardGui") then
			local model = desc:FindFirstAncestorWhichIsA("Model")
			if model and model:FindFirstChildOfClass("Humanoid") then
				for _, label in ipairs(desc:GetDescendants()) do
					if label:IsA("TextLabel") then
						local num = (label.Text or ""):match("#(%d+)")
						if num then return num end
					end
				end
			end
		end
	end
	return nil
end

local function labelNumber(root)
	if root:IsA("TextLabel") or root:IsA("TextButton") then
		return (root.Text or ""):match("(%d%d%d)")
	end
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("TextLabel") or desc:IsA("TextButton") then
			local num = (desc.Text or ""):match("(%d%d%d)")
			if num then return num end
		end
	end
	return nil
end

local function findBookByNumber(num)
	local needle = tostring(num)
	-- Match via spine label first.
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("TextLabel") and (desc.Text or ""):find(needle, 1, true) then
			local part = desc:FindFirstAncestorWhichIsA("BasePart")
			local model = desc:FindFirstAncestorWhichIsA("Model")
			local container = model or part
			local name = container and container.Name:lower() or ""
			local partName = part and part.Name:lower() or ""
			if name:find("book") or partName:find("book") then
				return part or container
			end
		end
	end
	-- Fallback: instance name match.
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if (desc:IsA("BasePart") or desc:IsA("Model")) and desc.Name:find(needle, 1, true) then
			local own = desc.Name:lower()
			local parent = desc.Parent and desc.Parent.Name:lower() or ""
			if own:find("book") or parent:find("book") or own:find("shelf") then
				return desc
			end
		end
	end
	return nil
end

local function holdingBook(num)
	local needle = tostring(num)
	local function check(container)
		if not container then return false end
		for _, item in ipairs(container:GetChildren()) do
			if item:IsA("Tool") and item.Name:find(needle, 1, true) then
				return true
			end
		end
		return false
	end
	return check(LocalPlayer:FindFirstChild("Backpack")) or check(LocalPlayer.Character)
end

-- Parse the hit card for the target's name.
local function getHitTargetName()
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not playerGui then return nil end
	local killLabel = nil
	for _, desc in ipairs(playerGui:GetDescendants()) do
		if desc:IsA("TextLabel") or desc:IsA("TextButton") then
			local text = (desc.Text or ""):upper()
			if text:find("KILL", 1, true) then
				killLabel = desc
				break
			end
		end
	end
	if not killLabel then return nil end
	local screenGui = killLabel:FindFirstAncestorWhichIsA("ScreenGui")
	if not screenGui then return nil end
	local skipWords = { "KILL", "HIT", "REWARD", "CASH", "TIME", "TARGET", "CONTRACT", "ACCEPT" }
	for _, desc in ipairs(screenGui:GetDescendants()) do
		if desc:IsA("TextLabel") and desc ~= killLabel then
			local text = (desc.Text or ""):gsub("^%s+", ""):gsub("%s+$", "")
			if #text >= 3 and not text:match("%d") then
				local upper = text:upper()
				local skipped = false
				for _, word in ipairs(skipWords) do
					if upper:find(word, 1, true) then
						skipped = true
						break
					end
				end
				if not skipped then
					return text
				end
			end
		end
	end
	return nil
end

local GUARD_MARKERS = { "guard", "officer", "cop", "warden", "staff", "security", "police" }

local function isGuardName(name)
	local lower = name:lower()
	for _, marker in ipairs(GUARD_MARKERS) do
		if lower:find(marker, 1, true) then return true end
	end
	return false
end

-- Teleport the hit target next to us.
local function bringTarget()
	local root = getHRP()
	if not root then return false end
	local targetName = getHitTargetName()
	local fallback = nil
	for _, model in ipairs(Workspace:GetChildren()) do
		if model:IsA("Model") and model ~= LocalPlayer.Character then
			local humanoid = model:FindFirstChildOfClass("Humanoid")
			local hrp = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
			if humanoid and hrp and humanoid.Health > 0 then
				local matched = false
				if targetName then
					local a = model.Name:lower()
					local b = targetName:lower()
					matched = a:find(b, 1, true) ~= nil or b:find(a, 1, true) ~= nil
				end
				if matched then
					hrp.CFrame = root.CFrame * CFrame.new(4, 0, 0)
					return true
				end
				if not fallback and not isGuardName(model.Name) then
					fallback = hrp
				end
			end
		end
	end
	if fallback then
		fallback.CFrame = root.CFrame * CFrame.new(4, 0, 0)
		return true
	end
	return false
end

-- ESP book/money tags.
local bookEsp = {}
local moneyEsp = {}

local function clearEsp(cache)
	for _, entry in pairs(cache) do
		pcall(function()
			if entry.highlight then entry.highlight:Destroy() end
			if entry.billboard then entry.billboard:Destroy() end
		end)
	end
	for key in pairs(cache) do
		cache[key] = nil
	end
end

local function addEsp(cache, inst, color, text)
	if cache[inst] then return end
	local highlight = Instance.new("Highlight")
	highlight.FillColor = color
	highlight.OutlineColor = Color3.new(1, 1, 1)
	highlight.FillTransparency = 0.65
	highlight.OutlineTransparency = 0.2
	highlight.Adornee = inst
	highlight.Parent = inst

	local billboard = nil
	local part = nil
	if inst:IsA("BasePart") then
		part = inst
	elseif inst:IsA("Model") then
		part = inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart")
	end
	if part then
		billboard = Instance.new("BillboardGui")
		billboard.Size = UDim2.new(0, 120, 0, 24)
		billboard.AlwaysOnTop = true
		billboard.StudsOffset = Vector3.new(0, 2, 0)
		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, 0, 1, 0)
		label.BackgroundTransparency = 1
		label.Text = text
		label.TextColor3 = color
		label.TextStrokeTransparency = 0
		label.Font = Enum.Font.GothamBold
		label.TextSize = 14
		label.Parent = billboard
		billboard.Parent = part
	end
	cache[inst] = { highlight = highlight, billboard = billboard }
end

local function bookInstanceInfo(desc)
	if desc:IsA("BasePart") or desc:IsA("Model") then
		local name = desc.Name:lower()
		if name:find("book") then
			return true
		end
	end
	return false
end

local function refreshBookEsp()
	local requested = getRequestedNumber()
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		local isBook = bookInstanceInfo(desc)
		local spinePart = nil
		if not isBook and desc:IsA("TextLabel") then
			local text = desc.Text or ""
			if text:match("#?%d%d%d") and desc:FindFirstAncestorWhichIsA("SurfaceGui") then
				spinePart = desc:FindFirstAncestorWhichIsA("BasePart")
				isBook = spinePart ~= nil
			end
		end
		local target = isBook and desc or spinePart
		if target and target:IsA("Instance") then
			seen[target] = true
			local num = labelNumber(target)
			local isRequested = requested and num == requested
			local color = isRequested and Color3.fromRGB(80, 255, 120) or Color3.fromRGB(235, 235, 235)
			local text = num and ("#" .. num) or "Book"
			addEsp(bookEsp, target, color, text)
		end
	end
	for inst in pairs(bookEsp) do
		if not seen[inst] or not inst.Parent then
			local entry = bookEsp[inst]
			bookEsp[inst] = nil
			pcall(function()
				if entry.highlight then entry.highlight:Destroy() end
				if entry.billboard then entry.billboard:Destroy() end
			end)
		end
	end
end

local function isMoneyInstance(desc)
	if not (desc:IsA("BasePart") or desc:IsA("Model")) then return false end
	local name = desc.Name:lower()
	return name:find("cash", 1, true) ~= nil
		or name:find("money", 1, true) ~= nil
		or name:find("bill", 1, true) ~= nil
		or name:find("dollar", 1, true) ~= nil
		or name:find("banknote", 1, true) ~= nil
end

local function refreshMoneyEsp()
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if isMoneyInstance(desc) then
			seen[desc] = true
			addEsp(moneyEsp, desc, Color3.fromRGB(255, 214, 60), "$")
		end
	end
	for inst in pairs(moneyEsp) do
		if not seen[inst] or not inst.Parent then
			local entry = moneyEsp[inst]
			moneyEsp[inst] = nil
			pcall(function()
				if entry.highlight then entry.highlight:Destroy() end
				if entry.billboard then entry.billboard:Destroy() end
			end)
		end
	end
end

-- UI.
FarmTab:CreateSection("Jobs")

FarmTab:CreateToggle({
	Name = "Auto Potato Peeling",
	Description = "Starts and completes the potato minigame",
	CurrentValue = false,
	Flag = "AutoPotato",
	Callback = function(value)
		state.autoPotato = value
	end,
})

FarmTab:CreateToggle({
	Name = "Auto Library Books",
	Description = "Grabs and delivers the requested book",
	CurrentValue = false,
	Flag = "AutoLibrary",
	Callback = function(value)
		state.autoLibrary = value
	end,
})

FarmTab:CreateSection("Requested Book")

FarmTab:CreateButton({
	Name = "Show Requested Number",
	Callback = function()
		local num = getRequestedNumber()
		Window:Notify({
			Title = "Library",
			Content = num and ("Requested book: #" .. num) or "No request found",
			Duration = 4,
		})
	end,
})

EspTab:CreateSection("ESP")

EspTab:CreateToggle({
	Name = "Library Books",
	Description = "Highlights books, green = requested",
	CurrentValue = false,
	Flag = "EspBooks",
	Callback = function(value)
		state.espBooks = value
		if not value then clearEsp(bookEsp) end
	end,
})

EspTab:CreateToggle({
	Name = "Money",
	Description = "Highlights cash and money items",
	CurrentValue = false,
	Flag = "EspMoney",
	Callback = function(value)
		state.espMoney = value
		if not value then clearEsp(moneyEsp) end
	end,
})

QuestTab:CreateSection("Hit Contracts")

QuestTab:CreateToggle({
	Name = "Auto Accept Hit",
	Description = "Accepts hit offers automatically",
	CurrentValue = false,
	Flag = "AcceptHit",
	Callback = function(value)
		state.acceptHit = value
	end,
})

QuestTab:CreateToggle({
	Name = "Bring Target To Me",
	Description = "Pulls the hit target to your position",
	CurrentValue = false,
	Flag = "BringTarget",
	Callback = function(value)
		state.bringTarget = value
	end,
})

QuestTab:CreateButton({
	Name = "Bring Target Now",
	Callback = function()
		local ok = bringTarget()
		Window:Notify({
			Title = "Hit",
			Content = ok and "Target brought" or "No target found",
			Duration = 3,
		})
	end,
})

-- Loops.
task.spawn(function()
	while task.wait(0.35) do
		if not state.autoPotato then continue end
		pcall(function()
			local prompt = findPrompt("peel")
			if prompt then firePromptNear(prompt, 14) end

			local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
			if not playerGui then return end
			local potatoActive = false
			for _, desc in ipairs(playerGui:GetDescendants()) do
				if desc:IsA("GuiButton") and desc.Visible then
					local text = ((desc.Text or "") .. desc.Name):lower()
					if text:find("peel", 1, true) or text:find("potato", 1, true) then
						pcall(function() desc:Activate() end)
						potatoActive = true
					end
				end
			end

			-- Hold-and-rotate style minigame fallback.
			if potatoActive then
				mouse1press()
				pcall(function()
					for _ = 1, 8 do
						mousemoverel(10, 0)
						task.wait(0.05)
					end
				end)
				mouse1release()
			end
		end)
	end
end)

task.spawn(function()
	while task.wait(0.5) do
		if not state.autoLibrary then continue end
		pcall(function()
			local num = getRequestedNumber()
			if not num then return end

			if not holdingBook(num) then
				local book = findBookByNumber(num)
				if book then
					local prompt = findPromptIn(book, "take")
					if not prompt then
						local pos = book:IsA("BasePart") and book.Position or book:GetPivot().Position
						prompt = findNearestPrompt(pos, "take", 40)
					end
					if prompt then
						firePromptNear(prompt, 10)
						task.wait(0.25)
					end
				end
			end

			local deliver = findPrompt("deliver")
			if deliver then firePromptNear(deliver, 10) end
		end)
	end
end)

task.spawn(function()
	while task.wait(0.4) do
		if not state.acceptHit then continue end
		pcall(function()
			local prompt = findPrompt("accept")
			if prompt then firePromptNear(prompt, 12) end
		end)
	end
end)

task.spawn(function()
	while task.wait(0.5) do
		if not state.bringTarget then continue end
		pcall(bringTarget)
	end
end)

task.spawn(function()
	while task.wait(1) do
		if state.espBooks then pcall(refreshBookEsp) end
		if state.espMoney then pcall(refreshMoneyEsp) end
	end
end)

Rayfield:LoadConfiguration()
