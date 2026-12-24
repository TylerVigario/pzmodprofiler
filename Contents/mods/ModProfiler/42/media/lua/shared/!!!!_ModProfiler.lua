-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Copyright (C) 2026 Tyler Vigario
--
-- Mod Profiler: which mods' Lua takes the time, down to the function.
--
-- HOW. This file's name sorts ahead of every other mod's shared Lua, whatever the mod
-- order, so it loads first and wraps Add and Remove on every event in Events. Each handler
-- a mod registers after that runs inside a stopwatch, keyed by mod, file, first line and
-- event. Time is SELF time: when a handler fires an event whose handlers belong to someone
-- else, that time is charged to them, so the per-mod figures add up to the total.
--
-- WHAT IT CANNOT SEE. Handlers registered by files that load before it; Lua that is not an
-- event handler (UI render methods, timed-action updates the game calls directly); and
-- anything in Java -- the game's own work, and Java mods such as Viewpoint's renderer.
--
-- CLOCK. GameTime.getServerTime() is System.nanoTime() on a server, and nanoTime plus the
-- server's offset on a client once it has synced (read out of GameTime in build 42.22). In
-- single player it returns 0, and so does a client before it syncs. There this falls back
-- to getTimestampMs(), which steps in whole milliseconds: one call then reads 0 or 1 ms,
-- and only totals over many calls mean anything. The overlay and the log say which clock
-- is in use, and the switch to nanoseconds happens on its own once it becomes available.
--
-- SETTINGS. Client and single player: Options > Mods > Mod Profiler. Dedicated server:
-- Zomboid/Lua/ModProfiler.ini, read at start. It lives outside the mod so that changing a
-- setting never changes the mod's own files, which would break the checksum on join.
--
-- pzmodprof.py in pzkit reads the log lines back: https://github.com/TylerVigario/pzkit
-- Source and licence: https://github.com/TylerVigario/pzmodprofiler

if _G.ModProfiler ~= nil then return end

local MP = { version = "4.0.0" }
_G.ModProfiler = MP

local onServer = isServer()
local onClient = isClient()
MP.side = onServer and "server" or (onClient and "client" or "single player")

-- ------------------------------------------------------------------ settings
local cfg = {
    enabled       = true,
    windowSec     = 10,                               -- one reading covers this long
    log           = onServer and "anomaly" or "off",  -- off | anomaly | always
    topMods       = 8,                                -- mods per logged window
    topFns        = 3,                                -- functions per logged mod
    slowCallMs    = 100,                              -- log any single call this slow
    hitchMs       = onServer and 500 or 250,          -- a gap between ticks this long is a hitch
    warmupTicks   = 100,                              -- startup gaps are not hitches
    sample        = true,                             -- busy handlers: time 1 call in N (see makeWrapper)
    anomalyRate   = 9.5,                              -- server: a window below this tick rate is news
    anomalyLuaPct = 5,                                -- any side: Lua above this % of a window is news
    heartbeatMin  = 10,                               -- "anomaly": one summary line this often anyway
}
MP.cfg = cfg

local function readIni()
    local ok, reader = pcall(getFileReader, "ModProfiler.ini", false)
    if not ok or not reader then return "defaults (no Zomboid/Lua/ModProfiler.ini)" end
    local n = 0
    while true do
        local line = reader:readLine()
        if line == nil then break end
        local k, v = string.match(line, "^%s*([%w_]+)%s*=%s*([^#;]-)%s*$")
        if k and cfg[k] ~= nil then
            local cur = cfg[k]
            if type(cur) == "number" then v = tonumber(v) or cur
            elseif type(cur) == "boolean" then v = (string.lower(v) == "true") end
            cfg[k] = v
            n = n + 1
        end
    end
    reader:close()
    return n .. " setting(s) from Zomboid/Lua/ModProfiler.ini"
end
MP.cfgSource = onServer and readIni() or "Options > Mods > Mod Profiler"

-- A client's "Measure" choice, read from ModOptions.ini before anything is wrapped. The
-- game parses that file only when its Options screen is built, which is far too late to
-- decide whether to wrap. nil means the player has never chosen.
local function savedMeasureChoice()
    local ok, r = pcall(getFileReader, "ModOptions.ini", false)
    if not ok or r == nil then return nil end
    local choice = nil
    while true do
        local line = r:readLine()
        if line == nil then break end
        local v = string.match(line, "^tickbox|ModProfiler|profile|(%a+)")
        if v ~= nil then choice = (v == "true") end
    end
    r:close()
    return choice
end

-- On by default where the player installed it themselves: single player, and a dedicated
-- server whose operator added it. OFF by default on a multiplayer client, because a server
-- that lists the mod makes every player load it, and they should not pay for measuring
-- they never asked for. MP.defaultMeasure is what the options page shows as the default.
MP.defaultMeasure = not onClient
if not onServer then
    local choice = savedMeasureChoice()
    if choice == nil then choice = MP.defaultMeasure end
    cfg.enabled = choice
end


function MP.configure(t)
    for k, v in pairs(t) do
        if cfg[k] ~= nil then cfg[k] = v end
    end
end

-- ------------------------------------------------------------------ clock
local msNow = getTimestampMs
local clock = msNow
MP.clockName = "ms"

local function nsNow() return GameTime.getServerTime() / 1000000 end

local function nsAvailable()
    if GameTime == nil or GameTime.getServerTime == nil then return false end
    local ok, v = pcall(GameTime.getServerTime)
    return ok and type(v) == "number" and v > 0
end

-- ------------------------------------------------------------------ who owns a function
local recs = {}       -- every handler record, in registration order
local modNames = nil  -- mod folder -> display name, built on first use

local function loadModNames()
    modNames = {}
    pcall(function()
        local ids = getActivatedMods()
        for i = 0, ids:size() - 1 do
            local id = tostring(ids:get(i))
            local info = getModInfoByID(id)
            if info ~= nil then
                local dir = tostring(info:getDir() or "")
                local folder = string.match(dir, "[/\\]mods[/\\]([^/\\]+)") or string.match(dir, "([^/\\]+)[/\\]*$")
                if folder then modNames[folder] = tostring(info:getName() or id) end
            end
        end
    end)
end

local function locate(fn)
    local okP, path = pcall(getFilenameOfClosure, fn)
    path = (okP and path ~= nil) and tostring(path) or "?"
    local okL, line = pcall(getFirstLineOfClosure, fn)
    line = (okL and tonumber(line)) or 0
    local folder = string.match(path, "[/\\]mods[/\\]([^/\\]+)[/\\]")
    local rel = string.match(path, "media[/\\]lua[/\\](.+)$") or path
    rel = string.gsub(rel, "\\", "/")
    if modNames == nil then loadModNames() end
    if folder == nil then return "(game)", "(game)", rel, line end
    return modNames[folder] or folder, folder, rel, line
end

-- ------------------------------------------------------------------ timing
-- THE SWITCH. Off, every wrapper is a straight pass-through: one read of this flag and the
-- handler's own call, nothing timed, nothing counted. It is a local, not a table field,
-- because that read happens on every handler call and an upvalue is the cheapest read Lua
-- has. On and off both take effect at once. MP.on mirrors it for the UI.
local measuring = cfg.enabled == true
MP.on = measuring
local depth = 0        -- how many wrapped handlers are running inside each other
local child = {}       -- child[d]: time spent in handlers nested directly inside depth d
local tickLua, tickWorst, tickWorstRec = 0, 0, nil

-- weight: how many calls this timed one stands for (1, or a sampled handler's stride).
local function finish(rec, myDepth, t0, weight, ...)
    local dt = clock() - t0
    depth = myDepth - 1
    -- A clock that resyncs mid-call can step; a negative or absurd reading is dropped.
    if dt >= 0 and dt < 600000 then
        local selfT = dt - (child[myDepth] or 0)
        if selfT < 0 then selfT = 0 end
        rec.calls = rec.calls + weight
        rec.timed = rec.timed + 1
        rec.total = rec.total + selfT * weight
        if selfT > rec.max then rec.max = selfT end
        if myDepth > 1 then
            child[myDepth - 1] = (child[myDepth - 1] or 0) + dt
        else
            tickLua = tickLua + dt * weight
        end
        if selfT > tickWorst then tickWorst, tickWorstRec = selfT, rec end
        if selfT >= cfg.slowCallMs then
            print(string.format("[ModProf] SLOW %.1f ms in %s", selfT, rec.label))
        end
    end
    return ...
end

-- An error inside fn skips finish, which leaves depth one too high. The next finish at an
-- outer level puts it back, and the tick reporter zeroes it, so it never accumulates.
-- Errors are NOT caught here: catching and rethrowing would cost the mod's own stack trace.
--
-- SAMPLING. A busy handler (rec.stride > 1, set from its call rate each window) has only
-- one call in `stride` timed, and that one counts `stride` times over. Only TOP-LEVEL calls
-- are ever skipped: anything nested inside a timed call is always timed, because a skipped
-- child would leave its time inside the parent's and break self time. Every call is either
-- timed for certain (weight 1) or timed with probability 1/stride (weight stride), so the
-- totals stay unbiased. What sampling can miss is one rare slow call in a busy handler; the
-- totals do not. Options > "Time every call" turns sampling off.
--
-- The stride and the counter are this closure's own locals, not fields of rec: a skipped
-- call then touches only upvalues. Measured in game, the same skip through rec.stride and
-- rec.k cost 0.276 us a call against 0.056 us for the off path, table fields being slow in
-- the game's Lua. rec.setStride is the one way in from outside.
local function makeWrapper(rec)
    local fn = rec.fn
    local stride, k = 1, 0
    rec.setStride = function(n)
        stride = n
        if k >= n then k = 0 end
    end
    return function(...)
        if not measuring then return fn(...) end
        local weight = 1
        if stride > 1 and depth == 0 then
            k = k + 1
            if k < stride then return fn(...) end
            k = 0
            weight = stride
        end
        local myDepth = depth + 1
        depth = myDepth
        child[myDepth] = 0
        local t0 = clock()
        return finish(rec, myDepth, t0, weight, fn(...))
    end
end

-- At least 32 timed calls a second per handler, and never fewer than 1 call in 64. The
-- stride is a power of two, the largest that still leaves 32 a second. A once-a-frame handler at 158 fps gets 1 in 4.
-- The first cut aimed at 250 a second and left every handler under that timed in full,
-- which in one single-player game was still about 19,000 timed calls a second.
local function strideFor(rate)
    if not cfg.sample then return 1 end
    local stride = 1
    while stride < 64 and rate / (stride * 2) >= 32 do stride = stride * 2 end
    return stride
end

-- ------------------------------------------------------------------ wrapping Events
local originalAdd = {}
MP.handlers, MP.events = 0, 0

local function newRec(eventName, fn)
    local mod, folder, rel, line = locate(fn)
    local rec = { event = eventName, fn = fn, mod = mod, folder = folder, file = rel, line = line,
                  calls = 0, total = 0, max = 0, timed = 0, sCalls = 0, sTotal = 0, sMax = 0, sTimed = 0 }
    rec.label = eventName .. " " .. folder .. ":" .. rel .. ":" .. line
    recs[#recs + 1] = rec
    return rec
end

local function wrapEvent(name, ev)
    if originalAdd[name] ~= nil or type(ev) ~= "table" or ev.Add == nil then return end
    local add, remove = ev.Add, ev.Remove
    originalAdd[name] = add
    local map = {}  -- original fn -> its wrapper; kept after Remove so a re-Add reuses it
    ev.Add = function(fn)
        if type(fn) ~= "function" then return add(fn) end
        local w = map[fn]
        if w == nil then
            w = makeWrapper(newRec(name, fn))
            map[fn] = w
        end
        MP.handlers = MP.handlers + 1
        return add(w)
    end
    if remove ~= nil then
        ev.Remove = function(fn)
            local w = map[fn]
            if w ~= nil then return remove(w) end
            return remove(fn)
        end
    end
    MP.events = MP.events + 1
end

-- Events created later with LuaEventManager.AddEvent are picked up on the next call.
local function wrapAll()
    if type(Events) ~= "table" then return end
    for name, ev in pairs(Events) do wrapEvent(name, ev) end
end
wrapAll()

-- Register one of this mod's own handlers without timing it, through the original Add.
function MP.addRaw(name, fn)
    local ev = Events and Events[name]
    if ev == nil then return false end
    local add = originalAdd[name] or ev.Add
    add(fn)
    return true
end

-- ------------------------------------------------------------------ the profiler's own cost
-- One wrapped call to an empty function, minus one plain call. Multiplied by the calls in a
-- window, that is roughly what profiling added to it. The OFF figure is the same wrapper with
-- the switch off: what the mod costs while it is not measuring.
--
-- Each loop runs until 25 ms have passed, not for a fixed count. The clock steps in whole
-- milliseconds, and a fixed 20,000 calls of the off wrapper took about 1 ms in total: a
-- reading at the clock's own resolution, good to no better than 100%. At 25 ms each figure
-- is good to about 4%, for a one-time stall of under 0.1 s on the first tick.
local function perCall(f)
    local n, t0, t = 0, msNow(), 0
    repeat
        for _ = 1, 5000 do f() end
        n = n + 5000
        t = msNow() - t0
    until t >= 25 or n >= 1000000
    return t / n, n
end

local function calibrate()
    local wasOn = measuring
    local function empty() end
    local rec = { fn = empty, calls = 0, total = 0, max = 0, timed = 0, label = "calibration" }
    local w = makeWrapper(rec)
    local skipRec = { fn = empty, calls = 0, total = 0, max = 0, timed = 0, label = "calibration" }
    local ws = makeWrapper(skipRec)
    skipRec.setStride(1e9)
    local plain = perCall(empty)
    measuring = true
    local onCost, n = perCall(w)
    local skipCost = perCall(ws)
    measuring = false
    local offCost = perCall(w)
    measuring = wasOn
    tickLua, tickWorst, tickWorstRec = 0, 0, nil
    local per, skipped, paused = onCost - plain, skipCost - plain, offCost - plain
    if per < 0 then per = 0 end
    if skipped < 0 then skipped = 0 end
    if paused < 0 then paused = 0 end
    MP.perCallMs, MP.skippedPerCallMs, MP.pausedPerCallMs = per, skipped, paused
    print(string.format("[ModProf] calibration: %.3f us per timed call, %.3f us per sampled-out call, %.3f us per call when off (each loop >= 25 ms, %d timed calls, clock %s)",
        per * 1000, skipped * 1000, paused * 1000, n, MP.clockName))
end

local function pickClock()
    if MP.clockName ~= "ns" and nsAvailable() then
        clock = nsNow
        MP.clockName = "ns"
        return true
    end
    return false
end

-- ------------------------------------------------------------------ windows
local windowStart = msNow()
local ticks, lastTick, maxGap, hitches, totalTicks = 0, nil, 0, 0, 0
local hist = {}
MP.history = hist
MP.snapshot = nil
MP.sessionSpan = 0
local beat = { start = msNow(), windows = 0, reported = 0, minRate = 1e9, maxGap = 0, hitches = 0 }

local function byTotal(a, b) return a.total > b.total end

-- Per-mod totals with each mod's functions, from the window counters or the session ones.
local function aggregate(session)
    local mods, list, lua, calls, timed = {}, {}, 0, 0, 0
    for i = 1, #recs do
        local r = recs[i]
        local c, t, mx, tm
        if session then c, t, mx, tm = r.sCalls, r.sTotal, r.sMax, r.sTimed else c, t, mx, tm = r.calls, r.total, r.max, r.timed end
        if c > 0 then
            local m = mods[r.folder]
            if m == nil then
                m = { key = r.folder, name = r.mod, total = 0, calls = 0, max = 0, fns = {} }
                mods[r.folder] = m
                list[#list + 1] = m
            end
            m.total = m.total + t
            m.calls = m.calls + c
            if mx > m.max then m.max = mx end
            m.fns[#m.fns + 1] = { event = r.event, file = r.file, line = r.line, total = t, calls = c, max = mx }
            lua = lua + t
            calls = calls + c
            timed = timed + tm
        end
    end
    table.sort(list, byTotal)
    for i = 1, #list do table.sort(list[i].fns, byTotal) end
    return list, lua, calls, timed
end

-- What profiling added: timed calls at the timed cost, the rest at the sampled-out cost.
local function overheadOf(calls, timed)
    if MP.perCallMs == nil then return nil end
    local skipped = calls - timed
    if skipped < 0 then skipped = 0 end
    return timed * MP.perCallMs + skipped * (MP.skippedPerCallMs or MP.perCallMs)
end

function MP.session()
    local list, lua, calls, timed = aggregate(true)
    local span = MP.sessionSpan
    return { span = span, lua = lua, luaPct = span > 0 and 100 * lua / span or 0, calls = calls, timed = timed,
             mods = list, clock = MP.clockName, session = true, overhead = overheadOf(calls, timed) }
end

function MP.reset()
    for i = 1, #recs do
        local r = recs[i]
        r.calls, r.total, r.max, r.timed, r.sCalls, r.sTotal, r.sMax, r.sTimed = 0, 0, 0, 0, 0, 0, 0, 0
        r.setStride(1)
    end
    MP.sessionSpan = 0
    MP.snapshot = nil
    for i = #hist, 1, -1 do hist[i] = nil end
    windowStart = msNow()
    ticks, maxGap, hitches = 0, 0, 0
end

function MP.setEnabled(on)
    measuring = on == true
    MP.on = measuring
    MP.reset()
end

local function fmtWindow(s)
    local cost = s.overhead and string.format(", profiler ~%.1f ms", s.overhead) or ""
    return string.format("[ModProf] window %.1fs (%s, clock %s): %d ticks (%.2f/s), longest gap %d ms, %d hitch(es), Lua %.2f%% = %.1f ms in %d calls (%d timed)%s",
        s.span / 1000, MP.side, s.clock, s.ticks, s.rate, s.maxGap, s.hitches, s.luaPct, s.lua, s.calls, s.timed, cost)
end

local function logWindow(s)
    print(fmtWindow(s))
    for i = 1, math.min(cfg.topMods, #s.mods) do
        local m = s.mods[i]
        print(string.format("[ModProf]   mod #%d %9.2f ms %6.2f%% %8d calls  max %8.2f ms  %s [%s]",
            i, m.total, 100 * m.total / s.span, m.calls, m.max, m.name, m.key))
        for j = 1, math.min(cfg.topFns, #m.fns) do
            local f = m.fns[j]
            print(string.format("[ModProf]     fn %9.2f ms %6.2f%% %8d calls  max %8.2f ms  %s %s:%d",
                f.total, 100 * f.total / s.span, f.calls, f.max, f.event, f.file, f.line))
        end
    end
end

local function closeWindow(t)
    local span = t - windowStart
    if measuring and span > 0 then
        local list, lua, calls, timed = aggregate(false)
        for i = 1, #recs do
            local r = recs[i]
            -- the next window's stride, from this window's estimated call rate
            r.setStride(strideFor(r.calls * 1000 / span))
            if r.calls > 0 then
                r.sCalls = r.sCalls + r.calls
                r.sTotal = r.sTotal + r.total
                r.sTimed = r.sTimed + r.timed
                if r.max > r.sMax then r.sMax = r.max end
                r.calls, r.total, r.max, r.timed = 0, 0, 0, 0
            end
        end
        local s = { span = span, lua = lua, luaPct = 100 * lua / span, calls = calls, timed = timed, mods = list,
                    ticks = ticks, rate = ticks * 1000 / span, maxGap = maxGap, hitches = hitches,
                    clock = MP.clockName, at = t, overhead = overheadOf(calls, timed) }
        MP.snapshot = s
        MP.callRate = calls * 1000 / span
        MP.sessionSpan = MP.sessionSpan + span
        hist[#hist + 1] = s.luaPct
        if #hist > 60 then table.remove(hist, 1) end

        local anomalous = s.luaPct > cfg.anomalyLuaPct or hitches > 0 or (onServer and s.rate < cfg.anomalyRate)
        beat.windows = beat.windows + 1
        if s.rate < beat.minRate then beat.minRate = s.rate end
        if maxGap > beat.maxGap then beat.maxGap = maxGap end
        beat.hitches = beat.hitches + hitches
        if cfg.log == "always" or (cfg.log == "anomaly" and anomalous) then
            beat.reported = beat.reported + 1
            logWindow(s)
        end
        if cfg.log == "anomaly" and t - beat.start >= cfg.heartbeatMin * 60000 then
            local zombies, players = -1, -1
            pcall(function() zombies = getCell():getZombieList():size() end)
            pcall(function() players = getOnlinePlayers():size() end)
            print(string.format("[ModProf] heartbeat %d min: %d windows, %d reported, lowest rate %.2f/s, longest gap %d ms, %d hitch(es), zombies %d, players %d",
                math.floor((t - beat.start) / 60000), beat.windows, beat.reported, beat.minRate, beat.maxGap, beat.hitches, zombies, players))
            beat = { start = t, windows = 0, reported = 0, minRate = 1e9, maxGap = 0, hitches = 0 }
        end
    end
    windowStart = t
    ticks, maxGap, hitches = 0, 0, 0
    if pickClock() then calibrate() end
end

local function onTick()
    depth = 0
    local t = msNow()
    ticks = ticks + 1
    totalTicks = totalTicks + 1
    if lastTick ~= nil and totalTicks > cfg.warmupTicks then
        local gap = t - lastTick
        if gap > maxGap then maxGap = gap end
        if gap >= cfg.hitchMs then
            hitches = hitches + 1
            MP.lastHitch = { gap = gap, lua = tickLua, worst = tickWorst,
                             worstLabel = tickWorstRec and tickWorstRec.label or nil,
                             worstMod = tickWorstRec and tickWorstRec.mod or nil,
                             worstEvent = tickWorstRec and tickWorstRec.event or nil, at = t }
            if cfg.log ~= "off" and measuring then
                local worst = tickWorstRec and string.format("; slowest %.1f ms %s", tickWorst, tickWorstRec.label) or ""
                print(string.format("[ModProf] HITCH %d ms between ticks; Lua in it %.1f ms%s", gap, tickLua, worst))
            end
        end
    end
    lastTick = t
    tickLua, tickWorst, tickWorstRec = 0, 0, nil
    if t - windowStart >= cfg.windowSec * 1000 then closeWindow(t) end
end

-- A client pauses; a server does not. Ticking through pauses keeps a pause from reading as
-- a hitch. OnTickEvenPaused is not in every build, so fall back to OnTick.
local tickEvent = "OnTick"
if not onServer and Events ~= nil and Events.OnTickEvenPaused ~= nil then tickEvent = "OnTickEvenPaused" end
MP.tickEvent = tickEvent

local started = false
MP.addRaw(tickEvent, function()
    if not started then
        started = true
        wrapAll()
        pickClock()
        calibrate()
    end
    onTick()
end)

-- A dedicated server has nanoseconds from the start; say so in the init line.
pickClock()
print(string.format("[ModProf] v%s init on %s: %s; measuring %s; clock %s; wrapping %d events. Handlers registered by files that load before this one are not covered",
    MP.version, MP.side, MP.cfgSource, measuring and "on" or "off", MP.clockName, MP.events))

local function countLine(what)
    wrapAll()
    print(string.format("[ModProf] %s: %d handlers wrapped across %d events", what, MP.handlers, MP.events))
end
MP.addRaw("OnGameStart", function() countLine("game start") end)
if Events ~= nil and Events.OnServerStarted ~= nil then
    MP.addRaw("OnServerStarted", function() countLine("server started") end)
end
