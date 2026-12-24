-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Copyright (C) 2026 Tyler Vigario
--
-- Mod Profiler: the overlay and the options page (client and single player).
--
-- Two switches, on purpose. "Measure" turns the timing on and off. "Show the histogram"
-- only decides whether the overlay is up. Measurement can run with the overlay hidden, and
-- the log still gets its lines.
--
-- The overlay ranks mods by the time their Lua took, one bar each, colour-coded by share
-- of the time: green under 1%, amber 1-5%, red over 5%. Click a mod to see its functions.
-- It shows the Lua of the game it runs in: in multiplayer, the server's side is in the server's log.
--
-- Every width here is measured from the text at the player's font size, never fixed:
-- widths in pixels fit one font and overflow at a larger UI scale.

if isServer() then return end
local MP = ModProfiler
if MP == nil then return end

-- Not F9: that is Viewpoint's screenshot key, and Viewpoint hides the keys it uses from other
-- mods, so OnKeyPressed never comes for them. The game itself uses F1 to F6, F10 and F11.
local KEY_DEFAULT = Keyboard.KEY_F8
local O = {}
local Opt = nil

local function val(opt, default)
    if opt ~= nil and opt.getValue ~= nil then
        local v = opt:getValue()
        if v ~= nil then return v end
    end
    return default
end

local panel = nil
local applyOptions

local function setupOptions()
    if Opt ~= nil or PZAPI == nil or PZAPI.ModOptions == nil then return end
    Opt = PZAPI.ModOptions:create("ModProfiler", "Mod Profiler")
    O.profile = Opt:addTickBox("profile", "Measure mods' Lua time", MP.defaultMeasure ~= false,
        "Times every Lua event handler, by mod and by function. Takes effect at once, both ways. Off, it only passes "
        .. "calls straight through. Off by default when joining a server that requires this mod.")
    O.overlay = Opt:addTickBox("overlay", "Show the histogram when a game starts", false,
        "The bar chart of which mods take the most time. The key below shows or hides it at any time.")
    O.key = Opt:addKeyBind("key", "Show / hide the histogram", KEY_DEFAULT, "")
    O.window = Opt:addSlider("windowSec", "Reading length (seconds)", 2, 60, 1, 10,
        "How much time each reading covers. Longer is steadier, shorter reacts faster.")
    O.rows = Opt:addSlider("rows", "Mods listed", 3, 20, 1, 10, "")
    O.exact = Opt:addTickBox("exact", "Time every call (exact, costs more)", false,
        "Off: on busy handlers only 1 call in up to 64 is timed and counts for the rest. Totals stay right and "
        .. "profiling costs far less, but one rare slow call in a busy handler can go unseen. On: every call is timed.")
    O.log = Opt:addTickBox("log", "Write every reading to the log", false,
        "Adds [ModProf] lines to console.txt and the DebugLog, for sharing or for pzkit's pzmodprof.py.")
    Opt.apply = function(self) applyOptions() end
end
setupOptions()

applyOptions = function()
    MP.configure({ windowSec = val(O.window, 10), log = val(O.log, false) and "always" or "off",
                   sample = not val(O.exact, false) })
    local want = val(O.profile, MP.defaultMeasure ~= false) == true
    if want ~= MP.on then MP.setEnabled(want) end
    if panel ~= nil then panel.rows = val(O.rows, 10) end
end

-- ------------------------------------------------------------------ where the panel sits
-- Kept in Zomboid/Lua/ModProfiler_ui.txt, so a panel dragged out of the way stays there.
local POS_FILE = "ModProfiler_ui.txt"

local function loadPos()
    local ok, r = pcall(getFileReader, POS_FILE, false)
    if not ok or r == nil then return nil end
    local line = r:readLine()
    r:close()
    if line == nil then return nil end
    local x, y = string.match(line, "^%s*(%-?%d+)%s*,%s*(%-?%d+)")
    return tonumber(x), tonumber(y)
end

local function savePos(x, y)
    pcall(function()
        local w = getFileWriter(POS_FILE, true, false)
        w:write(string.format("%d,%d", math.floor(x), math.floor(y)))
        w:close()
    end)
end

-- ------------------------------------------------------------------ the panel
ModProfilerPanel = ISPanel:derive("ModProfilerPanel")

local FONT = UIFont.Small
local TM = getTextManager()
local FH = TM:getFontHeight(FONT)
local ROW = FH + 4
local PAD = math.max(8, math.floor(FH / 2))

local function textW(s) return TM:MeasureStringX(FONT, tostring(s)) end

-- Column widths, from the text they hold at this font size.
local VAL_W = textW("999.9 ms/s  99.9%") + PAD
local NAME_W = textW("Viewpoint - Interface ext") + PAD
local BAR_MIN = FH * 6
local MIN_W = PAD + NAME_W + BAR_MIN + VAL_W + PAD

local function shade(pct)
    if pct >= 5 then return 0.95, 0.35, 0.30 end
    if pct >= 1 then return 0.95, 0.75, 0.25 end
    return 0.35, 0.80, 0.45
end

local function fit(s, px)
    s = tostring(s)
    if textW(s) <= px then return s end
    while #s > 1 and textW(s .. "..") > px do s = string.sub(s, 1, #s - 1) end
    return s .. ".."
end

local function mmss(ms)
    local s = math.floor(ms / 1000)
    return string.format("%dm%02ds", math.floor(s / 60), s % 60)
end

function ModProfilerPanel:new(x, y)
    local o = ISPanel.new(self, x, y, MIN_W, ROW * 6)
    o.moveWithMouse = true
    o.backgroundColor = { r = 0.05, g = 0.05, b = 0.06, a = 0.92 }
    o.borderColor = { r = 1, g = 1, b = 1, a = 0.3 }
    o.expanded = {}
    o.rows = 10
    o.view = "window"
    o.hits = {}
    o.cache, o.cacheAt = nil, 0
    return o
end

function ModProfilerPanel:createChildren()
    ISPanel.createChildren(self)
    local bh = FH + 4
    local function button(title, onclick)
        local b = ISButton:new(0, 4, textW(title) + PAD * 2, bh, title, self, onclick)
        b:initialise()
        b:instantiate()
        self:addChild(b)
        return b
    end
    self.btnClose = button("close", ModProfilerPanel.onClose)
    self.btnReset = button("reset", ModProfilerPanel.onReset)
    self.btnView = button("session", ModProfilerPanel.onView)
    self.btnPower = button("off", ModProfilerPanel.onPower)  -- sized for the wider label
    self:syncPower()
    self:placeButtons()
end

function ModProfilerPanel:buttonsWidth()
    return self.btnClose.width + self.btnReset.width + self.btnView.width + self.btnPower.width + 12
end

function ModProfilerPanel:placeButtons()
    local x = self.width - 4
    for _, b in ipairs({ self.btnClose, self.btnReset, self.btnView, self.btnPower }) do
        x = x - b.width
        b:setX(x)
        x = x - 4
    end
end

function ModProfilerPanel:onClose() self:setVisible(false) end

-- The button shows the state; clicking flips it. Synced every frame, so a change made on
-- the Options page shows here too.
function ModProfilerPanel:syncPower()
    local want = MP.on and "on" or "off"
    if self.btnPower:getTitle() ~= want then
        self.btnPower:setTitle(want)
        self.btnPower:setTooltip(MP.on and "Measuring. Click to stop: it then only passes calls through."
                                         or "Not measuring. Click to start, at once.")
    end
end

-- The same switch as the Options tickbox, and it saves there, so the next load agrees.
function ModProfilerPanel:onPower()
    local on = not MP.on
    MP.setEnabled(on)
    if O.profile ~= nil then
        O.profile:setValue(on)
        if PZAPI ~= nil and PZAPI.ModOptions ~= nil then pcall(function() PZAPI.ModOptions:save() end) end
    end
    self.cache = nil
end
function ModProfilerPanel:onReset() MP.reset(); self.cache = nil end
function ModProfilerPanel:onView()
    self.view = (self.view == "window") and "session" or "window"
    self.btnView:setTitle(self.view == "window" and "session" or "latest")
    self.cache = nil
end

-- The session view re-aggregates everything, so it is rebuilt at most once a second.
function ModProfilerPanel:data()
    if self.view == "window" then return MP.snapshot end
    local t = getTimestampMs()
    if self.cache == nil or t - self.cacheAt > 1000 then
        self.cache, self.cacheAt = MP.session(), t
    end
    return self.cache
end

-- The lines under the bars, worked out before anything is drawn so the panel can be
-- sized to the widest of them.
function ModProfilerPanel:footer(s)
    local lines = {}
    if MP.on and s ~= nil and s.overhead ~= nil and s.span > 0 then
        lines[#lines + 1] = { string.format("Profiling itself: %.1f ms/s", s.overhead / s.span * 1000), 0.6, 0.6, 0.6 }
    elseif not MP.on and MP.pausedPerCallMs ~= nil then
        local rate = MP.callRate and string.format(", ~%.2f ms/s at the last measured rate", MP.pausedPerCallMs * MP.callRate) or ""
        lines[#lines + 1] = { string.format("Off costs %.2f us per handler call%s", MP.pausedPerCallMs * 1000, rate), 0.6, 0.6, 0.6 }
    end
    if MP.clockName == "ms" then
        lines[#lines + 1] = { "Clock in whole ms: only totals over many calls count", 0.6, 0.6, 0.6 }
    end
    if MP.on and s ~= nil and s.timed ~= nil and s.calls > 0 and s.timed < s.calls then
        lines[#lines + 1] = { string.format("Busy handlers sampled: %d%% of calls timed", math.floor(100 * s.timed / s.calls + 0.5)),
                              0.6, 0.6, 0.6 }
    end
    local h = MP.lastHitch
    if h ~= nil then
        local text = string.format("Last hitch %d ms, of which Lua %.0f ms", h.gap, h.lua)
        if h.lua < h.gap / 4 then
            text = text .. ": not mod Lua"
        elseif h.worstMod ~= nil then
            text = text .. string.format(", most in %s (%s)", h.worstMod, h.worstEvent or "?")
        end
        lines[#lines + 1] = { text, 0.85, 0.65, 0.5 }
    end
    lines[#lines + 1] = { "Main-thread Lua handlers only, no Java: 1000 ms/s is the whole thread", 0.5, 0.5, 0.5 }
    lines[#lines + 1] = { "Turn a mod off: main menu > Mods", 0.5, 0.5, 0.5 }
    return lines
end

function ModProfilerPanel:status(s)
    if not MP.on then return "off" end
    if s == nil then return "measuring..." end
    local scope = s.session and ("since reset, " .. mmss(s.span)) or string.format("last %.0f s", s.span / 1000)
    return string.format("%s  |  Lua %.1f%%  |  clock %s", scope, s.luaPct, s.clock)
end

function ModProfilerPanel:fitWidth(s, foot)
    local need = PAD + textW("Mod Profiler") + PAD * 2 + self:buttonsWidth()
    need = math.max(need, PAD * 2 + textW(self:status(s)))
    need = math.max(need, MIN_W)
    for _, l in ipairs(foot) do need = math.max(need, PAD * 2 + textW(l[1])) end
    local cap = math.floor(getCore():getScreenWidth() * 0.5)
    if need > cap then need = cap end
    if math.abs(need - self.width) > 1 then
        self:setWidth(need)
        self:placeButtons()
    end
end

function ModProfilerPanel:text(str, x, y, r, g, b)
    self:drawText(str, x, y, r or 0.85, g or 0.85, b or 0.85, 1, FONT)
end

function ModProfilerPanel:render()
    ISPanel.render(self)
    local s = self:data()
    local foot = self:footer(s)
    self:syncPower()
    self:fitWidth(s, foot)
    local W = self.width
    self.hits = {}

    local y = 4
    self:drawText("Mod Profiler", PAD, y + 2, 1, 1, 1, 1, FONT)
    y = y + FH + 8
    self:text(fit(self:status(s), W - PAD * 2), PAD, y, 0.7, 0.7, 0.7)
    y = y + ROW + 2

    if not MP.on then
        self:text(fit("Not measuring. The on/off button above starts it.", W - PAD * 2), PAD, y)
        y = y + ROW
    elseif s == nil or #s.mods == 0 then
        self:text(string.format("Collecting the first %d-second reading...", MP.cfg.windowSec), PAD, y)
        y = y + ROW
    else
        local top = s.mods[1].total
        if top <= 0 then top = 1 end
        local barX = PAD + NAME_W
        local barW = W - barX - VAL_W - PAD
        for i = 1, math.min(self.rows, #s.mods) do
            local m = s.mods[i]
            local pct = 100 * m.total / s.span
            local r, g, b = shade(pct)
            local open = self.expanded[m.key]
            self.hits[#self.hits + 1] = { y, y + ROW, m.key }
            self:text(fit((open and "- " or "+ ") .. m.name, NAME_W - PAD), PAD, y)
            self:drawRect(barX, y + 3, math.max(2, barW * m.total / top), ROW - 6, 0.9, r, g, b)
            self:drawTextRight(string.format("%.1f ms/s  %.1f%%", m.total / s.span * 1000, pct), W - PAD, y, 0.9, 0.9, 0.9, 1, FONT)
            y = y + ROW
            if open then
                for j = 1, math.min(5, #m.fns) do
                    local f = m.fns[j]
                    self:text(fit(f.event .. "  " .. f.file .. ":" .. f.line, W - VAL_W - PAD * 4), PAD * 3, y, 0.7, 0.7, 0.7)
                    self:drawTextRight(string.format("%.1f ms/s  %.1f%%", f.total / s.span * 1000, 100 * f.total / s.span),
                        W - PAD, y, 0.7, 0.7, 0.7, 1, FONT)
                    y = y + ROW
                end
                if #m.fns > 5 then
                    self:text(string.format("... and %d more", #m.fns - 5), PAD * 3, y, 0.55, 0.55, 0.55)
                    y = y + ROW
                end
            end
        end
        if #s.mods > self.rows then
            self:text(string.format("... and %d more mods, each smaller", #s.mods - self.rows), PAD, y, 0.55, 0.55, 0.55)
            y = y + ROW
        end
    end

    y = y + 4
    self:drawRect(PAD, y, W - PAD * 2, 1, 0.3, 1, 1, 1)
    y = y + 5
    for _, l in ipairs(foot) do
        self:text(fit(l[1], W - PAD * 2), PAD, y, l[2], l[3], l[4])
        y = y + ROW
    end
    y = y + 4
    if self.height ~= y then self:setHeight(y) end
end

function ModProfilerPanel:onMouseDown(x, y)
    self.downX, self.downY = x, y
    self.startX, self.startY = self:getX(), self:getY()
    return ISPanel.onMouseDown(self, x, y)
end

-- A click that did not move the panel toggles the row under it; a drag saves the spot.
function ModProfilerPanel:onMouseUp(x, y)
    ISPanel.onMouseUp(self, x, y)
    if self.downX ~= nil then
        if math.abs(x - self.downX) < 4 and math.abs(y - self.downY) < 4 then
            for _, h in ipairs(self.hits) do
                if y >= h[1] and y < h[2] then
                    self.expanded[h[3]] = not self.expanded[h[3]]
                    break
                end
            end
        end
        if self.startX ~= self:getX() or self.startY ~= self:getY() then savePos(self:getX(), self:getY()) end
    end
    self.downX, self.downY = nil, nil
end

function ModProfilerPanel:onMouseUpOutside(x, y)
    ISPanel.onMouseUpOutside(self, x, y)
    if self.startX ~= nil and (self.startX ~= self:getX() or self.startY ~= self:getY()) then
        savePos(self:getX(), self:getY())
    end
    self.downX, self.downY, self.startX, self.startY = nil, nil, nil, nil
end

local function ensurePanel()
    if panel ~= nil then return panel end
    local sw, sh = getCore():getScreenWidth(), getCore():getScreenHeight()
    local x, y = loadPos()
    -- Off-screen after a resolution change, or never saved: below the top-right corner,
    -- clear of the clock, the speed controls and a minimap.
    if x == nil or x < 0 or y < 0 or x > sw - 40 or y > sh - 40 then
        x, y = sw - MIN_W - 40, math.floor(sh * 0.3)
    end
    panel = ModProfilerPanel:new(x, y)
    panel:initialise()
    panel:addToUIManager()
    panel:setAlwaysOnTop(true)
    panel:setVisible(false)
    panel.rows = val(O.rows, 10)
    return panel
end

function MP.showOverlay(show)
    local p = ensurePanel()
    if show == nil then show = not p:isVisible() end
    p:setVisible(show)
    if show then p:bringToTop() end
end

MP.addRaw("OnKeyPressed", function(key)
    if key == val(O.key, KEY_DEFAULT) then MP.showOverlay() end
end)

-- The game reads ModOptions.ini only when the Options screen is built, so load it here,
-- or a game started without opening Options would run on the defaults.
MP.addRaw("OnGameStart", function()
    setupOptions()
    if PZAPI ~= nil and PZAPI.ModOptions ~= nil then pcall(function() PZAPI.ModOptions:load() end) end
    applyOptions()
    ensurePanel()
    if val(O.overlay, false) then MP.showOverlay(true) end
end)
