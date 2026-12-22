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
	stockfishDepth = 30,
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

local function fetchText(url)
	if typeof(request) == "function" then
		local ok, r = pcall(request, { Url = url, Method = "GET" })
		if ok and r and r.Success and typeof(r.Body) == "string" and r.Body ~= "" then return r.Body end
	end
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if ok and typeof(body) == "string" and body ~= "" then return body end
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
				for _ = 1, n do file += 1 end
			else
				text[indexOf(file, rank)] = c
				file += 1
			end
			i += 1
		end
	end
	return table.concat(text)
end

local function fenEp(fen)
	local ep = fen:match("^%S+%s+%S+%s+%S+%s+(%S+)")
	if not ep or ep == "-" then return nil end
	return coordToIndex(ep)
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

local function decodeJson(body)
	local ok, data = pcall(function() return http:JSONDecode(body) end)
	if ok and type(data) == "table" then return data end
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

-- Cloud Stockfish: v2 API first (deepest), then s.php, then Lichess cache.
local function cloudCandidates(fen, depth)
	local enc = http:UrlEncode(fen)
	local found = {}
	local function add(coord, eval, source, d)
		if coord then found[#found + 1] = { coord = coord, eval = eval, source = source, depth = d or 0 } end
	end
	local function tryV2(d)
		local data = decodeJson(fetchText("https://stockfish.online/api/s/v2.php?fen=" .. enc .. "&depth=" .. d) or "")
		if data and data.success and firstToken(data.bestmove) then
			add(firstToken(data.bestmove), data.mate and ("#" .. tostring(data.mate)) or normEval(data.evaluation), "Stockfish Cloud d" .. d, d)
			return true
		end
		return false
	end
	local function trySphp(d)
		local url = "https://stockfish.online/api/s.php?fen=" .. enc .. (d and ("&depth=" .. d) or "")
		local data = decodeJson(fetchText(url) or "")
		if data and firstToken(data.bestmove) then
			add(firstToken(data.bestmove), normEval(data.eval), d and ("Stockfish Cloud d" .. d) or "Stockfish Cloud", tonumber(data.depth) or d or 0)
			return true
		end
		return false
	end
	if not tryV2(depth) then trySphp(depth) end
	if depth ~= 25 then trySphp(25) end
	trySphp(nil)
	local data = decodeJson(fetchText("https://lichess.org/api/cloud-eval?fen=" .. enc .. "&multiPv=1") or "")
	if data and type(data.pvs) == "table" and data.pvs[1] and type(data.pvs[1].moves) == "string" then
		local eval = nil
		if data.pvs[1].cp then eval = data.pvs[1].cp / 100
		elseif data.pvs[1].mate then eval = "#" .. tostring(data.pvs[1].mate) end
		add(data.pvs[1].moves:match("%S+"), eval, "Stockfish Cloud (Lichess)", tonumber(data.depth) or 0)
	end
	table.sort(found, function(a, b) return (a.depth or 0) > (b.depth or 0) end)
	return found
end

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

local function sessionMyTurn(s)
	if type(s.isMyTurn) ~= "function" then return true end
	local ok, t = pcall(function() return s:isMyTurn() end)
	if ok then return t == true end
	return true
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

local function playMove(move)
	local app = getApp()
	if app and type(app.onBoardMove) == "function" then
		local ok, res = pcall(function() return app.onBoardMove(move.from, move.to, move.promo or 0, false) end)
		if ok then return true, "remote" end
		warn("[RoChess] onBoardMove error: " .. tostring(res))
		return false, "error"
	end
	return playMoveGui(move), "click"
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
end

local function drawHint(move)
	clearHint()
	local app = getApp()
	if app and app.board and type(app.board.setArrow) == "function" then
		local ok = pcall(function() app.board:setArrow("rochess_hint", move.from, move.to) end)
		if ok then hintArrow = true; return end
	end
	local squares = getSquares()
	for _, idx in ipairs({ move.from, move.to }) do
		local fr = squareFrame(idx)
		if fr and squares then
			local f = Instance.new("Frame")
			f.BackgroundTransparency = 0.45
			f.BackgroundColor3 = Color3.fromRGB(80, 255, 120)
			f.Size = fr.Size
			f.Position = fr.Position
			f.ZIndex = 10
			f.Parent = squares
			hintFrames[#hintFrames + 1] = f
		end
	end
end

local function analyze(fen, text, ourColor, failed)
	for _, c in ipairs(cloudCandidates(fen, Config.stockfishDepth)) do
		if not failed[c.coord] then
			local move = moveFromUci(c.coord, text)
			if not move then
				failed[c.coord] = true
			elseif not failed[moveId(move)] then
				local eval = c.eval
				if ourColor == 1 and type(eval) == "number" then eval = -eval end
				return { move = move, uci = c.coord, eval = eval, source = c.source, fen = fen }
			end
		end
	end
	return nil
end

local function evalText(v)
	if type(v) == "number" then return string.format("%+.2f", v) end
	if type(v) == "string" then return v end
	return "?"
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

local C = {
	running = true,
	autoplay = Config.autoplay,
	hints = Config.hints,
	mode = "boot",
	color = nil,
	lastWarn = 0,
	cooldown = 0,
	failed = {},
	-- session mode
	computed = nil,
	lastFen = nil,
	awaitingPly = nil,
	awaitingSince = 0,
	-- gui mode
	guiState = "boot",
	lastBoard = "",
	expected = nil,
	confirmAt = 0,
	pendingPos = nil,
	pendingTicks = 0,
	ep = nil,
	connections = {},
}

local function sessionTick(s, fen)
	if s.over then
		C.computed = nil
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
	if not sessionMyTurn(s) then
		C.computed = nil
		ui.setStatus((C.autoplay and "Autoplay ON" or "Hints ON") .. " | waiting for opponent...")
		return
	end
	if C.lastFen ~= fen then
		C.failed = {}
		C.lastFen = fen
	end
	if C.cooldown > os.clock() then return end
	if not (C.autoplay or C.hints) then return end
	if C.computed and C.computed.fen == fen then
		if C.autoplay then
			local ok, how = playMove(C.computed.move)
			if ok and how == "remote" then
				C.awaitingPly = #(s.ucis or {}) + 1
				C.awaitingSince = os.clock()
				print("[RoChess] sent " .. C.computed.uci)
			elseif ok then
				C.expected = applyMove(fenToText(fen) or "", C.computed.move)
				C.guiState = "confirm"
				C.confirmAt = os.clock()
				C.pendingPos, C.pendingTicks = nil, 0
				C.mode = "gui"
			else
				C.failed[C.computed.uci] = true
				C.computed = nil
				C.cooldown = os.clock() + 3
			end
		end
		return
	end
	ui.setStatus("Thinking | Stockfish d" .. tostring(Config.stockfishDepth) .. "...")
	local text = fenToText(fen)
	if not text then
		C.cooldown = os.clock() + 1
		return
	end
	local ourColor = C.color or 0
	local best = analyze(fen, text, ourColor, C.failed)
	if not best then
		warn("[RoChess] cloud analysis failed, retrying")
		C.cooldown = os.clock() + 2.5
		ui.setStatus("Cloud failed, retrying...")
		return
	end
	C.computed = best
	print("[RoChess] " .. best.source .. " best " .. best.uci .. " eval " .. evalText(best.eval))
	ui.setInfo(best.source .. " | " .. best.uci .. " | eval " .. evalText(best.eval))
	if C.hints then drawHint(best.move) end
	if C.autoplay then
		local ok, how = playMove(best.move)
		if ok and how == "remote" then
			C.awaitingPly = #(s.ucis or {}) + 1
			C.awaitingSince = os.clock()
			print("[RoChess] sent " .. best.uci)
		elseif ok then
			C.expected = applyMove(text, best.move)
			C.guiState = "confirm"
			C.confirmAt = os.clock()
			C.pendingPos, C.pendingTicks = nil, 0
			C.mode = "gui"
		else
			C.failed[best.uci] = true
			C.computed = nil
			C.cooldown = os.clock() + 3
		end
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
			clearHint()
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
			clearHint()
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
	clearHint()
	C.guiState = "wait"
end

local function guiPlay(g)
	if C.failed[g.uci] then
		C.computedG = nil
		return
	end
	print("[RoChess] playing " .. g.uci)
	local ok = playMoveGui(g.move)
	if ok then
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
	if C.cooldown > os.clock() then return end
	if C.computedG and C.computedG.text == text then
		if C.autoplay then guiPlay(C.computedG) end
		return
	end
	local turn = C.color or 0
	ui.setStatus((C.autoplay and "Autoplay ON" or "Thinking") .. " | querying Stockfish...")
	local fen = boardToFen(text, turn, C.ep)
	local best = analyze(fen, text, turn, C.failed)
	if not best then
		C.cooldown = os.clock() + 2.5
		ui.setStatus("Cloud failed, retrying...")
		return
	end
	local expected = applyMove(text, best.move)
	if not expected then
		C.failed[best.uci] = true
		C.cooldown = os.clock() + 1
		return
	end
	C.computedG = { text = text, move = best.move, uci = best.uci, expected = expected, eval = best.eval, source = best.source }
	print("[RoChess] " .. best.source .. " best " .. best.uci .. " eval " .. evalText(best.eval))
	ui.setInfo(best.source .. " | " .. best.uci .. " | eval " .. evalText(best.eval))
	if C.hints or force then drawHint(best.move) end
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

local function tick()
	local app = getApp()
	local s = app and type(app.session) == "table" and app.session or nil
	if s and tonumber(s.myColor) then
		C.color = tonumber(s.myColor) == -1 and 1 or 0
	end
	local fen = s and getFen(s)
	if s and fen and app and type(app.onBoardMove) == "function" then
		if C.mode ~= "session" then
			C.mode = "session"
			C.computed, C.awaitingPly, C.lastFen = nil, nil, nil
			C.guiState, C.lastBoard, C.expected = "boot", "", nil
		end
		sessionTick(s, fen)
		return
	end
	if getSquares() then
		if C.mode ~= "gui" then
			C.mode = "gui"
			C.computed, C.awaitingPly, C.lastFen = nil, nil, nil
			C.guiState, C.lastBoard, C.expected = "boot", "", nil
		end
		guiTick()
		return
	end
	if C.mode ~= "none" then
		C.mode = "none"
		clearHint()
	end
	if os.clock() - C.lastWarn > 5 then
		C.lastWarn = os.clock()
		warn("[RoChess] waiting for a match | App=" .. tostring(app ~= nil) .. " session=" .. tostring(s ~= nil) .. " ChessUI=" .. tostring(playerGui:FindFirstChild("ChessUI") ~= nil))
	end
end

local function mainLoop()
	while C.running do
		task.wait(0.4)
		local ok, err = pcall(tick)
		if not ok then warn("[RoChess] loop error: " .. tostring(err)) end
	end
end

local function dump()
	local app = getSession() and getApp() or getApp()
	local s = getSession()
	local squares = getSquares()
	local fr = squares and squares:FindFirstChild("S30")
	local kids = {}
	if fr then
		for _, d in ipairs(fr:GetChildren()) do kids[#kids + 1] = d.Name .. ":" .. d.ClassName end
	end
	warn("DUMP App=" .. tostring(app ~= nil) .. " session=" .. tostring(s ~= nil)
		.. " over=" .. tostring(s and s.over) .. " squares=" .. tostring(squares ~= nil)
		.. " S30=[" .. table.concat(kids, ",") .. "]")
end

local function rescan()
	Squares = nil
	C.computed, C.computedG, C.awaitingPly, C.lastFen = nil, nil, nil, nil
	C.lastBoard, C.expected, C.guiState, C.ep = "", nil, "boot", nil
	C.failed = {}
	C.mode = "boot"
	clearHint()
	ui.setStatus("Rescanning...")
end

local function requestHintNow()
	local s = getSession()
	local fen = s and getFen(s)
	if s and fen and type(getApp().onBoardMove) == "function" then
		if s.over then return end
		if not sessionMyTurn(s) then
			ui.setStatus("Not your turn")
			return
		end
		C.computed = nil
		C.cooldown = 0
		sessionTick(s, fen)
		return
	end
	if C.guiState ~= "our_turn" then
		ui.setStatus("Not your turn")
		return
	end
	C.computedG = nil
	C.cooldown = 0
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
		if not C.hints then clearHint() end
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
		LoadingSubtitle = "Stockfish autopilot",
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
			if not v then clearHint() end
		end,
	})
	safe(tab.CreateSlider, tab, {
		Name = "Stockfish Depth",
		Range = { 15, 32 },
		Increment = 1,
		CurrentValue = Config.stockfishDepth,
		Callback = function(v)
			Config.stockfishDepth = v
			C.computed, C.computedG = nil, nil
		end,
	})
	safe(tab.CreateButton, tab, { Name = "Hint Now", Callback = requestHintNow })
	safe(tab.CreateButton, tab, { Name = "Rescan", Callback = rescan })
	safe(tab.CreateButton, tab, { Name = "Unload", Callback = api.stop })
	safe(rayfield.Notify, rayfield, {
		Title = "RoChess",
		Content = "Loaded - join a match to start",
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
