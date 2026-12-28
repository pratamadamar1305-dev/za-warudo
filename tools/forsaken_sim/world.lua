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
for i = 1, cfg.count do makeGenerator(i, V3(12 + 15 * (i - 1), 5, 0)) end
_G.__gens = gens
_G.__gen = gens[1].gen
_G.__prompt = gens[1].prompt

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

-- Session / layers -------------------------------------------------------------
_G.__stats = { presses = 0, opened = 0, layersDone = 0 }
local activeG = nil   -- the generator whose prompt the player is using

local function setPuzzleUI(g, on)
  local pg = lp.PlayerGui
  local existing = pg:FindFirstChild("PuzzleUI")
  if on then
    if not existing then
      g.ui = newInst("ScreenGui", "PuzzleUI", pg)
      g.ui.Enabled = true
    end
  else
    if existing then existing:Destroy() end
    g.ui = nil
  end
end

local function startLayer(g)
  local board = buildBoard(cfg.size, cfg.pairs or 4)
  local session = { Board = board, Renderer = { Board = board, Render = function() end, Pulse = function() end }, Ended = false }
  _G.__stats.opened = _G.__stats.opened + 1
  if (cfg.uiFirstSec or 0) > 0 then
    setPuzzleUI(g, true)
    g.pendingSession = session
    task.delay(cfg.uiFirstSec, function() g.session = session; g.pendingSession = nil end)
    return session
  end
  g.session = session
  setPuzzleUI(g, true)
  return session
end

-- The game constructs the session through the module's current `new`, so a hook sees it.
FlowModule.new = function(...)
  local g = activeG
  if not g then return { Board = buildBoard(cfg.size, cfg.pairs or 4), Renderer = {}, Ended = true } end
  return startLayer(g)
end

local function openPuzzleNow(g)
  if g.layer >= cfg.layers then return end
  if g.pendingSession then return end
  if g.session and not g.session.Ended then return end
  activeG = g
  FlowModule.new()
  activeG = nil
end

_G.__worldTick = function()
  local now = _G.__frameTimeGetter()
  for _, g in ipairs(gens) do
    if g.session and not g.session.Ended and g.session.Board:IsSolved() then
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
fireproximityprompt = function(p)
  for _, g in ipairs(gens) do
    if p == g.prompt then
      if _G.__frameTimeGetter() < (cfg.promptReadySec or 0) then return end
      _G.__stats.presses = _G.__stats.presses + 1
      if _G.__stats.presses <= cfg.failFirst then return end
      if g.layer >= cfg.layers then return end
      if g.pendingSession or (g.session and not g.session.Ended) then return end
      task.delay(0.3, function() openPuzzleNow(g) end)
      return
    end
  end
end
_G.__allDone = function()
  for _, g in ipairs(gens) do if g.layer < cfg.layers then return false end end
  return true
end
