# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Tyler Vigario
"""Every check a change must pass that needs nothing but this computer.

    python tests/check.py                 all of them
    python tests/check.py scenarios item  only those named
    python tests/check.py --hook          all of them, passing over one that cannot run here

    compiles    every Lua file in the mod and its tests compiles
    scenarios   the core does what tests/test_core.lua says, in each of its scenarios
    mutations   each way tests/mutate_core.py breaks the core fails a scenario
    item        the Workshop item is laid out as the game's uploader asks
    agrees      the version and the licence say the same wherever they are written
    zip         a release's zip, packed from the last commit, comes out the same each time

Each is a job in .github/workflows/ci.yml, which runs it by its name here, and the pre-push
hook runs them all. CI runs them on Lua 5.1, whose language the game's own engine, Kahlua,
follows. The Lua here is the `lua` and `luac` on PATH, or the ones the LUA and LUAC environment
variables name; a later version passes syntax that 5.1 refuses.

The first run in a clone switches on the git hooks in .github/hooks.
"""
import concurrent.futures
import contextlib
import io
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

import mutate_core

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools/release"))
import pack  # noqa: E402  (it is found only once its folder is on the path)

MODS = ROOT / "Contents/mods"
MOD = MODS / "ModProfiler"
MOD_INFO = MOD / "42/mod.info"
LICENCE = "AGPL-3.0-or-later"
LUA = os.environ.get("LUA", "lua")
LUAC = os.environ.get("LUAC", "luac")


def keys(path):
    """A `key=value` file, as the game reads mod.info and workshop.txt. A key given twice joins up."""
    found = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        key, eq, value = line.partition("=")
        if eq:
            found[key.strip()] = (found[key.strip()] + "\n" if key.strip() in found else "") + value.strip()
    return found


def compiles():
    problems = []
    files = sorted([*ROOT.glob("Contents/**/*.lua"), *ROOT.glob("tests/**/*.lua")])
    for path in files:
        run = subprocess.run([LUAC, "-p", str(path)], capture_output=True, text=True, timeout=60)
        if run.returncode:
            problems.append(run.stderr.strip())
    version = subprocess.run([LUAC, "-v"], capture_output=True, text=True, timeout=60)
    print(f"{len(files)} files, by {(version.stdout + version.stderr).split('  ')[0].strip()}")
    return problems


def scenarios():
    with concurrent.futures.ThreadPoolExecutor() as pool:
        runs = list(pool.map(lambda s: mutate_core.scenario(LUA, mutate_core.CORE, s), mutate_core.SCENARIOS))
    problems = []
    for name, run in zip(mutate_core.SCENARIOS, runs):
        print(run.stdout.strip())
        if run.returncode:
            problems.append(f"{name} failed {run.stderr.strip()}".strip())
    return problems


def mutations():
    return ["a mutation was missed, or could not be judged"] if mutate_core.main(lua=LUA) else []


# The rules are the ones the game's uploader states when it refuses an item: UI_WorkshopError_*
# in the game's media/lua/shared/Translate/EN. These are the types of file it will not take.
REFUSED = {".exe", ".dll", ".bat", ".sh", ".zip"}


def item():
    problems = []
    preview = ROOT / "preview.png"
    if not preview.is_file():
        problems.append("there is no preview.png, which every Workshop item needs")
    else:
        head = preview.read_bytes()[:24]
        if head[:8] != b"\x89PNG\r\n\x1a\n":
            problems.append("preview.png is not a PNG")
        elif (size := struct.unpack(">II", head[16:24])) != (256, 256):
            problems.append(f"preview.png is {size[0]} x {size[1]}, not exactly 256 x 256")
        if preview.stat().st_size > 1_000_000:
            problems.append("preview.png is larger than 1000 KB")

    for name in ("version", "title", "description", "tags", "visibility"):
        if not keys(ROOT / "workshop.txt").get(name):
            problems.append(f"workshop.txt has no {name}")

    problems += [f"Contents/ holds {p.name}, and only the folder mods/ is allowed there"
                 for p in (ROOT / "Contents").iterdir() if p != MODS]
    problems += [f"Contents/mods/ holds the file {p.name}, and only mod folders are allowed there"
                 for p in MODS.iterdir() if not p.is_dir()]
    problems += [f"{p.relative_to(ROOT).as_posix()} is a type of file the uploader refuses"
                 for p in MODS.rglob("*") if p.suffix.lower() in REFUSED]
    for name in ("name", "id", "description", "modversion", "versionMin"):
        if not keys(MOD_INFO).get(name):
            problems.append(f"mod.info has no {name}")
    return problems


def agrees():
    problems = []
    try:
        print(f"version {pack.recorded({path: (ROOT / path).read_bytes() for path in pack.VERSIONS})}")
    except ValueError as wrong:
        problems.append(str(wrong))

    # The mod's folder is all a Workshop subscriber gets, so the licence goes in it too.
    texts = [p.read_text(encoding="utf-8") for p in (ROOT / "LICENSE", MOD / "LICENSE")]
    if texts[0] != texts[1]:
        problems.append("the mod's LICENSE is not the repository's")
    for path in (ROOT / "README.md", ROOT / "workshop.txt", MOD_INFO):
        if LICENCE not in path.read_text(encoding="utf-8"):
            problems.append(f"{path.relative_to(ROOT).as_posix()} does not say {LICENCE}")
    for path in sorted([*MOD.rglob("*.lua"), *ROOT.glob("tests/*.lua"), *ROOT.glob("tests/*.py"),
                        *ROOT.glob("tools/**/*.py")]):
        head = "".join(path.read_text(encoding="utf-8").splitlines(keepends=True)[:2])
        if f"SPDX-License-Identifier: {LICENCE}\n" not in head or "Copyright (C)" not in head:
            problems.append(f"{path.relative_to(ROOT).as_posix()} does not start with its licence and copyright")
    return problems


def release_zip():
    problems = []
    files = pack.item()
    version = "99.0.0"  # one no commit records, so a file the version is not written in shows
    with tempfile.TemporaryDirectory() as tmp:
        first, again = (pack.pack(files, version, pathlib.Path(tmp, name)) for name in ("first", "again"))
        if first.read_bytes() != again.read_bytes():
            problems.append("packed twice from one commit, the zip differs")
        with zipfile.ZipFile(first) as z:
            held = {name: z.read(name) for name in z.namelist()}
    print(f"{len(held)} files, {sum(map(len, held.values()))} bytes")

    held = {name.removeprefix("ModProfiler/"): data for name, data in held.items()}
    if held.keys() != files.keys():
        return [*problems, "the zip is not the commit's files in one folder, ModProfiler: "
                           + ", ".join(sorted(held.keys() ^ files.keys()))]
    # A release's tag names the packed commit with the version written in it. Packed again from
    # there, the zip must be the one released: so nothing but the version may have changed.
    try:
        if pack.recorded(held) != version:
            problems.append(f"the zip packed at {version} says it is {pack.recorded(held)}")
        if pack.at(held, pack.recorded(files)) != files:
            problems.append("the zip changes more of the commit than its version")
    except ValueError as wrong:
        problems.append(f"in the zip packed at {version}, {wrong}")
    return problems


CHECKS = {"compiles": (compiles, LUAC), "scenarios": (scenarios, LUA), "mutations": (mutations, LUA),
          "item": (item, None), "agrees": (agrees, None), "zip": (release_zip, "git")}


def switch_on_hooks():
    """Point this clone's git at .github/hooks, unless it already has hooks of its own."""
    if os.environ.get("CI") or not (ROOT / ".git").exists() or not shutil.which("git"):
        return
    if subprocess.run(["git", "config", "core.hooksPath"], cwd=ROOT, capture_output=True).returncode:
        subprocess.run(["git", "config", "core.hooksPath", ".github/hooks"], cwd=ROOT, check=True)
        print("The git hooks in .github/hooks are now on for this clone.\n")


def main(args):
    hook = "--hook" in args
    names = [a for a in args if a != "--hook"] or list(CHECKS)
    if unknown := [n for n in names if n not in CHECKS]:
        print(f"No such check: {', '.join(unknown)}. They are {', '.join(CHECKS)}.")
        return 2
    switch_on_hooks()

    failed = False
    for name in names:
        check, needs = CHECKS[name]
        if needs and not shutil.which(needs):
            print(f"{name}: not run: there is no {needs} here.{' CI runs it.' if hook else ''}")
            failed = failed or not hook
            continue
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            problems = check()
        print(f"{name}: {'FAILED' if problems else 'passed'}")
        for line in [*said.getvalue().splitlines(), *problems]:
            print(f"    {line}")
        failed = failed or bool(problems)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
