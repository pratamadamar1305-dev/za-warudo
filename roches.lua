-- RoChess Engine v17 - strongest cloud Stockfish + auto-hint + Rayfield UI
-- One script: paste into Delta/any executor inside RoChess! (place 130878180532794).
-- F4 = toggle autoplay, F5 = toggle hints, F8 = hint now.

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local player = Players.LocalPlayer

local Config = {}   -- setRoChessConfig{readPiece=fn, imageMap=table, myColor=1|-1}
local api = {}      -- setRoChessApi{onBoardMove=fn, boardToFen=fn}

local function getShared()
	return (getgenv and getgenv().Rochess) or shared and shared.Rochess
end
local function ensureShared()
	local s = getShared()
	if not s then
		s = {}
		if shared then shared.Rochess = s end
		if getgenv then getgenv().Rochess = s end
	end
	return s
end
local SH = ensureShared()
SH.Config, SH.api = SH.Config or Config, SH.api or api
Config, api = SH.Config, SH.api

local BOOK = {
	w = { "d2d4", "c2c4" },
	b = { "d7d5", "e7e6", "c7c6", "d5c4" },
}

local cfg = {
	think = 3, depth = 12, timeout = 4,
	autoplay = false, hints = true,
	book = true, engine = "auto",
	promo = { q = 5, r = 4, b = 3, n = 2 },
	tapDelay = 0.4,
}
local function readCfg(k)
	if type(Config[k]) ~= "nil" then return Config[k] end
	return cfg[k]
end

local function now() return os.clock() * 1000 end
local function clamp(v, a, b) return math.max(a, math.min(b, v)) end
local function firstToken(s)
	if type(s) ~= "string" then return nil end
	return s:match("^%s*(%S+)")
end
local function copyList(t)
	local n = {}
	if type(t) == "table" then for i = 1, #t do n[i] = t[i] end end
	return n
end

local alive = true
local uiMode, statusSink
local myColor = 1
local ourTurn, awaitingPly, confirmUci, lastFen, playedFen, playedAt
local rejectedMoves, failed, cooldowns, netFails = {}, {}, {}, 0
local hintFrom, hintTo, hintLabel, hintLines
local lastThink = 0
local mode, app, session, boardRoot
local tickConn
local hintTab, statusEl, togAutoplay, togHints, sldThink, sldDepth, rayOpen

local function status(msg)
	if uiMode ~= "ray" and uiMode ~= "fallback" then return end
	if statusSink then pcall(statusSink, msg) end
	print("[RoChess] " .. tostring(msg))
end
local function setMode(m)
	if mode ~= m then mode = m; lastFen = nil; playedFen = nil; awaitingPly = nil end
end
local function ourColor()
	local c = Config.myColor
	if c == 1 or c == -1 then return c end
	return myColor
end

local function getApp()
	local function tryPath(parts)
		local node = RS
		for _, n in ipairs(parts) do
			node = node:FindFirstChild(n) or node:WaitForChild(n, 3)
			if not node then return nil end
		end
		return node
	end
	return tryPath({ "ChessClient", "App" }) or tryPath({ "Chess", "Client", "App" }) or tryPath({ "Chess", "App" })
end

local function resolveApp()
	local a = getApp()
	if a and type(a.onBoardMove) == "function" then
		app = a
		session = a.session or a:FindFirstChild("Session")
		boardRoot = a.board
		if session and type(session.getFen) == "function" then
			setMode("session")
		else
			setMode("gui")
		end
		return true
	end
	return false
end

local function resolveBoard()
	local ui = player:FindFirstChild("PlayerGui")
	local chessUI = ui and ui:FindFirstChild("ChessUI")
	local root = chessUI and chessUI:FindFirstChild("Root")
	local b = root and root:FindFirstChild("Board")
	if not b then return false end
	boardRoot = b
	if mode ~= "session" then setMode("gui") end
	return true
end

local FILES = "abcdefgh"
local function sqIndex(square)
	local file = square:sub(1, 1)
	local rank = tonumber(square:sub(2, 2))
	if not file or not rank then return nil end
	local col = FILES:find(file)
	if not col then return nil end
	return (rank - 1) * 8 + col
end

-- Game convention (verified): onBoardMove wants 1-based numbers (a1=1..h8=64);
-- promoId = 0 or {q=5,r=4,b=3,n=2}; return value unreliable -> confirm via session.ucis.
local function sendSessionMove(from, to, promoUci)
	if not app or type(app.onBoardMove) ~= "function" then return false end
	local f, t = sqIndex(from), sqIndex(to)
	if not f or not t then return false end
	local promoId = 0
	if promoUci then promoId = readCfg("promo")[promoUci:sub(1, 1)] or 0 end
	local ok, res = pcall(app.onBoardMove, f, t, promoId, false)
	return ok and res ~= false
end

local function pushMove(uci, isOurs)
	if uci and #uci >= 4 then
		session.ucis[#session.ucis + 1] = uci
		if isOurs then playedFen = lastFen end
	end
end

local function sessionUcis()
	local t = session and session.ucis
	if type(t) == "table" then return t end
	if type(t) == "function" then
		local ok, r = pcall(t, session)
		if ok and type(r) == "table" then return r end
	end
	return nil
end

local function normEval(v)
	if v == nil then return nil end
	if type(v) == "string" then
		if v:sub(1, 1) == "#" then
			local n = tonumber(v:sub(2))
			return n and (n > 0 and 9999 - n or -9999 - n)
		end
		v = tonumber(v)
		if not v then return nil end
	end
	if type(v) ~= "number" then return nil end
	if math.abs(v) > 10 then return v / 100 end
	return v
end

local function apiGet(url, timeout)
	local req = request or (syn and syn.request) or (http_request or (fluxus and fluxus.request))
	if not req then return nil, "no request function" end
	local t0 = now()
	local done, body, code
	local th = task.spawn(function()
		local ok, resp = pcall(req, { Url = url, Method = "GET" })
		if ok and type(resp) == "table" then
			body, code = resp.Body, resp.StatusCode
		end
		done = true
	end)
	while not done and now() - t0 < (timeout or cfg.timeout) * 1000 do task.wait(0.05) end
	if not done then pcall(task.cancel, th); return nil, "timeout" end
	if not body or body == "" then return nil, "empty" end
	return body, code
end

local function decodeJson(s)
	if type(s) ~= "string" or s == "" then return nil end
	local ok, obj = pcall(HttpService.JSONDecode, HttpService, s)
	if ok then return obj end
	return nil
end

local function postJson(url, payload, timeout)
	local req = request or (syn and syn.request) or (http_request or (fluxus and fluxus.request))
	if not req then return nil, "no request function" end
	local t0 = now()
	local done, body, code
	local th = task.spawn(function()
		local ok, resp = pcall(req, {
			Url = url, Method = "POST",
			Headers = { ["Content-Type"] = "application/json", ["Accept"] = "application/json" },
			Body = HttpService:JSONEncode(payload),
		})
		if ok and type(resp) == "table" then
			body, code = resp.Body, resp.StatusCode
		end
		done = true
	end)
	while not done and now() - t0 < (timeout or cfg.timeout) * 1000 do task.wait(0.05) end
	if not done then pcall(task.cancel, th); return nil, "timeout" end
	if not body or body == "" then return nil, "empty" end
	return body, code
end

local function findButton(container)
	for _, d in ipairs(container:GetDescendants()) do
		if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then return d end
	end
end

local function doTap(button)
	local gui = button:FindFirstAncestorOfClass("ScreenGui")
	if gui then
		local players = game:GetService("Players")
		local plr = players.LocalPlayer
		local pg = plr and plr:FindFirstChild("PlayerGui")
		if pg and gui.Parent ~= pg and gui.Enabled then
			gui.Enabled = false
			task.delay(0.3, function() gui.Enabled = true end)
		end
	end
	pcall(function()
		VirtualInputManager:SendMouseButtonEvent(
			button.AbsolutePosition.X + button.AbsoluteSize.X / 2,
			button.AbsolutePosition.Y + button.AbsoluteSize.Y / 2, 0, true, game, 0)
		task.wait(0.05)
		VirtualInputManager:SendMouseButtonEvent(
			button.AbsolutePosition.X + button.AbsoluteSize.X / 2,
			button.AbsolutePosition.Y + button.AbsoluteSize.Y / 2, 0, false, game, 0)
	end)
end

local function findButtonOnSquare(squareFrame)
	for _, d in ipairs(squareFrame:GetDescendants()) do
		if d:IsA("TextButton") and d.Visible then return d end
		if d:IsA("ImageButton") and d.Visible then return d end
	end
end

local function findSquareFrame(file, rank)
	local b = boardRoot
	if not b then return nil end
	local idx = sqIndex(file .. rank)
	if idx then
		local ok, f = pcall(function() return b:FindFirstChild("S" .. idx) end)
		if ok and f then return f end
	end
	local key = (file .. rank):lower()
	for _, d in ipairs(b:GetDescendants()) do
		if d:IsA("Frame") and d.Name:lower() == key then return d end
	end
	return nil
end

local function tapSquare(file, rank)
	local f = findSquareFrame(file, rank)
	if not f then return false end
	local b1 = findButtonOnSquare(f)
	if b1 then doTap(b1); return true end
	local sqIdx = sqIndex(file .. rank)
	if sqIdx then
		local col = ((sqIdx - 1) % 8) + 1
		local row = math.ceil(sqIdx / 8)
		local ok, colRow = pcall(function() return boardRoot.colRow and boardRoot:colRow(sqIdx) end)
		if ok and type(colRow) == "table" then col, row = colRow[1], colRow[2] end
		local pos = UDim2.fromScale((col - 0.5) / 8, (row - 0.5) / 8)
		local btn = findButton(boardRoot)
		if btn then doTap(btn); task.wait(0.15); doTap(btn); return true end
		pcall(function()
			local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
			if vp then
				VirtualInputManager:SendMouseButtonEvent(
					boardRoot.AbsolutePosition.X + pos.X.Scale * boardRoot.AbsoluteSize.X,
					boardRoot.AbsolutePosition.Y + pos.Y.Scale * boardRoot.AbsoluteSize.Y,
					0, true, game, 0)
				task.wait(0.05)
				VirtualInputManager:SendMouseButtonEvent(
					boardRoot.AbsolutePosition.X + pos.X.Scale * boardRoot.AbsoluteSize.X,
					boardRoot.AbsolutePosition.Y + pos.Y.Scale * boardRoot.AbsoluteSize.Y,
					0, false, game, 0)
			end
		end)
		return true
	end
	return false
end

local function boardToFen()
	if mode == "session" and session and type(session.getFen) == "function" then
		local ok, fen = pcall(session.getFen, session)
		if ok and type(fen) == "string" and fen:find(" ") then return fen end
	end
	if Config.boardToFen then
		local ok, fen = pcall(Config.boardToFen)
		if ok and type(fen) == "string" and fen:find(" ") then return fen end
	end
	return nil
end

local function getReadPiece()
	return Config.readPiece
end

local PIECE_IMAGES = {
	[108253639129512] = "K", [128494764910602] = "Q", [133288029788689] = "R",
	[85269847273836] = "B", [111025513068016] = "N", [130108347060797] = "P",
	[99364349373891] = "k", [87797543393819] = "q", [92908975354335] = "r",
	[72796651173850] = "b", [104573159846789] = "n", [71167246324478] = "p",
}
local function readPieceFromImage(img)
	if type(img) ~= "string" then return nil end
	local id = img:match("rbxassetid%-(%d+)")
	local ch = id and PIECE_IMAGES[tonumber(id)]
	if not ch then
		for piece, pid in pairs(PIECE_IMAGES) do
			if img:find(tostring(pid), 1, true) then ch = piece; break end
		end
	end
	if not ch then return nil end
	return ch
end

local function visToBoard(n)
	if orient == "b" then return 65 - n end
	return n
end
local function clearHint()
	if hintLabel then pcall(function() hintLabel:Destroy() end); hintLabel = nil end
	if hintFrom and boardRoot then pcall(function() boardRoot:Destroy() end) end
	if app and app.board and type(app.board.setArrow) == "function" then
		pcall(app.board.setArrow, app.board, "urochess", nil)
	end
	hintFrom, hintTo, hintLines = nil, nil, nil
end
local function setHint(fromIdx, toIdx, uci)
	if not cfg.hints then return end
	clearHint()
	if not fromIdx or not toIdx then return end
	hintFrom, hintTo = fromIdx, toIdx
	if app and app.board and type(app.board.setArrow) == "function" then
		pcall(app.board.setArrow, app.board, "urochess", fromIdx, toIdx)
	end
	pcall(function()
		if not boardRoot then return end
		local sq = boardRoot:FindFirstChild("S" .. fromIdx)
		if not sq then return end
		local lbl = Instance.new("TextLabel")
		lbl.Name = "RoChessHint"
		lbl.BackgroundTransparency = 1
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.Text = "→"
		lbl.TextColor3 = Color3.fromRGB(255, 214, 64)
		lbl.TextScaled = true
		lbl.Font = Enum.Font.GothamBold
		lbl.ZIndex = 20
		lbl.Parent = sq
		hintLabel = lbl
		task.delay(10, function() if hintLabel == lbl then clearHint() end end)
	end)
	if uci then
		hintLines = { "Hint: " .. uci .. "  (" .. fromIdx .. " -> " .. toIdx .. ")" }
	end
end

-- GUI-mode helpers (orientation-aware: S1..S64 are VISUAL frames, read via board.Pieces)
local function frameOf(n)
	return boardRoot and boardRoot:FindFirstChild("S" .. n)
end
local function detectOrientation()
	local kb = findSquareFrame("e", 1) or findSquareFrame("e", 8)
	if not kb then
		local s1, s64 = frameOf(1), frameOf(64)
		if s1 and s64 then return (s1.AbsolutePosition.Y > s64.AbsolutePosition.Y) and "w" or "b" end
		return "w"
	end
	local y = kb.AbsolutePosition.Y
	for _, sq in ipairs({ findSquareFrame("e", 1), findSquareFrame("e", 8) }) do
		if sq and sq.AbsolutePosition.Y < y then y = sq.AbsolutePosition.Y end
	end
	local rank = (y == (findSquareFrame("e", 1) or {}).AbsolutePosition) and 1 or 8
	return rank <= 4 and "w" or "b"
end
local function scanVisual()
	if not boardRoot or mode == "session" then return nil end
	orient = detectOrientation()
	local grid = {}
	local imgMap = Config.imageMap
	local readPiece = getReadPiece()
	local pieces = boardRoot:FindFirstChild("Pieces")
	local list = pieces and pieces:GetChildren() or boardRoot:GetChildren()
	for _, c in ipairs(list) do
		if c:IsA("ImageLabel") or c:IsA("ImageHandleAdornment") then
			local piece = nil
			if readPiece then piece = pcall(readPiece, c) and readPiece(c) or nil end
			if not piece and c:IsA("ImageLabel") then piece = readPieceFromImage(c.Image) end
			if not piece and imgMap then piece = imgMap[c.Name] or imgMap[c.Image] end
			if piece and piece ~= "" then
				local best, bestD
				for n = 1, 64 do
					local f = frameOf(n)
					if f then
						local dx = (c.AbsolutePosition.X + c.AbsoluteSize.X / 2) - (f.AbsolutePosition.X + f.AbsoluteSize.X / 2)
						local dy = (c.AbsolutePosition.Y + c.AbsoluteSize.Y / 2) - (f.AbsolutePosition.Y + f.AbsoluteSize.Y / 2)
						local d = dx * dx + dy * dy
						if not bestD or d < bestD then best, bestD = n, d end
					end
				end
				local sqSize = (frameOf(1) and frameOf(1).AbsoluteSize.X) or 40
				if best and bestD and bestD < (0.75 * sqSize) ^ 2 then grid[best] = piece end
			end
		end
	end
	if next(grid) == nil then return nil end
	return grid
end

local function fenToText(fen)
	if type(fen) ~= "string" then return nil end
	local boardPart = fen:match("^%S+")
	if not boardPart then return nil end
	local rows = {}
	for row in boardPart:gmatch("[^/]+") do
		local r = ""
		local i = 1
		while i <= #row do
			local ch = row:sub(i, i)
			if ch:match("%d") then
				for _ = 1, tonumber(ch) do r = r .. "." end
			else
				r = r .. ch
			end
			i = i + 1
		end
		rows[#rows + 1] = r
	end
	if #rows ~= 8 then return nil end
	local txt = {}
	for rank = 8, 1, -1 do
		local row = rows[9 - rank]
		for col = 1, 8 do
			local c = row:sub(col, col)
			txt[#txt + 1] = (c == "." or c == "") and " " or c
		end
		txt[#txt + 1] = "\n"
	end
	return table.concat(txt)
end

local function fenToBoard(fen)
	if type(fen) ~= "string" then return nil end
	local boardPart, turn = fen:match("^(%S+)%s+(%S+)")
	if not boardPart then return nil end
	local rows, grid = {}, {}
	for row in boardPart:gmatch("[^/]+") do rows[#rows + 1] = row end
	if #rows ~= 8 then return nil end
	for i = 1, 8 do
		local row, col = rows[i], 1
		local j = 1
		while j <= #row do
			local ch = row:sub(j, j)
			if ch:match("%d") then
				col = col + tonumber(ch)
			else
				grid[((8 - i) * 8) + col] = ch
				col = col + 1
			end
			j = j + 1
		end
	end
	return grid, (turn == "w") and 1 or -1
end

local function epFile(fen)
	if type(fen) ~= "string" then return nil end
	local ep = fen:match("%s(%a%d%s*%S*)$")
	if ep then
		local square = ep:match("^(%a%d)")
		if square and square:lower() ~= "-" then return square:sub(1, 1) end
	end
	return nil
end

local function inferEp(fromUci, toUci)
	local fromSq = fromUci:sub(1, 2)
	local toSq = toUci:sub(1, 2)
	local fromFile = fromSq:sub(1, 1)
	local fromRank = tonumber(fromSq:sub(2))
	local toFile = toSq:sub(1, 1)
	if fromFile == toFile and fromRank and math.abs(tonumber(toSq:sub(2)) - fromRank) == 2 then
		return toFile .. ((fromRank + tonumber(toSq:sub(2))) / 2)
	end
	return epFile(lastFen)
end

local function pushUci(uci)
	if type(uci) ~= "string" or #uci < 4 then return end
	if session and session.ucis then table.insert(session.ucis, uci) end
end

local function applyOpponentMove(uci)
	if not uci or #uci < 4 then return false end
	pushUci(uci)
	local from, to = uci:sub(1, 2), uci:sub(3, 4)
	tapSquare(from:sub(1, 1), from:sub(2))
	task.wait(cfg.tapDelay)
	tapSquare(to:sub(1, 1), to:sub(2))
	if #uci >= 5 then
		task.wait(0.15)
		local b = findButton(boardRoot)
		if b then doTap(b) end
	end
	return true
end

local function gameMoveCount()
	local t = sessionUcis()
	if t then return #t end
	local f = boardToFen()
	if f then
		local half = f:match("%s(%d+)%s+%d+$")
		if half then return math.floor(tonumber(half) / 2) end
	end
	return 0
end

local function findBookMove(fen)
	if not readCfg("book") then return nil end
	local moves = gameMoveCount()
	if moves >= 2 then return nil end
	local turn = fen:match("%s(%w)%s")
	local list = BOOK[(turn == "w") and "w" or "b"]
	local cands = {}
	for _, u in ipairs(list) do
		local fromIdx, toIdx, pr = sqIndex(u:sub(1, 2)), sqIndex(u:sub(3, 4)), u:sub(5, 5)
		if session and type(session.findMove) == "function" then
			local ok, mv = pcall(session.findMove, session, fromIdx, toIdx, pr ~= "" and (readCfg("promo")[pr] or 0) or 0)
			if ok and mv then cands[#cands + 1] = u end
		else
			cands[#cands + 1] = u
		end
	end
	if #cands == 0 then return nil end
	return cands[math.random(#cands)]
end

-- ---------- Stockfish providers (shared by session + GUI) ----------
local function lichessBest(fen, depth, timeout)
	local body, code = apiGet("https://lichess.org/api/cloud-eval?fen="
		.. HttpService:UrlEncode(fen) .. "&multiPv=1", timeout)
	if not body or (code and code >= 400) then return nil end
	local d = decodeJson(body)
	if type(d) ~= "table" or type(d.pvs) ~= "table" or not d.pvs[1] then return nil end
	local pv = d.pvs[1]
	if type(pv.moves) ~= "string" or pv.moves == "" then return nil end
	return { move = pv.moves:match("^%S+"), score = pv.cp, depth = d.depth or depth }
end

local function chessdbBest(fen, depth, timeout)
	local body, code = apiGet("https://chessdb.cn/cdb.php?action=querypv&board="
		.. HttpService:UrlEncode(fen) .. "&json=1", timeout)
	if not body or (code and code >= 400) then return nil end
	local d = decodeJson(body)
	if type(d) ~= "table" or d.status ~= "ok" or type(d.pv) ~= "table" or not d.pv[1] then return nil end
	return { move = d.pv[1], score = d.score, depth = d.depth or depth }
end

local function v2Best(fen, depth, timeout)
	local d = clamp(depth, 1, 15) -- provider rejects depth > 15 (API v2 limit)
	local body, code = apiGet("https://stockfish.online/api/s/v2.php?fen="
		.. HttpService:UrlEncode(fen) .. "&depth=" .. d, timeout)
	if not body or (code and code >= 400) then return nil end
	local j = decodeJson(body)
	if type(j) ~= "table" or not j.bestmove then return nil end
	local mv = firstToken(j.bestmove)
	if mv ~= nil and (mv == "0000" or mv == "(none)") then return nil end
	local evalPawns = j.evaluation ~= nil and tonumber(j.evaluation)
		or (j.score ~= nil and normEval(j.score)) or nil
	local mate = tonumber(j.mate) or nil
	return { move = mv, score = evalPawns, mate = mate, depth = depth }
end

local function awsBest(fen, depth, timeout)
	local left = timeout and (timeout * 1000) or 4000
	local think = clamp(left - 500, 400, 3500)
	local body, code = postJson("https://engine.aws-prac-route53.com/v1", {
		fen = fen, depth = clamp(depth, 1, 20),
		maxThinkingTime = think, skillLevel = 20,
	}, timeout)
	if not body or (code and code >= 400) then return nil end
	local d = decodeJson(body)
	if type(d) ~= "table" then return nil end
	local mv = d.bestmove or d.move
	mv = firstToken(mv)
	if mv ~= nil and (mv == "0000" or mv == "(none)") then return nil end
	return { move = mv, score = normEval(d.score or d.eval or d.cp), depth = d.depth or depth }
end

local function chessapiBest(fen, depth, timeout)
	local think = math.max(60, math.floor((timeout or 4) * 100 * 0.6))
	local body, code = postJson("https://chess-api.com/v1", {
		fen = fen, depth = math.max(1, math.min(16, depth)),
		variants = 5, maxThinkingTime = math.min(100, think),
	}, timeout)
	if not body or (code and code >= 400) then return nil end
	local d = decodeJson(body)
	if type(d) ~= "table" then return nil end
	local mv = firstToken(d.move)
	if mv ~= nil and (mv == "0000" or mv == "(none)") then return nil end
	return { move = mv, score = normEval(d.eval or d.centipawns or d.score), mate = tonumber(d.mate) or nil,
		depth = d.depth or depth }
end

local providers = {
	{ id = "chessapi", fn = chessapiBest },
	{ id = "v2", fn = v2Best },
	{ id = "lichess", fn = lichessBest },
	{ id = "cdb", fn = chessdbBest },
	{ id = "aws", fn = awsBest },
}
local NET = "__net__"
local pendingPool, pendingFen, pendingDepth, pendingThink, poolKey
local hintBusy, hintLastKey = false, nil

local function share(id, frac, hardCap)
	local left = pendingThink - (now() - lastThink)
	if left <= 0 then return 0 end
	return math.min(left * frac, hardCap or math.huge)
end

local function may(id, frac, hardCap)
	local cd = cooldowns[id]
	if cd and cd > now() then return false end
	local left = pendingThink - (now() - lastThink)
	if left < 50 then return false end
	return math.min(left * frac, hardCap or math.huge)
end

local function handleAnalyzeFail(id)
	failed[id] = now()
	cooldowns[id] = now() + 18000
end

local function netOk() netFails = 0; failed[NET] = nil end
local function netFail()
	netFails = netFails + 1
	failed[NET] = now()
	cooldowns[NET] = now() + math.min(15000, 5000 * netFails)
end

local function pushPooled(res)
	if type(res) ~= "table" or not res.move then return end
	local mv = res.move
	if mv == "0000" or mv == "(none)" or mv == "(empty)" then return end
	if rejectedMoves[mv] then return end
	if not pendingPool then pendingPool = {} end
	for _, e in ipairs(pendingPool) do
		if e.move == mv then
			if (tonumber(e.depth) or 0) < (tonumber(res.depth) or 0) then
				e.score = res.score or e.score
				e.depth = res.depth or e.depth
				e.provider = res.provider or e.provider
				e.mate = res.mate or e.mate
			end
			return
		end
	end
	res.rank = (#pendingPool == 0) and 1 or 2
	pendingPool[#pendingPool + 1] = res
end

local function finishPool()
	local pool = pendingPool
	local fen = pendingFen
	pendingPool, pendingFen, pendingDepth, pendingThink, poolKey = nil, nil, nil, nil, nil
	if not pool or #pool == 0 then return end
	table.sort(pool, function(a, b)
		local am, bm = a.mate and 1 or 0, b.mate and 1 or 0
		if am ~= bm then return am > bm end
		local as, bs = a.score or 0, b.score or 0
		if as ~= bs then return as > bs end
		return (tonumber(a.depth) or 0) > (tonumber(b.depth) or 0)
	end)
	local dedup, pick = {}, nil
	for _, e in ipairs(pool) do
		if not dedup[e.move] then dedup[e.move] = true; if not pick then pick = e end end
	end
	if pick then
		status("Hint: " .. pick.move .. "  (eval "
			.. (pick.mate and ("#" .. pick.mate) or string.format("%+.2f", pick.score or 0))
			.. ", depth " .. tostring(pick.depth or 0) .. ", " .. tostring(pick.provider or "?") .. ")")
		local f, t = pick.move:sub(1, 2), pick.move:sub(3, 4)
		setHint(sqIndex(f), sqIndex(t), pick.move)
	end
end

local stallRounds = 0
local function stall(msg)
	stall(msg)
end
local function allProvidersFailed()
	local t = now()
	for _, p in ipairs(providers) do
		local f = failed[p.id]
		if not f or t - f > 30000 then return false end
	end
	return true
end

local function ensurePool(fen, depth, thinkMs)
	local key = fen .. "|" .. tostring(depth) .. "|" .. tostring(math.floor(thinkMs / 500))
	if poolKey == key and pendingPool then return true end
	pendingPool, pendingFen, pendingDepth, pendingThink, poolKey = {}, fen, depth, thinkMs, key
	lastThink = now()
	hintLastKey = nil
	stallRounds = 0
	local budgetMs = thinkMs + 700
	for i, p in ipairs(providers) do
		if may(p.id, 18, 1400) > 0 then
			task.spawn(function()
				local ok, res = pcall(p.fn, fen, depth, budgetMs / 1000)
				if ok and type(res) == "table" then
					res.provider = p.id
					if res.move then pushPooled(res); netOk() end
				elseif not ok then
					handleAnalyzeFail(p.id)
				end
				pendingPool = pendingPool or {}
				if (not pendingPool or #pendingPool == 0) and i == #providers then finishPool() end
			end)
		end
	end
	return true
end

local function rankMove(m, ourTurnSign)
	if m == nil then return nil end
	local from, to, promo = m:sub(1, 2), m:sub(3, 4), m:sub(5, 5)
	if #m < 4 then return nil end
	local f, t = sqIndex(from), sqIndex(to)
	if not f or not t then return nil end
	local key = m .. ":" .. tostring(ourTurnSign)
	if rejectedMoves[key] then return nil end
	if failed[key] and now() - failed[key] < 30000 then return nil end
	return { from = from, to = to, uci = m, promo = promo, score = nil, idx = m }
end

local function analyze()
	local fen = boardToFen()
	if not fen then status("No board found"); return end
	if session and session.over then
		if cfg.autoplay then setAutoplay(false) end
		clearHint()
		status("Game over")
		return
	end
	if session and session.kind == "idle" then
		setMode("session")
		status("Waiting for a match…")
		return
	end
	local turn = fen:match("%s(%w)%s") or "w"
	local ourTurnSign = (turn == "w") and 1 or -1
	if mode == "session" and type(session.isMyTurn) == "function" then
		local ok, v = pcall(session.isMyTurn, session)
		if ok and v ~= nil then ourTurnSign = v and 1 or -1 end
	end
	local think = clamp(readCfg("think"), 1, 4)
	if session and session.clockFor then
		local ok, c = pcall(session.clockFor, session, ourTurnSign)
		if ok and type(c) == "number" then think = math.min(think, math.max(1, math.floor(c))) end
	end
	if now() - lastThink < think * 1000 then return end

	if ourTurnSign ~= myColor and mode ~= "session" then
		myColor = ourTurnSign
	end
	if ourTurnSign ~= myColor then
		status("Waiting for opponent…")
		return
	end
	if session and type(session.isMyTurn) == "function" then
		local ok, v = pcall(session.isMyTurn, session)
		if ok and v == false then status("Waiting for opponent…"); return end
	end
	local bookUci = findBookMove(fen)
	if bookUci then
		local f, t = sqIndex(bookUci:sub(1, 2)), sqIndex(bookUci:sub(3, 4))
		if f and t then
			setHint(f, t, bookUci)
			status("Book: " .. bookUci)
		end
		if cfg.autoplay then sendMove(bookUci) end
		return
	end
	if fen == playedFen and now() - playedAt < 6000 then status("Move registered…"); return end
	local depth = clamp(readCfg("depth"), 1, 15)
	local thinkMs = think * 1000
	if fen ~= pendingFen then
		ensurePool(fen, depth, thinkMs)
		return
	end
	if not pendingPool or #pendingPool == 0 then
		if now() - lastThink < thinkMs + 700 then return end
		ensurePool(fen, depth, thinkMs)
		return
	end
	if now() - lastThink < thinkMs then return end
	finishPool()
end

local function sendMove(uci, promo)
	if not uci or #uci < 4 then return false end
	local from, to = uci:sub(1, 2), uci:sub(3, 4)
	if mode == "session" and session and session.ucis then
		local before = #sessionUcis()
		sendSessionMove(from, to, promo or uci:sub(5, 5))
		awaitingPly = before + 1
		confirmUci = uci
		playedAt = now()
		return true
	end
	local fromF, toF = findSquareFrame(from:sub(1, 1), from:sub(2)),
		findSquareFrame(to:sub(1, 1), to:sub(2))
	if not fromF or not toF then return false end
	local bf = findButtonOnSquare(fromF)
	if not bf then return false end
	doTap(bf)
	task.wait(cfg.tapDelay)
	local bt = findButtonOnSquare(toF)
	if bt then doTap(bt) end
	if #uci >= 5 then
		task.wait(0.15)
		local bq = findButton(boardRoot)
		if bq then doTap(bq) end
	end
	playedFen, playedAt = lastFen, now()
	return true
end

local function applyPick(pick)
	if not pick or not pick.move then return end
	if cfg.autoplay and (mode == "session" or ourTurn) then
		if not sendMove(pick.move, pick.promo) then
			status("Tap blocked - press Hint Now (F8)")
		end
	end
end

local function tick()
	if not alive then return end
	if not app then resolveApp() end
	if not boardRoot then resolveBoard() end
	if not app and not boardRoot then
		status("Waiting for a game…")
		return
	end
	if session and session.over then
		if cfg.autoplay then setAutoplay(false) end
		clearHint()
		status("Game over")
		return
	end
	if mode == "session" and session then
		local ucis = sessionUcis()
		local n = ucis and #ucis or 0
		if session.kind == "idle" then
			status("Waiting for a match…")
			return
		end
		if awaitingPly and n >= awaitingPly then
			awaitingPly, confirmUci = nil, nil
			if cfg.hints then clearHint() end
		elseif awaitingPly and now() - playedAt > 8000 then
			local fen = boardToFen()
			local advanced = fen and lastFen and fen ~= lastFen
			if advanced then
				awaitingPly, confirmUci = nil, nil
				if cfg.hints then clearHint() end
			else
				if confirmUci then
					rejectedMoves[confirmUci] = true
					failed[confirmUci] = now()
					cooldowns[confirmUci] = now() + 30000
				end
				awaitingPly, confirmUci = nil, nil
				status("Move not accepted - retrying")
				if cfg.hints then clearHint() end
			end
		end
		local okTurn, isOur = pcall(function() return session:isMyTurn() end)
		ourTurn = okTurn and isOur or false
		if not awaitingPly then
			local fen = boardToFen()
			if fen then lastFen = fen end
			if ourTurn then
				analyze()
				local pick = selectFromPool()
				if pick then applyPick(pick) end
			else
				status("Waiting for opponent…")
			end
		end
	else
		if not boardRoot then status("Waiting for a game…"); return end
		if awaitingPly then
			local fen = boardToFen()
			local advanced = fen and lastFen and fen ~= lastFen
			if advanced or now() - playedAt > 4000 then
				awaitingPly = nil
				if cfg.hints then clearHint() end
			end
		end
		local grid = scanVisual()
		if not grid then status("Reading board…"); return end
		local fen = boardToFen()
		local turn = (fen and fen:match("%s(%w)%s")) or "w"
		local ourTurnSign = (turn == "w") and 1 or -1
		if ourTurnSign ~= myColor then
			myColor = ourTurnSign
			if Config.myColor == nil then
				local g = getShared()
				if g and g.setMyColor then pcall(g.setMyColor, myColor) end
			end
		end
		if ourTurnSign == myColor then
			ourTurn = true
			analyze()
			local pick = selectFromPool()
			if pick then applyPick(pick) end
		else
			ourTurn = false
			status("Waiting for opponent…")
		end
	end
end

local function startTicking()
	if tickConn then return end
	tickConn = task.spawn(function()
		while alive do
			local ok, err = xpcall(tick, debug.traceback)
			if not ok then print("[RoChess] tick error: " .. tostring(err)) end
			task.wait(0.5)
		end
	end)
end

-- ---------- Rayfield UI (official Create* API, verified against docs) ----------
local Rayfield, window
local function loadRayfieldLib()
	for _, url in ipairs({
		"https://sirius.menu/rayfield",
		"https://raw.githubusercontent.com/sirius-menu/rayfield/refs/heads/main/source.lua",
	}) do
		for _ = 1, 2 do
			local ok, src = pcall(game.HttpGet, game, url)
			if ok and type(src) == "string" and #src > 1000 then
				local ok2, lib = pcall(loadstring, src)
				if ok2 and type(lib) == "function" then
					local ok3, r = pcall(lib)
					if ok3 and type(r) == "table" and type(r.CreateWindow) == "function" then
						return r
					end
				end
			end
		end
	end
	return nil
end

local function uiShowsTitle()
	local roots = {}
	pcall(function() roots[#roots + 1] = gethui() end)
	pcall(function() roots[#roots + 1] = game:GetService("CoreGui") end)
	pcall(function() roots[#roots + 1] = player:FindFirstChild("PlayerGui") end)
	for _, root in ipairs(roots) do
		if root then
			local ok, found = pcall(function()
				for _, d in ipairs(root:GetDescendants()) do
					if d:IsA("TextLabel") and d.Visible and d.Text and d.Text:find("RoChess", 1, true) then
						return true
					end
				end
			end)
			if ok and found then return true end
		end
	end
	return false
end

local function buildFallbackUI()
	local gui = Instance.new("ScreenGui")
	gui.Name = "RoChessUI"
	gui.ResetOnSpawn = false
	local par = gethui and gethui() or game:GetService("CoreGui")
	if not pcall(function() gui.Parent = par end) then
		par = player:WaitForChild("PlayerGui")
		gui.Parent = par
	end
	local panel = Instance.new("Frame")
	panel.Size = UDim2.fromOffset(250, 350)
	panel.Position = UDim2.new(0, 20, 0.5, -175)
	panel.BackgroundColor3 = Color3.fromRGB(25, 25, 30)
	panel.BorderSizePixel = 0
	panel.Active = true
	panel.Parent = gui
	pcall(function()
		local c = Instance.new("UICorner", panel); c.CornerRadius = UDim.new(0, 10)
	end)
	pcall(function()
		local drag = Instance.new("UIDragger", panel)
		drag.DragStart = function() return panel.Position end
		drag.DragMove = function(_, p) panel.Position = p end
	end)

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -12, 0, 30)
	title.Position = UDim2.fromOffset(10, 6)
	title.BackgroundTransparency = 1
	title.Text = "RoChess Engine v17"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Font = Enum.Font.GothamBold
	title.TextSize = 16
	title.Parent = panel

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -20, 0, 40)
	statusLbl.Position = UDim2.fromOffset(10, 40)
	statusLbl.BackgroundColor3 = Color3.fromRGB(35, 35, 42)
	statusLbl.TextColor3 = Color3.fromRGB(210, 210, 220)
	statusLbl.Font = Enum.Font.Gotham
	statusLbl.TextSize = 13
	statusLbl.TextWrapped = true
	statusLbl.Text = "Starting…"
	statusLbl.Parent = panel
	pcall(function() local c = Instance.new("UICorner", statusLbl); c.CornerRadius = UDim.new(0, 6) end)

	local function row(y, label)
		local f = Instance.new("Frame")
		f.Size = UDim2.new(1, -20, 0, 34)
		f.Position = UDim2.fromOffset(10, y)
		f.BackgroundColor3 = Color3.fromRGB(35, 35, 42)
		f.Parent = panel
		pcall(function() local c = Instance.new("UICorner", f); c.CornerRadius = UDim.new(0, 6) end)
		local t = Instance.new("TextLabel")
		t.Size = UDim2.new(1, -12, 1, 0)
		t.Position = UDim2.fromOffset(8, 0)
		t.BackgroundTransparency = 1
		t.Text = label
		t.TextColor3 = Color3.fromRGB(220, 220, 230)
		t.TextXAlignment = Enum.TextXAlignment.Left
		t.Font = Enum.Font.Gotham
		t.TextSize = 14
		t.Parent = f
		return f, t
	end
	local function button(parent, text, x, w, cb)
		local b = Instance.new("TextButton")
		b.Size = UDim2.fromOffset(w, 26)
		b.Position = UDim2.fromOffset(x, 4)
		b.BackgroundColor3 = Color3.fromRGB(60, 60, 75)
		b.Text = text
		b.TextColor3 = Color3.fromRGB(240, 240, 245)
		b.Font = Enum.Font.GothamBold
		b.TextSize = 14
		b.Parent = parent
		pcall(function() local c = Instance.new("UICorner", b); c.CornerRadius = UDim.new(0, 6) end)
		b.MouseButton1Click:Connect(cb)
		return b
	end

	local autoRow = row(88, "Autoplay")
	local autoVal = Instance.new("TextLabel")
	autoVal.Size = UDim2.fromOffset(60, 26)
	autoVal.Position = UDim2.new(1, -70, 0, 4)
	autoVal.BackgroundTransparency = 1
	autoVal.Font = Enum.Font.GothamBold
	autoVal.TextSize = 14
	autoVal.Parent = autoRow
	local hintRow = row(128, "Hints (auto-draw)")
	local hintVal = Instance.new("TextLabel")
	hintVal.Size = UDim2.fromOffset(60, 26)
	hintVal.Position = UDim2.new(1, -70, 0, 4)
	hintVal.BackgroundTransparency = 1
	hintVal.Font = Enum.Font.GothamBold
	hintVal.TextSize = 14
	hintVal.Parent = hintRow

	local thinkRow = row(168, "Think (s)")
	local thinkVal
	button(thinkRow, "-", 150, 26, function() setThink(cfg.think - 1) end)
	thinkVal = Instance.new("TextLabel")
	thinkVal.Size = UDim2.fromOffset(40, 26)
	thinkVal.Position = UDim2.fromOffset(180, 4)
	thinkVal.BackgroundTransparency = 1
	thinkVal.Font = Enum.Font.GothamBold
	thinkVal.TextSize = 15
	thinkVal.Parent = thinkRow
	button(thinkRow, "+", 224, 26, function() setThink(cfg.think + 1) end)

	local depthRow = row(208, "Depth")
	local depthVal
	button(depthRow, "-", 150, 26, function() setDepth(cfg.depth - 1) end)
	depthVal = Instance.new("TextLabel")
	depthVal.Size = UDim2.fromOffset(40, 26)
	depthVal.Position = UDim2.fromOffset(180, 4)
	depthVal.BackgroundTransparency = 1
	depthVal.Font = Enum.Font.GothamBold
	depthVal.TextSize = 15
	depthVal.Parent = depthRow
	button(depthRow, "+", 224, 26, function() setDepth(cfg.depth + 1) end)

	local hintBtn = row(248, "")
	hintBtn:FindFirstChildOfClass("TextLabel"):Destroy()
	button(hintBtn, "Hint Now", 8, 100, function() computed = nil; status("Hint requested") end)
	button(hintBtn, "Rescan", 116, 60, function()
		local savedFen = lastFen
		lastFen = nil
		playedFen = nil
		awaitingPly = nil
		app = nil
		session = nil
		boardRoot = nil
		mode = nil
		if savedFen then lastFen = savedFen end
		clearHint()
		status("Rescanning…")
	end)
	local unloadBtn = row(288, "")
	unloadBtn:FindFirstChildOfClass("TextLabel"):Destroy()
	button(unloadBtn, "Unload", 8, 100, function()
		alive = false
		if tickConn then pcall(task.cancel, tickConn); tickConn = nil end
		pcall(function() gui:Destroy() end)
		if Rayfield then pcall(function() Rayfield:Destroy() end) end
	end)

	statusSink = function(msg)
		if statusLbl then statusLbl.Text = tostring(msg) end
	end
	uiMode = "fallback"
	print("UI: fallback (no Rayfield)")
end

local function buildRayfieldUI()
	local elements = 0
	local base = Rayfield
	local tab
	local ok, err = pcall(function()
		window = base:CreateWindow({
			Title = "RoChess Engine v17",
			Icon = "eye",
			SubTitle = "Stockfish cloud · auto-hint",
			Theme = "Dark",
			ShowTextInTitle = false,
			ConfigurationSaving = { Enabled = false },
		})
		if type(window) ~= "table" then error("no window") end
		tab = window:CreateTab("Engine", "eye")
		if type(tab) ~= "table" then error("no tab") end

		-- current Rayfield uses Create* (docs: Add* not available); fall back if older build
		local function mk(baseName, props)
			local fn = tab["Create" .. baseName] or tab["Add" .. baseName]
			if type(fn) ~= "function" then return nil end
			local okE, el = pcall(fn, tab, props)
			if okE and el then elements = elements + 1; return el end
			return nil
		end

		local st = mk("Label", "Starting…") or mk("Paragraph", { Title = "Status", Content = "Starting…" })
		if st then
			if type(st.Set) == "function" then
				if type(st.SetText) == "function" then
					statusSink = function(m) pcall(function() st:Set(m) end) end
				else
					statusSink = function(m) pcall(function() st:Set({ Title = "Status", Content = tostring(m) }) end) end
				end
			else
				statusSink = function(m)
					pcall(function() st:Set(m) end)
					pcall(function() st:Set({ Title = "Status", Content = tostring(m) }) end)
				end
			end
		end
		if statusSink then status("Ready") end

		togAutoplay = mk("Toggle", {
			Name = "Autoplay",
			CurrentValue = cfg.autoplay,
			Flag = "RoChessAutoplay",
			Callback = function(v) setAutoplay(v and true or false) end,
		})
		togHints = mk("Toggle", {
			Name = "Hints (auto-draw)",
			CurrentValue = cfg.hints,
			Flag = "RoChessHints",
			Callback = function(v) setHints(v and true or false) end,
		})
		sldThink = mk("Slider", {
			Name = "Think (s)",
			Range = { 1, 4 },
			Increment = 1,
			Suffix = "s",
			CurrentValue = cfg.think,
			Flag = "RoChessThink",
			Callback = function(v) setThink(tonumber(v) or cfg.think) end,
		})
		sldDepth = mk("Slider", {
			Name = "Depth",
			Range = { 1, 15 },
			Increment = 1,
			CurrentValue = cfg.depth,
			Flag = "RoChessDepth",
			Callback = function(v) setDepth(tonumber(v) or cfg.depth) end,
		})
		mk("Button", {
			Name = "Hint Now",
			Callback = function() computed = nil; status("Hint requested") end,
		})
		mk("Button", {
			Name = "Rescan game",
			Callback = function()
				local savedFen = lastFen
				lastFen = nil
				playedFen = nil
				awaitingPly = nil
				app = nil
				session = nil
				boardRoot = nil
				mode = nil
				if savedFen then lastFen = savedFen end
				clearHint()
				status("Rescanning…")
			end,
		})
		mk("Button", {
			Name = "Unload",
			Callback = function()
				alive = false
				if tickConn then pcall(task.cancel, tickConn); tickConn = nil end
				if Rayfield then pcall(function() Rayfield:Destroy() end) end
			end,
		})
		mk("Paragraph", {
			Title = "Keys",
			Content = "F4 autoplay · F5 hints · F8 hint now",
		})
	end)
	if not ok or elements < 5 or not togAutoplay or not togHints then
		error("build failed: " .. tostring(err) .. " (elements=" .. tostring(elements) .. ")")
	end
	uiMode = "ray"
	print("UI: Rayfield (" .. tostring(elements) .. " elements)")
	return true
end

local function openUI()
	if uiMode == "ray" and window and type(window.Load) == "function" then
		pcall(function() window:Load() end)
	end
end

local function initUI()
	Rayfield = loadRayfieldLib()
	if Rayfield then
		local ok = pcall(buildRayfieldUI)
		if ok and uiMode == "ray" then
			task.delay(3.5, function()
				if uiMode == "ray" and not uiShowsTitle() then
					print("UI: window not visible -> fallback")
					pcall(function() if Rayfield and Rayfield.Destroy then Rayfield:Destroy() end end)
					statusSink = nil
					uiMode = nil
					buildFallbackUI()
				end
			end)
			return
		end
		pcall(function() if Rayfield and Rayfield.Destroy then Rayfield:Destroy() end end)
		statusSink = nil
		uiMode = nil
		print("UI: Rayfield build failed -> fallback")
	end
	buildFallbackUI()
end

local function setThink(v)
	cfg.think = clamp(math.floor(tonumber(v) or cfg.think), 1, 4)
	if Config.think == nil then Config.think = cfg.think end
	poolKey = nil
	refreshUiWidgets()
end
local function setDepth(v)
	cfg.depth = clamp(math.floor(tonumber(v) or cfg.depth), 1, 15)
	if Config.depth == nil then Config.depth = cfg.depth end
	poolKey = nil
	refreshUiWidgets()
end
local function setAutoplay(v)
	cfg.autoplay = v and true or false
	if Config.autoplay == nil then Config.autoplay = cfg.autoplay end
	refreshUiWidgets()
	status(cfg.autoplay and "Autoplay ON" or "Autoplay OFF")
end
local function setHints(v)
	cfg.hints = v and true or false
	if Config.hints == nil then Config.hints = cfg.hints end
	if not cfg.hints then clearHint() end
	refreshUiWidgets()
end

local function refreshUiWidgets()
	if uiMode == "ray" then
		pcall(function() if togAutoplay and togAutoplay.Set then togAutoplay:Set(cfg.autoplay) end end)
		pcall(function() if togHints and togHints.Set then togHints:Set(cfg.hints) end end)
		pcall(function() if sldThink and sldThink.Set then sldThink:Set(cfg.think) end end)
		pcall(function() if sldDepth and sldDepth.Set then sldDepth:Set(cfg.depth) end end)
	elseif uiMode == "fallback" then
		pcall(function()
			if autoVal then autoVal.Text = cfg.autoplay and "ON" or "OFF" end
			if autoVal then autoVal.TextColor3 = cfg.autoplay and Color3.fromRGB(80, 220, 120) or Color3.fromRGB(160, 160, 170) end
			if hintVal then hintVal.Text = cfg.hints and "ON" or "OFF" end
			if hintVal then hintVal.TextColor3 = cfg.hints and Color3.fromRGB(80, 220, 120) or Color3.fromRGB(160, 160, 170) end
			if thinkVal then thinkVal.Text = tostring(cfg.think) end
			if depthVal then depthVal.Text = tostring(cfg.depth) end
		end)
	end
end

local function boot()
	print("RoChess Engine v17")
	initUI()
	refreshUiWidgets()
	resolveApp()
	resolveBoard()
	startTicking()
end

UIS.InputBegan:Connect(function(input, gpe)
	if gpe then return end
	if input.KeyCode == Enum.KeyCode.F4 then
		setAutoplay(not cfg.autoplay)
	elseif input.KeyCode == Enum.KeyCode.F5 then
		setHints(not cfg.hints)
	elseif input.KeyCode == Enum.KeyCode.F8 then
		computed = nil
		status("Hint requested")
	elseif input.KeyCode == (Enum.KeyCode[readCfg("openKey")] or Enum.KeyCode.K) then
		openUI()
	end
end)

if getShared().loaded and getShared().cleanup then pcall(getShared().cleanup) end
local g = getShared()
g.loaded = true
g.cleanup = function()
	alive = false
	if tickConn then pcall(task.cancel, tickConn); tickConn = nil end
	clearHint()
	if Rayfield then pcall(function() Rayfield:Destroy() end) end
	local par = gethui and gethui()
	if par then local gui = par:FindFirstChild("RoChessUI"); if gui then gui:Destroy() end end
end
g.api = api
g.setConfig = function(t)
	if type(t) == "table" then
		for k, v in pairs(t) do Config[k] = v end
	end
end
g.setMyColor = function(c) if c == 1 or c == -1 then Config.myColor = c end end

boot()
return api
