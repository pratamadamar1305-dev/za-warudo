#!/usr/bin/env bash
# Run every simulated scenario against a Forsaken.lua and print one RESULT line each.
# usage: tools/forsaken_sim/matrix.sh [path/to/Forsaken.lua]
here="$(cd "$(dirname "$0")" && pwd)"
script="${1:-$here/../../Forsaken.lua}"
run() { printf '%-44s ' "$*"; python3 "$here/run.py" "$script" "$@" 2>&1 | grep RESULT || echo "CRASH"; }
run
run --kinds blob
run --kinds gear --count 3 --gears 20
run --kinds flow,blob,gear,lock --count 4 --gears 20
run --kinds lock
run --kinds flow,blob,lock --count 3
run --count 5
run --size 7 --pairs 8
run --fail-first 20
run --ui-first 0.5
run --module-late 5 --prompt-ready 6
run --weak
run --no-fpp --count 3
run --start-fail --count 5
echo -n "defaults: open nearest, killer far         "; python3 "$here/defaults_check.py" "$script" --count 3 --seconds 20 | grep progress
echo -n "defaults: auto farm x3, killer far         "; python3 "$here/defaults_check.py" "$script" --farm --count 3 --seconds 200 | grep progress
python3 "$here/smoke.py" "$script" | sed 's/^/smoke: /'
