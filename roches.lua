--!native
-- RoChess v14 — unified core · best-at-every-step · all known bugs patched
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualInputManager = game:GetService("VirtualInputManager")

local player = Players.LocalPlayer
local getfenv_ = getfenv or getfenv(0)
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
do
  local src = loadUrl("https://sirius.menu/rayfield")
  if src then
    local ok, m = pcall(loadstring, src)
    if ok and m then
      local ok2, r = pcall(m)
      if ok2 then Rayfield = r end
    end
  end
end

-- ===== helpers (declared before first use) =====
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
  return firstToken((tostring(s or "")):gsub("^bestmove%s*", ""))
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
    Headers = { ["Content-Type"] = "application/json", ["User-Agent"] = "RoChess/14" },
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

local Config = { readPiece = nil, imageMap = nil, myColor = nil }
local cfg = { Autoplay = false, Hints = false, Depth = 15, Think = 3 }

local statusLabel = nil
local lastStatus = ""
local function status(msg)
  msg = tostring(msg)
  if msg == lastStatus then return end
  lastStatus = msg
  if statusLabel then pcall(function() statusLabel:Set(msg) end) end
  print("[RoChess] " .. msg)
end

-- ===== shared state (declared before every reader) =====
local computed, awaitingPly, awaitingSince, sentPick, sentUci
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
local APP_PATHS = {
  { "Chess", "Client", "App" },
  { "ChessClient", "App" },
  { "Chess", "App" },
}

local function getApp()
  for _, path in ipairs(APP_PATHS) do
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
  local fen = getLiveFen(session)
  local mc = myColorOf(session)
  if fen then
    local turn = fen:match("%s([wb])%s")
    if turn then return (turn == "w") == (mc == 1) end
  end
  local ok, r = pcall(function()
    local t = session.isMyTurn
    if type(t) == "function" then return t(session) == true end
    if t ~= nil then return t == true end
    return nil
  end)
  if ok and r ~= nil then return r end
  return false
end

-- ===== GUI fallback =====
local function findSquares()
  local pg = player:FindFirstChild("PlayerGui")
  local ui = pg and pg:FindFirstChild("ChessUI")
  local root = ui and ui:FindFirstChild("Root")
  local board = root and root:FindFirstChild("Board")
  return board and board:FindFirstChild("Squares")
end

local function sqIndex(coord)
  local f = coord:byte(1) - 96
  local r = tonumber(coord:sub(2, 2)) or 1
  return f + (r - 1) * 8
end

local function readPiece(square)
  if Config.readPiece then
    local ok, r = pcall(Config.readPiece, square)
    if ok and r then return r end
  end
  if square.GetAttribute then
    local ok, a = pcall(function() return square:GetAttribute("Piece") end)
    if ok and type(a) == "string" and a ~= "" then return a end
  end
  local sv = square:FindFirstChild("Piece")
  if sv and sv:IsA("StringValue") and sv.Value ~= "" then return sv.Value end
  local img = square:FindFirstChildOfClass("ImageLabel")
  if img then
    local map = Config.imageMap
    if map then
      local ok, v = pcall(function()
        return map[tostring(img.ImageRectOffset.X) .. "," .. tostring(img.ImageRectOffset.Y)]
      end)
      if ok and v then return v end
    end
    local letter = tostring(img.Name):match("([prnbqkPRNBQK])")
    if letter then return letter end
  end
  return ""
end

local function readBoard(squares)
  local pieces = {}
  for i = 1, 64 do
    local sq = squares:FindFirstChild("S" .. i)
    pieces[i] = sq and readPiece(sq) or ""
  end
  return pieces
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
  local squares = findSquares()
  if not squares then return false end
  local sf = squares:FindFirstChild("S" .. sqIndex(mv:sub(1, 2)))
  local st = squares:FindFirstChild("S" .. sqIndex(mv:sub(3, 4)))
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

local function detectGuiColor(squares)
  if Config.myColor then return Config.myColor end
  local s1 = squares:FindFirstChild("S1")
  local s64 = squares:FindFirstChild("S64")
  -- a1 (S1) at bottom of screen = white's view
  if s1 and s64 and s1.AbsolutePosition.Y > s64.AbsolutePosition.Y then return 1 end
  return -1
end

-- ===== hints =====
local function clearHint()
  for _, f in ipairs(hintFrames) do pcall(function() f:Destroy() end) end
  hintFrames = {}
end

local function drawHint(mv)
  if not cfg.Hints then clearHint() return end
  local squares = findSquares()
  if not squares then return end
  clearHint()
  local function mark(coord, color)
    local sq = squares:FindFirstChild("S" .. sqIndex(coord))
    if not sq then return end
    local f = Instance.new("Frame")
    f.Position = UDim2.fromOffset(
      sq.AbsolutePosition.X - squares.AbsolutePosition.X,
      sq.AbsolutePosition.Y - squares.AbsolutePosition.Y)
    f.Size = UDim2.fromOffset(sq.AbsoluteSize.X, sq.AbsoluteSize.Y)
    f.BackgroundColor3 = color
    f.BackgroundTransparency = 0.45
    f.BorderSizePixel = 0
    f.ZIndex = 50
    f.Parent = squares
    hintFrames[#hintFrames + 1] = f
  end
  mark(mv:sub(1, 2), Color3.fromRGB(255, 165, 0))
  mark(mv:sub(3, 4), Color3.fromRGB(0, 200, 90))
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

  -- 1 · lichess cloud cache (instant, deepest on hit; max 40% of budget)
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

  -- 2 · chessdb PV (fast, deep in openings; max 50% of budget)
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

  -- 3 · SF19 (aws) — thinking capped to the time actually left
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

  -- 4 · chess-api SF19 — depth = min(budget-allowed, Depth setting)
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

  -- 5 · stockfish.online v2 (depth capped by Depth setting, max 15)
  if may(1200) and hot("v2") then
    local vd = math.clamp(d, 1, 15)
    local body = timed(function()
      return getUrl("https://stockfish.online/api/v2.php?fen=" .. enc(fen) .. "&depth=" .. vd)
    end, share(99999))
    if not body then
      netFail("v2", now)
    else
      local j = decodeJson(body)
      local mv, ev, pv2, mate = nil, nil, "", nil
      if type(j) == "table" and j.success then
        mv = uciOf(j.bestmove)
        ev = toPawns(j.evaluation)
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
  local promoId = ({ q = 5, r = 4, b = 3, n = 2 })[uci:sub(5, 5)] or 0
  local before = #(session.ucis or {})
  local ok = pcall(function()
    app.onBoardMove(uci:sub(1, 2), uci:sub(3, 4), promoId, false)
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
    local ok, ucis = pcall(function() return session.ucis or {} end)
    ucis = ok and ucis or {}
    if #ucis >= awaitingPly then
      awaitingPly, awaitingSince, sentUci = nil, nil, nil
      status("Confirmed · ply " .. #ucis)
    elseif awaitingSince and os.clock() - awaitingSince > 8 then
      awaitingPly, awaitingSince = nil, nil
      computed = nil
      if sentUci then rejectedMoves[sentUci] = true end
      if sentPick then
        failed[sentPick] = true
        cooldowns[sentPick] = os.clock() * 1000 + 30000
      end
      sentUci = nil
      status("Game ignored move · trying next")
    else
      status("Waiting for game…")
    end
    return
  end

  if not ourTurnIn(session) then return end
  local fen = getLiveFen(session)
  if not fen then return end
  local mc = myColorOf(session)

  if cfg.Autoplay and computed ~= fen then
    local bm = bookMove(fen, mc)
    if bm and rejectedMoves[bm] then bm = nil end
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
  local squares = findSquares()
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

  local pieces = readBoard(squares)
  local myColor = detectGuiColor(squares)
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
  computed, awaitingPly, awaitingSince, sentPick, sentUci = nil, nil, nil, nil, nil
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
    local ok, err = pcall(tick)
    if not ok then status("Error: " .. tostring(err)) end
    task.wait(0.35)
  end
end)

-- ===== UI =====
local function setAutoplay(v)
  cfg.Autoplay = v
  computed, awaitingPly, sentPick, guiPending = nil, nil, nil, nil
  status(v and "Autoplay ON" or "Autoplay OFF")
end

local function setHints(v)
  cfg.Hints = v
  if v then computed = nil else clearHint() end
  status(v and "Hints ON (drawing by itself)" or "Hints OFF")
end

local togAutoplay, togHints = nil, nil
local okUI, errUI = pcall(function()
  if not Rayfield then error("Rayfield not loaded") end
  local function try(fn, label)
    local ok, r = pcall(fn)
    if not ok then warn("[RoChess] UI " .. label .. ": " .. tostring(r)) end
    if ok then return r end
    return nil
  end

  local Window = Rayfield:CreateWindow({
    Name = "RoChess Engine v14",
    LoadingTitle = "RoChess",
    LoadingSubtitle = "unified · best-at-every-step",
    ConfigurationSaving = { Enabled = false },
    KeySystem = false,
  })

  local EngineTab = try(function() return Window:CreateTab("Engine", 4483362458) end, "tab")
  if not EngineTab then error("engine tab failed") end

  statusLabel = try(function() return EngineTab:AddLabel("Ready") end, "status")
  if not statusLabel then
    statusLabel = try(function() return EngineTab:AddParagraph("Ready", "") end, "status2")
  end

  togAutoplay = try(function()
    return EngineTab:AddToggle({
      Name = "Autoplay",
      CurrentValue = cfg.Autoplay,
      Flag = "Autoplay",
      Callback = function(v) setAutoplay(v) end,
    })
  end, "autoplay")

  togHints = try(function()
    return EngineTab:AddToggle({
      Name = "Hints (auto-draw)",
      CurrentValue = cfg.Hints,
      Flag = "Hints",
      Callback = function(v) setHints(v) end,
    })
  end, "hints")

  try(function()
    EngineTab:AddSlider({
      Name = "Think (s)",
      Range = { 1, 4 },
      Increment = 1,
      Suffix = "s",
      CurrentValue = cfg.Think,
      Flag = "Think",
      Callback = function(v)
        cfg.Think = math.clamp(math.floor(v + 0.5), 1, 4)
        pool, poolKey = nil, nil
        status("Think: " .. cfg.Think .. "s")
      end,
    })
  end, "think slider")

  try(function()
    EngineTab:AddSlider({
      Name = "Depth",
      Range = { 1, 15 },
      Increment = 1,
      Suffix = "d",
      CurrentValue = cfg.Depth,
      Flag = "Depth",
      Callback = function(v)
        cfg.Depth = math.floor(v)
        pool, poolKey = nil, nil
        status("Depth: " .. cfg.Depth)
      end,
    })
  end, "depth slider")

  try(function()
    EngineTab:AddButton({
      Name = "Hint Now",
      Callback = function()
        computed = nil
        status("Re-analyzing…")
      end,
    })
  end, "hint button")

  try(function()
    EngineTab:AddButton({
      Name = "Rescan",
      Callback = function()
        local f = lastFen
        wipe()
        clearHint()
        status("Rescanned" .. (f and ("\n" .. fenToText(f)) or ""))
      end,
    })
  end, "rescan button")

  try(function()
    EngineTab:AddButton({
      Name = "Unload",
      Callback = function()
        alive = false
        clearHint()
        pcall(function() Rayfield:Destroy() end)
      end,
    })
  end, "unload button")

  local SettingsTab = try(function() return Window:CreateTab("Settings", 4483362458) end, "settings tab")
  if SettingsTab then
    try(function() SettingsTab:AddLabel("Hooks: api.hooks.readPiece / imageMap") end, "hooks label")
    try(function()
      SettingsTab:AddInput({
        Name = "My color (1 white / -1 black)",
        Placeholder = "auto-detect",
        Callback = function(v)
          local n = tonumber(v)
          if n == 1 or n == -1 then
            Config.myColor = n
            status("Color forced: " .. n)
          end
        end,
      })
    end, "color input")
  end
end)
if not okUI then warn("[RoChess] UI: " .. tostring(errUI)) end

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
    if Rayfield then pcall(function() Rayfield:Destroy() end) end
  end,
}
pcall(function() shared.Rochess = api end)
pcall(function() getgenv().Rochess = api end)
status("Ready · Think " .. cfg.Think .. "s")
