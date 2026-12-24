# Mod Profiler

[![CI](https://github.com/TylerVigario/pzmodprofiler/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/TylerVigario/pzmodprofiler/actions/workflows/ci.yml?query=branch%3Amain)
[![Licence: AGPL-3.0-or-later](https://img.shields.io/badge/licence-AGPL--3.0--or--later-blue)](LICENSE)

A Project Zomboid Build 42 mod that shows which mods' Lua takes the main thread's time,
down to the file and line of each handler. It is made for single player, for dedicated and
hosted servers, and for multiplayer clients.

It replaces every event's `Add` and `Remove` with a wrapper. Each handler call is then
timed and counted against the mod that registered it, the handler's `file:firstline`,
and the event. Time spent in nested handlers is subtracted, so every figure is self time.

**Where it has run:** it grew out of a server-only profiler that ran on a live co-op server.
This version has run in single player, on Build 42.22, on two computers. Its server and
multiplayer sides are new, and so far tested only outside the game, so reports from a server
are welcome.

## Using it

- **On or off:** Options > Mods > Mod Profiler, or the button on its panel. The switch
  takes effect immediately in both directions, with no reload. It defaults to on in
  single player and on a server, and off on a multiplayer client.
- **The panel:** F8 shows or hides it. If nothing happens, another mod may be using the key;
  it can be changed in the options. The panel shows the top mods and functions, the
  profiler's own cost, the share of calls timed, and the last hitch. 1000 ms/s is the whole
  main thread. Its position is kept in `Zomboid/Lua/ModProfiler_ui.txt`.
- **The log:** `[ModProf]` lines in `console.txt`. `pzmodprof.py` in
  [pzkit](https://github.com/TylerVigario/pzkit) reads them back and ranks the mods over a
  whole session.
- **On a dedicated server:** there is no panel, only the log. Its settings are read at
  start from `Zomboid/Lua/ModProfiler.ini`, one `name = value` a line; the names and their
  defaults are the `cfg` table at the top of
  [the core](Contents/mods/ModProfiler/42/media/lua/shared). The file is outside the mod,
  so changing it does not change the checksum a joining player's files are compared with.

## What it costs, measured

From a single-player game making about 65,000 handler calls a second:

| State | Cost |
|---|---|
| on | about 13 ms per second of play |
| off | about 3 ms per second; a call costs about 0.05 µs more than calling the handler directly |

Each run calibrates itself and logs the result. One run measured 1.232 µs per timed
call and 0.169 µs per call that sampling skipped. Its cost on a server is not measured yet.

**Sampling.** A busy handler has only some of its calls timed: at least 32 a second, and
never fewer than 1 call in 64. Each timed call counts for the ones skipped, so the totals
stay right. What sampling can miss is one rare slow call inside a busy handler. Options >
"Time every call" turns sampling off. Only top-level calls are ever skipped, because a
skipped nested call would leave its time in its caller's.

**The clock** has nanosecond resolution on a server and on a synced client
(`GameTime.getServerTime`). In single player that returns 0, so the profiler uses the
1 ms timestamp, and only totals over many calls mean anything.

## What it cannot see

- Java. That includes every ZombieBuddy mod's Java side.
- Lua that is not an event handler, such as a window's render method.
- Handlers registered by files that load before it. The `!!!!_` prefix makes it load
  early, but not first.

Errors are not its own. The wrapper catches nothing, so a failing handler's error reaches
the game unchanged. The wrapper's frame does appear in the stack trace, next to the handler
that actually failed, so check that frame before blaming Mod Profiler.

## Layout

The repository is the Workshop item, in the layout the game's own uploader asks for:

```
workshop.txt                 title, description, tags, visibility: what the uploader reads
preview.png                  the item's picture, 256 x 256
Contents/mods/ModProfiler/   the mod, all that is uploaded with those two
README.md  LICENSE  tests/  tools/  .github/   the repository's own
```

To run it from source, put a clone, or a link to one, in `Zomboid/Workshop/`. The game loads
a local Workshop item from its `Contents/mods`, ahead of a subscribed copy of the same mod.

## Tests

```sh
python tests/check.py
```

It needs Python 3.10 or later and Lua, and runs each check CI runs that needs nothing from
GitHub. [CONTRIBUTING](.github/CONTRIBUTING.md) says what each one proves and how to shape a
change. Report a vulnerability privately, as [SECURITY](.github/SECURITY.md) says.

## Licence

**GNU Affero General Public License v3.0 or later**, see [LICENSE](LICENSE).
Copyright © 2026 Tyler Vigario.

Thanks to Josh for testing it.
