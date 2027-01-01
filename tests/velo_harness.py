"""Local mock harness for Velo.lua — pure Lua via lupa, no Roblox runtime."""

import pathlib
import lupa

ROOT = pathlib.Path(__file__).resolve().parent.parent

MOCK = r"""
math.clamp = function(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local Vec = {}
local VecMethods = {}
VecMethods.__index = function(t, k)
	if k == "Magnitude" then
		return math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z)
	end
	return rawget(t, k)
end
VecMethods.__div = function(a, b)
	if type(b) == "number" then
		return Vec.new(a.X / b, a.Y / b, a.Z / b)
	end
	return Vec.new(a.X / b.X, a.Y / b.Y, a.Z / b.Z)
end
VecMethods.__sub = function(a, b) return Vec.new(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
VecMethods.__add = function(a, b) return Vec.new(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end
VecMethods.__mul = function(a, b)
	if type(b) == "number" then return Vec.new(a.X * b, a.Y * b, a.Z * b) end
	return Vec.new(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end
function Vec.new(x, y, z) return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, VecMethods) end
Vector3 = { new = Vec.new }
Vector2 = { new = function(x, y) return { X = x or 0, Y = y or 0 } end }
UDim2 = {
	new = function(x, y) return { X = x, Y = y } end,
	fromOffset = function(x, y) return { X = x, Y = y } end,
}
UDim = { new = function(x, y) return { x, y } end }
Color3 = { fromRGB = function(r, g, b) return { R = r, G = g, B = b } end }
TweenInfo = { new = function() return {} end }
Enum = setmetatable({}, { __index = function(t, k)
	local group = setmetatable({}, { __index = function(_, name) return k .. "." .. name end })
	t[k] = group
	return group
end })

local instances = {}
local clickHandlers = {}
local eventStubs = {}

local methods = {}
methods.GetChildren = function(self)
	local out = {}
	for _, child in ipairs(self._children or {}) do table.insert(out, child) end
	return out
end
methods.GetDescendants = function(self)
	local out = {}
	local function walk(node)
		for _, child in ipairs(node._children or {}) do
			table.insert(out, child)
			walk(child)
		end
	end
	walk(self)
	return out
end
methods.FindFirstChild = function(self, name)
	for _, child in ipairs(self._children or {}) do
		if child.Name == name then return child end
	end
	return nil
end
methods.FindFirstChildOfClass = function(self, className)
	for _, child in ipairs(self._children or {}) do
		if child.ClassName == className then return child end
	end
	return nil
end
methods.IsA = function(self, className) return self.ClassName == className end
methods.GetAttributes = function(self) return self._attributes or {} end
methods.SetAttribute = function(self, name, value)
	self._attributes = self._attributes or {}
	self._attributes[name] = value
end
methods.Destroy = function(self)
	local parent = rawget(self, "Parent")
	if parent and parent._children then
		for index, child in ipairs(parent._children) do
			if child == self then table.remove(parent._children, index) break end
		end
	end
	rawset(self, "_destroyed", true)
end

Instance = {}
local InstanceMt = { __index = methods, __newindex = function(t, k, v) rawset(t, k, v) end }
methods.Parent = nil
function Instance.new(className)
	local object = setmetatable({
		ClassName = className,
		Name = className,
		_children = {},
		Visible = true,
		Text = "",
	}, InstanceMt)
	instances[className] = instances[className] or {}
	table.insert(instances[className], object)
	return object
end

local function attach(child, parent)
	rawset(child, "Parent", parent)
	if parent and parent._children then table.insert(parent._children, child) end
end
InstanceMt.__newindex = function(t, k, v)
	if k == "Parent" then attach(t, v) else rawset(t, k, v) end
end
methods.MouseButton1Click = nil
setmetatable(methods, { __index = function(t, k)
	if k == "MouseButton1Click" then
		return { Connect = function(_, fn) rawset(t, "__click", fn) end }
	end
	return nil
end })
getmetatable = getmetatable

local rootPart = setmetatable({ Name = "HumanoidRootPart", ClassName = "Part", _children = {} }, InstanceMt)
rootPart.AssemblyLinearVelocity = Vec.new(0, 0, 20)
local humanoid = setmetatable({ Name = "Humanoid", ClassName = "Humanoid", _children = {}, Health = 100 }, InstanceMt)
local character = setmetatable({ Name = "Rider", ClassName = "Model", _children = { humanoid, rootPart } }, InstanceMt)
character.PrimaryPart = rootPart
attach(rootPart, character)
attach(humanoid, character)

local playerGui = setmetatable({ Name = "PlayerGui", ClassName = "PlayerGui", _children = {} }, InstanceMt)
local queueButton = setmetatable({ ClassName = "TextButton", Name = "QueueButton", Text = "Queue", Visible = true, _children = {} }, InstanceMt)
queueButton.AbsolutePosition = Vec.new(100, 100, 0)
queueButton.AbsoluteSize = Vec.new(50, 20, 0)
attach(queueButton, playerGui)

local localPlayer = setmetatable({
	Name = "Tester",
	ClassName = "Player",
	_children = { playerGui },
	_attributes = { Energy = 100 },
	CharacterAdded = { Connect = function() end },
}, InstanceMt)
localPlayer.Character = character

local keyEvents = {}
local clickEvents = {}
local queuedTasks = {}
local heartbeatFn = nil

local services = {}
local enemyRoot = setmetatable({ Name = "HumanoidRootPart", ClassName = "Part", _children = {} }, InstanceMt)
enemyRoot.AssemblyLinearVelocity = Vec.new(0, 0, 10)
local enemyCharacter = setmetatable({ Name = "Enemy", ClassName = "Model", _children = { enemyRoot } }, InstanceMt)
enemyCharacter.PrimaryPart = enemyRoot
local enemyPlayer = setmetatable({ Name = "Rival", ClassName = "Player", _children = {}, _attributes = {} }, InstanceMt)
enemyPlayer.Character = enemyCharacter

services.Players = {
	LocalPlayer = localPlayer,
	GetPlayers = function() return { localPlayer, enemyPlayer } end,
}
services.RunService = {
	Heartbeat = { Connect = function(_, fn) heartbeatFn = fn end },
}
services.VirtualInputManager = {
	SendKeyEvent = function(_, down, keyCode) table.insert(keyEvents, { down = down, key = keyCode }) end,
	SendMouseButtonEvent = function(_, x, y) table.insert(clickEvents, { x = x, y = y }) end,
}
services.VirtualUser = {
	CaptureController = function() end,
	ClickButton1 = function() end,
}
services.HttpService = { RequestAsync = function() return { Success = true, Body = "{}" } end }

workspace = { CurrentCamera = { CFrame = "camera" } }

-- Rayfield mock: records every element and keeps its callback reachable.
local rayfieldCalls = {}
local rayfieldElements = {}
local function elementRecorder(kind)
	return function(_, options)
		options = options or {}
		local name = options.Name or options.name
		local callback = options.Callback or options.callback
		table.insert(rayfieldCalls, { kind = kind, name = name })
		rayfieldElements[name] = callback
		return { Set = function() end, Refresh = function() end }
	end
end
local function newTab(title)
	local tab = { Name = title }
	tab.CreateSection = function(_, sectionName) table.insert(rayfieldCalls, { kind = "section", name = sectionName }) end
	tab.CreateToggle = elementRecorder("toggle")
	tab.CreateSlider = elementRecorder("slider")
	tab.CreateButton = elementRecorder("button")
	tab.CreateDropdown = elementRecorder("dropdown")
	tab.CreateParagraph = elementRecorder("paragraph")
	tab.CreateDivider = function() end
	return tab
end
local rayfieldMock = {
	CreateWindow = function(_, options)
		table.insert(rayfieldCalls, { kind = "window", name = options and (options.Name or options.name) })
		return {
			CreateTab = function(_, title) return newTab(title) end,
			Notify = function() end,
		}
	end,
	Notify = function() end,
	Destroy = function() end,
}
function __mockRayfield() return rayfieldMock end

function loadstring(source)
	local chunk = assert(load or error)
	return function()
		if type(source) == "string" and source:find("return __mockRayfield()", 1, true) then
			return __mockRayfield()
		end
		return nil
	end
end


game = {
	HttpGet = function(_, url) return "return __mockRayfield()" end,
	GetService = function(_, name)
		assert(services[name], "unknown service " .. tostring(name))
		return services[name]
	end,
}

task = {
	spawn = function(fn) table.insert(queuedTasks, fn) end,
	wait = function() coroutine.yield() end,
}

firesignal = setmetatable({ count = 0 }, { __call = function(self) self.count = self.count + 1 end })

xpcall = function(fn, handler)
	local ok, err = pcall(fn)
	if not ok then return false, tostring(err) end
	return true, err
end

debug.traceback = function() return "" end

_env = {
	instances = instances,
	keyEvents = keyEvents,
	clickEvents = clickEvents,
	queuedTasks = queuedTasks,
	localPlayer = localPlayer,
	character = character,
	rootPart = rootPart,
	humanoid = humanoid,
	playerGui = playerGui,
	queueButton = queueButton,
	enemyPlayer = enemyPlayer,
	rayfieldCalls = rayfieldCalls,
	rayfieldElements = rayfieldElements,
	enemyCharacter = enemyCharacter,
	getHeartbeat = function() return heartbeatFn end,
	pairs = pairs,
}
"""

TEST = r"""
local env = _env
local results = {}
local function check(name, condition, detail)
	table.insert(results, (condition and "PASS " or "FAIL ") .. name .. (detail and (" :: " .. tostring(detail)) or ""))
end

local features = __features

local function drive(fn, times)
	local coro = coroutine.create(fn)
	for _ = 1, times do coroutine.resume(coro) end
end

local function countKey(down, keyName)
	local total = 0
	for _, event in ipairs(env.keyEvents) do
		if event.down == down and event.key == keyName then total = total + 1 end
	end
	return total
end

local function uiRows()
	local total = 0
	for _, frame in ipairs(env.instances.Frame or {}) do total = total + (#frame._children or 0) end
	return total
end

local uiNames = {}
for _, call in ipairs(env.rayfieldCalls) do
	if call.kind ~= "section" then table.insert(uiNames, tostring(call.kind) .. ":" .. tostring(call.name)) end
end
check("rayfield ui built", #env.rayfieldCalls >= 10, #env.rayfieldCalls .. " | " .. table.concat(uiNames, ", "))

local function fire(name, value)
	local callback = env.rayfieldElements[name]
	check("callback " .. name, callback ~= nil)
	if callback then callback(value) end
end
check("features exposed", features ~= nil)
check("heartbeat connected", env.getHeartbeat() ~= nil)
check("maintain loop spawned", #env.queuedTasks >= 1, #env.queuedTasks)

fire("Speed Multiplier", 2)
fire("Infinite Energy", true)
fire("Auto Sprint", true)
fire("Auto Tuck", true)
fire("Auto Wheelie", true)
fire("Rider ESP", true)
fire("Auto Queue", true)
fire("Anti AFK", true)

for _, job in ipairs(env.queuedTasks) do drive(job, 3) end

local hb = env.getHeartbeat()
local ok, err = pcall(hb)
check("heartbeat tick", ok, err)

env.localPlayer._attributes.Energy = 42
pcall(hb)
check("energy restored", env.localPlayer._attributes.Energy == 100, env.localPlayer._attributes.Energy)

check("speed boost", env.rootPart.AssemblyLinearVelocity.Z > 20, env.rootPart.AssemblyLinearVelocity.Z)
check("key hold sprint", countKey(true, "KeyCode.LeftShift") >= 1, countKey(true, "KeyCode.LeftShift"))
check("key hold tuck", countKey(true, "KeyCode.C") >= 1)
check("key hold wheelie", countKey(true, "KeyCode.Z") >= 1)
check("queue activated", firesignal.count >= 1, firesignal.count)
check("esp highlight", #(env.instances.Highlight or {}) >= 1, #(env.instances.Highlight or {}))

fire("Auto Sprint", false)
fire("Auto Tuck", false)
fire("Auto Wheelie", false)
fire("Rider ESP", false)
fire("Infinite Energy", false)
fire("Speed Multiplier", 1)
for _ = 1, 3 do pcall(hb) end
check("key release sprint", countKey(false, "KeyCode.LeftShift") >= 1)
check("key release tuck", countKey(false, "KeyCode.C") >= 1)
check("key release wheelie", countKey(false, "KeyCode.Z") >= 1)
env.rootPart.AssemblyLinearVelocity = Vector3.new(0, 0, 20)
pcall(hb)
check("boost off", math.abs(env.rootPart.AssemblyLinearVelocity.Z - 20) < 0.001, env.rootPart.AssemblyLinearVelocity.Z)

return table.concat(results, "\n")
"""


def run():
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(MOCK)
    lua.execute(
        "function __load(src)\n"
        "  local chunk, err = load(src, 'Velo')\n"
        "  if not chunk then return nil, 'COMPILE ' .. tostring(err) end\n"
        "  local ok, res = pcall(chunk)\n"
        "  if not ok then return nil, 'RUNTIME ' .. tostring(res) end\n"
        "  return res\n"
        "end"
    )
    source = (ROOT / "Velo.lua").read_text()
    loaded = lua.eval("__load")(source)
    if isinstance(loaded, tuple):
        features, err = loaded[0], loaded[1]
    else:
        features, err = loaded, None
    if features is None:
        raise SystemExit("script failed: %s" % err)
    lua.globals().__features = features
    lua.execute("function __runTest()\n" + TEST + "\nend")
    out = lua.execute("local ok, res = pcall(__runTest)\nif not ok then return 'TESTERR: ' .. tostring(res) end\nreturn res")
    report = out
    print(report)
    if "FAIL" in report:
        raise SystemExit(1)


if __name__ == "__main__":
    run()
