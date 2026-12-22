-- Check for table that is shared between executions.
if not shared then
	return warn("No shared, no script.")
end

-- Stop previous instance if re-executed.
if shared.Rochess then
	shared.Rochess.stop()
end
if getgenv().Rochess then
	getgenv().Rochess.stop()
end

-- Initialize Luraph globals if they do not exist.
if not getgenv().LPH_NO_VIRTUALIZE then
	loadstring("getfenv().LPH_NO_VIRTUALIZE = function(...) return ... end")()
end
getgenv().PP_SCRAMBLE_NUM = getgenv().PP_SCRAMBLE_NUM or function(...) return ... end
getgenv().PP_SCRAMBLE_STR = getgenv().PP_SCRAMBLE_STR or function(...) return ... end
getgenv().PP_SCRAMBLE_RE_NUM = getgenv().PP_SCRAMBLE_RE_NUM or function(...) return ... end

-- Services.
local playersService = game:GetService("Players")
local workspaceService = game:GetService("Workspace")
local userInputService = game:GetService("UserInputService")
local virtualInputService = game:GetService("VirtualInputManager")
local guiService = game:GetService("GuiService")
local coreGuiService = game:GetService("CoreGui")
local httpService = game:GetService("HttpService")

local localPlayer = playersService.LocalPlayer
local playerGui = localPlayer:WaitForChild("PlayerGui")

-- Constants.
local MATE_SCORE = 30000
local PROMO_ORDER = { 5, 4, 3, 2 }
local FILE_LETTERS = "abcdefgh"
local CHAR_TO_PIECE = {}
local PIECE_TO_CHAR = {}
local GLYPH_TO_PIECE = {
	["♙"] = "wP", ["♘"] = "wN", ["♗"] = "wB", ["♖"] = "wR", ["♕"] = "wQ", ["♔"] = "wK",
	["♟"] = "bP", ["♞"] = "bN", ["♝"] = "bB", ["♜"] = "bR", ["♛"] = "bQ", ["♚"] = "bK",
}
local LETTER_TO_TYPE = { P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6 }
local SINGLE_LETTER_TYPES = { p = 1, n = 2, b = 3, r = 4, q = 5, k = 6 }
local TYPE_TOKENS = { { "pawn", 1 }, { "knight", 2 }, { "bishop", 3 }, { "rook", 4 }, { "queen", 5 }, { "king", 6 } }

do
	local mapping = { ["P"] = 1, ["N"] = 2, ["B"] = 3, ["R"] = 4, ["Q"] = 5, ["K"] = 6, ["p"] = 7, ["n"] = 8, ["b"] = 9, ["r"] = 10, ["q"] = 11, ["k"] = 12, ["."] = 0 }
	for char, code in pairs(mapping) do
		CHAR_TO_PIECE[char] = code
		PIECE_TO_CHAR[code] = char
	end
end

-- Config, overridable through getgenv().RochessConfig before execution.
local Config = {
	engine = "Stockfish (Cloud)",
	stockfishDepth = 30,
	builtinDepth = 5,
	timeLimit = 3,
	autoplay = false,
	hints = true,
	toggleKey = Enum.KeyCode.F4,
	hintKey = Enum.KeyCode.F5,
	promote = "Q",
	orientation = "auto",
	myColor = "auto",
	moveDelay = 0.3,
	readPiece = nil,
	imageMap = nil,
}
if getgenv().RochessConfig then
	for key, value in pairs(getgenv().RochessConfig) do
		Config[key] = value
	end
end

-- Touch devices get a slightly longer click gap so taps register.
if userInputService.TouchEnabled then
	Config.moveDelay = math.max(Config.moveDelay, 0.4)
end

-- Fetch remote text with executor-compatible fallbacks (Delta / mobile safe).
local function fetchText(url)
	-- Custom request when the executor exposes it.
	if typeof(request) == "function" then
		local ok, response = pcall(request, { Url = url, Method = "GET" })
		if ok and response and response.Success and typeof(response.Body) == "string" and response.Body ~= "" then
			return response.Body
		end
	end
	-- HttpGet fallback for executors like Delta.
	local ok, body = pcall(function()
		return game:HttpGet(url)
	end)
	if ok and typeof(body) == "string" and body ~= "" then
		return body
	end
	return nil
end

-- Data2Code loader used for failure diagnostics.
local Data2Code = nil
do
	local body = fetchText("https://raw.githubusercontent.com/Awakenchan/GcViewerV2/refs/heads/main/Utility/Data2Code%40Amity.lua")
	if body then
		local ok, result = pcall(function()
			return loadstring(body)()
		end)
		if ok then
			Data2Code = result
		end
	end
end

-- Small helpers.
local function fileOf(index)
	return (index - 1) % 8 + 1
end

local function rankOf(index)
	return math.floor((index - 1) / 8) + 1
end

local function indexOf(file, rank)
	return (rank - 1) * 8 + file
end

local function isWhitePiece(piece)
	return piece >= 1 and piece <= 6
end

local function pieceType(piece)
	return (piece - 1) % 6 + 1
end

local function squareName(index)
	return string.char(96 + fileOf(index)) .. tostring(rankOf(index))
end

local function moveKey(move)
	return squareName(move.from) .. squareName(move.to)
end

local function coordToIndex(coord)
	local file = string.byte(coord:sub(1, 1)) - 96
	local rank = tonumber(coord:sub(2, 2))
	if not (file >= 1 and file <= 8 and rank and rank >= 1 and rank <= 8) then
		return nil
	end
	return indexOf(file, rank)
end

local function findType(text)
	local lowered = text:lower()
	for _, entry in ipairs(TYPE_TOKENS) do
		if lowered:find(entry[1], 1, true) then
			return entry[2]
		end
	end
	local single = lowered:match("^%a$")
	if single and SINGLE_LETTER_TYPES[single] then
		return SINGLE_LETTER_TYPES[single]
	end
	return nil
end

local function findColor(text)
	local lowered = text:lower()
	if lowered:find("white", 1, true) then return 0 end
	if lowered:find("black", 1, true) then return 1 end
	if lowered:match("^w[%s_%-]") or lowered:match("^w[pPrRnNbBqQkK]") then return 0 end
	if lowered:match("^b[%s_%-]") or lowered:match("^b[pPrRnNbBqQkK]") then return 1 end
	return nil
end

-- Normalize any raw piece representation into a 0-12 code.
local function normalizePiece(raw)
	if typeof(raw) ~= "string" then
		return nil
	end
	local text = GLYPH_TO_PIECE[raw] or raw
	text = text:match("^%s*(.-)%s*$")
	if text == "" or text == "." then
		return nil
	end
	local whiteLetter = text:match("^[wW]([pPrRnNbBqQkK])$")
	if whiteLetter then
		return LETTER_TO_TYPE[whiteLetter:upper()]
	end
	local blackLetter = text:match("^[bB]([pPrRnNbBqQkK])$")
	if blackLetter then
		return 6 + LETTER_TO_TYPE[blackLetter:upper()]
	end
	local color = findColor(text)
	local kind = findType(text)
	if color and kind then
		return color == 0 and kind or kind + 6
	end
	return nil
end

local function countChar(text, char)
	local count, cursor = 0, 1
	while true do
		local found = text:find(char, cursor, true)
		if not found then
			break
		end
		count += 1
		cursor = found + 1
	end
	return count
end

local function hasKings(text)
	return countChar(text, "K") == 1 and countChar(text, "k") == 1
end

-- Built-in engine with alpha-beta, null-move, LMR, killers and history.
local Engine = {}

local KNIGHT_OFFSETS = { { 2, 1 }, { 2, -1 }, { -2, 1 }, { -2, -1 }, { 1, 2 }, { 1, -2 }, { -1, 2 }, { -1, -2 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local QUEEN_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local PIECE_VALUE = { 100, 320, 330, 500, 900, 0 }
local SAN_LETTERS = { [2] = "N", [3] = "B", [4] = "R", [5] = "Q", [6] = "K" }

local PAWN_PST = {
	0, 0, 0, 0, 0, 0, 0, 0,
	50, 50, 50, 50, 50, 50, 50, 50,
	10, 10, 20, 30, 30, 20, 10, 10,
	5, 5, 10, 25, 25, 10, 5, 5,
	0, 0, 0, 20, 20, 0, 0, 0,
	5, -5, -10, 0, 0, -10, -5, 5,
	5, 10, 10, -20, -20, 10, 10, 5,
	0, 0, 0, 0, 0, 0, 0, 0,
}
local KNIGHT_PST = {
	-50, -40, -30, -30, -30, -30, -40, -50,
	-40, -20, 0, 0, 0, 0, -20, -40,
	-30, 0, 10, 15, 15, 10, 0, -30,
	-30, 5, 15, 20, 20, 15, 5, -30,
	-30, 0, 15, 20, 20, 15, 0, -30,
	-30, 5, 10, 15, 15, 10, 5, -30,
	-40, -20, 0, 5, 5, 0, -20, -40,
	-50, -40, -30, -30, -30, -30, -40, -50,
}
local BISHOP_PST = {
	-20, -10, -10, -10, -10, -10, -10, -20,
	-10, 0, 0, 0, 0, 0, 0, -10,
	-10, 0, 5, 10, 10, 5, 0, -10,
	-10, 5, 5, 10, 10, 5, 5, -10,
	-10, 0, 10, 10, 10, 10, 0, -10,
	-10, 10, 10, 10, 10, 10, 10, -10,
	-10, 5, 0, 0, 0, 0, 5, -10,
	-20, -10, -10, -10, -10, -10, -10, -20,
}
local ROOK_PST = {
	0, 0, 0, 0, 0, 0, 0, 0,
	5, 10, 10, 10, 10, 10, 10, 5,
	-5, 0, 0, 0, 0, 0, 0, -5,
	-5, 0, 0, 0, 0, 0, 0, -5,
	-5, 0, 0, 0, 0, 0, 0, -5,
	-5, 0, 0, 0, 0, 0, 0, -5,
	-5, 0, 0, 0, 0, 0, 0, -5,
	0, 0, 0, 5, 5, 0, 0, 0,
}
local QUEEN_PST = {
	-20, -10, -10, -5, -5, -10, -10, -20,
	-10, 0, 0, 0, 0, 0, 0, -10,
	-10, 0, 5, 5, 5, 5, 0, -10,
	-5, 0, 5, 5, 5, 5, 0, -5,
	0, 0, 5, 5, 5, 5, 0, -5,
	-10, 5, 5, 5, 5, 5, 0, -10,
	-10, 0, 5, 0, 0, 0, 0, -10,
	-20, -10, -10, -5, -5, -10, -10, -20,
}
local KING_PST = {
	-30, -40, -40, -50, -50, -40, -40, -30,
	-30, -40, -40, -50, -50, -40, -40, -30,
	-30, -40, -40, -50, -50, -40, -40, -30,
	-30, -40, -40, -50, -50, -40, -40, -30,
	-20, -30, -30, -40, -40, -30, -30, -20,
	-10, -20, -20, -20, -20, -20, -20, -10,
	20, 20, 0, 0, 0, 0, 20, 20,
	20, 30, 10, 0, 0, 10, 30, 20,
}
local PST_BY_TYPE = { PAWN_PST, KNIGHT_PST, BISHOP_PST, ROOK_PST, QUEEN_PST, KING_PST }

local function pstValue(kind, white, index)
	local file, rank = fileOf(index), rankOf(index)
	local row = white and (9 - rank) or rank
	return PST_BY_TYPE[kind][(row - 1) * 8 + file]
end

-- Build engine state from a 64 char board string, deriving castling rights from placement.
local function stateFromBoard(text, turn, ep)
	local board = table.create(64)
	for i = 1, 64 do
		board[i] = CHAR_TO_PIECE[text:sub(i, i)] or 0
	end
	return {
		board = board,
		turn = turn,
		wk = board[5] == 6 and board[8] == 4,
		wq = board[5] == 6 and board[1] == 4,
		bk = board[61] == 12 and board[64] == 10,
		bq = board[61] == 12 and board[57] == 10,
		ep = ep,
	}
end

-- Serialize an engine state back into the 64 char board string format.
local function stateToText(state)
	local chars = table.create(64)
	for i = 1, 64 do
		chars[i] = PIECE_TO_CHAR[state.board[i]] or "."
	end
	return table.concat(chars)
end

local function isAttacked(board, target, byColor)
	local tf, tr = fileOf(target), rankOf(target)
	local pawn = byColor == 0 and 1 or 7
	local pawnRank = byColor == 0 and tr - 1 or tr + 1
	if pawnRank >= 1 and pawnRank <= 8 then
		for _, df in ipairs({ -1, 1 }) do
			local f = tf + df
			if f >= 1 and f <= 8 and board[indexOf(f, pawnRank)] == pawn then
				return true
			end
		end
	end
	local knight = byColor == 0 and 2 or 8
	for _, off in ipairs(KNIGHT_OFFSETS) do
		local f, r = tf + off[1], tr + off[2]
		if f >= 1 and f <= 8 and r >= 1 and r <= 8 and board[indexOf(f, r)] == knight then
			return true
		end
	end
	local king = byColor == 0 and 6 or 12
	for _, off in ipairs(QUEEN_DIRS) do
		local f, r = tf + off[1], tr + off[2]
		if f >= 1 and f <= 8 and r >= 1 and r <= 8 and board[indexOf(f, r)] == king then
			return true
		end
	end
	local bishop = byColor == 0 and 3 or 9
	local rook = byColor == 0 and 4 or 10
	local queen = byColor == 0 and 5 or 11
	for _, dir in ipairs(BISHOP_DIRS) do
		local f, r = tf + dir[1], tr + dir[2]
		while f >= 1 and f <= 8 and r >= 1 and r <= 8 do
			local piece = board[indexOf(f, r)]
			if piece ~= 0 then
				if piece == bishop or piece == queen then
					return true
				end
				break
			end
			f += dir[1]
			r += dir[2]
		end
	end
	for _, dir in ipairs(ROOK_DIRS) do
		local f, r = tf + dir[1], tr + dir[2]
		while f >= 1 and f <= 8 and r >= 1 and r <= 8 do
			local piece = board[indexOf(f, r)]
			if piece ~= 0 then
				if piece == rook or piece == queen then
					return true
				end
				break
			end
			f += dir[1]
			r += dir[2]
		end
	end
	return false
end

local function findKing(board, white)
	local target = white and 6 or 12
	for i = 1, 64 do
		if board[i] == target then
			return i
		end
	end
	return nil
end

local function inCheck(state, color)
	local king = findKing(state.board, color == 0)
	if not king then
		return false
	end
	return isAttacked(state.board, king, 1 - color)
end

-- Apply a move, returning a new state.
local function makeMove(state, move)
	local board = table.create(64)
	table.move(state.board, 1, 64, 1, board)
	local next = {
		board = board,
		turn = 1 - state.turn,
		wk = state.wk, wq = state.wq, bk = state.bk, bq = state.bq,
		ep = nil,
	}
	local piece = board[move.from]
	local kind = pieceType(piece)
	board[move.from] = 0
	if move.epVictim then
		board[move.epVictim] = 0
	end
	if move.castle == "k" then
		if state.turn == 0 then
			board[6] = board[8]
			board[8] = 0
		else
			board[62] = board[64]
			board[64] = 0
		end
	elseif move.castle == "q" then
		if state.turn == 0 then
			board[4] = board[1]
			board[1] = 0
		else
			board[60] = board[57]
			board[57] = 0
		end
	end
	if move.promo then
		board[move.to] = state.turn == 0 and move.promo or move.promo + 6
	else
		board[move.to] = piece
	end
	if kind == 6 then
		if state.turn == 0 then
			next.wk, next.wq = false, false
		else
			next.bk, next.bq = false, false
		end
	end
	if move.from == 1 or move.to == 1 then next.wq = false end
	if move.from == 8 or move.to == 8 then next.wk = false end
	if move.from == 57 or move.to == 57 then next.bq = false end
	if move.from == 64 or move.to == 64 then next.bk = false end
	if move.double then
		next.ep = math.floor((move.from + move.to) / 2)
	end
	return next
end

-- Pass turn without moving any piece, for null-move pruning.
local function makeNullMove(state)
	return {
		board = state.board,
		turn = 1 - state.turn,
		wk = state.wk, wq = state.wq, bk = state.bk, bq = state.bq,
		ep = nil,
	}
end

local function hasNonPawnMaterial(state, color)
	for i = 1, 64 do
		local piece = state.board[i]
		if piece ~= 0 and isWhitePiece(piece) == (color == 0) then
			local kind = pieceType(piece)
			if kind ~= 1 and kind ~= 6 then
				return true
			end
		end
	end
	return false
end

local function pseudoMoves(state)
	local moves = {}
	local board = state.board
	local whiteTurn = state.turn == 0

	for index = 1, 64 do
		local piece = board[index]
		if piece ~= 0 and isWhitePiece(piece) == whiteTurn then
			local kind = pieceType(piece)
			local file, rank = fileOf(index), rankOf(index)

			if kind == 1 then
				local dir = whiteTurn and 1 or -1
				local promoRank = whiteTurn and 8 or 1
				local targetRank = rank + dir
				if targetRank >= 1 and targetRank <= 8 then
					local one = indexOf(file, targetRank)
					if board[one] == 0 then
						if targetRank == promoRank then
							for _, promo in ipairs(PROMO_ORDER) do
								moves[#moves + 1] = { from = index, to = one, promo = promo }
							end
						else
							moves[#moves + 1] = { from = index, to = one }
							local startRank = whiteTurn and 2 or 7
							if rank == startRank then
								local two = indexOf(file, rank + dir * 2)
								if board[two] == 0 then
									moves[#moves + 1] = { from = index, to = two, double = true }
								end
							end
						end
					end
					for _, df in ipairs({ -1, 1 }) do
						local cf = file + df
						if cf >= 1 and cf <= 8 then
							local to = indexOf(cf, targetRank)
							local target = board[to]
							if target ~= 0 and isWhitePiece(target) ~= whiteTurn then
								if targetRank == promoRank then
									for _, promo in ipairs(PROMO_ORDER) do
										moves[#moves + 1] = { from = index, to = to, promo = promo, captured = target }
									end
								else
									moves[#moves + 1] = { from = index, to = to, captured = target }
								end
							elseif target == 0 and state.ep == to then
								moves[#moves + 1] = { from = index, to = to, epVictim = indexOf(cf, rank) }
							end
						end
					end
				end
			elseif kind == 2 or kind == 6 then
				local offsets = kind == 2 and KNIGHT_OFFSETS or QUEEN_DIRS
				for _, off in ipairs(offsets) do
					local tf, tr = file + off[1], rank + off[2]
					if tf >= 1 and tf <= 8 and tr >= 1 and tr <= 8 then
						local to = indexOf(tf, tr)
						local target = board[to]
						if target == 0 then
							moves[#moves + 1] = { from = index, to = to }
						elseif isWhitePiece(target) ~= whiteTurn then
							moves[#moves + 1] = { from = index, to = to, captured = target }
						end
					end
				end
			elseif kind == 3 or kind == 4 or kind == 5 then
				local dirs = kind == 3 and BISHOP_DIRS or (kind == 4 and ROOK_DIRS or QUEEN_DIRS)
				for _, dir in ipairs(dirs) do
					local tf, tr = file + dir[1], rank + dir[2]
					while tf >= 1 and tf <= 8 and tr >= 1 and tr <= 8 do
						local to = indexOf(tf, tr)
						local target = board[to]
						if target == 0 then
							moves[#moves + 1] = { from = index, to = to }
						else
							if isWhitePiece(target) ~= whiteTurn then
								moves[#moves + 1] = { from = index, to = to, captured = target }
							end
							break
						end
						tf += dir[1]
						tr += dir[2]
					end
				end
			end
		end
	end

	if whiteTurn and board[5] == 6 then
		if state.wk and board[6] == 0 and board[7] == 0 and board[8] == 4 and not isAttacked(board, 5, 1) and not isAttacked(board, 6, 1) and not isAttacked(board, 7, 1) then
			moves[#moves + 1] = { from = 5, to = 7, castle = "k" }
		end
		if state.wq and board[4] == 0 and board[3] == 0 and board[2] == 0 and board[1] == 4 and not isAttacked(board, 5, 1) and not isAttacked(board, 4, 1) and not isAttacked(board, 3, 1) then
			moves[#moves + 1] = { from = 5, to = 3, castle = "q" }
		end
	elseif not whiteTurn and board[61] == 12 then
		if state.bk and board[62] == 0 and board[63] == 0 and board[64] == 10 and not isAttacked(board, 61, 0) and not isAttacked(board, 62, 0) and not isAttacked(board, 63, 0) then
			moves[#moves + 1] = { from = 61, to = 63, castle = "k" }
		end
		if state.bq and board[60] == 0 and board[59] == 0 and board[58] == 0 and board[57] == 10 and not isAttacked(board, 61, 0) and not isAttacked(board, 60, 0) and not isAttacked(board, 59, 0) then
			moves[#moves + 1] = { from = 61, to = 59, castle = "q" }
		end
	end
	return moves
end

local function legalMoves(state)
	local moves = pseudoMoves(state)
	local legal = {}
	for _, move in ipairs(moves) do
		local after = makeMove(state, move)
		if not inCheck(after, state.turn) then
			legal[#legal + 1] = move
		end
	end
	return legal
end

local function evaluate(state)
	local score = 0
	local bishops = { 0, 0 }
	for i = 1, 64 do
		local piece = state.board[i]
		if piece ~= 0 then
			local kind = pieceType(piece)
			local white = isWhitePiece(piece)
			local value = PIECE_VALUE[kind] + pstValue(kind, white, i)
			if white then
				score += value
				if kind == 3 then bishops[1] += 1 end
			else
				score -= value
				if kind == 3 then bishops[2] += 1 end
			end
		end
	end
	if bishops[1] >= 2 then score += 30 end
	if bishops[2] >= 2 then score -= 30 end
	return score
end

local function relativeEval(state)
	return state.turn == 0 and evaluate(state) or -evaluate(state)
end

-- Search heuristics, reset before every root search.
local searchKillers = {}
local searchHistory = {}

local function resetSearch()
	searchKillers = {}
	searchHistory = {}
end

local function isQuiet(move)
	return not move.captured and not move.epVictim and not move.promo
end

local function historyKey(move)
	return move.from * 64 + move.to
end

local function moveScore(state, move, ply)
	local score = 0
	if move.captured then
		score += 10000 + PIECE_VALUE[pieceType(move.captured)] * 10 - PIECE_VALUE[pieceType(state.board[move.from])]
	elseif move.epVictim then
		score += 10000 + 1000 - PIECE_VALUE[pieceType(state.board[move.from])]
	end
	if move.promo then
		score += PIECE_VALUE[move.promo]
	end
	if move.castle then
		score += 50
	end
	if isQuiet(move) then
		local killers = searchKillers[ply]
		if killers then
			if killers[1] and killers[1].from == move.from and killers[1].to == move.to then
				score += 9000
			elseif killers[2] and killers[2].from == move.from and killers[2].to == move.to then
				score += 8000
			else
				score += math.min(searchHistory[historyKey(move)] or 0, 7000)
			end
		end
	end
	return score
end

local function orderMoves(state, moves, ply)
	local scored = {}
	for _, move in ipairs(moves) do
		scored[#scored + 1] = { move = move, score = moveScore(state, move, ply or 0) }
	end
	table.sort(scored, function(a, b)
		return a.score > b.score
	end)
	local ordered = {}
	for _, entry in ipairs(scored) do
		ordered[#ordered + 1] = entry.move
	end
	return ordered
end

local function quiesce(state, alpha, beta, ply)
	local stand = relativeEval(state)
	if stand >= beta then
		return beta
	end
	if stand > alpha then
		alpha = stand
	end
	if ply >= 5 then
		return alpha
	end
	local captures = {}
	for _, move in ipairs(pseudoMoves(state)) do
		if move.captured or move.epVictim or move.promo then
			captures[#captures + 1] = move
		end
	end
	for _, move in ipairs(orderMoves(state, captures, ply)) do
		local score = -quiesce(makeMove(state, move), -beta, -alpha, ply + 1)
		if score >= beta then
			return beta
		end
		if score > alpha then
			alpha = score
		end
	end
	return alpha
end

local function negamax(state, depth, alpha, beta, ply, deadline)
	local checked = inCheck(state, state.turn)
	if checked and ply < 24 then
		depth += 1
	end
	if depth <= 0 then
		return quiesce(state, alpha, beta, 0)
	end
	if os.clock() > deadline then
		return relativeEval(state)
	end
	-- Null-move pruning when the side to move is not in check and has material to spare.
	if not checked and ply > 0 and depth >= 3 and beta < MATE_SCORE - 100 and hasNonPawnMaterial(state, state.turn) then
		local reduction = 2 + math.floor(depth / 6)
		local score = -negamax(makeNullMove(state), depth - 1 - reduction, -beta, -beta + 1, ply + 1, deadline)
		if score >= beta then
			return beta
		end
	end
	local moves = legalMoves(state)
	if #moves == 0 then
		if checked then
			return -MATE_SCORE + ply
		end
		return 0
	end
	moves = orderMoves(state, moves, ply)
	local best = -math.huge
	for i, move in ipairs(moves) do
		local child = makeMove(state, move)
		local score
		local reduce = 0
		if depth >= 3 and i > 4 and isQuiet(move) and not checked then
			reduce = i > 12 and 2 or 1
		end
		if reduce > 0 then
			score = -negamax(child, depth - 1 - reduce, -alpha - 1, -alpha, ply + 1, deadline)
			if score > alpha then
				score = -negamax(child, depth - 1, -beta, -alpha, ply + 1, deadline)
			end
		else
			score = -negamax(child, depth - 1, -beta, -alpha, ply + 1, deadline)
		end
		if score > best then
			best = score
		end
		if best > alpha then
			alpha = best
		end
		if alpha >= beta then
			if isQuiet(move) then
				local killers = searchKillers[ply] or {}
				searchKillers[ply] = killers
				if not (killers[1] and killers[1].from == move.from and killers[1].to == move.to) then
					killers[2] = killers[1]
					killers[1] = move
				end
				local key = historyKey(move)
				searchHistory[key] = (searchHistory[key] or 0) + depth * depth
			end
			break
		end
	end
	return best
end

---Compute the best move for the side to move with iterative deepening.
---@return table?, number?
function Engine.bestMove(state, maxDepth, timeLimit, failed)
	resetSearch()
	local moves = legalMoves(state)
	if failed then
		local filtered = {}
		for _, move in ipairs(moves) do
			if not failed[moveKey(move)] then
				filtered[#filtered + 1] = move
			end
		end
		moves = filtered
	end
	if #moves == 0 then
		return nil, nil
	end
	moves = orderMoves(state, moves, 0)
	local deadline = os.clock() + timeLimit
	local best, bestScore = moves[1], 0
	for level = 1, maxDepth do
		local alpha = -math.huge
		local levelBest, levelScore = nil, nil
		for _, move in ipairs(moves) do
			local score = -negamax(makeMove(state, move), level - 1, -math.huge, -alpha, 1, deadline)
			if not levelBest or score > levelScore then
				levelBest, levelScore = move, score
			end
			if score > alpha then
				alpha = score
			end
			if level > 1 and os.clock() > deadline then
				break
			end
		end
		if levelBest then
			best, bestScore = levelBest, levelScore
		end
		if os.clock() > deadline or math.abs(levelScore or 0) >= MATE_SCORE - 100 then
			break
		end
	end
	return best, bestScore
end

---Convert a move into standard algebraic notation.
function Engine.toSAN(state, move)
	local base
	if move.castle == "k" then
		base = "O-O"
	elseif move.castle == "q" then
		base = "O-O-O"
	else
		local piece = state.board[move.from]
		local kind = pieceType(piece)
		local capture = move.captured or move.epVictim
		if kind == 1 then
			if capture then
				base = FILE_LETTERS:sub(fileOf(move.from), fileOf(move.from)) .. "x" .. squareName(move.to)
			else
				base = squareName(move.to)
			end
		else
			base = SAN_LETTERS[kind] or ""
			local ambiguous, sameFile, sameRank = false, false, false
			for _, other in ipairs(legalMoves(state)) do
				if other.to == move.to and other.from ~= move.from and pieceType(state.board[other.from]) == kind then
					ambiguous = true
					if fileOf(other.from) == fileOf(move.from) then sameFile = true end
					if rankOf(other.from) == rankOf(move.from) then sameRank = true end
				end
			end
			if ambiguous then
				if not sameFile then
					base ..= FILE_LETTERS:sub(fileOf(move.from), fileOf(move.from))
				elseif not sameRank then
					base ..= tostring(rankOf(move.from))
				else
					base ..= squareName(move.from)
				end
			end
			if capture then
				base ..= "x"
			end
			base ..= squareName(move.to)
		end
		if move.promo then
			base ..= "=" .. (SAN_LETTERS[move.promo] or "Q")
		end
	end
	local after = makeMove(state, move)
	if inCheck(after, after.turn) then
		base ..= #legalMoves(after) == 0 and "#" or "+"
	end
	return base
end

Engine.stateFromBoard = stateFromBoard
Engine.legalMoves = legalMoves
Engine.inCheck = inCheck

-- FEN generation for cloud Stockfish requests.
local function boardToFen(text, turn, ep)
	local rows = {}
	for rank = 8, 1, -1 do
		local row, empty = {}, 0
		for file = 1, 8 do
			local code = CHAR_TO_PIECE[text:sub(indexOf(file, rank), indexOf(file, rank))]
			if not code or code == 0 then
				empty += 1
			else
				if empty > 0 then
					row[#row + 1] = tostring(empty)
					empty = 0
				end
				row[#row + 1] = PIECE_TO_CHAR[code]
			end
		end
		if empty > 0 then
			row[#row + 1] = tostring(empty)
		end
		rows[#rows + 1] = table.concat(row)
	end
	local castling = ""
	if text:sub(5, 5) == "K" and text:sub(8, 8) == "R" then castling ..= "K" end
	if text:sub(5, 5) == "K" and text:sub(1, 1) == "R" then castling ..= "Q" end
	if text:sub(61, 61) == "k" and text:sub(64, 64) == "r" then castling ..= "k" end
	if text:sub(61, 61) == "k" and text:sub(57, 57) == "r" then castling ..= "q" end
	if castling == "" then castling = "-" end
	local epSquare = ep and squareName(ep) or "-"
	return table.concat(rows, "/") .. " " .. (turn == 0 and "w" or "b") .. " " .. castling .. " " .. epSquare .. " 0 1"
end

-- Cloud Stockfish providers, deepest analysis wins.
local Stockfish = {}

local function fetchBody(url)
	return fetchText(url)
end

local function decodeJson(body)
	local ok, data = pcall(function()
		return httpService:JSONDecode(body)
	end)
	if ok and typeof(data) == "table" then
		return data
	end
	return nil
end

local function normalizeCloudEval(raw)
	if raw == nil then
		return nil
	end
	local text = tostring(raw)
	if text:sub(1, 1) == "#" then
		return text
	end
	local value = tonumber(text)
	if not value then
		return nil
	end
	if math.abs(value) > 10 then
		value = value / 100
	end
	return value
end

local function cloudMoveFromData(data, source, fallbackDepth)
	if data and typeof(data.bestmove) == "string" and data.bestmove ~= "0000" then
		return {
			coord = data.bestmove,
			eval = normalizeCloudEval(data.eval),
			source = source,
			depth = tonumber(data.depth) or fallbackDepth or 0,
		}
	end
	return nil
end

---Collect Stockfish candidate moves for a FEN, ordered by analysis depth.
---@return table
function Stockfish.candidates(fen, depth)
	local encoded = httpService:UrlEncode(fen)
	local found = {}
	-- Primary: stockfish.online server-side Stockfish NNUE at the requested depth.
	local function tryPrimary(depthValue)
		local url = "https://stockfish.online/api/s.php?fen=" .. encoded
		if depthValue then
			url = url .. "&depth=" .. tostring(depthValue)
		end
		local label = depthValue and ("Stockfish Cloud d" .. tostring(depthValue)) or "Stockfish Cloud"
		return cloudMoveFromData(decodeJson(fetchBody(url) or ""), label, depthValue or 0)
	end
	local candidate = tryPrimary(depth)
	if not candidate and depth ~= 25 then
		candidate = tryPrimary(25)
	end
	if not candidate then
		candidate = tryPrimary(nil)
	end
	if candidate then
		found[#found + 1] = candidate
	end
	-- Secondary: Lichess cached Stockfish cloud evaluation, often very deep.
	local data = decodeJson(fetchBody("https://lichess.org/api/cloud-eval?fen=" .. encoded .. "&multiPv=1") or "")
	if data and typeof(data.pvs) == "table" and data.pvs[1] and typeof(data.pvs[1].moves) == "string" then
		local firstMove = data.pvs[1].moves:match("%S+")
		local eval = nil
		if data.pvs[1].cp then
			eval = data.pvs[1].cp / 100
		elseif data.pvs[1].mate then
			eval = "#" .. tostring(data.pvs[1].mate)
		end
		if firstMove then
			found[#found + 1] = {
				coord = firstMove,
				eval = eval,
				source = "Stockfish Cloud (Lichess)",
				depth = tonumber(data.depth) or 0,
			}
		end
	end
	-- Prefer whichever provider completed the deepest search.
	table.sort(found, function(a, b)
		return (a.depth or 0) > (b.depth or 0)
	end)
	return found
end

-- Convert a UCI coordinate move into a legal move object.
local function moveFromCoordinate(coord, state)
	local from = coordToIndex(coord:sub(1, 2))
	local to = coordToIndex(coord:sub(3, 4))
	if not (from and to) then
		return nil
	end
	local promoChar = coord:sub(5, 5):lower()
	local promoKind = promoChar ~= "" and SINGLE_LETTER_TYPES[promoChar] or nil
	local fallback = nil
	for _, move in ipairs(Engine.legalMoves(state)) do
		if move.from == from and move.to == to then
			if promoKind and move.promo == promoKind then
				return move
			end
			if not promoKind and not move.promo then
				return move
			end
			if not fallback or move.promo == 5 then
				fallback = move
			end
		end
	end
	return fallback
end

-- Board detection and interaction.
local Board = {
	ready = false,
	mode = nil,
	named = {},
	grid = {},
	gridIndex = {},
	orientation = nil,
	playerColor = nil,
}

local function entryKindOf(inst)
	if inst:IsA("BasePart") then
		return "part"
	elseif inst:IsA("Model") then
		return "model"
	end
	return "gui"
end

-- Read the piece code displayed by one square object.
local function readPiece(entry)
	local obj = entry.obj
	if Config.readPiece then
		local ok, raw = pcall(Config.readPiece, obj)
		if ok and raw then
			local code = normalizePiece(raw)
			if code then
				return code
			end
		end
	end
	for _, attribute in ipairs({ "Piece", "piece", "PieceType", "Type", "ChessPiece" }) do
		local ok, value = pcall(function()
			return obj:GetAttribute(attribute)
		end)
		if ok and value ~= nil then
			local code = normalizePiece(tostring(value))
			if code then
				return code
			end
		end
	end
	local texts = {}
	if obj:IsA("GuiObject") and typeof(obj.Text) == "string" and obj.Text ~= "" then
		texts[#texts + 1] = obj.Text
	end
	for _, child in ipairs(obj:GetChildren()) do
		if (child:IsA("TextLabel") or child:IsA("TextButton")) and child.Text ~= "" then
			texts[#texts + 1] = child.Text
		end
		if child:IsA("ImageLabel") and Config.imageMap then
			local key = tostring(child.ImageRectOffset)
			local mapped = Config.imageMap[key]
				or Config.imageMap[tostring(child.ImageRectOffset.X) .. "," .. tostring(child.ImageRectOffset.Y)]
			if mapped then
				texts[#texts + 1] = tostring(mapped)
			end
		end
		if child:IsA("BasePart") or child:IsA("Model") or child:IsA("Folder") or child:IsA("TextLabel") or child:IsA("ImageLabel") then
			texts[#texts + 1] = child.Name
		end
	end
	texts[#texts + 1] = obj.Name
	for _, text in ipairs(texts) do
		local code = normalizePiece(text)
		if code then
			return code
		end
	end
	local colorHint = nil
	for _, attribute in ipairs({ "Color", "Team", "Side" }) do
		local ok, value = pcall(function()
			return obj:GetAttribute(attribute)
		end)
		if ok and value ~= nil then
			colorHint = findColor(tostring(value))
			if colorHint then
				break
			end
		end
	end
	if colorHint then
		for _, text in ipairs(texts) do
			local kind = findType(text)
			if kind then
				return colorHint == 0 and kind or kind + 6
			end
		end
	end
	return 0
end

local function guiCenter(obj)
	return obj.AbsolutePosition + obj.AbsoluteSize * 0.5
end

local function partCenter(obj)
	local camera = workspaceService.CurrentCamera
	if not camera then
		return Vector2.new(-1000, -1000)
	end
	local viewport = camera:WorldToViewportPoint(obj.Position)
	return Vector2.new(viewport.X, viewport.Y)
end

local function clusterAxis(items, posFn)
	if #items == 0 then
		return {}
	end
	local sorted = {}
	for _, item in ipairs(items) do
		sorted[#sorted + 1] = item
	end
	table.sort(sorted, function(a, b)
		return posFn(a) < posFn(b)
	end)
	local gaps = {}
	for i = 2, #sorted do
		gaps[#gaps + 1] = posFn(sorted[i]) - posFn(sorted[i - 1])
	end
	table.sort(gaps)
	local medianGap = gaps[math.max(1, math.floor(#gaps / 2))] or 0
	local threshold = math.max(medianGap * 3, 2)
	local groups = {}
	local current = { sorted[1] }
	local currentEnd = posFn(sorted[1])
	for i = 2, #sorted do
		local value = posFn(sorted[i])
		if value - currentEnd > threshold then
			groups[#groups + 1] = current
			current = { sorted[i] }
		else
			current[#current + 1] = sorted[i]
		end
		currentEnd = value
	end
	groups[#groups + 1] = current
	return groups
end

local function buildGrid(items, centerFn)
	if #items < 64 then
		return nil
	end
	local rowGroups = clusterAxis(items, function(item)
		return centerFn(item).Y
	end)
	local colGroups = clusterAxis(items, function(item)
		return centerFn(item).X
	end)
	if #rowGroups ~= 8 or #colGroups ~= 8 then
		return nil
	end
	local rowOf, colOf = {}, {}
	for rowIndex, group in ipairs(rowGroups) do
		for _, item in ipairs(group) do
			rowOf[item] = rowIndex - 1
		end
	end
	for colIndex, group in ipairs(colGroups) do
		for _, item in ipairs(group) do
			colOf[item] = colIndex - 1
		end
	end
	local grid, seen = {}, {}
	for _, item in ipairs(items) do
		local row, col = rowOf[item], colOf[item]
		if row == nil or col == nil or seen[row * 8 + col] then
			return nil
		end
		seen[row * 8 + col] = true
		grid[#grid + 1] = { obj = item, kind = entryKindOf(item), row = row, col = col }
	end
	if #grid ~= 64 then
		return nil
	end
	return grid
end

local function gridRawPieces(grid)
	local raw = {}
	for _, entry in ipairs(grid) do
		raw[#raw + 1] = readPiece(entry)
	end
	return raw
end

local function resolveOrientation(grid, raw)
	if Config.orientation ~= "auto" then
		return Config.orientation
	end
	local whiteRow, blackRow = nil, nil
	for i, entry in ipairs(grid) do
		if raw[i] == 6 then
			whiteRow = entry.row
		elseif raw[i] == 12 then
			blackRow = entry.row
		end
	end
	if whiteRow == 7 then
		return "normal"
	end
	if blackRow == 7 then
		return "flipped"
	end
	if whiteRow and blackRow then
		return whiteRow > blackRow and "normal" or "flipped"
	end
	return "normal"
end

local function entryFor(coord)
	if Board.mode == "named" then
		return Board.named[coord]
	end
	return Board.gridIndex[coord]
end

local function entryScreenY(entry)
	local obj = entry.obj
	if entry.kind == "gui" then
		return guiCenter(obj).Y
	end
	return partCenter(obj).Y
end

local function detectNamed()
	local groups = {}
	local function addInstance(inst, coord)
		local levels = { inst.Parent, inst.Parent and inst.Parent.Parent, inst.Parent and inst.Parent.Parent and inst.Parent.Parent.Parent }
		for _, ancestor in ipairs(levels) do
			if ancestor then
				groups[ancestor] = groups[ancestor] or {}
				local map = groups[ancestor]
				local existing = map[coord]
				local exact = inst.Name:lower() == coord
				if not existing or (exact and existing.exact ~= true) then
					map[coord] = { obj = inst, exact = exact }
				end
			end
		end
	end
	for _, container in ipairs({ playerGui, workspaceService, coreGuiService }) do
		for _, inst in ipairs(container:GetDescendants()) do
			if inst:IsA("GuiObject") or inst:IsA("BasePart") or inst:IsA("Model") then
				local lowered = inst.Name:lower()
				local coord = lowered:match("^([a-h][1-8])$") or lowered:match("([a-h][1-8])$")
				if coord then
					addInstance(inst, coord)
				end
			end
		end
	end
	local best, bestCount = nil, 0
	for _, map in pairs(groups) do
		local count = 0
		for _ in pairs(map) do
			count += 1
		end
		if count == 64 and count > bestCount then
			best = map
			bestCount = count
		end
	end
	if not best then
		return false
	end
	Board.named = {}
	for coord, entry in pairs(best) do
		Board.named[coord] = { obj = entry.obj, kind = entryKindOf(entry.obj), coord = coord }
	end
	Board.mode = "named"
	return true
end

local function detectGuiGrid()
	local byParent = {}
	for _, inst in ipairs(playerGui:GetDescendants()) do
		if inst:IsA("GuiButton") and inst.AbsoluteSize.X > 0 and inst.AbsoluteSize.Y > 0 then
			local parent = inst.Parent
			if parent then
				byParent[parent] = byParent[parent] or {}
				local list = byParent[parent]
				list[#list + 1] = inst
				local grand = parent.Parent
				if grand then
					byParent[grand] = byParent[grand] or {}
					local grandList = byParent[grand]
					grandList[#grandList + 1] = inst
				end
			end
		end
	end
	local candidates = {}
	for _, list in pairs(byParent) do
		if #list >= 64 then
			candidates[#candidates + 1] = list
		end
	end
	table.sort(candidates, function(a, b)
		return #a > #b
	end)
	for _, list in ipairs(candidates) do
		local grid = buildGrid(list, guiCenter)
		if grid then
			local raw = gridRawPieces(grid)
			local kings = 0
			for _, code in ipairs(raw) do
				if code == 6 or code == 12 then
					kings += 1
				end
			end
			if kings == 2 then
				Board.grid = grid
				Board.mode = "grid"
				return true
			end
		end
	end
	return false
end

local function detectPartGrid()
	local byParent = {}
	for _, inst in ipairs(workspaceService:GetDescendants()) do
		if inst:IsA("BasePart") and inst.Size.X > 0 then
			local parent = inst.Parent
			if parent then
				byParent[parent] = byParent[parent] or {}
				local list = byParent[parent]
				list[#list + 1] = inst
			end
		end
	end
	local candidates = {}
	for _, list in pairs(byParent) do
		if #list >= 64 then
			candidates[#candidates + 1] = list
		end
	end
	table.sort(candidates, function(a, b)
		return #a > #b
	end)
	for _, list in ipairs(candidates) do
		local grid = buildGrid(list, partCenter)
		if grid then
			local raw = gridRawPieces(grid)
			local kings = 0
			for _, code in ipairs(raw) do
				if code == 6 or code == 12 then
					kings += 1
				end
			end
			if kings == 2 then
				Board.grid = grid
				Board.mode = "grid"
				return true
			end
		end
	end
	return false
end

local function rebuildGridIndex()
	Board.gridIndex = {}
	if not Board.orientation then
		return
	end
	for _, entry in ipairs(Board.grid) do
		local file, rank
		if Board.orientation == "normal" then
			file = entry.col + 1
			rank = 8 - entry.row
		else
			file = 8 - entry.col
			rank = entry.row + 1
		end
		Board.gridIndex[string.char(96 + file) .. tostring(rank)] = entry
	end
end

function Board.detect()
	local ok, result = pcall(function()
		if detectNamed() then
			return true
		end
		if detectGuiGrid() then
			return true
		end
		return detectPartGrid()
	end)
	if not ok then
		warn("[RoChess] detection error: " .. tostring(result))
		return false
	end
	return result
end

function Board.stillValid()
	if not Board.ready then
		return false
	end
	if Board.mode == "named" then
		for _, entry in pairs(Board.named) do
			if not entry.obj.Parent then
				return false
			end
		end
		return true
	end
	for _, entry in ipairs(Board.grid) do
		if not entry.obj.Parent then
			return false
		end
	end
	return true
end

function Board.resolveColorFromText(text)
	if Config.myColor ~= "auto" then
		Board.playerColor = Config.myColor == "b" and 1 or 0
		return
	end
	local whiteKing, blackKing = nil, nil
	for i = 1, 64 do
		local code = CHAR_TO_PIECE[text:sub(i, i)]
		if code == 6 then whiteKing = i end
		if code == 12 then blackKing = i end
	end
	if whiteKing and blackKing then
		-- Compare king screen positions: the king closer to the bottom is our side.
		local whiteEntry = entryFor(squareName(whiteKing))
		local blackEntry = entryFor(squareName(blackKing))
		if whiteEntry and blackEntry then
			Board.playerColor = entryScreenY(whiteEntry) > entryScreenY(blackEntry) and 0 or 1
		else
			Board.playerColor = 0
		end
	else
		Board.playerColor = 0
	end
	print("[RoChess] playing as " .. (Board.playerColor == 0 and "White" or "Black"))
end

-- Read the current position into a 64 char string.
function Board.read()
	if Board.mode == "named" then
		local chars = table.create(64)
		for i = 1, 64 do
			local coord = string.char(96 + fileOf(i)) .. tostring(rankOf(i))
			local entry = Board.named[coord]
			chars[i] = PIECE_TO_CHAR[entry and readPiece(entry) or 0]
		end
		local text = table.concat(chars)
		if not Board.playerColor then
			Board.resolveColorFromText(text)
		end
		return text
	end
	local raw = gridRawPieces(Board.grid)
	if not Board.orientation then
		Board.orientation = resolveOrientation(Board.grid, raw)
		rebuildGridIndex()
		print("[RoChess] orientation: " .. Board.orientation)
	end
	if not Board.playerColor then
		if Config.myColor ~= "auto" then
			Board.playerColor = Config.myColor == "b" and 1 or 0
		else
			Board.playerColor = Board.orientation == "flipped" and 1 or 0
		end
		print("[RoChess] playing as " .. (Board.playerColor == 0 and "White" or "Black"))
	end
	-- Map each grid entry into a row/col slot before converting to board order.
	local bySlot = {}
	for index, entry in ipairs(Board.grid) do
		bySlot[entry.row * 8 + entry.col] = raw[index]
	end
	local chars = table.create(64)
	for i = 1, 64 do
		local file, rank = fileOf(i), rankOf(i)
		local row, col
		if Board.orientation == "normal" then
			row, col = 8 - rank, file - 1
		else
			row, col = rank - 1, 8 - file
		end
		chars[i] = PIECE_TO_CHAR[bySlot[row * 8 + col] or 0]
	end
	return table.concat(chars)
end

local function fireGuiObject(button)
	local ok, hasClick = pcall(function()
		return #getconnections(button.MouseButton1Click) > 0
	end)
	if ok and hasClick then
		local fired = pcall(firesignal, button.MouseButton1Click)
		if fired then
			return true
		end
	end
	-- Synthesized input fallback for executors without firesignal (mobile safe).
	local center = guiCenter(button)
	if center.X > 0 and center.Y > 0 then
		local inset = guiService:GetGuiInset()
		local clicked = pcall(function()
			virtualInputService:SendMouseButtonEvent(center.X + inset.X, center.Y + inset.Y, 0, true, game, 1)
			task.wait(0.05)
			virtualInputService:SendMouseButtonEvent(center.X + inset.X, center.Y + inset.Y, 0, false, game, 1)
		end)
		return clicked
	end
	return false
end

local function clickEntry(entry)
	if not entry or not entry.obj or not entry.obj.Parent then
		return false
	end
	local obj = entry.obj
	if entry.kind == "gui" then
		return fireGuiObject(obj)
	end
	local part = nil
	if obj:IsA("BasePart") then
		part = obj
	elseif obj:IsA("Model") then
		part = obj.PrimaryPart or obj:FindFirstChildWhichIsA("BasePart", true)
	end
	if part then
		local detector = part:FindFirstChildOfClass("ClickDetector") or obj:FindFirstChildOfClass("ClickDetector")
		if detector then
			local fired = pcall(fireclickdetector, detector)
			if fired then
				return true
			end
		end
		local camera = workspaceService.CurrentCamera
		if camera then
			local viewport, onScreen = camera:WorldToViewportPoint(part.Position)
			if onScreen then
				local inset = guiService:GetGuiInset()
				local clicked = pcall(function()
					virtualInputService:SendMouseButtonEvent(viewport.X + inset.X, viewport.Y + inset.Y, 0, true, game, 1)
					task.wait(0.05)
					virtualInputService:SendMouseButtonEvent(viewport.X + inset.X, viewport.Y + inset.Y, 0, false, game, 1)
				end)
				return clicked
			end
		end
	end
	return false
end

local function findPromotionButton()
	local promote = Config.promote:lower()
	for _, inst in ipairs(playerGui:GetDescendants()) do
		if inst:IsA("GuiButton") and inst.Visible and inst.AbsoluteSize.X > 0 then
			local node, relevant = inst, false
			for _ = 1, 4 do
				if not node then
					break
				end
				if node.Name:lower():find("promo", 1, true) then
					relevant = true
					break
				end
				node = node.Parent
			end
			if relevant then
				local text = (typeof(inst.Text) == "string" and inst.Text or "") .. inst.Name
				local kind = findType(text)
				local wanted = LETTER_TO_TYPE[promote:upper()] or 5
				if kind == wanted or text:find("♕", 1, true) or text:find("♛", 1, true) then
					return inst
				end
			end
		end
	end
	return nil
end

-- Execute a computed move by clicking from/to squares.
function Board.playMove(move)
	local fromEntry = entryFor(squareName(move.from))
	local toEntry = entryFor(squareName(move.to))
	if not (fromEntry and toEntry) then
		return false
	end
	if not clickEntry(fromEntry) then
		return false
	end
	task.wait(Config.moveDelay)
	if not clickEntry(toEntry) then
		return false
	end
	if move.promo then
		task.wait(0.3)
		local button = findPromotionButton()
		if button then
			fireGuiObject(button)
		end
	end
	return true
end

-- Rayfield UI shell, mounted during initialization.
local ui = {
	rayfield = nil,
	statusParagraph = nil,
	infoParagraph = nil,
	autoplayToggle = nil,
	hintsToggle = nil,
}

function ui.setStatus(text)
	if ui.statusParagraph then
		pcall(function()
			ui.statusParagraph:Set({ Title = "Status", Content = text })
		end)
	else
		print("[RoChess] " .. text)
	end
end

function ui.setInfo(text)
	if ui.infoParagraph then
		pcall(function()
			ui.infoParagraph:Set({ Title = "Engine", Content = text })
		end)
	else
		print("[RoChess] " .. text)
	end
end

-- Autoplay state machine (declared before HintUi, whose show() reads it).
local Controller = {
	running = true,
	mode = "boot",
	lastBoard = "",
	ep = nil,
	failed = {},
	computed = nil,
	confirmTicks = 0,
	confirmStarted = 0,
	pendingPos = nil,
	pendingTicks = 0,
	cooldownUntil = 0,
	lastDetect = 0,
	lastKingWarn = 0,
	autoplayOn = Config.autoplay,
	hintsOn = Config.hints,
	connections = {},
}

-- Track rejected moves; back off instead of hammering when too many pile up.
local function markFailed(move)
	Controller.failed[moveKey(move)] = true
	local count = 0
	for _ in pairs(Controller.failed) do
		count += 1
	end
	if count >= 6 then
		Controller.cooldownUntil = os.clock() + 8
		warn("[RoChess] too many rejected moves, backing off for 8s")
	end
end

-- Move highlight decorations.
local HintUi = {
	decorations = {},
}

function HintUi.clearDecorations()
	for _, decoration in ipairs(HintUi.decorations) do
		pcall(function()
			decoration:Destroy()
		end)
	end
	HintUi.decorations = {}
end

function HintUi.show(fromCoord, toCoord, san, score)
	HintUi.clearDecorations()
	for _, coord in ipairs({ fromCoord, toCoord }) do
		local entry = entryFor(coord)
		if entry then
			local obj = entry.obj
			if entry.kind == "gui" then
				local stroke = Instance.new("UIStroke")
				stroke.Color = Color3.fromRGB(80, 255, 120)
				stroke.Thickness = 3
				stroke.Parent = obj
				HintUi.decorations[#HintUi.decorations + 1] = stroke
			else
				local highlight = Instance.new("Highlight")
				highlight.FillColor = Color3.fromRGB(80, 255, 120)
				highlight.FillTransparency = 0.7
				highlight.OutlineColor = Color3.fromRGB(255, 255, 255)
				highlight.Adornee = obj
				highlight.Parent = obj
				HintUi.decorations[#HintUi.decorations + 1] = highlight
			end
		end
	end
	if typeof(score) == "number" then
		ui.setStatus(string.format("%s | best %s (%+.2f)", Controller.autoplayOn and "Autoplay ON" or "Hints", san, score))
	else
		ui.setStatus((Controller.autoplayOn and "Autoplay ON" or "Hints") .. " | best " .. san)
	end
end

local function inferEp(oldPos, newPos, moverColor)
	local diffs = {}
	for i = 1, 64 do
		local before, after = oldPos:sub(i, i), newPos:sub(i, i)
		if before ~= after then
			diffs[#diffs + 1] = { index = i, before = before, after = after }
		end
	end
	if #diffs ~= 2 then
		return nil
	end
	local pawnChar = moverColor == 0 and "P" or "p"
	local source, destination = nil, nil
	for _, diff in ipairs(diffs) do
		if diff.before == pawnChar and diff.after == "." then
			source = diff.index
		elseif diff.before == "." and diff.after == pawnChar then
			destination = diff.index
		end
	end
	if source and destination and math.abs(rankOf(destination) - rankOf(source)) == 2 then
		return math.floor((source + destination) / 2)
	end
	return nil
end

local function describeDiff(oldPos, newPos)
	local parts = {}
	for i = 1, 64 do
		local before, after = oldPos:sub(i, i), newPos:sub(i, i)
		if before ~= after then
			parts[#parts + 1] = squareName(i) .. ":" .. before .. "->" .. after
		end
	end
	return table.concat(parts, " ")
end

local function updateStatus()
	if Controller.mode == "our_turn" then
		ui.setStatus((Controller.autoplayOn and "Autoplay ON" or "Hints ON") .. " | thinking...")
	elseif Controller.mode == "confirm" then
		ui.setStatus((Controller.autoplayOn and "Autoplay ON" or "Hints ON") .. " | move sent...")
	elseif Controller.mode == "wait" then
		ui.setStatus((Controller.autoplayOn and "Autoplay ON" or "Hints ON") .. " | waiting for opponent...")
	elseif Controller.mode == "idle" then
		ui.setStatus("Game over / no moves")
	end
end

local function enterOurTurn()
	Controller.mode = "our_turn"
	Controller.computed = nil
	Controller.pendingPos = nil
	Controller.pendingTicks = 0
	updateStatus()
end

local function handlePositionChange(oldPos, newPos)
	if Controller.mode == "confirm" then
		local expected = Controller.computed and Controller.computed.expected
		local timedOut = os.clock() - (Controller.confirmStarted or 0) > 10

		-- Clean confirmation: the board shows exactly our move.
		if expected and newPos == expected then
			Controller.failed = {}
			Controller.lastBoard = newPos
			Controller.pendingPos = nil
			Controller.pendingTicks = 0
			Controller.mode = "wait"
			HintUi.clearDecorations()
			updateStatus()
			return
		end

		-- Changed but not our result: animation frame or a very fast opponent reply.
		if not timedOut then
			if Controller.pendingPos ~= newPos then
				Controller.pendingPos = newPos
				Controller.pendingTicks = 0
				return
			end
			Controller.pendingTicks += 1
			if Controller.pendingTicks < 3 then
				return
			end
		end

		-- Held long enough (or timed out): treat the position as having moved on.
		Controller.failed = {}
		Controller.lastBoard = newPos
		Controller.pendingPos = nil
		Controller.pendingTicks = 0
		if expected then
			Controller.ep = inferEp(expected, newPos, 1 - (Board.playerColor or 0))
			HintUi.clearDecorations()
			enterOurTurn()
		else
			Controller.mode = "wait"
			HintUi.clearDecorations()
			updateStatus()
		end
		return
	end
	if Controller.mode == "wait" then
		Controller.ep = inferEp(oldPos, newPos, 1 - (Board.playerColor or 0))
		Controller.failed = {}
		Controller.cooldownUntil = 0
		Controller.lastBoard = newPos
		print("[RoChess] opponent moved: " .. describeDiff(oldPos, newPos))
		enterOurTurn()
		return
	end
	if Controller.mode == "our_turn" or Controller.mode == "hinted" then
		Controller.ep = nil
		Controller.failed = {}
		Controller.cooldownUntil = 0
		Controller.computed = nil
		Controller.lastBoard = newPos
		HintUi.clearDecorations()
		Controller.mode = "wait"
		updateStatus()
		return
	end
	Controller.lastBoard = newPos
end

-- Query the configured engine and store the result.
local function runOurTurn(pos, force)
	if not (force or Controller.hintsOn or Controller.autoplayOn) then
		return
	end
	-- Back off after repeated rejections; "Hint Now" clears it.
	if Controller.cooldownUntil > os.clock() then
		if force then
			Controller.cooldownUntil = 0
		else
			return
		end
	end
	if Controller.computed then
		if Controller.autoplayOn then
			local computed = Controller.computed
			print("[RoChess] playing " .. computed.san)
			if Board.playMove(computed.move) then
				Controller.mode = "confirm"
				Controller.confirmTicks = 0
				Controller.confirmStarted = os.clock()
				Controller.pendingPos = nil
				Controller.pendingTicks = 0
			else
				markFailed(computed.move)
				Controller.computed = nil
				enterOurTurn()
			end
		end
		return
	end
	if not hasKings(pos) then
		if os.clock() - Controller.lastKingWarn > 4 then
			Controller.lastKingWarn = os.clock()
			warn("[RoChess] position has no kings, waiting. board: " .. pos)
		end
		return
	end
	local state = Engine.stateFromBoard(pos, Board.playerColor or 0, Controller.ep)
	if #Engine.legalMoves(state) == 0 then
		if Engine.inCheck(state, state.turn) then
			print("[RoChess] checkmate against us.")
		else
			print("[RoChess] stalemate / no legal moves.")
		end
		Controller.mode = "idle"
		updateStatus()
		return
	end
	ui.setStatus((Controller.autoplayOn and "Autoplay ON" or "Thinking") .. " | querying " .. Config.engine .. "...")
	local move, evalValue, source = nil, nil, nil
	if Config.engine == "Stockfish (Cloud)" then
		local fen = boardToFen(pos, state.turn, Controller.ep)
		for _, candidate in ipairs(Stockfish.candidates(fen, Config.stockfishDepth)) do
			local parsed = moveFromCoordinate(candidate.coord, state)
			if parsed and not Controller.failed[moveKey(parsed)] then
				move = parsed
				evalValue = candidate.eval
				source = candidate.source
				if typeof(evalValue) == "number" and Board.playerColor == 1 then
					evalValue = -evalValue
				end
				break
			end
		end
		if not move then
			warn("[RoChess] cloud move unavailable, built-in fallback")
		end
	end
	if not move then
		local score
		move, score = Engine.bestMove(state, Config.builtinDepth, Config.timeLimit, Controller.failed)
		evalValue = score and (score / 100) or nil
		source = "Built-in d" .. tostring(Config.builtinDepth)
	end
	if not move then
		Controller.mode = "idle"
		updateStatus()
		return
	end
	local san = Engine.toSAN(state, move)
	Controller.computed = {
		move = move,
		san = san,
		eval = evalValue,
		source = source,
		expected = stateToText(makeMove(state, move)),
	}
	local evalText = "?"
	if typeof(evalValue) == "number" then
		evalText = string.format("%+.2f", evalValue)
	elseif typeof(evalValue) == "string" then
		evalText = evalValue
	end
	print("[RoChess] " .. source .. " best: " .. san .. " eval " .. evalText)
	ui.setInfo(source .. " | " .. san .. " | eval " .. evalText)
	if Controller.hintsOn or force then
		HintUi.show(squareName(move.from), squareName(move.to), san, evalValue)
	end
	if Controller.autoplayOn then
		print("[RoChess] playing " .. san)
		if Board.playMove(move) then
			Controller.mode = "confirm"
			Controller.confirmTicks = 0
			Controller.confirmStarted = os.clock()
			Controller.pendingPos = nil
			Controller.pendingTicks = 0
		else
			markFailed(move)
			Controller.computed = nil
			enterOurTurn()
		end
	end
end

-- One tick of the control loop, isolated so a single error cannot kill the bot.
local function mainTick()
	if not Board.ready then
		if os.clock() - Controller.lastDetect > 1.5 then
			Controller.lastDetect = os.clock()
			if Board.detect() then
				Board.ready = true
				local pos = Board.read()
				print("[RoChess] board detected: " .. pos)
				Controller.lastBoard = pos
				Controller.pendingPos = nil
				Controller.pendingTicks = 0
				Controller.mode = (Board.playerColor or 0) == 0 and "our_turn" or "wait"
				updateStatus()
			end
		end
		return
	end
	if not Board.stillValid() then
		Board.ready = false
		Board.mode = nil
		Board.orientation = nil
		Board.playerColor = nil
		Board.named = {}
		Board.grid = {}
		Board.gridIndex = {}
		Controller.pendingPos = nil
		Controller.pendingTicks = 0
		HintUi.clearDecorations()
		return
	end
	local pos = Board.read()
	if pos ~= Controller.lastBoard then
		handlePositionChange(Controller.lastBoard, pos)
	elseif Controller.mode == "confirm" then
		Controller.confirmTicks += 1
		if Controller.confirmTicks > 12 then
			local computed = Controller.computed
			if computed then
				markFailed(computed.move)
			end
			warn("[RoChess] move not registered, recomputing")
			Controller.computed = nil
			Controller.pendingPos = nil
			Controller.pendingTicks = 0
			enterOurTurn()
		end
	end
	if Controller.mode == "our_turn" then
		runOurTurn(pos, false)
	end
end

local function mainLoop()
	while Controller.running do
		task.wait(0.3)
		local ok, err = pcall(mainTick)
		if not ok then
			warn("[RoChess] loop error: " .. tostring(err))
		end
	end
end

-- Diagnostics dump for failed detection.
local function dumpStructure()
	local function summarize(container)
		local result = {}
		for _, child in ipairs(container:GetChildren()) do
			local entry = { class = child.ClassName, children = #child:GetChildren() }
			if child:IsA("GuiObject") then
				entry.size = tostring(child.AbsoluteSize)
				entry.text = typeof(child.Text) == "string" and child.Text or nil
			end
			result[child.Name] = entry
		end
		return result
	end
	local payload = {
		playerGui = summarize(playerGui),
		workspace = summarize(workspaceService),
		mode = Board.mode,
		orientation = Board.orientation,
	}
	if Data2Code then
		warn(Data2Code.Convert(payload, true))
	else
		for container, entries in pairs(payload) do
			if typeof(entries) == "table" then
				warn(tostring(container) .. ":")
				for name, entry in pairs(entries) do
					warn("  " .. tostring(name) .. " = " .. tostring(entry.class))
				end
			end
		end
	end
end

local function rescanBoard()
	Board.ready = false
	Board.mode = nil
	Board.orientation = nil
	Board.playerColor = nil
	Board.named = {}
	Board.grid = {}
	Board.gridIndex = {}
	Controller.lastBoard = ""
	Controller.mode = "boot"
	Controller.computed = nil
	Controller.failed = {}
	Controller.cooldownUntil = 0
	Controller.pendingPos = nil
	Controller.pendingTicks = 0
	HintUi.clearDecorations()
	ui.setStatus("Rescanning for board...")
end

local function requestHintNow()
	if not Board.ready then
		return
	end
	if Controller.mode ~= "our_turn" then
		ui.setStatus("Not your turn")
		return
	end
	Controller.computed = nil
	runOurTurn(Board.read(), true)
end

local function applyColorChoice(choice)
	local mapping = { Auto = "auto", White = "w", Black = "b" }
	Config.myColor = mapping[choice] or "auto"
	Board.playerColor = nil
	Board.orientation = nil
	Controller.failed = {}
	Controller.cooldownUntil = 0
	if Board.ready then
		local pos = Board.read()
		Controller.lastBoard = pos
		Controller.computed = nil
		Controller.mode = (Board.playerColor or 0) == 0 and "our_turn" or "wait"
		updateStatus()
	end
end

-- Public API.
local api = {
	config = Config,
	stop = function()
		Controller.running = false
		for _, connection in ipairs(Controller.connections) do
			pcall(function()
				connection:Disconnect()
			end)
		end
		HintUi.clearDecorations()
		if ui.rayfield then
			pcall(function()
				ui.rayfield:Destroy()
			end)
		end
		shared.Rochess = nil
		getgenv().Rochess = nil
	end,
	toggleAutoplay = function()
		Controller.autoplayOn = not Controller.autoplayOn
		if ui.autoplayToggle then
			pcall(function()
				ui.autoplayToggle:Set(Controller.autoplayOn)
			end)
		end
		updateStatus()
		print("[RoChess] autoplay " .. (Controller.autoplayOn and "ON" or "OFF"))
	end,
	toggleHints = function()
		Controller.hintsOn = not Controller.hintsOn
		if not Controller.hintsOn then
			HintUi.clearDecorations()
		end
		if ui.hintsToggle then
			pcall(function()
				ui.hintsToggle:Set(Controller.hintsOn)
			end)
		end
		print("[RoChess] hints " .. (Controller.hintsOn and "ON" or "OFF"))
	end,
	dump = dumpStructure,
	rescan = rescanBoard,
	hint = requestHintNow,
}

-- Build the Rayfield window and controls.
local function mountUi()
	local ok, rayfield = pcall(function()
		local body = fetchText("https://sirius.menu/rayfield")
		return loadstring(body)()
	end)
	if not ok or not rayfield then
		warn("[RoChess] Rayfield failed to load, console mode active: " .. tostring(rayfield))
		return
	end
	ui.rayfield = rayfield
	local function safeCall(fn, ...)
		local callOk, result = pcall(fn, ...)
		if not callOk then
			warn("[RoChess] ui element failed: " .. tostring(result))
		end
		return result
	end
	local window = safeCall(rayfield.CreateWindow, rayfield, {
		Name = "RoChess - Stockfish Bot",
		LoadingTitle = "RoChess",
		LoadingSubtitle = "Deep Stockfish autopilot",
		ConfigurationSaving = { Enabled = false },
		KeySystem = false,
	})
	if not window then
		return
	end
	local engineTab = safeCall(window.CreateTab, window, "Engine", "brain")
	if engineTab then
		ui.statusParagraph = safeCall(engineTab.CreateParagraph, engineTab, { Title = "Status", Content = "Loading..." })
		ui.infoParagraph = safeCall(engineTab.CreateParagraph, engineTab, { Title = "Engine", Content = "-" })
		ui.autoplayToggle = safeCall(engineTab.CreateToggle, engineTab, {
			Name = "Autoplay (F4)",
			CurrentValue = Config.autoplay,
			Callback = function(value)
				Controller.autoplayOn = value
				updateStatus()
			end,
		})
		ui.hintsToggle = safeCall(engineTab.CreateToggle, engineTab, {
			Name = "Hints (F5)",
			CurrentValue = Config.hints,
			Callback = function(value)
				Controller.hintsOn = value
				if not value then
					HintUi.clearDecorations()
				end
			end,
		})
		safeCall(engineTab.CreateDropdown, engineTab, {
			Name = "Engine",
			Options = { "Stockfish (Cloud)", "Built-in" },
			CurrentOption = { Config.engine },
			MultipleOptions = false,
			Callback = function(option)
				local selected = typeof(option) == "table" and option[1] or option
				if selected then
					Config.engine = selected
					Controller.computed = nil
					ui.setInfo("engine set to " .. selected)
				end
			end,
		})
		safeCall(engineTab.CreateSlider, engineTab, {
			Name = "Stockfish Depth",
			Range = { 20, 32 },
			Increment = 1,
			CurrentValue = Config.stockfishDepth,
			Callback = function(value)
				Config.stockfishDepth = value
				Controller.computed = nil
			end,
		})
		safeCall(engineTab.CreateSlider, engineTab, {
			Name = "Built-in Depth",
			Range = { 1, 7 },
			Increment = 1,
			CurrentValue = Config.builtinDepth,
			Callback = function(value)
				Config.builtinDepth = value
				Controller.computed = nil
			end,
		})
		safeCall(engineTab.CreateSlider, engineTab, {
			Name = "Search Time (s)",
			Range = { 1, 6 },
			Increment = 1,
			CurrentValue = Config.timeLimit,
			Callback = function(value)
				Config.timeLimit = value
				Controller.computed = nil
			end,
		})
		safeCall(engineTab.CreateButton, engineTab, {
			Name = "Hint Now",
			Callback = requestHintNow,
		})
		safeCall(engineTab.CreateButton, engineTab, {
			Name = "Unload",
			Callback = api.stop,
		})
	end
	local boardTab = safeCall(window.CreateTab, window, "Board", "grid-3x3")
	if boardTab then
		safeCall(boardTab.CreateDropdown, boardTab, {
			Name = "My Color",
			Options = { "Auto", "White", "Black" },
			CurrentOption = { "Auto" },
			MultipleOptions = false,
			Callback = function(option)
				local selected = typeof(option) == "table" and option[1] or option
				if selected then
					applyColorChoice(selected)
				end
			end,
		})
		safeCall(boardTab.CreateButton, boardTab, {
			Name = "Rescan Board",
			Callback = rescanBoard,
		})
		safeCall(boardTab.CreateButton, boardTab, {
			Name = "Dump Structure",
			Callback = dumpStructure,
		})
	end
	safeCall(rayfield.Notify, rayfield, {
		Title = "RoChess",
		Content = "Loaded - Stockfish d" .. tostring(Config.stockfishDepth) .. " ready. Use the toggles on mobile",
		Duration = 4,
	})
end

-- Error handler for initialization.
local function onInitializeError(error)
	warn("[RoChess] failed to initialize.")
	warn(error)
	warn(debug.traceback())
end

local function initializeScript()
	mountUi()
	Controller.connections[#Controller.connections + 1] = userInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return
		end
		if input.KeyCode == Config.toggleKey then
			api.toggleAutoplay()
		elseif input.KeyCode == Config.hintKey then
			api.toggleHints()
		end
	end)
	shared.Rochess = api
	getgenv().Rochess = api
	print("[RoChess] loaded. Use the UI toggles on mobile (F4/F5 with keyboard). API: getgenv().Rochess")
	task.spawn(mainLoop)
end

xpcall(initializeScript, onInitializeError)