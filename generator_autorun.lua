-- D Hub: one-paste generator runner (Forsaken). Safe to run in the LOBBY:
-- it loads the hub, turns on Open Nearest + Auto Solve, then waits. Generators
-- only exist once a round starts, so it acts when the round map appears.
-- It prints only when the status changes.
local HUB_URL = "https://raw.githubusercontent.com/pratamadamar1305-dev/za-warudo/98f1658cdc5465f86aa922892b7932d3a925d58c/Forsaken.lua"
if not getgenv().ForsakenDHub then
    loadstring(game:HttpGet(HUB_URL))()
end
local hub = getgenv().ForsakenDHub
hub.Config.GenAutoSolve = true
hub.Config.GenAutoOpen = true
hub.gen.speed(0.08)
print("[autorun] on: open nearest + auto solve, 0.08 s/step. Waiting for a round...")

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
