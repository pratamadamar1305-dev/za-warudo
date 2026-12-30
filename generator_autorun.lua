-- D Hub: one-paste generator runner (Forsaken). Safe to run in the LOBBY:
-- it loads the hub, turns on Open Nearest + Auto Solve, then waits. Generators
-- only exist once a round starts, so it acts when the round map appears.
-- It prints only when the status changes.
local HUB_URL = "https://raw.githubusercontent.com/pratamadamar1305-dev/za-warudo/21e408f3a0e0a8e0087f218eaa3ec594c9eb7d18/Forsaken.lua"
if not getgenv().ForsakenDHub then
    loadstring(game:HttpGet(HUB_URL))()
end
local hub = getgenv().ForsakenDHub
hub.Config.GenAutoSolve = true
hub.Config.GenAutoOpen = true
hub.gen.speed(0.08)
print("[autorun] on: open nearest + auto solve, 0.08 s/step. Waiting for a round...")

-- Lobby self-check: prints what this executor and this game build provide, so
-- one lobby run already gives something to debug. It changes no game state.
task.spawn(function()
    local function fn(name)
        local ok, v = pcall(function() return getgenv()[name] end)
        if ok and v ~= nil then return v end
        return rawget(_G, name)
    end
    local function kind(name) return type(fn(name)) == "function" and "yes" or "NO" end
    local Players = game:GetService("Players")
    local Workspace = game:GetService("Workspace")
    local rs = game:GetService("ReplicatedStorage")
    local function names(inst)
        if not inst then return "(missing)" end
        local out = {}
        for _, c in ipairs(inst:GetChildren()) do table.insert(out, c.Name) end
        return #out > 0 and table.concat(out, ", ") or "(empty)"
    end
    local function path(root, ...)
        local cur = root
        for _, n in ipairs({ ... }) do
            if not cur then return nil end
            cur = cur:FindFirstChild(n)
        end
        return cur
    end
    local okId, exec = pcall(function() return identifyexecutor() end)
    print("[selfcheck] executor: " .. (okId and tostring(exec) or "unknown"))
    print("[selfcheck] hookfunction=" .. kind("hookfunction") .. " getgc=" .. kind("getgc")
        .. " fireproximityprompt=" .. kind("fireproximityprompt") .. " getgenv=" .. kind("getgenv"))
    print("[selfcheck] Workspace.Map=" .. tostring(path(Workspace, "Map") ~= nil)
        .. " Map.Ingame=" .. tostring(path(Workspace, "Map", "Ingame") ~= nil))
    print("[selfcheck] Modules.Minigames: " .. names(path(rs, "Modules", "Minigames")))
    print("[selfcheck] Systems.Player.Game.Minigames: " .. names(path(rs, "Systems", "Player", "Game", "Minigames")))
    local lp = Players.LocalPlayer
    print("[selfcheck] PlayerGui: " .. names(lp and lp:FindFirstChild("PlayerGui")))
end)

local Workspace = game:GetService("Workspace")
local function inRound()
    local ok, res = pcall(function()
        local map = Workspace:FindFirstChild("Map")
        return map ~= nil and map:FindFirstChild("Ingame") ~= nil
    end)
    return ok and res
end

local lastKey = nil
while getgenv().ForsakenDHub == hub do
    local s = hub.gen.state()
    local round = inRound()
    local key = table.concat({ tostring(round), tostring(s.phase), tostring(s.puzzleType), tostring(s.lastError) }, "|")
    if key ~= lastKey then
        lastKey = key
        if not round then
            print("[autorun] lobby: waiting for a round to start")
        else
            print("[check] round=yes phase=" .. tostring(s.phase) .. " puzzle=" .. tostring(s.puzzleType) .. " err=" .. tostring(s.lastError))
        end
    end
    task.wait(3)
end
print("[autorun] hub was stopped; re-run this script to start again")
