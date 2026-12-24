# Contributing to Mod Profiler

This guide is for changing Mod Profiler; using it is the [README](../README.md)'s.

## Set up

- **Python 3.10 or later**, for the checks. They use nothing outside its standard library.
- **Git.** The `zip` check packs your last commit with it.
- **Lua**, with `lua` and `luac` on your PATH. CI uses 5.1, whose language the game's own
  engine, Kahlua, follows. A later one runs the checks too, and passes syntax the game
  refuses, so CI can still find what yours did not.
- **Project Zomboid, Build 42**, to see a change in the game. Put your clone, or a link to it,
  in `Zomboid/Workshop/`, and enable Mod Profiler in the mod list.

## Test a change

```sh
python tests/check.py
```

It runs six checks, and says what each found:

| Check | What it proves |
|---|---|
| `compiles` | every Lua file compiles |
| `scenarios` | the core does what `tests/test_core.lua` says, in single player, on a server and on a client |
| `mutations` | each way `tests/mutate_core.py` breaks the core fails a scenario |
| `item` | the Workshop item is laid out as the game's uploader asks |
| `agrees` | the version and the licence say the same wherever they are written |
| `zip` | a release's zip, packed from your last commit, comes out the same each time |

`python tests/check.py scenarios` runs one. The first run in a clone switches on two git
hooks, kept in `.github/hooks`: `pre-push` runs the checks before a push, and `commit-msg`
holds each commit message's first line to the form CI asks of a pull request's title. They
are a convenience, not a gate: `--no-verify` skips them, and CI's required checks are what is
enforced.

- **A change to what the core does comes with a check in `tests/test_core.lua`** that fails
  without it, and a new behaviour with a line in `tests/mutate_core.py` that breaks it.
- **The tests use a stand-in for the game.** They check the logic, not the speed, the panel, or
  what the game itself does. Say in the pull request what you ran in the game, on which
  build, and what you did not.
- **What it costs is measured, not guessed.** A change to the wrapper gives the `calibration:`
  line from the log before and after it.

A workflow names each action by its release tag, and `.github/workflows/actions.lock` records
the commit that tag named. A workflow you add or change is recorded by
[`gh actions-lock`](https://github.com/github/gh-actions-lock), which writes the file; it is
never edited by hand. One it leaves out does not run.

## Shape a pull request

- **One concern a pull request.** A fix and the test that proves it go together, and an
  unrelated tidy goes in its own.
- **The title is a Conventional Commit**, and the pull request squash-merges with it as the
  commit: a type, a scope in parentheses if one helps, then what is true once it lands, as in
  `fix(panel): the bars fit a long mod name`. Two types mean something: `feat` is a new
  feature and `fix` a fix. Any other, such as `docs`, `ci` or `test`, is a label for the
  reader. A `!` before the colon marks a change that breaks what worked before. CI checks the
  title, and checks it again when you edit it.
- **The description says what changed and what was measured,** and closes the issue it fixes:
  `Closes #123`.
- **When behaviour changes, change the README with it.**
- **Leave the version alone.** It is written in `mod.info` and in the core, and a maintainer
  moves both at a release.

What the mod must keep to:

- It changes nothing in the game. It times handlers and passes their arguments, results and
  errors through as they are.
- It costs next to nothing when off, and says what it costs when on.
- Its settings on a server stay outside the mod's own files. A server compares those with a
  joining player's, and a file that differs refuses the join.

## Licence

Mod Profiler is licensed AGPL-3.0-or-later, and a contribution is made under the same licence.
A new Lua or Python file starts with the two lines the others do.
