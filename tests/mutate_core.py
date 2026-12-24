# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Tyler Vigario
"""Mutation check for tests/test_core.lua: break the core one way at a time, and require
that at least one scenario fails each time. A mutation that every scenario passes is
behaviour the tests do not pin down.

    python tests/mutate_core.py [<core .lua>] [<lua exe>]

Defaults: the mod's own core file, and `lua` on PATH. The core as it is must pass every
scenario first: were it already failing, every mutation would look caught. Each broken copy
goes in a temporary folder; the mod's own file is only read. The runs share out over the
processor's cores.
"""
import concurrent.futures
import pathlib
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
TEST = HERE / "test_core.lua"
CORE = HERE.parent / "Contents/mods/ModProfiler/42/media/lua/shared/!!!!_ModProfiler.lua"
SCENARIOS = ("sp", "sp-off", "server", "server-sample", "server-exact", "client-default", "client-optin")

MUTATIONS = {
    "no self-time subtraction": ("local selfT = dt - (child[myDepth] or 0)", "local selfT = dt"),
    "off still times":          ("if not measuring then return fn(...) end", "if false then return fn(...) end"),
    "depth not restored":       ("    depth = myDepth - 1\n", "\n"),
    "no tick depth reset":      ("    depth = 0\n    local t = msNow()", "    local t = msNow()"),
    "remove loses wrapper":     ("if w ~= nil then return remove(w) end", "if false then return remove(w) end"),
    "no child accounting":      ("child[myDepth - 1] = (child[myDepth - 1] or 0) + dt", "local _ = dt"),
    "never switches to ns":     ("if MP.clockName ~= \"ns\" and nsAvailable() then", "if false then"),
    "no hitch record":          ("            hitches = hitches + 1\n", "\n"),
    "switch ignored":           ("    measuring = on == true", "    local _ = on"),
    "client default on":        ("MP.defaultMeasure = not onClient", "MP.defaultMeasure = true"),
    "nested call skipped":      ("if stride > 1 and depth == 0 then", "if stride > 1 then"),
    "weight ignored":           ("rec.total = rec.total + selfT * weight", "rec.total = rec.total + selfT"),
    "never samples":            ("    if not cfg.sample then return 1 end", "    do return 1 end"),
    "exact mode ignored":       ("    if not cfg.sample then return 1 end", "    if false then return 1 end"),
    "stride not applied":       ("        stride = n\n", "\n"),
    "returns dropped":          ("    return ...\nend", "    return\nend"),
}


def scenario(lua, core, name):
    """One scenario's run against one core file."""
    return subprocess.run([lua, str(TEST), str(core), name], capture_output=True, text=True, timeout=60)


def main(core=CORE, lua="lua"):
    src = pathlib.Path(core).read_text(encoding="utf-8")
    for name, (old, _) in MUTATIONS.items():
        if src.count(old) != 1:
            print(f"{name}: its text is in the core {src.count(old)} times, not once, so it breaks nothing it names")
            return 1

    with tempfile.TemporaryDirectory() as tmp, concurrent.futures.ThreadPoolExecutor() as pool:
        cores = {"as it is": pathlib.Path(core)}
        for i, (name, (old, new)) in enumerate(MUTATIONS.items()):
            cores[name] = pathlib.Path(tmp) / f"core{i}.lua"
            cores[name].write_text(src.replace(old, new), encoding="utf-8", newline="\n")
        runs = {name: [pool.submit(scenario, lua, path, s) for s in SCENARIOS] for name, path in cores.items()}
        failed = {name: [s for s, r in zip(SCENARIOS, rs) if r.result().returncode] for name, rs in runs.items()}

    if failed.pop("as it is"):
        print("the core fails its scenarios before anything is broken, so nothing here can be judged")
        return 1
    for name, caught in failed.items():
        print(f"{name:26} {'caught by ' + ', '.join(caught) if caught else 'MISSED'}")
    caught = sum(1 for c in failed.values() if c)
    print(f"{caught} of {len(MUTATIONS)} mutations caught")
    return 0 if caught == len(MUTATIONS) else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:3]))
