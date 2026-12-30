-- D Hub: one-paste generator runner (Forsaken). Loads the hub, turns on
-- Open Nearest + Auto Solve, and prints status every 3 seconds.
local HUB_URL = "https://raw.githubusercontent.com/pratamadamar1305-dev/za-warudo/a67de44002d75a3243f67f7ac90dc4a6a9126575/Forsaken.lua"
if not getgenv().ForsakenDHub then
    loadstring(game:HttpGet(HUB_URL))()
end
local hub = getgenv().ForsakenDHub
hub.Config.GenAutoSolve = true
hub.Config.GenAutoOpen = true
hub.gen.speed(0.08)
print("[autorun] generators on: open nearest + auto solve, 0.08 s/step")
task.spawn(function()
    for i = 1, 60 do
        task.wait(3)
        local s = hub.gen.state()
        print("[check]", i, "phase=" .. tostring(s.phase), "puzzle=" .. tostring(s.puzzleType), "err=" .. tostring(s.lastError))
    end
end)
