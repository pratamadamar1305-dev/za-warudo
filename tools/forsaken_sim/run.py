"""Run Forsaken.lua against the simulated round.

usage: python3 run.py [path/to/Forsaken.lua] [--fail-first N] [--seconds S] [--weak] [--size N] [--layers N]
Prints the generator's final state and any script errors.
"""
import argparse, os, sys
from lupa import LuaRuntime

here = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument("script", nargs="?", default=os.path.join(here, "..", "..", "Forsaken.lua"))
ap.add_argument("--fail-first", type=int, default=0)
ap.add_argument("--seconds", type=float, default=120)
ap.add_argument("--weak", action="store_true", help="no hookfunction (weak executor)")
ap.add_argument("--size", type=int, default=5)
ap.add_argument("--layers", type=int, default=5)
ap.add_argument("--autosolve", type=int, default=1)
ap.add_argument("--autoopen", type=int, default=1)
ap.add_argument("--speed", type=float, default=0.01)
ap.add_argument("--verbose", action="store_true")
ap.add_argument("--module-late", type=float, default=0)
ap.add_argument("--ui-first", type=float, default=0)
ap.add_argument("--pairs", type=int, default=4)
ap.add_argument("--count", type=int, default=1)
ap.add_argument("--prompt-ready", type=float, default=0)
ap.add_argument("--no-fpp", action="store_true", help="no fireproximityprompt; use the prompt hold API")
ap.add_argument("--spawn-late", type=float, default=0, help="generators appear this many seconds in (lobby first)")
ap.add_argument("--start-fail", action="store_true", help="flow session errors in :Start(); the hook never captures it, the board is only reachable via getgc")
ap.add_argument("--debug", action="store_true")
ap.add_argument("--gears", type=int, default=8)
ap.add_argument("--kinds", default="flow", help="comma list of flow,blob,lock dealt in order per layer")
a = ap.parse_args()

lua = LuaRuntime(unpack_returned_tuples=True, register_eval=False)
lua.execute(open(os.path.join(here, "env.lua"), encoding="utf-8").read())
kinds_lua = "{" + ", ".join(chr(34) + k + chr(34) for k in a.kinds.split(",")) + "}"
lua.execute(f"_G.__cfg = {{ size={a.size}, layers={a.layers}, failFirst={a.fail_first}, moduleLateSec={a.module_late}, uiFirstSec={a.ui_first}, pairs={a.pairs}, count={a.count}, promptReadySec={a.prompt_ready}, gearCount={a.gears}, debug={'true' if a.debug else 'false'}, noFpp={'true' if a.no_fpp else 'false'}, spawnLate={a.spawn_late}, startFail={'true' if a.start_fail else 'false'}, kinds={kinds_lua} }}")
if a.weak:
    lua.execute("_G.__noHook = true; hookfunction = nil; getgc = nil")
lua.execute(open(os.path.join(here, "world.lua"), encoding="utf-8").read())
lua.execute(open(a.script, encoding="utf-8").read())
lua.execute(f"""
local api = getgenv().ForsakenDHub
api.Config.GenAutoOpen = {"true" if a.autoopen else "false"}
api.Config.GenAutoSolve = {"true" if a.autosolve else "false"}
api.Config.GenAvoidKiller = false
api.Config.GenTeleport = true
api.gen.speed({a.speed})
api.Config.GenPairDelay = 0
""")
frames = int(a.seconds * 60)
lua.execute(f"_G.__frames({frames}, 1/60)")
st = lua.eval("(function() local s = getgenv().ForsakenDHub.gen.state(); return s end)()")
out = lua.eval("""(function()
  local st = getgenv().ForsakenDHub.gen.state()
  local prog = {}
  for _, g in ipairs(_G.__gens) do prog[#prog+1] = tostring(g.gen:GetAttribute('Progress')) end
  return string.format('progress=[%s] layersDone=%s presses=%s opened=%s phase=%s active=%s lastError=%s errors=%s',
    table.concat(prog, ','), tostring(_G.__stats.layersDone), tostring(_G.__stats.presses),
    tostring(_G.__stats.opened), tostring(st.phase), tostring(st.active), tostring(st.lastError), tostring(_G.__errs or 0))
end)()""")
print("RESULT", out)
if a.verbose:
    print(lua.eval("_G.__dump()"))
