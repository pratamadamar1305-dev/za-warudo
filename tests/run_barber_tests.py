#!/usr/bin/env python3
"""Compile the shipped standalone script and run deterministic Luau regression tests.

Requires official luau + luau-compile executables on PATH, or LUAU_BIN and
LUAU_COMPILE_BIN. No Python packages, network access, or Roblox login required.
The generated files and locally built toolchain stay in ignored .cache/.
"""
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".cache" / "barber-tests"


def executable(env, name):
    value = os.environ.get(env) or shutil.which(name)
    local = ROOT / ".cache" / "luau-0.748" / name
    if not value and local.is_file():
        value = str(local)
    if not value:
        raise SystemExit("Install official Luau CLI or set {} (missing {}).".format(env, name))
    return value


def run(command):
    subprocess.run(command, cwd=str(ROOT), check=True, timeout=90)


def main():
    luau = executable("LUAU_BIN", "luau")
    compiler = executable("LUAU_COMPILE_BIN", "luau-compile")
    source = (ROOT / "BarberEmpire.lua").read_text()
    run([compiler, "--null", str(ROOT / "BarberEmpire.lua")])
    start, end = "-- BEGIN TESTABLE CORE\n", "-- END TESTABLE CORE"
    assert source.count(start) == 1 and source.count(end) == 1
    core = source.split(start, 1)[1].split(end, 1)[0]
    CACHE.mkdir(parents=True, exist_ok=True)
    core_test = CACHE / "core.spec.luau"
    core_test.write_text(core + "\n" + (ROOT / "tests/barber_core.spec.luau").read_text())
    manual_start, manual_end = "-- BEGIN TESTABLE MANUAL\n", "-- END TESTABLE MANUAL"
    assert source.count(manual_start) == 1 and source.count(manual_end) == 1
    manual = source.split(manual_start, 1)[1].split(manual_end, 1)[0]
    manual_test = CACHE / "manual.spec.luau"
    manual_test.write_text(core + "\n" + manual + "\n"
                           + (ROOT / "tests/barber_manual.spec.luau").read_text())
    # Tests execute the actual full script with mocked Roblox APIs, not a reimplementation.
    delimiter = "======"
    assert "]{}]".format(delimiter) not in source
    runtime_test = CACHE / "runtime.spec.luau"
    runtime_test.write_text("local SCRIPT_SOURCE = [{}[\n{}\n]{}]\n".format(delimiter, source, delimiter)
                            + (ROOT / "tests/barber_runtime.spec.luau").read_text())
    run([luau, str(core_test)])
    run([luau, str(manual_test)])
    run([luau, str(runtime_test)])
    run(["git", "diff", "--check"])
    print("Compile, Auto Cut core, Manual core, mocked runtime tests, and diff check passed.")
    print("These are NOT a live Roblox/server or five-star gameplay test.")


if __name__ == "__main__":
    main()
