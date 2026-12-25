--!native
-- RoChess v16 — verified game core + bulletproof UI (Rayfield with fallback)
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualInputManager = game:GetService("VirtualInputManager")

local player = Players.LocalPlayer
local getfenv_ = nil
pcall(function()
  if typeof(getfenv) == "function" then getfenv_ = getfenv(0) end
end)
local request_ = request or (getfenv_ and getfenv_.request) or (getfenv_ and getfenv_.syn and getfenv_.syn.request) or (getfenv_ and getfenv_.http_request)

pcall(function()
  local old = getgenv().Rochess
  if old and old.unload then old.unload() end
end)

local function loadUrl(url)
  local ok, src = pcall(function() return game:HttpGet(url, true) end)
  if ok and type(src) == "string" and src ~= "" then return src end
  if request_ then
    local ok2, res = pcall(request_, { Url = url, Method = "GET" })
    if ok2 and type(res) == "table" and type(res.Body) == "string" and res.Body ~= "" then return res.Body end
  end
  return nil
end

local Rayfield = nil

-- ===== helpers =====
local function enc(s)
  return (tostring(s or ""):gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function decodeJson(s)
  if type(s) ~= "string" or s == "" then return nil end
  local ok, v = pcall(function() return HttpService:JSONDecode(s) end)
  if ok then return v end
  return nil
end

local function firstToken(s)
  local t = tostring(s or ""):match("%S+")
  if not t or t == "0000" or t == "(none)" or t == "none" then return nil end
  return t
end

local function uciOf(s)
  local t = firstToken((tostring(s or "")):gsub("^bestmove%s*", ""))
  if not t then return nil end
  if #t == 5 then t = t:sub(1, 4) .. t:sub(5, 5):lower() end
  return t
end

local function isUci(m)
  return type(m) == "string" and m:match("^[a-h][1-8][a-h][1-8][qrbn]?$") ~= nil
end

local function trimPv(s, n)
  local out = {}
  for t in tostring(s or ""):gmatch("%S+") do
    out[#out + 1] = t
    if #out >= n then break end
  end
  return table.concat(out, " ")
end

local function pvText(v, n)
  if type(v) == "table" then return trimPv(table.concat(v, " "), n) end
  if type(v) == "string" then return trimPv(v, n) end
  return ""
end

local function toPawns(v)
  local n = tonumber(v)
  if not n then return nil end
  if n == math.floor(n) then return n / 100 end
  return n
end

local function fmtEval(v, mate, flip)
  if mate ~= nil and mate ~= "" then
    local a = tonumber(mate) or 0
    if flip then a = -a end
    return (a > 0 and "+" or "-") .. "#" .. math.abs(a)
  end
  if v == nil then return "?" end
  if flip then v = -v end
  return string.format("%+.2f", v)
end

local function timed(fn, sec)
  local box = { done = false }
  task.spawn(function()
    local ok, v = pcall(fn)
    box.v = ok and v or nil
    box.done = true
  end)
  local t0 = os.clock()
  while not box.done and os.clock() - t0 < sec do task.wait(0.03) end
  if not box.done then return nil end
  return box.v
end

local function postJson(url, obj)
  if not request_ then return nil end
  local ok, res = pcall(request_, {
    Url = url, Method = "POST",
    Headers = { ["Content-Type"] = "application/json", ["User-Agent"] = "RoChess/16" },
    Body = HttpService:JSONEncode(obj),
  })
  if not ok or type(res) ~= "table" or type(res.Body) ~= "string" then return nil end
  local code = tonumber(res.StatusCode)
  if code ~= nil and code ~= 200 then return nil end
  return res.Body
end

local function getUrl(url)
  if not request_ then return nil end
  local ok, res = pcall(request_, { Url = url, Method = "GET" })
  if not ok or type(res) ~= "table" or type(res.Body) ~= "string" then return nil end
  return res.Body
end

local function split(s)
  local p = {}
  for w in tostring(s or ""):gmatch("%S+") do p[#p + 1] = w end
  return p
end

local function boardMap(layout)
  local m, rank, file = {}, 8, 1
  for i = 1, #layout do
    local c = layout:sub(i, i)
    if c == "/" then rank, file = rank - 1, 1
    elseif c:match("%d") then file = file + tonumber(c)
    else m[string.char(96 + file) .. rank] = c; file = file + 1 end
  end
  return m
end

local function bookMove(fen, myColor)
  local p = split(fen)
  if #p < 6 then return nil end
  local full = tonumber(p[6]) or 1
  if full > 4 then return nil end
  local m = boardMap(p[1])
  if myColor == 1 then
    if full == 1 and m["e2"] == "P" and m["e4"] == nil then return "d2d4" end
    if full >= 2 and m["e7"] == "p" and m["g1"] == "N" then
      if m["d5"] == "p" and m["c2"] == "P" then return "c2c4" end
      return "g1f3"
    end
    return nil
  else
    if full == 1 then
      if m["d7"] == "p" and m["d4"] == "P" then return "d7d5" end
      if m["e7"] == "p" and m["e4"] == nil then return "e7e6" end
      return nil
    end
    if full == 2 then
      if m["d5"] == "p" and m["c4"] == "P" then return "d5c4" end
      if m["c7"] == "p" and m["c5"] == nil then return "c7c6" end
      return nil
    end
    return nil
  end
end

local PIECE_BY_IMG = {
  ["rbxassetid://108253639129512"] = "K",
  ["rbxassetid://128494764910602"] = "Q",
  ["rbxassetid://133288029788689"] = "R",
  ["rbxassetid://85269847273836"] = "B",
  ["rbxassetid://111025513068016"] = "N",
  ["rbxassetid://130108347060797"] = "P",
  ["rbxassetid://99364349373891"] = "k",
  ["rbxassetid://87797543393819"] = "q",
  ["rbxassetid://92908975354335"] = "r",
  ["rbxassetid://72796651173850"] = "b",
  ["rbxassetid://104573159846789"] = "n",
  ["rbxassetid://71167246324478"] = "p",
}

local Config = { readPiece = nil, imageMap = nil, myColor = nil }
local cfg = { Autoplay = false, Hints = false, Depth = 15, Think = 3 }

local statusSink = nil
local lastStatus = ""
local function status(msg)
  msg = tostring(msg)
  if msg == lastStatus then return end
  lastStatus = msg
  if statusSink then pcall(statusSink, msg) end
  print("[RoChess] " .. msg)
end

-- ===== shared state =====
local computed, awaitingPly, awaitingSince, sentPick, sentUci, sentFen
local failed, cooldowns, netFails = {}, {}, {}
local rejectedMoves = {}
local stallRounds = 0
local guiPending, lastConfirmTap = nil, 0
local pool, poolKey, lastFen, prevPieces
local hintFrames = {}
local mode, alive = nil, true

local PROVIDERS = { "lichess", "cdb", "aws", "chessapi", "v2" }

local function allProvidersFailed()
  for _, id in ipairs(PROVIDERS) do
    if not failed[id] then return false end
  end
  return true
end

-- ===== session path =====
local function getApp()
  local paths = {
    { "ChessClient", "App" },
    { "Chess", "Client", "App" },
    { "Chess", "App" },
  }
  for _, path in ipairs(paths) do
    local cur = ReplicatedStorage
    for i = 1, #path do
      cur = cur and cur:FindFirstChild(path[i])
    end
    if cur then
      local ok, m = pcall(require, cur)
      if ok and type(m) == "table" and m.onBoardMove then return m, m.session end
    end
  end
  return nil, nil
end

local function getLiveFen(session)
  if not session then return nil end
  local ok, fen = pcall(function()
    local e = session.engine
    if e and e.getFen then return e:getFen() end
    return nil
  end)
  if ok and type(fen) == "string" and fen:find(" ", 1, true) then return fen end
  return nil
end

local function myColorOf(session)
  local ok, c = pcall(function() return tonumber(session.myColor) end)
  if ok and (c == 1 or c == -1) then return c end
  return Config.myColor or 1
end

local function ourTurnIn(session)
  local ok, r = pcall(function()
    local t = session.isMyTurn
    if type(t) == "function" then return t(session) == true end
    if t ~= nil then return t == true end
    return nil
  end)
  if ok and r ~= nil then return r end
  local fen = getLiveFen(session)
  local mc = myColorOf(session)
  if fen then
    local turn = fen:match("%s([wb])%s")
    if turn then return (turn == "w") == (mc == 1) end
  end
  return false
end

-- ===== GUI path =====
local function findBoard()
  local roots = {}
  local pg = player:FindFirstChild("PlayerGui")
  if pg then roots[#roots + 1] = pg end
  pcall(function() roots[#roots + 1] = game:GetService("CoreGui") end)
  roots[#roots + 1] = ReplicatedStorage
  for _, r in ipairs(roots) do
    local ui = r:FindFirstChild("ChessUI")
    if ui then
      local root = ui:FindFirstChild("Root")
      local board = root and root:FindFirstChild("Board")
      if not board then board = ui:FindFirstChild("Board") end
      if board then return board end
    end
  end
  return nil
end

local function findSquares()
  local b = findBoard()
  return b and b:FindFirstChild("Squares")
end

local function sqIndex(coord)
  local f = coord:byte(1) - 96
  local r = tonumber(coord:sub(2, 2)) or 1
  return f + (r - 1) * 8
end

local function frameOf(boardIdx, orient)
  if orient == "b" then return 65 - boardIdx end
  return boardIdx
end

local function visToBoard(n, orient)
  if orient == "b" then return 65 - n end
  return n
end

local function readPieceFromImg(img)
  if Config.readPiece then
    local ok, r = pcall(Config.readPiece, img)
    if ok and type(r) == "string" and r ~= "" then return r end
  end
  local ok1, byImg = pcall(function() return PIECE_BY_IMG[tostring(img.Image or "")] end)
  if ok1 and byImg then return byImg end
  if Config.imageMap then
    local ok2, v = pcall(function()
      return Config.imageMap[tostring(img.ImageRectOffset.X) .. "," .. tostring(img.ImageRectOffset.Y)]
    end)
    if ok2 and type(v) == "string" and v ~= "" then return v end
  end
  local letter = tostring(img.Name or ""):match("([prnbqkPRNBQK])")
  if letter then return letter end
  return ""
end

local function scanVisual(board)
  local out = {}
  for i = 1, 64 do out[i] = "" end
  local squares = board:FindFirstChild("Squares")
  if not squares then return out, false end

  local centers, sqSize = {}, 60
  for n = 1, 64 do
    local fr = squares:FindFirstChild("S" .. n)
    if fr then
      local ap, as = fr.AbsolutePosition, fr.AbsoluteSize
      centers[n] = Vector2.new(ap.X + as.X / 2, ap.Y + as.Y / 2)
      sqSize = math.max(sqSize, as.X)
    end
  end

  local found = false
  local piecesFolder = board:FindFirstChild("Pieces")
  if piecesFolder then
    local ok, children = pcall(function() return piecesFolder:GetChildren() end)
    if ok then
      for _, p in ipairs(children) do
        if p:IsA("ImageLabel") and p.Visible then
          local piece = readPieceFromImg(p)
          if piece ~= "" then
            local ap, as = p.AbsolutePosition, p.AbsoluteSize
            local c = Vector2.new(ap.X + as.X / 2, ap.Y + as.Y / 2)
            local bestN, bestD = 0, math.huge
            for n = 1, 64 do
              if centers[n] then
                local d = (centers[n] - c).Magnitude
                if d < bestD then bestD, bestN = d, n end
              end
            end
            if bestN > 0 and bestD < sqSize * 0.75 then
              out[bestN] = piece
              found = true
            end
          end
        end
      end
    end
  end

  if not found then
    for n = 1, 64 do
      local fr = squares:FindFirstChild("S" .. n)
      if fr then
        local piece = ""
        if fr.GetAttribute then
          local okA, a = pcall(function() return fr:GetAttribute("Piece") end)
          if okA and type(a) == "string" and a ~= "" then piece = a end
        end
        if piece == "" then
          local sv = fr:FindFirstChild("Piece")
          if sv and sv:IsA("StringValue") and sv.Value ~= "" then piece = sv.Value end
        end
        if piece == "" then
          local img = fr:FindFirstChildOfClass("ImageLabel")
          if img and img.Visible then piece = readPieceFromImg(img) end
        end
        if piece ~= "" then
          out[n] = piece
          found = true
        end
      end
    end
  end

  return out, found
end

local function orientationFromVisual(vmap)
  for n = 1, 64 do
    if vmap[n] == "K" then
      local vn = math.floor((n - 1) / 8)
      return vn <= 3 and "w" or "b"
    end
  end
  return nil
end

local function detectOrientation(board, vmap)
  if vmap then
    local o = orientationFromVisual(vmap)
    if o then return o end
  end
  local squares = board:FindFirstChild("Squares")
  local s1 = squares and squares:FindFirstChild("S1")
  local s64 = squares and squares:FindFirstChild("S64")
  if s1 and s64 then
    if s1.AbsolutePosition.Y > s64.AbsolutePosition.Y then return "w" end
    if s64.AbsolutePosition.Y > s1.AbsolutePosition.Y then return "b" end
  end
  return "w"
end

local function inferEp(pieces)
  if not prevPieces then return "" end
  for i = 1, 64 do
    local p = pieces[i]
    if p ~= "" and prevPieces[i] == "" and (p == "P" or p == "p") then
      local file = ((i - 1) % 8) + 1
      local rank = math.ceil(i / 8)
      local isW = p == "P"
      local fromRank = isW and rank - 2 or rank + 2
      if fromRank >= 1 and fromRank <= 8 then
        local fromIdx = file + (fromRank - 1) * 8
        if prevPieces[fromIdx] == p then
          local epRank = isW and rank - 1 or rank + 1
          for _, df in ipairs({ -1, 1 }) do
            local nf = file + df
            if nf >= 1 and nf <= 8 then
              local np = pieces[nf + (epRank - 1) * 8]
              if (isW and np == "p") or ((not isW) and np == "P") then
                return string.char(96 + file) .. epRank
              end
            end
          end
        end
      end
    end
  end
  return ""
end

local function boardToFen(pieces, ep, turn)
  local ranks = {}
  for rank = 8, 1, -1 do
    local row, empty = {}, 0
    for file = 1, 8 do
      local p = pieces[file + (rank - 1) * 8]
      if p == "" then
        empty = empty + 1
      else
        if empty > 0 then row[#row + 1] = tostring(empty); empty = 0 end
        row[#row + 1] = p
      end
    end
    if empty > 0 then row[#row + 1] = tostring(empty) end
    ranks[#ranks + 1] = table.concat(row)
  end
  local c = {}
  if pieces[5] == "K" and pieces[8] == "R" then c[#c + 1] = "K" end
  if pieces[5] == "K" and pieces[1] == "R" then c[#c + 1] = "Q" end
  if pieces[61] == "k" and pieces[64] == "r" then c[#c + 1] = "k" end
  if pieces[61] == "k" and pieces[57] == "r" then c[#c + 1] = "q" end
  local castling = #c > 0 and table.concat(c) or "-"
  return table.concat(ranks, "/") .. " " .. turn .. " " .. castling .. " " .. (ep ~= "" and ep or "-") .. " 0 1"
end

local function fenToText(fen)
  local p = split(fen)
  if not p[1] then return "" end
  return (p[1]:gsub("/", "\n"))
end

local function shown(inst)
  local o = inst
  while o and o ~= game do
    if o:IsA("GuiObject") and o.Visible == false then return false end
    o = o.Parent
  end
  return true
end

local function scanTexts(root, visit, depth)
  depth = depth or 0
  if depth > 6 then return end
  local ok, children = pcall(function() return root:GetChildren() end)
  if not ok then return end
  for _, ch in ipairs(children) do
    if ch:IsA("TextLabel") or ch:IsA("TextButton") then
      local t = tostring(ch.Text or ""):lower()
      if t ~= "" and visit(ch, t) then return end
    end
    scanTexts(ch, visit, depth + 1)
  end
end

local function guiState()
  local pg = player:FindFirstChild("PlayerGui")
  if not pg then return nil end
  local ui = pg:FindFirstChild("ChessUI")
  local hasConfirm, hasTurn, hasWait = false, false, false
  local function visit(ch, t)
    if not shown(ch) then return false end
    if t:find("confirm", 1, true) then hasConfirm = true; return true end
    if t:find("your turn", 1, true) or t:find("your move", 1, true) then hasTurn = true end
    if t:find("waiting", 1, true) or t:find("opponent", 1, true) then hasWait = true end
    return false
  end
  if ui then scanTexts(ui, visit) end
  if not (hasConfirm or hasTurn or hasWait) then scanTexts(pg, visit) end
  if hasConfirm then return "confirm" end
  if hasTurn then return "turn" end
  if hasWait then return "wait" end
  return nil
end

local function centerOf(inst)
  local p, s = inst.AbsolutePosition, inst.AbsoluteSize
  return Vector2.new(p.X + s.X / 2, p.Y + s.Y / 2)
end

local function tap(pos)
  pcall(function() VirtualInputManager:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 1) end)
  task.wait(0.05)
  pcall(function() VirtualInputManager:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 1) end)
end

local function findButton(root, needle)
  local hit = nil
  local ok, children = pcall(function() return root:GetDescendants() end)
  if not ok then return nil end
  for _, ch in ipairs(children) do
    if (ch:IsA("TextButton") or ch:IsA("ImageButton")) and shown(ch) then
      local t = tostring(ch.Text or ""):lower() .. " " .. tostring(ch.Name or ""):lower()
      if t:find(needle, 1, true) then hit = ch; break end
    end
  end
  return hit
end

local function findConfirm()
  local pg = player:FindFirstChild("PlayerGui")
  if not pg then return nil end
  local ui = pg:FindFirstChild("ChessUI")
  if ui then
    local b = findButton(ui, "confirm")
    if b then return b end
  end
  return findButton(pg, "confirm")
end

local PROMO_NAME = { q = "queen", r = "rook", b = "bishop", n = "knight" }

local function findPromoBtn(root, promo)
  local full = PROMO_NAME[promo] or "queen"
  local needles = { full, "promo" .. promo, promo }
  for _, n in ipairs(needles) do
    local b = findButton(root, n)
    if b then return b end
  end
  return nil
end

local function clickPlay(mv, fen)
  local board = findBoard()
  local squares = board and board:FindFirstChild("Squares")
  if not board or not squares then return false end
  local orient = detectOrientation(board, nil)
  local function frame(coord)
    return squares:FindFirstChild("S" .. frameOf(sqIndex(coord), orient))
  end
  local sf = frame(mv:sub(1, 2))
  local st = frame(mv:sub(3, 4))
  if not sf or not st then return false end
  tap(centerOf(sf)); task.wait(0.45)
  tap(centerOf(st)); task.wait(0.45)
  local promo = mv:sub(5, 5)
  if promo ~= "" then
    local pg = player:FindFirstChild("PlayerGui")
    local ui = pg and pg:FindFirstChild("ChessUI")
    local btn = ui and findPromoBtn(ui, promo)
    if not btn and pg then btn = findPromoBtn(pg, promo) end
    if btn then tap(centerOf(btn)); task.wait(0.4) end
  end
  local cf = findConfirm()
  if cf then tap(centerOf(cf)); task.wait(0.4) end
  return true
end

-- ===== hints =====
local function clearHint()
  for _, f in ipairs(hintFrames) do pcall(function() f:Destroy() end) end
  hintFrames = {}
  pcall(function()
    local app = getApp()
    if app and app.board then app.board:setArrow("urochess", nil) end
  end)
end

local function drawHint(mv)
  if not cfg.Hints then clearHint() return end
  local board = findBoard()
  local squares = board and board:FindFirstChild("Squares")
  if not board or not squares then return end
  clearHint()

  local orient = detectOrientation(board, nil)
  local fromIdx = sqIndex(mv:sub(1, 2))
  local toIdx = sqIndex(mv:sub(3, 4))

  pcall(function()
    local app = getApp()
    if app and app.board then app.board:setArrow("urochess", fromIdx, toIdx) end
  end)

  local host = squares:FindFirstChild("Highlights") or squares
  local function mark(boardIdx, color)
    local sq = squares:FindFirstChild("S" .. frameOf(boardIdx, orient))
    if not sq then return end
    local f = Instance.new("Frame")
    f.Position = UDim2.fromOffset(
      sq.AbsolutePosition.X - host.AbsolutePosition.X,
      sq.AbsolutePosition.Y - host.AbsolutePosition.Y)
    f.Size = UDim2.fromOffset(sq.AbsoluteSize.X, sq.AbsoluteSize.Y)
    f.BackgroundColor3 = color
    f.BackgroundTransparency = 0.45
    f.BorderSizePixel = 0
    f.ZIndex = 50
    f.Parent = host
    hintFrames[#hintFrames + 1] = f
  end
  mark(fromIdx, Color3.fromRGB(80, 220, 255))
  mark(toIdx, Color3.fromRGB(120, 255, 160))
end

-- ===== failure accounting =====
local function netFail(id, now)
  netFails[id] = (netFails[id] or 0) + 1
  cooldowns[id] = now + math.min(30000, 10000 * netFails[id])
end

local function netOk(id)
  netFails[id] = 0
end

local function handleAnalyzeFail(cands)
  local now = os.clock() * 1000
  for _, c in ipairs(cands) do
    failed[c.id] = true
    rejectedMoves[c.mv] = true
    cooldowns[c.id] = now + 45000
  end
end

-- ===== unified engine core =====
local function gather(fen, d, budgetMs, now)
  if not fen or fen == "" then return {} end
  local out, deep = {}, false
  local t0 = os.clock()
  local hardMs = budgetMs + 700
  local function elapsed() return (os.clock() - t0) * 1000 end
  local function left() return budgetMs - elapsed() end
  local function hardLeft() return hardMs - elapsed() end
  local function may(need)
    return (not deep) and (left() > need or (#out == 0 and hardLeft() > 0))
  end
  local function share(cap)
    local room = math.min(left(), hardLeft())
    if room < 350 then room = 350 end
    return math.min(cap, room)
  end
  local function hot(id) return not (failed[id] or (cooldowns[id] and cooldowns[id] > now)) end
  local function offer(id, label, rank, dd, ev, mv, pvv)
    if not isUci(mv) or rejectedMoves[mv] then return end
    out[#out + 1] = { id = id, name = label, rank = rank, d = dd, eval = ev, mv = mv, pv = pvv }
    if dd >= 24 then deep = true end
  end
  local myColor = (fen:find(" w ", 1, true) and 1) or -1
  local budgetSec = math.floor(budgetMs / 1000)

  if may(0) and hot("lichess") then
    local body = timed(function()
      return getUrl("https://lichess.org/api/cloud-eval?fen=" .. enc(fen) .. "&multiPv=1")
    end, share(math.min(1200, budgetMs * 0.4)))
    if not body then
      netFail("lichess", now)
    else
      local j = decodeJson(body)
      if type(j) ~= "table" then
        netFail("lichess", now)
      elseif j.error then
        netFail("lichess", now)
      else
        local p = j.pvs and j.pvs[1]
        if p and type(p.moves) == "string" and p.moves ~= "" then
          local dd = tonumber(j.depth) or 0
          offer("lichess", "lichess d" .. dd, 1, dd,
            fmtEval(toPawns(p.cp), p.mate, myColor == -1),
            uciOf(p.moves), trimPv(p.moves, 8))
          netOk("lichess")
        else
          failed.lichess = true
        end
      end
    end
  end

  if may(200) and hot("cdb") then
    local body = timed(function()
      return getUrl("https://chessdb.cn/cdb.php?action=querypv&board=" .. enc(fen) .. "&json=1")
    end, share(math.min(1500, budgetMs * 0.5)))
    if not body then
      netFail("cdb", now)
    else
      local j = decodeJson(body)
      if type(j) ~= "table" then
        netFail("cdb", now)
      elseif j.status == "ok" and type(j.pv) == "table" and j.pv[1] then
        local dd = tonumber(j.depth) or 0
        offer("cdb", "chessdb d" .. dd, 2, dd,
          fmtEval(toPawns(j.score), nil, false),
          uciOf(j.pv[1]), trimPv(table.concat(j.pv, " "), 8))
        netOk("cdb")
      elseif j.status == "unknown" then
        failed.cdb = true
      else
        netFail("cdb", now)
      end
    end
  end

  if may(1400) and hot("aws") then
    local mtt = math.clamp(math.floor(left() - 700), 700, 3500)
    local body = timed(function()
      return postJson("https://engine.aws-prac-route53.com/v1",
        { fen = fen, depth = math.clamp(d + 5, 1, 20), maxThinkingTime = mtt, skillLevel = 20 })
    end, share(99999))
    if not body then
      netFail("aws", now)
    else
      local j = decodeJson(body)
      local mv, dd, ev, pv2, mate = nil, 0, nil, "", nil
      if type(j) == "table" then
        mv = uciOf(j.bestmove or j.move or j.moveUci)
        dd = tonumber(j.depth) or tonumber(j.d) or 0
        ev = toPawns(j.evaluation or j.eval or j.score or j.centipawns)
        mate = j.mate
        pv2 = pvText(j.continuation or j.pv or j.line or j.continuationArr, 8)
      end
      if mv then
        offer("aws", "aws d" .. dd, 3, dd, fmtEval(ev, mate, false), mv, pv2)
        netOk("aws")
      elseif type(j) == "table" and j.error then
        netFail("aws", now)
      elseif type(j) == "table" then
        failed.aws = true
      else
        netFail("aws", now)
      end
    end
  end

  if may(900) and hot("chessapi") then
    local dcap = math.max(1, math.min(math.min(16, 11 + budgetSec), d))
    local body = timed(function()
      return postJson("https://chess-api.com/v1",
        { fen = fen, depth = dcap, maxThinkingTime = 100 })
    end, share(99999))
    if not body then
      netFail("chessapi", now)
    else
      local j = decodeJson(body)
      local mv, dd, ev, pv2, mate = nil, dcap, nil, "", nil
      if type(j) == "table" then
        mv = uciOf(j.move)
        dd = tonumber(j.depth) or dcap
        local cp = tonumber(j.centipawns)
        ev = cp and (cp / 100) or tonumber(j.eval)
        mate = j.mate
        pv2 = pvText(j.continuationArr, 8)
      end
      if mv then
        offer("chessapi", "chess-api d" .. dd, 4, dd, fmtEval(ev, mate, false), mv, pv2)
        netOk("chessapi")
      elseif type(j) == "table" and j.error then
        netFail("chessapi", now)
      elseif type(j) == "table" then
        failed.chessapi = true
      else
        netFail("chessapi", now)
      end
    end
  end

  if may(1200) and hot("v2") then
    local vd = math.clamp(d, 1, 15)
    local body = timed(function()
      return getUrl("https://stockfish.online/api/s/v2.php?fen=" .. enc(fen) .. "&depth=" .. vd)
    end, share(99999))
    if not body then
      netFail("v2", now)
    else
      local j = decodeJson(body)
      local mv, ev, pv2, mate = nil, nil, "", nil
      if type(j) == "table" and j.success then
        mv = uciOf(j.bestmove)
        ev = tonumber(j.evaluation)
        mate = j.mate
        pv2 = trimPv(j.continuation or "", 8)
      end
      if mv then
        offer("v2", "stockfish d" .. vd, 5, vd, fmtEval(ev, mate, false), mv, pv2)
        netOk("v2")
      elseif type(j) == "table" and j.success == false then
        failed.v2 = true
      else
        netFail("v2", now)
      end
    end
  end

  table.sort(out, function(a, b)
    if a.d ~= b.d then return a.d > b.d end
    return a.rank < b.rank
  end)
  local seen, uniq = {}, {}
  for _, c in ipairs(out) do
    if not seen[c.mv] then seen[c.mv] = true; uniq[#uniq + 1] = c end
  end
  return uniq
end

local function ensurePool(fen, d)
  local key = fen .. "|" .. d .. "|" .. cfg.Think
  if pool and #pool > 0 and poolKey == key then return end
  poolKey = key
  pool = gather(fen, d, cfg.Think * 1000, os.clock() * 1000)
end

local function selectFromPool()
  if not pool then return nil end
  for _, c in ipairs(pool) do
    if not failed[c.id] and not rejectedMoves[c.mv] and isUci(c.mv) then
      return c.mv, c
    end
  end
  return nil
end

-- ===== play =====
local function sendSessionMove(uci, fen)
  local app, session = getApp()
  if not app or not session then computed = nil return end
  local fromIdx = sqIndex(uci:sub(1, 2))
  local toIdx = sqIndex(uci:sub(3, 4))
  local promoId = ({ q = 5, r = 4, b = 3, n = 2 })[uci:sub(5, 5)] or 0
  local before = #(session.ucis or {})
  local ok = pcall(function()
    app.onBoardMove(fromIdx, toIdx, promoId, false)
  end)
  if not ok then
    computed = nil
    rejectedMoves[uci] = true
    if sentPick then failed[sentPick] = true end
    status("Move rejected by game")
    return
  end
  awaitingPly = before + 1
  awaitingSince = os.clock()
  sentUci = uci
  sentFen = fen
  status("Sent " .. uci)
end

local function analyze(fen, d, myColor)
  if not cfg.Autoplay and not cfg.Hints then return end
  if lastFen ~= fen then
    lastFen = fen
    failed = {}
    rejectedMoves = {}
    stallRounds = 0
    guiPending = nil
  end
  if computed == fen then return end

  ensurePool(fen, d)

  local mv, pick = selectFromPool()
  if not mv then
    stallRounds = stallRounds + 1
    local empty = (not pool) or #pool == 0

    if stallRounds >= 4 and allProvidersFailed() then
      computed = fen
      status("No playable moves here (game over?)")
      return
    end
    if stallRounds >= 30 then
      computed = fen
      status("Engine unreachable · check network (Rescan to retry)")
      return
    end

    if empty then
      status("No answer in " .. cfg.Think .. "s · retrying")
    else
      status("All engine moves rejected · waiting")
      handleAnalyzeFail(pool)
    end
    pool, poolKey = nil, nil
    task.wait(empty and 0.8 or 3)
    return
  end

  stallRounds = 0
  computed = fen
  sentPick = pick.id
  status("Hint: " .. pick.name .. " · " .. mv .. " · " .. pick.eval .. (pick.pv ~= "" and (" | " .. pick.pv) or ""))

  if cfg.Hints then drawHint(mv) end

  if cfg.Autoplay then
    if mode == "session" then
      sendSessionMove(mv, fen)
    elseif mode == "gui" then
      if clickPlay(mv, fen) then
        guiPending = { fen = fen, t = os.clock(), id = pick.id, mv = mv }
        status("Sent " .. mv .. " (GUI)")
      else
        computed = nil
        failed[pick.id] = true
        rejectedMoves[mv] = true
      end
    end
  end
end

local function sessionTick()
  local app, session = getApp()
  if not app or not session then return end

  if awaitingPly then
    local ok, ucis = pcall(function()
      local v = session.ucis
      if type(v) == "function" then v = v(session) end
      return v
    end)
    ucis = (ok and type(ucis) == "table") and ucis or {}
    if #ucis >= awaitingPly then
      awaitingPly, awaitingSince, sentUci, sentFen = nil, nil, nil, nil
      status("Confirmed · ply " .. #ucis)
    elseif awaitingSince and os.clock() - awaitingSince > 8 then
      local nowFen = getLiveFen(session)
      if nowFen and sentFen and nowFen ~= sentFen then
        awaitingPly, awaitingSince, sentUci, sentFen = nil, nil, nil, nil
        status("Applied (position advanced)")
      else
        awaitingPly, awaitingSince = nil, nil
        computed = nil
        if sentUci then rejectedMoves[sentUci] = true end
        if sentPick then
          failed[sentPick] = true
          cooldowns[sentPick] = os.clock() * 1000 + 30000
        end
        sentUci, sentFen = nil, nil
        status("Game ignored move · trying next")
      end
    else
      status("Waiting for game…")
    end
    return
  end

  if session.over then
    if computed ~= nil then status("Game over") end
    return
  end
  if session.kind == "idle" then return end

  if not ourTurnIn(session) then return end
  local fen = getLiveFen(session)
  if not fen then return end
  local mc = myColorOf(session)

  if cfg.Autoplay and computed ~= fen then
    local bm = bookMove(fen, mc)
    if bm and rejectedMoves[bm] then bm = nil end
    if bm and type(session.findMove) == "function" then
      local okL, legal = pcall(function()
        return session:findMove(sqIndex(bm:sub(1, 2)), sqIndex(bm:sub(3, 4)), 0)
      end)
      if not okL or not legal then bm = nil end
    end
    if bm then
      computed = fen
      sentPick = "book"
      sendSessionMove(bm, fen)
      return
    end
  end

  analyze(fen, cfg.Depth, mc)
end

local function guiTick()
  local board = findBoard()
  if not board then return end
  local squares = board:FindFirstChild("Squares")
  if not squares then return end
  local st = guiState()

  if st == "confirm" then
    local cf = findConfirm()
    if cf and os.clock() - lastConfirmTap > 1.2 then
      lastConfirmTap = os.clock()
      tap(centerOf(cf)); task.wait(0.4)
    end
    return
  end

  if st ~= "turn" then
    guiPending = nil
    return
  end

  local vmap, anyPiece = scanVisual(board)
  if not anyPiece then return end
  local orient = detectOrientation(board, vmap)

  local pieces = {}
  for i = 1, 64 do pieces[i] = "" end
  for n = 1, 64 do
    local p = vmap[n]
    if p ~= "" then pieces[visToBoard(n, orient)] = p end
  end

  local myColor = Config.myColor or (orient == "w" and 1 or -1)
  local ep = inferEp(pieces)
  local fen = boardToFen(pieces, ep, myColor == 1 and "w" or "b")
  prevPieces = pieces

  if guiPending then
    if fen ~= guiPending.fen then
      guiPending = nil
    elseif os.clock() - guiPending.t > 2.5 then
      local p = guiPending
      guiPending = nil
      computed = nil
      failed[p.id] = true
      if p.mv then rejectedMoves[p.mv] = true end
      status("GUI move didn't register · retrying")
      return
    end
  end

  analyze(fen, cfg.Depth, myColor)
end

-- ===== loop =====
local function wipe()
  computed, awaitingPly, awaitingSince, sentPick, sentUci, sentFen = nil, nil, nil, nil, nil, nil
  pool, poolKey, lastFen, prevPieces = nil, nil, nil, nil
  failed, cooldowns, netFails = {}, {}, {}
  rejectedMoves = {}
  stallRounds = 0
  guiPending, lastConfirmTap = nil, 0
end

local function enterMode(m)
  if mode == m then return end
  mode = m
  wipe()
  clearHint()
  status("Mode: " .. m)
end

local function tick()
  local app, session = getApp()
  if app and session then
    enterMode("session")
    if awaitingPly or cfg.Autoplay or cfg.Hints then sessionTick() end
  elseif cfg.Autoplay or cfg.Hints then
    enterMode("gui")
    guiTick()
  end
end

task.spawn(function()
  while alive do
    local ok, err = xpcall(tick, function(e)
      return (debug and debug.traceback and debug.traceback(tostring(e), 2)) or tostring(e)
    end)
    if not ok then status("Error: " .. tostring(err)) end
    task.wait(0.35)
  end
end)

-- ===== UI =====
local togAutoplay, togHints = nil, nil
local builtRayfield = false
local fallbackGui = nil
local fbAuto, fbHints, fbThink, fbDepth = nil, nil, nil, nil

local function refreshUiWidgets()
  if fbAuto then
    fbAuto.Text = "Autoplay: " .. (cfg.Autoplay and "ON" or "OFF")
    fbAuto.BackgroundColor3 = cfg.Autoplay and Color3.fromRGB(38, 120, 72) or Color3.fromRGB(48, 48, 58)
  end
  if fbHints then
    fbHints.Text = "Hints: " .. (cfg.Hints and "ON" or "OFF")
    fbHints.BackgroundColor3 = cfg.Hints and Color3.fromRGB(38, 120, 72) or Color3.fromRGB(48, 48, 58)
  end
  if fbThink then fbThink.Text = cfg.Think .. "s" end
  if fbDepth then fbDepth.Text = tostring(cfg.Depth) end
end

local function setAutoplay(v)
  cfg.Autoplay = v
  computed, awaitingPly, sentPick, guiPending = nil, nil, nil, nil
  refreshUiWidgets()
  status(v and "Autoplay ON" or "Autoplay OFF")
end

local function setHints(v)
  cfg.Hints = v
  if v then computed = nil else clearHint() end
  refreshUiWidgets()
  status(v and "Hints ON (drawing by itself)" or "Hints OFF")
end

local function setThink(v)
  cfg.Think = math.clamp(math.floor(v + 0.5), 1, 4)
  pool, poolKey = nil, nil
  refreshUiWidgets()
  status("Think: " .. cfg.Think .. "s")
end

local function setDepth(v)
  cfg.Depth = math.floor(v)
  pool, poolKey = nil, nil
  refreshUiWidgets()
  status("Depth: " .. cfg.Depth)
end

local function loadRayfieldLib()
  local urls = {
    "https://sirius.menu/rayfield",
    "https://raw.githubusercontent.com/sirius-menu/rayfield/refs/heads/main/source.lua",
  }
  for _, url in ipairs(urls) do
    for _ = 1, 2 do
      local src = loadUrl(url)
      if src and #src > 100 then
        local ok, m = pcall(loadstring, src)
        if ok and type(m) == "function" then
          local ok2, r = pcall(m)
          if ok2 and type(r) == "table" and type(r.CreateWindow) == "function" then
            return r
          end
        end
      end
      task.wait(0.3)
    end
  end
  return nil
end

local function uiShowsTitle()
  local hosts = {}
  if typeof(gethui) == "function" then
    pcall(function()
      local h = gethui()
      if h then hosts[#hosts + 1] = h end
    end)
  end
  pcall(function() hosts[#hosts + 1] = game:GetService("CoreGui") end)
  local pg = player:FindFirstChild("PlayerGui")
  if pg then hosts[#hosts + 1] = pg end
  for _, h in ipairs(hosts) do
    local ok, found = pcall(function()
      for _, d in ipairs(h:GetDescendants()) do
        if d:IsA("TextLabel") and shown(d) and tostring(d.Text or ""):find("RoChess", 1, true) then
          return true
        end
      end
      return false
    end)
    if ok and found then return true end
  end
  return false
end

local function buildFallbackUI()
  if fallbackGui then return end

  local sg = Instance.new("ScreenGui")
  sg.Name = "RoChessUI"
  sg.ResetOnSpawn = false
  sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
  local parented = false
  if typeof(gethui) == "function" then
    pcall(function()
      sg.Parent = gethui()
      parented = sg.Parent ~= nil
    end)
  end
  if not parented then
    pcall(function()
      sg.Parent = game:GetService("CoreGui")
      parented = sg.Parent ~= nil
    end)
  end
  if not parented then
    local pg = player:FindFirstChild("PlayerGui")
    if pg then
      sg.Parent = pg
      parented = true
    end
  end
  if not parented then
    warn("[RoChess] fallback UI could not be parented")
    return
  end
  fallbackGui = sg

  local panel = Instance.new("Frame")
  panel.Size = UDim2.fromOffset(250, 350)
  panel.Position = UDim2.new(0, 14, 0.5, -175)
  panel.BackgroundColor3 = Color3.fromRGB(20, 20, 26)
  panel.BorderSizePixel = 0
  panel.Parent = sg
  local pc = Instance.new("UICorner")
  pc.CornerRadius = UDim.new(0, 10)
  pc.Parent = panel

  local title = Instance.new("TextLabel")
  title.Size = UDim2.new(1, -20, 0, 24)
  title.Position = UDim2.fromOffset(10, 8)
  title.BackgroundTransparency = 1
  title.Font = Enum.Font.GothamBold
  title.TextSize = 16
  title.TextColor3 = Color3.fromRGB(240, 240, 245)
  title.TextXAlignment = Enum.TextXAlignment.Left
  title.Text = "RoChess v16"
  title.Parent = panel

  local statusLbl = Instance.new("TextLabel")
  statusLbl.Size = UDim2.new(1, -20, 0, 46)
  statusLbl.Position = UDim2.fromOffset(10, 34)
  statusLbl.BackgroundTransparency = 1
  statusLbl.Font = Enum.Font.Gotham
  statusLbl.TextSize = 12
  statusLbl.TextColor3 = Color3.fromRGB(170, 175, 190)
  statusLbl.TextWrapped = true
  statusLbl.TextXAlignment = Enum.TextXAlignment.Left
  statusLbl.TextYAlignment = Enum.TextYAlignment.Top
  statusLbl.Text = "Ready"
  statusLbl.Parent = panel
  statusSink = function(m) statusLbl.Text = m end

  local function btn(text, y, cb)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -20, 0, 30)
    b.Position = UDim2.fromOffset(10, y)
    b.BackgroundColor3 = Color3.fromRGB(48, 48, 58)
    b.Font = Enum.Font.GothamMedium
    b.TextSize = 14
    b.TextColor3 = Color3.fromRGB(235, 235, 240)
    b.Text = text
    b.AutoButtonColor = true
    b.Parent = panel
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 6)
    c.Parent = b
    b.MouseButton1Click:Connect(function() pcall(cb) end)
    return b
  end

  local function stepper(y, get, setv)
    local minus = Instance.new("TextButton")
    minus.Size = UDim2.fromOffset(34, 30)
    minus.Position = UDim2.fromOffset(10, y)
    minus.BackgroundColor3 = Color3.fromRGB(48, 48, 58)
    minus.Font = Enum.Font.GothamBold
    minus.TextSize = 18
    minus.TextColor3 = Color3.fromRGB(235, 235, 240)
    minus.Text = "-"
    minus.Parent = panel
    local c1 = Instance.new("UICorner"); c1.CornerRadius = UDim.new(0, 6); c1.Parent = minus

    local value = Instance.new("TextLabel")
    value.Size = UDim2.new(1, -110, 0, 30)
    value.Position = UDim2.fromOffset(50, y)
    value.BackgroundTransparency = 1
    value.Font = Enum.Font.GothamMedium
    value.TextSize = 14
    value.TextColor3 = Color3.fromRGB(240, 240, 245)
    value.Text = get()
    value.Parent = panel

    local plus = Instance.new("TextButton")
    plus.Size = UDim2.fromOffset(34, 30)
    plus.Position = UDim2.new(1, -44, 0, y)
    plus.BackgroundColor3 = Color3.fromRGB(48, 48, 58)
    plus.Font = Enum.Font.GothamBold
    plus.TextSize = 18
    plus.TextColor3 = Color3.fromRGB(235, 235, 240)
    plus.Text = "+"
    plus.Parent = panel
    local c2 = Instance.new("UICorner"); c2.CornerRadius = UDim.new(0, 6); c2.Parent = plus

    minus.MouseButton1Click:Connect(function() pcall(setv, false) end)
    plus.MouseButton1Click:Connect(function() pcall(setv, true) end)
    return value
  end

  fbAuto = btn("Autoplay: OFF", 86, function() setAutoplay(not cfg.Autoplay) end)
  fbHints = btn("Hints: OFF", 122, function() setHints(not cfg.Hints) end)

  fbThink = stepper(158,
    function() return cfg.Think .. "s" end,
    function(up)
      if up then setThink(cfg.Think >= 4 and 1 or cfg.Think + 1)
      else setThink(cfg.Think <= 1 and 4 or cfg.Think - 1) end
    end)

  fbDepth = stepper(194,
    function() return tostring(cfg.Depth) end,
    function(up)
      if up then setDepth(cfg.Depth >= 15 and 1 or cfg.Depth + 1)
      else setDepth(cfg.Depth <= 1 and 15 or cfg.Depth - 1) end
    end)

  btn("Hint Now", 230, function()
    computed = nil
    status("Re-analyzing…")
  end)
  btn("Rescan", 266, function()
    local f = lastFen
    wipe()
    clearHint()
    status("Rescanned" .. (f and ("\n" .. fenToText(f)) or ""))
  end)
  btn("Unload", 302, function()
    alive = false
    clearHint()
    pcall(function() if fallbackGui then fallbackGui:Destroy() end end)
    fallbackGui = nil
    pcall(function() if Rayfield then Rayfield:Destroy() end end)
  end)

  local dragging, dragStart, startPos
  panel.InputBegan:Connect(function(input)
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
      dragging = true
      dragStart = input.Position
      startPos = panel.Position
    end
  end)
  UserInputService.InputChanged:Connect(function(input)
    if not dragging or not panel.Parent then return end
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseMovement or t == Enum.UserInputType.Touch then
      local delta = input.Position - dragStart
      panel.Position = UDim2.new(
        startPos.X.Scale, startPos.X.Offset + delta.X,
        startPos.Y.Scale, startPos.Y.Offset + delta.Y)
    end
  end)
  UserInputService.InputEnded:Connect(function(input)
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
      dragging = false
    end
  end)

  refreshUiWidgets()
end

local function buildRayfieldUI()
  local elements = 0
  local okUI, err = pcall(function()
    local Window = Rayfield:CreateWindow({
      Name = "RoChess Engine v16",
      LoadingTitle = "RoChess",
      LoadingSubtitle = "unified · verified · best-at-every-step",
      ConfigurationSaving = { Enabled = false },
      KeySystem = false,
    })
    local tab = Window:CreateTab("Engine", 4483362458)
    if not tab then error("no tab") end

    -- current API = Create*, older builds = Add* — try both
    local function mk(base, props)
      local ok, r = pcall(function() return tab["Create" .. base](tab, props) end)
      if not ok or r == nil then
        ok, r = pcall(function() return tab["Add" .. base](tab, props) end)
      end
      if ok and r ~= nil then
        elements = elements + 1
        return r
      end
      warn("[RoChess] element " .. base .. " failed")
      return nil
    end

    local statusEl, statusKind
    local chains = {
      { fn = function() return tab:CreateLabel("Ready") end, kind = "label" },
      { fn = function() return tab:AddLabel("Ready") end, kind = "label" },
      { fn = function() return tab:CreateParagraph({ Title = "Status", Content = "Ready" }) end, kind = "para" },
      { fn = function() return tab:AddParagraph({ Title = "Status", Content = "Ready" }) end, kind = "para" },
      { fn = function() return tab:AddParagraph("Status", "Ready") end, kind = "para2" },
    }
    for _, entry in ipairs(chains) do
      local ok, r = pcall(entry.fn)
      if ok and type(r) == "table" then
        statusEl, statusKind = r, entry.kind
        elements = elements + 1
        break
      end
    end
    if statusEl then
      if statusKind == "label" then
        statusSink = function(m) statusEl:Set(m) end
      elseif statusKind == "para" then
        statusSink = function(m) statusEl:Set({ Title = "Status", Content = m }) end
      else
        statusSink = function(m)
          pcall(function() statusEl:Set({ Title = "Status", Content = m }) end)
          pcall(function() statusEl:Set("Status", m) end)
        end
      end
    end

    togAutoplay = mk("Toggle", {
      Name = "Autoplay",
      CurrentValue = cfg.Autoplay,
      Flag = "Autoplay",
      Callback = function(v) setAutoplay(v) end,
    })
    togHints = mk("Toggle", {
      Name = "Hints (auto-draw)",
      CurrentValue = cfg.Hints,
      Flag = "Hints",
      Callback = function(v) setHints(v) end,
    })
    mk("Slider", {
      Name = "Think (s)",
      Range = { 1, 4 },
      Increment = 1,
      Suffix = "s",
      CurrentValue = cfg.Think,
      Flag = "Think",
      Callback = function(v) setThink(v) end,
    })
    mk("Slider", {
      Name = "Depth",
      Range = { 1, 15 },
      Increment = 1,
      Suffix = "d",
      CurrentValue = cfg.Depth,
      Flag = "Depth",
      Callback = function(v) setDepth(v) end,
    })
    mk("Button", {
      Name = "Hint Now",
      Callback = function()
        computed = nil
        status("Re-analyzing…")
      end,
    })
    mk("Button", {
      Name = "Rescan",
      Callback = function()
        local f = lastFen
        wipe()
        clearHint()
        status("Rescanned" .. (f and ("\n" .. fenToText(f)) or ""))
      end,
    })
    mk("Button", {
      Name = "Unload",
      Callback = function()
        alive = false
        clearHint()
        pcall(function() if fallbackGui then fallbackGui:Destroy() end end)
        fallbackGui = nil
        pcall(function() Rayfield:Destroy() end)
      end,
    })

    local settingsTab = Window:CreateTab("Settings", 4483362458)
    if settingsTab then
      pcall(function() settingsTab:CreateLabel("Hooks: api.hooks.readPiece / imageMap") end)
      local okI, inp = pcall(function()
        return settingsTab:CreateInput({
          Name = "My color (1 white / -1 black)",
          CurrentValue = "",
          PlaceholderText = "auto-detect",
          RemoveTextAfterFocusLost = false,
          Flag = "MyColor",
          Callback = function(t)
            local n = tonumber(t)
            if n == 1 or n == -1 then
              Config.myColor = n
              status("Color forced: " .. n)
            end
          end,
        })
      end)
      if okI and inp then elements = elements + 1 end
    end

    if elements < 5 or not togAutoplay or not togHints then
      error("incomplete UI (" .. elements .. " elements)")
    end
    builtRayfield = true
  end)

  if not okUI then
    warn("[RoChess] Rayfield build: " .. tostring(err))
    pcall(function() Rayfield:Destroy() end)
    statusSink = nil
    togAutoplay, togHints = nil, nil
    builtRayfield = false
  end
end

status("Loading UI…")
Rayfield = loadRayfieldLib()
if Rayfield then
  buildRayfieldUI()
else
  warn("[RoChess] Rayfield failed to load after retries")
end

if builtRayfield then
  print("[RoChess] UI: Rayfield")
  task.delay(3.5, function()
    if alive and builtRayfield and not fallbackGui and not uiShowsTitle() then
      pcall(function() Rayfield:Destroy() end)
      builtRayfield = false
      statusSink = nil
      togAutoplay, togHints = nil, nil
      buildFallbackUI()
      print("[RoChess] UI: fallback (Rayfield window not visible)")
    end
  end)
else
  buildFallbackUI()
  print("[RoChess] UI: fallback (" .. (Rayfield and "build failed" or "load failed") .. ")")
end

UserInputService.InputBegan:Connect(function(input, gpe)
  if gpe then return end
  if input.KeyCode == Enum.KeyCode.F4 then
    setAutoplay(not cfg.Autoplay)
    if togAutoplay then pcall(function() togAutoplay:Set(cfg.Autoplay) end) end
  elseif input.KeyCode == Enum.KeyCode.F5 then
    setHints(not cfg.Hints)
    if togHints then pcall(function() togHints:Set(cfg.Hints) end) end
  end
end)

local api = {
  onBoardMove = function(from, to, promo, extra)
    local app = getApp()
    if app then return app.onBoardMove(from, to, promo or 0, extra or false) end
  end,
  config = cfg,
  hooks = Config,
  status = status,
  unload = function()
    alive = false
    clearHint()
    pcall(function() if fallbackGui then fallbackGui:Destroy() end end)
    fallbackGui = nil
    if Rayfield then pcall(function() Rayfield:Destroy() end) end
  end,
}
pcall(function() shared.Rochess = api end)
pcall(function() getgenv().Rochess = api end)
status("Ready · Think " .. cfg.Think .. "s")
