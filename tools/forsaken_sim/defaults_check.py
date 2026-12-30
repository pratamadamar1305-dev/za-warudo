"""Run Open Nearest / Auto Farm with the hub's DEFAULT safety settings
(GenAvoidKiller on, GenPairDelay default), and print the order generators open in.
usage: python3 defaults_check.py Forsaken.lua [--farm] [--killer-near] [--count N] [--seconds S]"""
import argparse, os, sys
from lupa import LuaRuntime
here = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument("script"); ap.add_argument("--farm", action="store_true")
ap.add_argument("--killer-near", action="store_true"); ap.add_argument("--count", type=int, default=3)
ap.add_argument("--seconds", type=float, default=120); a = ap.parse_args()
lua = LuaRuntime(unpack_returned_tuples=True, register_eval=False)
lua.execute("_G.print = _G.print or print")
lua.execute(open(os.path.join(here, "env.lua"), encoding="utf-8").read())
lua.execute("_G.__noHook = false")
lua.execute(f"_G.__cfg = {{ size=5, layers=5, failFirst=0, count={a.count}, kinds={{'flow'}}, killer={'true' if a.killer_near else 'false'}, debug=true }}")
lua.execute(open(os.path.join(here, "world.lua"), encoding="utf-8").read())
lua.execute(open(a.script, encoding="utf-8").read())
lua.execute(f"""
local api = getgenv().ForsakenDHub
api.Config.GenAutoOpen = {'false' if a.farm else 'true'}
api.Config.GenAutoFarm = {'true' if a.farm else 'false'}
api.Config.GenAutoSolve = {'true' if a.farm else 'false'}
api.Config.GenAvoidKiller = true
api.Config.GenTeleport = true
api.gen.speed(0.01)
""")
if not a.killer_near:
    lua.execute("if _G.__killer then _G.__killer.HumanoidRootPart.Position = Vector3.new(9999,5,9999) end")
lua.execute(f"_G.__frames({int(a.seconds*60)}, 1/60)")
print(lua.eval("""(function()
  local prog = {}
  for _, g in ipairs(_G.__gens) do prog[#prog+1] = tostring(g.gen:GetAttribute('Progress')) end
  local st = getgenv().ForsakenDHub.gen.state()
  return string.format('progress=[%s] layersDone=%s opened=%s lastError=%s', table.concat(prog, ','), tostring(_G.__stats.layersDone), tostring(_G.__stats.opened), tostring(st.lastError))
end)()"""))
