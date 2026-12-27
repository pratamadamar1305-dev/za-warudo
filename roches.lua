--[[
RoChess Engine v21 - single-file Roblox / Delta / Android executor script for RoChess!.

Cloud Stockfish through the two free endpoints that are actually alive today
(checked 2026-12-21): the lichess cloud-eval cache (Stockfish, lines up to depth 75)
and the lichess tablebase server (perfect play, 6 pieces or fewer). Dead hosts
(chess-api.com, stockfish.online, chessdb.cn) were removed rather than left to fail
silently every round.

What this build is for: a copy of RoChess that shares no instance name with the one
that was modelled. The board is found from GEOMETRY (the widest regular grid of equal
squares on screen), pieces are identified by their pictures learned against a position
we can actually see, and if nothing publishes a FEN you can paste one and still get a
hint. Every failure says why, in the status line.

  * Foreign reads go through prop()/isA()/callM(): Luau rawget() only accepts tables,
    so calling it on an Instance used to raise and kill the whole lookup.
  * AbsolutePosition is a UDim2 (userdata) - num2() reads Offset / Vector2 / stubs.
  * require() is no longer patched globally (that broke it for every other script).
  * No UI callback can escape, so Rayfield can never show "Callback Error"; the real
    reason lands in the status line instead.
  * Status and hint text is ASCII only - Roblox fonts drew separators as "??".
  * If Rayfield cannot load (Delta blocks loadstring), a built-in draggable UI is
    created instead, so the script is never invisible.
  * Your colour comes from the session (myColor / color / side), else from two
    agreeing "is my turn + FEN" observations, else from the White/Black buttons.
    When nothing can prove a side, hints are still produced for whoever is to move
    and the hint line says "colour unclaimed" instead of sitting on "Not your turn".
  * Square numbering self-calibrates: an ignored or mirrored tap flips the mapping,
    remembers it, and keeps playing.
  * A move counts as played only when the game state proves it (longer move list, or
    our piece arriving on the target square).
  * Failing providers cool down briefly and the status shows a retry countdown, so a
    429 is never a dead end. Answers go into one list sorted strongest-first; a
    rejected move falls through to the next instead of stalling the round.

v21 is the anti-freeze build. v20 walked GetDescendants() in five places, one of them
Workspace, and RoChess! holds thousands of part instances there - so every tick rebuilt
a huge array and read four properties per entry, which stalls the main thread long
enough that the screen stops responding. There is now exactly ONE walk of the tree per
~2 seconds, bounded by an item cap and a 14 ms deadline, and the main loop pauses the
board search permanently if it ever catches a tick overrunning. If the script ever
misbehaves again: F6 unloads it, and  getgenv().RochessDisabled = true  before injecting
stops it from running at all.

Evidence taken from the real game (player screenshots, 2026-12-22 and 12-25), which
is what this build is written against:
  * PlayerGui.ChessUI is a ScreenGui and contains a plain Frame called "Background";
    an early diagnostic read .Text off it and Roblox threw
    "Text is not a valid member of Frame" - so every property read here is guarded
    and gated on IsA, and the offline harness now raises the same error.
  * Workspace holds a ChessHaptics Folder full of HapticEffect objects (win, notify,
    step, press, toggleOff, lowtime, locked, capture, currency, lose): names in this
    game describe sounds, not the board. Never trust a name.
  * The board is a flat 8x8 of equal squares on the right of the screen, cut off by
    the window and the timer bar, with rank/file labels ("8", "a".."h") outside it.
  * Piece themes vary per player (one shot shows green vs red armies, another shows
    white vs black silhouettes), so piece identity comes from tint-grouped textures
    learned against a known position - never from a hard-coded asset id.
  * The game's own panel prints its move list in SAN with per-move times
    ("5. Ng5 Qe7+"), while the client publishes no FEN at all. v20 replays that list
    to rebuild the exact position, which works with zero pixel recognition.
  * An older build did reach "Stockfish Cloud (Lichess) | g1f3 | eval +3.17", and
    then showed "Cloud failed, retrying" / "No answer in 3s" - so a closed thinking
    window now answers with the best candidate already collected.

F4 = autoplay on/off, F5 = board hints on/off.
Session-native moves: ChessClient.App -> onBoardMove(fromIdx, toIdx, promoId, false).
]]

local H = {}
local genv = (type(getgenv) == "function" and getgenv()) or _G

-- EMERGENCY SWITCH. If this script ever makes the game unresponsive, turn it off
-- before injecting: type  getgenv().RochessDisabled = true  in the executor (or put
-- that line above the loadstring) and the script will do absolutely nothing.
-- F6 also unloads a running copy, and the main loop now refuses to do any scan that
-- takes longer than a frame (see the budgeted sweep below).
if genv.RochessDisabled == true or genv.rochess_off == true then
	warn("[RoChess] NOT STARTED: getgenv().RochessDisabled is true")
	return
end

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

function H.clamp(v, lo, hi)
	if type(v) ~= "number" then return lo end
	return v < lo and lo or (v > hi and hi or v)
end

--------------------------------------------------------------------------------
-- piece tables (data only, kept at chunk level so every function can see them)
--------------------------------------------------------------------------------

local PIECE_VALUE = { p = 1, n = 3, b = 3, r = 5, q = 9, k = 20000 }
local KNIGHT_STEPS = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
local KING_STEPS = { { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local COLOR_KEYS = { "myColor", "mySide", "myPlayerColor", "color", "colour", "side", "you", "us" }
local PIECE_ORDER = { "K", "Q", "R", "B", "N", "P", "k", "q", "r", "b", "n", "p" }
local OUR_OVERLAYS = { RoChessHint = true, RoChessArrow = true }

function H.now()
	local ok, ms = pcall(time)
	if ok and type(ms) == "number" then return ms end
	return os.clock() * 1000
end

function H.fmtMsg(s)
	if type(s) ~= "string" then return "?" end
	-- Roblox fonts cannot render most non-ASCII glyphs and consoles choke on
	-- invalid byte sequences, so strip everything above 127
	return (s:gsub("[\128-\255]", "?"))
end

function H.trim(s)
	return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

function H.clip(s, n)
	s = tostring(s or "")
	if #s > n then return s:sub(1, n) .. ".." end
	return s
end

function H.firstToken(s)
	s = H.trim(s)
	if s == "" or s == "(none)" or s == "0000" then return nil end
	return (s:match("^(%S+)"))
end

function H.validUci(uci)
	if type(uci) ~= "string" then return false end
	if not uci:match("^[a-h][1-8][a-h][1-8][qrbn]?$") then return false end
	return uci:sub(3, 4) ~= uci:sub(1, 2)
end

function H.sqIndex(sq)
	local file = sq:sub(1, 1):byte() - 96
	local rank = tonumber(sq:sub(2, 2)) or 1
	return file + (rank - 1) * 8
end

function H.uciToIdx(uci)
	return H.sqIndex(uci:sub(1, 2)), H.sqIndex(uci:sub(3, 4))
end

function H.idxToUci(fromIdx, toIdx, promo)
	local fu, fr = (fromIdx - 1) % 8 + 1, math.floor((fromIdx - 1) / 8) + 1
	local tu, tr = (toIdx - 1) % 8 + 1, math.floor((toIdx - 1) / 8) + 1
	return string.char(96 + fu) .. fr .. string.char(96 + tu) .. tr .. (promo or "")
end

function H.baseFen(fen)
	fen = tostring(fen or "")
	local parts = {}
	for p in fen:gmatch("%S+") do parts[#parts + 1] = p end
	if #parts < 4 then return nil end
	if not parts[1]:find("/") then return nil end
	return parts[1] .. " " .. parts[2] .. " " .. parts[3] .. " " .. parts[4]
end

function H.sideToMove(fen)
	local s = tostring(fen or "")
	local who = s:match("%s([wb])%s") or s:match("^%S+%s+([wb])")
	if who == "w" or who == "b" then return who end
	local c = s:sub(25, 25)
	if c == "w" or c == "b" then return c end
	return "w"
end

function H.normEval(v, color)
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

function H.rankMove(uci)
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
function H.isObject(v)
	local t = type(v)
	return t == "table" or t == "userdata"
end

-- raw value if there is one, else the metamember / property, else nil; never throws
function H.prop(obj, key)
	if obj == nil or key == nil then return nil end
	local ok, rawv = pcall(rawget, obj, key)
	if ok and rawv ~= nil then return rawv end
	local ok2, val = pcall(function() return obj[key] end)
	if ok2 then return val end
	return nil
end

function H.isA(obj, cls)
	local fn = H.prop(obj, "IsA")
	if type(fn) ~= "function" then return false end
	local ok, res = pcall(function() return fn(obj, cls) end)
	return ok and res == true
end

function H.callM(obj, key, ...)
	local fn = H.prop(obj, key)
	if type(fn) ~= "function" then return false, nil end
	-- named into a table first: Lua/Luau forbid '...' inside the nested closure
	local args = { ... }
	local res = { pcall(function() return fn(obj, unpackv(args, 1, #args)) end) }
	if not res[1] then return false, res[2] end
	return true, unpackv(res, 2, #res)
end

function H.findChild(obj, name, rec)
	local ok, res = H.callM(obj, "FindFirstChild", name, rec)
	if ok then return res end
	return nil
end

function H.findChildOfClass(obj, cls)
	local ok, res = H.callM(obj, "FindFirstChildOfClass", cls)
	if ok then return res end
	return nil
end

function H.waitForChild(obj, name, sec)
	local ok, res = H.callM(obj, "WaitForChild", name, sec)
	if ok then return res end
	return nil
end

function H.descendantList(obj, cap)
	local ok, res = H.callM(obj, "GetDescendants")
	if ok and type(res) == "table" then
		if cap and #res > cap then
			-- a tree with 50k instances must never be handed to a caller that is
			-- going to loop over all of it inside a repeating tick
			local out = {}
			for i = 1, cap do out[i] = res[i] end
			return out
		end
		return res
	end
	return {}
end

function H.anyOf(...)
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

-- Everything the geometry search remembers, in one table: this file compiles as a
-- single Lua function and Luau caps that at 200 live locals, so a group of related
-- slots has to count as one.
local Geom = {
	manualFen = nil,    -- set from the UI / Rochess.setFen()
	fenText = nil,      -- position read off the screen
	discovered = nil,   -- the lattice that was found
	frames = {},        -- board index -> frame
	map = {},           -- texture id -> piece letter, learned from the start layout
	gui = false,        -- true when the squares came from geometry, not from S1..S64
	driven = false,     -- position is being read off the screen
	msg = "board not located yet",
	rects = nil, rectsAt = -1e9,
	lastBoard = nil,
	scanAt = -1e9,   -- not 0: the gate must allow a scan on the very first tick
}

-- defined with the discovery engine further down; forward-declared so the readers
-- above can call them (a Lua local only binds if it is already in scope)
local Discovery = {
	deepFind = function() return nil, "discovery engine not built yet" end,
	scanLattice = function() return {} end,
	fenInLabels = function() return nil end,
	pixelFen = function() return nil end,
	dumpTree = function() return {}, false end,
	deduceNow = function() return nil, "discovery engine not built yet" end,
	locate = function() return nil, "discovery engine not built yet" end,
	info = function() return nil end,
	msg = function() return "board not located yet" end,
	pieces = function() return 0 end,
}
local visualTurn = nil

local rejectedMoves = {}
local cooldowns = {}
local netFails = 0
local pool = nil
local NEVER_TAPPED = -1e9
local confirmTapAt = NEVER_TAPPED
local running = false

--------------------------------------------------------------------------------
-- ONE BUDGETED SCREEN SWEEP (v21) - this section exists because v20 froze the game
--
-- v20 walked GetDescendants() separately in five places (collectRects, fenInLabels,
-- sanLabels, dumpTree, piecesOn) and one of those roots was Workspace. RoChess! keeps
-- its board meshes in a "chessboardparts" folder with thousands of instances, so each
-- tick materialised a huge array and then made four guarded property reads per entry.
-- That is a multi-second stall of the main thread: the screen freezes and nothing can
-- be pressed. Roblox's own guidance is that any repeating GetDescendants() scan causes
-- "extreme lag no matter what you do", and the standard fix is to collect once and
-- reuse the list. So now there is a SINGLE walk which
--   * descends children instead of asking for every descendant (no 50k array),
--   * stops at a hard item cap AND a millisecond deadline, whichever comes first,
--   * skips our own panel by identity instead of walking 8 parents per node,
--   * derives rectangles, the on-screen FEN and the SAN move list in that one pass,
--   * and is banned outright after the loop notices a tick that overran.
-- Everything downstream reads those caches, so a tick costs one short walk at most.
--------------------------------------------------------------------------------
local Sweep = {
	at = -1e9,
	insts = {},        -- instances the walk accepted, capped
	rects = {},        -- visible GuiObjects with a readable rectangle
	texts = {},        -- { o, t, x, y, h } for text-bearing objects
	sans = nil,        -- ordered SAN strings from the game's own move list
	sanWhy = nil,      -- why there is no move list to read
	fen = nil,         -- a FEN the game printed somewhere on screen
	truncated = false, -- the walk hit its cap or deadline, results are partial
	walks = 0,         -- how many walks have run (diagnostics)
	off = -1e9,        -- heavy scans are banned until this time
}
local SWEEP_MAX = 1200      -- instances collected per walk
local SWEEP_MS = 14         -- one phone frame at 60fps; never longer
local SWEEP_EVERY = 2000    -- ms between walks
local SWEEP_TEXTS = 300     -- labels whose text is inspected
local GUI_CLASS = {
	Frame = 1, ImageLabel = 1, ImageButton = 1, TextLabel = 1, TextButton = 1,
	TextBox = 1, VideoFrame = 1, ViewportFrame = 1, ScrollingFrame = 1,
	CanvasGroup = 1, Decal = 1,
}
local TEXT_CLASS = { TextLabel = 1, TextBox = 1, TextButton = 1 }

-- ClassName is one cheap property read; IsA("GuiObject") needs a pcall'd method call
-- and would be paid once per instance
function H.classOf(o)
	local c = H.prop(o, "ClassName")
	if type(c) == "string" then return c end
	local n = H.prop(o, "Name")
	return type(n) == "string" and n or nil
end

function H.heavyBanned()
	return H.now() < Sweep.off
end

function H.pauseHeavy(ms)
	Sweep.off = H.now() + ms
	Sweep.at = H.now()
	Geom.msg = "board search paused (scan too slow)"
end

function H.invalidateSweep()
	Sweep.at = -1e9
end

-- cheap roots first, so a truncated walk still saw the actual chess UI
function H.sweepRoots()
	local out = {}
	local pl = H.localPlayer()
	if pl then
		local pg = H.findChild(pl, "PlayerGui")
		if pg then out[#out + 1] = pg end
		local ps = H.findChild(pl, "PlayerScripts")
		if ps then out[#out + 1] = ps end
	end
	local cg = H.serviceOf("CoreGui")
	if cg then out[#out + 1] = cg end
	local ws = H.serviceOf("Workspace")
	if ws then out[#out + 1] = ws end
	return out
end

-- true when this node (or its whole subtree) belongs to us or to an overlay we drew
function H.isOurBranch(o, cls)
	if fallbackGui and o == fallbackGui then return true end
	local nm = H.prop(o, "Name")
	if type(nm) ~= "string" then return false end
	if nm == "RoChessEngine" or nm == "Rayfield" then return true end
	return OUR_OVERLAYS[nm] == true or nm:sub(1, 8) == "urochess"
end

-- the one and only walk of the game's object tree
function H.sweep(force, budgetMs)
	if H.heavyBanned() then return false end
	if not force and H.now() - Sweep.at < SWEEP_EVERY then return true end
	local t0 = H.now()
	local deadline = t0 + (budgetMs or SWEEP_MS)
	local insts, rects, texts = {}, {}, {}
	local n, rn, tn = 0, 0, 0
	local stack = {}
	for _, r in ipairs(H.sweepRoots()) do stack[#stack + 1] = { o = r, d = 0 } end
	local truncated = false
	while #stack > 0 do
		if n >= SWEEP_MAX or H.now() > deadline then
			truncated = true
			break
		end
		local top = table.remove(stack)
		local o, d = top.o, top.d
		local cls = H.classOf(o)
		if cls ~= nil and not H.isOurBranch(o, cls) then
			if GUI_CLASS[cls] and H.prop(o, "Visible") ~= false then
				n = n + 1
				insts[n] = o
				local cx, cy = H.rectCenter(o)
				local sz = H.prop(o, "AbsoluteSize")
				local w = H.axisNum(sz and H.prop(sz, "X")) or 0
				local h = H.axisNum(sz and H.prop(sz, "Y")) or 0
				if cx and cy and w > 6 and h > 6 then
					rn = rn + 1
					rects[rn] = { f = o, x = cx, y = cy, w = w, h = h }
				end
				if TEXT_CLASS[cls] and tn < SWEEP_TEXTS then
					local t = H.prop(o, "Text")
					if type(t) == "string" and #t > 0 then
						tn = tn + 1
						texts[tn] = { o = o, t = t, x = cx or 0, y = cy or 0, h = h }
					end
				end
			end
			if d < 8 then
				local ok, kids = H.callM(o, "GetChildren")
				if ok and type(kids) == "table" then
					for i = #kids, 1, -1 do
						stack[#stack + 1] = { o = kids[i], d = d + 1 }
					end
				end
			end
		end
	end
	Sweep.insts, Sweep.rects, Sweep.texts = insts, rects, texts
	Sweep.truncated = truncated
	Sweep.walks = Sweep.walks + 1
	Sweep.at = H.now()
	-- the two text readers, in the same pass (no second walk of anything)
	local fen = nil
	for i = 1, tn do
		local t = texts[i].t
		if #t >= 24 and t:find("/") then
			if H.looksLikeFen(t) then
				fen = H.baseFen(t) or t
			else
				for tok in t:gmatch("[RNBQKPkqpbrn1-8]+/[RNBQKPkqpbrn1-8/]+") do
					if H.looksLikeFen(tok .. " w - - 0 1") then fen = tok .. " w - - 0 1" break end
				end
			end
			if fen then break end
		end
	end
	Sweep.fen = fen
	local sans, why = H.orderSan(texts)
	Sweep.sans, Sweep.sanWhy = sans, why
	return true
end

function H.sweepStat()
	return "walks=" .. Sweep.walks .. " inst=" .. #Sweep.insts .. " rects=" .. #Sweep.rects
		.. (Sweep.truncated and " (capped)" or "") .. (H.heavyBanned() and " PAUSED" or "")
end


--------------------------------------------------------------------------------
-- UI plumbing (declared before any caller)
--------------------------------------------------------------------------------
function H.refreshUiWidgets()
	if statusSink then statusSink.set(statusText) end
	if hintSink then hintSink.set(hintText) end
	if thinkSink then thinkSink.set("Think: " .. (Config.thinkMs / 1000) .. "s") end
	if depthSink then depthSink.set("Depth: " .. Config.depth) end
	if autoplaySink then autoplaySink.set("Autoplay: " .. (Config.autoplay and "ON" or "OFF")) end
	if hintsSink then hintsSink.set("Hints: " .. (Config.hints and "ON" or "OFF")) end
end

function H.showMsg(msg)
	msg = H.fmtMsg(msg)
	if #msg > 96 then msg = msg:sub(1, 96) end
	statusText = msg
	H.refreshUiWidgets()
end

function H.say(msg)
	msg = H.fmtMsg(msg)
	if msg ~= lastErr then
		lastErr = msg
		print("[RoChess] " .. msg)
	end
	H.showMsg(msg)
end

-- Rayfield rewrites an element to the label "Callback Error" and swallows the
-- reason. Wrapping callbacks keeps the real message in the status line instead
-- and stops the element from ever showing that text.
function H.guard(name, fn)
	return function(...)
		if type(fn) ~= "function" then return end
		local ok, err = pcall(fn, ...)
		if not ok then H.say(name .. " failed: " .. H.clip(H.fmtMsg(err), 56)) end
	end
end

function H.notify(msg)
	if not rayLib then return end
	-- RayfieldLibrary:Notify(data) lives on the library, not the window
	pcall(function()
		rayLib:Notify({ Title = "RoChess", Content = H.fmtMsg(msg), Duration = 5 })
	end)
end

function H.sinkOf(obj, get, set)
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
function H.setTextSink(el)
	if not el then return nil end
	return H.sinkOf(el, function() return el.Text end, function(v) el:Set(v) end)
end

function H.setInstanceSink(inst)
	if not inst then return nil end
	return H.sinkOf(inst, function() return inst.Text end, function(v) inst.Text = v end)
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

function H.texPiece(img)
	-- Decals expose Texture, ImageLabels/ ImageButtons expose Image; reading the
	-- wrong one from an Instance can throw, hence prop()
	local id = H.prop(img, "Texture") or H.prop(img, "Image")
	if id == nil then return nil end
	if learnedMap[id] ~= nil then return learnedMap[id] end
	return PIECE_BY_IMG[id]
end

function H.looksLikeApp(t)
	return H.isObject(t) and type(H.prop(t, "onBoardMove")) == "function"
end

function H.getApp()
	if H.looksLikeApp(appCache) then return appCache end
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
			obj = obj and H.findChild(obj, name)
		end
		if obj then probes[#probes + 1] = obj end
	end
	-- 1) direct children / App member
	for _, o in ipairs(probes) do
		if H.looksLikeApp(o) then appCache = o; return o end
		local sub = H.prop(o, "App")
		if H.looksLikeApp(sub) then appCache = sub; return sub end
	end
	-- 2) module return value (RoChess ships ChessClient as a ModuleScript).
	-- The old version rewrote the metatable of the global require() here to smuggle
	-- clonefunction past setreadonly; that corrupts require for every other script
	-- in the executor and is gone. A plain guarded require is enough, because the
	-- game has already loaded the module and executors share the cache.
	for _, o in ipairs(probes) do
		if H.isA(o, "ModuleScript") then
			local okR, got = pcall(function() return require(o) end)
			if okR then
				if H.looksLikeApp(got) then appCache = got; return got end
				local sub = H.prop(got, "App")
				if H.looksLikeApp(sub) then appCache = sub; return sub end
			end
		end
	end
	return nil
end

function H.sessionOf(a)
	if not H.isObject(a) then return nil end
	local s = H.prop(a, "session")
	if H.isObject(s) then return s end
	if type(H.prop(a, "getSession")) == "function" then
		local ok, got = H.callM(a, "getSession")
		if ok and H.isObject(got) then return got end
	end
	return nil
end

function H.getSession()
	return H.sessionOf(H.getApp())
end

function H.localPlayer()
	local ok, pl = pcall(function() return game:GetService("Players").LocalPlayer end)
	if ok then return pl end
	return nil
end

function H.boardFrame()
	local pl = H.localPlayer()
	if not pl then return nil end
	for _, name in ipairs({ "PlayerGui", "PlayerScripts" }) do
		local holder = H.findChild(pl, name) or H.waitForChild(pl, name, 3)
		if holder then
			local root = H.findChild(holder, "ChessUI", true)
			if root then
				local board = H.findChild(root, "Board", true)
				if board and H.findChild(board, "Squares") then return board end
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
function H.axisNum(a)
	if a == nil then return nil end
	if type(a) == "number" then return a end
	if not H.isObject(a) then return tonumber(a) end
	return tonumber(H.anyOf(H.prop(a, "Offset"), H.prop(a, "Value")))
end

function H.num2(v)
	if v == nil then return 0, 0 end
	if type(v) == "number" then return v, 0 end
	local x, y = H.prop(v, "X"), H.prop(v, "Y")
	if x == nil and y == nil then return tonumber(v) or 0, 0 end
	return H.axisNum(x) or 0, H.axisNum(y) or 0
end

-- centre of a GuiObject in screen pixels
function H.rectCenter(f)
	if not f then return nil end
	local cx, cy = H.num2(H.prop(f, "AbsolutePosition"))
	local s = H.prop(f, "AbsoluteSize")
	if s then
		return cx + (H.axisNum(H.prop(s, "X")) or 0) / 2, cy + (H.axisNum(H.prop(s, "Y")) or 0) / 2
	end
	return cx, cy
end

function H.rectWidth(f, fallback)
	local s = H.prop(f, "AbsoluteSize")
	if not s then return fallback end
	return H.axisNum(H.prop(s, "X")) or fallback
end

function H.nearestSquareIndex(x, y, squares)
	local best, bestD = nil, math.huge
	for n = 1, 64 do
		local f = squares[n]
		if f and x then
			local fx, fy = H.rectCenter(f)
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
function H.kingRowsByPos(list, board)
	local top, bottom = math.huge, -math.huge
	for i = 1, 64 do
		local f = list[i]
		if f then
			local _, y = H.num2(H.prop(f, "AbsolutePosition"))
			local s = H.prop(f, "AbsoluteSize")
			local sy = (s and H.axisNum(H.prop(s, "Y"))) or 40
			if y < top then top = y end
			if y + sy > bottom then bottom = y + sy end
		end
	end
	if not (bottom > top) then return nil, nil, nil end
	local mid = (top + bottom) / 2
	local wK, bK = nil, nil
	local pieces = board and H.findChild(board, "Pieces")
	if pieces then
		for _, img in ipairs(H.descendantList(pieces, 512)) do
			if H.isA(img, "ImageLabel") or H.isA(img, "Decal") or H.isA(img, "ImageButton") then
				local p = H.texPiece(img)
				if p == "K" or p == "k" then
					local _, cy = H.rectCenter(img)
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
function H.colorLum(c)
	if not c then return nil end
	local r = H.axisNum(H.anyOf(H.prop(c, "R"), H.prop(c, "r")))
	local g = H.axisNum(H.anyOf(H.prop(c, "G"), H.prop(c, "g")))
	local b = H.axisNum(H.anyOf(H.prop(c, "B"), H.prop(c, "b")))
	if not (r and g and b) then return nil end
	return (r + g + b) / 3
end

function H.detectOrientation(squares)
	local board = H.prop(squares, "Parent")
	local list = {}
	for i = 1, 64 do list[i] = H.findChild(squares, "S" .. i) end
	local mid, wK, bK = H.kingRowsByPos(list, board)
	if mid then
		if wK then return wK > mid and "w" or "b" end
		if bK then return bK > mid and "b" or "w" end
	end
	-- no identifiable king: use the piece colours we can see (light tint = ours)
	local ySum, n = 0, 0
	local pieces = board and H.findChild(board, "Pieces")
	if pieces and mid then
		for _, img in ipairs(H.descendantList(pieces, 512)) do
			if H.isA(img, "ImageLabel") or H.isA(img, "ImageButton") then
				local lum = H.colorLum(H.anyOf(H.prop(img, "ImageColor3"), H.prop(img, "BackgroundColor3")))
				if lum and lum > 0.6 then
					local _, y = H.rectCenter(img)
					if y then ySum, n = ySum + y, n + 1 end
				end
			end
		end
		if n >= 4 then return (ySum / n) > mid and "w" or "b" end
	end
	local s1, s64 = list[1], list[64]
	if s1 and s64 then
		local _, y1 = H.num2(H.prop(s1, "AbsolutePosition"))
		local _, y64 = H.num2(H.prop(s64, "AbsolutePosition"))
		if y1 ~= y64 then return y1 > y64 and "w" or "b" end
	end
	return "w"
end

function H.ensureGui()
	if H.now() - guiCache.t < 3000 and guiCache.board and H.prop(guiCache.board, "Parent") then return true end
	local board = H.boardFrame()
	if board then
		local squares = H.findChild(board, "Squares")
		local list = {}
		if squares then
			for i = 1, 64 do list[i] = H.findChild(squares, "S" .. i) end
		end
		if list[1] and list[64] then
			guiCache.t = H.now()
			guiCache.board = board
			guiCache.squares = list
			Geom.gui = false
			orientation = H.detectOrientation(squares)
			return true
		end
	end
	-- the copy in front of us does not use those names: locate the board by shape
	if H.now() - Geom.scanAt < 4000 then return false end
	Geom.scanAt = H.now()
	local ok, why = Discovery.deepFind()
	if ok then return true end
	Geom.msg = tostring(why or "?")
	H.say("Looking for the board: " .. H.clip(Geom.msg, 52))
	return false
end

-- Board-index (a1=1) to display-slot (what S{n} on screen means) mapping.
-- RoChess rebuilds the board per orientation and every executor copy differs,
-- so this is auto-corrected at runtime (see applyPick) instead of being guessed.
local mapFlip = nil
local userFlip = nil
local ourColor   -- resolved below (session knows our colour, board is a fallback)

function H.flipNow()
	if userFlip ~= nil then return userFlip end
	if mapFlip ~= nil then return mapFlip end
	return ourColor() == "b"
end
function H.mapIdx(n, fl)
	if fl then return 65 - n end
	return n
end

function H.frameOfIdx(displayIdx)
	local f = guiCache.squares[displayIdx]
	return (f and H.prop(f, "Parent")) and f or nil
end

-- When the board was found by geometry the index it produced already accounts for
-- rotation and file direction, so only a manual flip is applied on top of it.
function H.frameForBoardIdx(boardIdx, fl)
	if Geom.gui then
		if fl == true then boardIdx = H.mapIdx(boardIdx, true) end
		local f = guiCache.squares[boardIdx]
		if f then return f end
		return Geom.frames[boardIdx]
	end
	return H.frameOfIdx(H.mapIdx(boardIdx, fl))
end

function H.frameOf(boardIdx)
	if Geom.gui then return H.frameForBoardIdx(boardIdx, userFlip) end
	if not orientation and mapFlip == nil and userFlip == nil then return nil end
	return H.frameOfIdx(H.mapIdx(boardIdx, H.flipNow()))
end

function H.looksLikeFen(v)
	if type(v) ~= "string" then return false end
	if not v:find("/") then return false end
	if not v:match("^[RNBQKPkqpbrn1-8+/]+") then return false end
	return v:match("%s([wb])") ~= nil
end

-- FEN discovery walks the session/App tables, because RoChess copies store it
-- under different names (fen, state.fen, position, engine:getFen(), ...)
function H.findFenIn(t, depth)
	if type(t) ~= "table" or depth > 2 then return nil end
	local ok, keys = pcall(function()
		local out = {}
		for k, v in pairs(t) do out[#out + 1] = { k, v } end
		return out
	end)
	if not ok then return nil end
	for _, kv in ipairs(keys) do
		if H.looksLikeFen(kv[2]) then return kv[2] end
	end
	for _, kv in ipairs(keys) do
		local v = kv[2]
		if type(v) == "table" then
			local got = H.findFenIn(v, depth + 1)
			if got then return got end
		elseif type(v) == "function" then
			local name = string.lower(tostring(kv[1]))
			if name:find("fen") or name == "position" or name == "board" then
				local ok2, r = pcall(v)
				if ok2 and H.looksLikeFen(r) then return r end
			end
		end
	end
	return nil
end

function H.fenFromSession()
	if type(Geom.manualFen) == "string" and H.looksLikeFen(Geom.manualFen) then return Geom.manualFen end
	local s = H.getSession()
	if not s then
		-- v19 stopped here and answered with the pixels, so a build that hides its
		-- session object also lost everything written on the screen: a printed FEN,
		-- and the move list that would have replayed the game exactly
		local printed = Discovery.fenInLabels()
		if printed then return printed end
		local fromList, whyList = H.fenFromMoveList()
		if fromList then return fromList end
		if whyList then Geom.msg = "move list: " .. tostring(whyList) end
		return Discovery.pixelFen()
	end
	local direct = H.prop(s, "fen")
	if H.looksLikeFen(direct) then return direct end
	local a = H.getApp()
	local methods = { "getFen", "fen", "getPosition", "position", "getBoardFen" }
	-- built as a list of present members only: a nil in a table constructor makes
	-- ipairs() stop there, so the old { s, s.engine, ... } silently skipped holders
	local holders = {}
	local function addH(v)
		if v ~= nil then holders[#holders + 1] = v end
	end
	addH(s)
	addH(H.prop(s, "engine"))
	addH(H.prop(s, "state"))
	addH(H.prop(s, "game"))
	addH(a)
	addH(H.prop(a, "engine"))
	for _, holder in ipairs(holders) do
		if H.isObject(holder) then
			for _, m in ipairs(methods) do
				local fn = H.prop(holder, m)
				if type(fn) == "function" then
					local ok, r = pcall(function() return fn(holder) end)
					if ok and H.looksLikeFen(r) then return r end
				end
			end
		end
	end
	local got = H.findFenIn(s, 0)
	if got then return got end
	-- the app itself sometimes holds the position rather than the session
	local fromApp = H.getApp()
	if H.isObject(fromApp) then
		local got2 = H.findFenIn(fromApp, 0)
		if got2 then return got2 end
	end
	-- a FEN printed somewhere on screen (debug labels, move-list panels)
	local onScreen = Discovery.fenInLabels()
	if onScreen then return onScreen end
	-- the game's own SAN move list, replayed from the start position
	local ml, mlwhy = H.fenFromMoveList()
	if ml then return ml end
	if mlwhy then Geom.msg = "move list: " .. tostring(mlwhy) end
	-- last resort: the position read off the board itself
	return Discovery.pixelFen()
end


-- H.fenFromSession() can reach the whole screen sweep, and one tick used to call it
-- five or six times (noteColor, isOurTurn, the round runner, the status line,
-- reportFound). A quarter-second cache turns that into a single read per tick.
local fenCacheAt, fenCacheVal = -1e9, nil
function H.fenCached()
	if H.now() - fenCacheAt < 250 then return fenCacheVal end
	fenCacheAt = H.now()
	fenCacheVal = H.fenFromSession()
	return fenCacheVal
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


function H.readColorFrom(t)
	if not H.isObject(t) then return nil end
	for _, k in ipairs(COLOR_KEYS) do
		local v = H.prop(t, k)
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
function H.noteColor()
	if colorForced then return end
	local a = H.getApp()
	local s = H.sessionOf(a)
	local c = H.readColorFrom(s) or H.readColorFrom(a)
	if c then
		colorExplicit = c
		return
	end
	if not s or type(H.prop(s, "isMyTurn")) ~= "function" then return end
	local fen = H.fenCached()
	if type(fen) ~= "string" then return end
	local ok, mine = pcall(function() return s:isMyTurn() end)
	if not (ok and mine == true) then return end
	if fen == lastVotedFen then return end
	lastVotedFen = fen
	local side = H.sideToMove(fen)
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

function H.isOurTurn()
	local s = H.getSession()
	if s then
		if H.prop(s, "over") == true or H.prop(s, "kind") == "idle" then return false end
		-- a forced colour wins over isMyTurn(): the FEN / board decides the turn
		if not colorForced and type(H.prop(s, "isMyTurn")) == "function" then
			local ok, res = pcall(function() return s:isMyTurn() end)
			if ok and type(res) == "boolean" then return res end
		end
	end
	local fen = H.fenCached()
	if type(fen) == "string" then
		if not orientation and not colorExplicit and not colorObserved then H.ensureGui() end
		-- The game never named our colour and nothing proved it (no button press, no
		-- confirmed tap). Refusing to think is worse than a hint for whoever is to
		-- move, so answer "yes, our move" and flag the state: the status line says so
		-- and Autoplay will not click until a side is claimed (see H.tryUci).
		if colorExplicit == nil and colorObserved == nil and colorForced == nil then
			Geom.unclaimed = true
			return true
		end
		Geom.unclaimed = false
		return H.sideToMove(fen) == ourColor()
	end
	if H.ensureGui() then
		local sqs = (not Geom.gui) and guiCache.board and H.findChild(guiCache.board, "Squares")
		if sqs then
			orientation = H.detectOrientation(sqs)
			return ourColor() == "w"
		end
	end
	return false
end

--------------------------------------------------------------------------------
-- reading the position
--------------------------------------------------------------------------------
function H.scanFromFen(fen)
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

function H.learnPieceTextures(fen)
	if not learningOn then return end
	if type(fen) ~= "string" or not fen:find("/") then return end
	if Geom.gui then return end
	if not guiCache.board then return end
	local folder = H.findChild(guiCache.board, "Pieces") or guiCache.board
	local want = {}
	for _, p in ipairs(PIECE_ORDER) do want[p] = 0 end
	for _, p in pairs(H.scanFromFen(fen)) do
		if want[p] then want[p] = want[p] + 1 end
	end
	local groups, order = {}, {}
	for _, img in ipairs(H.descendantList(folder, 512)) do
		local id = H.prop(img, "Texture") or H.prop(img, "Image")
		if id and (H.isA(img, "ImageLabel") or H.isA(img, "Decal") or H.isA(img, "ImageButton")) then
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
function H.scanVisual()
	local tbl = {}
	if not H.ensureGui() then return tbl end
	if Geom.gui then
		local g = Discovery.scanLattice()
		for k, v in pairs(g) do tbl[k] = v end
		return tbl
	end
	local piecesFolder = H.findChild(guiCache.board, "Pieces") or guiCache.board
	if not piecesFolder then return tbl end
	local sizes = {}
	for n = 1, 64 do
		local f = guiCache.squares[n]
		if f then sizes[#sizes + 1] = H.rectWidth(f, 0) end
	end
	table.sort(sizes)
	local sqSize = sizes[math.ceil(#sizes / 2)] or 40
	if not sqSize or sqSize <= 0 then sqSize = 40 end
	for _, img in ipairs(H.descendantList(piecesFolder, 512)) do
		if (H.isA(img, "ImageLabel") or H.isA(img, "Decal") or H.isA(img, "ImageButton"))
			and H.prop(img, "Visible") ~= false then
			local p = H.texPiece(img)
			if p then
				local cx, cy = H.rectCenter(img)
				local best, bestD = H.nearestSquareIndex(cx, cy, guiCache.squares)
				if best and bestD < (sqSize * 0.75) ^ 2 then tbl[H.mapIdx(best, H.flipNow())] = p end
			end
		end
	end
	return tbl
end

function H.fenFromTable(tbl)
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


-- Kept inside its own function scope: Luau allows 200 active locals per function
-- and this whole file compiles as one, so the engine's ~25 helpers must not sit in
-- the outer scope. It answers through the Discovery table.
function H.buildDiscovery()
--------------------------------------------------------------------------------
-- DEEP DISCOVERY (v19): find the board by geometry, not by name
--
-- v18.1 knew one UI only: PlayerGui > ChessUI > Board > Squares > S1..S64, plus a
-- FEN published on the session object. RoChess copies differ - the container has a
-- different name, the cells are a flat list, the board is a SurfaceGui under
-- Workspace, no FEN is published to the client at all - and when the path missed,
-- ensureGui() returned false and the script sat on "no board or FEN found" however
-- many buttons were pressed. That is the exact failure being fixed here.
--
-- Whatever it is called, a chess board is 64 equal squares tiled in an 8x8
-- lattice, so that shape is what is searched for, across every GUI in the game.
-- Piece identity then comes from a position we know (session FEN, a FEN the user
-- pastes, or the rules of the starting layout), and the frame for each board
-- square is cached, so hints can be drawn and clicked without ever guessing a name.
--------------------------------------------------------------------------------
local START_BOARD_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"

function H.serviceOf(name)
	local ok, sv = pcall(function() return game:GetService(name) end)
	if ok then return sv end
	return nil
end

function H.guiRoots()
	local out = {}
	local function add(o)
		if H.isObject(o) then out[#out + 1] = o end
	end
	local pl = H.localPlayer()
	if pl then
		add(H.findChild(pl, "PlayerGui"))
		add(H.findChild(pl, "PlayerScripts"))
	end
	add(H.serviceOf("CoreGui"))
	add(H.serviceOf("Workspace"))
	return out
end

-- every visible GuiObject with a readable rectangle, capped: some games have
-- thousands of descendants and this runs inside a repeating tick
-- Rayfield and our own fallback panel are full of equal-sized frames, so they are
-- excluded before anything is scored, otherwise the search finds our own buttons
function H.isOurOwn(o)
	if not o then return false end
	if fallbackGui and o == fallbackGui then return true end
	for _ = 1, 8 do
		local nm = H.prop(o, "Name")
		if type(nm) == "string" then
			if nm == "RoChessEngine" or nm == "Rayfield" then return true end
		end
		o = H.prop(o, "Parent")
		if not o then break end
	end
	return false
end


function H.isOverlay(o)
	local nm = H.prop(o, "Name")
	if type(nm) ~= "string" then return false end
	if OUR_OVERLAYS[nm] then return true end
	return nm:sub(1, 8) == "urochess"
end

-- v21: no walk of its own any more, it reads the shared budgeted sweep
function H.collectRects(limit)
	H.sweep()
	return Sweep.rects
end

function H.clusterLines(vals, tol)
	local out = {}
	for _, v in ipairs(vals) do
		local last = out[#out]
		if last and math.abs(v - last.sum / last.n) <= tol then
			last.sum, last.n = last.sum + v, last.n + 1
		else
			out[#out + 1] = { sum = v, n = 1, v = v }
		end
	end
	for _, l in ipairs(out) do l.v = l.sum / l.n end
	return out
end

function H.nearestLine(lines, v)
	local best, bestD = nil, math.huge
	for i, l in ipairs(lines) do
		local d = math.abs(l.v - v)
		if d < bestD then bestD, best = d, i end
	end
	return best
end

-- 64 same-size squares arranged on an 8x8 grid = a board, name-free

-- all plausible 8x8 grids, biggest candidates first: a settings tab can hold an 8x8
-- icon grid, and the board is the one that has pieces standing on it
local buildLattice, makeLattice   -- buildLattice answers with every grid of one size
makeLattice = function(best)
	local cell = best[1].w
	local xsRaw, ysRaw = {}, {}
	for _, r in ipairs(best) do
		xsRaw[#xsRaw + 1] = r.x
		ysRaw[#ysRaw + 1] = r.y
	end
	table.sort(xsRaw)
	table.sort(ysRaw)
	local xs = H.clusterLines(xsRaw, cell * 0.45)
	local ys = H.clusterLines(ysRaw, cell * 0.45)
	if #xs < 8 or #ys < 8 then return nil end
	if #xs > 8 or #ys > 8 then return nil end
	local grid, own = {}, {}
	for _, r in ipairs(best) do
		local ci, cj = H.nearestLine(xs, r.x), H.nearestLine(ys, r.y)
		if ci and cj then
			local slot = (cj - 1) * 8 + ci
			if not grid[slot] then
				grid[slot] = r.f
				own[r.f] = true
			end
		end
	end
	local have = 0
	for i = 1, 64 do if grid[i] then have = have + 1 end end
	if have < 48 then return nil end
	return { xs = xs, ys = ys, grid = grid, own = own, cell = cell, count = have }
end

buildLattice = function(rects, bestKey)
	local square = {}
	for _, r in ipairs(rects) do
		if math.abs(r.w - r.h) <= math.max(3, r.w * 0.25) then
			local key = math.floor(r.w / 4)
			if key == bestKey or key == bestKey - 1 or key == bestKey + 1 then
				square[#square + 1] = r
			end
		end
	end
	local anchor = nil
	for _, r in ipairs(square) do
		if not anchor or r.w > anchor then anchor = r.w end
	end
	if not anchor then return nil end
	-- Split this size class into spatial clusters first. A game with an inventory
	-- or a settings panel can hold two grids of identical cell size, and clustering
	-- screen lines across both yields 12 columns instead of 8 - which then gets
	-- rejected as "not a chessboard" even though the real board is on screen.
	local block = anchor * 8
	local cells = {}
	for _, r in ipairs(square) do
		local k = math.floor(r.x / block) .. "," .. math.floor(r.y / block)
		local c = cells[k]
		if not c then c = {} cells[k] = c end
		c[#c + 1] = r
	end
	local parent, rank2 = {}, {}
	local function find(i)
		while parent[i] ~= i do
			parent[i] = parent[parent[i]]
			i = parent[i]
		end
		return i
	end
	local function union(a, b)
		a, b = find(a), find(b)
		if a ~= b then parent[b] = a end
	end
	local ids, keys = {}, {}
	for k, c in pairs(cells) do
		ids[k] = #ids + 1
		keys[#keys + 1] = k
		parent[ids[k]] = ids[k]
		rank2[ids[k]] = #c
	end
	for _, k in ipairs(keys) do
		local fx, fy = k:match("^(%-?%d+),(%-?%d+)$")
		if fx then
			fx, fy = tonumber(fx), tonumber(fy)
			for dx = -1, 1 do
				for dy = -1, 1 do
					local nk = (fx + dx) .. "," .. (fy + dy)
					if ids[nk] then union(ids[k], ids[nk]) end
				end
			end
		end
	end
	local groupsByRoot = {}
	for _, k in ipairs(keys) do
		local root = find(ids[k])
		local g = groupsByRoot[root]
		if not g then g = {} groupsByRoot[root] = g end
		for _, r in ipairs(cells[k]) do g[#g + 1] = r end
	end
	local biggest, bigN = nil, 0
	for _, g in pairs(groupsByRoot) do
		if #g > bigN then bigN, biggest = #g, g end
	end
	local clusterList = {}
	for _, g in pairs(groupsByRoot) do
		if #g >= 16 then clusterList[#clusterList + 1] = g end
	end
	table.sort(clusterList, function(a, b) return #a > #b end)
	if #clusterList == 0 then return nil end
	local out = {}
	for _, cl in ipairs(clusterList) do
		local best = {}
		for _, r in ipairs(cl) do
			if math.abs(r.w - anchor) <= anchor * 0.2 then best[#best + 1] = r end
		end
		if #best >= 16 then
			local lat = makeLattice(best)
			if lat then out[#out + 1] = lat end
		end
	end
	return out
end

function H.latticeCandidates(rects, maxOut)
	local keys = {}
	local counts = {}
	for _, r in ipairs(rects) do
		if math.abs(r.w - r.h) <= math.max(3, r.w * 0.25) then
			local key = math.floor(r.w / 4)
			counts[key] = (counts[key] or 0) + 1
		end
	end
	for key, n in pairs(counts) do
		local tot = n + (counts[key - 1] or 0) + (counts[key + 1] or 0)
		if tot >= 16 then keys[#keys + 1] = { key = key, n = tot } end
	end
	table.sort(keys, function(a, b) return a.n > b.n end)
	local out, seen = {}, {}
	for _, k in ipairs(keys) do
		if #out >= (maxOut or 6) then break end
		for _, lat in ipairs(buildLattice(rects, k.key) or {}) do
			local sig = tostring(lat.grid[1]) .. "/" .. tostring(lat.grid[64]) .. "/" .. lat.count
			if not seen[sig] then
				seen[sig] = true
				out[#out + 1] = lat
			end
		end
	end
	return out
end


-- grid slot (r = 1 at the top of the screen, f = 1 at the left) -> display slot
-- used everywhere else in this script (slot 1 = bottom-left, like S1)
function H.slotToDisplay(r, f)
	return f + (8 - r) * 8
end

-- images standing on the lattice, grouped by texture id
function H.piecesOn(lat, rects)
	local groups, order = {}, {}
	local half = lat.cell * 0.7
	local x0, x1 = lat.xs[1].v, lat.xs[8].v
	local y0, y1 = lat.ys[1].v, lat.ys[8].v
	for _, r in ipairs(rects) do
		if not lat.own[r.f] then
			local id = H.anyOf(H.prop(r.f, "Image"), H.prop(r.f, "Texture"), H.prop(r.f, "BackgroundImage"))
			if type(id) == "string" and #id > 0
				and r.x >= x0 - half and r.x <= x1 + half
				and r.y >= y0 - half and r.y <= y1 + half
				and r.w <= lat.cell * 1.2 and r.h <= lat.cell * 1.2 then
				local ci, cj = H.nearestLine(lat.xs, r.x), H.nearestLine(lat.ys, r.y)
				if ci and cj then
					local slot = (cj - 1) * 8 + ci
					-- tint is part of the identity: many builds reuse one texture for
					-- both armies and separate them with ImageColor3 only
					local l = H.colorLum(H.anyOf(H.prop(r.f, "ImageColor3"), H.prop(r.f, "BackgroundColor3")))
					local tint = (not l) and "-" or ((l >= 0.5) and "l" or "d")
					local key = id .. "|" .. tint
					local g = groups[key]
					if not g then
						g = { id = id, key = key, n = 0, lum = 0, ln = 0, rows = {}, slots = {} }
						groups[key] = g
						order[#order + 1] = key
					end
					g.n = g.n + 1
					g.slots[#g.slots + 1] = slot
					g.rows[cj] = (g.rows[cj] or 0) + 1
					if l then g.lum, g.ln = g.lum + l, g.ln + 1 end
				end
			end
		end
	end
	return groups, order
end

function H.armySplit(groups, order)
	local cand = {}
	for _, id in ipairs(order) do
		local g = groups[id]
		if g.n <= 20 then cand[#cand + 1] = g end
	end
	if #cand < 2 then return nil, nil, "no piece images on the board" end
	local known, lo, hi = 0, math.huge, -math.huge
	for _, g in ipairs(cand) do
		if g.ln > 0 then
			g.lavg = g.lum / g.ln
			known = known + 1
			if g.lavg < lo then lo = g.lavg end
			if g.lavg > hi then hi = g.lavg end
		end
	end
	local A, B = {}, {}
	if known == #cand and (hi - lo) > 0.2 then
		local mid = (lo + hi) / 2
		for _, g in ipairs(cand) do
			if g.lavg >= mid then A[#A + 1] = g else B[#B + 1] = g end
		end
		if #A > 0 and #B > 0 then return A, B, "tint" end
	end
	for _, g in ipairs(cand) do
		local top, bot = 0, 0
		for _, sl in ipairs(g.slots) do
			if math.floor((sl - 1) / 8) < 4 then top = top + 1 else bot = bot + 1 end
		end
		if top >= bot then A[#A + 1] = g else B[#B + 1] = g end
	end
	if #A > 0 and #B > 0 then return A, B, "rows" end
	return nil, nil, "cannot tell the two armies apart"
end

-- the starting position written out from pixels, no asset ids and no FEN needed.
-- Unknowns: which army is white, whether the top row is rank 8 or rank 1, whether
-- the left column is the a- or the h-file, and (since the king and queen are the
-- only two singleton groups) which singleton is which. 16 combinations, and a
-- candidate is kept only when the 64 squares it implies ARE the chess start.
function H.deduceStart(lat, groups, order)
	local whiteG, blackG, why = H.armySplit(groups, order)
	if not whiteG then return nil, why end
	local function pawnRowOf(g)
		local best, bestN = nil, 0
		for r, n in pairs(g.rows) do
			if n > bestN then bestN, best = n, r end
		end
		return best, bestN
	end
	local function armyInfo(list, tag)
		local big, bigN = nil, 0
		for _, g in ipairs(list) do
			if g.n > bigN then bigN, big = g.n, g end
		end
		if not big or bigN < 6 then return nil, "no row of eight pawns visible [" .. tostring(tag) .. "]" end
		local pr, pn = pawnRowOf(big)
		if not pr then return nil, "pawns are not in a row" end
		local br = (pr <= 4) and (pr - 1) or (pr + 1)
		if br < 1 or br > 8 then return nil, "pawns are not in front of a back rank" end
		local bySlot = {}
		for _, g in ipairs(list) do
			if g ~= big then
				for _, sl in ipairs(g.slots) do
					if math.floor((sl - 1) / 8) + 1 == br then bySlot[sl] = g end
				end
			end
		end
		local back = 0
		local seenSlots = {}
		for sl in pairs(bySlot) do
			back = back + 1
			seenSlots[#seenSlots + 1] = sl
		end
		table.sort(seenSlots)
		if back < 8 then
			return nil, "back rank has " .. back .. " pieces, not 8 [" .. tostring(tag)
				.. " pawnrow=" .. tostring(pr) .. " backrow=" .. tostring(br)
				.. " slots=" .. table.concat(seenSlots, ",") .. "]"
		end
		return { pawns = big, pawnRow = pr, backRow = br, bySlot = bySlot }, nil
	end
	local WI, werr = armyInfo(whiteG, "A")
	if not WI then return nil, werr end
	local BI, berr = armyInfo(blackG, "B")
	if not BI then return nil, berr end
	local want = H.scanFromFen(START_BOARD_FEN)
	for _, vr in ipairs({ 1, -1 }) do
		for _, hf in ipairs({ 1, -1 }) do
			for _, cs in ipairs({ false, true }) do
				for _, qk in ipairs({ false, true }) do
					local board, ok = {}, true
					local function fillLetter(f, upper)
						local ch
						if f == 1 or f == 8 then ch = "R"
						elseif f == 2 or f == 7 then ch = "N"
						elseif f == 3 or f == 6 then ch = "B"
						else
							ch = qk and (f == 4 and "K" or "Q") or (f == 4 and "Q" or "K")
						end
						if not cs then
							return upper and ch or ch:lower()
						end
						return upper and ch:lower() or ch
					end
					for side, pair in ipairs({ { WI, true }, { BI, false } }) do
						local info = pair[1]
						local pawnCh = (side == 1) and (cs and "p" or "P") or (cs and "P" or "p")
						for _, sl in ipairs(info.pawns.slots) do
							local r, f = math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1
							if r == info.pawnRow then
								local fi = (hf == 1) and f or (9 - f)
								local rk = (vr == 1) and (9 - r) or r
								local idx = fi + (rk - 1) * 8
								if idx >= 1 and idx <= 64 then board[idx] = pawnCh end
							end
						end
						for sl, g in pairs(info.bySlot) do
							local r, f = math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1
							local fi = (hf == 1) and f or (9 - f)
							local rk = (vr == 1) and (9 - r) or r
							local idx = fi + (rk - 1) * 8
							if idx < 1 or idx > 64 then ok = false break end
							board[idx] = fillLetter(fi, side == 1)
						end
					end
					if ok then
						local same = true
						for i = 1, 64 do
							if (board[i] or "") ~= (want[i] or "") then same = false break end
						end
						if same then
							local map = {}
							map[WI.pawns.key] = cs and "p" or "P"
							map[BI.pawns.key] = cs and "P" or "p"
							for _, pair in ipairs({ { WI, 1 }, { BI, 2 } }) do
								local info, side = pair[1], pair[2]
								for sl, g in pairs(info.bySlot) do
									local f0 = ((sl - 1) % 8) + 1
									local f = (hf == 1) and f0 or (9 - f0)
									local ch
									if f == 1 or f == 8 then ch = "R"
									elseif f == 2 or f == 7 then ch = "N"
									elseif f == 3 or f == 6 then ch = "B"
									else ch = qk and (f == 4 and "K" or "Q") or (f == 4 and "Q" or "K")
									end
									if side == 1 then
										if cs then ch = ch:lower() end
									else
										if not cs then ch = ch:lower() end
									end
									map[g.key] = ch
								end
							end
							local geom = {}
							for sl = 1, 64 do
								local r, f = math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1
								local fi = (hf == 1) and f or (9 - f)
								local rk = (vr == 1) and (9 - r) or r
								geom[sl] = fi + (rk - 1) * 8
							end
							return { geom = geom, map = map, vr = vr, hf = hf, cs = cs, qk = qk }, nil
						end
					end
				end
			end
		end
	end
	return nil, "the pieces are not on their starting squares"
end

-- install a Geom.discovered lattice so the rest of the script needs no name knowledge
function H.adoptLattice(lat, info)
	local squares, frames = {}, {}
	for sl = 1, 64 do
		local f = lat.grid[sl]
		if f then
			local disp = H.slotToDisplay(math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1)
			local idx = (info and info.geom and info.geom[sl]) or disp
			squares[idx] = f
			frames[idx] = f
		end
	end
	Geom.discovered = { lat = lat, geom = info and info.geom, at = H.now() }
	Geom.frames = frames
	Geom.gui = info ~= nil
	if info then
		for k, v in pairs(info.map) do Geom.map[k] = v end
		Geom.fenText = START_BOARD_FEN .. " w - - 0 1"
	end
	guiCache.t = H.now()
	guiCache.board = lat.grid[1] and H.prop(lat.grid[1], "Parent") or nil
	guiCache.squares = squares
	return true
end

local labelFenAt, labelFen = -1e9, nil

-- choose between candidate grids: the one carrying the most piece images wins
function H.pickLattice(rects)
	local cands = H.latticeCandidates(rects, 3)
	if #cands == 0 then return nil, "no 8x8 grid of equal squares on screen" end
	local best, bestScore, bestGroups, bestOrder = nil, -1, nil, nil
	for _, lat in ipairs(cands) do
		local groups, order = H.piecesOn(lat, rects)
		local onBoard = 0
		for _, id in ipairs(order) do onBoard = onBoard + groups[id].n end
		local score = lat.count + onBoard * 4
		if score > bestScore then
			bestScore = score
			best, bestGroups, bestOrder = lat, groups, order
		end
	end
	if not best then return nil, "no usable 8x8 grid" end
	return best, nil, bestGroups, bestOrder
end

-- When the position is known (a session FEN or one the user pasted) but the texture
-- map is not, anchor the map: every texture group is labelled with the piece the FEN
-- puts on the squares it stands on. Unanimous groups only, and it has to account for
-- exactly two kings, so a wrong board/colour guess is rejected instead of poisoning
-- later reads. This is what keeps pixel mode working after the first move.
function H.anchorMap()
	if not Geom.discovered or not Geom.discovered.lat then return false, "no board located" end
	if next(Geom.map) ~= nil then return true, "map already learned" end
	local lat = Geom.discovered.lat
	-- a field-name guess ("fen") is exactly what fails on an unknown copy, so the
	-- generic walk is used here too; the pixel fallback is left out on purpose
	local fen = Geom.manualFen
	if type(fen) ~= "string" then
		fen = H.findFenIn(H.getSession(), 0)
	end
	if type(fen) ~= "string" then
		local ap = H.getApp()
		if H.isObject(ap) then fen = H.findFenIn(ap, 0) end
	end
	if type(fen) ~= "string" then
		fen = H.fenFromMoveList()
	end
	if type(fen) ~= "string" then return false, "no known position to learn from" end
	local tbl = H.scanFromFen(fen)
	local stones = 0
	for _ in pairs(tbl) do stones = stones + 1 end
	if stones < 4 then return false, "the known position is too empty to learn from" end
	local rects = H.collectRects()
	local groups, order = H.piecesOn(lat, rects)
	local localMap, mapped = {}, 0
	for _, key in ipairs(order) do
		local g = groups[key]
		local letter, conflict = nil, false
		for _, sl in ipairs(g.slots) do
			local idx = H.mapIdx(H.slotToDisplay(math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1), H.flipNow())
			local ch = tbl[idx]
			if not ch then
				conflict = true
			elseif letter and letter ~= ch then
				conflict = true
			else
				letter = ch
			end
		end
		if letter and not conflict then
			localMap[key] = letter
			mapped = mapped + 1
		end
	end
	local kings, white = 0, 0
	for _, ch in pairs(localMap) do
		if ch == "K" or ch == "k" then kings = kings + 1 end
		if ch == ch:upper() then white = white + 1 end
	end
	if mapped < 6 or kings < 1 or white < 1 then
		return false, "the screen and that FEN do not agree (mapped " .. mapped .. ")"
	end
	for k, v in pairs(localMap) do Geom.map[k] = v end
	Geom.driven = true
	-- The FEN we just learned from also carried the side to move. Seed both halves
	-- of that pair (what the board looks like, who is on move) so the pixel reader
	-- flips from a known truth instead of assuming White after every rescan.
	local now0 = H.fenFromTable(H.scanLattice())
	Geom.lastBoard = type(now0) == "string" and now0 or nil
	visualTurn = H.sideToMove(fen)
	return true, "learned " .. mapped .. " textures from the position"
end

-- the two entries the UI calls: locate() finds the board only, deduceNow() also
-- works out what each texture is by testing the board against the chess start
function H.locateOnly()
	local rects = H.collectRects(6000)
	if #rects == 0 then return nil, "no GUI elements found at all" end
	local lat, why = H.pickLattice(rects)
	if not lat then return nil, why end
	H.adoptLattice(lat, nil)
	return true, nil
end

function H.deduceNow()
	H.invalidateSweep()
	local rects = H.collectRects(6000)
	if #rects == 0 then return nil, "no GUI elements found at all" end
	local lat, why, groups, order = H.pickLattice(rects)
	if not lat then return nil, why end
	local info, dwhy = H.deduceStart(lat, groups, order)
	if not info then
		H.adoptLattice(lat, nil)
		return nil, dwhy .. " (board located, " .. lat.count .. "/64 squares)"
	end
	for id, ch in pairs(info.map) do
		-- keyed by texture+tint; learnedMap keeps its raw-texture keys so the
		-- name-based path (learnPieceTextures) is never overwritten with a guess
		Geom.map[id] = ch
	end
	H.adoptLattice(lat, info)
	Geom.driven = true
	labelFenAt, labelFen = -1e9, nil
	return true, nil
end

function H.deepFind()
	-- first try to read the whole position off the screen; if that fails the board
	-- is still located, so a session or pasted FEN can drive the squares
	local ok, why = H.deduceNow()
	if ok then return true, nil end
	if Geom.discovered then return nil, why end
	ok, why = H.locateOnly()
	if ok then return nil, "board located, piece types not identified" end
	return nil, why or "board not found"
end

-- pieces read straight off a Geom.discovered lattice, keyed by board index
function H.scanLattice()
	local tbl = {}
	if not Geom.discovered then return tbl end
	local lat = Geom.discovered.lat
	if not lat then return tbl end
	local rects = H.collectRects()
	local groups, order = H.piecesOn(lat, rects)
	local map = Geom.map
	local geom = Geom.discovered.geom
	for _, id in ipairs(order) do
		local g = groups[id]
		-- Geom.map is keyed by texture+tint, learnedMap by texture alone
		local ch = map[id] or learnedMap[g.id]
		if ch then
			for _, sl in ipairs(g.slots) do
				local idx = geom and geom[sl] or H.slotToDisplay(math.floor((sl - 1) / 8) + 1, ((sl - 1) % 8) + 1)
				if userFlip then idx = H.mapIdx(idx, true) end
				tbl[idx] = ch
			end
		end
	end
	return tbl
end

-- one-screen summary of what is actually in the game, for the diagnostics button
function H.dumpTree(maxLines)
	-- v21: this runs from a button press, so it is allowed a bigger budget than the
	-- repeating tick, but it still descends children instead of pulling every
	-- descendant at once: RoChess! keeps thousands of parts under Workspace and
	-- materialising them to print 60 lines was part of what stalled the thread.
	local out = {}
	local n = 0
	local seen = {}
	maxLines = maxLines or 60
	H.sweep(true, 60)
	for _, o in ipairs(Sweep.insts) do
		if n >= maxLines then
			out[#out + 1] = "... capped at " .. maxLines .. " of " .. H.sweepStat()
			return out, true
		end
		if not seen[o] then
			seen[o] = true
			local nm = tostring(H.prop(o, "Name"))
			local sz = H.prop(o, "AbsoluteSize")
			local w = H.axisNum(sz and H.prop(sz, "X")) or 0
			local h = H.axisNum(sz and H.prop(sz, "Y")) or 0
			local depth, p = 0, H.prop(o, "Parent")
			while p and depth < 8 do depth, p = depth + 1, H.prop(p, "Parent") end
			out[#out + 1] = string.rep("  ", depth) .. nm .. " [" .. tostring(H.classOf(o))
				.. " " .. math.floor(w) .. "x" .. math.floor(h) .. "]"
			n = n + 1
		end
	end
	out[#out + 1] = "stats: " .. H.sweepStat()
	local ws = H.serviceOf("Workspace")
	if ws then
		-- one level only, and via GetChildren: GetDescendants() would build the whole
		-- 20k-part list just to print the first few names
		local okC, got = H.callM(ws, "GetChildren")
		local kids = (okC and type(got) == "table") and got or {}
		local t = {}
		for _, k in ipairs(kids) do t[#t + 1] = tostring(H.prop(k, "Name")) end
		out[#out + 1] = "Workspace (first " .. #kids .. "): " .. table.concat(t, ", ")
	end
	return out, false
end

-- a FEN that the game itself prints somewhere on screen
function H.fenInLabels()
	H.sweep()
	return Sweep.fen
end

-- a position assembled purely from the screen, used when the game publishes no FEN
function H.pixelFen()
	if not Geom.driven then return nil end
	local tbl = H.scanLattice()
	local stones, kings = 0, 0
	for _, ch in pairs(tbl) do
		stones = stones + 1
		if ch == "K" or ch == "k" then kings = kings + 1 end
	end
	-- a normal position has one king per side; refuse anything else rather than
	-- hand the analyzer a half-read board
	if kings < 1 or kings > 2 or stones < 2 then return nil end
	local boardPart = H.fenFromTable(tbl)
	if type(boardPart) ~= "string" then return nil end
	-- With no FEN published the side to move has to be inferred: watch the board
	-- change and alternate the turn, so the two armies keep trading moves in order.
	if boardPart ~= Geom.lastBoard then
		if Geom.lastBoard == nil then
			-- first read of this board: the opening position belongs to White, and
			-- anything else is assumed playable now (the colour buttons override it,
			-- and a wrong guess only delays a hint by one tick)
			visualTurn = (boardPart == START_BOARD_FEN) and "w" or ourColor()
		else
			visualTurn = (visualTurn == "w") and "b" or "w"
		end
		Geom.lastBoard = boardPart
	end
	local turn = visualTurn or ourColor() or "w"
	Geom.fenText = boardPart .. " " .. turn .. " - - 0 1"
	return Geom.fenText
end
	return {
		deepFind = function() return H.deepFind() end,
		scanLattice = function() return H.scanLattice() end,
		fenInLabels = function() return H.fenInLabels() end,
		pixelFen = function() return H.pixelFen() end,
		dumpTree = function(n) return H.dumpTree(n) end,
		deduceNow = function() return H.deduceNow() end,
		locate = function() return H.locateOnly() end,
		info = function() return Geom.discovered end,
		msg = function() return Geom.msg end,
		-- what the sweep actually sees, for the diagnostics button and for tests
		dbg = function()
			local rects = H.collectRects(6000)
			local lat, why, groups, order = H.pickLattice(rects)
			if not lat then return "rects=" .. #rects .. " lattice: " .. tostring(why) end
			local out = { "rects=" .. #rects, "cells=" .. lat.count, "groups=" .. #order }
			for _, k in ipairs(order) do
				local g = groups[k]
				local rs = {}
				for r in pairs(g.rows) do rs[#rs + 1] = r end
				table.sort(rs)
				local parts = {}
				for _, r in ipairs(rs) do parts[#parts + 1] = r .. "x" .. g.rows[r] end
				local sls = {}
				for _, sl in ipairs(g.slots) do sls[#sls + 1] = sl end
				table.sort(sls)
				out[#out + 1] = tostring(g.id):sub(-14) .. "|" .. g.n .. "@" .. table.concat(parts, ",")
					.. "[" .. table.concat(sls, ",") .. "]"
			end
			local A, B, how = H.armySplit(groups, order)
			local function names(list)
				local t = {}
				for _, g in ipairs(list or {}) do t[#t + 1] = tostring(g.id):sub(-8) .. ":" .. g.n end
				return table.concat(t, "+")
			end
			out[#out + 1] = "split=" .. tostring(how)
			out[#out + 1] = "A=" .. names(A)
			out[#out + 1] = "B=" .. names(B)
			return table.concat(out, " ")
		end,
		anchor = function() return H.anchorMap() end,
		forgetMap = function() Geom.map = {} Geom.lastBoard = nil end,
		pieces = function() local c = 0 for _ in pairs(Geom.map) do c = c + 1 end return c end,
		roots = function() local c = 0 for _ in ipairs(H.guiRoots()) do c = c + 1 end return c end,
	}
end

Discovery = H.buildDiscovery()

local learnAt = 0
-- -1e9, not 0: the fake/real clock starts near zero, and a zero start silently
-- swallowed the very first anchoring attempt
local anchorAt = -1e9
function H.scanBoard()
	if not orientation then H.ensureGui() end
	-- a located board with no learned textures is blind as soon as the game moves:
	-- anchor them against whatever position is currently known
	if Geom.discovered and next(Geom.map) == nil and H.now() - anchorAt > 4000 then
		anchorAt = H.now()
		local okA, whyA = Discovery.anchor()
		if okA and whyA ~= "map already learned" then H.say("Pixel read armed: " .. H.clip(whyA, 40)) end
	end
	local fen = H.fenFromSession()
	if type(fen) == "string" and fen:find("/") then
		if learningOn and H.now() - learnAt > 8000 then
			learnAt = H.now()
			pcall(H.learnPieceTextures, fen)
		end
		return H.scanFromFen(fen), fen
	end
	if guiCache.board or H.ensureGui() then return H.scanVisual(), nil end
	return {}, nil
end

--------------------------------------------------------------------------------
-- move generation (pseudo-legal + king safety): book validation and rescue play
--------------------------------------------------------------------------------


function H.pieceValue(p)
	return p and (PIECE_VALUE[p:lower()] or 0) or 0
end

function H.colorOfPiece(p)
	if not p then return nil end
	return (p == p:upper()) and "w" or "b"
end

function H.fileOf(i) return (i - 1) % 8 + 1 end
function H.rankOf(i) return math.floor((i - 1) / 8) + 1 end
function H.idxOf(f, r)
	if f < 1 or f > 8 or r < 1 or r > 8 then return nil end
	return f + (r - 1) * 8
end

function H.isAttacked(tbl, sq, by)
	if not sq then return false end
	local f, r = H.fileOf(sq), H.rankOf(sq)
	for _, d in ipairs(KNIGHT_STEPS) do
		local p = tbl[H.idxOf(f + d[1], r + d[2])]
		if p and H.colorOfPiece(p) == by and p:lower() == "n" then return true end
	end
	for _, d in ipairs(KING_STEPS) do
		local p = tbl[H.idxOf(f + d[1], r + d[2])]
		if p and H.colorOfPiece(p) == by and p:lower() == "k" then return true end
	end
	local pd = (by == "w") and -1 or 1
	for _, df in ipairs({ -1, 1 }) do
		local p = tbl[H.idxOf(f + df, r + pd)]
		if p and H.colorOfPiece(p) == by and p:lower() == "p" then return true end
	end
	for _, dirs in ipairs({ BISHOP_DIRS, ROOK_DIRS }) do
		for _, d in ipairs(dirs) do
			local nf, nr = f + d[1], r + d[2]
			while nf >= 1 and nf <= 8 and nr >= 1 and nr <= 8 do
				local p = tbl[H.idxOf(nf, nr)]
				if p then
					local c = H.colorOfPiece(p)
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

function H.kingSquare(tbl, color)
	local want = (color == "w") and "K" or "k"
	for i = 1, 64 do
		if tbl[i] == want then return i end
	end
	return nil
end

function H.pushMove(out, tbl, from, to, promo)
	local mover = tbl[from]
	local victim = tbl[to]
	if victim and H.colorOfPiece(victim) == H.colorOfPiece(mover) then return end
	local saved, taken = tbl[from], tbl[to]
	tbl[from], tbl[to] = nil, mover
	local promoteTo = nil
	if promo and mover == "P" and H.rankOf(to) == 8 then promoteTo = promo:upper() end
	if promo and mover == "p" and H.rankOf(to) == 1 then promoteTo = promo end
	if promoteTo then tbl[to] = promoteTo end
	local safe = true
	if mover == "K" or mover == "k" then
		safe = not H.isAttacked(tbl, to, (mover == "K") and "b" or "w")
	else
		local k = H.kingSquare(tbl, H.colorOfPiece(mover))
		safe = not k or not H.isAttacked(tbl, k, (H.colorOfPiece(mover) == "w") and "b" or "w")
	end
	tbl[from], tbl[to] = saved, taken
	if not safe then return end
	local uci = H.idxToUci(from, to, promoteTo and promoteTo:lower() or nil)
	out[#out + 1] = {
		uci = uci, from = from, to = to,
		capture = taken,
		victimValue = H.pieceValue(taken),
		attackedAfter = H.isAttacked(tbl, to, (H.colorOfPiece(mover) == "w") and "b" or "w"),
		adv = H.rankMove(uci),
	}
end

function H.legalMovesFromTable(tbl, side)
	local out = {}
	if type(tbl) ~= "table" then return out end
	side = side or ourColor()
	for from = 1, 64 do
		local p = tbl[from]
		if p and H.colorOfPiece(p) == side then
			local f, r = H.fileOf(from), H.rankOf(from)
			local pl = p:lower()
			if pl == "p" then
				local d = (side == "w") and 1 or -1
				local home = (side == "w") and 2 or 7
				local one = H.idxOf(f, r + d)
				if one and not tbl[one] then
					H.pushMove(out, tbl, from, one)
					local two = H.idxOf(f, r + 2 * d)
					if r == home and two and not tbl[two] then H.pushMove(out, tbl, from, two) end
				end
				for _, df in ipairs({ -1, 1 }) do
					local cap = H.idxOf(f + df, r + d)
					if cap and tbl[cap] and H.colorOfPiece(tbl[cap]) ~= side then
						for _, pr in ipairs({ "q", "r", "b", "n" }) do H.pushMove(out, tbl, from, cap, pr) end
					end
				end
			elseif pl == "n" or pl == "k" then
				for _, d in ipairs(pl == "n" and KNIGHT_STEPS or KING_STEPS) do
					local to = H.idxOf(f + d[1], r + d[2])
					if to then H.pushMove(out, tbl, from, to) end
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
						local to = H.idxOf(nf, nr)
						if tbl[to] then
							if H.colorOfPiece(tbl[to]) ~= side then H.pushMove(out, tbl, from, to) end
							break
						end
						H.pushMove(out, tbl, from, to)
						nf, nr = nf + d[1], nr + d[2]
					end
				end
			end
		end
	end
	return out
end

function H.legalMoves()
	local tbl = H.scanBoard()
	return H.legalMovesFromTable(tbl, ourColor())
end

--------------------------------------------------------------------------------
-- reading the position from the game's OWN MOVE LIST
--
-- The RoChess panel lists every move in algebraic form ("1.", "e4", "e5", "Nf3") as
-- ordinary TextLabels (see the user's screenshots). Most copies never publish a
-- FEN to the client at all, so replaying that list from the starting position is the
-- most reliable name-free source there is: it yields the exact board, the side to
-- move, castling rights and the en-passant square without recognising a single piece
-- picture. A label that does not fit the position aborts the replay with a reason.
--------------------------------------------------------------------------------
local function clone64(t)
	local c = {}
	for i = 1, 64 do c[i] = t[i] end
	return c
end

function H.idxToName(i)
	return string.char(96 + H.fileOf(i)) .. tostring(H.rankOf(i))
end

function H.isSanText(t)
	if type(t) ~= "string" then return false end
	t = H.trim(t)
	if #t < 2 or #t > 9 then return false end
	if t:match("^%d+[%.%)%]]$") then return false end
	t = (t:gsub("[+%-#!?]+$", ""))
	if t == "" then return false end
	-- a raw uci ("b1c3") would otherwise read as a legal SAN shape
	if t:match("^[a-h][1-8][a-h][1-8][qrbn]?$") then return false end
	if t == "O-O" or t == "O-O-O" or t == "0-0" or t == "0-0-0" then return true end
	return t:match("^[KQRBN]?[a-h]?[1-8]?x?[a-h][1-8]$") ~= nil
		or t:match("^[KQRBN]?[a-h]?[1-8]?x[a-h][1-8]=[QRNB]$") ~= nil
end

-- the move generator deliberately has no castling (a click-based bot never needs
-- it), so the two king/rook pairs are produced here for the replay only
function H.castleMove(tbl, side, long)
	local rank = (side == "w") and 1 or 8
	local e = H.idxOf(5, rank)
	local g = H.idxOf(long and 3 or 7, rank)
	local mid = H.idxOf(long and 4 or 6, rank)
	local rookFrom = H.idxOf(long and 1 or 8, rank)
	if tbl[e] ~= (side == "w" and "K" or "k") then return nil end
	if tbl[rookFrom] ~= (side == "w" and "R" or "r") then return nil end
	if tbl[mid] or tbl[g] then return nil end
	return { uci = H.idxToUci(e, g), from = e, to = g, rook = { rookFrom, H.idxOf(long and 4 or 5, rank) } }
end

function H.sanForMove(tbl, mv, legal)
	local p = tbl[mv.from]
	if not p then return "" end
	if p:lower() == "p" then
		local s = mv.capture and (string.char(96 + H.fileOf(mv.from)) .. "x" .. H.idxToName(mv.to))
			or H.idxToName(mv.to)
		local pr = mv.uci:match("[qrbn]$")
		if pr then s = s .. "=" .. pr:upper() end
		return s
	end
	local s = p:upper()
	local same, sameFile, sameRank = 0, 0, 0
	for _, o in ipairs(legal) do
		if o.to == mv.to and o.from ~= mv.from and tbl[o.from] == p then
			same = same + 1
			if H.fileOf(o.from) == H.fileOf(mv.from) then sameFile = sameFile + 1 end
			if H.rankOf(o.from) == H.rankOf(mv.from) then sameRank = sameRank + 1 end
		end
	end
	if same > 0 then
		if sameFile == 0 then s = s .. string.char(96 + H.fileOf(mv.from))
		elseif sameRank == 0 then s = s .. tostring(H.rankOf(mv.from))
		else s = s .. H.idxToName(mv.from) end
	end
	if mv.capture then s = s .. "x" end
	return s .. H.idxToName(mv.to)
end

-- labels are read where they stand on screen: a move list is rows of left-to-right
-- entries, and the move number is its own label ("5." then "Ng5" then "Qe7+")
-- text entries collected by H.sweep, arranged into the order the game listed them
function H.orderSan(items)
	local found = {}
	for _, e in ipairs(items or {}) do
		if H.isSanText(e.t) then
			found[#found + 1] = { san = H.trim(e.t), x = e.x or 0, y = e.y or 0, h = e.h or 20 }
		end
	end
	if #found == 0 then return nil, "no move list text on screen" end
	table.sort(found, function(a, b)
		if a.y ~= b.y then return a.y < b.y end
		return a.x < b.x
	end)
	local rows, row = {}, nil
	for _, f in ipairs(found) do
		if row and math.abs(f.y - row.y) <= math.max(10, f.h * 0.7) then
			row[#row + 1] = f
		else
			row = { y = f.y }
			row[#row + 1] = f
			rows[#rows + 1] = row
		end
	end
	local out = {}
	for _, r in ipairs(rows) do
		table.sort(r, function(a, b) return a.x < b.x end)
		for _, f in ipairs(r) do out[#out + 1] = f.san end
	end
	if #out == 0 then return nil, "the move list is empty" end
	return out, nil
end

-- v21: reads the single shared sweep, so it no longer walks anything itself
function H.sanLabels()
	H.sweep()
	if Sweep.sans then return Sweep.sans, nil end
	return nil, Sweep.sanWhy or "no move list text on screen"
end

function H.replaySan(sans)
	local tbl = H.scanFromFen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR")
	local rights, ep, halfmove, fullmove = "KQkq", "-", 0, 1
	local side = "w"
	for i, raw in ipairs(sans) do
		local want = (raw:gsub("[+%#!?]+$", ""))
		local mv
		if want == "O-O" or want == "0-0" then
			mv = H.castleMove(tbl, side, false)
		elseif want == "O-O-O" or want == "0-0-0" then
			mv = H.castleMove(tbl, side, true)
		else
			local legal = H.legalMovesFromTable(tbl, side)
			for _, o in ipairs(legal) do
				if H.sanForMove(tbl, o, legal) == want then mv = o break end
			end
		end
		if not mv then
			return nil, "move " .. i .. " (" .. raw .. ") is not legal in the replayed position"
		end
		local p = tbl[mv.from]
		local victim = tbl[mv.to]
		-- castling rights: a king move, or a rook leaving / arriving on / being
		-- captured on its corner, retires that half of the right
		local function corner(sq, piece)
			if sq == 1 and piece == "R" then rights = (rights:gsub("Q", "")) end
			if sq == 8 and piece == "R" then rights = (rights:gsub("K", "")) end
			if sq == 57 and piece == "r" then rights = (rights:gsub("q", "")) end
			if sq == 64 and piece == "r" then rights = (rights:gsub("k", "")) end
		end
		corner(mv.from, p)
		if victim then corner(mv.to, victim) end
		if p == "K" then rights = (rights:gsub("[KQ]", "")) end
		if p == "k" then rights = (rights:gsub("[kq]", "")) end
		ep = "-"
		if p:lower() == "p" and math.abs(H.rankOf(mv.to) - H.rankOf(mv.from)) == 2 then
			ep = H.idxToName(H.idxOf(H.fileOf(mv.from), (H.rankOf(mv.from) + H.rankOf(mv.to)) / 2))
		end
		halfmove = (p:lower() == "p" or victim) and 0 or (halfmove + 1)
		tbl[mv.from] = nil
		local pr = mv.uci:match("[qrbn]$")
		tbl[mv.to] = pr and (side == "w" and pr:upper() or pr) or p
		if mv.rook then
			tbl[mv.rook[2]] = tbl[mv.rook[1]]
			tbl[mv.rook[1]] = nil
		end
		if side == "b" then fullmove = fullmove + 1 end
		side = (side == "w") and "b" or "w"
	end
	local board = H.fenFromTable(tbl)
	if type(board) ~= "string" then return nil, "the replayed position has no king" end
	if rights == "" then rights = "-" end
	return board .. " " .. side .. " " .. rights .. " " .. ep .. " " .. halfmove .. " " .. fullmove, nil
end

local moveListAt, moveListKey, moveListFen, moveListWhy = -1e9, nil, nil, nil

function H.fenFromMoveList()
	if H.now() - moveListAt < 3000 then return moveListFen, moveListWhy end
	moveListAt = H.now()
	local sans, err = H.sanLabels()
	if not sans then
		moveListFen, moveListWhy = nil, err
		return nil, moveListWhy
	end
	local key = table.concat(sans, " ")
	if key == moveListKey then return moveListFen, moveListWhy end
	moveListKey = key
	local fen, why = H.replaySan(sans)
	moveListFen, moveListWhy = fen, why
	if fen then H.say("Position rebuilt from the move list (" .. #sans .. " moves)") end
	return fen, why
end

--------------------------------------------------------------------------------
-- http + json
--------------------------------------------------------------------------------
function H.urlEncode(s)
	s = tostring(s or "")
	return (s:gsub("[^%w%.%-_]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

-- Small recursive JSON reader: loadstring is disabled on Delta/Android, so this
-- cannot be done with the usual "return json" trick.
function H.decodeJson(str)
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

function H.httpJson(url, budgetMs)
	if type(request) ~= "function" then return nil, "no http" end
	local ok, res = pcall(function()
		return request({
			Url = url,
			Method = "GET",
			Headers = { ["Accept"] = "application/json", ["User-Agent"] = "rochess-helper/18" },
		})
	end)
	if not ok then return nil, H.fmtMsg(tostring(res)) end
	if type(res) ~= "table" then return nil, "bad response" end
	local code = tonumber(res.StatusCode) or 0
	if code ~= 200 then return nil, "http " .. code end
	local body = res.Body
	if type(body) ~= "string" then return nil, "empty body" end
	if not body:find("{", 1, true) then return nil, H.clip(H.trim(body), 40) end
	return H.decodeJson(body) or nil, "unparseable"
end

--------------------------------------------------------------------------------
-- providers (verified live 2026-12: lichess cloud Stockfish + lichess tablebases)
--------------------------------------------------------------------------------
function H.countStones(fen)
	local n = 0
	for _ in pairs(H.scanFromFen(fen)) do n = n + 1 end
	return n
end

local cloudCache = {}

function H.runCloud(fen, depth, budgetMs)
	local key = H.baseFen(fen)
	local hit = cloudCache[key]
	if hit and H.now() - hit.t < 120000 then return hit.res, "cached" end
	local j, why = H.httpJson("https://lichess.org/api/cloud-eval?fen=" .. H.urlEncode(key)
		.. "&multiPv=3", budgetMs)
	if not j then return nil, why end
	local pvs = j.pvs or j.moves
	if type(pvs) ~= "table" or #pvs == 0 then return nil, "no lines" end
	local best, bestScore = nil, nil
	local ourSide = ourColor()
	for i, line in ipairs(pvs) do
		local mv = H.firstToken(type(line.moves) == "string" and line.moves or line.uci)
		if mv and H.validUci(mv) then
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
					pv = H.clip(line.moves or "", 60),
					src = "cloud",
				}
			end
		end
	end
	if not best then return nil, "no usable move" end
	cloudCache[key] = { res = best, t = H.now() }
	return best, nil
end

function H.runTable(fen, depth, budgetMs)
	local key = H.baseFen(fen)
	if H.countStones(key) > 6 then return nil, "too many pieces" end
	local j, why = H.httpJson("https://tablebase.lichess.ovh/standard?fen=" .. H.urlEncode(key), budgetMs)
	if not j then return nil, why end
	local moves = j.moves
	if type(moves) ~= "table" or #moves == 0 then return nil, "no tablebase moves" end
	local best
	for _, m in ipairs(moves) do
		local mv = type(m.uci) == "string" and m.uci or nil
		if mv and H.validUci(mv) then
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
	{ id = "cloud", label = "lichess cloud SF", fn = H.runCloud },
	{ id = "table", label = "lichess tablebase", fn = H.runTable },
}

--------------------------------------------------------------------------------
-- local opening book (instant, no network)
--------------------------------------------------------------------------------
local bookWhite = { "d2d4", "c2c4", "g1f3", "e2e4", "b1c3" }
local bookBlack = { "e7e5", "c7c5", "d7d5", "g8f6", "e7e6", "c7c6", "d7d6" }
local bookTried = {}
local plyFromFen = function(fen)
	local full = tonumber(tostring(fen):match("%S+%s+%S+%s+%S+%s+%S+%s+%d+%s+(%d+)")) or 1
	local side = H.sideToMove(fen)
	return (full - 1) * 2 + (side == "w" and 1 or 0)
end

function H.bookMove(fen)
	if plyFromFen(fen) > 8 then return nil end
	local side = H.sideToMove(fen)
	local list = (side == ourColor()) and bookWhite or bookBlack
	local tbl = H.scanFromFen(fen)
	local legal = H.legalMovesFromTable(tbl, side)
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
function H.rescueMove(fen)
	local tbl = H.scanFromFen(fen)
	local side = H.sideToMove(fen)
	local moves = H.legalMovesFromTable(tbl, side)
	if #moves == 0 then return nil end
	local best, bestScore = nil, nil
	local centre = 4.5
	for _, m in ipairs(moves) do
		local score = 0
		if m.capture then score = score + m.victimValue * 3 end
		if not m.attackedAfter then score = score + 1.5 end
		local f, r = H.fileOf(m.to), H.rankOf(m.to)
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
function H.providerTimeLeft()
	if not pool then return 0 end
	return math.max(0, Config.thinkMs + 700 - (H.now() - pool.t0))
end

function H.cooled(id)
	local t = cooldowns[id]
	return type(t) == "number" and H.now() < t
end

function H.handleAnalyzeFail(id)
	netFails = netFails + 1
	cooldowns[id] = H.now() + math.min(18000, 4000 + 2500 * netFails)
end

function H.handleAnalyzeOk(id)
	if netFails > 0 then netFails = math.max(0, netFails - 1) end
	cooldowns[id] = nil
end

function H.addCand(list, res, label)
	if not res or not H.validUci(res.move) then return end
	if rejectedMoves[res.move] then return end
	local score = tonumber(res.score)
	if not score then
		local cp, mate = H.normEval(res.eval, ourColor())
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

function H.finishPool(myPool)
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

function H.selectFromPool()
	if not pool or not pool.results then return nil end
	for _, c in ipairs(pool.results) do
		if not rejectedMoves[c.move] then return c end
	end
	return nil
end

--------------------------------------------------------------------------------
-- round runner
--------------------------------------------------------------------------------
function H.startPool(fen)
	local myPool = { t0 = H.now(), fen = fen, cand = {}, results = nil, pick = nil, done = false, running = 0 }
	pool = myPool
	local order = {}
	for i, p in ipairs(providers) do order[i] = p end
	if H.countStones(fen) <= 6 then
		table.sort(order, function(a, b) return a.id == "table" and b.id ~= "table" end)
	end
	-- the book answers instantly for openings and is trusted by the engine line
	local bk = H.bookMove(fen)
	if bk then
		H.addCand(myPool.cand, { move = bk.uci, score = 8, depth = 20 }, "book")
	end
	for _, p in ipairs(order) do
		if not H.cooled(p.id) then
			myPool.running = myPool.running + 1
			task.spawn(function()
				local budget = H.clamp(H.providerTimeLeft(), 250, 6000)
				local ok, res, why = pcall(p.fn, fen, Config.depth, budget)
				if myPool ~= pool then return end
				if ok and type(res) == "table" then
					H.addCand(myPool.cand, res, p.label)
					H.handleAnalyzeOk(p.id)
				else
					H.handleAnalyzeFail(p.id)
					H.say(p.label .. ": " .. H.clip(H.fmtMsg(ok and (why or "no answer") or tostring(res)), 60))
				end
				myPool.running = myPool.running - 1
				if myPool.running <= 0 then H.finishPool(myPool) end
			end)
		end
	end
	if myPool.running == 0 and #myPool.cand == 0 then
		local rc = H.rescueMove(fen)
		if rc then
			H.addCand(myPool.cand, { move = rc.uci, score = rc.victimValue or 0, depth = 0 }, "fallback")
		end
	end
	if myPool.running == 0 then
		H.finishPool(myPool)
		if #myPool.results == 0 then
			pool = nil
			return false
		end
	end
	return true
end

-- synchronous one-shot analysis, bounded by timeoutSec overall
function H.analyze(fen, depth, timeoutSec)
	local budget = H.clamp((timeoutSec or (Config.thinkMs / 1000)) * 1000, 800, 14000)
	local deadline = H.now() + budget
	local lastWhy = "no answer"
	for _, p in ipairs(providers) do
		local left = deadline - H.now()
		if left < 150 then break end
		local ok, res, why = pcall(p.fn, fen, depth or Config.depth, H.clamp(left, 150, 4000))
		if ok and type(res) == "table" and H.validUci(res.move) then return res, p.label end
		lastWhy = (type(res) == "string" and res) or (type(why) == "string" and why) or lastWhy
		H.say(p.label .. ": " .. H.clip(H.fmtMsg(lastWhy), 60))
	end
	return nil, lastWhy
end

--------------------------------------------------------------------------------
-- drawing the hint
--------------------------------------------------------------------------------
local drawnLabels = {}
local arrowName = "urochess"

function H.clearDrawn()
	for i = #drawnLabels, 1, -1 do
		local l = drawnLabels[i]
		if l then pcall(function() l:Destroy() end) end
		drawnLabels[i] = nil
	end
	local a = H.getApp()
	local b = a and (H.prop(a, "board") or H.prop(a, "Board"))
	if b then
		if type(H.prop(b, "setArrow")) == "function" then
			pcall(function() b:setArrow(arrowName, 0, 0) end)
		end
		if type(H.prop(b, "removeArrow")) == "function" then
			pcall(function() b:removeArrow(arrowName) end)
		end
	end
end

function H.markSquare(f, txt)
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

function H.setHint(uci)
	if not H.validUci(uci) then return end
	H.clearDrawn()
	local fromIdx, toIdx = H.uciToIdx(uci)
	local a = H.getApp()
	local b = a and (H.prop(a, "board") or H.prop(a, "Board"))
	if b and type(H.prop(b, "setArrow")) == "function" then
		pcall(function() b:setArrow(arrowName, fromIdx, toIdx) end)
	end
	H.markSquare(H.frameOf(fromIdx), "FROM")
	H.markSquare(H.frameOf(toIdx), uci:sub(3, 4):upper())
	hintText = uci
	H.refreshUiWidgets()
end

--------------------------------------------------------------------------------
-- applying a move
--------------------------------------------------------------------------------
local sessionMoveWarned = false

function H.countUcis(s)
	if not H.isObject(s) then return nil end
	local u = H.prop(s, "ucis")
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

function H.lastUci(s)
	if not H.isObject(s) then return nil end
	local u = H.prop(s, "ucis")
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
function H.sendSessionMove(fromIdx, toIdx, promoId)
	local a = H.getApp()
	if not H.isObject(a) then return false end
	local fn = H.prop(a, "onBoardMove")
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
		warn("[RoChess] onBoardMove: " .. H.clip(H.fmtMsg(r1 or r2 or r3), 160))
	end
	return false
end

-- Did the game actually play our move? Returns (advanced, wrongMovePlayed).
-- Only real state changes count: a longer move list, or our piece arriving on the
-- target square. "It is still our turn" proves nothing, so it is never used.
function H.fenAdvanced(before, s, uci)
	local sess = H.getSession() or s
	local after = H.countUcis(sess)
	if type(before) == "number" and after ~= nil and after >= before + 1 then
		local last = H.lastUci(sess)
		if type(last) == "string" then
			if last:sub(1, 4) == uci:sub(1, 4) then return true, false end
			return true, true
		end
		return true, false
	end
	local _, toIdx = H.uciToIdx(uci)
	local f = H.fenFromSession()
	local tbl
	if type(f) == "string" then
		tbl = H.scanFromFen(f)
	else
		-- builds that show the board but never publish a FEN: compare the screen
		-- instead. Without this, every move on such a build looks unconfirmed, so
		-- autoplay rejected its own good moves and printed no hint at all.
		guiCache.t = 0
		tbl = H.scanVisual()
	end
	local mover = tbl[toIdx]
	if mover then return (mover == mover:upper()) == (ourColor() == "w"), false end
	return false, false
end

function H.centerOf(f)
	local cx, cy = H.rectCenter(f)
	if cx == nil then return nil end
	local ok, v = pcall(function() return Vector2.new(cx, cy) end)
	if ok then return v end
	return nil
end

local virtualUser = nil
function H.getVirtualUser()
	if virtualUser then return virtualUser end
	local ok, pl = pcall(function() return game:GetService("Players").LocalPlayer end)
	if not ok or not pl then return nil end
	virtualUser = H.findChildOfClass(pl, "VirtualUser")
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
function H.gvar(name)
	local v = H.prop(genv, name)
	if v ~= nil then return v end
	return H.prop(_G, name)
end

-- No GUI click API is standard across executors, so each one is tried in turn.
-- v18.1: VirtualUser is an Instance, and the old rawget(vu, "ClickButton1") threw
-- "invalid argument #1 to 'rawget' (table expected, got Instance)" before any tap
-- happened - that is what made every autoplay attempt fail.
function H.clickOnce(f)
	if not f then return false end
	local p = H.centerOf(f)
	local vu = H.getVirtualUser()
	if vu and p and type(H.prop(vu, "ClickButton1")) == "function" then
		if pcall(function() vu:ClickButton1(p) end) then return true end
	end
	for _, name in ipairs({ "firetouchinterest", "firetouchinterest2" }) do
		local fn = H.gvar(name)
		if type(fn) == "function" then
			local down = pcall(fn, f, 0, false)
			local up = pcall(fn, f, 0, true)
			if down and up then return true end
		end
	end
	local fc = H.gvar("fireclick")
	if type(fc) == "function" and pcall(fc, f) then return true end
	if type(syn) == "table" and type(H.prop(syn, "fireclick")) == "function" then
		if pcall(function() return syn.fireclick(f) end) then return true end
	end
	if pcall(function()
		f.MouseButton1Down:Fire()
		f.MouseButton1Up:Fire()
	end) then return true end
	if pcall(function() f.MouseButton1Click:Fire() end) then return true end
	return pcall(function() return f:Activate() end) == true
end

function H.tapFrames(a, b)
	if not a or not b then return false end
	if not H.clickOnce(a) then return false end
	task.wait(0.12)
	return H.clickOnce(b)
end

function H.attemptMove(uci, fl)
	local fromIdx, toIdx = H.uciToIdx(uci)
	local promo = uci:match("[qrbn]$")
	local promoId = promo and ({ q = 5, r = 4, b = 3, n = 2 })[promo] or 0
	if H.sendSessionMove(H.mapIdx(fromIdx, fl), H.mapIdx(toIdx, fl), promoId) then return true end
	return H.tapFrames(H.frameForBoardIdx(fromIdx, fl), H.frameForBoardIdx(toIdx, fl))
end

function H.waitForConfirm(before, s, uci, ms)
	local deadline = H.now() + ms
	repeat
		local adv, bad = H.fenAdvanced(before, s, uci)
		if adv then return true, bad end
		task.wait(0.1)
	until H.now() > deadline
	return H.fenAdvanced(before, s, uci)
end

function H.rejectedCount()
	local n = 0
	for _ in pairs(rejectedMoves) do n = n + 1 end
	return n
end

function H.pruneRejected()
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

function H.applyPick(uci, source)
	if not H.validUci(uci) then return end
	if source == "fallback" then
		hintText = uci .. " | no cloud yet"
		if Config.hints then H.setHint(uci) end
		H.refreshUiWidgets()
		return
	end
	if not Config.autoplay then
		if Config.hints then H.setHint(uci) end
		return
	end
	if confirmTapAt ~= NEVER_TAPPED and H.now() - confirmTapAt < 1200 then return end
	confirmTapAt = H.now()

	local s = H.getSession()
	local before = H.countUcis(s)
	if not H.attemptMove(uci, H.flipNow()) then
		H.say("No board found to click - read the hint text")
		return
	end
	local confirmed, wrong = H.waitForConfirm(before, s, uci, 2500)

	-- Either nothing happened (the game ignored those square indices) or a mirrored
	-- square moved. Both mean our frame / index convention is upside down: fix it.
	if userFlip == nil and wrong then
		mapFlip = not H.flipNow()
		guiCache.t = 0
		H.say("Board mapping corrected (mirrored square was clicked)")
	elseif userFlip == nil and not confirmed then
		if H.attemptMove(uci, not H.flipNow()) then
			local adv2 = H.waitForConfirm(before, s, uci, 3500)
			if adv2 then
				mapFlip = not H.flipNow()
				guiCache.t = 0
					H.say("Board mapping corrected: " .. (mapFlip and "flipped" or "standard"))
					H.notify("Board mapping fixed itself - taps now land correctly")
				confirmed = true
			end
		end
	end

	if not confirmed then
		if H.rejectedCount() < 8 then
			rejectedMoves[uci] = true
			H.pruneRejected()
			H.say("Move " .. uci .. " rejected - trying another")
		else
			rejectedMoves = {}
			bookTried = {}
			appCache = nil
			guiCache.t = 0
			H.say("Too many rejects - caches cleared")
		end
		pool = nil
		return
	end

	-- "side unclaimed" is the honest label for a build that never told us which
	-- army is ours: the hint is for whoever is to move, and a tap on one of our
	-- pieces (or the White/Black buttons) pins it down.
	hintText = uci .. " | " .. (source or "engine")
	if Geom.unclaimed then
		hintText = hintText .. " | for " .. H.sideToMove(Geom.fenText or "") .. " to move, colour unclaimed"
	end
	H.refreshUiWidgets()
	if Config.hints then H.setHint(uci) end
end

function H.runPick(uci, source)
	return H.applyPick(uci, source)
end

--------------------------------------------------------------------------------
-- settings
--------------------------------------------------------------------------------
function H.setThink(ms)
	local v = tonumber(ms)
	if not v then return end
	Config.thinkMs = H.clamp(math.floor(v), 1000, 4000)
	H.refreshUiWidgets()
end

function H.setDepth(d)
	local v = tonumber(d)
	if not v then return end
	Config.depth = H.clamp(math.floor(v), 5, 30)
	H.refreshUiWidgets()
end

function H.boolOf(v)
	return (v == true) or (v == "true") or (v == 1)
end

function H.setAutoplay(v)
	Config.autoplay = H.boolOf(v)
	confirmTapAt = NEVER_TAPPED
	H.refreshUiWidgets()
	H.say("Autoplay " .. (Config.autoplay and "ON" or "OFF"))
end

function H.setHints(v)
	Config.hints = H.boolOf(v)
	H.refreshUiWidgets()
	if not Config.hints then H.clearDrawn() end
	H.say("Hints " .. (Config.hints and "ON" or "OFF"))
end

-- "Is it my turn?" only works when the script knows which side we play. When the
-- game never says and the board cannot prove it, the user can say so here: this is
-- the fix for a session that sits on "Not your turn" forever.
function H.setColor(c)
	if c ~= "w" and c ~= "b" then
		colorExplicit = nil
		colorObserved = nil
		colorForced = nil
		colorVotes = { w = 0, b = 0 }
		lastVotedFen = nil
		H.say("Colour: auto-detect")
	else
		colorExplicit = c
		colorObserved = nil
		colorForced = c
		H.say("Colour: you play " .. (c == "w" and "White" or "Black"))
	end
	guiCache.t = 0
	H.refreshUiWidgets()
end

function H.setUserFlip(v)
	if v == nil then
		userFlip = nil
	else
		userFlip = H.boolOf(v)
	end
	guiCache.t = 0
	H.refreshUiWidgets()
end

--------------------------------------------------------------------------------
-- actions (forward declared: the UI builders below reference them)
--------------------------------------------------------------------------------
local analyzeNow, rescanBoard, unloadAll, retryProviders

--------------------------------------------------------------------------------
-- fallback UI (used on Delta/Android or whenever Rayfield cannot load)
--------------------------------------------------------------------------------
local connections = {}

function H.mkLabel(parent, name, text, y, h)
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

function H.mkButton(parent, name, text, x, y, w, cb)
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
		if not ok then H.say((name or "Button") .. " failed: " .. H.clip(H.fmtMsg(err), 56)) end
	end)
	connections[#connections + 1] = con
	return b
end

function H.buildFallbackUI()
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
		panel.Size = UDim2.new(0, 258, 0, 310)
		panel.Position = UDim2.new(0, 10, 0, 96)
		panel.BackgroundColor3 = Color3.fromRGB(20, 22, 27)
		panel.BorderSizePixel = 0
		panel.Active = true
		panel.Draggable = true
		panel.Parent = gui
		H.mkLabel(panel, "Title", "RoChess Engine v21", 6, 20)
		H.mkLabel(panel, "Status", statusText, 28, 34)
		H.mkLabel(panel, "HintLine", hintText, 64, 20)
		H.mkLabel(panel, "ThinkLabel", "Think: " .. (Config.thinkMs / 1000) .. "s", 86, 16)
		H.mkLabel(panel, "DepthLabel", "Depth: " .. Config.depth, 104, 16)
		H.mkButton(panel, "AutoplayBtn", "Autoplay: OFF", 8, 126, 78, function() H.setAutoplay(not Config.autoplay) end)
		H.mkButton(panel, "HintsBtn", "Hints: ON", 90, 126, 62, function() H.setHints(not Config.hints) end)
		H.mkButton(panel, "FlipBtn", "Flip map", 156, 126, 62, function() H.setUserFlip(not H.flipNow()) end)
		H.mkButton(panel, "ThinkMinus", "Think -", 8, 156, 56, function() H.setThink(Config.thinkMs - 500) end)
		H.mkButton(panel, "ThinkPlus", "Think +", 68, 156, 56, function() H.setThink(Config.thinkMs + 500) end)
		H.mkButton(panel, "DepthMinus", "Depth -", 128, 156, 56, function() H.setDepth(Config.depth - 1) end)
		H.mkButton(panel, "DepthPlus", "Depth +", 188, 156, 54, function() H.setDepth(Config.depth + 1) end)
		H.mkButton(panel, "AnalyzeBtn", "Analyze now", 8, 186, 110, function() analyzeNow() end)
		H.mkButton(panel, "RescanBtn", "Rescan", 122, 186, 60, function() rescanBoard() end)
		H.mkButton(panel, "UnloadBtn", "Unload", 186, 186, 56, function() unloadAll() end)
		H.mkButton(panel, "WhiteBtn", "I play W", 8, 216, 74, function() H.setColor("w") end)
		H.mkButton(panel, "BlackBtn", "I play B", 86, 216, 74, function() H.setColor("b") end)
		H.mkButton(panel, "AutoColorBtn", "Auto", 164, 216, 74, function() H.setColor(nil) end)
		local function mkText(parent, name, ph, x, y, w)
			local t = Instance.new("TextBox")
			t.Name = name
			t.PlaceholderText = ph
			t.Text = ""
			t.Font = Enum.Font.GothamMedium
			t.TextScaled = true
			t.ClearTextOnFocus = false
			t.BackgroundColor3 = Color3.fromRGB(30, 33, 40)
			t.TextColor3 = Color3.fromRGB(235, 235, 235)
			t.Size = UDim2.new(0, w, 0, 26)
			t.Position = UDim2.new(0, x, 0, y)
			t.Parent = parent
			return t
		end
		mkText(panel, "FenBox", "paste FEN", 8, 246, 168)
		H.mkButton(panel, "FenGoBtn", "Set FEN", 180, 246, 70, function()
			local box = panel:FindFirstChild("FenBox")
			setManualFen(box and H.prop(box, "Text") or "")
		end)
		H.mkButton(panel, "DeepBtn", "Find board", 8, 276, 112, function() deepRescan() end)
		H.mkButton(panel, "DumpBtn", "What I found", 124, 276, 126, function() reportFound() end)
		gui.Parent = parent
		fallbackGui = gui
		statusSink = H.setInstanceSink(panel:FindFirstChild("Status"))
		hintSink = H.setInstanceSink(panel:FindFirstChild("HintLine"))
		thinkSink = H.setInstanceSink(panel:FindFirstChild("ThinkLabel"))
		depthSink = H.setInstanceSink(panel:FindFirstChild("DepthLabel"))
		autoplaySink = H.setInstanceSink(panel:FindFirstChild("AutoplayBtn"))
		hintsSink = H.setInstanceSink(panel:FindFirstChild("HintsBtn"))
	end)
	uiKind = ok and "fallback" or "none"
	if not ok then H.say("UI build failed: " .. H.clip(H.fmtMsg(err), 60)) end
	H.refreshUiWidgets()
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

function H.usableLib(t)
	return H.isObject(t) and (type(H.prop(t, "CreateWindow")) == "function" or type(H.prop(t, "window")) == "function")
end

function H.loadRayfieldLib()
	if H.usableLib(Rayfield) then return Rayfield end
	local env = genv
	if H.usableLib(env.Rayfield) then
		Rayfield = env.Rayfield
		return Rayfield
	end
	if H.usableLib(shared and shared.Rayfield) then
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
				if ok2 and H.usableLib(lib) then
					Rayfield = lib
					env.Rayfield = lib
					return lib
				end
			end
		end
	end
	return nil
end

function H.buildRayfieldUI(lib)
	local ok, err = pcall(function()
		local win = lib:CreateWindow({
			Name = "RoChess Engine v21",
			LoadingTitle = "RoChess Engine",
			LoadingSubtitle = "cloud Stockfish",
			DisableBuildWarnings = true,
		})
		if not win then error("CreateWindow returned nil", 0) end
		-- Window:CreateTab(Name, Image) is positional in Rayfield
		local tab = win:CreateTab("Engine", 4483362458)
		local tab2 = win:CreateTab("Board", 4483362458)
		-- Tab:CreateLabel(LabelText) is positional too
		statusSink = H.setTextSink(tab:CreateLabel("Status: " .. statusText))
		hintSink = H.setTextSink(tab:CreateLabel("Hint: " .. hintText))
		thinkSink = H.setTextSink(tab:CreateLabel("Think: " .. (Config.thinkMs / 1000) .. "s"))
		depthSink = H.setTextSink(tab:CreateLabel("Depth: " .. Config.depth))
		-- every callback is wrapped: Rayfield answers an uncaught error by
		-- rewriting the element to the words "Callback Error" and printing the
		-- reason where nobody looks. guard() puts it in the status label instead.
		tab:CreateSlider({
			Name = "Think (seconds)",
			Range = { 1, 4 },
			Increment = 0.5,
			Suffix = "s",
			CurrentValue = Config.thinkMs / 1000,
			Callback = H.guard("Think slider", function(v) H.setThink((tonumber(v) or 3) * 1000) end),
		})
		tab:CreateSlider({
			Name = "Search depth",
			Range = { 5, 30 },
			Increment = 1,
			CurrentValue = Config.depth,
			Callback = H.guard("Depth slider", H.setDepth),
		})
		tab:CreateToggle({
			Name = "Autoplay moves",
			CurrentValue = Config.autoplay,
			Callback = H.guard("Autoplay toggle", H.setAutoplay),
		})
		tab:CreateToggle({
			Name = "Draw hints on board",
			CurrentValue = Config.hints,
			Callback = H.guard("Hints toggle", H.setHints),
		})
		tab2:CreateSection("Round")
		tab2:CreateButton({ Name = "Analyze now", Callback = H.guard("Analyze", function() analyzeNow() end) })
		tab2:CreateButton({ Name = "Rescan board", Callback = H.guard("Rescan", function() rescanBoard() end) })
		tab2:CreateButton({ Name = "Re-arm providers", Callback = H.guard("Retry", function() retryProviders() end) })
		tab2:CreateSection("You play")
		tab2:CreateButton({ Name = "White", Callback = H.guard("Color W", function() H.setColor("w") end) })
		tab2:CreateButton({ Name = "Black", Callback = H.guard("Color B", function() H.setColor("b") end) })
		tab2:CreateButton({ Name = "Auto-detect", Callback = H.guard("Color auto", function() H.setColor(nil) end) })
		tab2:CreateSection("Board")
		tab2:CreateButton({ Name = "Find board (no names)", Callback = H.guard("Deep", function() deepRescan() end) })
		tab2:CreateButton({ Name = "What I found", Callback = H.guard("Dump", function() reportFound() end) })
		tab2:CreateSection("Manual position")
		-- verified Rayfield API: Tab:CreateInput{ Name, PlaceholderText, CurrentValue,
		-- Callback(text), RemoveTextAfterFocusLost } (Source.lua line 3110)
		tab2:CreateInput({
			Name = "Paste FEN here",
			PlaceholderText = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w",
			CurrentValue = "",
			RemoveTextAfterFocusLost = false,
			Callback = H.guard("FEN", function(txt) setManualFen(txt) end),
		})
		tab2:CreateButton({ Name = "Flip board mapping", Callback = H.guard("Flip", function() H.setUserFlip(not H.flipNow()) end) })
		tab2:CreateButton({ Name = "Clear drawing", Callback = H.guard("Clear", H.clearDrawn) })
		tab2:CreateButton({ Name = "Unload", Callback = H.guard("Unload", unloadAll) })
		window = win
		rayLib = lib
	end)
	uiKind = ok and "rayfield" or "none"
	if not ok then H.say("Rayfield UI failed: " .. H.clip(H.fmtMsg(err), 60)) end
	H.refreshUiWidgets()
	return ok
end

function H.initRayfield()
	if not RayfieldEnabled then
		H.buildFallbackUI()
		return
	end
	local lib = H.loadRayfieldLib()
	if lib and H.buildRayfieldUI(lib) then
		H.say("Rayfield ready - F4 autoplay, F5 hints")
		return
	end
	H.buildFallbackUI()
	H.say("Rayfield unavailable - fallback UI is up")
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
	H.ensureGui()
	local tbl, fen = H.scanBoard()
	local n = 0
	for _ in pairs(tbl) do n = n + 1 end
	H.say("Rescan: " .. n .. " pieces" .. (fen and (" | fen ok") or " | no fen"))
end

-- A pasted FEN is the guarantee: whatever the game's internals are called, the
-- engine can analyse a position the user copied, and the geometry search gives it
-- squares to draw on and click. So a hint is always reachable.
function H.fenRanksOk(board)
	local ranks = {}
	for r in board:gmatch("[^/]+") do ranks[#ranks + 1] = r end
	if #ranks ~= 8 then return nil, "a FEN needs 8 rows separated by / (got " .. #ranks .. ")" end
	for _, r in ipairs(ranks) do
		local cells = 0
		for i = 1, #r do
			local c = r:sub(i, i)
			local d = tonumber(c)
			if d then
				cells = cells + d
			elseif c:find("^[RNBQKPkqpbrn]$") then
				cells = cells + 1
			else
				return nil, "unexpected character '" .. c .. "' in the FEN"
			end
		end
		if cells ~= 8 then return nil, "a row has " .. cells .. " squares, not 8" end
	end
	return true, nil
end

function setManualFen(txt)
	txt = H.trim(tostring(txt or ""))
	if txt == "" then
		Geom.manualFen = nil
		H.say("Manual FEN cleared")
		return nil
	end
	local tokens = {}
	for tok in txt:gmatch("%S+") do tokens[#tokens + 1] = tok end
	local board = tokens[1]
	if not board:find("/") then
		H.say("That is not a FEN - paste the whole line, e.g. rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w")
		return nil
	end
	local okF, errF = H.fenRanksOk(board)
	if not okF then
		H.say("FEN rejected: " .. tostring(errF))
		return nil
	end
	local turn = (tokens[2] == "b") and "b" or "w"
	local rest = tokens[3] or "-"
	local ep = tokens[4] or "-"
	Geom.manualFen = board .. " " .. turn .. " " .. rest .. " " .. ep .. " 0 1"
	Geom.driven = false
	H.noteColor(turn)
	Geom.discovered = nil
	guiCache.t = 0
	Geom.gui = false
	if not H.ensureGui() then
		H.say("FEN set, but no board was found to draw on - the hint is text only")
	end
	H.say("Manual FEN accepted (" .. turn .. " to move) - analyzing")
	analyzeNow()
	return Geom.manualFen
end

-- full geometry sweep, name-free; the point is to be able to say *why* nothing was
-- found instead of "no board or FEN found"
function deepRescan()
	Geom.discovered = nil
	Geom.map = {}
	Geom.frames = {}
	Geom.gui = false
	Geom.driven = false
	H.invalidateSweep()
	guiCache.t = 0
	guiCache.squares = {}
	appCache = nil
	orientation = nil
	local ok, why = Discovery.deduceNow()
	if ok then
		H.say("Board found and read from pixels - position is the chess start")
		analyzeNow()
		return true
	end
	if Geom.discovered then
		H.say("Board located by shape: " .. H.clip(tostring(why or ""), 46) .. " | press Paste FEN if it has no FEN")
	else
		H.say("Still no board: " .. H.clip(tostring(why or "?"), 60))
	end
	return false
end

function reportFound()
	local lines, truncated = Discovery.dumpTree(40)
	local info = Discovery.info()
	local cells = (info and info.lat and info.lat.count) or 0
	local head = "roots=" .. Discovery.roots() .. " squares=" .. cells .. " textures=" .. Discovery.pieces()
		.. " fen=" .. (type(H.fenFromSession()) == "string" and "yes" or "no")
		.. " mode=" .. (Geom.gui and "geometry" or (guiCache.board and "named" or "none"))
	H.say(head)
	print("[RoChess] what I found: " .. head)
	for _, l in ipairs(lines) do print("[RoChess]   " .. l) end
	if truncated then print("[RoChess]   ... (list capped)") end
	local clip2 = H.gvar("setclipboard") or H.gvar("set_clipboard") or H.gvar("SetClipboard")
	if type(clip2) == "function" then pcall(clip2, head .. "\n" .. table.concat(lines, "\n")) end
	return head, lines
end

function analyzeNow()
	local _, fen = H.scanBoard()
	if type(fen) ~= "string" then
		H.say("Nothing to analyze - no board found")
		return
	end
	local res, label = H.analyze(H.baseFen(fen), Config.depth, Config.thinkMs / 1000)
	if res and H.validUci(res.move) then
		hintText = res.move .. " | " .. tostring(label)
		H.refreshUiWidgets()
		if Config.hints then H.setHint(res.move) end
		H.say("Analyzed: " .. res.move)
	else
		H.say("No answer from cloud - waiting for retry")
	end
end

function unloadAll()
	running = false
	genv.RochessDisabled = true
	for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
	connections = {}
	H.clearDrawn()
	pcall(function()
		if fallbackGui then fallbackGui:Destroy() end
		if window and window.Destroy then window:Destroy() end
	end)
	fallbackGui = nil
	window = nil
	pool = nil
	running = false
end

function H.retryWait()
	local best = nil
	for _, p in ipairs(providers) do
		local t = cooldowns[p.id]
		if type(t) == "number" then
			local left = t - H.now()
			if left > 0 and (best == nil or left < best) then best = left end
		end
	end
	return best or 0
end

--------------------------------------------------------------------------------
-- keybinds
--------------------------------------------------------------------------------
local KEY_F4, KEY_F5, KEY_F6 = nil, nil, nil
pcall(function()
	KEY_F4 = Enum.KeyCode.F4
	KEY_F5 = Enum.KeyCode.F5
	KEY_F6 = Enum.KeyCode.F6
end)

-- unloadAll is a forward-declared local further down; the keybind and the boot
-- watchdog both need it, and by the time either fires it has been assigned
function H.installHooks()
	local ok, input = pcall(function() return game:GetService("UserInputService") end)
	if not ok or not input then return end
	local con = input.InputBegan:Connect(H.guard("Keybind", function(i, gpe)
		if gpe then return end
		local kc = H.prop(i, "KeyCode")
		if kc == nil then return end
		if KEY_F4 and kc == KEY_F4 then
			H.setAutoplay(not Config.autoplay)
		elseif KEY_F5 and kc == KEY_F5 then
			H.setHints(not Config.hints)
		elseif KEY_F6 and kc == KEY_F6 then
			-- panic button: stop every loop, destroy every overlay we made
			Sweep.off = H.now() + 3.15e10
			unloadAll()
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

function H.tick()
	pcall(H.noteColor)
	if H.now() - guiCache.t > 2500 then guiCache.t = 0 end
	local tbl, fen = H.scanBoard()
	if type(fen) ~= "string" then
		local rows = H.fenFromTable(tbl)
		if rows then
			local side = ourColor()
			if not H.isOurTurn() then side = (side == "w") and "b" or "w" end
			fen = rows .. " " .. side .. " - - 0 1"
		end
	end
	if type(fen) ~= "string" then
		local why = tostring(Geom.msg or "nothing found")
		if Geom.discovered then
			why = "board found (" .. (Geom.discovered.lat and Geom.discovered.lat.count or 0)
				.. " squares) but pieces unread: " .. why .. " - use Paste FEN"
		end
		H.say("Waiting for a game - " .. H.clip(why, 120))
		return
	end
	local f = H.baseFen(fen)
	if not f then
		H.say("Bad FEN from game: " .. H.clip(fen, 40))
		return
	end
	if f ~= lastFenSeen then
		lastFenSeen = f
		-- the hint label quotes the side to move, and at that point in the file the
		-- local above is not visible yet (Luau locals bind downwards), so keep the
		-- authoritative FEN on the shared state table
		Geom.fenText = f
		confirmTapAt = NEVER_TAPPED
		if pool and not pool.done then pool = nil end
	end
	if not H.isOurTurn() then
		pool = nil
		H.say("Not your turn (you=" .. ourColor() .. ", fen=" .. H.sideToMove(f) .. ")")
		return
	end
	if not Config.hints and not Config.autoplay then
		H.say("Idle - enable Autoplay or Hints")
		return
	end
	-- a pool that is still running gets awaited, never restarted
	if pool and not pool.results and (H.now() - pool.t0) <= (Config.thinkMs + 700) then
		H.say("Thinking " .. (Config.thinkMs / 1000) .. "s | cloud Stockfish")
		return
	end
	-- The window closed and a provider is still silent (a hung request never returns
	-- a failure, so no cooldown is set). Answer with whatever is already in the pool
	-- instead of showing "retrying" while a book/fallback line sits unused: that was
	-- the "No answer in 3s - retrying" state in the real game.
	if pool and not pool.results and #pool.cand > 0 then
		H.finishPool(pool)
	end
	if pool and pool.results then
		local pick = H.selectFromPool()
		if pick then
			pool = nil
			H.runPick(pick.move, pick.label)
			return
		end
		pool = nil
	end
	if f == lastRoundFen and H.now() - lastAskAt < 4000 then
		local wait = H.retryWait()
		if wait > 0 then
			H.say("Cloud down | retry in " .. math.ceil(wait / 1000) .. "s")
		end
		return
	end
	lastRoundFen = f
	lastAskAt = H.now()
	if not H.startPool(f) then
		local wait = H.retryWait()
		if wait > 0 then
			H.say("Cloud down | retry in " .. math.ceil(wait / 1000) .. "s")
		else
			H.say("No provider answered for this position")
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
	H.say("Providers re-armed")
end

--------------------------------------------------------------------------------
-- public hook
--------------------------------------------------------------------------------
local hook = {}
hook.__index = hook
hook.version = "v21"
hook.Config = Config
hook.App = H.getApp
hook.session = H.getSession
hook.scanBoard = H.scanBoard
hook.legalMoves = H.legalMoves
hook.analyze = H.analyze
hook.applyMove = H.applyPick
hook.isOurTurn = H.isOurTurn
hook.setHint = H.setHint
hook.clearHint = H.clearDrawn
hook.orientation = function() return orientation end
hook.ourColor = ourColor
hook.flip = H.flipNow
hook.setUserFlip = H.setUserFlip
hook.setColor = H.setColor
hook.setThink = H.setThink
hook.setDepth = H.setDepth
hook.setAutoplay = H.setAutoplay
hook.setHints = H.setHints
hook.learnBoard = function() learningOn = true end
hook.setFen = setManualFen
hook.deepRescan = deepRescan
hook.reportFound = reportFound
hook.board = function()
	local d = Geom.discovered
	return (d and d.lat and d.lat.count) or 0
end
hook.debugGeom = function() return Discovery.dbg() end
hook.learned = function() return Discovery.pieces() end
hook.fen = function() return H.fenFromSession() end
hook.sans = function() return H.sanLabels() end
hook.replay = function(list) return H.replaySan(list) end
hook.moveWhy = function() return H.fenFromMoveList() end
hook.sweepStat = function() return H.sweepStat() end
hook.pauseScan = function(ms) H.pauseHeavy(tonumber(ms) or 3.15e10) end
hook.unfreeze = function() Sweep.off = 0 return "board search re-armed" end
hook.retry = retryProviders
hook.unload = unloadAll
genv.Rochess = hook

--------------------------------------------------------------------------------
-- boot
--------------------------------------------------------------------------------
running = true
local bootErrors = 0
local lastErrorAt = 0
local slowTicks = 0

H.initRayfield()
H.installHooks()

task.spawn(function()
	-- if Rayfield never showed a window within 6s, put the fallback up
	task.wait(6)
	if uiKind ~= "rayfield" and not (fallbackGui and fallbackGui.Parent) then
		H.buildFallbackUI()
	end
end)

task.spawn(function()
	while running do
		task.wait(0.5)
		if not running then break end
		-- after a tick error, rest 3s before trying again (never at boot)
		if lastErrorAt > 0 and H.now() - lastErrorAt < 3000 then
			task.wait(0.5)
		else
			local tStart = H.now()
			local ok, err = pcall(H.tick)
			local spent = H.now() - tStart
			if not ok then
				bootErrors = bootErrors + 1
				lastErrorAt = H.now()
				H.say("tick error: " .. H.clip(H.fmtMsg(err), 70))
				pool = nil
			end
			-- THE FREEZE GUARD. A tick that costs more than a few frames means this
			-- device (or this copy of the game) cannot afford the screen search, so
			-- it is switched off: hints keep working from the session FEN, a pasted
			-- FEN and the move list, which need no tree walk at all. After three
			-- overruns it stays off for the rest of the session rather than freezing
			-- the screen again every twenty seconds.
			if spent > 150 then
				slowTicks = slowTicks + 1
				if slowTicks >= 3 then
					H.pauseHeavy(3.15e10)
					H.say("Scan took " .. math.floor(spent) .. "ms - board search OFF for this session")
				else
					H.pauseHeavy(25000)
					H.say("Scan took " .. math.floor(spent) .. "ms - board search paused 25s")
				end
			end
		end
	end
end)

H.say("Booting v21 | UI: " .. uiKind .. " | F6 unloads")
