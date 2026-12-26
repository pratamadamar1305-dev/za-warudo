--[[
RoChess Engine v18 - Roblox / Delta / Android executor script (RoChess!)
Cloud Stockfish through the two free endpoints that are actually alive today
(checked 2026-12-21): lichess cloud eval (Stockfish, cached lines up to depth 75)
and the lichess tablebase server (perfect play, 6 pieces or fewer). The old
chess-api.com / stockfish.online / chessdb.cn hosts are dead, so they are gone
instead of silently failing every round.

v18.1 - the "no hint + Callback Error" report:
  * Luau's rawget() only accepts TABLES. On a real Instance it raises
    "invalid argument #1 to 'rawget' (table expected, got Instance)". The script
    called it on ReplicatedStorage children, the board's pieces, a Rayfield
    label's parent and VirtualUser, so getApp() died on the very first tick: no
    position was ever read (no hint) and any button that touched the game threw
    straight back into Rayfield, which rewrites the element to "Callback Error".
    All foreign reads now go through prop()/isA()/callM(), which answer nil.
  * AbsolutePosition is a UDim2 (userdata), not a table. num2() tested
    type(v) == "table", so every square reported (0, 0): the visual board scan
    found nothing and the click fallback could only ever tap one square. It now
    reads UDim.Offset / Vector2 / table stubs alike.
  * require()'s metatable is no longer rewritten globally to smuggle
    clonefunction through - that breaks require for every other script running.
  * No UI callback can escape any more, so "Callback Error" is impossible; the
    real reason is written to the status label instead ("Analyze failed: ...").
  * Status and hint text is pure ASCII now (Roblox fonts and executor consoles
    rendered the separator as "??").
  * "You play White / Black / Auto-detect" added to both UIs: if a build exposes
    no colour and the board cannot prove one, the turn gate used to sit on "Not
    your turn" forever and never produced a hint. The status line now also shows
    the colour it assumed, so a wrong guess is visible instead of silent.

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
  * Board square numbering is self-calibrated: if a tap is ignored or lands on the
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

local unpackv = table.unpack or unpack

--------------------------------------------------------------------------------
-- safe access to foreign objects
-- Luau's rawget / next / pairs / ipairs accept ONLY real tables and otherwise
-- raise "invalid argument #1 to 'rawget' (table expected, got Instance)".
-- Reading a property an Instance does not have, or calling a method a copy of the
-- game dropped, can throw as well. Every read of the game's own objects (the App
-- table, sessions, Instances, ModuleScripts, VirtualUser) therefore goes through
-- prop / isA / callM below, which answer nil instead of killing the round.
-- v18.1: rawget(Instance, ...) in getApp() was why no hint ever appeared and why
-- Rayfield replaced the clicked button with the text "Callback Error".
--------------------------------------------------------------------------------
local function isObject(v)
	local t = type(v)
	return t == "table" or t == "userdata"
end

-- raw value if there is one, else the metamember / property, else nil; never throws
local function prop(obj, key)
	if obj == nil or key == nil then return nil end
	local ok, rawv = pcall(rawget, obj, key)
	if ok and rawv ~= nil then return rawv end
	local ok2, val = pcall(function() return obj[key] end)
	if ok2 then return val end
	return nil
end

local function isA(obj, cls)
	local fn = prop(obj, "IsA")
	if type(fn) ~= "function" then return false end
	local ok, res = pcall(function() return fn(obj, cls) end)
	return ok and res == true
end

local function callM(obj, key, ...)
	local fn = prop(obj, key)
	if type(fn) ~= "function" then return false, nil end
	-- named into a table first: Lua/Luau forbid '...' inside the nested closure
	local args = { ... }
	local res = { pcall(function() return fn(obj, unpackv(args, 1, #args)) end) }
	if not res[1] then return false, res[2] end
	return true, unpackv(res, 2, #res)
end

local function findChild(obj, name, rec)
	local ok, res = callM(obj, "FindFirstChild", name, rec)
	if ok then return res end
	return nil
end

local function findChildOfClass(obj, cls)
	local ok, res = callM(obj, "FindFirstChildOfClass", cls)
	if ok then return res end
	return nil
end

local function waitForChild(obj, name, sec)
	local ok, res = callM(obj, "WaitForChild", name, sec)
	if ok then return res end
	return nil
end

local function descendantList(obj)
	local ok, res = callM(obj, "GetDescendants")
	if ok and type(res) == "table" then return res end
	return {}
end

local function anyOf(...)
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v ~= nil and v ~= false then return v end
	end
	return nil
end

-- NOTE: the callback wrapper (guard) lives with say(), further down, because a
-- Lua upvalue only binds to locals that are already in scope where it is written.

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

-- Rayfield rewrites an element to the label "Callback Error" and swallows the
-- reason. Wrapping callbacks keeps the real message in the status line instead
-- and stops the element from ever showing that text.
local function guard(name, fn)
	return function(...)
		if type(fn) ~= "function" then return end
		local ok, err = pcall(fn, ...)
		if not ok then say(name .. " failed: " .. clip(fmtMsg(err), 56)) end
	end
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
	-- Decals expose Texture, ImageLabels/ ImageButtons expose Image; reading the
	-- wrong one from an Instance can throw, hence prop()
	local id = prop(img, "Texture") or prop(img, "Image")
	if id == nil then return nil end
	if learnedMap[id] ~= nil then return learnedMap[id] end
	return PIECE_BY_IMG[id]
end

local function looksLikeApp(t)
	return isObject(t) and type(prop(t, "onBoardMove")) == "function"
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
			obj = obj and findChild(obj, name)
		end
		if obj then probes[#probes + 1] = obj end
	end
	-- 1) direct children / App member
	for _, o in ipairs(probes) do
		if looksLikeApp(o) then appCache = o; return o end
		local sub = prop(o, "App")
		if looksLikeApp(sub) then appCache = sub; return sub end
	end
	-- 2) module return value (RoChess ships ChessClient as a ModuleScript).
	-- The old version rewrote the metatable of the global require() here to smuggle
	-- clonefunction past setreadonly; that corrupts require for every other script
	-- in the executor and is gone. A plain guarded require is enough, because the
	-- game has already loaded the module and executors share the cache.
	for _, o in ipairs(probes) do
		if isA(o, "ModuleScript") then
			local okR, got = pcall(function() return require(o) end)
			if okR then
				if looksLikeApp(got) then appCache = got; return got end
				local sub = prop(got, "App")
				if looksLikeApp(sub) then appCache = sub; return sub end
			end
		end
	end
	return nil
end

local function sessionOf(a)
	if not isObject(a) then return nil end
	local s = prop(a, "session")
	if isObject(s) then return s end
	if type(prop(a, "getSession")) == "function" then
		local ok, got = callM(a, "getSession")
		if ok and isObject(got) then return got end
	end
	return nil
end

local function getSession()
	return sessionOf(getApp())
end

local function localPlayer()
	local ok, pl = pcall(function() return game:GetService("Players").LocalPlayer end)
	if ok then return pl end
	return nil
end

local function boardFrame()
	local pl = localPlayer()
	if not pl then return nil end
	for _, name in ipairs({ "PlayerGui", "PlayerScripts" }) do
		local holder = findChild(pl, name) or waitForChild(pl, name, 3)
		if holder then
			local root = findChild(holder, "ChessUI", true)
			if root then
				local board = findChild(root, "Board", true)
				if board and findChild(board, "Squares") then return board end
			end
		end
	end
	return nil
end

-- GuiObject.AbsolutePosition is a UDim2 whose X/Y are UDims (pixel offset), a
-- Vector2 has plain numbers, and the offline stub is a table. The old code tested
-- type(v) == "table", which a real UDim2 is NOT, so every square reported (0, 0),
-- the visual scan saw nothing and the click fallback tapped the same square
-- forever. axisNum/num2 now read through prop() and accept all three shapes.
local function axisNum(a)
	if a == nil then return nil end
	if type(a) == "number" then return a end
	if not isObject(a) then return tonumber(a) end
	return tonumber(anyOf(prop(a, "Offset"), prop(a, "Value")))
end

local function num2(v)
	if v == nil then return 0, 0 end
	if type(v) == "number" then return v, 0 end
	local x, y = prop(v, "X"), prop(v, "Y")
	if x == nil and y == nil then return tonumber(v) or 0, 0 end
	return axisNum(x) or 0, axisNum(y) or 0
end

-- centre of a GuiObject in screen pixels
local function rectCenter(f)
	if not f then return nil end
	local cx, cy = num2(prop(f, "AbsolutePosition"))
	local s = prop(f, "AbsoluteSize")
	if s then
		return cx + (axisNum(prop(s, "X")) or 0) / 2, cy + (axisNum(prop(s, "Y")) or 0) / 2
	end
	return cx, cy
end

local function rectWidth(f, fallback)
	local s = prop(f, "AbsoluteSize")
	if not s then return fallback end
	return axisNum(prop(s, "X")) or fallback
end

local function nearestSquareIndex(x, y, squares)
	local best, bestD = nil, math.huge
	for n = 1, 64 do
		local f = squares[n]
		if f and x then
			local fx, fy = rectCenter(f)
			if fx then
				local d = (fx - x) ^ 2 + (fy - y) ^ 2
				if d < bestD then bestD, best = d, n end
			end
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
			local _, y = num2(prop(f, "AbsolutePosition"))
			local s = prop(f, "AbsoluteSize")
			local sy = (s and axisNum(prop(s, "Y"))) or 40
			if y < top then top = y end
			if y + sy > bottom then bottom = y + sy end
		end
	end
	if not (bottom > top) then return nil, nil, nil end
	local mid = (top + bottom) / 2
	local wK, bK = nil, nil
	local pieces = board and findChild(board, "Pieces")
	if pieces then
		for _, img in ipairs(descendantList(pieces)) do
			if isA(img, "ImageLabel") or isA(img, "Decal") or isA(img, "ImageButton") then
				local p = texPiece(img)
				if p == "K" or p == "k" then
					local _, cy = rectCenter(img)
					if cy then
						if p == "K" then wK = cy else bK = cy end
					end
				end
			end
		end
	end
	return mid, wK, bK
end

-- Color3 (R/G/B 0..1) or the stub's lowercase fields; nil when unreadable
local function colorLum(c)
	if not c then return nil end
	local r = axisNum(anyOf(prop(c, "R"), prop(c, "r")))
	local g = axisNum(anyOf(prop(c, "G"), prop(c, "g")))
	local b = axisNum(anyOf(prop(c, "B"), prop(c, "b")))
	if not (r and g and b) then return nil end
	return (r + g + b) / 3
end

local function detectOrientation(squares)
	local board = prop(squares, "Parent")
	local list = {}
	for i = 1, 64 do list[i] = findChild(squares, "S" .. i) end
	local mid, wK, bK = kingRowsByPos(list, board)
	if mid then
		if wK then return wK > mid and "w" or "b" end
		if bK then return bK > mid and "b" or "w" end
	end
	-- no identifiable king: use the piece colours we can see (light tint = ours)
	local ySum, n = 0, 0
	local pieces = board and findChild(board, "Pieces")
	if pieces and mid then
		for _, img in ipairs(descendantList(pieces)) do
			if isA(img, "ImageLabel") or isA(img, "ImageButton") then
				local lum = colorLum(anyOf(prop(img, "ImageColor3"), prop(img, "BackgroundColor3")))
				if lum and lum > 0.6 then
					local _, y = rectCenter(img)
					if y then ySum, n = ySum + y, n + 1 end
				end
			end
		end
		if n >= 4 then return (ySum / n) > mid and "w" or "b" end
	end
	local s1, s64 = list[1], list[64]
	if s1 and s64 then
		local _, y1 = num2(prop(s1, "AbsolutePosition"))
		local _, y64 = num2(prop(s64, "AbsolutePosition"))
		if y1 ~= y64 then return y1 > y64 and "w" or "b" end
	end
	return "w"
end

local function ensureGui()
	if now() - guiCache.t < 3000 and guiCache.board and prop(guiCache.board, "Parent") then return true end
	local board = boardFrame()
	if not board then return false end
	local squares = findChild(board, "Squares")
	if not squares then return false end
	local list = {}
	for i = 1, 64 do list[i] = findChild(squares, "S" .. i) end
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
	return (f and prop(f, "Parent")) and f or nil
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
	local direct = prop(s, "fen")
	if looksLikeFen(direct) then return direct end
	local a = getApp()
	local methods = { "getFen", "fen", "getPosition", "position", "getBoardFen" }
	-- built as a list of present members only: a nil in a table constructor makes
	-- ipairs() stop there, so the old { s, s.engine, ... } silently skipped holders
	local holders = {}
	local function addH(v)
		if v ~= nil then holders[#holders + 1] = v end
	end
	addH(s)
	addH(prop(s, "engine"))
	addH(prop(s, "state"))
	addH(prop(s, "game"))
	addH(a)
	addH(prop(a, "engine"))
	for _, holder in ipairs(holders) do
		if isObject(holder) then
			for _, m in ipairs(methods) do
				local fn = prop(holder, m)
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
-- set when the user says which side they play: an explicit answer outranks the
-- session's colour field and its isMyTurn(), otherwise a wrong flag in the game
-- keeps the script on "Not your turn" forever and no hint is ever produced
local colorForced = nil
local colorVotes = { w = 0, b = 0 }
local lastVotedFen = nil
local COLOR_KEYS = { "myColor", "mySide", "myPlayerColor", "color", "colour", "side", "you", "us" }

local function readColorFrom(t)
	if not isObject(t) then return nil end
	for _, k in ipairs(COLOR_KEYS) do
		local v = prop(t, k)
		-- held in a string-typed local: prop() answers any type, and the type
		-- checker needs to see a real string before string.lower()
		local vs = (type(v) == "string") and tostring(v) or nil
		if vs then
			local c = string.lower(vs):sub(1, 1)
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
	if colorForced then return end
	local a = getApp()
	local s = sessionOf(a)
	local c = readColorFrom(s) or readColorFrom(a)
	if c then
		colorExplicit = c
		return
	end
	if not s or type(prop(s, "isMyTurn")) ~= "function" then return end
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
		if prop(s, "over") == true or prop(s, "kind") == "idle" then return false end
		-- a forced colour wins over isMyTurn(): the FEN / board decides the turn
		if not colorForced and type(prop(s, "isMyTurn")) == "function" then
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
	for _, img in ipairs(descendantList(folder)) do
		local id = prop(img, "Texture") or prop(img, "Image")
		if id and (isA(img, "ImageLabel") or isA(img, "Decal") or isA(img, "ImageButton")) then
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
	local piecesFolder = findChild(guiCache.board, "Pieces")
	if not piecesFolder then return tbl end
	local sizes = {}
	for n = 1, 64 do
		local f = guiCache.squares[n]
		if f then sizes[#sizes + 1] = rectWidth(f, 0) end
	end
	table.sort(sizes)
	local sqSize = sizes[math.ceil(#sizes / 2)] or 40
	if not sqSize or sqSize <= 0 then sqSize = 40 end
	for _, img in ipairs(descendantList(piecesFolder)) do
		if (isA(img, "ImageLabel") or isA(img, "Decal") or isA(img, "ImageButton"))
			and prop(img, "Visible") ~= false then
			local p = texPiece(img)
			if p then
				local cx, cy = rectCenter(img)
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
	local b = a and (prop(a, "board") or prop(a, "Board"))
	if b then
		if type(prop(b, "setArrow")) == "function" then
			pcall(function() b:setArrow(arrowName, 0, 0) end)
		end
		if type(prop(b, "removeArrow")) == "function" then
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
	local b = a and (prop(a, "board") or prop(a, "Board"))
	if b and type(prop(b, "setArrow")) == "function" then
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
	if not isObject(s) then return nil end
	local u = prop(s, "ucis")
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
	if not isObject(s) then return nil end
	local u = prop(s, "ucis")
	if type(u) ~= "table" then return nil end
	local n = 0
	for _ in pairs(u) do n = n + 1 end
	if n == 0 then return nil end
	return u[n] or u[tostring(n)]
end

-- returns true when the game accepted the call (the move still has to be
-- confirmed against the board state in waitForConfirm). RoChess builds onBoardMove
-- as a plain function, but copies differ and some want self, so both forms are
-- tried before falling back to clicking the two squares.
local function sendSessionMove(fromIdx, toIdx, promoId)
	local a = getApp()
	if not isObject(a) then return false end
	local fn = prop(a, "onBoardMove")
	if type(fn) ~= "function" then return false end
	-- an explicit false means the game refused that pair of indices, and the click
	-- fallback still has to run; nil or true means it accepted the move.
	local answered = false
	local ok1, r1 = pcall(function() return fn(fromIdx, toIdx, promoId, false) end)
	if ok1 and r1 ~= false then return true end
	answered = answered or ok1
	local ok2, r2 = pcall(function() return fn(a, fromIdx, toIdx, promoId, false) end)
	if ok2 and r2 ~= false then return true end
	answered = answered or ok2
	local ok3, r3 = pcall(function() return a:onBoardMove(fromIdx, toIdx, promoId, false) end)
	if ok3 and r3 ~= false then return true end
	answered = answered or ok3
	if not answered and not sessionMoveWarned then
		sessionMoveWarned = true
		warn("[RoChess] onBoardMove: " .. clip(fmtMsg(r1 or r2 or r3), 160))
	end
	return false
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
	local _, toIdx = uciToIdx(uci)
	local f = fenFromSession()
	local tbl
	if type(f) == "string" then
		tbl = scanFromFen(f)
	else
		-- builds that show the board but never publish a FEN: compare the screen
		-- instead. Without this, every move on such a build looks unconfirmed, so
		-- autoplay rejected its own good moves and printed no hint at all.
		guiCache.t = 0
		tbl = scanVisual()
	end
	local mover = tbl[toIdx]
	if mover then return (mover == mover:upper()) == (ourColor() == "w"), false end
	return false, false
end

local function centerOf(f)
	local cx, cy = rectCenter(f)
	if cx == nil then return nil end
	local ok, v = pcall(function() return Vector2.new(cx, cy) end)
	if ok then return v end
	return nil
end

local virtualUser = nil
local function getVirtualUser()
	if virtualUser then return virtualUser end
	local ok, pl = pcall(function() return game:GetService("Players").LocalPlayer end)
	if not ok or not pl then return nil end
	virtualUser = findChildOfClass(pl, "VirtualUser")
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

-- executor-provided globals are not guaranteed to exist or to be where we expect
local function gvar(name)
	local v = prop(genv, name)
	if v ~= nil then return v end
	return prop(_G, name)
end

-- No GUI click API is standard across executors, so each one is tried in turn.
-- v18.1: VirtualUser is an Instance, and the old rawget(vu, "ClickButton1") threw
-- "invalid argument #1 to 'rawget' (table expected, got Instance)" before any tap
-- happened - that is what made every autoplay attempt fail.
local function clickOnce(f)
	if not f then return false end
	local p = centerOf(f)
	local vu = getVirtualUser()
	if vu and p and type(prop(vu, "ClickButton1")) == "function" then
		if pcall(function() vu:ClickButton1(p) end) then return true end
	end
	for _, name in ipairs({ "firetouchinterest", "firetouchinterest2" }) do
		local fn = gvar(name)
		if type(fn) == "function" then
			local down = pcall(fn, f, 0, false)
			local up = pcall(fn, f, 0, true)
			if down and up then return true end
		end
	end
	local fc = gvar("fireclick")
	if type(fc) == "function" and pcall(fc, f) then return true end
	if type(syn) == "table" and type(prop(syn, "fireclick")) == "function" then
		if pcall(function() return syn.fireclick(f) end) then return true end
	end
	if pcall(function()
		f.MouseButton1Down:Fire()
		f.MouseButton1Up:Fire()
	end) then return true end
	if pcall(function() f.MouseButton1Click:Fire() end) then return true end
	return pcall(function() return f:Activate() end) == true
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
	if sendSessionMove(mapIdx(fromIdx, fl), mapIdx(toIdx, fl), promoId) then return true end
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
		hintText = uci .. " | no cloud yet"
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

	hintText = uci .. " | " .. (source or "engine")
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

-- "Is it my turn?" only works when the script knows which side we play. When the
-- game never says and the board cannot prove it, the user can say so here: this is
-- the fix for a session that sits on "Not your turn" forever.
local function setColor(c)
	if c ~= "w" and c ~= "b" then
		colorExplicit = nil
		colorObserved = nil
		colorForced = nil
		colorVotes = { w = 0, b = 0 }
		lastVotedFen = nil
		say("Colour: auto-detect")
	else
		colorExplicit = c
		colorObserved = nil
		colorForced = c
		say("Colour: you play " .. (c == "w" and "White" or "Black"))
	end
	guiCache.t = 0
	refreshUiWidgets()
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
local analyzeNow, rescanBoard, unloadAll, retryProviders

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
		if not ok then say((name or "Button") .. " failed: " .. clip(fmtMsg(err), 56)) end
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
		panel.Size = UDim2.new(0, 258, 0, 252)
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
		mkButton(panel, "WhiteBtn", "I play W", 8, 216, 74, function() setColor("w") end)
		mkButton(panel, "BlackBtn", "I play B", 86, 216, 74, function() setColor("b") end)
		mkButton(panel, "AutoColorBtn", "Auto", 164, 216, 74, function() setColor(nil) end)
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
	return isObject(t) and (type(prop(t, "CreateWindow")) == "function" or type(prop(t, "window")) == "function")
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
		-- every callback is wrapped: Rayfield answers an uncaught error by
		-- rewriting the element to the words "Callback Error" and printing the
		-- reason where nobody looks. guard() puts it in the status label instead.
		tab:CreateSlider({
			Name = "Think (seconds)",
			Range = { 1, 4 },
			Increment = 0.5,
			Suffix = "s",
			CurrentValue = Config.thinkMs / 1000,
			Callback = guard("Think slider", function(v) setThink((tonumber(v) or 3) * 1000) end),
		})
		tab:CreateSlider({
			Name = "Search depth",
			Range = { 5, 30 },
			Increment = 1,
			CurrentValue = Config.depth,
			Callback = guard("Depth slider", setDepth),
		})
		tab:CreateToggle({
			Name = "Autoplay moves",
			CurrentValue = Config.autoplay,
			Callback = guard("Autoplay toggle", setAutoplay),
		})
		tab:CreateToggle({
			Name = "Draw hints on board",
			CurrentValue = Config.hints,
			Callback = guard("Hints toggle", setHints),
		})
		tab2:CreateSection("Round")
		tab2:CreateButton({ Name = "Analyze now", Callback = guard("Analyze", function() analyzeNow() end) })
		tab2:CreateButton({ Name = "Rescan board", Callback = guard("Rescan", function() rescanBoard() end) })
		tab2:CreateButton({ Name = "Re-arm providers", Callback = guard("Retry", function() retryProviders() end) })
		tab2:CreateSection("You play")
		tab2:CreateButton({ Name = "White", Callback = guard("Color W", function() setColor("w") end) })
		tab2:CreateButton({ Name = "Black", Callback = guard("Color B", function() setColor("b") end) })
		tab2:CreateButton({ Name = "Auto-detect", Callback = guard("Color auto", function() setColor(nil) end) })
		tab2:CreateSection("Board")
		tab2:CreateButton({ Name = "Flip board mapping", Callback = guard("Flip", function() setUserFlip(not flipNow()) end) })
		tab2:CreateButton({ Name = "Clear drawing", Callback = guard("Clear", clearDrawn) })
		tab2:CreateButton({ Name = "Unload", Callback = guard("Unload", unloadAll) })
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
	say("Rescan: " .. n .. " pieces" .. (fen and (" | fen ok") or " | no fen"))
end

function analyzeNow()
	local _, fen = scanBoard()
	if type(fen) ~= "string" then
		say("Nothing to analyze - no board found")
		return
	end
	local res, label = analyze(baseFen(fen), Config.depth, Config.thinkMs / 1000)
	if res and validUci(res.move) then
		hintText = res.move .. " | " .. tostring(label)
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
	local con = input.InputBegan:Connect(guard("Keybind", function(i, gpe)
		if gpe then return end
		local kc = prop(i, "KeyCode")
		if kc == nil then return end
		if KEY_F4 and kc == KEY_F4 then
			setAutoplay(not Config.autoplay)
		elseif KEY_F5 and kc == KEY_F5 then
			setHints(not Config.hints)
		end
	end))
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
		say("Not your turn (you=" .. ourColor() .. ", fen=" .. sideToMove(f) .. ")")
		return
	end
	if not Config.hints and not Config.autoplay then
		say("Idle - enable Autoplay or Hints")
		return
	end
	-- a pool that is still running gets awaited, never restarted
	if pool and not pool.results and (now() - pool.t0) <= (Config.thinkMs + 700) then
		say("Thinking " .. (Config.thinkMs / 1000) .. "s | cloud Stockfish")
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
			say("Cloud down | retry in " .. math.ceil(wait / 1000) .. "s")
		end
		return
	end
	lastRoundFen = f
	lastAskAt = now()
	if not startPool(f) then
		local wait = retryWait()
		if wait > 0 then
			say("Cloud down | retry in " .. math.ceil(wait / 1000) .. "s")
		else
			say("No provider answered for this position")
		end
	end
end

function retryProviders()
	cooldowns = {}
	netFails = 0
	rejectedMoves = {}
	bookTried = {}
	pool = nil
	lastRoundFen = nil
	lastAskAt = 0
	say("Providers re-armed")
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
hook.setColor = setColor
hook.setThink = setThink
hook.setDepth = setDepth
hook.setAutoplay = setAutoplay
hook.setHints = setHints
hook.learnBoard = function() learningOn = true end
hook.retry = retryProviders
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

say("Booting v18 | UI: " .. uiKind)
