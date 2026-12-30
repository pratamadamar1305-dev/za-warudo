# Forsaken simulator

Headless harness that runs `Forsaken.lua` against a fake Roblox environment, so the
generator pipeline can be tested without the game.

- `env.lua`: Roblox API mock (instances, services, Vector3/CFrame, frame-stepped
  `task.wait`/`task.spawn`, `hookfunction` that really replaces functions).
- `world.lua`: one or more generators (`Workspace.Map.Ingame.Generator` with
  `Main.Prompt` and `Positions`), the Flow minigame module at the path the hub
  uses, and a Dot-Numberlink puzzle with five layers. Solved layers advance
  progress; the next layer opens after a delay.
- `run.py`: runs the script and prints the final generator state.

```
pip install --break-system-packages lupa
python3 tools/forsaken_sim/run.py Forsaken.lua                    # happy path
python3 tools/forsaken_sim/run.py Forsaken.lua --count 5          # all five generators
python3 tools/forsaken_sim/run.py Forsaken.lua --fail-first 20    # prompt ignores the first 20 presses
python3 tools/forsaken_sim/run.py Forsaken.lua --module-late 5 --prompt-ready 6   # modules load after start
python3 tools/forsaken_sim/run.py Forsaken.lua --weak             # no hookfunction (expected: solving unsupported)
python3 tools/forsaken_sim/run.py Forsaken.lua --size 7 --pairs 8
```

Per-minigame runs: `--kinds flow|blob|gear|lock` (comma list, dealt per layer),
`--gears N` (gear pickups on the map), `--speed S` (seconds per step), `--start-fail` (Dot session errors in :Start(), board only reachable via getgc),
`--spawn-late S` (generators appear S seconds in, as at round start), `--debug`
(prints every open/finish/window event with the simulated time).

Limits: the mock does not reproduce the real game's UI names, timing, or board
rules. Dot, Blob, Lock and Gear are modelled from the wiki rules and the hub's
own API usage; none has been run in the real game. Gear supply is finite (no
respawn), so more gears than `--gears` stops with an honest "no gears" error.
The seconds-per-step slider drives Dot and Blob; Gear uses its own turn delay
and Lock follows the game's rotation.

## Test matrix

`tools/forsaken_sim/matrix.sh Forsaken.lua` runs every scenario and prints one line
each. Last run on this branch (all generators finish unless noted):

| scenario | result |
|---|---|
| Dot Numberlink only | 5/5 layers |
| Blob (Connect) only | 5/5 layers |
| Lock only | 5/5 layers |
| Gear only | 5/5 layers |
| Gear, 3 generators, 20 gears | 15/15 layers |
| Flow + Blob + Gear + Lock across 4 generators | 20/20 layers |
| Flow + Blob + Lock across 3 generators | 15/15 layers |
| five generators (Generator Auto Farm) | 25/25 layers |
| 7x7 board, 8 pairs | 5/5 layers |
| prompt ignores first 20 presses | recovers, 5/5 |
| puzzle UI appears 0.5 s before the board | 5/5 |
| minigame modules load 5 s after start, generator opened at 6 s | 5/5 |
| weak executor (no hookfunction) | not supported; says so in the console |
| no fireproximityprompt (Delta sUNC lists it as failing): hold API only | 15/15 |
| Dot session errors in :Start(), hook never captures it (seen in a real round); board found via getgc | 25/25 |
| smoke: all 41 boolean features on, killer present | 0 errors in 30 s |


`defaults_check.py Forsaken.lua [--farm] [--killer-near]` runs Open Nearest or Auto
Farm with the hub's default safety settings (killer avoidance on) and prints the
progress. Open Nearest opens only the nearest generator; Auto Farm takes them
nearest-first (checked: gen 1, then 2, then 3). With the killer three studs away,
the hub holds at 0 without error.
