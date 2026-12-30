-- A Forsaken round: one Dot-Numberlink generator with five layers.
-- Loaded after env.lua and before Forsaken.lua.
local Workspace = game.Workspace
local RS = game:GetService("ReplicatedStorage")
local lp = _G.__lp
_G.__cfg = _G.__cfg or {}
local cfg = _G.__cfg
cfg.size = cfg.size or 5
cfg.layers = cfg.layers or 5
cfg.failFirst = cfg.failFirst or 0      -- prompt presses that do nothing

-- Map / Ingame / Generators ------------------------------------------------
local map = newInst("Folder", "Map", Workspace)
local ingame = newInst("Folder", "Ingame", map)
_G.__cfg.count = cfg.count or 1
local gens = {}
local function makeGenerator(i, pos)
  local gen = newInst("Model", "Generator", ingame)
  gen._props.Position = pos
  gen:SetAttribute("Puzzle", "FlowServerMinigame")
  gen:SetAttribute("Progress", 0)
  local main = newInst("Part", "Main", gen)
  main._props.Position = pos
  local prompt = newInst("ProximityPrompt", "Prompt", main)
  -- Roblox's own hold API, used when the executor lacks fireproximityprompt
  prompt.InputHoldBegin = function(self) self._held = true end
  prompt.InputHoldEnd = function(self) if self._held then self._held = false; _G.__firePromptImpl(self) end end
  local positions = newInst("Folder", "Positions", gen)
  for _, nm in ipairs({ "Center", "Right", "Left" }) do
    local p = newInst("Part", nm, positions)
    p._props.Position = pos + V3(0, 0, 2)
    p._props.CFrame = CFrame.new(pos + V3(0, 0, 2))
  end
  local g = { id = i, gen = gen, prompt = prompt, layer = 0, session = nil, ui = nil, pending = nil, pendingSession = nil }
  gens[#gens + 1] = g
  return g
end
-- generators appear when a round starts (cfg.spawnLate seconds in); the lobby has none
local function spawnRoundGenerators()
  for i = 1, cfg.count do makeGenerator(i, V3(12 + 15 * (i - 1), 5, 0)) end
end
if not cfg.spawnLate then spawnRoundGenerators() end
_G.__gens = gens
_G.__gen = gens[1] and gens[1].gen
_G.__prompt = gens[1] and gens[1].prompt

-- Minigame modules at the paths the hub uses -------------------------------
local Systems = newInst("Folder", "Systems", RS)
local PlayerF = newInst("Folder", "Player", Systems)
local GameF = newInst("Folder", "Game", PlayerF)
local MinigamesF = newInst("Folder", "Minigames", GameF)
local FlowClient = newInst("ModuleScript", "FlowClientMinigame", MinigamesF)
local FlowInput = newInst("ModuleScript", "FlowInput", FlowClient)
local FlowModule = {}
FlowInput._module = FlowModule
_G.__registerFn(FlowModule, "new")
if (cfg.moduleLateSec or 0) > 0 then
  -- the minigame modules are not in the DataModel yet when the script starts
  FlowClient._parent = nil
  for i, c in ipairs(MinigamesF._children) do if c == FlowClient then table.remove(MinigamesF._children, i) break end end
  task.delay(cfg.moduleLateSec, function() MinigamesF._children[#MinigamesF._children + 1] = FlowClient; FlowClient._parent = MinigamesF end)
end

local ConnectClient = newInst("ModuleScript", "ConnectClientMinigame", MinigamesF)
local ConnectInput = newInst("ModuleScript", "ConnectInput", ConnectClient)
local ConnectModule = {}
ConnectInput._module = ConnectModule
_G.__registerFn(ConnectModule, "new")
local LockClient = newInst("ModuleScript", "LockClientMinigame", MinigamesF)
local LockModule = {}
LockClient._module = LockModule
LockModule["MinigameKey(ClassValues)"] = { Start = function(session) end }
_G.__registerFn(LockModule["MinigameKey(ClassValues)"], "Start")

local GearClient = newInst("ModuleScript", "GearClientMinigame", MinigamesF)
local GearInput = newInst("ModuleScript", "GearInput", GearClient)
local GearModule = {}
GearInput._module = GearModule
-- the game's constructor: hands back the session that was prepared for it
GearModule.new = function(a, b, c) return GearModule._pending end
_G.__registerFn(GearModule, "new")

-- Board -----------------------------------------------------------------------
local function buildBoard(size, npairs)
  local used, pairs_ = {}, {}
  local tries = 0
  while #pairs_ < npairs and tries < 5000 do
    tries = tries + 1
    local start = math.random(1, size * size)
    if not used[start] then
      local path = { start }
      local mine = { [start] = true }
      local len = math.random(2, 5)
      local cur = start
      for _ = 2, len do
        local r, c = (cur - 1) // size, (cur - 1) % size
        local opts = {}
        for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
          local nr, nc = r + d[1], c + d[2]
          if nr >= 0 and nr < size and nc >= 0 and nc < size then
            local n = nr * size + nc + 1
            if not used[n] and not mine[n] then table.insert(opts, n) end
          end
        end
        if #opts == 0 then break end
        cur = opts[math.random(#opts)]
        table.insert(path, cur); mine[cur] = true
      end
      if #path >= 2 then
        for k in pairs(mine) do used[k] = true end
        table.insert(pairs_, path)
      end
    end
  end
  local board = { Size = size, Pairs = {}, Dots = {}, Paths = {}, _solved = false }
  local owner = {}
  for i, path in ipairs(pairs_) do
    board.Pairs[i] = { path[1], path[#path] }
    owner[path[1]] = i; owner[path[#path]] = i
    board.Dots[path[1]] = i; board.Dots[path[#path]] = i
  end
  board._owner = owner
  board._ends = {}
  for i, ends in ipairs(board.Pairs) do board._ends[i] = ends end
  board._wired = {}
  function board:__rebuild() end
  function board:Begin(cell)
    local p = self._owner[cell]
    if not p then return end
    self.Paths[p] = { cell }
    self._wired[p] = false
    self._cur = p
  end
  function board:Step(p, cell, _)
    local path = self.Paths[p]
    if not path then return "invalid" end
    local last = path[#path]
    local r1, c1 = (last - 1) // self.Size, (last - 1) % self.Size
    local r2, c2 = (cell - 1) // self.Size, (cell - 1) % self.Size
    if math.abs(r1 - r2) + math.abs(c1 - c2) ~= 1 then return "not adjacent" end
    -- cannot run through another pair's dot
    local o = self._owner[cell]
    if o and o ~= p then return "blocked" end
    -- cannot share a cell with another wire
    for q, pth in pairs(self.Paths) do
      if q ~= p then for _, x in ipairs(pth) do if x == cell then return "blocked" end end end
    end
    table.insert(path, cell)
    local ends = self.Pairs[p]
    if cell == ends[2] or cell == ends[1] then
      if #path >= 2 and (path[1] == ends[1] and path[#path] == ends[2] or path[1] == ends[2] and path[#path] == ends[1]) then
        self._wired[p] = true
        return "connected"
      end
    end
    return "ok"
  end
  function board:Release(p, _)
    if not self._wired[p] then self.Paths[p] = {} end
  end
  function board:IsSolved()
    for p = 1, #self.Pairs do if not self._wired[p] then return false end end
    return #self.Pairs > 0
  end
  return board
end
_G.__buildBoard = buildBoard

-- Blob Numberlink: every blob has a colour; connect the two blobs of each colour.
local function buildBlobBoard(npairs)
  local board = { Blobs = {}, Pairs = {}, _joined = {} }
  local id = 0
  for colour = 1, npairs do
    id = id + 1; board.Blobs[id] = colour
    id = id + 1; board.Blobs[id] = colour
  end
  function board:Connect(a, b)
    local ca, cb = self.Blobs[a], self.Blobs[b]
    if not ca or ca ~= cb or a == b then return false end
    if self._joined[a] or self._joined[b] then return false end
    self._joined[a] = true; self._joined[b] = true
    return true
  end
  function board:IsSolved()
    for id in pairs(self.Blobs) do if not self._joined[id] then return false end end
    return true
  end
  return board
end
_G.__buildBlobBoard = buildBlobBoard

-- Lock: a needle sweeps a circle; press while it is on the white mark, seven times.
local function buildLockBoard(now)
  local board = { State = { AnchorTime = now }, _hits = 0, _broken = false }
  board._speed = 2.2            -- radians per second
  board._target = 1.3          -- centre of the white mark
  board._half = 0.35           -- half-width of the white mark
  function board:AngleAt(t)
    local a = ((t - self.State.AnchorTime) * self._speed) % (2 * math.pi)
    return a
  end
  function board:IsOnTarget(angle)
    local d = math.abs(angle - self._target)
    d = math.min(d, 2 * math.pi - d)
    return d <= self._half
  end
  function board:Press(t)
    if self._broken then return false end
    if self:IsOnTarget(self:AngleAt(t)) then
      self._hits = self._hits + 1
      if self._hits >= 7 then self._broken = true end
      return true
    end
    self._hits = 0
    return false
  end
  function board:IsBroken() return self._broken end
  return board
end
_G.__buildLockBoard = buildLockBoard

local gearHolder = newInst("Folder", "Gears", ingame)
for i = 1, cfg.gearCount or 8 do
  local gm = newInst("Model", "Gear", gearHolder)
  gm._props.Position = V3(4 + 2 * i, 5, 8)
  local root = newInst("Part", "Root", gm)
  root._props.Position = V3(4 + 2 * i, 5, 8)
  local gp = newInst("ProximityPrompt", "Prompt", root)
  gp._gearModel = gm
end
_G.__gearPickups = 0

-- Session / layers -------------------------------------------------------------
-- Each layer deals the generator one of four minigames, in the order cfg.kinds.
-- kind -> the generator's Puzzle attribute and the game's own entry point.
local KIND_ATTR = { flow = "FlowServerMinigame", blob = "ConnectServerMinigame", lock = "LockServerMinigame", gear = "GearServerMinigame" }
_G.__stats = { presses = 0, opened = 0, layersDone = 0, kinds = {} }
local activeG = nil   -- the generator whose prompt the player is using

local uiOwner = nil
local function setPuzzleUI(g, on)
  local pg = lp.PlayerGui
  local existing = pg:FindFirstChild("PuzzleUI")
  if on then
    -- one puzzle window per player: the newest puzzle replaces the old window
    if existing then existing:Destroy() end
    if cfg.debug then print(string.format("[sim] t=%.2f window ON gen%d", _G.__frameTimeGetter(), g.id)) end
    g.ui = newInst("ScreenGui", "PuzzleUI", pg)
    g.ui.Enabled = true
    uiOwner = g
  else
    -- only the generator that opened the window can close it
    if cfg.debug then print(string.format("[sim] t=%.2f window OFF gen%d owner=%s", _G.__frameTimeGetter(), g.id, tostring(uiOwner and uiOwner.id))) end
    if uiOwner == g and existing then existing:Destroy() end
    if uiOwner == g then uiOwner = nil end
    g.ui = nil
  end
end

local function kindFor(g)
  local kinds = cfg.kinds or { "flow" }
  return kinds[((g.id - 1 + g.layer) % #kinds) + 1]
end

local GEAR_NEEDED_DEGREES = 90
local function makeGearSession(g)
  local session = { Renderer = {}, Ended = false }
  local acc = 0
  session.Board = { IsSolved = function() return session.Ended end }
  local c = {}
  c.OnTurn = function(degrees)
    if session.Ended then return end
    local held = lp:GetAttribute("Gears") or 0
    if held < 1 then return end
    acc = acc + (degrees or 0)
    if acc >= GEAR_NEEDED_DEGREES then
      acc = 0
      lp:SetAttribute("Gears", held - 1)
      session.Ended = true
    end
  end
  GearModule._pending = session
  return GearModule.new(nil, nil, c), c
end

_G.__gcList = {}
-- executor getgc(): every table the sim has created that is still alive
getgc = function(all) return _G.__gcList end

local function makeSessionFor(kind)
  if kind == "gear" then return nil end
  if kind == "flow" then
    local board = buildBoard(cfg.size, cfg.pairs or 4)
    return { Board = board, Renderer = { Board = board, Render = function() end, Pulse = function() end }, Ended = false }
  elseif kind == "blob" then
    local board = buildBlobBoard(cfg.blobs or 5)
    return { Board = board, Renderer = { Board = board, Render = function() end, Pulse = function() end }, Ended = false }
  else
    local board = buildLockBoard(_G.__frameTimeGetter())
    local session = { __renderer = { Board = board, Play = function() end }, Network = { FireServer = function() end }, Ended = false }
    session.Board = board
    return session
  end
end

local function startLayer(g)
  local kind = kindFor(g)
  if cfg.debug then print(string.format("[sim] t=%.2f open gen%d layer%d %s", _G.__frameTimeGetter(), g.id, g.layer, kind)) end
  g.kind = kind
  g.gen:SetAttribute("Puzzle", KIND_ATTR[kind])
  _G.__stats.kinds[kind] = (_G.__stats.kinds[kind] or 0) + 1
  _G.__stats.opened = _G.__stats.opened + 1
  if kind == "gear" then
    local session = makeGearSession(g)
    g.session = session
    setPuzzleUI(g, true)
    return session
  end
  local session = makeSessionFor(kind)
  g.session = session
  setPuzzleUI(g, true)
  g.kindNow = kind
  -- the game constructs the session through the game's own entry point, so a hook sees it
  if kind == "flow" then
    if cfg.startFail then
      -- the game's :Start() errors after the board exists: the hook never gets
      -- the session back, but the board is still alive in memory (see getgc below)
      _G.__gcList[#_G.__gcList + 1] = session
      local ok, err = pcall(FlowModule.new, session)
      if not ok then print("[sim] session errored in :Start(): " .. tostring(err)) end
      return session
    end
    return FlowModule.new(session)
  end
  if kind == "blob" then return ConnectModule.new(session) end
  LockModule["MinigameKey(ClassValues)"].Start(session)
  return session
end

-- The game's constructors (what the hub hooks). They hand back the session they were given.
FlowModule.new = function(session)
  if cfg.startFail then error("[FlowClientMinigame] session errored in :Start()") end
  return session
end
ConnectModule.new = function(session)
  return session
end

local function openPuzzleNow(g)
  if g.layer >= cfg.layers then return end
  if g.session and not g.session.Ended then return end
  activeG = g
  startLayer(g)
  activeG = nil
end

local function boardDone(board)
  if type(board.IsSolved) == "function" and board:IsSolved() then return true end
  if type(board.IsBroken) == "function" and board:IsBroken() then return true end
  return false
end

_G.__worldTick = function()
  local now = _G.__frameTimeGetter()
  if cfg.spawnLate and not _G.__roundStarted and now >= cfg.spawnLate then
    _G.__roundStarted = true
    spawnRoundGenerators()
  end
  for _, g in ipairs(gens) do
    if g.session and not g.session.counted and boardDone(g.session.Board) then
      if cfg.debug then print(string.format("[sim] t=%.2f done gen%d layer%d", now, g.id, g.layer + 1)) end
      g.session.counted = true
      g.session.Ended = true
      g.layer = g.layer + 1
      _G.__stats.layersDone = _G.__stats.layersDone + 1
      g.gen:SetAttribute("Progress", math.floor(g.layer * 100 / cfg.layers))
      setPuzzleUI(g, false)
      g.session = nil
      if g.layer < cfg.layers then g.pending = now + 1.2 end
    end
    if g.pending and now >= g.pending then
      g.pending = nil
      openPuzzleNow(g)
    end
  end
end
game:GetService("RunService").Heartbeat:Connect(function() _G.__worldTick() end)

-- The hub fires a generator's prompt. Presses in the failing window do nothing.
_G.__firePromptImpl = function(p)
  if p._gearModel then
    local gm = p._gearModel
    if gm._destroyed then return end
    gm:Destroy()
    _G.__gearPickups = _G.__gearPickups + 1
    lp:SetAttribute("Gears", (lp:GetAttribute("Gears") or 0) + 1)
    return
  end
  for _, g in ipairs(gens) do
    if p == g.prompt then
      if _G.__frameTimeGetter() < (cfg.promptReadySec or 0) then return end
      _G.__stats.presses = _G.__stats.presses + 1
      if _G.__stats.presses <= cfg.failFirst then return end
      if g.layer >= cfg.layers then return end
      if g.session and not g.session.Ended then return end
      task.delay(0.3, function() openPuzzleNow(g) end)
      return
    end
  end
end
_G.__allDone = function()
  for _, g in ipairs(gens) do if g.layer < cfg.layers then return false end end
  return true
end

-- A killer three studs away, so killer-related features run their real code paths.
if (cfg.killer ~= false) then
  local kchar = newInst("Model", "c00lkiddPlayer", Workspace)
  kchar:SetAttribute("Killer", true)
  local khrp = newInst("Part", "HumanoidRootPart", kchar)
  khrp._props.Position = V3(3, 5, 0)
  local khum = newInst("Humanoid", "Humanoid", kchar)
  khum.Health = 100; khum.MaxHealth = 100
  local anim = newInst("Animator", "Animator", khum)
  anim.GetPlayingAnimationTracks = function() return {} end
  local players = game:GetService("Players")
  players.GetPlayers = function() return { lp, { Name = "c00lkiddPlayer", Character = kchar, GetAttribute = function() return true end } } end
  _G.__killer = kchar
end

-- Executors differ: Delta's sUNC run marks fireproximityprompt as failing, so
-- the hub must still open generators through the hold API when it is absent.
if not (_G.__cfg and _G.__cfg.noFpp) then fireproximityprompt = _G.__firePromptImpl end
