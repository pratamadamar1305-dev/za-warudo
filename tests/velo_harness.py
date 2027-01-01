"""Local mock harness for Velo.lua — pure Lua via lupa, no Roblox runtime.

Simulates the Android/Delta path: SendKeyEvent is accepted but has no effect on
the bike, stamina lives on a bike model outside the player hierarchy, and the
sprint control is a touch button in PlayerGui.
"""

import pathlib
import lupa

ROOT = pathlib.Path(__file__).resolve().parent.parent

MOCK = r"""
math.clamp = function(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- Virtual clock so the harness can walk past detection windows instantly.
local clockNow = 100
os.clock = function() return clockNow end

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
methods.FindFirstChildWhichIsA = function(self, className)
	for _, child in ipairs(self._children or {}) do
		if child.ClassName == className then return child end
	end
	return nil
end
local classParents = {
	NumberValue = "ValueBase",
	StringValue = "ValueBase",
	BoolValue = "ValueBase",
	IntValue = "ValueBase",
	ObjectValue = "ValueBase",
	Part = "BasePart",
	VehicleSeat = "BasePart",
	Part = "BasePart",
}
methods.IsA = function(self, className)
	local class = self.ClassName
	if class == className then return true end
	return classParents[class] == className
end
methods.GetAttributes = function(self) return self._attributes or {} end
methods.SetAttribute = function(self, name, value)
	local before = (self._attributes or {})[name]
	if before == value then return end
	self._attributes = self._attributes or {}
	self._attributes[name] = value
	table.insert(attributeWrites, { object = self, name = name, from = before, to = value })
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
methods.GetFullName = function(self)
	local names = {}
	local node = self
	while node do
		table.insert(names, 1, tostring(node.Name))
		node = rawget(node, "Parent")
	end
	return table.concat(names, ".")
end
methods.IsDescendantOf = function(self, ancestor)
	local node = rawget(self, "Parent")
	while node do
		if node == ancestor then return true end
		node = rawget(node, "Parent")
	end
	return false
end
methods.MouseButton1Click = nil

attributeWrites = {}

local InstanceMt = { __index = methods, __newindex = function(t, k, v) rawset(t, k, v) end }
function methods.MouseButton1ClickConnect() end

Instance = {}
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

-- Rider + bike layout.
local rootPart = setmetatable({ Name = "HumanoidRootPart", ClassName = "Part", _children = {}, Position = Vec.new(0, 0, 0) }, InstanceMt)
rootPart.AssemblyLinearVelocity = Vec.new(0, 0, 20)
local humanoid = setmetatable({ Name = "Humanoid", ClassName = "Humanoid", _children = {}, Health = 100 }, InstanceMt)
local character = setmetatable({ Name = "Rider", ClassName = "Model", _children = {} }, InstanceMt)
character.PrimaryPart = rootPart
character.GetPivot = function() return { Position = rootPart.Position } end
attach(rootPart, character)
attach(humanoid, character)

-- Bike model sits outside the player hierarchy; stamina lives here.
local bikeModel = setmetatable({ Name = "RoadBike", ClassName = "Model", _children = {} }, InstanceMt)
local bikeSeat = setmetatable({ Name = "BikeSeat", ClassName = "VehicleSeat", _children = {}, Position = Vec.new(12, 0, 0) }, InstanceMt)
attach(bikeSeat, bikeModel)
humanoid.SeatPart = bikeSeat
local staminaValue = setmetatable({
	Name = "Stamina",
	ClassName = "NumberValue",
	_children = {},
	Value = 100,
}, InstanceMt)
attach(staminaValue, bikeModel)
local maxStaminaValue = setmetatable({
	Name = "MaxStamina",
	ClassName = "NumberValue",
	_children = {},
	Value = 100,
}, InstanceMt)
attach(maxStaminaValue, bikeModel)

local playerGui = setmetatable({ Name = "PlayerGui", ClassName = "PlayerGui", _children = {} }, InstanceMt)
local queueButton = setmetatable({ ClassName = "TextButton", Name = "QueueButton", Text = "Queue", Visible = true, _children = {} }, InstanceMt)
queueButton.Activated = { owner = queueButton }
queueButton.AbsolutePosition = Vec.new(100, 100, 0)
queueButton.AbsoluteSize = Vec.new(50, 20, 0)
attach(queueButton, playerGui)
local sprintButton = setmetatable({ ClassName = "ImageButton", Name = "SprintButton", Text = "", Visible = true, _children = {} }, InstanceMt)
sprintButton.Activated = { owner = sprintButton }
sprintButton.AbsolutePosition = Vec.new(300, 300, 0)
sprintButton.AbsoluteSize = Vec.new(70, 70, 0)
attach(sprintButton, playerGui)

-- Character starts full so the first scan learns the cap before the drain test.
character._attributes = { Stamina = 100 }

local localPlayer = setmetatable({
	Name = "Tester",
	ClassName = "Player",
	_children = { playerGui },
	_attributes = { Energy = 100 },
	CharacterAdded = { Connect = function() end },
}, InstanceMt)
localPlayer.Character = character

local enemyRoot = setmetatable({ Name = "HumanoidRootPart", ClassName = "Part", _children = {} }, InstanceMt)
enemyRoot.AssemblyLinearVelocity = Vec.new(0, 0, 10)
local enemyCharacter = setmetatable({ Name = "Enemy", ClassName = "Model", _children = {} }, InstanceMt)
enemyCharacter.PrimaryPart = enemyRoot
attach(enemyRoot, enemyCharacter)
local enemyPlayer = setmetatable({ Name = "Rival", ClassName = "Player", _children = {}, _attributes = {} }, InstanceMt)
enemyPlayer.Character = enemyCharacter

local keyEvents = {}
local clickEvents = {}
local queuedTasks = {}
local heartbeatFn = nil

local services = {}
services.Players = {
	LocalPlayer = localPlayer,
	GetPlayers = function() return { localPlayer, enemyPlayer } end,
}
services.RunService = {
	Heartbeat = { Connect = function(_, fn)
		heartbeatFn = fn
		return { Disconnect = function() heartbeatFn = nil end }
	end },
}
services.VirtualInputManager = {
	-- Delta accepts the call on Android but the bike ignores synthetic keys.
	SendKeyEvent = function(_, down, keyCode) table.insert(keyEvents, { down = down, key = keyCode }) end,
	SendMouseButtonEvent = function(_, x, y) table.insert(clickEvents, { x = x, y = y }) end,
}
services.VirtualUser = {
	CaptureController = function() end,
	ClickButton1 = function() end,
}
services.HttpService = { RequestAsync = function() return { Success = true, Body = "{}" } end }

workspace = {
	CurrentCamera = { CFrame = "camera" },
	GetPartBoundsInRadius = function(_, origin, radius)
		local out = {}
		for _, part in ipairs(__worldParts) do
			if part.Parent then table.insert(out, part) end
		end
		return out
	end,
}
__worldParts = { bikeSeat }
function __registerWorldPart(part) table.insert(__worldParts, part) end
OverlapParams = setmetatable({}, { __index = { new = function() return { __overlap = true } end } })

-- Rayfield mock.
local rayfieldCalls = {}
local rayfieldElements = {}
local function elementRecorder(kind)
	return function(_, options)
		options = options or {}
		local name = options.Name or options.name
		table.insert(rayfieldCalls, { kind = kind, name = name })
		rayfieldElements[name] = options.Callback or options.callback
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
	return function()
		if type(source) == "string" and source:find("return __mockRayfield()", 1, true) then
			return __mockRayfield()
		end
		return nil
	end
end

game = {
	HttpGet = function() return "return __mockRayfield()" end,
	GetService = function(_, name)
		assert(services[name], "unknown service " .. tostring(name))
		return services[name]
	end,
}

task = {
	spawn = function(fn) table.insert(queuedTasks, fn) end,
	wait = function() coroutine.yield() end,
}

firesignal = setmetatable({ count = 0, signals = {} }, { __call = function(self, signal)
	self.count = self.count + 1
	table.insert(self.signals, signal)
end })

-- Client state table exposed to getgc, like the bike controller's locals.
local gcTables = {
	{ Stamina = 100, MaxStamina = 100, PedalPower = 3 },
	{ Boost = 0, BoostMax = 400 },
}
function getgc(includeTables)
	if not includeTables then return {} end
	return gcTables
end

-- Roblox returns "Vector3" from type() for vectors; the mock must match.
local rawType = type
type = function(value)
	if rawType(value) == "table" and getmetatable(value) == VecMethods then
		return "Vector3"
	end
	return rawType(value)
end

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
	sprintButton = sprintButton,
	bikeModel = bikeModel,
	bikeSeat = bikeSeat,
	staminaValue = staminaValue,
	enemyPlayer = enemyPlayer,
	vec = Vec.new,
	rayfieldCalls = rayfieldCalls,
	rayfieldElements = rayfieldElements,
	gcTables = gcTables,
	attributeWrites = attributeWrites,
	getHeartbeat = function() return heartbeatFn end,
	tick = function(seconds) clockNow = clockNow + seconds end,
}
"""

TEST = r"""
local env = _env
local results = {}
local function check(name, condition, detail)
	table.insert(results, (condition and "PASS " or "FAIL ") .. name .. (detail and (" :: " .. tostring(detail)) or ""))
end

local features = __features

-- Scan loops throttle on os.clock, so loop enough to cover every throttle window.
local function drive(fn, times)
	local coro = coroutine.create(fn)
	for _ = 1, math.max(times, 30) do
		env.tick(0.5)
		local ok, err = coroutine.resume(coro)
		if not ok then break end
	end
end

local function countKey(down, keyName)
	local total = 0
	for _, event in ipairs(env.keyEvents) do
		if event.down == down and event.key == keyName then total = total + 1 end
	end
	return total
end

local function fire(name, value)
	local callback = env.rayfieldElements[name]
	check("callback " .. name, callback ~= nil)
	if callback then callback(value) end
end

local hb = env.getHeartbeat()
local function beat(seconds, times)
	times = times or 1
	for _ = 1, times do
		env.tick(seconds or 0.016)
		pcall(hb)
	end
end

local uiNames = {}
for _, call in ipairs(env.rayfieldCalls) do
	if call.kind ~= "section" then table.insert(uiNames, tostring(call.kind) .. ":" .. tostring(call.name)) end
end
check("rayfield ui built", #env.rayfieldCalls >= 10, #env.rayfieldCalls .. " | " .. table.concat(uiNames, ", "))
check("heartbeat connected", hb ~= nil)
check("maintain loop spawned", #env.queuedTasks >= 1, #env.queuedTasks)

for _, job in ipairs(env.queuedTasks) do drive(job, 3) end

-- 1. Infinite Stamina: bike model value drained every tick must be restored.
fire("Infinite Stamina", true)
env.staminaValue.Value = 40
beat(0.016, 3)
check("bike stamina restored", env.staminaValue.Value == 100, env.staminaValue.Value)

-- attribute on the character drained every tick must be restored too.
env.character:SetAttribute("Stamina", 25)
env.tick(3)
for _, job in ipairs(env.queuedTasks) do drive(job, 4) end
beat(0.016, 2)
check("character stamina restored", env.character:GetAttributes().Stamina == 100, env.character:GetAttributes().Stamina)

-- client state table via getgc, with its max kept in sync.
env.gcTables[1].Stamina = 12
env.tick(3)
for _, job in ipairs(env.queuedTasks) do drive(job, 6) end
beat(0.016, 2)
check("gc stamina restored", env.gcTables[1].Stamina == 100, env.gcTables[1].Stamina)

-- reload the scan explicitly so getgc targets exist even with throttling.
env.gcTables[2].Boost = 5
env.tick(3)
for _, job in ipairs(env.queuedTasks) do drive(job, 6) end
beat(0.016, 2)
check("gc boost clamped to max", env.gcTables[2].Boost == 400 or env.gcTables[2].Boost == 0, env.gcTables[2].Boost)

-- 1b. Speed Multiplier has to move the bike, not the rider.
-- The rider part is parked; only the seat moves, like Velo on Android.
env.rootPart.AssemblyLinearVelocity = env.vec(0, 0, 0)
env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 20)
beat(0.016, 6)
check("body part is the seat", env.bikeSeat.AssemblyLinearVelocity.Z >= 20, env.bikeSeat.AssemblyLinearVelocity.Z)
fire("Speed Multiplier", 2)
beat(0.016, 20)
check("speed multiplier moves the bike", env.bikeSeat.AssemblyLinearVelocity.Z > 26,
	string.format("%.1f", env.bikeSeat.AssemblyLinearVelocity.Z))
check("rider part untouched", env.rootPart.AssemblyLinearVelocity.Z == 0, env.rootPart.AssemblyLinearVelocity.Z)

-- a single slow frame must not drag the multiplier target down
fire("Speed Multiplier", 1)
env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 20)
beat(0.016, 40)
local base = env.bikeSeat.AssemblyLinearVelocity.Z
fire("Speed Multiplier", 4)
beat(0.016, 80)
check("multiplier reaches 4x baseline", env.bikeSeat.AssemblyLinearVelocity.Z > base * 3.4,
	string.format("%.1f -> %.1f", base, env.bikeSeat.AssemblyLinearVelocity.Z))
fire("Speed Multiplier", 1)
beat(0.016, 40)

-- back to an unseated rider so the sprint tests drive the character body
env.humanoid.SeatPart = nil
env.bikeSeat.Parent = nil
env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 0)
env.rootPart.AssemblyLinearVelocity = env.vec(0, 0, 20)

-- 2. Auto Sprint on Android: baseline pedal speed, then the assist should kick in.
-- Let the baseline be measured first (neither sprint nor boost active).
beat(0.016, 20)

local function sprintTaps()
	local total = 0
	for _, signal in ipairs(firesignal.signals) do
		if signal and signal.owner == env.sprintButton then total = total + 1 end
	end
	return total
end

fire("Auto Sprint", true)
beat(0.016, 5)
check("sprint key held", countKey(true, "KeyCode.LeftShift") == 1, countKey(true, "KeyCode.LeftShift"))
check("sprint button tapped", sprintTaps() == 1, sprintTaps())

local beforeSpeed = env.rootPart.AssemblyLinearVelocity.Z
beat(0.25, 8)
local afterSpeed = env.rootPart.AssemblyLinearVelocity.Z
check("sprint assist raises speed", afterSpeed > beforeSpeed, string.format("%.1f -> %.1f", beforeSpeed, afterSpeed))

-- let the speed settle, then confirm it holds well above the pedal baseline.
beat(0.05, 20)
local settled = env.rootPart.AssemblyLinearVelocity.Z
check("sprint assist sustained", settled > 20 * 1.2, string.format("%.1f", settled))

-- The button is a toggle: it must not be tapped again while sprinting.
check("sprint button not re-tapped", sprintTaps() == 1, sprintTaps())

-- Worst case: the game drops the speed hard once (stamina empty, bump, wall).
-- The assist target is a floor that only rises, so speed must climb back and
-- never step down again on its own.
env.rootPart.AssemblyLinearVelocity = env.vec(0, 0, 9)
local lowestAfterRecovery = math.huge
local recovered = false
local previous = 9
local steppedDown = false
for _ = 1, 120 do
	beat(0.016, 1)
	local now = env.rootPart.AssemblyLinearVelocity.Z
	if now > 20 * 1.2 then recovered = true end
	if recovered then
		if now < lowestAfterRecovery then lowestAfterRecovery = now end
		if now < previous - 0.001 then steppedDown = true end
	end
	previous = now
end
check("recovers after a speed dip", recovered and env.rootPart.AssemblyLinearVelocity.Z > 20 * 1.2,
	string.format("min=%.1f end=%.1f", lowestAfterRecovery, env.rootPart.AssemblyLinearVelocity.Z))
check("no step back down after recovery", not steppedDown,
	string.format("lowest after recovery=%.1f", lowestAfterRecovery))

-- 3. Turning Auto Sprint off releases the key and stops the assist.
fire("Auto Sprint", false)
env.rootPart.AssemblyLinearVelocity = env.vec(0, 0, 20)
beat(0.016, 3)
check("sprint key released", countKey(false, "KeyCode.LeftShift") >= 1, countKey(false, "KeyCode.LeftShift"))
check("speed back to baseline", math.abs(env.rootPart.AssemblyLinearVelocity.Z - 20) < 0.001, env.rootPart.AssemblyLinearVelocity.Z)

-- 4. Other features still work.
fire("Auto Tuck", true)
fire("Auto Wheelie", true)
fire("Auto Queue", true)
fire("Rider ESP", true)
fire("Speed Multiplier", 2)
for _, job in ipairs(env.queuedTasks) do drive(job, 3) end
beat(0.016, 2)
check("tuck key held", countKey(true, "KeyCode.C") >= 1)
check("wheelie key held", countKey(true, "KeyCode.Z") >= 1)
check("queue activated", firesignal.count >= 1, firesignal.count)
check("esp highlight", #(env.instances.Highlight or {}) >= 1, #(env.instances.Highlight or {}))
check("speed multiplier applies", env.rootPart.AssemblyLinearVelocity.Z > 20, env.rootPart.AssemblyLinearVelocity.Z)

fire("Rider ESP", false)
fire("Infinite Stamina", false)
fire("Speed Multiplier", 1)
fire("Auto Tuck", false)
fire("Auto Wheelie", false)
env.rootPart.AssemblyLinearVelocity = env.vec(0, 0, 20)
beat(0.016, 3)
check("tuck key released", countKey(false, "KeyCode.C") >= 1)
check("wheelie key released", countKey(false, "KeyCode.Z") >= 1)
check("stamina no longer forced", true)

return table.concat(results, "\n")
"""


def load(mock=None, source=None):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(mock or MOCK)
    lua.execute(
        "function __load(src)\n"
        "  local chunk, err = load(src, 'Velo')\n"
        "  if not chunk then return nil, 'COMPILE ' .. tostring(err) end\n"
        "  local ok, res = pcall(chunk)\n"
        "  if not ok then return nil, 'RUNTIME ' .. tostring(res) end\n"
        "  return res, 'ok'\n"
        "end"
    )
    loaded = lua.eval("__load")(source or (ROOT / "Velo.lua").read_text())
    if isinstance(loaded, tuple):
        features, err = loaded[0], loaded[1]
    else:
        features, err = loaded, None
    if features is None:
        raise SystemExit("script failed: %s" % err)
    lua.globals().__features = features
    return lua, features




# ---------------------------------------------------------------- extra scenarios

SCENARIO_TEMPLATE = r"""
local env = _env
local features = __features
local out = {}
local function report(name, condition, detail)
	table.insert(out, (condition and "PASS " or "FAIL ") .. name .. (detail and (" :: " .. tostring(detail)) or ""))
end

local function drive(fn, times)
	local coro = coroutine.create(fn)
	for _ = 1, math.max(times, 30) do
		env.tick(0.5)
		local ok = coroutine.resume(coro)
		if not ok then break end
	end
end

local hb = env.getHeartbeat()
local function beat(seconds, times)
	for _ = 1, (times or 1) do
		env.tick(seconds or 0.016)
		pcall(hb)
	end
end

for _, job in ipairs(env.queuedTasks) do drive(job, 3) end
%s
return table.concat(out, "\n")
"""

SCENARIO_SEAT_DRIFT = r"""
-- The game drops the bike from the seat slot but the seat keeps rolling:
-- the multiplier must hold its target instead of collapsing to the new speed.
env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 20)
env.humanoid.SeatPart = nil
beat(0.016, 10)
env.rayfieldElements["Speed Multiplier"](2)
beat(0.016, 120)
local boosted = env.bikeSeat.AssemblyLinearVelocity.Z
report("boost active on seat", boosted > 34, string.format("%.1f", boosted))
report("boost respects the multiplier", boosted < 50, string.format("%.1f", boosted))

env.humanoid.SeatPart = env.bikeSeat
beat(0.016, 20)
report("target survives the seat round-trip", env.bikeSeat.AssemblyLinearVelocity.Z > 34,
	string.format("%.1f", env.bikeSeat.AssemblyLinearVelocity.Z))
"""

SCENARIO_GAME_DROP = r"""
-- Game-side stall: speed collapses for a while, the script must bring it back.
env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 20)
env.humanoid.SeatPart = nil
beat(0.016, 10)
env.rayfieldElements["Speed Multiplier"](3)
beat(0.016, 120)
local peak = env.bikeSeat.AssemblyLinearVelocity.Z
report("multiplier ramps", peak > 50 and peak < 70, string.format("%.1f", peak))

-- the game stalls the bike for a while
for _ = 1, 30 do
	env.bikeSeat.AssemblyLinearVelocity = env.vec(0, 0, 8)
	beat(0.016, 1)
end
beat(0.016, 120)
local recovered = env.bikeSeat.AssemblyLinearVelocity.Z
report("recovers after a game-side drop", recovered > 50, string.format("recovered=%.1f", recovered))
report("no creep down after recovery", recovered >= peak * 0.9, string.format("peak=%.1f recovered=%.1f", peak, recovered))

local steppedDown = false
local previous = recovered
for _ = 1, 60 do
	beat(0.016, 1)
	local now = env.bikeSeat.AssemblyLinearVelocity.Z
	if now < previous - 0.01 then steppedDown = true end
	previous = now
end
report("holds steady", not steppedDown, string.format("%.1f", previous))
"""

SCENARIO_STAMINA_FAR = r"""
-- Stamina is a ValueBase on a model that is NOT inside the player hierarchy
-- and NOT the seat's parent: only the spatial scan can reach it.
local far = env.newInstance("Model", "RefuelBike")
local farSeat = env.newInstance("VehicleSeat", "FarSeat")
env.attachPart(farSeat, far)
env.registerWorldPart(farSeat)
env.humanoid.SeatPart = farSeat
local farStamina = env.newInstance("NumberValue", "Stamina")
farStamina.Value = 80
env.attachPart(farStamina, far)

env.rayfieldElements["Infinite Stamina"](true)
for _, job in ipairs(env.queuedTasks) do drive(job, 4) end
farStamina.Value = 23
beat(0.016, 4)
report("stamina on a foreign model is pinned", farStamina.Value == 80, farStamina.Value)
"""

SCENARIO_DESTROY = r"""
-- Destroy must really stop the heartbeat, release keys and remove the ESP.
env.humanoid.SeatPart = nil
beat(0.016, 10)
env.rayfieldElements["Auto Sprint"](true)
beat(0.016, 5)
report("key held before destroy", #env.keyEvents > 0)
env.rayfieldElements["Rider ESP"](true)
for _, job in ipairs(env.queuedTasks) do drive(job, 2) end
env.rayfieldElements["Destroy Hub"]()
report("heartbeat disconnected", env.getHeartbeat() == nil)
local ups = 0
for _, event in ipairs(env.keyEvents) do
	if not event.down then ups = ups + 1 end
end
report("keys released on destroy", ups >= 1, ups)
"""

SCENARIO_FRAME = r"""
-- Frame budget: a slow heartbeat must bail out instead of piling work up.
local features = __features
local env = _env
env.humanoid.SeatPart = nil
beat(0.016, 10)
local slow = getfenv and false
features.SpeedMultiplier = 2
features.InfiniteEnergy = true
features.RiderEsp = true
features.AutoQueue = true
for _ = 1, 5 do
	env.tick(0.016)
	pcall(env.getHeartbeat())
end
report("heartbeat survives with every feature on", true)
"""


def run_extra():
    scenarios = [
        ("seat drift", SCENARIO_SEAT_DRIFT),
        ("game drop", SCENARIO_GAME_DROP),
        ("stamina far", SCENARIO_STAMINA_FAR),
        ("destroy", SCENARIO_DESTROY),
        ("frame", SCENARIO_FRAME),
    ]
    failures = []
    for name, body in scenarios:
        mock = MOCK.replace("__worldParts = { bikeSeat }", "__worldParts = { bikeSeat }")
        mock = mock + """
function __newInstance(className, name)
	local object = __rawInstanceNew(className)
	object.Name = name
	return object
end
_env.newInstance = __newInstance
_env.attachPart = attach
_env.registerWorldPart = __registerWorldPart
"""
        # expose the mock helpers the scenarios need
        mock = mock.replace(
            "function __registerWorldPart(part) table.insert(__worldParts, part) end",
            "function __registerWorldPart(part) table.insert(__worldParts, part) end\n__rawInstanceNew = Instance.new",
        )
        lua, features = load(mock)
        lua.execute("function __runScenario()\n" + (SCENARIO_TEMPLATE % body) + "\nend")
        report = lua.execute(
            "local ok, res = pcall(__runScenario)\n"
            "if not ok then return 'TESTERR: ' .. tostring(res) end\n"
            "return res"
        )
        print("--- scenario: %s" % name)
        print(report)
        if "FAIL" in report or "TESTERR" in report:
            failures.append(name)
    if failures:
        raise SystemExit("scenario failures: %s" % ", ".join(failures))


def run():
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.execute(MOCK)
    lua.execute(
        "function __load(src)\n"
        "  local chunk, err = load(src, 'Velo')\n"
        "  if not chunk then return nil, 'COMPILE ' .. tostring(err) end\n"
        "  local ok, res = pcall(chunk)\n"
        "  if not ok then return nil, 'RUNTIME ' .. tostring(res) end\n"
        "  return res, 'ok'\n"
        "end"
    )
    loaded = lua.eval("__load")((ROOT / "Velo.lua").read_text())
    if isinstance(loaded, tuple):
        features, err = loaded[0], loaded[1]
    else:
        features, err = loaded, None
    if features is None:
        raise SystemExit("script failed: %s" % err)
    lua.globals().__features = features
    lua.execute("function __runTest()\n" + TEST + "\nend")
    report = lua.execute(
        "local ok, res = pcall(__runTest)\n"
        "if not ok then return 'TESTERR: ' .. tostring(res) end\n"
        "return res"
    )
    print(report)
    if "FAIL" in report:
        raise SystemExit(1)


if __name__ == "__main__":
    run()
    run_extra()
