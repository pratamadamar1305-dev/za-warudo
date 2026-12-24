if not shared then return warn("No shared, no script.") end
if shared.Rochess then shared.Rochess.stop() end
if getgenv().Rochess then getgenv().Rochess.stop() end

local players = game:GetService("Players")
local rs = game:GetService("ReplicatedStorage")
local uis = game:GetService("UserInputService")
local vim = game:GetService("VirtualInputManager")
local http = game:GetService("HttpService")
local player = players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local CHAR_TO_PIECE, PIECE_TO_CHAR = {}, {}
local GLYPH_TO_PIECE = {
	["♙"]="wP",["♘"]="wN",["♗"]="wB",["♖"]="wR",["♕"]="wQ",["♔"]="wK",
	["♟"]="bP",["♞"]="bN",["♝"]="bB",["♜"]="bR",["♛"]="bQ",["♚"]="bK",
}
local LETTER_TO_TYPE = { P=1, N=2, B=3, R=4, Q=5, K=6 }
local SINGLE_LETTER_TYPES = { p=1, n=2, b=3, r=4, q=5, k=6 }
local TYPE_TOKENS = { {"pawn",1}, {"knight",2}, {"bishop",3}, {"rook",4}, {"queen",5}, {"king",6} }
local PROMO_CHAR = { [2]="N", [3]="B", [4]="R", [5]="Q" }
do
	local m = { ["P"]=1,["N"]=2,["B"]=3,["R"]=4,["Q"]=5,["K"]=6,["p"]=7,["n"]=8,["b"]=9,["r"]=10,["q"]=11,["k"]=12,["."]=0 }
	for c, code in pairs(m) do CHAR_TO_PIECE[c] = code; PIECE_TO_CHAR[code] = c end
end

local Config = {
	stockfishDepth = 15,
	autoplay = false,
	hints = true,
	toggleKey = Enum.KeyCode.F4,
	hintKey = Enum.KeyCode.F5,
	promote = "Q",
	myColor = "auto",
	moveDelay = 0.3,
	readPiece = nil,
	imageMap = nil,
}
if getgenv().RochessConfig then
	for k, v in pairs(getgenv().RochessConfig) do Config[k] = v end
end
if uis.TouchEnabled then Config.moveDelay = math.max(Config.moveDelay, 0.4) end

local C = {
	running = true,
	autoplay = Config.autoplay,
	hints = Config.hints,
	mode = "boot",
	color = nil,
	lastWarn = 0,
	cooldown = 0,
	failed = {},
	pool = nil,
	hintFor = nil,
	computed = nil,
	lastFen = nil,
	awaitingPly = nil,
	awaitingSince = 0,
	computedG = nil,
	guiState = "boot",
	lastBoard = "",
	expected = nil,
	confirmAt = 0,
	pendingPos = nil,
	pendingTicks = 0,
	ep = nil,
	connections = {},
}

local function fetchText(url)
	if typeof(request) == "function" then
		local ok, r = pcall(request, { Url = url, Method = "GET" })
		if ok and r and r.Success and typeof(r.Body) == "string" and r.Body ~= "" then return r.Body end
	end
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if ok and typeof(body) == "string" and body ~= "" then return body end
	return nil
end

local function decodeJson(body)
	local ok, data = pcall(function() return http:JSONDecode(body) end)
	if ok and type(data) == "table" then return data end
	return nil
end

local function postJson(url, bodyTable)
	if typeof(request) ~= "function" then return nil end
	local ok, r = pcall(request, {
		Url = url,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = http:JSONEncode(bodyTable),
	})
	if ok and type(r) == "table" and typeof(r.Body) == "string" and r.Body ~= "" then
		return decodeJson(r.Body)
	end
	return nil
end

local function fileOf(i) return (i - 1) % 8 + 1 end
local function rankOf(i) return math.floor((i - 1) / 8) + 1 end
local function indexOf(f, r) return (r - 1) * 8 + f end
local function squareName(i) return string.char(96 + fileOf(i)) .. tostring(rankOf(i)) end
local function moveId(m) return m.from .. ":" .. m.to .. ":" .. (m.promo or 0) end

local function coordToIndex(coord)
	local f = string.byte(coord:sub(1, 1)) - 96
	local r = tonumber(coord:sub(2, 2))
	if not (f >= 1 and f <= 8 and r and r >= 1 and r <= 8) then return nil end
	return indexOf(f, r)
end

local function findType(text)
	local low = text:lower()
	for _, e in ipairs(TYPE_TOKENS) do
		if low:find(e[1], 1, true) then return e[2] end
	end
	local single = low:match("^%a$")
	if single and SINGLE_LETTER_TYPES[single] then return SINGLE_LETTER_TYPES[single] end
	return nil
end

local function findColor(text)
	local low = text:lower()
	if low:find("white", 1, true) then return 0 end
	if low:find("black", 1, true) then return 1 end
	if low:match("^w[%s_%-]") or low:match("^w[pPrRnNbBqQkK]") then return 0 end
	if low:match("^b[%s_%-]") or low:match("^b[pPrRnNbBqQkK]") then return 1 end
	return nil
end

local function normalizePiece(raw)
	if typeof(raw) ~= "string" then return nil end
	local text = GLYPH_TO_PIECE[raw] or raw
	text = text:match("^%s*(.-)%s*$")
	if text == "" or text == "." then return nil end
	local wl = text:match("^[wW]([pPrRnNbBqQkK])$")
	if wl then return LETTER_TO_TYPE[wl:upper()] end
	local bl = text:match("^[bB]([pPrRnNbBqQkK])$")
	if bl then return 6 + LETTER_TO_TYPE[bl:upper()] end
	local color, kind = findColor(text), findType(text)
	if color and kind then return color == 0 and kind or kind + 6 end
	return nil
end

local function countChar(text, char)
	local n, cur = 0, 1
	while true do
		local found = text:find(char, cur, true)
		if not found then break end
		n += 1
		cur = found + 1
	end
	return n
end

local function hasKings(text)
	return countChar(text, "K") == 1 and countChar(text, "k") == 1
end

local function boardToFen(text, turn, ep)
	local rows = {}
	for rank = 8, 1, -1 do
		local row, empty = {}, 0
		for file = 1, 8 do
			local code = CHAR_TO_PIECE[text:sub(indexOf(file, rank), indexOf(file, rank))]
			if not code or code == 0 then
				empty += 1
			else
				if empty > 0 then row[#row + 1] = tostring(empty); empty = 0 end
				row[#row + 1] = PIECE_TO_CHAR[code]
			end
		end
		if empty > 0 then row[#row + 1] = tostring(empty) end
		rows[#rows + 1] = table.concat(row)
	end
	local castling = ""
	if text:sub(5,5) == "K" and text:sub(8,8) == "R" then castling ..= "K" end
	if text:sub(5,5) == "K" and text:sub(1,1) == "R" then castling ..= "Q" end
	if text:sub(61,61) == "k" and text:sub(64,64) == "r" then castling ..= "k" end
	if text:sub(61,61) == "k" and text:sub(57,57) == "r" then castling ..= "q" end
	if castling == "" then castling = "-" end
	return table.concat(rows, "/") .. " " .. (turn == 0 and "w" or "b") .. " " .. castling .. " " .. (ep and squareName(ep) or "-") .. " 0 1"
end

local function fenToText(fen)
	local placement = fen:match("^(%S+)")
	if not placement then return nil end
	local rows = {}
	for row in placement:gmatch("[^/]+") do rows[#rows + 1] = row end
	if #rows ~= 8 then return nil end
	local text = table.create(64)
	for i = 1, 64 do text[i] = "." end
	for rank = 1, 8 do
		local row = rows[9 - rank]
		local file, i = 1, 1
		while i <= #row do
			local c = row:sub(i, i)
			local n = tonumber(c)
			if n then
				file += n
			else
				text[indexOf(file, rank)] = c
				file += 1
			end
			i += 1
		end
	end
	return table.concat(text)
end

local function moveFromUci(uci, text)
	local from, to = coordToIndex(uci:sub(1, 2)), coordToIndex(uci:sub(3, 4))
	if not (from and to) then return nil end
	local move = { from = from, to = to }
	local piece = text:sub(from, from)
	if (piece == "K" or piece == "k") and math.abs(fileOf(to) - fileOf(from)) == 2 then
		move.castle = fileOf(to) == 7 and "k" or "q"
	end
	if piece == "P" or piece == "p" then
		if fileOf(from) ~= fileOf(to) and text:sub(to, to) == "." then
			move.epVictim = indexOf(fileOf(to), rankOf(from))
		end
		local tr = rankOf(to)
		if tr == 1 or tr == 8 then
			move.promo = SINGLE_LETTER_TYPES[uci:sub(5, 5):lower()] or 5
		end
	end
	return move
end

local function applyMove(text, move)
	local piece = text:sub(move.from, move.from)
	if not piece or piece == "." then return nil end
	local chars = table.create(64)
	for i = 1, 64 do chars[i] = text:sub(i, i) end
	if move.epVictim then chars[move.epVictim] = "." end
	if move.castle then
		local r = rankOf(move.from)
		local rookFrom, rookTo
		if move.castle == "k" then rookFrom, rookTo = indexOf(8, r), indexOf(6, r)
		else rookFrom, rookTo = indexOf(1, r), indexOf(4, r) end
		chars[rookTo] = chars[rookFrom]
		chars[rookFrom] = "."
	end
	if move.promo then
		local white = piece == piece:upper()
		local letter = PROMO_CHAR[move.promo] or "Q"
		chars[move.to] = white and letter or letter:lower()
	else
		chars[move.to] = piece
	end
	chars[move.from] = "."
	return table.concat(chars)
end

local function inferEp(oldPos, newPos, moverColor)
	local diffs = {}
	for i = 1, 64 do
		local b, a = oldPos:sub(i, i), newPos:sub(i, i)
		if b ~= a then diffs[#diffs + 1] = { index = i, before = b, after = a } end
	end
	if #diffs ~= 2 then return nil end
	local pawnChar = moverColor == 0 and "P" or "p"
	local source, dest = nil, nil
	for _, d in ipairs(diffs) do
		if d.before == pawnChar and d.after == "." then source = d.index end
		if d.before == "." and d.after == pawnChar then dest = d.index end
	end
	if source and dest and math.abs(rankOf(dest) - rankOf(source)) == 2 then
		return math.floor((source + dest) / 2)
	end
	return nil
end

local function normEval(v)
	if v == nil then return nil end
	if type(v) == "number" then return math.abs(v) > 10 and v / 100 or v end
	local s = tostring(v)
	if s:sub(1, 1) == "#" then return s end
	local n = tonumber(s)
	if not n then return nil end
	return math.abs(n) > 10 and n / 100 or n
end

local function firstToken(bestmove)
	if type(bestmove) ~= "string" then return nil end
	local tok = bestmove:match("^bestmove%s+(%S+)") or bestmove:match("(%S+)")
	if tok and tok ~= "0000" and #tok >= 4 then return tok end
	return nil
end

local function isUci(s)
	return typeof(s) == "string" and s:match("^%a[1-8][a-h][1-8][%a]?$") ~= nil
end

local function findUci(t, depth)
	if type(t) ~= "table" or depth > 4 then return nil end
	for _, k in ipairs({ "move", "bestMove", "bestmove", "uci" }) do
		local v = t[k]
		if type(v) == "string" then
			local coord = isUci(v) and v or firstToken(v)
			if isUci(coord) then return coord end
		end
	end
	if type(t.from) == "string" and type(t.to) == "string" then
		local coord = t.from .. t.to
		if isUci(coord) then
			if type(t.promotion) == "string" and #t.promotion == 1 then coord = coord .. t.promotion end
			return coord
		end
	end
	for _, k in ipairs({ "pv", "line" }) do
		local v = t[k]
		if type(v) == "table" and isUci(v[1]) then return v[1] end
		if type(v) == "string" then
			local m = v:match("%S+")
			if isUci(m) then return m end
		end
	end
	for _, v in pairs(t) do
		if type(v) == "table" then
			local coord = findUci(v, depth + 1)
			if coord then return coord end
		end
	end
	return nil
end

local function findNum(t, keys, depth)
	if type(t) ~= "table" or depth > 4 then return nil end
	for _, k in ipairs(keys) do
		local v = t[k]
		if type(v) == "number" then return v end
		if type(v) == "string" then
			local n = tonumber(v)
			if n then return n end
		end
	end
	for _, v in pairs(t) do
		if type(v) == "table" then
			local n = findNum(v, keys, depth + 1)
			if n then return n end
		end
	end
	return nil
end

local function findLine(t, depth)
	if type(t) ~= "table" or depth > 4 then return nil end
	for _, k in ipairs({ "continuation", "continuationArr", "pv", "line" }) do
		local v = t[k]
		if type(v) == "string" and v ~= "" then return v end
		if type(v) == "table" and type(v[1]) == "string" then return table.concat(v, " ") end
	end
	for _, v in pairs(t) do
		if type(v) == "table" then
			local line = findLine(v, depth + 1)
			if line then return line end
		end
	end
	return nil
end

local function genericCandidate(data, source, defaultDepth, failed)
	if type(data) ~= "table" then return nil end
	local coord = findUci(data, 0)
	if not coord or failed[coord] then return nil end
	local d = findNum(data, { "depth" }, 0) or defaultDepth
	local eval = nil
	local mate = findNum(data, { "mate" }, 0)
	if mate and mate ~= 0 then
		eval = "#" .. tostring(mate)
	else
		local ev = findNum(data, { "eval", "evaluation", "centipawns" }, 0)
		if ev then eval = normEval(ev) end
	end
	return { coord = coord, eval = eval, line = findLine(data, 0), source = source .. " d" .. tostring(d), depth = d }
end

-- ===================== UNIFIED ENGINE CORE =====================
-- GATHER providers (clock-gated) -> SORT (depth desc, provider rank asc)
-- -> SELECT first non-rejected from pool (rejection retries instantly, no refetch)

local function finishPool(list)
	table.sort(list, function(a, b)
		local da, db = a.depth or 0, b.depth or 0
		if da ~= db then return da > db end
		return (a.rank or 9) < (b.rank or 9)
	end)
	return list
end

local function gather(fen, depth, failed, ms)
	ms = ms or 60000
	local enc = http:UrlEncode(fen)
	local d = math.clamp(depth or 15, 5, 15)
	local list = {}
	local function take(c, rank)
		if c and isUci(c.coord) and not failed[c.coord] then
			c.rank = rank
			list[#list + 1] = c
		end
	end
	local function deepest()
		local m = 0
		for _, c in ipairs(list) do
			local cd = c.depth or 0
			if cd > m then m = cd end
		end
		return m
	end

	-- 1) Lichess cached evals: depth 30-65, instant on known positions
	local j = decodeJson(fetchText("https://lichess.org/api/cloud-eval?fen=" .. enc .. "&multiPv=1") or "")
	if j and type(j.pvs) == "table" and j.pvs[1] and type(j.pvs[1].moves) == "string" then
		local eval = nil
		if j.pvs[1].cp then eval = j.pvs[1].cp / 100
		elseif type(j.pvs[1].mate) == "number" and j.pvs[1].mate ~= 0 then eval = "#" .. tostring(j.pvs[1].mate) end
		take({ coord = j.pvs[1].moves:match("%S+"), eval = eval, source = "Stockfish (Lichess)", depth = tonumber(j.depth) or 0 }, 1)
	end
	if deepest() >= 24 then return finishPool(list) end

	-- 2) ChessDB deep book/cloud lines (often depth 40+)
	local b = decodeJson(fetchText("https://www.chessdb.cn/cdb.php?action=querypv&board=" .. enc .. "&json=1") or "")
	if b and b.status == "ok" and type(b.pv) == "table" and type(b.pv[1]) == "string" then
		local eval = nil
		if type(b.score) == "number" and math.abs(b.score) < 1000 then eval = b.score / 100 end
		take({ coord = b.pv[1], eval = eval, line = table.concat(b.pv, " "), source = "ChessDB", depth = tonumber(b.depth) or 0 }, 2)
	end
	if deepest() >= 24 then return finishPool(list) end

	-- 3) stockfish.online v2: reliable floor, max depth 15
	local data = decodeJson(fetchText("https://stockfish.online/api/s/v2.php?fen=" .. enc .. "&depth=" .. d) or "")
	if data and data.success then
		take({
			coord = firstToken(data.bestmove),
			eval = data.mate and ("#" .. tostring(data.mate)) or normEval(data.evaluation or data.eval),
			line = type(data.continuation) == "string" and data.continuation or nil,
			source = "Stockfish Cloud d" .. d,
			depth = d,
		}, 3)
	end

	-- 4) Stockfish 19 deep API (depth up to 20), only when clock allows
	if ms >= 35000 and deepest() < 20 then
		local dAws = math.min(d + 5, 20)
		take(genericCandidate(postJson("https://engine.aws-prac-route53.com/v1", {
			fen = fen,
			depth = dAws,
			maxThinkingTime = math.min(4000, math.max(1200, math.floor(ms / 10))),
		}), "Stockfish 19 deep", dAws, failed), 4)
	end
	if deepest() >= 24 then return finishPool(list) end

	-- 5) chess-api.com (Stockfish 19, depth up to 18), long clocks only
	if ms >= 180000 and deepest() < 18 then
		local dApi = math.min(d + 3, 18)
		take(genericCandidate(postJson("https://chess-api.com/v1", {
			fen = fen,
			depth = dApi,
		}), "Stockfish 19 (chess-api)", dApi, failed), 5)
	end

	-- 6) pixelcubed (depth up to 25), very long clocks only
	if ms >= 300000 and deepest() < 25 then
		local dPix = math.min(d + 10, 25)
		take(genericCandidate(postJson("https://stockfish.pixelcubed.com/analyze", {
			fen = fen,
			depth = dPix,
			multiPV = 1,
		}), "Stockfish deep", dPix, failed), 6)
	end

	return finishPool(list)
end

local function ensurePool(fen, depth, failed, ms)
	local p = C.pool
	if p and p.fen == fen and p.depth == depth and #p.list > 0 then
		return p.list
	end
	local list = gather(fen, depth, failed, ms)
	C.pool = { fen = fen, depth = depth, list = list }
	return list
end

local function selectFromPool(fen, depth, failed, ms)
	local list = ensurePool(fen, depth, failed, ms)
	for _, c in ipairs(list) do
		if not failed[c.coord] then
			return c
		end
	end
	return nil
end

local function poolExhausted()
	local p = C.pool
	if not p or #p.list == 0 then return false end
	for _, c in ipairs(p.list) do
		if not C.failed[c.coord] then return false end
	end
	return true
end
-- ===============================================================

local AppCache
local function getApp()
	if AppCache then return AppCache end
	local paths = { { "Chess", "Client", "App" }, { "ChessClient", "App" }, { "Chess", "App" } }
	for _, path in ipairs(paths) do
		local ok, mod = pcall(function()
			local node = rs
			for _, name in ipairs(path) do
				node = node:FindFirstChild(name)
				if not node then return nil end
			end
			return require(node)
		end)
		if ok and type(mod) == "table" then
			AppCache = mod
			return AppCache
		end
	end
	return nil
end

local function getSession()
	local app = getApp()
	local s = app and app.session
	return type(s) == "table" and s or nil
end

local function getFen(s)
	local e = s and s.engine
	if type(e) ~= "table" or type(e.getFen) ~= "function" then return nil end
	local ok, fen = pcall(function() return e:getFen() end)
	if ok and type(fen) == "string" and fen ~= "" then return fen end
	return nil
end

local function myClockMs(s)
	if type(s.clockFor) ~= "function" or s.myColor == nil then return nil end
	local ok, ms = pcall(function() return s:clockFor(s.myColor) end)
	if ok and type(ms) == "number" then return ms end
	return nil
end

local function pickDepth(s)
	local d = Config.stockfishDepth
	local ms = myClockMs(s)
	if ms then
		if ms < 12000 then d = math.min(d, 10)
		elseif ms < 30000 then d = math.min(d, 12)
		elseif ms < 60000 then d = math.min(d, 14) end
	end
	return math.clamp(d, 5, 15)
end

local Squares
local function getSquares()
	if Squares and Squares.Parent then return Squares end
	local chess = playerGui:FindFirstChild("ChessUI")
	Squares = chess and chess:FindFirstChild("Squares", true)
	return Squares
end

local function squareFrame(i)
	local s = getSquares()
	return s and s:FindFirstChild("S" .. i)
end

local function tryReadPiece(o)
	if Config.readPiece then
		local ok, raw = pcall(Config.readPiece, o)
		if ok and raw then
			local code = normalizePiece(raw)
			if code then return code end
		end
	end
	for _, attr in ipairs({ "Piece", "piece", "PieceType", "Type", "ChessPiece" }) do
		local ok, value = pcall(function() return o:GetAttribute(attr) end)
		if ok and value ~= nil then
			local code = normalizePiece(tostring(value))
			if code then return code end
		end
	end
	if (o:IsA("TextLabel") or o:IsA("TextButton")) and o.Text ~= "" then
		local code = normalizePiece(o.Text)
		if code then return code end
	end
	if o:IsA("ImageLabel") or o:IsA("ImageButton") then
		if Config.imageMap then
			local key = tostring(o.ImageRectOffset)
			local mapped = Config.imageMap[key] or Config.imageMap[tostring(o.ImageRectOffset.X) .. "," .. tostring(o.ImageRectOffset.Y)]
			if mapped then
				local code = normalizePiece(tostring(mapped))
				if code then return code end
			end
		end
		local img = tostring(o.Image):lower()
		local color = img:find("white", 1, true) and 0 or (img:find("black", 1, true) and 1 or nil)
		local kind = findType(img)
		if color and kind then return color == 0 and kind or kind + 6 end
	end
	return normalizePiece(o.Name)
end

local function readSquare(i)
	local fr = squareFrame(i)
	if not fr then return 0 end
	local function try(o)
		local code = tryReadPiece(o)
		if code then return code end
		for _, d in ipairs(o:GetChildren()) do
			code = tryReadPiece(d)
			if code then return code end
			for _, dd in ipairs(d:GetChildren()) do
				code = tryReadPiece(dd)
				if code then return code end
			end
		end
		return nil
	end
	return try(fr) or 0
end

local function readSquaresText()
	local chars = table.create(64)
	for i = 1, 64 do chars[i] = PIECE_TO_CHAR[readSquare(i)] end
	return table.concat(chars)
end

local function resolveGuiColor(text)
	if Config.myColor ~= "auto" then
		C.color = Config.myColor == "b" and 1 or 0
		return
	end
	local wk, bk = nil, nil
	for i = 1, 64 do
		local c = text:sub(i, i)
		if c == "K" then wk = i end
		if c == "k" then bk = i end
	end
	if wk and bk then
		local wf, bf = squareFrame(wk), squareFrame(bk)
		if wf and bf then
			local wy = wf.AbsolutePosition.Y + wf.AbsoluteSize.Y / 2
			local by = bf.AbsolutePosition.Y + bf.AbsoluteSize.Y / 2
			C.color = wy > by and 0 or 1
		else
			C.color = 0
		end
	else
		C.color = 0
	end
	print("[RoChess] playing as " .. (C.color == 0 and "White" or "Black"))
end

local function clickSquare(i)
	local fr = squareFrame(i)
	if not fr then return false end
	local ap, sz = fr.AbsolutePosition, fr.AbsoluteSize
	local x, y = ap.X + sz.X / 2, ap.Y + sz.Y / 2
	pcall(function()
		vim:SendMouseButtonEvent(x, y, 0, true, game, 1)
		task.wait(0.08)
		vim:SendMouseButtonEvent(x, y, 0, false, game, 1)
	end)
	return true
end

local function findPromotionButton()
	local wanted = LETTER_TO_TYPE[Config.promote:upper()] or 5
	for _, inst in ipairs(playerGui:GetDescendants()) do
		if inst:IsA("GuiButton") and inst.Visible and inst.AbsoluteSize.X > 0 then
			local node, relevant = inst, false
			for _ = 1, 4 do
				if not node then break end
				if node.Name:lower():find("promo", 1, true) then relevant = true; break end
				node = node.Parent
			end
			if relevant then
				local text = (typeof(inst.Text) == "string" and inst.Text or "") .. inst.Name
				local kind = findType(text)
				if kind == wanted or text:find("♕", 1, true) or text:find("♛", 1, true) then
					return inst
				end
			end
		end
	end
	return nil
end

local function playMoveGui(move)
	if not clickSquare(move.from) then return false end
	task.wait(Config.moveDelay)
	if not clickSquare(move.to) then return false end
	if move.promo then
		task.wait(0.3)
		local button = findPromotionButton()
		if button then
			pcall(function()
				local ap, sz = button.AbsolutePosition, button.AbsoluteSize
				local x, y = ap.X + sz.X / 2, ap.Y + sz.Y / 2
				vim:SendMouseButtonEvent(x, y, 0, true, game, 1)
				task.wait(0.08)
				vim:SendMouseButtonEvent(x, y, 0, false, game, 1)
			end)
		end
	end
	return true
end

local hintFrames, hintArrow = {}, false

local function clearHint()
	if hintArrow then
		local app = getApp()
		if app and app.board then pcall(function() app.board:setArrow("rochess_hint", nil) end) end
		hintArrow = false
	end
	for _, f in ipairs(hintFrames) do pcall(function() f:Destroy() end) end
	hintFrames = {}
	C.hintFor = nil
end

local function drawHint(move)
	clearHint()
	local app = getApp()
	if app and app.board and type(app.board.setArrow) == "function" then
		if pcall(function() app.board:setArrow("rochess_hint", move.from, move.to) end) then
			hintArrow = true
		end
	end
	local squares = getSquares()
	if squares then
		local sp = squares.AbsolutePosition
		for _, idx in ipairs({ move.from, move.to }) do
			local fr = squareFrame(idx)
			if fr then
				local fp, fs = fr.AbsolutePosition, fr.AbsoluteSize
				local f = Instance.new("Frame")
				f.BackgroundTransparency = 0.45
				f.BackgroundColor3 = Color3.fromRGB(80, 255, 120)
				f.Position = UDim2.fromOffset(fp.X - sp.X, fp.Y - sp.Y)
				f.Size = UDim2.fromOffset(fs.X, fs.Y)
				f.ZIndex = 10
				f.Parent = squares
				hintFrames[#hintFrames + 1] = f
			end
		end
	end
	C.hintFor = moveId(move)
end

local function maybeHint(move)
	if C.hints and C.hintFor ~= moveId(move) then
		drawHint(move)
	end
end

local function analyze(fen, text, ourColor, failed, depth, ms)
	local c = selectFromPool(fen, depth, failed, ms)
	if not c then return nil end
	local move = moveFromUci(c.coord, text)
	if not move then
		failed[c.coord] = true
		return nil
	end
	if failed[moveId(move)] then return nil end
	local eval = c.eval
	if ourColor == 1 and type(eval) == "number" then eval = -eval end
	return { move = move, uci = c.coord, eval = eval, line = c.line, source = c.source, fen = fen }
end

local function evalText(v)
	if type(v) == "number" then return string.format("%+.2f", v) end
	if type(v) == "string" then return v end
	return "?"
end

local function lineText(line)
	if type(line) ~= "string" or line == "" then return "" end
	local out = {}
	for tok in line:gmatch("%S+") do
		out[#out + 1] = tok
		if #out >= 8 then break end
	end
	return " | " .. table.concat(out, " ")
end

local function bookMove(text, ucis, color)
	if color == 0 then
		if #ucis == 0 then return "d2d4" end
		if #ucis == 1 and ucis[1] == "d2d4" then return "c2c4" end
	else
		if #ucis == 1 and ucis[1] == "d2d4" then return "d7d5" end
		if #ucis == 2 and ucis[1] == "d2d4" and ucis[2] == "c2c4" then
			for _, u in ipairs({ "e7e6", "c7c6", "d5c4" }) do
				local m = moveFromUci(u, text)
				if m and applyMove(text, m) then return u end
			end
		end
	end
	return nil
end

local ui = { rayfield = nil, status = nil, info = nil, autoToggle = nil, hintToggle = nil }

function ui.setStatus(text)
	if ui.status then
		pcall(function() ui.status:Set({ Title = "Status", Content = text }) end)
	else
		print("[RoChess] " .. text)
	end
end

function ui.setInfo(text)
	if ui.info then
		pcall(function() ui.info:Set({ Title = "Engine", Content = text }) end)
	else
		print("[RoChess] " .. text)
	end
end

local function sendSessionMove(s, move, uci)
	local app = getApp()
	local before = #(s.ucis or {})
	local ok, err = pcall(function() return app.onBoardMove(move.from, move.to, move.promo or 0, false) end)
	if not ok then
		warn("[RoChess] onBoardMove error: " .. tostring(err))
		return false
	end
	C.awaitingPly = before + 1
	C.awaitingSince = os.clock()
	print("[RoChess] sent " .. uci)
	return true
end

local function ourTurnIn(s, fen)
	local fenTurn = fen:match("^%S+%s+(%S+)")
	if C.color and fenTurn then
		return fenTurn == (C.color == 0 and "w" or "b")
	end
	if type(s.isMyTurn) ~= "function" then return false end
	local ok, t = pcall(function() return s:isMyTurn() end)
	local turn = ok and t == true
	if turn and fenTurn then
		C.color = fenTurn == "w" and 0 or 1
	end
	return turn
end

local function handleAnalyzeFail()
	if poolExhausted() then
		ui.setStatus("Engine moves rejected by game, waiting...")
		C.cooldown = os.clock() + 5
	else
		warn("[RoChess] cloud analysis failed, retrying")
		C.cooldown = os.clock() + 2.5
		ui.setStatus("Cloud failed, retrying...")
	end
end

local function sessionTick(s, fen, force)
	if s.over then
		C.computed = nil
		clearHint()
		ui.setStatus("Game over")
		return
	end
	if C.awaitingPly then
		local ucis = s.ucis or {}
		if #ucis >= C.awaitingPly then
			C.awaitingPly = nil
			C.computed = nil
		elseif os.clock() - C.awaitingSince > 6 then
			warn("[RoChess] move confirm timeout")
			if C.computed then C.failed[C.computed.uci] = true end
			C.awaitingPly = nil
			C.computed = nil
			C.cooldown = os.clock() + 2
		else
			ui.setStatus((C.autoplay and "Autoplay ON" or "Hints ON") .. " | move sent...")
			return
		end
	end
	if not ourTurnIn(s, fen) then
		C.computed = nil
		if C.hintFor then clearHint() end
		ui.setStatus((C.autoplay and "Autoplay ON" or (C.hints and "Hints ON" or "Idle")) .. " | waiting for opponent...")
		return
	end
	if C.lastFen ~= fen then
		C.failed = {}
		C.lastFen = fen
	end
	if force then C.cooldown = 0 end
	if C.cooldown > os.clock() then return end
	if not (force or C.autoplay or C.hints) then return end

	if C.computed and C.computed.fen == fen then
		maybeHint(C.computed.move)
		if C.autoplay then
			if sendSessionMove(s, C.computed.move, C.computed.uci) then return end
			C.failed[C.computed.uci] = true
			C.computed = nil
			C.cooldown = os.clock() + 3
		end
		return
	end

	local text = fenToText(fen)
	if not text then
		C.cooldown = os.clock() + 1
		return
	end
	local ourColor = C.color or 0

	if C.autoplay then
		local book = bookMove(text, s.ucis or {}, ourColor)
		if book and not C.failed[book] then
			local m = moveFromUci(book, text)
			if m and applyMove(text, m) then
				ui.setStatus("Opening book | instant")
				if sendSessionMove(s, m, book) then return end
				C.failed[book] = true
				C.cooldown = os.clock() + 3
			end
		end
	end

	local ms = myClockMs(s) or 60000
	ui.setStatus("Thinking | Stockfish d" .. tostring(pickDepth(s)) .. "...")
	local best = analyze(fen, text, ourColor, C.failed, pickDepth(s), ms)
	if not best then
		handleAnalyzeFail()
		return
	end
	C.computed = best
	print("[RoChess] " .. best.source .. " best " .. best.uci .. " eval " .. evalText(best.eval))
	ui.setInfo(best.source .. " | " .. best.uci .. " | eval " .. evalText(best.eval) .. lineText(best.line))
	maybeHint(best.move)
	if C.autoplay then
		if sendSessionMove(s, best.move, best.uci) then return end
		C.failed[best.uci] = true
		C.computed = nil
		C.cooldown = os.clock() + 3
	end
end

local function enterGuiOur()
	C.guiState = "our_turn"
	C.expected = nil
	C.pendingPos, C.pendingTicks = nil, 0
end

local function guiPositionChange(old, new)
	if C.guiState == "confirm" then
		local timedOut = os.clock() - C.confirmAt > 10
		if C.expected and new == C.expected then
			C.lastBoard = new
			C.guiState = "wait"
			if C.hintFor then clearHint() end
			return
		end
		if not timedOut then
			if C.pendingPos ~= new then
				C.pendingPos = new
				C.pendingTicks = 0
				return
			end
			C.pendingTicks += 1
			if C.pendingTicks < 3 then return end
		end
		C.lastBoard = new
		C.pendingPos, C.pendingTicks = nil, 0
		if C.expected then
			C.ep = inferEp(C.expected, new, 1 - (C.color or 0))
			C.failed = {}
			enterGuiOur()
		else
			C.guiState = "wait"
			if C.hintFor then clearHint() end
		end
		return
	end
	if C.guiState == "wait" then
		C.ep = inferEp(old, new, 1 - (C.color or 0))
		C.failed = {}
		C.lastBoard = new
		enterGuiOur()
		return
	end
	C.ep = nil
	C.computedG = nil
	C.lastBoard = new
	if C.hintFor then clearHint() end
	C.guiState = "wait"
end

local function guiPlay(g)
	if C.failed[g.uci] then
		C.computedG = nil
		return
	end
	print("[RoChess] playing " .. g.uci)
	if playMoveGui(g.move) then
		C.guiState = "confirm"
		C.confirmAt = os.clock()
		C.pendingPos, C.pendingTicks = nil, 0
	else
		C.failed[g.uci] = true
		C.computedG = nil
		C.cooldown = os.clock() + 1
	end
end

local function guiOurTurn(text, force)
	if not (force or C.autoplay or C.hints) then return end
	if force then C.cooldown = 0 end
	if C.cooldown > os.clock() then return end
	if C.computedG and C.computedG.text == text then
		maybeHint(C.computedG.move)
		if C.autoplay then guiPlay(C.computedG) end
		return
	end
	local turn = C.color or 0
	ui.setStatus((C.autoplay and "Autoplay ON" or "Thinking") .. " | querying Stockfish...")
	local fen = boardToFen(text, turn, C.ep)
	local best = analyze(fen, text, turn, C.failed, Config.stockfishDepth, 600000)
	if not best then
		handleAnalyzeFail()
		return
	end
	local expected = applyMove(text, best.move)
	if not expected then
		C.failed[best.uci] = true
		C.cooldown = os.clock() + 1
		return
	end
	C.computedG = { text = text, move = best.move, uci = best.uci, expected = expected }
	print("[RoChess] " .. best.source .. " best " .. best.uci .. " eval " .. evalText(best.eval))
	ui.setInfo(best.source .. " | " .. best.uci .. " | eval " .. evalText(best.eval) .. lineText(best.line))
	maybeHint(best.move)
	if C.autoplay then guiPlay(C.computedG) end
end

local function guiTick()
	local squares = getSquares()
	if not squares then
		if os.clock() - C.lastWarn > 5 then
			C.lastWarn = os.clock()
			warn("[RoChess] no Squares found under ChessUI")
		end
		return
	end
	local text = readSquaresText()
	if not hasKings(text) then
		if os.clock() - C.lastWarn > 5 then
			C.lastWarn = os.clock()
			local fr = squareFrame(30)
			local kids = {}
			if fr then
				for _, d in ipairs(fr:GetChildren()) do kids[#kids + 1] = d.Name .. ":" .. d.ClassName end
			end
			warn("[RoChess] board unreadable (no kings) | S30=" .. (fr and "found" or "missing") .. " kids=[" .. table.concat(kids, ",") .. "]")
		end
		return
	end
	if C.lastBoard == "" then
		if not C.color then resolveGuiColor(text) end
		C.lastBoard = text
		C.guiState = (C.color or 0) == 0 and "our_turn" or "wait"
		return
	end
	if text ~= C.lastBoard then
		guiPositionChange(C.lastBoard, text)
	end
	if C.guiState == "confirm" and os.clock() - C.confirmAt > 10 then
		warn("[RoChess] move not registered, recomputing")
		C.expected = nil
		C.failed = {}
		enterGuiOur()
	end
	if C.guiState == "our_turn" then
		guiOurTurn(C.lastBoard, false)
	end
end

local function enterMode(mode)
	if C.mode ~= mode then
		C.mode = mode
		C.computed, C.computedG, C.awaitingPly, C.lastFen = nil, nil, nil, nil
		C.guiState, C.lastBoard, C.expected = "boot", "", nil
		C.failed = {}
		C.cooldown = 0
		C.pool = nil
	end
end

local function tick()
	local app = getApp()
	local s = app and type(app.session) == "table" and app.session or nil
	if s and tonumber(s.myColor) then
		C.color = tonumber(s.myColor) == -1 and 1 or 0
	end
	local fen = s and getFen(s)
	if s and fen and app and type(app.onBoardMove) == "function" then
		enterMode("session")
		sessionTick(s, fen, false)
		return
	end
	if getSquares() then
		enterMode("gui")
		guiTick()
		return
	end
	enterMode("none")
	if os.clock() - C.lastWarn > 5 then
		C.lastWarn = os.clock()
		warn("[RoChess] waiting for a match | App=" .. tostring(app ~= nil) .. " session=" .. tostring(s ~= nil) .. " ChessUI=" .. tostring(playerGui:FindFirstChild("ChessUI") ~= nil))
	end
end

local function mainLoop()
	while C.running do
		task.wait(0.3)
		local ok, err = pcall(tick)
		if not ok then warn("[RoChess] loop error: " .. tostring(err)) end
	end
end

local function redrawHint()
	local m = C.computed and C.computed.move or (C.computedG and C.computedG.move)
	if m then drawHint(m) end
end

local function dump()
	local app = getApp()
	local s = getSession()
	local squares = getSquares()
	local fr = squares and squares:FindFirstChild("S30")
	local kids = {}
	if fr then
		for _, d in ipairs(fr:GetChildren()) do kids[#kids + 1] = d.Name .. ":" .. d.ClassName end
	end
	local poolInfo = C.pool and (#C.pool.list .. " candidates") or "none"
	warn("DUMP App=" .. tostring(app ~= nil) .. " session=" .. tostring(s ~= nil)
		.. " over=" .. tostring(s and s.over) .. " squares=" .. tostring(squares ~= nil)
		.. " color=" .. tostring(C.color) .. " pool=" .. poolInfo .. " S30=[" .. table.concat(kids, ",") .. "]")
end

local function rescan()
	Squares = nil
	C.computed, C.computedG, C.awaitingPly, C.lastFen = nil, nil, nil, nil
	C.lastBoard, C.expected, C.guiState, C.ep = "", nil, "boot", nil
	C.failed = {}
	C.cooldown = 0
	C.pool = nil
	C.mode = "boot"
	clearHint()
	ui.setStatus("Rescanning...")
end

local function requestHintNow()
	local s = getSession()
	local fen = s and getFen(s)
	if s and fen and type(getApp().onBoardMove) == "function" then
		if s.over then return end
		if not ourTurnIn(s, fen) then
			ui.setStatus("Not your turn")
			return
		end
		sessionTick(s, fen, true)
		return
	end
	if C.guiState ~= "our_turn" then
		ui.setStatus("Not your turn")
		return
	end
	guiOurTurn(C.lastBoard, true)
end

local api = {
	config = Config,
	stop = function()
		C.running = false
		for _, conn in ipairs(C.connections) do pcall(function() conn:Disconnect() end) end
		clearHint()
		if ui.rayfield then pcall(function() ui.rayfield:Destroy() end) end
		shared.Rochess = nil
		getgenv().Rochess = nil
	end,
	toggleAutoplay = function()
		C.autoplay = not C.autoplay
		if ui.autoToggle then pcall(function() ui.autoToggle:Set(C.autoplay) end) end
		print("[RoChess] autoplay " .. (C.autoplay and "ON" or "OFF"))
	end,
	toggleHints = function()
		C.hints = not C.hints
		if C.hints then redrawHint() else clearHint() end
		if ui.hintToggle then pcall(function() ui.hintToggle:Set(C.hints) end) end
		print("[RoChess] hints " .. (C.hints and "ON" or "OFF"))
	end,
	hint = requestHintNow,
	rescan = rescan,
	dump = dump,
}

local function mountUi()
	local ok, rayfield = pcall(function()
		return loadstring(fetchText("https://sirius.menu/rayfield") or "return nil")()
	end)
	if not ok or not rayfield then
		warn("[RoChess] Rayfield failed to load: " .. tostring(rayfield))
		return
	end
	ui.rayfield = rayfield
	local function safe(fn, ...)
		local ok2, res = pcall(fn, ...)
		if not ok2 then warn("[RoChess] ui: " .. tostring(res)) end
		return res
	end
	local window = safe(rayfield.CreateWindow, rayfield, {
		Name = "RoChess - Stockfish Bot",
		LoadingTitle = "RoChess",
		LoadingSubtitle = "Unified engine pipeline",
		ConfigurationSaving = { Enabled = false },
		KeySystem = false,
	})
	if not window then return end
	local tab = safe(window.CreateTab, window, "Engine", "brain")
	if not tab then return end
	ui.status = safe(tab.CreateParagraph, tab, { Title = "Status", Content = "Loading..." })
	ui.info = safe(tab.CreateParagraph, tab, { Title = "Engine", Content = "-" })
	ui.autoToggle = safe(tab.CreateToggle, tab, {
		Name = "Autoplay (F4)",
		CurrentValue = Config.autoplay,
		Callback = function(v) C.autoplay = v end,
	})
	ui.hintToggle = safe(tab.CreateToggle, tab, {
		Name = "Hints (F5)",
		CurrentValue = Config.hints,
		Callback = function(v)
			C.hints = v
			if v then redrawHint() else clearHint() end
		end,
	})
	safe(tab.CreateSlider, tab, {
		Name = "Strength (5-15)",
		Range = { 5, 15 },
		Increment = 1,
		CurrentValue = Config.stockfishDepth,
		Callback = function(v)
			Config.stockfishDepth = v
			C.computed, C.computedG, C.pool = nil, nil, nil
		end,
	})
	safe(tab.CreateButton, tab, { Name = "Hint Now", Callback = requestHintNow })
	safe(tab.CreateButton, tab, { Name = "Rescan", Callback = rescan })
	safe(tab.CreateButton, tab, { Name = "Unload", Callback = api.stop })
	safe(rayfield.Notify, rayfield, {
		Title = "RoChess",
		Content = "Loaded - unified pipeline ready",
		Duration = 4,
	})
end

local function initialize()
	mountUi()
	C.connections[#C.connections + 1] = uis.InputBegan:Connect(function(input, processed)
		if processed then return end
		if input.KeyCode == Config.toggleKey then api.toggleAutoplay()
		elseif input.KeyCode == Config.hintKey then api.toggleHints() end
	end)
	shared.Rochess = api
	getgenv().Rochess = api
	print("[RoChess] loaded | API: getgenv().Rochess")
	task.spawn(mainLoop)
end

xpcall(initialize, function(err)
	warn("[RoChess] init error: " .. tostring(err))
	warn(debug.traceback())
end)
