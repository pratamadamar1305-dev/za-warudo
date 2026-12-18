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

-- Rayfield (dual API: classic PascalCase + Gen2 lowercase keys).
local Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

local Window = Rayfield:CreateWindow({
	Name = "13 Days to Escape",
	name = "13 Days to Escape",
	LoadingTitle = "Byte",
	LoadingSubtitle = "13 Days to Escape Hub",
	subtitle = "13 Days to Escape Hub",
	ConfigurationSaving = {
		Enabled = true,
		FolderName = "Byte13Days",
		FileName = "Config",
	},
	configuration = {
		enabled = true,
		folder = "Byte13Days",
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

local FarmTab = createTab("Auto Farm", 4483362458)
local EspTab = createTab("ESP", 4483362458)
local QuestTab = createTab("Quests", 4483362458)

-- Merge classic + Gen2 keys so either loader style picks up every field.
local function createElement(tab, methodName, classic, gen2)
	local merged = {}
	for key, value in pairs(classic) do
		merged[key] = value
	end
	for key, value in pairs(gen2) do
		merged[key] = value
	end
	local ok, err = pcall(function()
		tab[methodName](tab, merged)
	end)
	if not ok then
		warn("Rayfield " .. methodName .. " failed: " .. tostring(err))
	end
end

local function notify(title, content, duration)
	local payload = {
		Title = title, title = title,
		Content = content, content = content,
		Duration = duration or 4, duration = duration or 4,
	}
	pcall(function()
		Window:Notify(payload)
	end)
end

-- Helpers.
local function getHRP()
	local char = LocalPlayer.Character
	return char and char:FindFirstChild("HumanoidRootPart")
end

-- GuiObject is visible only if it and every ancestor are visible.
local function isVisible(obj)
	local node = obj
	while node and node:IsA("GuiObject") do
		if not node.Visible then return false end
		node = node.Parent
	end
	return true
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

local function promptMatches(prompt, needle)
	local action = (prompt.ActionText or ""):lower()
	local object = (prompt.ObjectText or ""):lower()
	return action:find(needle, 1, true) ~= nil or object:find(needle, 1, true) ~= nil
end

-- One workspace pass so loops do not rescan for every needle.
local function collectPrompts()
	local list = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("ProximityPrompt") then
			table.insert(list, desc)
		end
	end
	return list
end

local function pickPrompt(prompts, needle)
	for _, prompt in ipairs(prompts) do
		if promptMatches(prompt, needle) then
			return prompt
		end
	end
	return nil
end

local function pickNearestPrompt(prompts, needle, pos, maxDist)
	local best, bestDist = nil, maxDist or 60
	for _, prompt in ipairs(prompts) do
		if promptMatches(prompt, needle) then
			local p = promptPos(prompt)
			if p then
				local dist = (p - pos).Magnitude
				if dist < bestDist then
					best, bestDist = prompt, dist
				end
			end
		end
	end
	return best
end

-- Stand beside the prompt, not inside it, then fire.
local function firePromptNear(prompt, maxDist)
	if not prompt then return false end
	local pos = promptPos(prompt)
	local root = getHRP()
	if not (pos and root) then return false end
	local dist = (pos - root.Position).Magnitude
	if dist > (maxDist or 12) then
		local away = root.Position - pos
		local dir = away.Magnitude > 0.1 and away.Unit or Vector3.new(0, 0, 1)
		root.CFrame = CFrame.new(pos + dir * 3 + Vector3.new(0, 2, 0))
		task.wait(0.12)
	end
	fireproximityprompt(prompt)
	return true
end

-- Read the current schedule period from the top bar HUD.
local PERIOD_KEYWORDS = {
	{ key = "ROLL CALL", words = { "ROLL CALL" } },
	{ key = "LIBRARY", words = { "LIBRARY" } },
	{ key = "LUNCH", words = { "LUNCH" } },
	{ key = "YARD TIME", words = { "YARD TIME", "YARD" } },
	{ key = "RECREATION", words = { "RECREATION" } },
	{ key = "RETURN TO CELLS", words = { "RETURN TO CELLS", "CELL DOORS", "GET INSIDE", "LOCKING IN" } },
	{ key = "LOCKDOWN", words = { "LOCKDOWN" } },
}

local function getPeriod()
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not playerGui then return nil end
	local best, bestY = nil, math.huge
	for _, desc in ipairs(playerGui:GetDescendants()) do
		if desc:IsA("TextLabel") then
			local text = (desc.Text or ""):upper()
			if #text <= 40 then
				for _, entry in ipairs(PERIOD_KEYWORDS) do
					for _, word in ipairs(entry.words) do
						if text:find(word, 1, true) then
							local y = 0
							pcall(function()
								y = desc.AbsolutePosition.Y
							end)
							-- Top bar sits highest on screen.
							if y < bestY then
								bestY = y
								best = entry.key
							end
						end
					end
				end
			end
		end
	end
	return best
end

local function periodAllows(current, allowed)
	if not current then return true end
	for _, key in ipairs(allowed) do
		if current == key then return true end
	end
	return false
end

-- Harvest number + color from the desk guard's bubble.
local function billboardInfo(billboard)
	local num, color = nil, nil
	for _, desc in ipairs(billboard:GetDescendants()) do
		if desc:IsA("TextLabel") then
			local found = (desc.Text or ""):match("#(%d+)") or (desc.Text or ""):match("%f[%d](%d%d%d)%f[%D]")
			if found and not num then
				num = found
			end
			if not color then
				local c = desc.TextColor3
				local maxc = math.max(c.R, c.G, c.B)
				local minc = math.min(c.R, c.G, c.B)
				local sat = maxc - minc
				local isWhite = minc > 0.8 and sat < 0.15
				local isGray = sat < 0.08 and minc > 0.2 and maxc < 0.85
				if not isWhite and not isGray then
					color = c
				end
			end
		elseif desc:IsA("ImageLabel") and not color then
			local c = desc.ImageColor3
			local maxc = math.max(c.R, c.G, c.B)
			local minc = math.min(c.R, c.G, c.B)
			if (maxc - minc) > 0.12 or maxc < 0.25 then
				color = c
			end
		end
	end
	return num, color
end

local function getRequestedBook()
	-- Guard billboard is authoritative during LIBRARY.
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("BillboardGui") then
			local model = desc:FindFirstAncestorWhichIsA("Model")
			if model and model:FindFirstChildOfClass("Humanoid") then
				local num, color = billboardInfo(desc)
				if num then return num, color end
			end
		end
	end
	-- Fallback: HUD text.
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if playerGui then
		for _, desc in ipairs(playerGui:GetDescendants()) do
			if desc:IsA("TextLabel") or desc:IsA("TextButton") then
				local text = desc.Text or ""
				local num = text:match("#(%d+)") or text:match("%f[%d](%d%d%d)%f[%D]")
				if num and text:lower():find("book", 1, true) then
					return num, nil
				end
			end
		end
		for _, desc in ipairs(playerGui:GetDescendants()) do
			if desc:IsA("TextLabel") or desc:IsA("TextButton") then
				local num = (desc.Text or ""):match("#(%d+)")
				if num then return num, nil end
			end
		end
	end
	return nil, nil
end

local function textHasNumber(text, num)
	if text:find("#" .. num, 1, true) then return true end
	return text:match("%f[%d]" .. num .. "%f[%D]") ~= nil
end

local function ancestorNamesContain(inst, needles)
	local node = inst
	while node and node ~= Workspace do
		local name = node.Name:lower()
		for _, needle in ipairs(needles) do
			if name:find(needle, 1, true) then return true end
		end
		node = node.Parent
	end
	return false
end

local function labelNumber(root)
	local search = root
	if search:IsA("TextLabel") or search:IsA("TextButton") then
		local text = search.Text or ""
		return text:match("#(%d+)") or text:match("%f[%d](%d%d%d)%f[%D]")
	end
	for _, desc in ipairs(search:GetDescendants()) do
		if desc:IsA("TextLabel") or desc:IsA("TextButton") then
			local text = desc.Text or ""
			local num = text:match("#(%d+)") or text:match("%f[%d](%d%d%d)%f[%D]")
			if num then return num end
		end
	end
	return nil
end

local function findBookByNumber(num)
	local needle = tostring(num)
	-- Spine label with a book/shelf ancestor (avoids cell-door numbers).
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("TextLabel") and textHasNumber(desc.Text or "", needle) then
			if ancestorNamesContain(desc, { "book", "shelf" }) then
				local part = desc:FindFirstAncestorWhichIsA("BasePart")
				if part then return part end
			end
		end
	end
	-- Instance name match.
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if (desc:IsA("BasePart") or desc:IsA("Model")) and textHasNumber(desc.Name, needle) then
			if ancestorNamesContain(desc, { "book", "shelf" }) or desc.Name:lower():find("book", 1, true) then
				return desc
			end
		end
	end
	return nil
end

local function holdingBook(num)
	local needle = tostring(num)
	local function containerHas(container)
		if not container then return false end
		for _, item in ipairs(container:GetDescendants()) do
			local name = item.Name
			if item:IsA("Tool") and (textHasNumber(name, needle) or name:lower():find("book", 1, true)) then
				return true
			end
			if (item:IsA("BasePart") or item:IsA("Model")) and textHasNumber(name, needle) and name:lower():find("book", 1, true) then
				return true
			end
		end
		return false
	end
	return containerHas(LocalPlayer:FindFirstChild("Backpack")) or containerHas(LocalPlayer.Character)
end

-- Parse the hit card for the target name ("Target: John" -> "John").
local HIT_PREFIX_PATTERNS = {
	"^%s*[Kk][Ii][Ll][Ll]%s*:%s*",
	"^%s*[Tt][Aa][Rr][Gg][Ee][Tt]%s*:%s*",
	"^%s*[Hh][Ii][Tt]%s*:%s*",
	"^%s*[Nn][Aa][Mm][Ee]%s*:%s*",
}

local function cleanHitName(text)
	local cleaned = text:gsub("^%s+", ""):gsub("%s+$", "")
	for _, pattern in ipairs(HIT_PREFIX_PATTERNS) do
		cleaned = cleaned:gsub(pattern, "")
	end
	return cleaned:gsub("^%s+", ""):gsub("%s+$", "")
end

-- UI words that must never be treated as the target name.
local HIT_UI_WORDS = {
	"KILL", "HIT", "REWARD", "CASH", "TIME", "CONTRACT", "ACCEPT", "TARGET",
	"PAYMENT", "SUSPICIOUS", "OBJECTIVE", "DELIVER", "BOOK", "RETURN", "CELL",
	"LOCKDOWN", "LIBRARY", "LUNCH", "YARD", "ROLL", "CALL", "BUY", "ESCAPE",
	"REMAINING", "MINUTES", "SECONDS", "OFFER", "INMATE", "GUARD",
}

local function isNameLike(text)
	if #text < 3 or #text > 30 then return false end
	if text:match("^%d") then return false end
	if text:find("$") or text:find("%%") or text:find(":") then return false end
	if not text:match("%a") then return false end
	local upper = text:upper()
	for _, word in ipairs(HIT_UI_WORDS) do
		if upper == word then return false end
	end
	-- Real names are one or two words, not full sentences.
	local words = 0
	for _ in text:gmatch("%S+") do
		words = words + 1
	end
	if words > 2 then return false end
	return true
end

-- Find the visible KILL / HIT CONTRACT label on the card.
local function findKillLabel()
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not playerGui then return nil end
	local best, bestScore = nil, -1
	for _, desc in ipairs(playerGui:GetDescendants()) do
		if (desc:IsA("TextLabel") or desc:IsA("TextButton")) and isVisible(desc) then
			local text = (desc.Text or ""):upper()
			local score = -1
			if text:find("KILL", 1, true) then
				score = 2
			elseif text:find("HIT CONTRACT", 1, true) then
				score = 1
			end
			if score > bestScore then
				best, bestScore = desc, score
			end
		end
	end
	return best
end

-- Only read labels spatially near the KILL card so HUD text is ignored.
local function getHitTargetName()
	local killLabel = findKillLabel()
	if not killLabel then return nil end

	local killPos, killSize = nil, nil
	pcall(function()
		killPos = killLabel.AbsolutePosition
		killSize = killLabel.AbsoluteSize
	end)

	-- Scope to the card frame first (parent of the KILL text).
	local scope = killLabel.Parent
	if not scope or scope:IsA("ScreenGui") or scope:IsA("LayerCollector") then
		scope = killLabel
	end

	local candidates = {}
	local function consider(desc)
		if not desc:IsA("TextLabel") or desc == killLabel then return end
		if not isVisible(desc) then return end
		if killPos then
			local near = true
			pcall(function()
				local pos = desc.AbsolutePosition
				local size = desc.AbsoluteSize
				local dx = math.abs((pos.X + size.X * 0.5) - (killPos.X + killSize.X * 0.5))
				local dy = math.abs((pos.Y + size.Y * 0.5) - (killPos.Y + killSize.Y * 0.5))
				near = dx < 420 and dy < 320
			end)
			if not near then return end
		end
		local text = cleanHitName(desc.Text or "")
		if isNameLike(text) then
			table.insert(candidates, text)
		end
	end

	if scope == killLabel then
		-- Fall back to a spatial scan of the whole PlayerGui.
		local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
		if playerGui then
			for _, desc in ipairs(playerGui:GetDescendants()) do
				consider(desc)
			end
		end
	else
		for _, desc in ipairs(scope:GetDescendants()) do
			consider(desc)
		end
		-- Also check siblings of the card frame (name often sits beside KILL).
		local frame = scope.Parent
		if frame then
			for _, desc in ipairs(frame:GetDescendants()) do
				consider(desc)
			end
		end
	end

	local best = nil
	for _, name in ipairs(candidates) do
		if not best or #name > #best then
			best = name
		end
	end
	return best
end

local GUARD_MARKERS = { "guard", "officer", "cop", "warden", "staff", "security", "police" }
-- Essential NPCs that must never be yanked around.
local NPC_EXCLUDE = { "oj", "silt", "flint", "rivet", "cobre", "cook", "janitor", "dealer", "shop" }

local function isGuardName(name)
	local lower = name:lower()
	for _, marker in ipairs(GUARD_MARKERS) do
		if lower:find(marker, 1, true) then return true end
	end
	return false
end

local function isExcludedNpc(name)
	local lower = name:lower()
	for _, marker in ipairs(NPC_EXCLUDE) do
		if lower:find(marker, 1, true) then return true end
	end
	return false
end

-- Every living character in workspace, including nested folders.
local function collectCharacters()
	local list = {}
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if desc:IsA("Model") and not seen[desc] and desc ~= LocalPlayer.Character then
			local humanoid = desc:FindFirstChildOfClass("Humanoid")
			local hrp = desc:FindFirstChild("HumanoidRootPart") or desc.PrimaryPart
			if humanoid and hrp and humanoid.Health > 0 then
				seen[desc] = true
				table.insert(list, { model = desc, hrp = hrp })
			end
		end
	end
	return list
end

local function nameMatches(model, targetName)
	local target = targetName:lower()
	local modelName = model.Name:lower()
	if modelName:find(target, 1, true) or target:find(modelName, 1, true) then
		return true
	end
	-- Token match: "John Doe" matches model "John" / "Doe".
	for token in target:gmatch("%S+") do
		if #token >= 3 and modelName:find(token, 1, true) then
			return true
		end
	end
	return false
end

local function playerMatches(player, targetName)
	local target = targetName:lower()
	if player.Name:lower():find(target, 1, true) or target:find(player.Name:lower(), 1, true) then
		return true
	end
	local display = (player.DisplayName or ""):lower()
	if #display >= 3 and (display:find(target, 1, true) or target:find(display, 1, true)) then
		return true
	end
	for token in target:gmatch("%S+") do
		if #token >= 3 and (player.Name:lower():find(token, 1, true) or display:find(token, 1, true)) then
			return true
		end
	end
	return false
end

-- Some builds mark the bounty target with an attribute or a red highlight.
local function hasTargetMarker(model)
	local attr = model:GetAttribute("HitTarget") or model:GetAttribute("Target") or model:GetAttribute("Bounty")
	if attr then return true end
	for _, desc in ipairs(model:GetDescendants()) do
		local name = desc.Name:lower()
		if name:find("target", 1, true) or name:find("bounty", 1, true) or name:find("hitmark", 1, true) then
			return true
		end
		if desc:IsA("Highlight") then
			local c = desc.FillColor
			if c.R > 0.55 and c.G < 0.45 and c.B < 0.45 then
				return true
			end
		end
	end
	return false
end

local function teleportToPlayer(hrp, root)
	pcall(function()
		hrp.Anchored = false
		hrp.CFrame = root.CFrame * CFrame.new(4, 0, 0)
	end)
end

-- Pull the hit target next to us. Only runs while a KILL card is active.
local function bringTarget()
	local root = getHRP()
	if not root then return false end
	if not findKillLabel() then return false end

	local targetName = getHitTargetName()
	local characters = collectCharacters()
	local nearestMatch, nearestMatchDist = nil, math.huge
	local nearestMarked, nearestMarkedDist = nil, math.huge
	local nearestFallback, nearestFallbackDist = nil, math.huge

	for _, entry in ipairs(characters) do
		local dist = (entry.hrp.Position - root.Position).Magnitude
		if targetName and nameMatches(entry.model, targetName) then
			if dist < nearestMatchDist then
				nearestMatch, nearestMatchDist = entry.hrp, dist
			end
		elseif hasTargetMarker(entry.model) then
			if dist < nearestMarkedDist then
				nearestMarked, nearestMarkedDist = entry.hrp, dist
			end
		elseif not isGuardName(entry.model.Name) and not isExcludedNpc(entry.model.Name) then
			if dist < nearestFallbackDist then
				nearestFallback, nearestFallbackDist = entry.hrp, dist
			end
		end
	end

	-- Player targets (inmate players can be the mark).
	if targetName then
		for _, player in ipairs(Players:GetPlayers()) do
			if player ~= LocalPlayer and playerMatches(player, targetName) then
				local char = player.Character
				local hrp = char and (char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart)
				if hrp then
					teleportToPlayer(hrp, root)
					return true
				end
			end
		end
	end

	local chosen = nearestMatch or nearestMarked or nearestFallback
	if chosen then
		teleportToPlayer(chosen, root)
		return true
	end
	return false
end

-- ESP book/money tags.
local bookEsp = {}
local moneyEsp = {}

local function destroyEntry(entry)
	pcall(function()
		if entry.highlight then entry.highlight:Destroy() end
		if entry.billboard then entry.billboard:Destroy() end
	end)
end

local function clearEsp(cache)
	local keys = {}
	for key in pairs(cache) do
		table.insert(keys, key)
	end
	for _, key in ipairs(keys) do
		destroyEntry(cache[key])
		cache[key] = nil
	end
end

local function removeEsp(cache, inst)
	local entry = cache[inst]
	if entry then
		cache[inst] = nil
		destroyEntry(entry)
	end
end

local function addEsp(cache, inst, color, text)
	local existing = cache[inst]
	if existing then
		-- Keep colors fresh when the requested book changes.
		if existing.highlight then
			existing.highlight.FillColor = color
		end
		if existing.label then
			existing.label.Text = text
			existing.label.TextColor3 = color
		end
		return existing
	end
	local highlight = Instance.new("Highlight")
	highlight.FillColor = color
	highlight.OutlineColor = Color3.new(1, 1, 1)
	highlight.FillTransparency = 0.65
	highlight.OutlineTransparency = 0.2
	highlight.Adornee = inst
	highlight.Parent = inst

	local billboard, label = nil, nil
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
		label = Instance.new("TextLabel")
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
	local entry = { highlight = highlight, billboard = billboard, label = label }
	cache[inst] = entry
	return entry
end

-- Books only: own/ancestor "book" context, never whole bookshelf frames.
local function isBookInstance(desc)
	if not (desc:IsA("BasePart") or desc:IsA("Model")) then return false end
	local own = desc.Name:lower()
	if own:find("book", 1, true) and not own:find("shelf", 1, true) then
		return true
	end
	local node = desc.Parent
	while node and node ~= Workspace do
		local name = node.Name:lower()
		if name:find("books", 1, true) or (name:find("book", 1, true) and not name:find("shelf", 1, true)) then
			return true
		end
		node = node.Parent
	end
	return false
end

local function spineBookPart(label)
	if not label:IsA("TextLabel") then return nil end
	local text = label.Text or ""
	if not text:match("%d%d%d") then return nil end
	if not (label:FindFirstAncestorWhichIsA("SurfaceGui") or label:FindFirstAncestorWhichIsA("BillboardGui")) then
		return nil
	end
	local part = label:FindFirstAncestorWhichIsA("BasePart")
	if part and (part.Name:lower():find("book", 1, true) or ancestorNamesContain(part, { "book", "shelf" })) then
		return part
	end
	return nil
end

-- ESP only the book the desk guard asked for, never the whole shelf.
local function refreshBookEsp()
	local requested = getRequestedBook()
	local target = requested and findBookByNumber(requested) or nil
	if target then
		addEsp(bookEsp, target, Color3.fromRGB(80, 255, 120), "#" .. tostring(requested))
	end
	local stale = {}
	for inst in pairs(bookEsp) do
		if inst ~= target or not inst.Parent then
			table.insert(stale, inst)
		end
	end
	for _, inst in ipairs(stale) do
		removeEsp(bookEsp, inst)
	end
end

local function isMoneyInstance(desc)
	if not (desc:IsA("BasePart") or desc:IsA("Model")) then return false end
	local name = desc.Name:lower()
	if name == "billboard" or name:find("billboard", 1, true) then return false end
	return name:find("cash", 1, true) ~= nil
		or name:find("money", 1, true) ~= nil
		or name:find("dollar", 1, true) ~= nil
		or name:find("banknote", 1, true) ~= nil
		or name:find("moneybag", 1, true) ~= nil
		or name == "bill"
		or name == "bills"
		or name:find("bill_", 1, true) ~= nil
		or name:find("_bill", 1, true) ~= nil
		or name:find("cashbundle", 1, true) ~= nil
		or name:find("cashstack", 1, true) ~= nil
end

local function refreshMoneyEsp()
	local seen = {}
	for _, desc in ipairs(Workspace:GetDescendants()) do
		if isMoneyInstance(desc) then
			seen[desc] = true
			addEsp(moneyEsp, desc, Color3.fromRGB(255, 214, 60), "$")
		end
	end
	local stale = {}
	for inst in pairs(moneyEsp) do
		if not seen[inst] or not inst.Parent then
			table.insert(stale, inst)
		end
	end
	for _, inst in ipairs(stale) do
		removeEsp(moneyEsp, inst)
	end
end

-- UI.
pcall(function()
	FarmTab:CreateSection("Jobs")
end)

createElement(FarmTab, "CreateToggle", {
	Name = "Auto Potato Peeling",
	Description = "Peels all 5 potatoes during LUNCH",
	CurrentValue = false,
	Flag = "AutoPotato",
	Callback = function(value)
		state.autoPotato = value
	end,
}, {
	name = "Auto Potato Peeling",
	description = "Peels all 5 potatoes during LUNCH",
	value = false,
	flag = "AutoPotato",
	callback = function(value)
		state.autoPotato = value
	end,
})

createElement(FarmTab, "CreateToggle", {
	Name = "Auto Library Books",
	Description = "Grabs and delivers the requested book during LIBRARY",
	CurrentValue = false,
	Flag = "AutoLibrary",
	Callback = function(value)
		state.autoLibrary = value
	end,
}, {
	name = "Auto Library Books",
	description = "Grabs and delivers the requested book during LIBRARY",
	value = false,
	flag = "AutoLibrary",
	callback = function(value)
		state.autoLibrary = value
	end,
})

pcall(function()
	FarmTab:CreateSection("Requested Book")
end)

createElement(FarmTab, "CreateButton", {
	Name = "Show Requested Number",
	Callback = function()
		local num, color = getRequestedBook()
		if num then
			local suffix = color and (" (" .. tostring(math.floor(color.R * 255)) .. "," .. tostring(math.floor(color.G * 255)) .. "," .. tostring(math.floor(color.B * 255)) .. ")") or ""
			notify("Library", "Requested book: #" .. num .. suffix, 4)
		else
			notify("Library", "No request found", 4)
		end
	end,
}, {
	name = "Show Requested Number",
	callback = function()
		local num = getRequestedBook()
		notify("Library", num and ("Requested book: #" .. num) or "No request found", 4)
	end,
})

pcall(function()
	EspTab:CreateSection("ESP")
end)

createElement(EspTab, "CreateToggle", {
	Name = "Library Books",
	Description = "Highlights only the requested quest book",
	CurrentValue = false,
	Flag = "EspBooks",
	Callback = function(value)
		state.espBooks = value
		if not value then clearEsp(bookEsp) end
	end,
}, {
	name = "Library Books",
	description = "Highlights only the requested quest book",
	value = false,
	flag = "EspBooks",
	callback = function(value)
		state.espBooks = value
		if not value then clearEsp(bookEsp) end
	end,
})

createElement(EspTab, "CreateToggle", {
	Name = "Money",
	Description = "Highlights cash and money items",
	CurrentValue = false,
	Flag = "EspMoney",
	Callback = function(value)
		state.espMoney = value
		if not value then clearEsp(moneyEsp) end
	end,
}, {
	name = "Money",
	description = "Highlights cash and money items",
	value = false,
	flag = "EspMoney",
	callback = function(value)
		state.espMoney = value
		if not value then clearEsp(moneyEsp) end
	end,
})

pcall(function()
	QuestTab:CreateSection("Hit Contracts")
end)

createElement(QuestTab, "CreateToggle", {
	Name = "Auto Accept Hit",
	Description = "Accepts hit offers automatically",
	CurrentValue = false,
	Flag = "AcceptHit",
	Callback = function(value)
		state.acceptHit = value
	end,
}, {
	name = "Auto Accept Hit",
	description = "Accepts hit offers automatically",
	value = false,
	flag = "AcceptHit",
	callback = function(value)
		state.acceptHit = value
	end,
})

createElement(QuestTab, "CreateToggle", {
	Name = "Bring Target To Me",
	Description = "Pulls the active hit target to you",
	CurrentValue = false,
	Flag = "BringTarget",
	Callback = function(value)
		state.bringTarget = value
	end,
}, {
	name = "Bring Target To Me",
	description = "Pulls the active hit target to you",
	value = false,
	flag = "BringTarget",
	callback = function(value)
		state.bringTarget = value
	end,
})

createElement(QuestTab, "CreateButton", {
	Name = "Bring Target Now",
	Callback = function()
		local ok = bringTarget()
		notify("Hit", ok and "Target brought" or "No active hit target", 3)
	end,
}, {
	name = "Bring Target Now",
	callback = function()
		local ok = bringTarget()
		notify("Hit", ok and "Target brought" or "No active hit target", 3)
	end,
})

-- Potato minigame: only treat visible progress UI as "active" for mouse hold.
local function potatoGuiState()
	local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
	if not playerGui then return false, false end
	local startVisible, progressVisible = false, false
	for _, desc in ipairs(playerGui:GetDescendants()) do
		if desc:IsA("GuiObject") and isVisible(desc) then
			local text = ((desc:IsA("TextLabel") or desc:IsA("TextButton")) and desc.Text or "") .. " " .. desc.Name
			local lower = text:lower()
			if lower:find("peel", 1, true) or lower:find("potato", 1, true) then
				-- Progress like "Peel potatoes 2/5" means the minigame is running.
				if text:match("%d%s*/%s*%d") then
					progressVisible = true
				elseif desc:IsA("GuiButton") then
					startVisible = true
				elseif lower:find("minigame", 1, true) or lower:find("peeling", 1, true) then
					progressVisible = true
				end
			end
		end
	end
	return startVisible, progressVisible
end

-- Loops.
task.spawn(function()
	local lastTeleport = 0
	local peelerHeld = false
	while task.wait(0.35) do
		if not state.autoPotato then
			if peelerHeld then
				pcall(mouse1release)
				peelerHeld = false
			end
			continue
		end
		pcall(function()
			local period = getPeriod()
			if not periodAllows(period, { "LUNCH" }) then return end

			local prompts = collectPrompts()
			local startVisible, progressVisible = potatoGuiState()

			-- Running minigame: hold and rotate the peeler in a circle.
			if progressVisible then
				if isrbxactive() then
					if not peelerHeld then
						mouse1press()
						peelerHeld = true
					end
					pcall(function()
						for i = 1, 12 do
							local angle = (i / 12) * math.pi * 2
							mousemoverel(math.cos(angle) * 9, math.sin(angle) * 9)
							task.wait(0.05)
						end
					end)
				elseif peelerHeld then
					mouse1release()
					peelerHeld = false
				end
				return
			end
			if peelerHeld then
				mouse1release()
				peelerHeld = false
			end

			-- Start the minigame from the button when it is on screen.
			if startVisible then
				local playerGui = LocalPlayer:FindFirstChild("PlayerGui")
				if playerGui then
					for _, desc in ipairs(playerGui:GetDescendants()) do
						if desc:IsA("GuiButton") and isVisible(desc) then
							local text = ((desc.Text or "") .. desc.Name):lower()
							if text:find("peel", 1, true) or text:find("potato", 1, true) then
								pcall(function() desc:Activate() end)
								return
							end
						end
					end
				end
			end

			-- Fall back to the kitchen prompt; teleport at most every 2s.
			local prompt = pickPrompt(prompts, "peel")
			if prompt then
				local now = os.clock()
				local pos = promptPos(prompt)
				local root = getHRP()
				if pos and root and (pos - root.Position).Magnitude > 14 then
					if now - lastTeleport >= 2 then
						lastTeleport = now
						firePromptNear(prompt, 14)
					end
				else
					fireproximityprompt(prompt)
				end
			end
		end)
	end
end)

task.spawn(function()
	while task.wait(0.5) do
		if not state.autoLibrary then continue end
		pcall(function()
			local period = getPeriod()
			if not periodAllows(period, { "LIBRARY" }) then return end

			local num = getRequestedBook()
			if not num then return end

			local prompts = collectPrompts()

			-- Bring the requested book to us, then take it.
			if not holdingBook(num) then
				local book = findBookByNumber(num)
				if book then
					local root = getHRP()
					if root then
						-- Pull the book to our position so we do not walk the shelves.
						pcall(function()
							if book:IsA("BasePart") then
								book.CFrame = root.CFrame * CFrame.new(2, 0, -3)
							else
								book:PivotTo(root.CFrame * CFrame.new(2, 0, -3))
							end
						end)
						task.wait(0.1)
					end
					local bookPos = book:IsA("BasePart") and book.Position or book:GetPivot().Position
					local prompt = nil
					for _, p in ipairs(prompts) do
						local pos = promptPos(p)
						if pos and (pos - bookPos).Magnitude < 12 and promptMatches(p, "take") then
							prompt = p
							break
						end
					end
					if not prompt then
						prompt = pickNearestPrompt(prompts, "take", bookPos, 40)
					end
					if prompt then
						firePromptNear(prompt, 10)
						task.wait(0.3)
						prompts = collectPrompts()
					end
				end
			end

			-- Deliver only when carrying the book (no shelf/desk ping-pong).
			if holdingBook(num) then
				local deliver = pickPrompt(prompts, "deliver")
				if deliver then
					firePromptNear(deliver, 10)
					task.wait(0.3)
				end
			end
		end)
	end
end)

task.spawn(function()
	while task.wait(0.4) do
		if not state.acceptHit then continue end
		pcall(function()
			local prompts = collectPrompts()
			local prompt = pickPrompt(prompts, "accept")
			if prompt then
				firePromptNear(prompt, 12)
			end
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

pcall(function()
	Rayfield:LoadConfiguration()
end)
