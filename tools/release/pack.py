# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Tyler Vigario
"""Packs a release's zip, which is the Workshop item as a commit holds it, at a version.

    python tools/release/pack.py --version 4.1.0 --zip out      out/ModProfiler-4.1.0.zip
    python tools/release/pack.py --version 4.1.0 --record out   the files that hold the version,
                                                                with this one written in them
    python tools/release/pack.py --recorded                     the version the commit records

It reads HEAD, or the commit --commit names, and never the working tree, so nothing that is not
committed can be packed.

Anyone can pack a release again from its tag and get its zip byte for byte. So nothing of the
computer or the day goes in: the files are in order of name, each with the same date and mode,
and stored rather than compressed, because a compressor may write the same file differently from
one version to the next. Any Python from 3.10 on packs the same zip.
"""
import argparse
import hashlib
import io
import pathlib
import re
import subprocess
import sys
import tarfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
NAME = "ModProfiler"

# What the game's uploader takes, and all of the repository that a release holds.
ITEM = ("workshop.txt", "preview.png", "Contents")

# The files that hold the version, each with the one line it is on. A release writes them, and
# .github/workflows/release.yml, which checks that it wrote nothing else, names them too.
VERSIONS = {
    "Contents/mods/ModProfiler/42/mod.info":
        re.compile(rb"^(modversion=)([^\r\n]*)()$", re.M),
    "Contents/mods/ModProfiler/42/media/lua/shared/!!!!_ModProfiler.lua":
        re.compile(rb'^(local MP = \{ version = ")([^"\r\n]*)(" \})$', re.M),
}


def item(commit="HEAD"):
    """Every file of the item in a commit, by its path."""
    tar = subprocess.run(["git", "archive", "--format=tar", commit, "--", *ITEM],
                         cwd=ROOT, capture_output=True, check=True).stdout
    with tarfile.open(fileobj=io.BytesIO(tar)) as held:
        return {f.name: held.extractfile(f).read() for f in held if f.isfile()}


def recorded(files):
    """The version the files hold, which must be on one line of each, and the same in all."""
    found = {}
    for path, line in VERSIONS.items():
        lines = line.findall(files[path])
        if len(lines) != 1:
            raise ValueError(f"{path} has {len(lines)} lines that hold the version, not 1")
        found[path] = lines[0][1].decode()
    if len(set(found.values())) != 1:
        raise ValueError("the version differs: " + ", ".join(f"{v} in {p}" for p, v in found.items()))
    return found.popitem()[1]


def at(files, version):
    """The files with this version written in them, and nothing else changed."""
    recorded(files)
    return files | {path: line.sub(rb"\g<1>" + version.encode() + rb"\g<3>", files[path])
                    for path, line in VERSIONS.items()}


def pack(files, version, folder):
    """The zip, in a folder made for it if need be. Unzipped, it is one folder: the item's."""
    folder.mkdir(parents=True, exist_ok=True)
    out = folder / f"{NAME}-{version}.zip"
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        for path, held in sorted(at(files, version).items()):
            entry = zipfile.ZipInfo(f"{NAME}/{path}", (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3  # Unix, whose file mode follows; else it is this computer's own
            entry.external_attr = 0o100644 << 16
            z.writestr(entry, held)
    return out


def main():
    ask = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ask.add_argument("--commit", default="HEAD")
    ask.add_argument("--version", help="the version to write, such as 4.1.0")
    do = ask.add_mutually_exclusive_group(required=True)
    do.add_argument("--zip", type=pathlib.Path, metavar="FOLDER")
    do.add_argument("--record", type=pathlib.Path, metavar="FOLDER")
    do.add_argument("--recorded", action="store_true")
    asked = ask.parse_args()

    files = item(asked.commit)
    if asked.recorded:
        print(recorded(files))
        return
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", asked.version or ""):
        ask.error("--version takes three numbers, such as 4.1.0")
    if asked.zip:
        out = pack(files, asked.version, asked.zip)
        print(f"{hashlib.sha256(out.read_bytes()).hexdigest()}  {out.name}")
        return
    for path in VERSIONS:
        out = asked.record / path
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(at(files, asked.version)[path])
        print(path)


if __name__ == "__main__":
    try:
        main()
    except ValueError as wrong:
        sys.exit(f"pack.py: {wrong}")
    except subprocess.CalledProcessError as wrong:
        sys.exit(f"pack.py: {wrong.stderr.decode(errors='replace').strip()}")
