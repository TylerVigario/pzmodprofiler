# Security

Mod Profiler is Lua that runs inside Project Zomboid, on players' computers and on servers. It
wraps every event handler of every mod, reads its settings from the game's `Zomboid/Lua`
folder, and writes the position of its panel to `Zomboid/mod_storage/modprofiler`, or before
Build 42.23 to `Zomboid/Lua`. Report privately anything that would let someone else's input,
such as another mod's name, a file, or a server a player joins, make it do more than that. So
also anything that would let a published version differ from this repository.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting: [report a
vulnerability](https://github.com/TylerVigario/pzmodprofiler/security/advisories/new), under
this repository's Security tab. The report reaches the repository's maintainers and no one
else, and it and its fix are worked out there until a version carries the fix.

Say which version it is, from the `[ModProf] v` line in the game's `console.txt`, on which build
of the game, whether in single player, on a server or on a client, and give the steps that show
it.

Do not open a public issue or pull request for a vulnerability.

Expect an acknowledgement within a week. Mod Profiler has one maintainer and is run alongside
other work, so a fix may take longer than that; you will be told which is happening. A flaw in
the game itself belongs with its makers, The Indie Stone.

## Which versions are fixed

Only the newest. A fix goes into the next version, and the Steam Workshop gives every
subscriber the newest one.

## Where a fix is announced

In a security advisory on this repository, published with the version that carries the fix.
