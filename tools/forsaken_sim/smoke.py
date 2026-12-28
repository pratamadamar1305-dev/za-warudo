"""Turn every boolean feature on, run the simulated round for a while, and report errors."""
import os, sys
from lupa import LuaRuntime
here = os.path.dirname(os.path.abspath(__file__))
script = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "..", "Forsaken.lua")
lua = LuaRuntime(unpack_returned_tuples=True, register_eval=False)
lua.execute(open(os.path.join(here, "env.lua"), encoding="utf-8").read())
lua.execute("_G.__cfg = { size=5, layers=2, failFirst=0, count=2, killer=true }")
lua.execute(open(os.path.join(here, "world.lua"), encoding="utf-8").read())
lua.execute(open(script, encoding="utf-8").read())
lua.execute("_G.__cfg.killer = true")
lua.execute(r'''
local api = getgenv().ForsakenDHub
local on, off = {}, {}
for k, v in pairs(api.Config) do
  if type(v) == "boolean" then api.Config[k] = true; on[#on+1] = k end
end
api.gen.speed(0.01)
_G.__toggled = #on
''')
print("toggled on:", lua.eval("_G.__toggled"))
lua.execute("_G.__frames(1800, 1/60)")  # 30 s
print(lua.eval(r'''(function()
  local st = getgenv().ForsakenDHub.gen.state()
  local prog = {}
  for _, g in ipairs(_G.__gens) do prog[#prog+1] = tostring(g.gen:GetAttribute('Progress')) end
  return string.format("progress=[%s] heartbeat_errors=%s coroutine_errors=%s", table.concat(prog, ","), tostring(_G.__errs or 0), "-")
end)()'''))
out = lua.eval("_G.__dump()")
errs = [l for l in out.splitlines() if "error" in l.lower()]
print("error lines:", len(errs))
for l in errs[:15]: print("  ", l)
