-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Copyright (C) 2026 Tyler Vigario
--
-- Offline test of ModProfiler's core against a stand-in for the game's API.
-- usage: lua tests/test_core.lua <path to !!!!_ModProfiler.lua> <scenario: sp|sp-off|server|server-sample|server-exact|client-default|client-optin>
local corePath, side = arg[1], arg[2] or "sp"
local scenario = side
if side == "client-default" or side == "client-optin" then side = "client" end
if side == "sp-off" then side = "sp" end
if side == "server-sample" or side == "server-exact" then side = "server" end
local fails, passes = 0, 0
local function check(name, cond, extra)
    if cond then passes = passes + 1 else fails = fails + 1; io.stdout:write("FAIL " .. name .. (extra and ("  " .. tostring(extra)) or "") .. string.char(10)) end
end

-- ---------------------------------------------------------------- fake game
local NOW = 1000000          -- ms
local NS_ON = (side == "server")
function advance(ms) NOW = NOW + ms end
function getTimestampMs() return math.floor(NOW) end      -- whole ms, like the game
GameTime = { getServerTime = function() if NS_ON then return NOW * 1000000 end return 0 end }
function isServer() return side == "server" end
function isClient() return side == "client" end
local MODOPTS = ({ ["client-optin"] = { "keybind|ModProfiler|key|67", "tickbox|ModProfiler|profile|true" },
                   ["sp-off"] = { "tickbox|ModProfiler|profile|false" } })[scenario]
function getFileReader(name)
    if name ~= "ModOptions.ini" or MODOPTS == nil then return nil end
    local lines, i = MODOPTS, 0
    return { readLine = function() i = i + 1; return lines[i] end, close = function() end }
end
local out, ALL = {}, {}
local realprint = print
function print(s) out[#out + 1] = tostring(s); ALL[#ALL + 1] = "LOG  : Lua          f:1 st:5> " .. tostring(s) .. "." end

local fnInfo = {}            -- fn -> {path, line}
function getFilenameOfClosure(fn) local i = fnInfo[fn]; return i and i[1] or nil end
function getFirstLineOfClosure(fn) local i = fnInfo[fn]; return i and i[2] or 0 end
local function List(t) return { size = function() return #t end, get = function(_, i) return t[i + 1] end } end
function getActivatedMods() return List({ "\\ModA", "\\ModB" }) end
local infos = {
    ["\\ModA"] = { dir = "C:/Steam/workshop/content/108600/111/mods/ModAFolder", name = "Mod A (nice name)" },
    ["\\ModB"] = { dir = "C:/Users/x/Zomboid/mods/ModBFolder", name = "Mod B" },
}
function getModInfoByID(id)
    local i = infos[id]; if not i then return nil end
    return { getDir = function() return i.dir end, getName = function() return i.name end }
end
function getCell() return { getZombieList = function() return List({}) end } end
function getOnlinePlayers() return List({}) end

-- Events: Add/Remove as the game exposes them, plus a trigger for the test
Events = {}
local registered = {}
local function mkEvent(name)
    registered[name] = {}
    Events[name] = {
        Add = function(fn) table.insert(registered[name], fn) end,
        Remove = function(fn) for i, f in ipairs(registered[name]) do if f == fn then table.remove(registered[name], i); return end end end,
    }
end
for _, n in ipairs({ "OnTick", "OnTickEvenPaused", "LoadGridsquare", "OnGameStart", "OnServerStarted", "OnKeyPressed", "Custom" }) do mkEvent(n) end
local function fire(name, ...) local r = {}; for _, f in ipairs(registered[name]) do r[#r + 1] = { f(...) } end; return r end

-- ---------------------------------------------------------------- load the core
local originalOnTickAdd = Events.OnTick.Add
dofile(corePath)
local MP = ModProfiler
if scenario == "server-sample" or scenario == "server-exact" then
    if scenario == "server-exact" then MP.configure({ sample = false }) end
    local reporter = registered[MP.tickEvent][1]
    reporter()                                    -- first tick: calibrates
    local C = function() advance(0.02) end
    fnInfo[C] = { "C:/Users/x/Zomboid/mods/ModBFolder/42/media/lua/server/C.lua", 5 }
    Events.Custom.Add(C)
    local P = function() advance(0.03); fire("Custom") end
    fnInfo[P] = { "C:/Steam/workshop/content/108600/111/mods/ModAFolder/42/media/lua/server/P.lua", 2 }
    Events.LoadGridsquare.Add(P)
    MP.reset()
    local function window()
        fire("Custom")                                    -- one lone C call, so C's and P's sampling never line up
        for _ = 1, 20000 do fire("LoadGridsquare") end   -- 20,000 x 0.05 ms = 1,000 ms
        advance(9000.5); reporter()
        return MP.snapshot
    end
    local w1 = window()
    local w2 = window()
    local function total(snap, key) for _, m in ipairs(snap.mods) do if m.key == key then return m.total, m.calls end end end
    local p1, c1 = total(w1, "ModAFolder"), total(w1, "ModBFolder")
    local p2, pc2 = total(w2, "ModAFolder")
    local c2, cc2 = total(w2, "ModBFolder")
    check("window 1 exact: P self 600 ms", p1 and math.abs(p1 - 600) < 1e-6, p1)
    check("window 1 exact: C 400.02 ms", c1 and math.abs(c1 - 400.02) < 1e-6, c1)
    check("window 1 times every call", w1.timed == 40001, w1.timed)
    check("window 2: P total still 600 ms", p2 and math.abs(p2 - 600) < 1e-6, p2)
    check("window 2: C total within 0.1%", c2 and math.abs(c2 - 400.02) < 0.4, c2)
    check("window 2: call counts within one stride", pc2 == 20000 and math.abs(cc2 - 20001) <= 64, tostring(pc2) .. "/" .. tostring(cc2))
    if scenario == "server-sample" then
        check("window 2: fewer calls timed", w2.timed < 40000 / 2, w2.timed)
        check("overhead counts skipped calls cheaper", w2.overhead ~= nil and w2.overhead < w1.overhead + 1e-9, tostring(w2.overhead) .. " vs " .. tostring(w1.overhead))
    else
        check("exact mode: every call timed", w2.timed == 40001, w2.timed)
    end
    realprint(string.format("%s: %d passed, %d failed  (timed %d -> %d)", scenario, passes, fails, w1.timed, w2.timed))
    os.exit(fails == 0 and 0 or 1)
end
if scenario == "client-default" or scenario == "sp-off" then
    check("starts off", MP.on == false)
    check("off: still wrapped, so on needs no reload", MP.events == 7 and Events.OnTick.Add ~= originalOnTickAdd, MP.events)
    check("client default is off", scenario ~= "client-default" or MP.defaultMeasure == false)
    local h = function() advance(4) end
    fnInfo[h] = { "C:/Users/x/Zomboid/mods/ModBFolder/42/media/lua/client/H.lua", 9 }
    Events.OnTick.Add(h)
    local reporter = registered[MP.tickEvent][1]
    reporter()                                    -- first tick: calibrates
    fire("OnTick"); advance(10001); reporter()
    check("off: nothing recorded", MP.snapshot == nil)
    local slowFn = function() advance(150) end
    fnInfo[slowFn] = { "C:/Users/x/Zomboid/mods/ModBFolder/42/media/lua/client/Slow.lua", 1 }
    Events.LoadGridsquare.Add(slowFn)
    out = {}
    fire("LoadGridsquare")
    local timed = false; for _, l in ipairs(out) do if l:find("SLOW", 1, true) then timed = true end end
    check("off: a 150 ms call is not even timed", not timed)
    Events.LoadGridsquare.Remove(slowFn)
    MP.setEnabled(true)                           -- the switch, mid-game
    fire("OnTick"); advance(10001); reporter()
    local got = MP.snapshot and MP.snapshot.mods[1]
    check("on takes effect at once", got and got.key == "ModBFolder" and math.abs(got.total - 4) < 1e-6, got and got.total)
    MP.setEnabled(false)
    fire("OnTick"); advance(10001); reporter()
    check("off again takes effect at once", MP.snapshot == nil)
    check("off cost measured", MP.pausedPerCallMs ~= nil)
    realprint(string.format("%s: %d passed, %d failed", scenario, passes, fails))
    os.exit(fails == 0 and 0 or 1)
end
check("loaded", MP ~= nil and MP.version:match("^%d+%.%d+%.%d+$") ~= nil)
check("side", MP.side == ({ sp = "single player", server = "server", client = "client" })[side], MP.side)
check("tick event", MP.tickEvent == (side == "server" and "OnTick" or "OnTickEvenPaused"), MP.tickEvent)
check("wrapped all events", MP.events == 7, MP.events)
check("own tick handler not timed", #registered[MP.tickEvent] == 1)
local reporter = registered[MP.tickEvent][1]
local function tick() reporter() end

-- handlers from two mods and the game
local function reg(event, path, line, fn) fnInfo[fn] = { path, line }; Events[event].Add(fn); return fn end
local innerRan, outerRan = 0, 0
local inner = reg("Custom", "C:/Users/x/Zomboid/mods/ModBFolder/42/media/lua/shared/B.lua", 7, function() advance(3); innerRan = innerRan + 1 end)
local outer = reg("OnTick", "C:/Steam/workshop/content/108600/111/mods/ModAFolder/42/media/lua/client/A.lua", 12, function()
    outerRan = outerRan + 1; advance(5); fire("Custom"); return "r1", "r2"
end)
local vanilla = reg("LoadGridsquare", "C:/Steam/common/ProjectZomboid/media/lua/server/Farming/SFarm.lua", 40, function() advance(1) end)
local boom = reg("LoadGridsquare", "C:/Users/x/Zomboid/mods/ModBFolder/42/media/lua/server/Boom.lua", 3, function() advance(2); error("boom") end)
check("handlers counted", MP.handlers == 4, MP.handlers)

-- first reporter tick: wraps again, picks the clock, calibrates
tick()
local cal = false; for _, l in ipairs(out) do if l:find("calibration:", 1, true) then cal = true end end
check("calibrated", cal and MP.perCallMs ~= nil and MP.pausedPerCallMs ~= nil)
check("clock", MP.clockName == (side == "server" and "ns" or "ms"), MP.clockName)

-- a window of work: 20 ticks, each running OnTick (A, which fires B) and two grid loads
for _ = 1, 20 do
    local r = fire("OnTick")
    local got = false; for _, x in ipairs(r) do if x[1] == "r1" and x[2] == "r2" then got = true end end
    check("returns pass through", got)
    pcall(fire, "LoadGridsquare")  -- vanilla ok, then boom errors
    advance(50)
    tick()
end
-- the boom handler errors; our test fire() would have raised, so catch it the way the game does
-- (re-run with pcall to exercise the depth repair)
for _ = 1, 5 do pcall(fire, "LoadGridsquare"); tick() end
advance(10000); tick()  -- close the window
local s = MP.snapshot
check("window closed", s ~= nil)
if s then
    local byKey = {}; for _, m in ipairs(s.mods) do byKey[m.key] = m end
    local A, B, G = byKey.ModAFolder, byKey.ModBFolder, byKey["(game)"]
    check("mod A display name", A and A.name == "Mod A (nice name)", A and A.name)
    check("mod A self time excludes B", A and math.abs(A.total - 100) < 1e-6, A and A.total)   -- 20 x 5 ms
    check("mod B got its nested time", B and math.abs(B.total - 60) < 1e-6, B and B.total)     -- 20 x 3 ms (inner); boom never finishes
    check("game handler attributed", G and G.name == "(game)" and math.abs(G.total - 25) < 1e-6, G and G.total)
    check("function line", A and A.fns[1].file == "client/A.lua" and A.fns[1].line == 12, A and (A.fns[1].file .. ":" .. A.fns[1].line))
    check("sorted by time", s.mods[1].total >= s.mods[#s.mods].total)
    check("lua total = sum of self times", math.abs(s.lua - (100 + 60 + 25)) < 1e-6, s.lua)
    check("inner ran every time", innerRan == 20, innerRan)
end

-- an error inside a handler must not leave the next measurement wrong
tick()
fire("OnTick"); advance(10001); tick()
local A2; for _, m in ipairs(MP.snapshot.mods) do if m.key == "ModAFolder" then A2 = m end end
check("after errors, timing still exact", A2 and math.abs(A2.total - 5) < 1e-6, A2 and A2.total)

-- Remove takes the wrapper out
Events.Custom.Remove(inner)
check("remove removed the wrapper", #registered.Custom == 0, #registered.Custom)

-- off means no timing, handlers still run
MP.setEnabled(false)
local before = outerRan
fire("OnTick"); advance(10001); tick()
check("off: no snapshot", MP.snapshot == nil)
check("off: handler still ran", outerRan > before, outerRan - before)
MP.setEnabled(true)

-- session aggregates closed windows
fire("OnTick"); advance(10001); tick()
local sess = MP.session()
check("session has data", sess.span > 0 and #sess.mods > 0)

-- hitch after warmup, with the Lua that ran in it
for _ = 1, 120 do tick(); advance(5) end
fire("OnTick"); pcall(fire, "LoadGridsquare"); advance(600); tick()
check("hitch Lua = both top-level handlers in the gap", MP.lastHitch and math.abs(MP.lastHitch.lua - 6) < 1e-6, MP.lastHitch and MP.lastHitch.lua)
check("hitch recorded", MP.lastHitch ~= nil and MP.lastHitch.gap >= 600, MP.lastHitch and MP.lastHitch.gap)
check("hitch Lua counted", MP.lastHitch and MP.lastHitch.lua >= 5, MP.lastHitch and MP.lastHitch.lua)
check("hitch names the slowest", MP.lastHitch and MP.lastHitch.worstLabel and MP.lastHitch.worstLabel:find("A.lua", 1, true) ~= nil, MP.lastHitch and MP.lastHitch.worstLabel)
advance(10001); tick()
check("window counts the hitch", MP.snapshot and MP.snapshot.hitches >= 1, MP.snapshot and MP.snapshot.hitches)

-- log format: "always" writes a window line, mod lines and fn lines
MP.configure({ log = "always" })
out = {}
fire("OnTick"); advance(10001); tick()
local w, m, f = 0, 0, 0
for _, l in ipairs(out) do
    if l:match("^%[ModProf%] window [%d.]+s %(") then w = w + 1 end
    if l:match("^%[ModProf%]   mod #%d+ +[%d.]+ ms +[%d.]+%% +%d+ calls  max +[%d.]+ ms  .+ %[.+%]$") then m = m + 1 end
    if l:match("^%[ModProf%]     fn +[%d.]+ ms +[%d.]+%% +%d+ calls  max +[%d.]+ ms  %S+ %S+:%d+$") then f = f + 1 end
end
check("log window line", w == 1, w)
check("log mod lines", m >= 1, m)
check("log fn lines", f >= 1, f)

-- a client syncs later: clock switches to ns and recalibrates
if side == "client" then
    NS_ON = true
    out = {}
    advance(10001); tick()
    check("client switched to ns", MP.clockName == "ns", MP.clockName)
    local recal = false; for _, l in ipairs(out) do if l:find("calibration:", 1, true) then recal = true end end
    check("recalibrated on switch", recal)
end

realprint(string.format("%s: %d passed, %d failed", scenario, passes, fails))
for _, l in ipairs(out) do if l:find("^%[ModProf%] window") then realprint("  sample: " .. l) break end end
if arg[3] then local f = io.open(arg[3], "w"); for _, l in ipairs(ALL) do f:write(l, string.char(10)) end; f:close() end
os.exit(fails == 0 and 0 or 1)
