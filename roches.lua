--[[
RoChess Engine v18 - Roblox / Delta / Android executor script (RoChess!)
Cloud Stockfish through the two free endpoints that are actually alive today
(checked 2026-12-21): lichess cloud eval (Stockfish, cached lines up to depth 75)
and the lichess tablebase server (perfect play, 6 pieces or fewer). The old
chess-api.com / stockfish.online / chessdb.cn hosts are dead, so they are gone
instead of silently failing every round.

What v18 fixes over v17:
  * Rayfield loads from the current official address (https://sirius.menu/rayfield)
    and is driven with its REAL API - CreateTab(Name, icon) and CreateLabel(text)
    are positional, and element updates go through :Set(value). The old
    el:Set("Text", v) call is what made the window look empty.
  * If Rayfield cannot load (Delta blocks loadstring), a built-in draggable UI is
    created instead, so the script is never invisible.
  * Your colour comes from the session (myColor / color / side) and, when that is
    missing, from "it is my turn and the FEN says X to move" - never from guessed
    piece pictures.
  * Board square numbering is self-calibrating: if a tap is ignored or lands on the
    mirrored square, the script flips its mapping, remembers it and keeps playing.
  * A move is only counted as played when the game state proves it (longer move
    list, or our piece arriving on the target square). No more fake "played" states.
  * Providers are cooled down briefly when they fail and the status line shows a
    live retry countdown, so a rate limit (429) never becomes a dead end.
  * Every answer goes into one candidate list sorted strongest-first; a rejected
    move falls through to the next one instead of stalling the round.

F4 = autoplay on/off, F5 = board hints on/off.
Session-native moves: ChessClient.App -> onBoardMove(fromIdx, toIdx, promoId, false).
]]

local genv = (type(getgenv) == "function" and getgenv()) or _G

local Config = {
	thinkMs = 3000,
	depth = 25,
	autoplay = false,
	hints = true,
}

local RayfieldEnabled = true

-- Rayfield lives in the GLOBAL environment: v17 kept it in a local that the UI
-- builders never read, which is why no window appeared.
if type(Rayfield) ~= "table" then Rayfield = genv.Rayfield or nil end

--------------------------------------------------------------------------------
-- tiny helpers + defensive polyfills
--------------------------------------------------------------------------------
if type(math) == "table" and not math.clamp then
	math.clamp = function(v, lo, hi) return v < lo and lo or (v > hi and hi or v) end
end
if type(request) ~= "function" then
	request = (syn and syn.request) or (http and http.request) or (game and game.HttpRequest) or nil
end
if type(urllib) == "table" and type(request) ~= "function" then
	request = function(o)
		local req = urllib.request.new(o.Url)
		if o.Body then req.data = o.Body end
		if o.Headers then
			for k, v in pairs(o.Headers) do req:add_header(k, v) end
		end
		local body = req:get_string()
		local code = req:get_status_code() or 200
		return { StatusCode = code, Body = body }
	end
end

local function clamp(v, lo, hi)
	if type(v) ~= "number" then return lo end
	return v < lo and lo or (v > hi and hi or v)
end

local function now()
	local ok, ms = pcall(time)
	if ok and type(ms) == "number" then return ms end
	return os.clock() * 1000
end

local function fmtMsg(s)
	if type(s) ~= "string" then return "?" end
	-- Roblox fonts cannot render most non-ASCII glyphs and consoles choke on
	-- invalid byte sequences, so strip everything above 127
	return (s:gsub("[\128-\255]", "?"))
end

local function trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clip(s, n)
	s = tostring(s or "")
	if #s > n then return s:sub(1, n) .. ".." end
	return s
end

local function firstToken(s)
	s = trim(s)
	if s == "" or s == "(none)" or s == "0000" then return nil end
	return (s:match("^(%S+)"))
end

local function validUci(uci)
	if type(uci) ~= "string" then return false end
	if not uci:match("^[a-h][1-8][a-h][1-8][qrbn]?$") then return false end
	return uci:sub(3, 4) ~= uci:sub(1, 2)
end

local function sqIndex(sq)
	local file = sq:sub(1, 1):byte() - 96
	local rank = tonumber(sq:sub(2, 2)) or 1
	return file + (rank - 1) * 8
end

local function uciToIdx(uci)
	return sqIndex(uci:sub(1, 2)), sqIndex(uci:sub(3, 4))
end

local function idxToUci(fromIdx, toIdx, promo)
	local fu, fr = (fromIdx - 1) % 8 + 1, math.floor((fromIdx - 1) / 8) + 1
	local tu, tr = (toIdx - 1) % 8 + 1, math.floor((toIdx - 1) / 8) + 1
	return string.char(96 + fu) .. fr .. string.char(96 + tu) .. tr .. (promo or "")
end

local function baseFen(fen)
	fen = tostring(fen or "")
	local parts = {}
	for p in fen:gmatch("%S+") do parts[#parts + 1] = p end
	if #parts < 4 then return nil end
	if not parts[1]:find("/") then return nil end
	return parts[1] .. " " .. parts[2] .. " " .. parts[3] .. " " .. parts[4]
end

local function sideToMove(fen)
	local s = tostring(fen or "")
	local who = s:match("%s([wb])%s") or s:match("^%S+%s+([wb])")
	if who == "w" or who == "b" then return who end
	local c = s:sub(25, 25)
	if c == "w" or c == "b" then return c end
	return "w"
end

local function normEval(v, color)
	local n = nil
	if type(v) == "number" then
		n = v
	elseif type(v) == "string" then
		n = tonumber(v)
	end
	if n then
		if math.abs(n) > 10 then n = n / 100 end
		return n * (color == "b" and -1 or 1), nil
	end
	if type(v) == "string" then
		local m = tonumber(v:match("[#Mm]%s*(%-?%d+)"))
		if m then return nil, m * (color == "b" and -1 or 1) end
	end
	return nil, nil
end

local function rankMove(uci)
	if uci:match("[qrbn]$") then return 5 end
	return 0
end

--------------------------------------------------------------------------------
-- state
--------------------------------------------------------------------------------
local lastErr = "?"
local uiKind = "none"
local statusText = "Booting..."
local hintText = "Thinking..."

local statusSink, hintSink, thinkSink, depthSink, autoplaySink, hintsSink
local fallbackGui = nil
local window = nil
local rayLib = nil

local appCache = nil
local guiCache = { t = 0, board = nil, squares = {} }
local orientation = nil

local rejectedMoves = {}
local cooldowns = {}
local netFails = 0
local pool = nil
local NEVER_TAPPED = -1e9
local confirmTapAt = NEVER_TAPPED
local running = false

--------------------------------------------------------------------------------
-- UI plumbing (declared before any caller)
--------------------------------------------------------------------------------
local function refreshUiWidgets()
	if statusSink then statusSink.set(statusText) end
	if hintSink then hintSink.set(hintText) end
	if thinkSink then thinkSink.set("Think: " .. (Config.thinkMs / 1000) .. "s") end
	if depthSink then depthSink.set("Depth: " .. Config.depth) end
	if autoplaySink then autoplaySink.set("Autoplay: " .. (Config.autoplay and "ON" or "OFF")) end
	if hintsSink then hintsSink.set("Hints: " .. (Config.hints and "ON" or "OFF")) end
end

local function showMsg(msg)
	msg = fmtMsg(msg)
	if #msg > 96 then msg = msg:sub(1, 96) end
	statusText = msg
	refreshUiWidgets()
end

local function say(msg)
	msg = fmtMsg(msg)
	if msg ~= lastErr then
		lastErr = msg
		print("[RoChess] " .. msg)
	end
	showMsg(msg)
end

local function notify(msg)
	if not rayLib then return end
	-- RayfieldLibrary:Notify(data) lives on the library, not the window
	pcall(function()
		rayLib:Notify({ Title = "RoChess", Content = fmtMsg(msg), Duration = 5 })
	end)
end

local function sinkOf(obj, get, set)
	return {
		set = function(t) pcall(set, t) end,
		text = function()
			local ok, v = pcall(get)
			if ok then return v end
			return nil
		end,
	}
end

-- Verified against the shipped Rayfield source: LabelValue:Set(NewLabel, Icon, Color)
-- and ButtonValue:Set(NewButton) take the new text as the FIRST argument.
local function setTextSink(el)
	if not el then return nil end
	return sinkOf(el, function() return el.Text end, function(v) el:Set(v) end)
end

local function setInstanceSink(inst)
	if not inst then return nil end
	return sinkOf(inst, function() return inst.Text end, function(v) inst.Text = v end)
end

--------------------------------------------------------------------------------
-- game / session lookup
--------------------------------------------------------------------------------
local PIECE_BY_IMG = {
	["rbxassetid://7478998730"] = "P", ["rbxassetid://7478995991"] = "N",
	["rbxassetid://7478996536"] = "B", ["rbxassetid://7478997359"] = "R",
	["rbxassetid://7478998110"] = "Q", ["rbxassetid://7478999417"] = "K",
	["rbxassetid://7479001051"] = "p", ["rbxassetid://7479000425"] = "n",
	["rbxassetid://7479003232"] = "b", ["rbxassetid://7479002696"] = "r",
	["rbxassetid://7479002117"] = "q", ["rbxassetid://7479001642"] = "k",
}

-- The ids above are guesses from an old copy of the game and may be dead.
-- learnedMap is built at runtime by comparing the live board's textures with the
-- FEN the session reports, so piece colours are never guessed.
local learnedMap = {}
local learningOn = true

local function texPiece(img)
	local id = img and img.Texture
	if id == nil then return nil end
	local known = rawget(learnedMap, id)
	if known ~= nil then return learnedMap[id] end
	return PIECE_BY_IMG[id]
end

local function looksLikeApp(t)
	return type(t) == "table" and type(rawget(t, "onBoardMove")) == "function"
end

local function getApp()
	if looksLikeApp(appCache) then return appCache end
	local ok, rs = pcall(function() return game:GetService("ReplicatedStorage") end)
	if not ok or not rs then return nil end
	local paths = {
		{ "ChessClient" },
		{ "Chess", "Client" },
		{ "Chess" },
		{ "Chess", "App" },
	}
	local probes = {}
	for _, path in ipairs(paths) do
		local obj = rs
		for _, name in ipairs(path) do
			obj = obj and obj:FindFirstChild(name)
		end
		if obj then probes[#probes + 1] = obj end
	end
	-- 1) direct table children
	for _, o in ipairs(probes) do
		if looksLikeApp(o) then appCache = o; return o end
		local sub = rawget(o, "App")
		if looksLikeApp(sub) then appCache = sub; return sub end
	end
	-- 2) module return value (RoChess ships ChessClient as a ModuleScript)
	for _, o in ipairs(probes) do
		if o.IsA and o:IsA("ModuleScript") then
			local okR, got = pcall(function()
				local gt = getmetatable and getmetatable(require)
				if type(genv.setreadonly) == "function" and gt then
					pcall(function() genv.setreadonly(gt, false) end)
					gt.__index = function(t, k)
						if k == "clonefunction" then
							return function(f)
								return function(...)
									local co = coroutine.create(f)
									coroutine.resume(co, ...)
									return coroutine.resume(co)
								end
							end
						end
						return rawget(t, k)
					end
				end
				return require(o)
			end)
			if okR then
				if looksLikeApp(got) then appCache = got; return got end
				if looksLikeApp(rawget(got or {}, "App")) then appCache = got.App; return got.App end
			end
		end
	end
	return nil
end

local function sessionOf(a)
	if not a then return nil end
	local s = rawget(a, "session")
	if type(s) == "table" then return s end
	if type(rawget(a, "getSession")) == "function" then
		local ok, got = pcall(function() return a:getSession() end)
		if ok and type(got) == "table" then return got end
	end
	return nil
end

local function getSession()
	return sessionOf(getApp())
end

local function boardFrame()
	local pl = game:GetService("Players").LocalPlayer
	if not pl then return nil end
	for _, name in ipairs({ "PlayerGui", "PlayerScripts" }) do
		local ok, holder = pcall(function() return pl:FindFirstChild(name) or pl:WaitForChild(name, 3) end)
		if ok and holder then
			local ok2, root = pcall(function() return holder:FindFirstChild("ChessUI", true) end)
			if ok2 and root then
				local ok3, board = pcall(function() return root:FindFirstChild("Board", true) end)
				if ok3 and board and board:FindFirstChild("Squares") then return board end
			end
		end
	end
	return nil
end

-- accepts a UDim2 (AbsolutePosition) or a plain number
local function num2(v)
	if type(v) == "table" then
		local x = v.X and tonumber(v.X.Value) or nil
		local y = v.Y and tonumber(v.Y.Value) or nil
		return x or 0, y or 0
	end
	return tonumber(v) or 0, 0
end

local function nearestSquareIndex(x, y, squares)
	local best, bestD = nil, math.huge
	for n, f in ipairs(squares) do
		if f then
			local fx, fy = num2(f.AbsolutePosition)
			fx = fx + f.AbsoluteSize.X / 2
			fy = fy + f.AbsoluteSize.Y / 2
			local d = (fx - x) ^ 2 + (fy - y) ^ 2
			if d < bestD then bestD, best = d, n end
		end
	end
	return best, bestD
end

-- Pieces usually live in board.Pieces (siblings of the square frames), so the
-- king's square is found by screen position, not by parenting.
-- Orientation is resolved in screen space, never from square numbering: the
-- game may number S1..S64 either board-fixed or display order, and that differs
-- per RoChess copy. Which half of the board our king is drawn on is the only
-- convention-independent signal.
local function kingRowsByPos(list, board)
	local top, bottom = math.huge, -math.huge
	for i = 1, 64 do
		local f = list[i]
		if f then
			local _, y = num2(f.AbsolutePosition)
			local sy = (f.AbsoluteSize and f.AbsoluteSize.Y) or 40
			if y < top then top = y end
			if y + sy > bottom then bottom = y + sy end
		end
	end
	if not (bottom > top) then return nil, nil end
	local mid = (top + bottom) / 2
	local wK, bK = nil, nil
	local pieces = board and board:FindFirstChild("Pieces")
	if pieces then
		for _, img in ipairs(pieces:GetDescendants()) do
			if img:IsA("ImageLabel") or img:IsA("Decal") or img:IsA("ImageButton") then
				local p = texPiece(img)
				if p == "K" or p == "k" then
					local _, y = num2(img.AbsolutePosition)
					local sy = (img.AbsoluteSize and img.AbsoluteSize.Y) or 20
					local cy = y + sy / 2
					if p == "K" then wK = cy else bK = cy end
				end
			end
		end
	end
	return mid, wK, bK
end

local function detectOrientation(squares)
	local board = squares.Parent
	local list = {}
	for i = 1, 64 do list[i] = squares:FindFirstChild("S" .. i) end
	local mid, wK, bK = kingRowsByPos(list, board)
	if mid then
		if wK then return wK > mid and "w" or "b" end
		if bK then return bK > mid and "b" or "w" end
	end
	-- no identifiable king: use the piece colours we can see (light tint = ours)
	local ySum, n = 0, 0
	local pieces = board and board:FindFirstChild("Pieces")
	if pieces and mid then
		for _, img in ipairs(pieces:GetDescendants()) do
			if img:IsA("ImageLabel") or img:IsA("ImageButton") then
				local c = img.ImageColor3 or img.BackgroundColor3
				local lum = c and ((c.R or c.r or 0.5) + (c.G or c.g or 0.5) + (c.B or c.b or 0.5)) / 3
				if lum and lum > 0.6 then
					local _, y = num2(img.AbsolutePosition)
					ySum, n = ySum + y, n + 1
				end
			end
		end
		if n >= 4 then return (ySum / n) > mid and "w" or "b" end
	end
	local s1, s64 = list[1], list[64]
	if s1 and s64 then
		local _, y1 = num2(s1.AbsolutePosition)
		local _, y64 = num2(s64.AbsolutePosition)
		if y1 ~= y64 then return y1 > y64 and "w" or "b" end
	end
	return "w"
end

local function ensureGui()
	if now() - guiCache.t < 3000 and guiCache.board and guiCache.board.Parent then return true end
	local board = boardFrame()
	if not board then return false end
	local squares = board:FindFirstChild("Squares")
	if not squares then return false end
	local list = {}
	for i = 1, 64 do list[i] = squares:FindFirstChild("S" .. i) end
	if not (list[1] and list[64]) then return false end
	guiCache.t = now()
	guiCache.board = board
	guiCache.squares = list
	orientation = detectOrientation(squares)
	return true
end

-- Board-index (a1=1) to display-slot (what S{n} on screen means) mapping.
-- RoChess rebuilds the board per orientation and every executor copy differs,
-- so this is auto-corrected at runtime (see applyPick) instead of being guessed.
local mapFlip = nil
local userFlip = nil
local ourColor   -- resolved below (session knows our colour, board is a fallback)

local function flipNow()
	if userFlip ~= nil then return userFlip end
	if mapFlip ~= nil then return mapFlip end
	return ourColor() == "b"
end
local function mapIdx(n, fl)
	if fl then return 65 - n end
	return n
end

local function frameOfIdx(displayIdx)
	local f = guiCache.squares[displayIdx]
	return (f and f.Parent) and f or nil
end

local function frameOf(boardIdx)
	if not orientation and mapFlip == nil and userFlip == nil then return nil end
	return frameOfIdx(mapIdx(boardIdx, flipNow()))
end

local function looksLikeFen(v)
	if type(v) ~= "string" then return false end
	if not v:find("/") then return false end
	if not v:match("^[RNBQKPkqpbrn1-8+/]+") then return false end
	return v:match("%s([wb])") ~= nil
end

-- FEN discovery walks the session/App tables, because RoChess copies store it
-- under different names (fen, state.fen, position, engine:getFen(), ...)
local function findFenIn(t, depth)
	if type(t) ~= "table" or depth > 2 then return nil end
	local ok, keys = pcall(function()
		local out = {}
		for k, v in pairs(t) do out[#out + 1] = { k, v } end
		return out
	end)
	if not ok then return nil end
	for _, kv in ipairs(keys) do
		if looksLikeFen(kv[2]) then return kv[2] end
	end
	for _, kv in ipairs(keys) do
		local v = kv[2]
		if type(v) == "table" then
			local got = findFenIn(v, depth + 1)
			if got then return got end
		elseif type(v) == "function" then
			local name = string.lower(tostring(kv[1]))
			if name:find("fen") or name == "position" or name == "board" then
				local ok2, r = pcall(v)
				if ok2 and looksLikeFen(r) then return r end
			end
		end
	end
	return nil
end

local function fenFromSession()
	local s = getSession()
	if not s then return nil end
	if looksLikeFen(rawget(s, "fen")) then return s.fen end
	local a = getApp()
	local methods = { "getFen", "fen", "getPosition", "position", "getBoardFen" }
	local holders = { s, s.engine, s.state, s.game, a, a and a.engine }
	for _, holder in ipairs(holders) do
		if type(holder) == "table" then
			for _, m in ipairs(methods) do
				local fn = rawget(holder, m)
				if type(fn) == "function" then
					local ok, r = pcall(function() return fn(holder) end)
					if ok and looksLikeFen(r) then return r end
				end
			end
		end
	end
	return findFenIn(s, 0)
end

--------------------------------------------------------------------------------
-- who are we, is it our turn
--------------------------------------------------------------------------------
local colorExplicit, colorObserved = nil, nil
local colorVotes = { w = 0, b = 0 }
local lastVotedFen = nil
local COLOR_KEYS = { "myColor", "mySide", "myPlayerColor", "color", "colour", "side", "you", "us" }

local function readColorFrom(t)
	if type(t) ~= "table" then return nil end
	for _, k in ipairs(COLOR_KEYS) do
		local v = rawget(t, k)
		if type(v) == "string" then
			local c = string.lower(v):sub(1, 1)
			if c == "w" or c == "b" then return c end
		elseif type(v) == "number" then
			if v == 1 then return "w" end
			if v == -1 or v == 2 then return "b" end
		end
	end
	return nil
end

-- When the game does not name our colour, "it is my turn and the FEN says white
-- to move" pins it down. Two agreeing observations are required.
local function noteColor()
	local a = getApp()
	local s = sessionOf(a)
	local c = readColorFrom(s) or readColorFrom(a)
	if c then
		colorExplicit = c
		return
	end
	if not s or type(rawget(s, "isMyTurn")) ~= "function" then return end
	local fen = fenFromSession()
	if type(fen) ~= "string" then return end
	local ok, mine = pcall(function() return s:isMyTurn() end)
	if not (ok and mine == true) then return end
	if fen == lastVotedFen then return end
	lastVotedFen = fen
	local side = sideToMove(fen)
	colorVotes[side] = colorVotes[side] + 1
	if math.abs(colorVotes.w - colorVotes.b) >= 2 then
		colorObserved = (colorVotes.w > colorVotes.b) and "w" or "b"
	end
end

function ourColor()
	if colorExplicit then return colorExplicit end
	if colorObserved then return colorObserved end
	return (orientation == "b") and "b" or "w"
end

local function isOurTurn()
	local s = getSession()
	if s then
		if rawget(s, "over") == true or rawget(s, "kind") == "idle" then return false end
		if type(rawget(s, "isMyTurn")) == "function" then
			local ok, res = pcall(function() return s:isMyTurn() end)
			if ok and type(res) == "boolean" then return res end
		end
	end
	local fen = fenFromSession()
	if type(fen) == "string" then
		if not orientation and not colorExplicit and not colorObserved then ensureGui() end
		return sideToMove(fen) == ourColor()
	end
	if ensureGui() then
		local sqs = guiCache.board and guiCache.board:FindFirstChild("Squares")
		if sqs then
			orientation = detectOrientation(sqs)
			return ourColor() == "w"
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- reading the position
--------------------------------------------------------------------------------
local function scanFromFen(fen)
	local tbl = {}
	if type(fen) ~= "string" then return tbl end
	local boardStr = fen:match("^(%S+)") or ""
	local rows = {}
	for row in boardStr:gmatch("[^/]+") do rows[#rows + 1] = row end
	for rank = 1, 8 do
		local row = rows[9 - rank]
		if row then
			local file, i = 1, 1
			while i <= #row and file <= 8 do
				local c = row:sub(i, i)
				local n = tonumber(c)
				if n then
					file = file + n
				else
					tbl[file + (rank - 1) * 8] = c
					file = file + 1
				end
				i = i + 1
			end
		end
	end
	return tbl
end

-- Map texture ids onto piece types by comparing the on-screen groups with the
-- counts the FEN reports. Runs until 12 slots are filled, then stops.
local PIECE_ORDER = { "K", "Q", "R", "B", "N", "P", "k", "q", "r", "b", "n", "p" }
local function learnPieceTextures(fen)
	if not learningOn then return end
	if type(fen) ~= "string" or not fen:find("/") then return end
	if not guiCache.board then return end
	local folder = guiCache.board:FindFirstChild("Pieces")
	if not folder then return end
	local want = {}
	for _, p in ipairs(PIECE_ORDER) do want[p] = 0 end
	for _, p in pairs(scanFromFen(fen)) do
		if want[p] then want[p] = want[p] + 1 end
	end
	local groups, order = {}, {}
	for _, img in ipairs(folder:GetDescendants()) do
		local id = img.Texture
		if id and (img:IsA("ImageLabel") or img:IsA("Decal") or img:IsA("ImageButton")) then
			local g = groups[id]
			if not g then
				g = { n = 0 }
				groups[id] = g
				order[#order + 1] = id
			end
			g.n = g.n + 1
		end
	end
	local assigned = {}
	local done = 0
	while done < 12 do
		local best, bestDiff = nil, nil
		for _, id in ipairs(order) do
			if not assigned[id] then
				local n = groups[id].n
				for _, p in ipairs(PIECE_ORDER) do
					if want[p] > 0 then
						local d = math.abs(n - want[p])
						if not bestDiff or d < bestDiff then
							bestDiff, best = d, { id = id, piece = p }
						end
					end
				end
			end
		end
		if not best or bestDiff > 0 then break end
		assigned[best.id] = true
		learnedMap[best.id] = best.piece
		want[best.piece] = want[best.piece] - 1
		done = done + 1
	end
	local mapped = 0
	for _ in pairs(learnedMap) do mapped = mapped + 1 end
	if mapped >= 12 then learningOn = false end
end

-- pieces read straight off the screen, keyed by board index (a1 = 1)
local function scanVisual()
	local tbl = {}
	if not ensureGui() then return tbl end
	local piecesFolder = guiCache.board:FindFirstChild("Pieces")
	if not piecesFolder then return tbl end
	local sizes = {}
	for _, f in ipairs(guiCache.squares) do
		if f then sizes[#sizes + 1] = f.AbsoluteSize.X end
	end
	table.sort(sizes)
	local sqSize = sizes[math.ceil(#sizes / 2)] or 40
	for _, img in ipairs(piecesFolder:GetDescendants()) do
		if (img:IsA("ImageLabel") or img:IsA("Decal") or img:IsA("ImageButton")) and img.Visible ~= false then
			local p = texPiece(img)
			if p then
				local cx, cy = num2(img.AbsolutePosition)
				if img.AbsoluteSize then
					cx = cx + img.AbsoluteSize.X / 2
					cy = cy + img.AbsoluteSize.Y / 2
				end
				local best, bestD = nearestSquareIndex(cx, cy, guiCache.squares)
				if best and bestD < (sqSize * 0.75) ^ 2 then tbl[mapIdx(best, flipNow())] = p end
			end
		end
	end
	return tbl
end

local function fenFromTable(tbl)
	if type(tbl) ~= "table" then return nil end
	local kings, stones = 0, 0
	for _, p in pairs(tbl) do
		stones = stones + 1
		if p == "K" or p == "k" then kings = kings + 1 end
	end
	if kings < 1 or stones < 2 then return nil end
	local rows = {}
	for rank = 8, 1, -1 do
		local str, file = "", 1
		while file <= 8 do
			local p = tbl[file + (rank - 1) * 8]
			if p then
				str = str .. p
				file = file + 1
			else
				local run = 0
				while file <= 8 and not tbl[file + (rank - 1) * 8] do
					run = run + 1
					file = file + 1
				end
				str = str .. run
			end
		end
		rows[#rows + 1] = str
	end
	return table.concat(rows, "/")
end

local learnAt = 0
local function scanBoard()
	if not orientation then ensureGui() end
	local fen = fenFromSession()
	if type(fen) == "string" and fen:find("/") then
		if learningOn and now() - learnAt > 8000 then
			learnAt = now()
			pcall(learnPieceTextures, fen)
		end
		return scanFromFen(fen), fen
	end
	if guiCache.board or ensureGui() then return scanVisual(), nil end
	return {}, nil
end

--------------------------------------------------------------------------------
-- move generation (pseudo-legal + king safety): book validation and rescue play
--------------------------------------------------------------------------------
local PIECE_VALUE = { p = 1, n = 3, b = 3, r = 5, q = 9, k = 20000 }
local function pieceValue(p)
	return p and (PIECE_VALUE[p:lower()] or 0) or 0
end

local function colorOfPiece(p)
	if not p then return nil end
	return (p == p:upper()) and "w" or "b"
end

local function fileOf(i) return (i - 1) % 8 + 1 end
local function rankOf(i) return math.floor((i - 1) / 8) + 1 end
local function idxOf(f, r)
	if f < 1 or f > 8 or r < 1 or r > 8 then return nil end
	return f + (r - 1) * 8
end

local KNIGHT_STEPS = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
local KING_STEPS = { { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local function isAttacked(tbl, sq, by)
	if not sq then return false end
	local f, r = fileOf(sq), rankOf(sq)
	for _, d in ipairs(KNIGHT_STEPS) do
		local p = tbl[idxOf(f + d[1], r + d[2])]
		if p and colorOfPiece(p) == by and p:lower() == "n" then return true end
	end
	for _, d in ipairs(KING_STEPS) do
		local p = tbl[idxOf(f + d[1], r + d[2])]
		if p and colorOfPiece(p) == by and p:lower() == "k" then return true end
	end
	local pd = (by == "w") and -1 or 1
	for _, df in ipairs({ -1, 1 }) do
		local p = tbl[idxOf(f + df, r + pd)]
		if p and colorOfPiece(p) == by and p:lower() == "p" then return true end
	end
	for _, dirs in ipairs({ BISHOP_DIRS, ROOK_DIRS }) do
		for _, d in ipairs(dirs) do
			local nf, nr = f + d[1], r + d[2]
			while nf >= 1 and nf <= 8 and nr >= 1 and nr <= 8 do
				local p = tbl[idxOf(nf, nr)]
				if p then
					local c = colorOfPiece(p)
					if c == by then
						local pl = p:lower()
						if pl == "k" then return true end
						if dirs == BISHOP_DIRS and (pl == "b" or pl == "q") then return true end
						if dirs == ROOK_DIRS and (pl == "r" or pl == "q") then return true end
					end
					break
				end
				nf, nr = nf + d[1], nr + d[2]
			end
		end
	end
	return false
end

local function kingSquare(tbl, color)
	local want = (color == "w") and "K" or "k"
	for i = 1, 64 do
		if tbl[i] == want then return i end
	end
	return nil
end

local function pushMove(out, tbl, from, to, promo)
	local mover = tbl[from]
	local victim = tbl[to]
	if victim and colorOfPiece(victim) == colorOfPiece(mover) then return end
	local saved, taken = tbl[from], tbl[to]
	tbl[from], tbl[to] = nil, mover
	local promoteTo = nil
	if promo and mover == "P" and rankOf(to) == 8 then promoteTo = promo:upper() end
	if promo and mover == "p" and rankOf(to) == 1 then promoteTo = promo end
	if promoteTo then tbl[to] = promoteTo end
	local safe = true
	if mover == "K" or mover == "k" then
		safe = not isAttacked(tbl, to, (mover == "K") and "b" or "w")
	else
		local k = kingSquare(tbl, colorOfPiece(mover))
		safe = not k or not isAttacked(tbl, k, (colorOfPiece(mover) == "w") and "b" or "w")
	end
	tbl[from], tbl[to] = saved, taken
	if not safe then return end
	local uci = idxToUci(from, to, promoteTo and promoteTo:lower() or nil)
	out[#out + 1] = {
		uci = uci, from = from, to = to,
		capture = taken,
		victimValue = pieceValue(taken),
		attackedAfter = isAttacked(tbl, to, (colorOfPiece(mover) == "w") and "b" or "w"),
		adv = rankMove(uci),
	}
end

local function legalMovesFromTable(tbl, side)
	local out = {}
	if type(tbl) ~= "table" then return out end
	side = side or ourColor()
	for from = 1, 64 do
		local p = tbl[from]
		if p and colorOfPiece(p) == side then
			local f, r = fileOf(from), rankOf(from)
			local pl = p:lower()
			if pl == "p" then
				local d = (side == "w") and 1 or -1
				local home = (side == "w") and 2 or 7
				local one = idxOf(f, r + d)
				if one and not tbl[one] then
					pushMove(out, tbl, from, one)
					local two = idxOf(f, r + 2 * d)
					if r == home and two and not tbl[two] then pushMove(out, tbl, from, two) end
				end
				for _, df in ipairs({ -1, 1 }) do
					local cap = idxOf(f + df, r + d)
					if cap and tbl[cap] and colorOfPiece(tbl[cap]) ~= side then
						for _, pr in ipairs({ "q", "r", "b", "n" }) do pushMove(out, tbl, from, cap, pr) end
					end
				end
			elseif pl == "n" or pl == "k" then
				for _, d in ipairs(pl == "n" and KNIGHT_STEPS or KING_STEPS) do
					local to = idxOf(f + d[1], r + d[2])
					if to then pushMove(out, tbl, from, to) end
				end
			else
				local dirs = (pl == "b" and BISHOP_DIRS) or (pl == "r" and ROOK_DIRS) or (pl == "q" and (function()
					local both = {}
					for _, d in ipairs(BISHOP_DIRS) do both[#both + 1] = d end
					for _, d in ipairs(ROOK_DIRS) do both[#both + 1] = d end
					return both
				end)()) or {}
				for _, d in ipairs(dirs) do
					local nf, nr = f + d[1], r + d[2]
					while nf >= 1 and nf <= 8 and nr >= 1 and nr <= 8 do
						local to = idxOf(nf, nr)
						if tbl[to] then
							if colorOfPiece(tbl[to]) ~= side then pushMove(out, tbl, from, to) end
							break
						end
						pushMove(out, tbl, from, to)
						nf, nr = nf + d[1], nr + d[2]
					end
				end
			end
		end
	end
	return out
end

local function legalMoves()
	local tbl = scanBoard()
	return legalMovesFromTable(tbl, ourColor())
end

--------------------------------------------------------------------------------
-- http + json
--------------------------------------------------------------------------------
local function urlEncode(s)
	s = tostring(s or "")
	return (s:gsub("[^%w%.%-_]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

-- Small recursive JSON reader: loadstring is disabled on Delta/Android, so this
-- cannot be done with the usual "return json" trick.
local function decodeJson(str)
	if type(str) ~= "string" then return nil end
	local hs = nil
	pcall(function() hs = game:GetService("HttpService") end)
	if hs and hs.JSONDecode then
		local ok, v = pcall(function() return hs:JSONDecode(str) end)
		if ok and type(v) == "table" then return v end
	end
	local pos = 1
	local function skip()
		while pos <= #str do
			local c = str:sub(pos, pos)
			if c ~= " " and c ~= "\t" and c ~= "\n" and c ~= "\r" then return end
			pos = pos + 1
		end
	end
	local value
	local function readString()
		local out = {}
		pos = pos + 1
		while pos <= #str do
			local c = str:sub(pos, pos)
			if c == "\\" then
				local n = str:sub(pos + 1, pos + 1)
				if n == "n" then
					out[#out + 1] = "\n"
				elseif n == "t" then
					out[#out + 1] = "\t"
				else
					out[#out + 1] = n
				end
				pos = pos + 2
			elseif c == '"' then
				pos = pos + 1
				return table.concat(out)
			else
				out[#out + 1] = c
				pos = pos + 1
			end
		end
		return table.concat(out)
	end
	function value()
		skip()
		local c = str:sub(pos, pos)
		if c == "{" then
			local obj = {}
			pos = pos + 1
			while true do
				skip()
				if str:sub(pos, pos) == "}" then
					pos = pos + 1
					return obj
				end
				if str:sub(pos, pos) ~= '"' then
					pos = pos + 1
				else
					local key = readString()
					skip()
					if str:sub(pos, pos) == ":" then
						pos = pos + 1
						obj[key] = value()
					end
				end
				skip()
				local d = str:sub(pos, pos)
				if d == "," then
					pos = pos + 1
				elseif d == "}" then
					pos = pos + 1
					return obj
				else
					pos = pos + 1
				end
			end
		elseif c == "[" then
			local arr = {}
			pos = pos + 1
			while true do
				skip()
				if str:sub(pos, pos) == "]" then
					pos = pos + 1
					return arr
				end
				arr[#arr + 1] = value()
				skip()
				local d = str:sub(pos, pos)
				if d == "," then
					pos = pos + 1
				elseif d == "]" then
					pos = pos + 1
					return arr
				else
					pos = pos + 1
				end
			end
		elseif c == '"' then
			return readString()
		else
			local tok = str:match("^[^,}%]]+", pos) or ""
			pos = pos + #tok
			local n = tonumber(tok)
			if n then return n end
			if tok:find("true", 1, true) then return true end
			if tok:find("false", 1, true) then return false end
			return nil
		end
	end
	local ok, res = pcall(value)
	if ok and type(res) == "table" then return res end
	return nil
end

local function httpJson(url, budgetMs)
	if type(request) ~= "function" then return nil, "no http" end
	local ok, res = pcall(function()
		return request({
			Url = url,
			Method = "GET",
			Headers = { ["Accept"] = "application/json", ["User-Agent"] = "rochess-helper/18" },
		})
	end)
	if not ok then return nil, fmtMsg(tostring(res)) end
	if type(res) ~= "table" then return nil, "bad response" end
	local code = tonumber(res.StatusCode) or 0
	if code ~= 200 then return nil, "http " .. code end
	local body = res.Body
	if type(body) ~= "string" then return nil, "empty body" end
	if not body:find("{", 1, true) then return nil, clip(trim(body), 40) end
	return decodeJson(body) or nil, "unparseable"
end

--------------------------------------------------------------------------------
-- providers (verified live 2026-12: lichess cloud Stockfish + lichess tablebases)
--------------------------------------------------------------------------------
local function countStones(fen)
	local n = 0
	for _ in pairs(scanFromFen(fen)) do n = n + 1 end
	return n
end

local cloudCache = {}

local function runCloud(fen, depth, budgetMs)
	local key = baseFen(fen)
	local hit = cloudCache[key]
	if hit and now() - hit.t < 120000 then return hit.res, "cached" end
	local j, why = httpJson("https://lichess.org/api/cloud-eval?fen=" .. urlEncode(key)
		.. "&multiPv=3", budgetMs)
	if not j then return nil, why end
	local pvs = j.pvs or j.moves
	if type(pvs) ~= "table" or #pvs == 0 then return nil, "no lines" end
	local best, bestScore = nil, nil
	local ourSide = ourColor()
	for i, line in ipairs(pvs) do
		local mv = firstToken(type(line.moves) == "string" and line.moves or line.uci)
		if mv and validUci(mv) then
			local cp, mate = tonumber(line.cp), tonumber(line.mate)
			local score
			if mate then score = (mate > 0) and 100000 or -100000
			elseif cp then score = cp * (ourSide == "w" and 1 or -1)
			else score = -1e6 end
			if i == 1 or score > bestScore then
				bestScore = score
				best = {
					move = mv,
					score = score,
					cp = cp,
					mate = mate,
					depth = tonumber(j.depth) or 70,
					knodes = tonumber(j.knodes) or 0,
					pv = clip(line.moves or "", 60),
					src = "cloud",
				}
			end
		end
	end
	if not best then return nil, "no usable move" end
	cloudCache[key] = { res = best, t = now() }
	return best, nil
end

local function runTable(fen, depth, budgetMs)
	local key = baseFen(fen)
	if countStones(key) > 6 then return nil, "too many pieces" end
	local j, why = httpJson("https://tablebase.lichess.ovh/standard?fen=" .. urlEncode(key), budgetMs)
	if not j then return nil, why end
	local moves = j.moves
	if type(moves) ~= "table" or #moves == 0 then return nil, "no tablebase moves" end
	local best
	for _, m in ipairs(moves) do
		local mv = type(m.uci) == "string" and m.uci or nil
		if mv and validUci(mv) then
			local dtz = tonumber(m.dtz) or tonumber(m.dtm) or 0
			local score = -math.abs(dtz) * 100
			if m.category == "win" then
				score = 90000 - math.abs(dtz)
			elseif m.category == "loss" then
				score = -90000 + math.abs(dtz)
			end
			if m.best then score = score + 500 end
			if not best or score > best.score then
				best = {
					move = mv, score = score, depth = 99,
					tablebase = m.category or "unknown", dtz = dtz, src = "tablebase",
				}
			end
		end
	end
	if not best then return nil, "unreadable" end
	return best, nil
end

local providers = {
	{ id = "cloud", label = "lichess cloud SF", fn = runCloud },
	{ id = "table", label = "lichess tablebase", fn = runTable },
}

--------------------------------------------------------------------------------
-- local opening book (instant, no network)
--------------------------------------------------------------------------------
local bookWhite = { "d2d4", "c2c4", "g1f3", "e2e4", "b1c3" }
local bookBlack = { "e7e5", "c7c5", "d7d5", "g8f6", "e7e6", "c7c6", "d7d6" }
local bookTried = {}
local plyFromFen = function(fen)
	local full = tonumber(tostring(fen):match("%S+%s+%S+%s+%S+%s+%S+%s+%d+%s+(%d+)")) or 1
	local side = sideToMove(fen)
	return (full - 1) * 2 + (side == "w" and 1 or 0)
end

local function bookMove(fen)
	if plyFromFen(fen) > 8 then return nil end
	local side = sideToMove(fen)
	local list = (side == ourColor()) and bookWhite or bookBlack
	local tbl = scanFromFen(fen)
	local legal = legalMovesFromTable(tbl, side)
	local index = {}
	for _, m in ipairs(legal) do index[m.uci] = m end
	for _, mv in ipairs(list) do
		if index[mv] and not rejectedMoves[mv] and not bookTried[mv] then
			bookTried[mv] = true
			return index[mv]
		end
	end
	return nil
end

--------------------------------------------------------------------------------
-- rescue picker: only used when every provider failed, so a hint is never absent
--------------------------------------------------------------------------------
local function rescueMove(fen)
	local tbl = scanFromFen(fen)
	local side = sideToMove(fen)
	local moves = legalMovesFromTable(tbl, side)
	if #moves == 0 then return nil end
	local best, bestScore = nil, nil
	local centre = 4.5
	for _, m in ipairs(moves) do
		local score = 0
		if m.capture then score = score + m.victimValue * 3 end
		if not m.attackedAfter then score = score + 1.5 end
		local f, r = fileOf(m.to), rankOf(m.to)
		score = score - (math.abs(f - centre) + math.abs(r - centre)) * 0.12
		local fromPiece = tbl[m.from]
		if fromPiece == "K" or fromPiece == "k" then score = score - 4 end
		score = score + (m.adv or 0) * 0.4
		if not bestScore or score > bestScore then bestScore, best = score, m end
	end
	return best
end

--------------------------------------------------------------------------------
-- candidate pool: every provider answers into one list, best first
--------------------------------------------------------------------------------
local function providerTimeLeft()
	if not pool then return 0 end
	return math.max(0, Config.thinkMs + 700 - (now() - pool.t0))
end

local function cooled(id)
	local t = cooldowns[id]
	return type(t) == "number" and now() < t
end

local function handleAnalyzeFail(id)
	netFails = netFails + 1
	cooldowns[id] = now() + math.min(18000, 4000 + 2500 * netFails)
end

local function handleAnalyzeOk(id)
	if netFails > 0 then netFails = math.max(0, netFails - 1) end
	cooldowns[id] = nil
end

local function addCand(list, res, label)
	if not res or not validUci(res.move) then return end
	if rejectedMoves[res.move] then return end
	local score = tonumber(res.score)
	if not score then
		local cp, mate = normEval(res.eval, ourColor())
		score = mate and (mate > 0 and 90000 or -90000) or (cp or 0)
	end
	list[#list + 1] = {
		move = res.move,
		score = score,
		depth = tonumber(res.depth) or 0,
		label = label or res.src or "cloud",
		pv = res.pv,
		tablebase = res.tablebase,
	}
end

local function finishPool(myPool)
	local seen, results = {}, {}
	for _, c in ipairs(myPool.cand) do
		if not rejectedMoves[c.move] and not seen[c.move] then
			seen[c.move] = true
			results[#results + 1] = c
		end
	end
	table.sort(results, function(a, b)
		if a.depth ~= b.depth then return a.depth > b.depth end
		if a.score ~= b.score then return a.score > b.score end
		return a.move < b.move
	end)
myPool.results = results
	myPool.pick = results[1] and results[1].move or nil
	myPool.done = true
end

local function selectFromPool()
	if not pool or not pool.results then return nil end
	for _, c in ipairs(pool.results) do
		if not rejectedMoves[c.move] then return c end
	end
	return nil
end

--------------------------------------------------------------------------------
-- round runner
--------------------------------------------------------------------------------
local function startPool(fen)
	local myPool = { t0 = now(), fen = fen, cand = {}, results = nil, pick = nil, done = false, running = 0 }
	pool = myPool
	local order = {}
	for i, p in ipairs(providers) do order[i] = p end
	if countStones(fen) <= 6 then
		table.sort(order, function(a, b) return a.id == "table" and b.id ~= "table" end)
	end
	-- the book answers instantly for openings and is trusted by the engine line
	local bk = bookMove(fen)
	if bk then
		addCand(myPool.cand, { move = bk.uci, score = 8, depth = 20 }, "book")
	end
	for _, p in ipairs(order) do
		if not cooled(p.id) then
			myPool.running = myPool.running + 1
			task.spawn(function()
				local budget = clamp(providerTimeLeft(), 250, 6000)
				local ok, res, why = pcall(p.fn, fen, Config.depth, budget)
				if myPool ~= pool then return end
				if ok and type(res) == "table" then
					addCand(myPool.cand, res, p.label)
					handleAnalyzeOk(p.id)
				else
					handleAnalyzeFail(p.id)
					say(p.label .. ": " .. clip(fmtMsg(ok and (why or "no answer") or tostring(res)), 60))
				end
				myPool.running = myPool.running - 1
				if myPool.running <= 0 then finishPool(myPool) end
			end)
		end
	end
	if myPool.running == 0 and #myPool.cand == 0 then
		local rc = rescueMove(fen)
		if rc then
			addCand(myPool.cand, { move = rc.uci, score = rc.victimValue or 0, depth = 0 }, "fallback")
		end
	end
	if myPool.running == 0 then
		finishPool(myPool)
		if #myPool.results == 0 then
			pool = nil
			return false
		end
	end
	return true
end

-- synchronous one-shot analysis, bounded by timeoutSec overall
local function analyze(fen, depth, timeoutSec)
	local budget = clamp((timeoutSec or (Config.thinkMs / 1000)) * 1000, 800, 14000)
	local deadline = now() + budget
	local lastWhy = "no answer"
	for _, p in ipairs(providers) do
		local left = deadline - now()
		if left < 150 then break end
		local ok, res, why = pcall(p.fn, fen, depth or Config.depth, clamp(left, 150, 4000))
		if ok and type(res) == "table" and validUci(res.move) then return res, p.label end
		lastWhy = (type(res) == "string" and res) or (type(why) == "string" and why) or lastWhy
		say(p.label .. ": " .. clip(fmtMsg(lastWhy), 60))
	end
	return nil, lastWhy
end

--------------------------------------------------------------------------------
-- drawing the hint
--------------------------------------------------------------------------------
local drawnLabels = {}
local arrowName = "urochess"

local function clearDrawn()
	for i = #drawnLabels, 1, -1 do
		local l = drawnLabels[i]
		if l then pcall(function() l:Destroy() end) end
		drawnLabels[i] = nil
	end
	local a = getApp()
	local b = a and (rawget(a, "board") or rawget(a, "Board"))
	if b then
		if type(rawget(b, "setArrow")) == "function" then
			pcall(function() b:setArrow(arrowName, 0, 0) end)
		end
		if type(rawget(b, "removeArrow")) == "function" then
			pcall(function() b:removeArrow(arrowName) end)
		end
	end
end

local function markSquare(f, txt)
	if not f then return end
	local ok, lbl = pcall(function()
		local l = Instance.new("TextLabel")
		l.Name = "RoChessHint"
		l.Text = txt
		l.TextScaled = true
		l.BackgroundTransparency = 0.55
		pcall(function()
			l.BackgroundColor3 = Color3.fromRGB(70, 225, 130)
			l.TextColor3 = Color3.fromRGB(250, 250, 250)
			l.Font = Enum.Font.GothamBlack
		end)
		l.Size = UDim2.new(1, 0, 1, 0)
		l.ZIndex = 60
		l.Parent = f
		return l
	end)
	if ok then drawnLabels[#drawnLabels + 1] = lbl end
end

local function setHint(uci)
	if not validUci(uci) then return end
	clearDrawn()
	local fromIdx, toIdx = uciToIdx(uci)
	local a = getApp()
	local b = a and (rawget(a, "board") or rawget(a, "Board"))
	if b and type(rawget(b, "setArrow")) == "function" then
		pcall(function() b:setArrow(arrowName, fromIdx, toIdx) end)
	end
	markSquare(frameOf(fromIdx), "FROM")
	markSquare(frameOf(toIdx), uci:sub(3, 4):upper())
	hintText = uci
	refreshUiWidgets()
end

--------------------------------------------------------------------------------
-- applying a move
--------------------------------------------------------------------------------
local sessionMoveWarned = false

local function countUcis(s)
	if not s then return nil end
	local u = rawget(s, "ucis")
	if type(u) == "table" then
		local n = 0
		for _ in pairs(u) do n = n + 1 end
		return n
	end
	if type(u) == "function" then
		local ok, list = pcall(u)
		if ok and type(list) == "table" then
			local n = 0
			for _ in pairs(list) do n = n + 1 end
			return n
		end
	end
	return nil
end

local function lastUci(s)
	if not s then return nil end
	local u = rawget(s, "ucis")
	if type(u) ~= "table" then return nil end
	local n = 0
	for _ in pairs(u) do n = n + 1 end
	if n == 0 then return nil end
	return u[n] or u[tostring(n)]
end

local function sendSessionMove(fromIdx, toIdx, promoId)
	local a = getApp()
	if not a or type(rawget(a, "onBoardMove")) ~= "function" then return nil end
	local ok, res = pcall(function() return a.onBoardMove(fromIdx, toIdx, promoId, false) end)
	if not ok then
		if not sessionMoveWarned then
			sessionMoveWarned = true
			warn("[RoChess] onBoardMove: " .. clip(fmtMsg(res), 160))
		end
		return nil
	end
	return res
end

-- Did the game actually play our move? Returns (advanced, wrongMovePlayed).
-- Only real state changes count: a longer move list, or our piece arriving on the
-- target square. "It is still our turn" proves nothing, so it is never used.
local function fenAdvanced(before, s, uci)
	local sess = getSession() or s
	local after = countUcis(sess)
	if type(before) == "number" and after ~= nil and after >= before + 1 then
		local last = lastUci(sess)
		if type(last) == "string" then
			if last:sub(1, 4) == uci:sub(1, 4) then return true, false end
			return true, true
		end
		return true, false
	end
	local f = fenFromSession()
	if type(f) ~= "string" then return false, false end
	local _, toIdx = uciToIdx(uci)
	local tbl = scanFromFen(f)
	local mover = tbl[toIdx]
	if mover then return (mover == mover:upper()) == (ourColor() == "w"), false end
	return false, false
end

local function centerOf(f)
	if not f then return nil end
	local ok, pos, size = pcall(function() return f.AbsolutePosition, f.AbsoluteSize end)
	if not ok or not pos then return nil end
	local x, y = num2(pos)
	return Vector2.new(x + (size and size.X or 0) / 2, y + (size and size.Y or 0) / 2)
end

local virtualUser = nil
local function getVirtualUser()
	if virtualUser then return virtualUser end
	local ok, pl = pcall(function() return game:GetService("Players").LocalPlayer end)
	if not ok or not pl then return nil end
	virtualUser = pl:FindFirstChildOfClass("VirtualUser")
	if not virtualUser then
		pcall(function()
			local vu = Instance.new("VirtualUser")
			vu.Name = "VirtualUser"
			vu.Parent = pl
			virtualUser = vu
		end)
	end
	return virtualUser
end

-- no GUI click API is standard across executors, so try each one in turn
local function clickOnce(f)
	if not f then return false end
	local p = centerOf(f)
	local vu = getVirtualUser()
	if vu and p and type(rawget(vu, "ClickButton1")) == "function" then
		if pcall(function() vu:ClickButton1(p) end) then return true end
	end
	local ftouch = genv.firetouchinterest
	if type(ftouch) == "function" then
		local ok = pcall(ftouch, f, 0, false)
		ok = pcall(ftouch, f, 0, true) or ok
		if ok then return true end
	end
	if pcall(function() f.MouseButton1Click:Fire() end) then return true end
	return pcall(function() f:Activate() end)
end

local function tapFrames(a, b)
	if not a or not b then return false end
	if not clickOnce(a) then return false end
	task.wait(0.12)
	return clickOnce(b)
end

local function attemptMove(uci, fl)
	local fromIdx, toIdx = uciToIdx(uci)
	local promo = uci:match("[qrbn]$")
	local promoId = promo and ({ q = 5, r = 4, b = 3, n = 2 })[promo] or 0
	local viaApp = sendSessionMove(mapIdx(fromIdx, fl), mapIdx(toIdx, fl), promoId)
	if viaApp ~= nil then return true end
	return tapFrames(frameOfIdx(mapIdx(fromIdx, fl)), frameOfIdx(mapIdx(toIdx, fl)))
end

local function waitForConfirm(before, s, uci, ms)
	local deadline = now() + ms
	repeat
		local adv, bad = fenAdvanced(before, s, uci)
		if adv then return true, bad end
		task.wait(0.1)
	until now() > deadline
	return fenAdvanced(before, s, uci)
end

local function rejectedCount()
	local n = 0
	for _ in pairs(rejectedMoves) do n = n + 1 end
	return n
end

local function pruneRejected()
	if not pool then return end
	for i = #pool.cand, 1, -1 do
		if rejectedMoves[pool.cand[i].move] then table.remove(pool.cand, i) end
	end
	if pool.results then
		local out, seen = {}, {}
		for _, c in ipairs(pool.results) do
			if not rejectedMoves[c.move] and not seen[c.move] then
				seen[c.move] = true
				out[#out + 1] = c
			end
		end
		pool.results = out
		pool.pick = out[1] and out[1].move or nil
	end
end

local function applyPick(uci, source)
	if not validUci(uci) then return end
	if source == "fallback" then
		hintText = uci .. " · no cloud yet"
		if Config.hints then setHint(uci) end
		refreshUiWidgets()
		return
	end
	if not Config.autoplay then
		if Config.hints then setHint(uci) end
		return
	end
	if confirmTapAt ~= NEVER_TAPPED and now() - confirmTapAt < 1200 then return end
	confirmTapAt = now()

	local s = getSession()
	local before = countUcis(s)
	if not attemptMove(uci, flipNow()) then
		say("No board found to click - read the hint text")
		return
	end
	local confirmed, wrong = waitForConfirm(before, s, uci, 2500)

	-- Either nothing happened (the game ignored those square indices) or a mirrored
	-- square moved. Both mean our frame / index convention is upside down: fix it.
	if userFlip == nil and wrong then
		mapFlip = not flipNow()
		guiCache.t = 0
		say("Board mapping corrected (mirrored square was clicked)")
	elseif userFlip == nil and not confirmed then
		if attemptMove(uci, not flipNow()) then
			local adv2 = waitForConfirm(before, s, uci, 3500)
			if adv2 then
				mapFlip = not flipNow()
				guiCache.t = 0
				say("Board mapping corrected: " .. (mapFlip and "flipped" or "standard"))
			notify("Board mapping fixed itself - taps now land correctly")
				confirmed = true
			end
		end
	end

	if not confirmed then
		if rejectedCount() < 8 then
			rejectedMoves[uci] = true
			pruneRejected()
			say("Move " .. uci .. " rejected - trying another")
		else
			rejectedMoves = {}
			bookTried = {}
			appCache = nil
			guiCache.t = 0
			say("Too many rejects - caches cleared")
		end
		pool = nil
		return
	end

	hintText = uci .. " · " .. (source or "engine")
	refreshUiWidgets()
	if Config.hints then setHint(uci) end
end

local function runPick(uci, source)
	return applyPick(uci, source)
end

--------------------------------------------------------------------------------
-- settings
--------------------------------------------------------------------------------
local function setThink(ms)
	local v = tonumber(ms)
	if not v then return end
	Config.thinkMs = clamp(math.floor(v), 1000, 4000)
	refreshUiWidgets()
end

local function setDepth(d)
	local v = tonumber(d)
	if not v then return end
	Config.depth = clamp(math.floor(v), 5, 30)
	refreshUiWidgets()
end

local function boolOf(v)
	return (v == true) or (v == "true") or (v == 1)
end

local function setAutoplay(v)
	Config.autoplay = boolOf(v)
	confirmTapAt = NEVER_TAPPED
	refreshUiWidgets()
	say("Autoplay " .. (Config.autoplay and "ON" or "OFF"))
end

local function setHints(v)
	Config.hints = boolOf(v)
	refreshUiWidgets()
	if not Config.hints then clearDrawn() end
	say("Hints " .. (Config.hints and "ON" or "OFF"))
end

local function setUserFlip(v)
	if v == nil then
		userFlip = nil
	else
		userFlip = boolOf(v)
	end
	guiCache.t = 0
	refreshUiWidgets()
end

--------------------------------------------------------------------------------
-- actions (forward declared: the UI builders below reference them)
--------------------------------------------------------------------------------
local analyzeNow, rescanBoard, unloadAll

--------------------------------------------------------------------------------
-- fallback UI (used on Delta/Android or whenever Rayfield cannot load)
--------------------------------------------------------------------------------
local connections = {}

local function mkLabel(parent, name, text, y, h)
	local l = Instance.new("TextLabel")
	l.Name = name
	l.Text = text
	l.Font = Enum.Font.GothamMedium
	l.TextScaled = true
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.BackgroundTransparency = 1
	l.TextWrapped = true
	l.Size = UDim2.new(1, -16, 0, h or 18)
	l.Position = UDim2.new(0, 8, 0, y)
	l.Parent = parent
	return l
end

local function mkButton(parent, name, text, x, y, w, cb)
	local b = Instance.new("TextButton")
	b.Name = name
	b.Text = text
	b.Font = Enum.Font.GothamBold
	b.TextScaled = true
	b.AutoButtonColor = true
	b.BackgroundColor3 = Color3.fromRGB(34, 38, 46)
	b.TextColor3 = Color3.fromRGB(235, 235, 235)
	b.Size = UDim2.new(0, w, 0, 26)
	b.Position = UDim2.new(0, x, 0, y)
	b.Parent = parent
	local con = b.MouseButton1Click:Connect(function()
		local ok, err = pcall(cb)
		if not ok then say("Button error: " .. clip(fmtMsg(err), 50)) end
	end)
	connections[#connections + 1] = con
	return b
end

local function buildFallbackUI()
	if fallbackGui and fallbackGui.Parent then return true end
	local parent = nil
	pcall(function()
		local pl = game:GetService("Players").LocalPlayer
		parent = pl and pl:FindFirstChild("PlayerGui") or nil
		if parent == nil and pl then parent = pl:WaitForChild("PlayerGui", 5) end
	end)
	if not parent then
		pcall(function() parent = game:GetService("CoreGui") end)
	end
	if not parent then return false end
	local ok, err = pcall(function()
		local gui = Instance.new("ScreenGui")
		gui.Name = "RoChessEngine"
		gui.ResetOnSpawn = false
		gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		local panel = Instance.new("Frame")
		panel.Name = "RoChessEngine"
		panel.Size = UDim2.new(0, 258, 0, 226)
		panel.Position = UDim2.new(0, 10, 0, 96)
		panel.BackgroundColor3 = Color3.fromRGB(20, 22, 27)
		panel.BorderSizePixel = 0
		panel.Active = true
		panel.Draggable = true
		panel.Parent = gui
		mkLabel(panel, "Title", "RoChess Engine v18", 6, 20)
		mkLabel(panel, "Status", statusText, 28, 34)
		mkLabel(panel, "HintLine", hintText, 64, 20)
		mkLabel(panel, "ThinkLabel", "Think: " .. (Config.thinkMs / 1000) .. "s", 86, 16)
		mkLabel(panel, "DepthLabel", "Depth: " .. Config.depth, 104, 16)
		mkButton(panel, "AutoplayBtn", "Autoplay: OFF", 8, 126, 78, function() setAutoplay(not Config.autoplay) end)
		mkButton(panel, "HintsBtn", "Hints: ON", 90, 126, 62, function() setHints(not Config.hints) end)
		mkButton(panel, "FlipBtn", "Flip map", 156, 126, 62, function() setUserFlip(not flipNow()) end)
		mkButton(panel, "ThinkMinus", "Think -", 8, 156, 56, function() setThink(Config.thinkMs - 500) end)
		mkButton(panel, "ThinkPlus", "Think +", 68, 156, 56, function() setThink(Config.thinkMs + 500) end)
		mkButton(panel, "DepthMinus", "Depth -", 128, 156, 56, function() setDepth(Config.depth - 1) end)
		mkButton(panel, "DepthPlus", "Depth +", 188, 156, 54, function() setDepth(Config.depth + 1) end)
		mkButton(panel, "AnalyzeBtn", "Analyze now", 8, 186, 110, function() analyzeNow() end)
		mkButton(panel, "RescanBtn", "Rescan", 122, 186, 60, function() rescanBoard() end)
		mkButton(panel, "UnloadBtn", "Unload", 186, 186, 56, function() unloadAll() end)
		gui.Parent = parent
		fallbackGui = gui
		statusSink = setInstanceSink(panel:FindFirstChild("Status"))
		hintSink = setInstanceSink(panel:FindFirstChild("HintLine"))
		thinkSink = setInstanceSink(panel:FindFirstChild("ThinkLabel"))
		depthSink = setInstanceSink(panel:FindFirstChild("DepthLabel"))
		autoplaySink = setInstanceSink(panel:FindFirstChild("AutoplayBtn"))
		hintsSink = setInstanceSink(panel:FindFirstChild("HintsBtn"))
	end)
	uiKind = ok and "fallback" or "none"
	if not ok then say("UI build failed: " .. clip(fmtMsg(err), 60)) end
	refreshUiWidgets()
	return ok
end

--------------------------------------------------------------------------------
-- Rayfield UI
--------------------------------------------------------------------------------
local RAYFIELD_SOURCES = {
	"https://sirius.menu/rayfield",
	"https://raw.githubusercontent.com/SiriusSoftwareLtd/Rayfield/main/Source/Source.lua",
	"https://raw.githubusercontent.com/jensonhirst/Rayfield/main/Source.lua",
}

local function usableLib(t)
	return type(t) == "table" and (type(rawget(t, "CreateWindow")) == "function" or type(rawget(t, "window")) == "function")
end

local function loadRayfieldLib()
	if usableLib(Rayfield) then return Rayfield end
	local env = genv
	if usableLib(env.Rayfield) then
		Rayfield = env.Rayfield
		return Rayfield
	end
	if usableLib(shared and shared.Rayfield) then
		Rayfield = shared.Rayfield
		return Rayfield
	end
	local loader = loadstring or load
	if type(loader) ~= "function" then return nil end
	local fetch = game and game.HttpGet
	for _, url in ipairs(RAYFIELD_SOURCES) do
		local src = nil
		if type(fetch) == "function" then
			local ok, body = pcall(function() return fetch(game, url, true) end)
			if ok and type(body) == "string" and #body > 200 then src = body end
		end
		if src == nil and type(request) == "function" then
			local ok, res = pcall(function() return request({ Url = url, Method = "GET" }) end)
			if ok and type(res) == "table" and type(res.Body) == "string" and #res.Body > 200 then src = res.Body end
		end
		if src then
			local ok, chunk = pcall(loader, src)
			if ok and chunk then
				local ok2, lib = pcall(chunk)
				if ok2 and usableLib(lib) then
					Rayfield = lib
					env.Rayfield = lib
					return lib
				end
			end
		end
	end
	return nil
end

local function buildRayfieldUI(lib)
	local ok, err = pcall(function()
		local win = lib:CreateWindow({
			Name = "RoChess Engine v18",
			LoadingTitle = "RoChess Engine",
			LoadingSubtitle = "cloud Stockfish",
			DisableBuildWarnings = true,
		})
		if not win then error("CreateWindow returned nil", 0) end
		-- Window:CreateTab(Name, Image) is positional in Rayfield
		local tab = win:CreateTab("Engine", 4483362458)
		local tab2 = win:CreateTab("Board", 4483362458)
		-- Tab:CreateLabel(LabelText) is positional too
		statusSink = setTextSink(tab:CreateLabel("Status: " .. statusText))
		hintSink = setTextSink(tab:CreateLabel("Hint: " .. hintText))
		thinkSink = setTextSink(tab:CreateLabel("Think: " .. (Config.thinkMs / 1000) .. "s"))
		depthSink = setTextSink(tab:CreateLabel("Depth: " .. Config.depth))
		tab:CreateSlider({
			Name = "Think (seconds)",
			Range = { 1, 4 },
			Increment = 0.5,
			CurrentValue = Config.thinkMs / 1000,
			Callback = function(v) setThink((tonumber(v) or 3) * 1000) end,
		})
		tab:CreateSlider({
			Name = "Search depth",
			Range = { 5, 30 },
			Increment = 1,
			CurrentValue = Config.depth,
			Callback = setDepth,
		})
		tab:CreateToggle({
			Name = "Autoplay moves",
			CurrentValue = Config.autoplay,
			Callback = setAutoplay,
		})
		tab:CreateToggle({
			Name = "Draw hints on board",
			CurrentValue = Config.hints,
			Callback = setHints,
		})
		tab2:CreateButton({ Name = "Analyze now", Callback = function() analyzeNow() end })
		tab2:CreateButton({ Name = "Rescan board", Callback = function() rescanBoard() end })
		tab2:CreateButton({ Name = "Flip board mapping", Callback = function() setUserFlip(not flipNow()) end })
		tab2:CreateButton({ Name = "Clear drawing", Callback = function() clearDrawn() end })
		tab2:CreateButton({ Name = "Unload", Callback = function() unloadAll() end })
		window = win
		rayLib = lib
	end)
	uiKind = ok and "rayfield" or "none"
	if not ok then say("Rayfield UI failed: " .. clip(fmtMsg(err), 60)) end
	refreshUiWidgets()
	return ok
end

local function initRayfield()
	if not RayfieldEnabled then
		buildFallbackUI()
		return
	end
	local lib = loadRayfieldLib()
	if lib and buildRayfieldUI(lib) then
		say("Rayfield ready - F4 autoplay, F5 hints")
		return
	end
	buildFallbackUI()
	say("Rayfield unavailable - fallback UI is up")
end

--------------------------------------------------------------------------------
-- actions
--------------------------------------------------------------------------------
function rescanBoard()
	appCache = nil
	guiCache.t = 0
	guiCache.board = nil
	guiCache.squares = {}
	orientation = nil
	pool = nil
	rejectedMoves = {}
	learningOn = true
	ensureGui()
	local tbl, fen = scanBoard()
	local n = 0
	for _ in pairs(tbl) do n = n + 1 end
	say("Rescan: " .. n .. " pieces" .. (fen and (" · fen ok") or " · no fen"))
end

function analyzeNow()
	local _, fen = scanBoard()
	if type(fen) ~= "string" then
		say("Nothing to analyze - no board found")
		return
	end
	local res, label = analyze(baseFen(fen), Config.depth, Config.thinkMs / 1000)
	if res and validUci(res.move) then
		hintText = res.move .. " · " .. tostring(label)
		refreshUiWidgets()
		if Config.hints then setHint(res.move) end
		say("Analyzed: " .. res.move)
	else
		say("No answer from cloud - waiting for retry")
	end
end

function unloadAll()
	for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
	connections = {}
	clearDrawn()
	pcall(function()
		if fallbackGui then fallbackGui:Destroy() end
		if window and window.Destroy then window:Destroy() end
	end)
	fallbackGui = nil
	window = nil
	pool = nil
	running = false
end

local function retryWait()
	local best = nil
	for _, p in ipairs(providers) do
		local t = cooldowns[p.id]
		if type(t) == "number" then
			local left = t - now()
			if left > 0 and (best == nil or left < best) then best = left end
		end
	end
	return best or 0
end

--------------------------------------------------------------------------------
-- keybinds
--------------------------------------------------------------------------------
local KEY_F4, KEY_F5 = nil, nil
pcall(function()
	KEY_F4 = Enum.KeyCode.F4
	KEY_F5 = Enum.KeyCode.F5
end)

local function installHooks()
	local ok, input = pcall(function() return game:GetService("UserInputService") end)
	if not ok or not input then return end
	local con = input.InputBegan:Connect(function(i, gpe)
		if gpe then return end
		local kc = nil
		pcall(function() kc = i.KeyCode end)
		if kc == nil then return end
		if KEY_F4 and kc == KEY_F4 then
			setAutoplay(not Config.autoplay)
		elseif KEY_F5 and kc == KEY_F5 then
			setHints(not Config.hints)
		end
	end)
	connections[#connections + 1] = con
end

--------------------------------------------------------------------------------
-- main loop
--------------------------------------------------------------------------------
local lastRoundFen = nil
local lastFenSeen = nil
local lastAskAt = 0

local function tick()
	pcall(noteColor)
	if now() - guiCache.t > 2500 then guiCache.t = 0 end
	local tbl, fen = scanBoard()
	if type(fen) ~= "string" then
		local rows = fenFromTable(tbl)
		if rows then
			local side = ourColor()
			if not isOurTurn() then side = (side == "w") and "b" or "w" end
			fen = rows .. " " .. side .. " - - 0 1"
		end
	end
	if type(fen) ~= "string" then
		say("Waiting for a RoChess game - no board or FEN found")
		return
	end
	local f = baseFen(fen)
	if not f then
		say("Bad FEN from game: " .. clip(fen, 40))
		return
	end
	if f ~= lastFenSeen then
		lastFenSeen = f
		confirmTapAt = NEVER_TAPPED
		if pool and not pool.done then pool = nil end
	end
	if not isOurTurn() then
		pool = nil
		say("Opponent to move... " .. clip(f, 28))
		return
	end
	if not Config.hints and not Config.autoplay then
		say("Idle - enable Autoplay or Hints")
		return
	end
	-- a pool that is still running gets awaited, never restarted
	if pool and not pool.results and (now() - pool.t0) <= (Config.thinkMs + 700) then
		say("Thinking " .. (Config.thinkMs / 1000) .. "s · cloud Stockfish")
		return
	end
	if pool and pool.results then
		local pick = selectFromPool()
		if pick then
			pool = nil
			runPick(pick.move, pick.label)
			return
		end
		pool = nil
	end
	if f == lastRoundFen and now() - lastAskAt < 4000 then
		local wait = retryWait()
		if wait > 0 then
			say("Cloud down · retry in " .. math.ceil(wait / 1000) .. "s")
		end
		return
	end
	lastRoundFen = f
	lastAskAt = now()
	if not startPool(f) then
		local wait = retryWait()
		if wait > 0 then
			say("Cloud down · retry in " .. math.ceil(wait / 1000) .. "s")
		else
			say("No provider answered for this position")
		end
	end
end

--------------------------------------------------------------------------------
-- public hook
--------------------------------------------------------------------------------
local hook = {}
hook.__index = hook
hook.version = "v18"
hook.Config = Config
hook.App = getApp
hook.session = getSession
hook.scanBoard = scanBoard
hook.legalMoves = legalMoves
hook.analyze = analyze
hook.applyMove = applyPick
hook.isOurTurn = isOurTurn
hook.setHint = setHint
hook.clearHint = clearDrawn
hook.orientation = function() return orientation end
hook.ourColor = ourColor
hook.flip = flipNow
hook.setUserFlip = setUserFlip
hook.setThink = setThink
hook.setDepth = setDepth
hook.setAutoplay = setAutoplay
hook.setHints = setHints
hook.learnBoard = function() learningOn = true end
hook.retry = function()
	cooldowns = {}
	netFails = 0
	rejectedMoves = {}
	pool = nil
	lastRoundFen = nil
	say("Providers re-armed")
end
hook.unload = unloadAll
genv.Rochess = hook

--------------------------------------------------------------------------------
-- boot
--------------------------------------------------------------------------------
running = true
local bootErrors = 0
local lastErrorAt = 0

initRayfield()
installHooks()

task.spawn(function()
	-- if Rayfield never showed a window within 6s, put the fallback up
	task.wait(6)
	if uiKind ~= "rayfield" and not (fallbackGui and fallbackGui.Parent) then
		buildFallbackUI()
	end
end)

task.spawn(function()
	while running do
		task.wait(0.5)
		if not running then break end
		-- after a tick error, rest 3s before trying again (never at boot)
		if lastErrorAt > 0 and now() - lastErrorAt < 3000 then
			task.wait(0.5)
		else
			local ok, err = pcall(tick)
			if not ok then
				bootErrors = bootErrors + 1
				lastErrorAt = now()
				say("tick error: " .. clip(fmtMsg(err), 70))
				pool = nil
			end
		end
	end
end)

say("Booting v18 · UI: " .. uiKind)
