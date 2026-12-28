-- Roblox environment mock for running Forsaken.lua headlessly (lupa / Lua 5.4+).
-- Frame-stepped: __frame(dt) fires Stepped -> PreSimulation -> Heartbeat, then
-- resumes task.wait/task.spawn coroutines, then PreRender -> RenderStepped.
local frameTime = 0
local sched = {}

local function makeSignal()
  local s = { fns = {} }
  s.Connect = function(_, f)
    table.insert(s.fns, f)
    return { Disconnect = function()
      for i, g in ipairs(s.fns) do if g == f then table.remove(s.fns, i) break end end
    end, Connected = true }
  end
  -- Signal:Wait() yields one frame when called from a task, like the real thing
  s.Wait = function()
    if coroutine.isyieldable() then coroutine.yield(1 / 60) end
  end
  return s
end
local function fire(sig, ...)
  for _, f in ipairs({ table.unpack(sig.fns) }) do
    local ok, err = xpcall(f, function(e) return tostring(e) .. " | " .. debug.traceback("", 2):gsub("\n", " / ") end, ...)
    if not ok then
      if (_G.__errs or 0) < 5 then print("[heartbeat error] " .. tostring(err)) end
      _G.__errs = (_G.__errs or 0) + 1
    end
  end
end

-- Vector3 with arithmetic --------------------------------------------------
local V3MT = {}
local function V3(x, y, z) return setmetatable({ X = x, Y = y, Z = z }, V3MT) end
V3MT.__index = function(t, k)
  if k == "Magnitude" then return math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z) end
  if k == "Unit" then local m = math.sqrt(t.X*t.X+t.Y*t.Y+t.Z*t.Z); return V3(t.X/m, t.Y/m, t.Z/m) end
end
V3MT.__sub = function(a, b) return V3(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
V3MT.__add = function(a, b) return V3(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end
V3MT.__mul = function(a, b)
  if type(a) == "number" then return V3(a * b.X, a * b.Y, a * b.Z) end
  if type(b) == "number" then return V3(a.X * b, a.Y * b, a.Z * b) end
  return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end
V3MT.__div = function(a, n) return V3(a.X / n, a.Y / n, a.Z / n) end
V3MT.__unm = function(a) return V3(-a.X, -a.Y, -a.Z) end

local CFMT = {}
CFMT.__index = function(t, k)
  if k == "Position" then return rawget(t, "_pos") end
  if k == "LookVector" then return V3(0, 0, -1) end
  if k == "X" or k == "Y" or k == "Z" then return rawget(t, "_pos")[k] end
end
CFMT.__add = function(cf, v) return _G.CFrame.new(rawget(cf, "_pos") + v) end
CFMT.__sub = function(cf, v) return _G.CFrame.new(rawget(cf, "_pos") - v) end
local function newCF(p) return setmetatable({ _pos = p }, CFMT) end
_G.Vector3 = { new = function(x, y, z) return V3(x or 0, y or 0, z or 0) end, zero = V3(0, 0, 0) }
_G.CFrame = { new = function(x, y, z)
  if type(x) == "table" and x.X then return newCF(x) end
  return newCF(V3(x or 0, y or 0, z or 0))
end }
_G.Color3 = { fromRGB = function() return {} end, new = function() return {} end }
_G.UDim2 = { new = function() return {} end, fromOffset = function() return {} end }
_G.UDim = { new = function() return {} end }
_G.Vector2 = { new = function() return {} end }
_G.TweenInfo = { new = function() return {} end }
_G.Enum = setmetatable({}, { __index = function() return setmetatable({}, { __index = function(_, k) return k end }) end })

-- Instances -----------------------------------------------------------------
local Inst = {}
local M = {}
Inst.methods = M
Inst.__index = function(self, k)
  local props = rawget(self, "_props")
  local v = props[k]
  if v ~= nil then return v end
  if k == "Name" then return rawget(self, "_name") end
  if k == "Parent" then return rawget(self, "_parent") end
  if k == "CFrame" and props.Position then return newCF(props.Position) end
  if k == "Size" and (self._class == "Part" or self._class == "MeshPart") then return V3(2, 2, 1) end
  local ch = rawget(self, "_children")
  if ch and type(k) == "string" and k:sub(1, 1) ~= "_" then
    for _, c in ipairs(ch) do if c._name == k then return c end end
  end
  if k:match("Added$") or k:match("Removed$") or k:match("Changed$") or k:match("Signal$")
     or k == "Touched" or k == "Triggered" or k == "Died" or k == "Stepped" or k == "PromptButtonHoldBegan" then
    return makeSignal()
  end
  local m = M[k]
  if m then return m end
  return nil
end
Inst.__newindex = function(self, k, v)
  if k == "Name" then rawset(self, "_name", v)
  elseif k == "Parent" then rawset(self, "_parent", v)
  else rawget(self, "_props")[k] = v end
end
local function newInst(class, name, parent)
  local o = setmetatable({ _class = class, _name = name, _children = {}, _attr = {} }, Inst)
  rawset(o, "_props", {})
  if parent then rawset(o, "_parent", parent); table.insert(parent._children, o) end
  return o
end
_G.newInst = newInst

function M:GetAttribute(k) return self._attr[k] end
function M:SetAttribute(k, v) self._attr[k] = v end
function M:GetChildren() return { table.unpack(self._children) } end
function M:GetDescendants()
  local out = {}
  local function walk(o) for _, c in ipairs(o._children) do table.insert(out, c); walk(c) end end
  walk(self)
  return out
end
function M:FindFirstChild(n, rec)
  for _, c in ipairs(self._children) do if c._name == n then return c end end
  if rec then for _, c in ipairs(self:GetDescendants()) do if c._name == n then return c end end end
  return nil
end
M.WaitForChild = M.FindFirstChild
function M:FindFirstChildOfClass(cls)
  for _, c in ipairs(self._children) do if c._class == cls then return c end end
end
function M:FindFirstChildWhichIsA(cls, rec)
  for _, c in ipairs(self._children) do if c:IsA(cls) then return c end end
  if rec then for _, c in ipairs(self:GetDescendants()) do if c:IsA(cls) then return c end end end
end
function M:IsA(cls)
  return self._class == cls or cls == "Instance" or (cls == "ValueBase" and self._class == "NumberValue")
    or (cls == "BasePart" and (self._class == "Part" or self._class == "MeshPart"))
end
function M:IsDescendantOf(anc)
  local p = self
  while p do if p == anc then return true end p = rawget(p, "_parent") end
  return false
end
function M:GetPivot() return CFrame.new(self._props.Position or V3(0, 0, 0)) end
function M:Destroy()
  self._destroyed = true
  local p = rawget(self, "_parent")
  if p then for i, c in ipairs(p._children) do if c == self then table.remove(p._children, i) break end end end
end
function M:Connect(f) return makeSignal():Connect(f) end
function M:Disconnect() end
function M:Clone() return self end

-- Services / tree -------------------------------------------------------------
local game = newInst("DataModel", "game")
local Players = newInst("Players", "Players")
local Workspace = newInst("Workspace", "Workspace")
local RunService = newInst("RunService", "RunService")
local RS = newInst("ReplicatedStorage", "ReplicatedStorage")
local services = {
  Players = Players, Workspace = Workspace, RunService = RunService, ReplicatedStorage = RS,
}
for _, n in ipairs({ "VirtualInputManager", "Lighting", "TweenService", "UserInputService", "StarterGui",
  "CoreGui", "HttpService", "Stats", "TeleportService", "ContextActionService", "GuiService",
  "ProximityPromptService", "TextChatService", "LogService", "ContentProvider", "PathfindingService" }) do
  services[n] = newInst("Service", n)
end
RunService.Heartbeat = makeSignal(); RunService.RenderStepped = makeSignal(); RunService.Stepped = makeSignal()
RunService.PreRender = makeSignal(); RunService.PreSimulation = makeSignal(); RunService.PostSimulation = makeSignal()
RunService.PreAnimation = makeSignal()
game.GetService = function(_, n) return services[n] or newInst("Service", n) end
game.HttpGet = function() error("no network in test") end
game.PlaceId = 1
game.Loaded = makeSignal()
game.Workspace = Workspace
Workspace.CurrentCamera = newInst("Camera", "Camera")
Workspace.CurrentCamera.FieldOfView = 70
Workspace.GetServerTimeNow = function() return frameTime end
Workspace.Raycast = function() return nil end
Workspace.Terrain = newInst("Terrain", "Terrain", Workspace)

local lp = newInst("Player", "Guest 1337")
lp.UserId = 1
Players.LocalPlayer = lp
lp.PlayerGui = newInst("PlayerGui", "PlayerGui", lp)
lp.Backpack = newInst("Backpack", "Backpack", lp)
_G.__lp = lp
Players.GetPlayers = function() return { lp } end

local char = newInst("Model", "Guest 1337", Workspace)
local hrp = newInst("Part", "HumanoidRootPart", char)
hrp._props.Position = V3(0, 5, 0)
local hum = newInst("Humanoid", "Humanoid", char)
hum.Health = 100; hum.MaxHealth = 100
lp.Character = char
_G.__char = char; _G.__hrp = hrp

-- Scheduler: task.wait / task.spawn as coroutines driven by __frame ----------
task = {}
function task.wait(t) coroutine.yield(t or 0) end
function task.spawn(f, ...)
  local co = coroutine.create(f)
  table.insert(sched, { co = co, wake = frameTime, args = { ... } })
  return co
end
task.defer = task.spawn
function task.delay(t, f) table.insert(sched, { co = coroutine.create(f), wake = frameTime + (t or 0), args = {} }) end
function task.cancel() end
function tick() return frameTime end
function time() return frameTime end

getgenv = function() return _G end
function warn(...) print("[warn] " .. table.concat({ ... }, " ")) end
_G.__out = {}
_G.print = function(...)
  local t = {}
  for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
  table.insert(_G.__out, table.concat(t, " "))
end
_G.__dump = function() return table.concat(_G.__out, "\n") end
function typeof(v) if type(v) == "table" and v._class then return "Instance" end return type(v) end
function require(inst)
  if type(inst) == "table" and inst._module then return inst._module end
  error("require: not a module")
end

-- hookfunction really replaces a registered function slot.
_G.__hookRegistry = {}
function hookfunction(orig, new)
  for _, r in ipairs(_G.__hookRegistry) do
    if r.tbl[r.key] == orig then r.tbl[r.key] = new; return orig end
  end
  return orig
end
_G.__registerFn = function(tbl, key) table.insert(_G.__hookRegistry, { tbl = tbl, key = key }) end
_G.__noHook = false
_G.__hasHook = function() return not _G.__noHook end
function getgc() return {} end
function clonefunction(f) return f end
function newcclosure(f) return f end
function checkcaller() return false end
_G.buffer = nil
_G.game = game
_G.workspace = Workspace
_G.Workspace = Workspace
_G.Instance = { new = function(cls, parent) return newInst(cls, cls, parent) end }
_G.RunService = RunService
_G.__frameTimeGetter = function() return frameTime end

-- Drive -----------------------------------------------------------------------
_G.__advance = function(dt)
  frameTime = frameTime + dt
  local i = 1
  while i <= #sched do
    local e = sched[i]
    if e.wake <= frameTime then
      local ok, wait = coroutine.resume(e.co, table.unpack(e.args or {}))
      if not ok then print("[coroutine error] " .. tostring(wait)); _G.__errs = (_G.__errs or 0) + 1 end
      if coroutine.status(e.co) == "dead" then
        table.remove(sched, i)
      else
        e.wake = frameTime + (type(wait) == "number" and wait or 0)
        e.args = nil
        i = i + 1
      end
    else
      i = i + 1
    end
  end
end
_G.__frame = function(dt)
  dt = dt or (1 / 60)
  fire(RunService.Stepped)
  fire(RunService.PreSimulation)
  fire(RunService.Heartbeat, dt)
  _G.__advance(dt)
  fire(RunService.PreRender)
  fire(RunService.RenderStepped)
end
_G.__frames = function(n, dt) for _ = 1, n do _G.__frame(dt) end end
_G.V3 = V3
-- Luau additions that Roblox provides (the script uses math.clamp)
if not math.clamp then math.clamp = function(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end end
if not math.sign then math.sign = function(x) return x > 0 and 1 or (x < 0 and -1 or 0) end end
if not math.round then math.round = function(x) return math.floor(x + 0.5) end end
