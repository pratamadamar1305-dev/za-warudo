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

Limits: the mock does not reproduce the real game's UI names, timing, or board
rules beyond Dot Numberlink. Blob, Gear and Lock are not simulated yet.
