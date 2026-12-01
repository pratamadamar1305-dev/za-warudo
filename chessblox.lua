-- ChessBlox
-- Byte executor. Rayfield UI + highest-Stockfish engine (Lichess cloud eval / Stockfish.online / built-in).

-- ENGINE_START
local Engine = {}

local yield = (task and task.wait) or function() end
local clock = (tick and function()
	return tick()
end) or (os and os.clock) or function()
	return 0
end
local YIELD_EVERY = 1024
local deadline = math.huge

local FILES = "abcdefgh"
local MATE = 1000000

local PIECE_VALUES = { P = 100, N = 320, B = 330, R = 500, Q = 900, K = 20000 }

-- Piece-square tables, rank 8 first (a8..h8), classic simplified eval.
local PST = {
	P = {
		0, 0, 0, 0, 0, 0, 0, 0,
		50, 50, 50, 50, 50, 50, 50, 50,
		10, 10, 20, 30, 30, 20, 10, 10,
		5, 5, 10, 25, 25, 10, 5, 5,
		0, 0, 0, 20, 20, 0, 0, 0,
		5, -5, -10, 0, 0, -10, -5, 5,
		5, 10, 10, -20, -20, 10, 10, 5,
		0, 0, 0, 0, 0, 0, 0, 0,
	},
	N = {
		-50, -40, -30, -30, -30, -30, -40, -50,
		-40, -20, 0, 0, 0, 0, -20, -40,
		-30, 0, 10, 15, 15, 10, 0, -30,
		-30, 5, 15, 20, 20, 15, 5, -30,
		-30, 0, 15, 20, 20, 15, 0, -30,
		-30, 5, 10, 15, 15, 10, 5, -30,
		-40, -20, 0, 5, 5, 0, -20, -40,
		-50, -40, -30, -30, -30, -30, -40, -50,
	},
	B = {
		-20, -10, -10, -10, -10, -10, -10, -20,
		-10, 0, 0, 0, 0, 0, 0, -10,
		-10, 0, 5, 10, 10, 5, 0, -10,
		-10, 5, 5, 10, 10, 5, 5, -10,
		-10, 0, 10, 10, 10, 10, 0, -10,
		-10, 10, 10, 10, 10, 10, 10, -10,
		-10, 5, 0, 0, 0, 0, 5, -10,
		-20, -10, -10, -10, -10, -10, -10, -20,
	},
	R = {
		0, 0, 0, 0, 0, 0, 0, 0,
		5, 10, 10, 10, 10, 10, 10, 5,
		-5, 0, 0, 0, 0, 0, 0, -5,
		-5, 0, 0, 0, 0, 0, 0, -5,
		-5, 0, 0, 0, 0, 0, 0, -5,
		-5, 0, 0, 0, 0, 0, 0, -5,
		-5, 0, 0, 0, 0, 0, 0, -5,
		0, 0, 0, 5, 5, 0, 0, 0,
	},
	Q = {
		-20, -10, -10, -5, -5, -10, -10, -20,
		-10, 0, 0, 0, 0, 0, 0, -10,
		-10, 0, 5, 5, 5, 5, 0, -10,
		-5, 0, 5, 5, 5, 5, 0, -5,
		0, 0, 5, 5, 5, 5, 0, -5,
		-10, 5, 5, 5, 5, 5, 0, -10,
		-10, 0, 5, 0, 0, 0, 0, -10,
		-20, -10, -10, -5, -5, -10, -10, -20,
	},
	K = {
		-30, -40, -40, -50, -50, -40, -40, -30,
		-30, -40, -40, -50, -50, -40, -40, -30,
		-30, -40, -40, -50, -50, -40, -40, -30,
		-30, -40, -40, -50, -50, -40, -40, -30,
		-20, -30, -30, -40, -40, -30, -30, -20,
		-10, -20, -20, -20, -20, -20, -20, -10,
		20, 20, 0, 0, 0, 0, 20, 20,
		20, 30, 10, 0, 0, 10, 30, 20,
	},
	KE = {
		-50, -40, -30, -20, -20, -30, -40, -50,
		-30, -20, -10, 0, 0, -10, -20, -30,
		-30, -10, 20, 30, 30, 20, -10, -30,
		-30, -10, 30, 40, 40, 30, -10, -30,
		-30, -10, 30, 40, 40, 30, -10, -30,
		-30, -10, 20, 30, 30, 20, -10, -30,
		-30, -30, 0, 0, 0, 0, -30, -30,
		-50, -30, -30, -30, -30, -30, -30, -50,
	},
}

local KNIGHT_OFFSETS = { { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 }, { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 } }
local KING_OFFSETS = { { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local nodes = 0

local function colorOf(p)
	if p == nil or p == "" then
		return nil
	end
	if p == string.upper(p) then
		return "w"
	end
	return "b"
end

local function onBoard(f, r)
	return f >= 0 and f < 8 and r >= 0 and r < 8
end

local function idx(f, r)
	return r * 8 + f + 1
end

local function sqFile(sq)
	return (sq - 1) % 8
end

local function sqRank(sq)
	return math.floor((sq - 1) / 8)
end

local function sqAlg(sq)
	return string.sub(FILES, sqFile(sq) + 1, sqFile(sq) + 1) .. tostring(sqRank(sq) + 1)
end

local function algSq(alg)
	local f = string.byte(string.sub(alg, 1, 1)) - 97
	local r = tonumber(string.sub(alg, 2, 2)) - 1
	if not onBoard(f, r) then
		return nil
	end
	return idx(f, r)
end

local function split(str, sep)
	local out = {}
	for part in string.gmatch(str, "([^" .. sep .. "]+)") do
		out[#out + 1] = part
	end
	return out
end

function Engine.parseFEN(fen)
	local board = table.create and table.create(64) or {}
	for i = 1, 64 do
		board[i] = ""
	end
	local parts = split(fen, " ")
	local rows = split(parts[1] or "", "/")
	for ri, row in ipairs(rows) do
		local rank = 8 - ri
		local file = 0
		for i = 1, #row do
			local c = string.sub(row, i, i)
			if string.match(c, "%d") then
				file = file + tonumber(c)
			else
				board[rank * 8 + file + 1] = c
				file = file + 1
			end
		end
	end
	return {
		board = board,
		turn = parts[2] or "w",
		castling = parts[3] or "-",
		ep = parts[4] or "-",
		half = tonumber(parts[5]) or 0,
		full = tonumber(parts[6]) or 1,
	}
end

function Engine.toFEN(state)
	local rows = {}
	for rank = 7, 0, -1 do
		local row, empty = "", 0
		for file = 0, 7 do
			local p = state.board[rank * 8 + file + 1]
			if p == "" then
				empty = empty + 1
			else
				if empty > 0 then
					row = row .. tostring(empty)
					empty = 0
				end
				row = row .. p
			end
		end
		if empty > 0 then
			row = row .. tostring(empty)
		end
		rows[#rows + 1] = row
	end
	return table.concat(rows, "/")
		.. " "
		.. state.turn
		.. " "
		.. (state.castling ~= "" and state.castling or "-")
		.. " "
		.. (state.ep ~= "" and state.ep or "-")
		.. " "
		.. tostring(state.half)
		.. " "
		.. tostring(state.full)
end

function Engine.isAttacked(board, sq, byColor)
	local f, r = sqFile(sq), sqRank(sq)
	if byColor == "w" then
		for _, df in ipairs({ -1, 1 }) do
			local pf, pr = f + df, r - 1
			if onBoard(pf, pr) and board[idx(pf, pr)] == "P" then
				return true
			end
		end
	else
		for _, df in ipairs({ -1, 1 }) do
			local pf, pr = f + df, r + 1
			if onBoard(pf, pr) and board[idx(pf, pr)] == "p" then
				return true
			end
		end
	end
	for _, o in ipairs(KNIGHT_OFFSETS) do
		local nf, nr = f + o[1], r + o[2]
		if onBoard(nf, nr) then
			local p = board[idx(nf, nr)]
			if p ~= "" and colorOf(p) == byColor and string.upper(p) == "N" then
				return true
			end
		end
	end
	for _, o in ipairs(KING_OFFSETS) do
		local kf, kr = f + o[1], r + o[2]
		if onBoard(kf, kr) then
			local p = board[idx(kf, kr)]
			if p ~= "" and colorOf(p) == byColor and string.upper(p) == "K" then
				return true
			end
		end
	end
	for _, d in ipairs(BISHOP_DIRS) do
		local df, dr = f + d[1], r + d[2]
		while onBoard(df, dr) do
			local p = board[idx(df, dr)]
			if p ~= "" then
				if colorOf(p) == byColor then
					local t = string.upper(p)
					if t == "B" or t == "Q" then
						return true
					end
				end
				break
			end
			df, dr = df + d[1], dr + d[2]
		end
	end
	for _, d in ipairs(ROOK_DIRS) do
		local df, dr = f + d[1], r + d[2]
		while onBoard(df, dr) do
			local p = board[idx(df, dr)]
			if p ~= "" then
				if colorOf(p) == byColor then
					local t = string.upper(p)
					if t == "R" or t == "Q" then
						return true
					end
				end
				break
			end
			df, dr = df + d[1], dr + d[2]
		end
	end
	return false
end

function Engine.inCheck(state)
	local myColor = state.turn
	local kingSq
	for i = 1, 64 do
		local p = state.board[i]
		if p ~= "" and string.upper(p) == "K" and colorOf(p) == myColor then
			kingSq = i
			break
		end
	end
	if not kingSq then
		return false
	end
	return Engine.isAttacked(state.board, kingSq, myColor == "w" and "b" or "w")
end

function Engine.isDefended(state, sq, byColor)
	local p = state.board[sq]
	state.board[sq] = ""
	local res = Engine.isAttacked(state.board, sq, byColor)
	state.board[sq] = p
	return res
end

function Engine.generateMoves(state, capturesOnly)
	local board = state.board
	local turn = state.turn
	local enemy = turn == "w" and "b" or "w"
	local moves = {}
	local function add(from, to, promo, flag)
		moves[#moves + 1] = { from = from, to = to, promo = promo or "", flag = flag or "" }
	end
	for sq = 1, 64 do
		local p = board[sq]
		if p ~= "" and colorOf(p) == turn then
			local t = string.upper(p)
			local f, r = sqFile(sq), sqRank(sq)
			if t == "P" then
				local dir = turn == "w" and 1 or -1
				local startRank = turn == "w" and 1 or 6
				local promoRank = turn == "w" and 7 or 0
				local r1 = r + dir
				if not capturesOnly and onBoard(f, r1) and board[idx(f, r1)] == "" then
					if r1 == promoRank then
						add(sq, idx(f, r1), "q", "promo")
						add(sq, idx(f, r1), "r", "promo")
						add(sq, idx(f, r1), "b", "promo")
						add(sq, idx(f, r1), "n", "promo")
					else
						add(sq, idx(f, r1))
						local r2 = r + 2 * dir
						if r == startRank and board[idx(f, r2)] == "" then
							add(sq, idx(f, r2), "", "double")
						end
					end
				end
				for _, df in ipairs({ -1, 1 }) do
					local cf, cr = f + df, r + dir
					if onBoard(cf, cr) then
						local target = board[idx(cf, cr)]
						if target ~= "" and colorOf(target) == enemy then
							if cr == promoRank then
								add(sq, idx(cf, cr), "q", "promo")
								add(sq, idx(cf, cr), "r", "promo")
								add(sq, idx(cf, cr), "b", "promo")
								add(sq, idx(cf, cr), "n", "promo")
							else
								add(sq, idx(cf, cr), "", "capture")
							end
						end
						local ep = state.ep
						if ep and ep ~= "" and ep ~= "-" then
							local ef = algSq(ep)
							if ef == idx(cf, cr) then
								add(sq, idx(cf, cr), "", "enpassant")
							end
						end
					end
				end
			elseif t == "N" then
				for _, o in ipairs(KNIGHT_OFFSETS) do
					local nf, nr = f + o[1], r + o[2]
					if onBoard(nf, nr) then
						local target = board[idx(nf, nr)]
						if target == "" then
							if not capturesOnly then
								add(sq, idx(nf, nr))
							end
						elseif colorOf(target) == enemy then
							add(sq, idx(nf, nr), "", "capture")
						end
					end
				end
			elseif t == "K" then
				for _, o in ipairs(KING_OFFSETS) do
					local nf, nr = f + o[1], r + o[2]
					if onBoard(nf, nr) then
						local target = board[idx(nf, nr)]
						if target == "" then
							if not capturesOnly then
								add(sq, idx(nf, nr))
							end
						elseif colorOf(target) == enemy then
							add(sq, idx(nf, nr), "", "capture")
						end
					end
				end
				if not capturesOnly then
					local homeRank = turn == "w" and 0 or 7
					if r == homeRank and f == 4 then
						local kSide = turn == "w" and "K" or "k"
						local qSide = turn == "w" and "Q" or "q"
						local canK = string.find(state.castling, kSide, 1, true) ~= nil
						local canQ = string.find(state.castling, qSide, 1, true) ~= nil
						if canK
							and board[idx(5, homeRank)] == ""
							and board[idx(6, homeRank)] == ""
							and not Engine.isAttacked(board, idx(4, homeRank), enemy)
							and not Engine.isAttacked(board, idx(5, homeRank), enemy)
							and not Engine.isAttacked(board, idx(6, homeRank), enemy) then
							add(sq, idx(6, homeRank), "", "castleK")
						end
						if canQ
							and board[idx(3, homeRank)] == ""
							and board[idx(2, homeRank)] == ""
							and board[idx(1, homeRank)] == ""
							and not Engine.isAttacked(board, idx(4, homeRank), enemy)
							and not Engine.isAttacked(board, idx(3, homeRank), enemy)
							and not Engine.isAttacked(board, idx(2, homeRank), enemy) then
							add(sq, idx(2, homeRank), "", "castleQ")
						end
					end
				end
			else
				local dirs
				if t == "B" then
					dirs = BISHOP_DIRS
				elseif t == "R" then
					dirs = ROOK_DIRS
				else
					dirs = {}
					for _, d in ipairs(BISHOP_DIRS) do
						dirs[#dirs + 1] = d
					end
					for _, d in ipairs(ROOK_DIRS) do
						dirs[#dirs + 1] = d
					end
				end
				for _, d in ipairs(dirs) do
					local df, dr = f + d[1], r + d[2]
					while onBoard(df, dr) do
						local target = board[idx(df, dr)]
						if target == "" then
							if not capturesOnly then
								add(sq, idx(df, dr))
							end
						else
							if colorOf(target) == enemy then
								add(sq, idx(df, dr), "", "capture")
							end
							break
						end
						df, dr = df + d[1], dr + d[2]
					end
				end
			end
		end
	end
	local legal = {}
	for _, m in ipairs(moves) do
		local ns = Engine.makeMove(state, m)
		local myColor = state.turn
		local kingSq
		for i = 1, 64 do
			local p = ns.board[i]
			if p ~= "" and string.upper(p) == "K" and colorOf(p) == myColor then
				kingSq = i
				break
			end
		end
		if kingSq and not Engine.isAttacked(ns.board, kingSq, myColor == "w" and "b" or "w") then
			legal[#legal + 1] = m
		end
	end
	return legal
end

function Engine.makeMove(state, m)
	local board = table.create and table.create(64) or {}
	for i = 1, 64 do
		board[i] = state.board[i]
	end
	local turn = state.turn == "w" and "b" or "w"
	local castling = state.castling
	local ep = ""
	local p = board[m.from]
	local t = string.upper(p)
	board[m.from] = ""
	if m.flag == "enpassant" then
		local capSq = m.to - (state.turn == "w" and 8 or -8)
		board[capSq] = ""
		board[m.to] = p
	elseif m.flag == "castleK" then
		local rank = sqRank(m.from)
		board[m.to] = p
		board[idx(5, rank)] = board[idx(7, rank)]
		board[idx(7, rank)] = ""
	elseif m.flag == "castleQ" then
		local rank = sqRank(m.from)
		board[m.to] = p
		board[idx(3, rank)] = board[idx(0, rank)]
		board[idx(0, rank)] = ""
	elseif m.promo ~= "" then
		board[m.to] = state.turn == "w" and string.upper(m.promo) or string.lower(m.promo)
	else
		board[m.to] = p
	end
	if t == "K" then
		castling = string.gsub(castling, state.turn == "w" and "K" or "k", "")
		castling = string.gsub(castling, state.turn == "w" and "Q" or "q", "")
	end
	local function stripCastle(sq)
		if sq == idx(0, 0) then
			castling = string.gsub(castling, "Q", "")
		elseif sq == idx(7, 0) then
			castling = string.gsub(castling, "K", "")
		elseif sq == idx(0, 7) then
			castling = string.gsub(castling, "q", "")
		elseif sq == idx(7, 7) then
			castling = string.gsub(castling, "k", "")
		end
	end
	stripCastle(m.from)
	stripCastle(m.to)
	if m.flag == "double" then
		ep = sqAlg((m.from + m.to) / 2)
	end
	local half = state.half
	if t == "P" or m.flag == "capture" or m.flag == "enpassant" then
		half = 0
	else
		half = half + 1
	end
	local full = state.full + (state.turn == "b" and 1 or 0)
	return { board = board, turn = turn, castling = castling, ep = ep, half = half, full = full }
end

function Engine.evaluate(state)
	local board = state.board
	local totalMat = 0
	for i = 1, 64 do
		local p = board[i]
		if p ~= "" and string.upper(p) ~= "K" then
			totalMat = totalMat + PIECE_VALUES[string.upper(p)]
		end
	end
	local kingTable = totalMat <= 1400 and PST.KE or PST.K
	local score = 0
	for sq = 1, 64 do
		local p = board[sq]
		if p ~= "" then
			local t = string.upper(p)
			local c = colorOf(p)
			local pi = (c == "w" and (7 - sqRank(sq)) or sqRank(sq)) * 8 + sqFile(sq) + 1
			local table_ = t == "K" and kingTable or PST[t]
			local v = PIECE_VALUES[t] + (table_ and table_[pi] or 0)
			if c == "w" then
				score = score + v
			else
				score = score - v
			end
		end
	end
	return state.turn == "w" and score or -score
end

local function moveScore(state, m)
	local s = 0
	local victim = state.board[m.to]
	if victim ~= "" then
		s = s + 10 * PIECE_VALUES[string.upper(victim)] - PIECE_VALUES[string.upper(state.board[m.from])]
	end
	if m.flag == "enpassant" then
		s = s + 10 * PIECE_VALUES.P - PIECE_VALUES.P
	end
	if m.promo ~= "" then
		s = s + PIECE_VALUES[string.upper(m.promo)]
	end
	return s
end

function Engine.orderMoves(state, moves)
	table.sort(moves, function(a, b)
		return moveScore(state, a) > moveScore(state, b)
	end)
end

function Engine.quiescence(state, alpha, beta, ply)
	nodes = nodes + 1
	if nodes % YIELD_EVERY == 0 then
		if clock() > deadline then
			return Engine.evaluate(state)
		end
		yield()
	end
	if ply > 40 then
		return Engine.evaluate(state)
	end
	local stand = Engine.evaluate(state)
	if stand >= beta then
		return beta
	end
	if stand > alpha then
		alpha = stand
	end
	local moves = Engine.generateMoves(state, true)
	Engine.orderMoves(state, moves)
	for _, m in ipairs(moves) do
		local ns = Engine.makeMove(state, m)
		local score = -Engine.quiescence(ns, -beta, -alpha, ply + 1)
		if score >= beta then
			return beta
		end
		if score > alpha then
			alpha = score
		end
	end
	return alpha
end

function Engine.search(state, depth, alpha, beta, ply)
	nodes = nodes + 1
	if nodes % YIELD_EVERY == 0 then
		if clock() > deadline then
			return Engine.evaluate(state)
		end
		yield()
	end
	if ply > 48 then
		return Engine.evaluate(state)
	end
	if depth <= 0 then
		return Engine.quiescence(state, alpha, beta, ply)
	end
	local moves = Engine.generateMoves(state)
	if #moves == 0 then
		if Engine.inCheck(state) then
			return -MATE + ply
		end
		return 0
	end
	Engine.orderMoves(state, moves)
	local best = -math.huge
	for _, m in ipairs(moves) do
		local ns = Engine.makeMove(state, m)
		local score = -Engine.search(ns, depth - 1, -beta, -alpha, ply + 1)
		if score > best then
			best = score
		end
		if score > alpha then
			alpha = score
		end
		if alpha >= beta then
			break
		end
	end
	return best
end

function Engine.analyze(fen, depth, timeLimit, multiPV)
	depth = depth or 4
	timeLimit = timeLimit or 1.5
	multiPV = multiPV or 1
	local state = Engine.parseFEN(fen)
	local start = clock()
	deadline = start + timeLimit
	nodes = 0
	local results = {}
	for d = 1, depth do
		local moves = Engine.generateMoves(state)
		if #moves == 0 then
			break
		end
		Engine.orderMoves(state, moves)
		local scored = {}
		for _, m in ipairs(moves) do
			local ns = Engine.makeMove(state, m)
			local score = -Engine.search(ns, d - 1, -math.huge, math.huge, 1)
			scored[#scored + 1] = { move = m, score = score }
			if clock() - start > timeLimit then
				break
			end
		end
		table.sort(scored, function(a, b)
			return a.score > b.score
		end)
		results = scored
		if clock() - start > timeLimit then
			break
		end
	end
	for _, r in ipairs(results) do
		r.uci = Engine.moveToUCI(r.move)
		r.san = Engine.moveToSAN(state, r.move)
	end
	return results
end

function Engine.moveToUCI(m)
	local s = sqAlg(m.from) .. sqAlg(m.to)
	if m.promo ~= "" then
		s = s .. m.promo
	end
	return s
end

function Engine.uciToMove(state, uci)
	if type(uci) ~= "string" or #uci < 4 then
		return nil
	end
	local from = algSq(string.sub(uci, 1, 2))
	local to = algSq(string.sub(uci, 3, 4))
	local promo = string.sub(uci, 5, 5)
	if not from or not to then
		return nil
	end
	for _, m in ipairs(Engine.generateMoves(state)) do
		if m.from == from and m.to == to then
			if promo == "" or string.lower(m.promo) == string.lower(promo) then
				return m
			end
		end
	end
	return nil
end

function Engine.moveToSAN(state, m)
	local p = state.board[m.from]
	local t = string.upper(p)
	local capture = state.board[m.to] ~= "" or m.flag == "enpassant"
	local san = ""
	if m.flag == "castleK" then
		san = "O-O"
	elseif m.flag == "castleQ" then
		san = "O-O-O"
	elseif t == "P" then
		if capture then
			san = string.sub(FILES, sqFile(m.from) + 1, sqFile(m.from) + 1) .. "x"
		end
		san = san .. sqAlg(m.to)
		if m.promo ~= "" then
			san = san .. "=" .. string.upper(m.promo)
		end
	else
		san = t
		local others = {}
		for _, om in ipairs(Engine.generateMoves(state)) do
			if om.to == m.to and om.from ~= m.from and string.upper(state.board[om.from]) == t then
				others[#others + 1] = om
			end
		end
		if #others > 0 then
			local sameFile, sameRank = false, false
			for _, om in ipairs(others) do
				if sqFile(om.from) == sqFile(m.from) then
					sameFile = true
				end
				if sqRank(om.from) == sqRank(m.from) then
					sameRank = true
				end
			end
			if not sameFile then
				san = san .. string.sub(FILES, sqFile(m.from) + 1, sqFile(m.from) + 1)
			elseif not sameRank then
				san = san .. tostring(sqRank(m.from) + 1)
			else
				san = san .. sqAlg(m.from)
			end
		end
		if capture then
			san = san .. "x"
		end
		san = san .. sqAlg(m.to)
	end
	local ns = Engine.makeMove(state, m)
	if Engine.inCheck(ns) then
		san = san .. (#Engine.generateMoves(ns) == 0 and "#" or "+")
	end
	return san
end

function Engine.threats(state)
	local out = {}
	local enemy = state.turn == "w" and "b" or "w"
	for sq = 1, 64 do
		local p = state.board[sq]
		if p ~= "" and colorOf(p) == state.turn then
			if Engine.isAttacked(state.board, sq, enemy) and not Engine.isDefended(state, sq, state.turn) then
				out[#out + 1] = sq
			end
		end
	end
	return out
end

function Engine.formatScore(score)
	if math.abs(score) >= MATE - 2000 then
		local mateIn = math.ceil((MATE - math.abs(score)) / 2)
		if score > 0 then
			return "M" .. tostring(mateIn)
		end
		return "-M" .. tostring(mateIn)
	end
	return string.format("%+.2f", score / 100)
end
-- ENGINE_END

-- Services.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")

local localPlayer = Players.LocalPlayer

-- Compatibility shims.
table.unpack = table.unpack or unpack
local loadstring = loadstring or load
local typeOf = typeof or type

-- Guarantee a UI container that actually renders: some executors hand back a
-- detached folder from gethui, which leaves the GUI invisible.
local function rendersUnderCoreGui(inst)
	local p = inst
	while p do
		if p == CoreGui then
			return true
		end
		p = p.Parent
	end
	return false
end

local realGethui = gethui
if typeOf(realGethui) == "function" and getgenv then
	getgenv().gethui = function()
		local ok, h = pcall(realGethui)
		if ok and h and rendersUnderCoreGui(h) then
			return h
		end
		return CoreGui
	end
end

local function uiParent()
	local ok, h = pcall(function()
		return gethui()
	end)
	if ok and h and rendersUnderCoreGui(h) then
		return h
	end
	return CoreGui
end

local function guiCount()
	local n = 0
	for _, c in ipairs(CoreGui:GetChildren()) do
		if c:IsA("ScreenGui") then
			n = n + 1
		end
	end
	local ok, h = pcall(function()
		return gethui()
	end)
	if ok and h and h ~= CoreGui then
		for _, c in ipairs(h:GetChildren()) do
			if c:IsA("ScreenGui") then
				n = n + 1
			end
		end
	end
	return n
end

-- Some executors leave Rayfield's window created but fully transparent / hidden.
local function forceRayfieldVisible()
	local containers = { CoreGui }
	local ok, h = pcall(function()
		return gethui()
	end)
	if ok and h and h ~= CoreGui then
		containers[#containers + 1] = h
	end
	for _, c in ipairs(containers) do
		local kids = c:GetChildren()
		for _, child in ipairs(kids) do
			if child:IsA("ScreenGui") then
				local main = child:FindFirstChild("Main")
				if main and main:FindFirstChild("Topbar") then
					pcall(function()
						child.Enabled = true
						main.Visible = true
						main.BackgroundTransparency = 0
						local topbar = main:FindFirstChild("Topbar")
						if topbar then
							topbar.Visible = true
							topbar.BackgroundTransparency = 0
							local title = topbar:FindFirstChild("Title")
							if title then
								title.TextTransparency = 0
							end
						end
						local elements = main:FindFirstChild("Elements")
						if elements then
							elements.Visible = true
						end
						local tablist = main:FindFirstChild("TabList")
						if tablist then
							tablist.Visible = true
						end
						local loading = main:FindFirstChild("LoadingFrame")
						if loading then
							loading.Visible = false
						end
					end)
					return true
				end
			end
		end
	end
	return false
end

-- Cheap on-screen status line so a silent boot is impossible.
local statusLabel
local statusGui
local function setStatus(text)
	pcall(function()
		if not statusGui then
			statusGui = Instance.new("ScreenGui")
			statusGui.Name = "ChessBloxStatus"
			statusGui.ResetOnSpawn = false
			statusGui.Parent = uiParent()
			local frame = Instance.new("Frame")
			frame.Position = UDim2.new(0, 12, 0, 12)
			frame.Size = UDim2.new(0, 300, 0, 34)
			frame.BackgroundColor3 = Color3.fromRGB(20, 20, 26)
			frame.BorderSizePixel = 0
			frame.Parent = statusGui
			statusLabel = Instance.new("TextLabel")
			statusLabel.Position = UDim2.new(0, 8, 0, 4)
			statusLabel.Size = UDim2.new(1, -16, 1, -8)
			statusLabel.BackgroundTransparency = 1
			statusLabel.TextColor3 = Color3.fromRGB(140, 240, 170)
			statusLabel.Font = Enum.Font.GothamBold
			statusLabel.TextSize = 13
			statusLabel.TextXAlignment = Enum.TextXAlignment.Left
			statusLabel.TextYAlignment = Enum.TextYAlignment.Top
			statusLabel.TextWrapped = true
			statusLabel.Text = ""
			statusLabel.Parent = frame
		end
		statusLabel.Text = tostring(text)
	end)
end

local function showError(msg)
	pcall(function()
		local gui = Instance.new("ScreenGui")
		gui.Name = "ChessBloxError"
		gui.ResetOnSpawn = false
		gui.Parent = uiParent()
		local frame = Instance.new("Frame")
		frame.AnchorPoint = Vector2.new(0.5, 0.5)
		frame.Position = UDim2.new(0.5, 0, 0.5, 0)
		frame.Size = UDim2.new(0, 470, 0, 150)
		frame.BackgroundColor3 = Color3.fromRGB(28, 28, 34)
		frame.BorderSizePixel = 0
		frame.Parent = gui
		local label = Instance.new("TextLabel")
		label.Position = UDim2.new(0, 12, 0, 12)
		label.Size = UDim2.new(1, -24, 1, -24)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(255, 130, 130)
		label.Font = Enum.Font.Gotham
		label.TextSize = 13
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextYAlignment = Enum.TextYAlignment.Top
		label.TextWrapped = true
		label.Text = "ChessBlox error:\n" .. tostring(msg)
		label.Parent = frame
	end)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = "ChessBlox",
			Text = tostring(msg),
			Duration = 8,
		})
	end)
end

-- Custom request function.
local requestFn = request or http_request or (syn and syn.request) or function(options)
	error("no request available")
end

-- Utilities.
local function collectDescendants(root, maxDepth)
	local out = {}
	local function rec(inst, d)
		if d > maxDepth then
			return
		end
		for _, c in ipairs(inst:GetChildren()) do
			out[#out + 1] = c
			rec(c, d + 1)
		end
	end
	rec(root, 0)
	return out
end

local function optionValue(v)
	if type(v) == "table" then
		return v[1]
	end
	return v
end

-- Online engine providers (highest Stockfish first).
local Online = {}
Online.lastSource = "-"

local function lichessEval(fen, multiPv)
	local ok, res = pcall(function()
		return requestFn({
			Url = "https://lichess.org/api/cloud-eval?fen="
				.. HttpService:UrlEncode(fen)
				.. "&multiPv="
				.. tostring(multiPv or 3)
				.. "&variants=standard",
			Method = "GET",
		})
	end)
	if not ok or not res then
		return nil
	end
	local body = res.Body or res.body
	if type(body) ~= "string" or body == "" then
		return nil
	end
	local ok2, data = pcall(function()
		return HttpService:JSONDecode(body)
	end)
	if not ok2 or type(data) ~= "table" then
		return nil
	end
	if data.error or type(data.pvs) ~= "table" or #data.pvs == 0 then
		return nil
	end
	return data
end

local function stockfishOnline(fen, depth)
	local ok, res = pcall(function()
		return requestFn({
			Url = "https://stockfish.online/api/s/v2.php?fen="
				.. HttpService:UrlEncode(fen)
				.. "&depth="
				.. tostring(depth or 15),
			Method = "GET",
		})
	end)
	if not ok or not res then
		return nil
	end
	local body = res.Body or res.body
	if type(body) ~= "string" or body == "" then
		return nil
	end
	local ok2, data = pcall(function()
		return HttpService:JSONDecode(body)
	end)
	if not ok2 or type(data) ~= "table" then
		return nil
	end
	if data.success == false or type(data.bestmove) ~= "string" then
		return nil
	end
	local uci = data.bestmove:match("[a-h][1-8][a-h][1-8][qrbnQRBN]?")
	if not uci then
		return nil
	end
	return { uci = uci, evaluation = data.evaluation, depth = depth or 15 }
end

-- Lichess scores are White-relative; convert to side-to-move.
function Online.analyze(fen, multiPv, depth, provider)
	local state = Engine.parseFEN(fen)
	local turn = state.turn
	multiPv = multiPv or 3
	if provider == "auto" or provider == "lichess" then
		local data = lichessEval(fen, multiPv)
		if data then
			local results = {}
			for i, pv in ipairs(data.pvs) do
				if i > multiPv then
					break
				end
				local moves = split(pv.moves or "", " ")
				local move = moves[1] and Engine.uciToMove(state, moves[1])
				if move then
					local score = 0
					if pv.mate ~= nil and pv.mate ~= false then
						local m = tonumber(pv.mate) or 0
						local whiteScore = (m > 0) and (MATE - m) or -(MATE + m)
						score = (turn == "w") and whiteScore or -whiteScore
					else
						local cp = tonumber(pv.cp) or 0
						score = (turn == "w") and cp or -cp
					end
					results[#results + 1] = {
						move = move,
						uci = Engine.moveToUCI(move),
						san = Engine.moveToSAN(state, move),
						score = score,
					}
				end
			end
			if #results > 0 then
				return results, "Lichess SF depth " .. tostring(data.depth or "?")
			end
		end
	end
	if provider == "auto" or provider == "stockfish" then
		local sf = stockfishOnline(fen, depth)
		if sf then
			local move = Engine.uciToMove(state, sf.uci)
			if move then
				return {
					{
						move = move,
						uci = sf.uci,
						san = Engine.moveToSAN(state, move),
						score = 0,
					},
				}, "Stockfish.online depth " .. tostring(sf.depth)
			end
		end
	end
	return nil, nil
end

-- Game adapter: discovers ChessBlox modules/remotes dynamically.
local Game = {}

function Game.init()
	Game.chessShared = ReplicatedStorage:FindFirstChild("ChessShared")
	Game.chessClient = ReplicatedStorage:FindFirstChild("ChessClient")
	Game.engineModule = nil
	if Game.chessShared then
		Game.engineModule = Game.chessShared:FindFirstChild("ChessEngine")
	end
	Game.clientModule = nil
	if Game.chessClient then
		Game.clientModule = Game.chessClient:FindFirstChild("App") or Game.chessClient:FindFirstChild("Client")
	end
	Game.allRemotes = {}
	for _, d in ipairs(collectDescendants(ReplicatedStorage, 4)) do
		if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") then
			Game.allRemotes[#Game.allRemotes + 1] = d
		end
	end
	Game.fenMethod = nil
	Game.moveMethod = nil
	Game.sideCache = nil
	Game.sideCacheTime = 0
end

local function readFENFromValue(v)
	if typeOf(v) == "Instance" and v:IsA("StringValue") then
		if type(v.Value) == "string" and v.Value:find("/") then
			return v.Value
		end
	end
	return nil
end

function Game.buildFenMethods()
	Game.fenMethods = {}
	-- Game engine module.
	Game.fenMethods[#Game.fenMethods + 1] = function()
		if not Game.engineModule then
			return nil
		end
		local oldId = getthreadidentity and getthreadidentity() or nil
		if setthreadidentity then
			pcall(setthreadidentity, 2)
		end
		local ok, mod = pcall(require, Game.engineModule)
		if setthreadidentity and oldId then
			pcall(setthreadidentity, oldId)
		end
		if not ok or type(mod) ~= "table" then
			return nil
		end
		for _, fname in ipairs({ "getFEN", "toFEN", "getBoardFEN", "boardToFEN", "fen" }) do
			if type(mod[fname]) == "function" then
				local ok2, fen = pcall(mod[fname], mod)
				if ok2 and type(fen) == "string" and fen:find("/") then
					return fen
				end
			end
		end
		return nil
	end
	-- Remote functions.
	for _, r in ipairs(Game.allRemotes) do
		if r:IsA("RemoteFunction") then
			local n = string.lower(r.Name)
			if n:find("fen") or n:find("state") or n:find("board") or n:find("position") then
				Game.fenMethods[#Game.fenMethods + 1] = function()
					local ok, res = pcall(function()
						return r:InvokeServer()
					end)
					if not ok then
						return nil
					end
					if type(res) == "string" and res:find("/") then
						return res
					end
					if type(res) == "table" then
						local fen = res.FEN or res.fen or res.Board or res.board or res.Position
						if type(fen) == "string" and fen:find("/") then
							return fen
						end
					end
					return nil
				end
			end
		end
	end
	-- Values / attributes.
	Game.fenMethods[#Game.fenMethods + 1] = function()
		local parents = { ReplicatedStorage, localPlayer }
		local gui = localPlayer:FindFirstChild("PlayerGui")
		if gui then
			parents[#parents + 1] = gui
		end
		for _, parent in ipairs(parents) do
			for _, d in ipairs(collectDescendants(parent, 3)) do
				local fen = readFENFromValue(d)
				if fen then
					return fen
				end
				local ok, attr = pcall(function()
					return d:GetAttribute("FEN") or d:GetAttribute("fen") or d:GetAttribute("Board")
				end)
				if ok and type(attr) == "string" and attr:find("/") then
					return attr
				end
			end
		end
		return nil
	end
end

function Game.getFEN()
	if Game.overrideFEN then
		return Game.overrideFEN
	end
	if Game.fenMethod then
		local fen = Game.fenMethod()
		if fen then
			return fen
		end
		Game.fenMethod = nil
	end
	for _, m in ipairs(Game.fenMethods or {}) do
		local fen = m()
		if fen then
			Game.fenMethod = m
			return fen
		end
	end
	return nil
end

function Game.detectPlayerSide()
	if Game.sideCache and clock() - Game.sideCacheTime < 2 then
		return Game.sideCache
	end
	Game.sideCache = Game._detectPlayerSide()
	Game.sideCacheTime = clock()
	return Game.sideCache
end

function Game._detectPlayerSide()
	for _, r in ipairs(Game.allRemotes) do
		if r:IsA("RemoteFunction") then
			local n = string.lower(r.Name)
			if n:find("state") or n:find("game") or n:find("table") or n:find("active") or n:find("session") then
				local ok, res = pcall(function()
					return r:InvokeServer()
				end)
				if ok and type(res) == "table" then
					local function nameOf(v)
						if typeOf(v) == "Instance" then
							return v.Value
						end
						return v
					end
					local white = nameOf(res.WhitePlayer or res.white or res.White)
					local black = nameOf(res.BlackPlayer or res.black or res.Black)
					if white == localPlayer.Name then
						return "w"
					end
					if black == localPlayer.Name then
						return "b"
					end
				end
			end
		end
	end
	return nil
end

function Game.buildMoveMethods()
	Game.moveMethods = {}
	local function add(fn)
		Game.moveMethods[#Game.moveMethods + 1] = fn
	end
	for _, r in ipairs(Game.allRemotes) do
		local n = string.lower(r.Name)
		if n:find("move") or n:find("submit") or n:find("action") or n:find("send") then
			local formats = {
				function(move, uci) return uci end,
				function(move) return { from = move.from, to = move.to, promo = move.promo or "" } end,
				function(move) return { move.from, move.to, move.promo or "" } end,
				function(move) return tostring(move.from) .. tostring(move.to) end,
			}
			for _, fmt in ipairs(formats) do
				if r:IsA("RemoteEvent") then
					add(function(move, uci)
						return pcall(function()
							r:FireServer(fmt(move, uci))
						end)
					end)
				else
					add(function(move, uci)
						return pcall(function()
							return r:InvokeServer(fmt(move, uci))
						end)
					end)
				end
			end
		end
	end
	-- Client module functions.
	for _, fname in ipairs({ "playMove", "onBoardMove", "submitMove", "makeMove", "sendMove" }) do
		add(function(move, uci)
			if not Game.clientModule then
				return false
			end
			local oldId = getthreadidentity and getthreadidentity() or nil
			if setthreadidentity then
				pcall(setthreadidentity, 2)
			end
			local ok, mod = pcall(require, Game.clientModule)
			if setthreadidentity and oldId then
				pcall(setthreadidentity, oldId)
			end
			if not ok or type(mod) ~= "table" then
				return false
			end
			if type(mod[fname]) ~= "function" then
				return false
			end
			return pcall(function()
				mod[fname](mod, move, uci)
			end)
		end)
	end
end

function Game.positionChanged(fenBefore)
	for _ = 1, 5 do
		task.wait(0.12)
		local now = Game.getFEN()
		if now and now ~= fenBefore then
			return true
		end
	end
	return false
end

function Game.submitMove(move, uci)
	if Game.overrideFEN then
		return false
	end
	local fenBefore = Game.getFEN()
	if not fenBefore then
		for _, m in ipairs(Game.moveMethods or {}) do
			if m(move, uci) then
				return true
			end
		end
		return false
	end
	local tried = 0
	for _, m in ipairs(Game.moveMethods or {}) do
		if tried >= 3 then
			break
		end
		if m(move, uci) then
			tried = tried + 1
			if Game.positionChanged(fenBefore) then
				return true
			end
		end
	end
	return false
end

function Game.callRemote(names, args)
	for _, r in ipairs(Game.allRemotes or {}) do
		local n = string.lower(r.Name)
		for _, want in ipairs(names) do
			if n:find(want) then
				if r:IsA("RemoteEvent") then
					pcall(function()
						r:FireServer(table.unpack(args or {}))
					end)
					return true
				else
					pcall(function()
						return r:InvokeServer(table.unpack(args or {}))
					end)
					return true
				end
			end
		end
	end
	return false
end

function Game.findBoardFrame()
	local gui = localPlayer:FindFirstChild("PlayerGui")
	if not gui then
		return nil
	end
	for _, d in ipairs(collectDescendants(gui, 6)) do
		if d:IsA("Frame") or d:IsA("ImageLabel") then
			local n = string.lower(d.Name)
			if n:find("board") or n:find("chessboard") or n:find("square") then
				local ok, pos, size = pcall(function()
					return d.AbsolutePosition, d.AbsoluteSize
				end)
				if ok and size.X > 120 and size.Y > 120 then
					return d, pos, size
				end
			end
		end
	end
	return nil
end

-- Settings.
local settings = {
	engine = "auto",
	onlineDepth = 15,
	depth = 4,
	thinkTime = 1.5,
	multiPV = 3,
	mySide = "auto",
	autoPlay = false,
	minDelay = 0.6,
	maxDelay = 2.0,
	blunder = 0,
	promotion = "q",
	autoRematch = true,
	autoAccept = true,
	autoResign = false,
	offerDraw = false,
	antiAfk = true,
	arrowStyle = "arrow",
	showArrow = true,
	showThreat = true,
	showEval = true,
	boardOrigin = nil,
	boardSize = nil,
	boardFlip = false,
}

local CONFIG_DIR = "ChessBlox"
local CONFIG_FILE = CONFIG_DIR .. "/Config.json"

local function saveConfig()
	pcall(makefolder, CONFIG_DIR)
	local ok = pcall(function()
		writefile(CONFIG_FILE, HttpService:JSONEncode(settings))
	end)
	return ok
end

local function loadConfig()
	local ok, raw = pcall(function()
		return readfile(CONFIG_FILE)
	end)
	if not ok or type(raw) ~= "string" then
		return false
	end
	local ok2, data = pcall(function()
		return HttpService:JSONDecode(raw)
	end)
	if not ok2 or type(data) ~= "table" then
		return false
	end
	for k, v in pairs(data) do
		settings[k] = v
	end
	return true
end

local DEFAULTS = {
	engine = "auto",
	onlineDepth = 15,
	depth = 4,
	thinkTime = 1.5,
	multiPV = 3,
	mySide = "auto",
	autoPlay = false,
	minDelay = 0.6,
	maxDelay = 2.0,
	blunder = 0,
	promotion = "q",
	autoRematch = true,
	autoAccept = true,
	autoResign = false,
	offerDraw = false,
	antiAfk = true,
	arrowStyle = "arrow",
	showArrow = true,
	showThreat = true,
	showEval = true,
	boardOrigin = nil,
	boardSize = nil,
	boardFlip = false,
}

local function resetSettings()
	for k, v in pairs(DEFAULTS) do
		settings[k] = v
	end
end

-- Analysis entry point: highest engine first.
local onlineCache = {}
local onlineCacheTTL = 30

local function cacheKey(fen, multiPv, provider, depth)
	return tostring(provider) .. "|" .. tostring(multiPv) .. "|" .. tostring(depth) .. "|" .. fen
end

local function analyzePosition(fen, depth, timeLimit, multiPv)
	multiPv = multiPv or 3
	local provider = settings.engine or "auto"
	if provider == "auto" or provider == "lichess" or provider == "stockfish" then
		local key = cacheKey(fen, multiPv, provider, settings.onlineDepth or 15)
		local hit = onlineCache[key]
		if hit and clock() - hit.time < onlineCacheTTL then
			Online.lastSource = hit.source
			return hit.results
		end
		local ok, results, source = pcall(Online.analyze, fen, multiPv, settings.onlineDepth or 15, provider)
		if ok and results and #results > 0 then
			Online.lastSource = source or "Online"
			onlineCache[key] = { time = clock(), results = results, source = Online.lastSource }
			return results
		end
	end
	Online.lastSource = "Local depth " .. tostring(depth)
	return Engine.analyze(fen, depth, timeLimit, multiPv)
end

-- Rayfield loader.
local function coreNotify(title, text)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", {
			Title = title,
			Text = text,
			Duration = 6,
		})
	end)
end

-- Fetch with a hard wall-clock cap so a hung request can never freeze the script.
local function fetchBody(url, cap)
	local result = nil
	local done = false
	task.spawn(function()
		local ok, res = pcall(function()
			return requestFn({ Url = url, Method = "GET" })
		end)
		if ok and res then
			local body = res.Body or res.body
			if type(body) == "string" and #body > 0 then
				result = body
			end
		end
		if not result then
			local ok2, body2 = pcall(function()
				return game:HttpGet(url)
			end)
			if ok2 and type(body2) == "string" and #body2 > 0 then
				result = body2
			end
		end
		done = true
	end)
	local t0 = clock()
	while not done and clock() - t0 < (cap or 8) do
		task.wait(0.1)
	end
	return result
end

local function loadRayfield()
	local body = fetchBody("https://sirius.menu/rayfield", 8)
	if not body then
		return nil, "fetch failed"
	end
	local fn, err = loadstring(body)
	if not fn then
		return nil, "compile failed: " .. tostring(err)
	end
	local ok2, lib = pcall(fn)
	if not ok2 then
		return nil, "init failed: " .. tostring(lib)
	end
	if type(lib) ~= "table" then
		return nil, "no library"
	end
	return lib, nil
end

-- CreateWindow runs task.wait() while it tweens in, so it must live on its own thread.
local function openRayfieldWindow(R, opts)
	local out = nil
	local done = false
	task.spawn(function()
		pcall(function()
			out = R:CreateWindow(opts)
		end)
		done = true
	end)
	local t0 = clock()
	while not done and clock() - t0 < 10 do
		task.wait(0.1)
	end
	return out
end

-- UI backend wrappers. Both expose the same primitives.
local function buildRayfieldR(Rayfield)
	local R = {}
	R.notify = function(title, content)
		pcall(function()
			Rayfield:Notify({ Title = title, Content = content, Duration = 4 })
		end)
	end
	R.window = function(opts)
		return openRayfieldWindow(Rayfield, {
			Name = (opts and opts.name) or "ChessBlox",
			Icon = 0,
			LoadingTitle = "ChessBlox",
			LoadingSubtitle = "Byte",
			Theme = "Default",
			DisableRayfieldPrompts = true,
			DisableBuildWarnings = true,
			ConfigurationSaving = { Enabled = false, FileName = "ChessBlox" },
			Discord = { Enabled = false },
			KeySystem = false,
		})
	end
	R.tab = function(window, name)
		return window:CreateTab(name, 0)
	end
	R.toggle = function(tab, o)
		tab:CreateToggle({
			Name = o.name,
			CurrentValue = o.value,
			Flag = o.name,
			Callback = o.callback,
		})
		return { get = function()
			return o.value
		end }
	end
	R.slider = function(tab, o)
		tab:CreateSlider({
			Name = o.name,
			Range = { o.min, o.max },
			Increment = o.increment or 0.1,
			Suffix = o.suffix or "",
			CurrentValue = o.value,
			Flag = o.name,
			Callback = o.callback,
		})
		return { get = function()
			return o.value
		end }
	end
	R.dropdown = function(tab, o)
		tab:CreateDropdown({
			Name = o.name,
			Options = o.options,
			CurrentOption = o.value,
			Flag = o.name,
			Callback = function(v)
				o.callback(optionValue(v))
			end,
		})
		return { get = function()
			return o.value
		end }
	end
	R.button = function(tab, o)
		tab:CreateButton({ Name = o.name, Callback = o.callback })
		return {}
	end
	R.input = function(tab, o)
		local handle = tab:CreateInput({
			Name = o.name,
			PlaceholderText = o.placeholder or "",
			CurrentValue = o.value or "",
			RemoveTextAfterFocusLost = false,
			Flag = o.name,
			Callback = o.callback,
		})
		return {
			getText = function()
				return handle.CurrentValue
			end,
			setText = function(t)
				handle:Set(t)
			end,
		}
	end
	R.label = function(tab, text)
		local handle = tab:CreateLabel(text)
		return {
			setText = function(t)
				pcall(function()
					handle:Set(t)
				end)
			end,
		}
	end
	return R
end

-- Minimal fallback backend (used only if Rayfield cannot be fetched).
local function buildCustomR()
	local gui = Instance.new("ScreenGui")
	gui.Name = "ChessBloxUi"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Parent = uiParent()

	local main = Instance.new("Frame")
	main.AnchorPoint = Vector2.new(0.5, 0.5)
	main.Position = UDim2.new(0.5, 0, 0.5, 0)
	main.Size = UDim2.new(0, 540, 0, 400)
	main.BackgroundColor3 = Color3.fromRGB(20, 20, 26)
	main.BorderSizePixel = 0
	main.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = main

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, 0, 0, 30)
	title.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
	title.BorderSizePixel = 0
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextColor3 = Color3.fromRGB(235, 235, 240)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.Text = "  ChessBlox"
	title.Parent = main

	local scroll = Instance.new("ScrollingFrame")
	scroll.Position = UDim2.new(0, 0, 0, 30)
	scroll.Size = UDim2.new(1, 0, 1, -30)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 4
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.Parent = main
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = scroll
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.PaddingTop = UDim.new(0, 6)
	pad.Parent = scroll

	local notifyLabel = Instance.new("TextLabel")
	notifyLabel.AnchorPoint = Vector2.new(0.5, 1)
	notifyLabel.Position = UDim2.new(0.5, 0, 1, -6)
	notifyLabel.Size = UDim2.new(0, 420, 0, 20)
	notifyLabel.BackgroundTransparency = 1
	notifyLabel.TextColor3 = Color3.fromRGB(120, 220, 150)
	notifyLabel.Font = Enum.Font.GothamBold
	notifyLabel.TextSize = 13
	notifyLabel.Text = ""
	notifyLabel.TextTransparency = 1
	notifyLabel.Parent = gui

	local function add(inst)
		inst.Parent = scroll
		return inst
	end

	local R = {}
	R.notify = function(titleText, content)
		notifyLabel.Text = tostring(titleText) .. ": " .. tostring(content)
		notifyLabel.TextTransparency = 0
		task.delay(3, function()
			notifyLabel.TextTransparency = 1
		end)
	end
	R.window = function()
		return {}
	end
	R.tab = function(_, name)
		local header = Instance.new("TextLabel")
		header.Size = UDim2.new(1, 0, 0, 22)
		header.BackgroundTransparency = 1
		header.TextXAlignment = Enum.TextXAlignment.Left
		header.TextColor3 = Color3.fromRGB(120, 180, 255)
		header.Font = Enum.Font.GothamBold
		header.TextSize = 13
		header.Text = name
		add(header)
		return {}
	end
	R.label = function(_, text)
		local l = Instance.new("TextLabel")
		l.Size = UDim2.new(1, 0, 0, 16)
		l.BackgroundTransparency = 1
		l.TextXAlignment = Enum.TextXAlignment.Left
		l.TextColor3 = Color3.fromRGB(215, 215, 224)
		l.Font = Enum.Font.Gotham
		l.TextSize = 12
		l.Text = text
		add(l)
		return { setText = function(t)
			l.Text = t
		end }
	end
	R.button = function(_, o)
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 30)
		b.BackgroundColor3 = Color3.fromRGB(45, 45, 58)
		b.BorderSizePixel = 0
		b.TextColor3 = Color3.fromRGB(235, 235, 240)
		b.Font = Enum.Font.Gotham
		b.TextSize = 13
		b.Text = o.name
		add(b)
		b.MouseButton1Click:Connect(o.callback)
		return {}
	end
	R.toggle = function(_, o)
		local value = o.value
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 30)
		b.BackgroundColor3 = value and Color3.fromRGB(50, 110, 160) or Color3.fromRGB(45, 45, 58)
		b.BorderSizePixel = 0
		b.TextColor3 = Color3.fromRGB(235, 235, 240)
		b.Font = Enum.Font.Gotham
		b.TextSize = 13
		b.Text = o.name .. ": " .. (value and "ON" or "OFF")
		add(b)
		b.MouseButton1Click:Connect(function()
			value = not value
			b.Text = o.name .. ": " .. (value and "ON" or "OFF")
			b.BackgroundColor3 = value and Color3.fromRGB(50, 110, 160) or Color3.fromRGB(45, 45, 58)
			o.callback(value)
		end)
		return { get = function()
			return value
		end }
	end
	R.slider = function(_, o)
		local frame = Instance.new("Frame")
		frame.Size = UDim2.new(1, 0, 0, 36)
		frame.BackgroundTransparency = 1
		add(frame)
		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, 0, 0, 16)
		label.BackgroundTransparency = 1
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextColor3 = Color3.fromRGB(215, 215, 224)
		label.Font = Enum.Font.Gotham
		label.TextSize = 12
		label.Text = o.name .. ": " .. tostring(o.value)
		label.Parent = frame
		local track = Instance.new("TextButton")
		track.Position = UDim2.new(0, 0, 0, 20)
		track.Size = UDim2.new(1, 0, 0, 12)
		track.BackgroundColor3 = Color3.fromRGB(60, 60, 74)
		track.BorderSizePixel = 0
		track.Text = ""
		track.Parent = frame
		local value = o.value
		local dragging = false
		local function apply(x)
			local rel = math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
			local step = o.increment or 0.1
			value = math.floor((o.min + rel * (o.max - o.min)) / step + 0.5) * step
			value = math.clamp(value, o.min, o.max)
			label.Text = o.name .. ": " .. tostring(value)
			o.callback(value)
		end
		track.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = true
				apply(input.Position.X)
			end
		end)
		UserInputService.InputChanged:Connect(function(input)
			if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
				apply(input.Position.X)
			end
		end)
		UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = false
			end
		end)
		return { get = function()
			return value
		end }
	end
	R.dropdown = function(_, o)
		local idx = 1
		for i, v in ipairs(o.options) do
			if v == o.value then
				idx = i
			end
		end
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(1, 0, 0, 30)
		b.BackgroundColor3 = Color3.fromRGB(45, 45, 58)
		b.BorderSizePixel = 0
		b.TextColor3 = Color3.fromRGB(235, 235, 240)
		b.Font = Enum.Font.Gotham
		b.TextSize = 13
		b.Text = o.name .. ": " .. tostring(o.options[idx])
		add(b)
		b.MouseButton1Click:Connect(function()
			idx = idx % #o.options + 1
			b.Text = o.name .. ": " .. tostring(o.options[idx])
			o.callback(o.options[idx])
		end)
		return { get = function()
			return o.options[idx]
		end }
	end
	R.input = function(_, o)
		local box = Instance.new("TextBox")
		box.Size = UDim2.new(1, 0, 0, 30)
		box.BackgroundColor3 = Color3.fromRGB(45, 45, 58)
		box.BorderSizePixel = 0
		box.TextColor3 = Color3.fromRGB(235, 235, 240)
		box.Font = Enum.Font.Gotham
		box.TextSize = 13
		box.Text = o.value or ""
		box.PlaceholderText = o.placeholder or ""
		box.ClearTextOnFocus = false
		add(box)
		box.FocusLost:Connect(function()
			o.callback(box.Text)
		end)
		return {
			getText = function()
				return box.Text
			end,
			setText = function(t)
				box.Text = t
			end,
		}
	end
	return R
end

-- UI construction (backend agnostic).
local notify

local function buildUi(R)
	notify = function(title, content)
		R.notify(title, content)
	end

	local window = R.window({ name = "ChessBlox" })

	-- Engine tab.
	local engineTab = R.tab(window, "Engine")
	local sourceLabel = R.label(engineTab, "Source: -")
	R.dropdown(engineTab, {
		name = "Engine",
		options = { "auto", "lichess", "stockfish", "local" },
		value = settings.engine,
		callback = function(v)
			settings.engine = v
			notify("ChessBlox", "Engine: " .. tostring(v))
		end,
	})
	R.slider(engineTab, {
		name = "Local depth",
		min = 1,
		max = 8,
		increment = 1,
		value = settings.depth,
		callback = function(v)
			settings.depth = math.floor(v)
		end,
	})
	R.slider(engineTab, {
		name = "Think time (s)",
		min = 0.1,
		max = 5,
		increment = 0.1,
		value = settings.thinkTime,
		callback = function(v)
			settings.thinkTime = v
		end,
	})
	R.slider(engineTab, {
		name = "Multi-PV",
		min = 1,
		max = 5,
		increment = 1,
		value = settings.multiPV,
		callback = function(v)
			settings.multiPV = math.floor(v)
		end,
	})
	R.slider(engineTab, {
		name = "Online depth",
		min = 5,
		max = 15,
		increment = 1,
		value = settings.onlineDepth,
		callback = function(v)
			settings.onlineDepth = math.floor(v)
		end,
	})
	R.dropdown(engineTab, {
		name = "My side",
		options = { "auto", "w", "b" },
		value = settings.mySide,
		callback = function(v)
			settings.mySide = v
		end,
	})
	local bestLabel = R.label(engineTab, "Best: -")
	local pvLabel = R.label(engineTab, "")
	R.button(engineTab, {
		name = "Analyze Now",
		callback = function()
			local fen = Game.getFEN()
			if not fen then
				notify("ChessBlox", "No FEN detected")
				return
			end
			task.spawn(function()
				local ok, res = pcall(analyzePosition, fen, settings.depth, settings.thinkTime, settings.multiPV)
				if not ok or not res or #res == 0 then
					notify("ChessBlox", "Analysis failed")
					return
				end
				local lines = {}
				for i = 1, math.min(settings.multiPV, #res) do
					lines[#lines + 1] = string.format(
						"%d. %s (%s) %s",
						i,
						res[i].san,
						res[i].uci,
						Engine.formatScore(res[i].score)
					)
				end
				sourceLabel.setText("Source: " .. tostring(Online.lastSource))
				bestLabel.setText("Best: " .. res[1].san .. "  " .. Engine.formatScore(res[1].score))
				pvLabel.setText(table.concat(lines, "\n"))
			end)
		end,
	})
	R.button(engineTab, {
		name = "Play Best Move Now",
		callback = function()
			local fen = Game.getFEN()
			if not fen then
				notify("ChessBlox", "No FEN detected")
				return
			end
			task.spawn(function()
				local ok, res = pcall(analyzePosition, fen, settings.depth, settings.thinkTime, 1)
				if not ok or not res or not res[1] then
					notify("ChessBlox", "No move")
					return
				end
				Game.submitMove(res[1].move, res[1].uci)
				notify("ChessBlox", "Played " .. res[1].san .. " [" .. Online.lastSource .. "]")
			end)
		end,
	})
	R.input(engineTab, {
		name = "FEN",
		placeholder = "paste FEN (locks board)",
		value = "",
		callback = function(v)
			if type(v) == "string" and v:find("/") then
				Game.overrideFEN = v
			else
				Game.overrideFEN = nil
			end
		end,
	})
	R.button(engineTab, {
		name = "Copy FEN",
		callback = function()
			local fen = Game.getFEN()
			if fen then
				pcall(setclipboard, fen)
				notify("ChessBlox", "FEN copied")
			else
				notify("ChessBlox", "No FEN")
			end
		end,
	})

	-- Auto Play tab.
	local autoTab = R.tab(window, "Auto Play")
	R.toggle(autoTab, {
		name = "Enable Auto Play",
		value = settings.autoPlay,
		callback = function(v)
			settings.autoPlay = v
			if v then
				startAutoPlay()
			end
			notify("ChessBlox", "Auto play " .. (v and "ON" or "OFF"))
		end,
	})
	R.slider(autoTab, {
		name = "Min delay (s)",
		min = 0,
		max = 5,
		increment = 0.1,
		value = settings.minDelay,
		callback = function(v)
			settings.minDelay = v
		end,
	})
	R.slider(autoTab, {
		name = "Max delay (s)",
		min = 0,
		max = 8,
		increment = 0.1,
		value = settings.maxDelay,
		callback = function(v)
			settings.maxDelay = v
		end,
	})
	R.slider(autoTab, {
		name = "Blunder %",
		min = 0,
		max = 100,
		increment = 1,
		value = settings.blunder,
		callback = function(v)
			settings.blunder = math.floor(v)
		end,
	})
	R.dropdown(autoTab, {
		name = "Promotion",
		options = { "q", "r", "b", "n" },
		value = settings.promotion,
		callback = function(v)
			settings.promotion = v
		end,
	})
	R.toggle(autoTab, {
		name = "Auto rematch",
		value = settings.autoRematch,
		callback = function(v)
			settings.autoRematch = v
		end,
	})
	R.toggle(autoTab, {
		name = "Auto accept",
		value = settings.autoAccept,
		callback = function(v)
			settings.autoAccept = v
		end,
	})
	R.toggle(autoTab, {
		name = "Auto resign (losing)",
		value = settings.autoResign,
		callback = function(v)
			settings.autoResign = v
		end,
	})
	R.toggle(autoTab, {
		name = "Offer draw",
		value = settings.offerDraw,
		callback = function(v)
			settings.offerDraw = v
		end,
	})
	R.toggle(autoTab, {
		name = "Anti AFK",
		value = settings.antiAfk,
		callback = function(v)
			settings.antiAfk = v
		end,
	})

	-- Visuals tab.
	local visTab = R.tab(window, "Visuals")
	R.dropdown(visTab, {
		name = "Arrow style",
		options = { "arrow", "line", "outline", "dots" },
		value = settings.arrowStyle,
		callback = function(v)
			settings.arrowStyle = v
		end,
	})
	R.toggle(visTab, {
		name = "Best move arrow",
		value = settings.showArrow,
		callback = function(v)
			settings.showArrow = v
		end,
	})
	R.toggle(visTab, {
		name = "Threat ESP",
		value = settings.showThreat,
		callback = function(v)
			settings.showThreat = v
		end,
	})
	R.toggle(visTab, {
		name = "Eval bar",
		value = settings.showEval,
		callback = function(v)
			settings.showEval = v
		end,
	})
	R.toggle(visTab, {
		name = "Flip board",
		value = settings.boardFlip,
		callback = function(v)
			settings.boardFlip = v
		end,
	})
	R.button(visTab, {
		name = "Calibrate board",
		callback = function()
			local _, pos, size = Game.findBoardFrame()
			if pos and size then
				settings.boardOrigin = { pos.X, pos.Y }
				settings.boardSize = { size.X, size.Y }
				notify("ChessBlox", "Board calibrated")
			else
				notify("ChessBlox", "Board not found")
			end
		end,
	})
	local sideLabel = R.label(visTab, "Side: -")

	-- Match tab.
	local matchTab = R.tab(window, "Match")
	R.button(matchTab, {
		name = "Claim daily reward",
		callback = function()
			Game.callRemote({ "daily", "claim" }, {})
			notify("ChessBlox", "Daily reward claimed")
		end,
	})
	local codeInput = R.input(matchTab, {
		name = "Code",
		placeholder = "code",
		value = "",
		callback = function() end,
	})
	R.button(matchTab, {
		name = "Redeem code",
		callback = function()
			local code = codeInput.getText()
			if code ~= "" then
				Game.callRemote({ "code", "redeem" }, { code })
				notify("ChessBlox", "Redeeming " .. tostring(code))
			end
		end,
	})
	R.button(matchTab, {
		name = "Redeem known codes",
		callback = function()
			for _, code in ipairs({ "DELAY1", "BOBBYFISCHER", "MAGMA", "CHESSBLOX" }) do
				Game.callRemote({ "code", "redeem" }, { code })
			end
			notify("ChessBlox", "Known codes redeemed")
		end,
	})
	R.button(matchTab, {
		name = "Resign",
		callback = function()
			Game.callRemote({ "resign", "forfeit", "quit" }, {})
			notify("ChessBlox", "Resign sent")
		end,
	})
	R.button(matchTab, {
		name = "Offer draw",
		callback = function()
			Game.callRemote({ "draw" }, {})
			notify("ChessBlox", "Draw offered")
		end,
	})
	R.button(matchTab, {
		name = "Join free table",
		callback = function()
			Game.callRemote({ "join", "queue", "table" }, {})
			notify("ChessBlox", "Joining free table")
		end,
	})
	R.button(matchTab, {
		name = "Quick bot match",
		callback = function()
			Game.callRemote({ "bot", "match", "queue" }, {})
			notify("ChessBlox", "Starting bot match")
		end,
	})
	R.button(matchTab, {
		name = "Dump remotes to console",
		callback = function()
			local names = {}
			for _, r in ipairs(Game.allRemotes) do
				names[#names + 1] = r.ClassName .. ": " .. tostring(r:GetFullName())
			end
			local text = table.concat(names, "\n")
			print(text)
			pcall(setclipboard, text)
			notify("ChessBlox", "Remotes dumped (" .. tostring(#names) .. ")")
		end,
	})

	-- Config tab.
	local cfgTab = R.tab(window, "Config")
	R.button(cfgTab, {
		name = "Save config",
		callback = function()
			notify("ChessBlox", saveConfig() and "Config saved" or "Save failed")
		end,
	})
	R.button(cfgTab, {
		name = "Load config",
		callback = function()
			notify("ChessBlox", loadConfig() and "Config loaded" or "Load failed")
		end,
	})
	R.button(cfgTab, {
		name = "Export config",
		callback = function()
			pcall(setclipboard, HttpService:JSONEncode(settings))
			notify("ChessBlox", "Config copied")
		end,
	})
	R.button(cfgTab, {
		name = "Reset defaults",
		callback = function()
			resetSettings()
			notify("ChessBlox", "Defaults restored (re-exec to apply)")
		end,
	})

	return sideLabel
end

-- Auto play.
local autoPlayThread = nil

local function resolveMySide()
	if settings.mySide == "w" or settings.mySide == "b" then
		return settings.mySide
	end
	return Game.detectPlayerSide()
end

local function startAutoPlay()
	if autoPlayThread then
		return
	end
	autoPlayThread = task.spawn(function()
		pcall(function()
		local lastFEN = nil
		while settings.autoPlay do
			task.wait(0.15)
			local fen = Game.getFEN()
			if fen and fen ~= lastFEN then
				local side = string.match(fen, "%S+%s+([wb])") or "w"
				local mySide = resolveMySide()
				if mySide and side == mySide then
					local ok, res = pcall(analyzePosition, fen, settings.depth, settings.thinkTime, math.max(settings.multiPV, 2))
					if ok and res and res[1] then
						local chosen = res[1]
						if settings.blunder > 0 and #res > 1 and math.random(1, 100) <= settings.blunder then
							chosen = res[math.random(2, #res)]
						end
						if chosen.move.promo == "" and settings.promotion ~= "" then
							for _, r in ipairs(res) do
								if r.move.promo ~= "" then
									chosen = r
									break
								end
							end
						end
						local delay = settings.minDelay + math.random() * math.max(settings.maxDelay - settings.minDelay, 0)
						task.wait(delay)
						Game.submitMove(chosen.move, chosen.uci)
						lastFEN = fen
					end
			else
				lastFEN = fen
			end
		end
		end
		end)
		autoPlayThread = nil
	end)
end

-- Match automation.
local function startMatchAutomation()
	task.spawn(function()
		while true do
			pcall(function()
				if settings.autoRematch then
					Game.callRemote({ "rematch" }, {})
				end
				if settings.autoAccept then
					Game.callRemote({ "accept" }, {})
				end
				if settings.offerDraw then
					Game.callRemote({ "draw" }, {})
				end
				if settings.antiAfk and math.random(1, 90) == 1 then
					pcall(function()
						local char = localPlayer.Character
						local hum = char and char:FindFirstChildOfClass("Humanoid")
						if hum then
							hum:MoveTo(char:GetPivot().Position)
						end
					end)
				end
			end)
			pcall(task.wait, 4)
		end
	end)
end

-- Visuals.
local visualPool = { line = {}, head = {}, quad = {}, square = {} }

local function getDrawing(list, i, kind)
	local d = list[i]
	if not d then
		d = Drawing.new(kind)
		list[i] = d
	end
	return d
end

local function squareCenter(sq)
	if not settings.boardOrigin or not settings.boardSize then
		return nil
	end
	local f, r = (sq - 1) % 8, math.floor((sq - 1) / 8)
	if settings.boardFlip then
		f, r = 7 - f, 7 - r
	end
	return Vector2.new(
		settings.boardOrigin[1] + (f + 0.5) * settings.boardSize[1] / 8,
		settings.boardOrigin[2] + (r + 0.5) * settings.boardSize[2] / 8
	)
end

local analysisCache = { fen = nil, results = nil }

local function updateVisuals(sideLabel)
	local fen = Game.getFEN()
	if not fen then
		return
	end
	if analysisCache.fen ~= fen then
		analysisCache.fen = fen
		local ok, res = pcall(analyzePosition, fen, math.min(settings.depth, 3), 0.35, settings.multiPV)
		analysisCache.results = ok and res or nil
	end
	local results = analysisCache.results

	for i = 1, 5 do
		local line = getDrawing(visualPool.line, i, "Line")
		local head = getDrawing(visualPool.head, i, "Circle")
		line.Visible = false
		head.Visible = false
		if settings.showArrow and results and results[i] then
			local a = squareCenter(results[i].move.from)
			local b = squareCenter(results[i].move.to)
			if a and b then
				local color = i == 1 and Color3.fromRGB(90, 255, 140)
					or i == 2 and Color3.fromRGB(90, 170, 255)
					or Color3.fromRGB(255, 220, 90)
				if settings.arrowStyle == "dots" then
					head.Visible = true
					head.Position = b
					head.Radius = 5
					head.Color = color
					head.Filled = true
					head.Transparency = 0.2
				else
					line.Visible = true
					line.From = a
					line.To = b
					line.Color = color
					line.Thickness = i == 1 and 3 or 2
					line.Transparency = settings.arrowStyle == "outline" and 0.6 or 0.15
					head.Visible = true
					head.Position = b
					head.Radius = 4
					head.Color = color
					head.Filled = true
					head.Transparency = 0.15
				end
			end
		end
	end

	for i = 1, 20 do
		getDrawing(visualPool.quad, i, "Quad").Visible = false
	end
	if settings.showThreat then
		local state = Engine.parseFEN(fen)
		local sqs = Engine.threats(state)
		for i, sq in ipairs(sqs) do
			if i > 20 then
				break
			end
			local c = squareCenter(sq)
			if c then
				local s = settings.boardSize[1] / 8
				local q = getDrawing(visualPool.quad, i, "Quad")
				q.Visible = true
				q.PointA = Vector2.new(c.X - s / 2, c.Y - s / 2)
				q.PointB = Vector2.new(c.X + s / 2, c.Y - s / 2)
				q.PointC = Vector2.new(c.X + s / 2, c.Y + s / 2)
				q.PointD = Vector2.new(c.X - s / 2, c.Y + s / 2)
				q.Color = Color3.fromRGB(255, 90, 90)
				q.Thickness = 2
				q.Filled = false
				q.Transparency = 0.1
			end
		end
	end

	local bg = getDrawing(visualPool.square, 1, "Square")
	local fill = getDrawing(visualPool.square, 2, "Square")
	bg.Visible = false
	fill.Visible = false
	if settings.showEval and results and results[1] then
		local score = math.clamp(results[1].score / 100, -12, 12)
		local h = 200
		local whiteH = h * (score + 12) / 24
		bg.Visible = true
		bg.Position = Vector2.new(20, 200)
		bg.Size = Vector2.new(14, h)
		bg.Color = Color3.fromRGB(40, 40, 48)
		bg.Filled = true
		bg.Transparency = 0.1
		fill.Visible = true
		fill.Position = Vector2.new(20, 400 - whiteH)
		fill.Size = Vector2.new(14, whiteH)
		fill.Color = Color3.fromRGB(235, 235, 240)
		fill.Filled = true
		fill.Transparency = 0.1
	end

	if sideLabel then
		local detected = Game.detectPlayerSide()
		sideLabel.setText("Side: " .. (detected and (detected == "w" and "White" or "Black") or "unknown"))
	end
end

-- Boot.
local sideLabel
local bootOk, bootErr = pcall(function()
	setStatus("ChessBlox: starting...")
	coreNotify("ChessBlox", "loading...")
	Game.init()
	setStatus("ChessBlox: game adapter ok")
	Game.buildFenMethods()
	Game.buildMoveMethods()
	loadConfig()
	startMatchAutomation()

	local prevDisableRequests, prevAnalytics = nil, nil
	if getgenv then
		pcall(function()
			prevDisableRequests = getgenv().DISABLE_RAYFIELD_REQUESTS
			prevAnalytics = getgenv().RAYFIELD_ANALYTICS
			getgenv().DISABLE_RAYFIELD_REQUESTS = true
			getgenv().RAYFIELD_ANALYTICS = false
		end)
	end
	setStatus("ChessBlox: fetching Rayfield...")
	local Rayfield, rayfieldErr = loadRayfield()
	if getgenv then
		pcall(function()
			getgenv().DISABLE_RAYFIELD_REQUESTS = prevDisableRequests
			getgenv().RAYFIELD_ANALYTICS = prevAnalytics
		end)
	end
	setStatus(Rayfield and "ChessBlox: Rayfield fetched" or ("ChessBlox: Rayfield failed - " .. tostring(rayfieldErr)))

	if Rayfield then
		local before = guiCount()
		local okUi, errUi = pcall(function()
			sideLabel = buildUi(buildRayfieldR(Rayfield))
		end)
		if not okUi then
			Rayfield, rayfieldErr = nil, "UI build failed: " .. tostring(errUi)
		elseif guiCount() == before then
			Rayfield, rayfieldErr = nil, "window not created"
		else
			forceRayfieldVisible()
		end
	end

	if Rayfield then
		setStatus("ChessBlox: Rayfield UI ready")
		notify("ChessBlox", "Rayfield UI loaded")
	else
		coreNotify("ChessBlox", "Rayfield unavailable: " .. tostring(rayfieldErr))
		local okFb, errFb = pcall(function()
			sideLabel = buildUi(buildCustomR())
		end)
		if okFb then
			setStatus("ChessBlox: fallback UI ready")
			notify("ChessBlox", "fallback UI loaded")
		else
			error("fallback UI failed: " .. tostring(errFb))
		end
	end
end)

local lastVisualUpdate = 0
RunService.RenderStepped:Connect(function()
	local now = clock()
	if now - lastVisualUpdate < 0.15 then
		return
	end
	lastVisualUpdate = now
	pcall(updateVisuals, sideLabel)
end)

-- Hotkeys.
UserInputService.InputBegan:Connect(function(input, gpe)
	if gpe then
		return
	end
	if input.KeyCode == Enum.KeyCode.End then
		settings.autoPlay = not settings.autoPlay
		if settings.autoPlay then
			startAutoPlay()
		end
		notify("ChessBlox", "Auto play " .. (settings.autoPlay and "ON" or "OFF"))
	elseif input.KeyCode == Enum.KeyCode.Home then
		local fen = Game.getFEN()
		if fen then
			task.spawn(function()
				local ok, res = pcall(analyzePosition, fen, settings.depth, settings.thinkTime, 1)
				if ok and res and res[1] then
					notify("ChessBlox", "Best " .. res[1].san .. " [" .. Online.lastSource .. "]")
				end
			end)
		end
	end
end)
if not bootOk then
	showError(bootErr)
end
