-- ============================================================================
-- src/ui/chrome/leadsky.lua — Lead "note sky" (testing: LEAD: NOTE SKY)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- The Lead stage's lower box as stars that fly in from the right and play as
-- they reach the glowing left edge. Coming notes are real: the track's
-- recorded notes ahead of the playhead, and the steps a held arp is about to
-- play. Notes that sound (live or playback) burst on the edge.
-- Looks: POLISHED, LANES, MOON, WARP, GRID (TRACE = the old pitch trace).
-- POLISHED and GRID show the note letter bottom-left; a held B note parks a
-- star on the edge that follows its pitch (testing: LEAD: HOLD STAR).
-- ============================================================================

local Config   = require("src.config")
local Theory   = require("src.theory")
local Looper   = require("src.looper")
local Harmony  = require("src.harmony")

local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_abs   = math.abs
local math_cos   = math.cos
local math_sin   = math.sin
local math_sqrt  = math.sqrt
local math_pi    = math.pi

return function(Chrome)

local TX, TW, TH = 206, 228, 52
local AHEAD_STEPS = 12          -- the box shows this many 1/16s ahead
local BURST = 0.28              -- seconds a landed note's burst lasts

local function mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1 }
end

local function inX(x) return x > TX + 2 and x < TX + TW - 2 end

-- ---------------------------------------------------------------------------
-- What is coming: { ahead = seconds, semis, deg, accent, ghost, len = seconds }
-- ---------------------------------------------------------------------------
local function comingNotes(def, state, track, window)
    local out = {}
    local tps = Looper:getTicksPerSecond()
    local loop = Looper:getLoopTicks()

    -- recorded notes ahead of the playhead
    if Looper.playing and not track.muted then
        local winTicks = window * tps
        for _, ev in ipairs(track.events or {}) do
            if not ev.open then
                local t = (ev.tick + Looper:getSwingOffset(ev, track)) % loop
                local d = (t - Looper.tick) % loop
                if d > 0 and d <= winTicks then
                    local semis = ev.semis or 0
                    if state.follow and ev.degree then
                        semis = def:pitchFor(state, ev.degree, ev.octave, Harmony:chordAt(ev.tick, def.CHORD_LOOKAHEAD), ev.acc)
                    end
                    local vel = ev.vel or 0.8
                    out[#out + 1] = { ahead = d / tps, semis = semis, deg = ev.degree or 1,
                                      accent = vel >= 0.9, ghost = vel < 0.6,
                                      len = math_max(1, ev.len or 0) / tps }
                end
            end
        end
    end

    -- the steps a held arp is about to play
    local btn = state.arpBtn
    if btn then
        local bd = def:getButtonDef(state, btn)
        local steps = def:arpPreviewSteps(state, btn, state.activeDegree or 1)
        local degs = def:getPattern(state).degrees
        local n = #degs
        local perBar = def:getArpSteps(state)
        local stepDur = Looper:getLoopDuration() / (perBar * Looper.bars)
        local first, gridIdx
        if Looper.playing then
            local u = Looper.phase * perBar * Looper.bars
            gridIdx = math_floor(u) + 1
            first = (gridIdx - u) * stepDur
        else
            gridIdx = (state.arpStep or 0)
            first = math_max(0, state.arpTimer or 0)
        end
        local octave = (state.liveOctave or 0)
        local mask = def.GROOVE_MASKS[bd and bd.mode or ""]
        local j = 0
        while first + j * stepDur <= window and j < 64 do
            local s
            if mask then
                s = steps[(((gridIdx + j) % #steps) + #steps) % #steps + 1]
            else
                s = steps[(((state.arpStep or 0) + j) % #steps) + 1]
            end
            if s and not s.rest then
                local r = s.rung + (s.oct or 0) * n
                local deg, oct = degs[(r % n) + 1], math_floor(r / n) + octave
                local chord = state.follow and Harmony:chordAt((Looper.tick + (first + j * stepDur) * tps) % loop, def.CHORD_LOOKAHEAD) or nil
                out[#out + 1] = { ahead = first + j * stepDur, semis = def:pitchFor(state, deg, oct, chord), deg = deg,
                                  accent = s.accent, ghost = s.ghost, len = stepDur * (s.ghost and 0.3 or 0.6) }
            end
            j = j + 1
        end
    end
    return out
end

-- Notes that just sounded (Lead:noteOn feeds state.skyHits)
local function recentHits(state)
    local out = {}
    local now = state.skyClock or 0
    for _, h in ipairs(state.skyHits or {}) do
        local age = now - h.t
        if age >= 0 and age < BURST then
            out[#out + 1] = { age = age / BURST, semis = h.semis, deg = h.deg, accent = h.accent }
        end
    end
    return out
end

-- Notes being held right now (B on the live track, or recorded B notes
-- playing back): their live pitch, so a held star can ride the edge
local function holdingNotes(state)
    local out = {}
    local h = state.handles and state.handles[#state.handles]
    if h and h.ev and h.ev.action == "B" and h:isHeld() then
        local v = state.voices and state.voices[h.ev]
        out[#out + 1] = { semis = (v and v.getPitch and v:getPitch()) or h.bentSemis or h.ev.semis or 0, live = true }
    end
    for ev, p in pairs(state.playing or {}) do
        local v = p.voice
        if ev.action == "B" and v and v.isReleased and not v:isReleased() then
            out[#out + 1] = { semis = (v.getPitch and v:getPitch()) or p.semis or 0 }
        end
    end
    return out
end

-- A pitch range that eases toward what's on screen, so stars don't jump
local function easedRange(state, notes, hits, holds)
    local lo, hi
    for _, list in ipairs({ notes, hits, holds or {} }) do
        for _, nt in ipairs(list) do
            lo = lo and math_min(lo, nt.semis) or nt.semis
            hi = hi and math_max(hi, nt.semis) or nt.semis
        end
    end
    if not lo then lo, hi = state.skyLo or 0, state.skyHi or 12 end
    if hi - lo < 12 then local m = (lo + hi) * 0.5; lo, hi = m - 6, m + 6 end
    state.skyLo = state.skyLo and (state.skyLo + (lo - state.skyLo) * 0.15) or lo
    state.skyHi = state.skyHi and (state.skyHi + (hi - state.skyHi) * 0.15) or hi
    return state.skyLo, state.skyHi
end

-- ---------------------------------------------------------------------------
-- Drawing pieces
-- ---------------------------------------------------------------------------
local function panel(self, col, ty, deep)
    local C = Config.COLORS
    local bands = 13
    for i = 0, bands - 1 do
        local t = i / (bands - 1)
        self:setColor(mix(C.BG, col, deep * (0.5 - math_abs(t - 0.5)) * 0.35))
        love.graphics.rectangle("fill", TX + 1, ty + 1 + i * (TH - 2) / bands, TW - 2, (TH - 2) / bands + 1)
    end
    self:setColor(C.GRID)
    love.graphics.rectangle("line", TX, ty, TW, TH, 6, 6)
end

local function edge(self, col, ty, hit, x)
    for i = 0, 9 do
        self:setColor(col, (0.05 + hit * 0.10) * (1 - i / 10))
        love.graphics.rectangle("fill", x - 4 + i * 2, ty + 3, 2, TH - 6)
    end
    self:setColor(col, 0.55 + hit * 0.45)
    love.graphics.setLineWidth(1.5)
    love.graphics.line(x, ty + 5, x, ty + TH - 5)
    love.graphics.setLineWidth(1)
end

local function trail(self, col, x, y, len, w, a)
    local C = Config.COLORS
    local seg = 14
    for j = seg, 1, -1 do
        local t0, t1 = (j - 1) / seg, j / seg
        local x0, x1 = x + len * t0, math_min(x + len * t1, TX + TW - 3)
        if inX(x0) and x1 > x0 then
            self:setColor(mix(C.TEXT, col, math_min(1, t0 * 2.5)), a * (1 - t1) ^ 1.15)
            love.graphics.setLineWidth(math_max(0.5, w * (1 - t0 * 0.85)))
            love.graphics.line(x0, y, x1, y)
        end
    end
    love.graphics.setLineWidth(1)
end

local function glow(self, col, x, y, r, a)
    for i = 4, 1, -1 do
        self:setColor(col, a * 0.07 * (5 - i))
        love.graphics.circle("fill", x, y, r * (0.8 + i * 0.5))
    end
end

local function star(self, col, x, y, nt, near, scale)
    local C = Config.COLORS
    scale = scale or 1
    if nt.ghost then
        self:setColor(col, 0.35 + 0.4 * near)
        love.graphics.circle("fill", x, y, 1.3)
        return
    end
    local r = (nt.accent and 4.6 or 3.6) * (0.85 + 0.25 * near) * scale
    glow(self, col, x, y, r * 0.7, 0.6 + 0.4 * near)
    self:drawStarGlint(x, y, r, mix(col, C.TEXT, 0.35 * near), 0.7 + 0.3 * near)
end

local function burst(self, col, x, y, t, accent)
    local C = Config.COLORS
    local r = 3 + t * (accent and 13 or 10)
    self:setColor(col, 0.8 * (1 - t))
    love.graphics.setLineWidth(1.4)
    love.graphics.circle("line", x, y, r)
    love.graphics.setLineWidth(1)
    for i = 0, 5 do
        local a = i / 6 * 2 * math_pi + 0.3
        self:setColor(C.TEXT, 0.7 * (1 - t))
        love.graphics.circle("fill", x + math_cos(a) * r * 1.15, y + math_sin(a) * r * 0.9, 0.8)
    end
    glow(self, col, x, y, 5, 1 - t * 0.5)
    self:drawStarGlint(x, y, accent and 9 or 7.5, C.TEXT, 1 - t * 0.6)
end

local function strongestHit(hits)
    local h = 0
    for _, hit in ipairs(hits) do h = math_max(h, 1 - hit.age) end
    return h
end

-- The shared "fly in, land on the edge" body; `place(nt, near)` -> x, y, scale
local function flyIn(self, col, notes, hits, window, x0, py, lenPx, edgeAt)
    for _, nt in ipairs(notes) do
        local near = 1 - nt.ahead / window
        local x, y, sc = lenPx.place(nt, near)
        if inX(x) and x > x0 + 3 then
            if not nt.ghost then
                trail(self, col, x, y, lenPx.trail(nt, x), (nt.accent and 3.2 or 2.4) * (sc or 1), 0.4 + 0.5 * near)
            end
            star(self, col, x, y, nt, near, sc)
        end
    end
    for _, h in ipairs(hits) do
        local y = py(h.semis, 1)
        burst(self, col, edgeAt(y), y, h.age, h.accent)
    end
end

-- A held note: a star parked on the edge that slides with the pitch
local function heldStars(self, col, holds, x, py, clock)
    local C = Config.COLORS
    for _, hd in ipairs(holds) do
        local y = py(hd.semis, 1)
        local pulse = 0.5 + 0.5 * math_sin(clock * 7)
        glow(self, col, x, y, 5.5 + pulse * 1.5, 0.9)
        self:setColor(col, 0.5 + 0.3 * pulse)
        love.graphics.setLineWidth(1.2)
        love.graphics.circle("line", x, y, 6 + pulse * 1.5)
        love.graphics.setLineWidth(1)
        self:drawStarGlint(x, y, 6.5, C.TEXT, 1)
    end
end

-- The note's letter in the bottom-left corner: the held note, else the last
local function noteLetter(self, ty, x0, holds, ctx)
    local C = Config.COLORS
    local semis, a
    if holds[1] then semis, a = holds[1].semis, 1
    elseif ctx.lastHit then semis, a = ctx.lastHit.semis, math_max(0.35, 1 - (ctx.lastAge or 0)) end
    if not semis then return end
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.TEXT, a)
    love.graphics.print(Theory.NOTE_NAMES[(math_floor(semis + 0.5) % 12) + 1], x0 + 6, ty + TH - 12)
end

-- ---------------------------------------------------------------------------
-- The looks
-- ---------------------------------------------------------------------------
local LOOKS = {}

function LOOKS.POLISHED(self, col, ty, notes, hits, lo, hi, window, ctx)
    panel(self, col, ty, 1)
    local x0 = TX + 8
    local pps = (TW - 14) / window
    -- (the bottom row is kept clear for the note letter, as on GRID)
    local function py(s) return ty + TH - 14 - (s - lo) / (hi - lo) * (TH - 22) end
    edge(self, col, ty, math_min(1, strongestHit(hits) + (ctx.holds[1] and 0.4 or 0)), x0)
    flyIn(self, col, notes, hits, window, x0, py, {
        place = function(nt) return x0 + nt.ahead * pps, py(nt.semis) end,
        trail = function(nt) return math_min(nt.len, window * 0.25) * pps * 2.6 end,
    }, function() return x0 end)
    heldStars(self, col, ctx.holds, x0, py, ctx.clock)
    noteLetter(self, ty, x0, ctx.holds, ctx)
end

function LOOKS.GRID(self, col, ty, notes, hits, lo, hi, window, ctx)
    local C = Config.COLORS
    panel(self, col, ty, 0.7)
    local x0 = TX + 8
    local pps = (TW - 14) / window
    -- beat lines sliding in (a small star on each bar line)
    if Looper.playing then
        local beatSec = Looper:getLoopDuration() / (4 * Looper.bars)
        local u = Looper.phase * 4 * Looper.bars
        local b = math_floor(u) + 1
        while (b - u) * beatSec <= window do
            local x = x0 + (b - u) * beatSec * pps
            if inX(x) then
                local bar = (b % 4) == 0
                self:setColor(col, bar and 0.28 or 0.12)
                love.graphics.line(x, ty + 4, x, ty + TH - 4)
                if bar then self:drawStarGlint(x, ty + 5, 2.6, col, 0.6) end
            end
            b = b + 1
        end
    end
    local function py(s) return ty + TH - 14 - (s - lo) / (hi - lo) * (TH - 22) end
    edge(self, col, ty, strongestHit(hits), x0)
    flyIn(self, col, notes, hits, window, x0, py, {
        place = function(nt) return x0 + nt.ahead * pps, py(nt.semis) end,
        trail = function(nt) return math_min(nt.len, window * 0.25) * pps * 2.6 end,
    }, function() return x0 end)
    heldStars(self, col, ctx.holds, x0, py, ctx.clock)
    noteLetter(self, ty, x0, ctx.holds, ctx)
end

function LOOKS.LANES(self, col, ty, notes, hits, lo, hi, window)
    local C = Config.COLORS
    panel(self, col, ty, 0.6)
    local x0 = TX + 22
    local pps = (TX + TW - 8 - x0) / window
    -- a lane per distinct pitch on screen, labelled with its scale degree
    local keys, deg = {}, {}
    for _, list in ipairs({ notes, hits }) do
        for _, nt in ipairs(list) do
            local k = math_floor(nt.semis + 0.5)
            if not deg[k] then keys[#keys + 1] = k; deg[k] = nt.deg or 1 end
        end
    end
    table.sort(keys)
    if #keys == 0 then return end
    local idx = {}
    for i, k in ipairs(keys) do idx[k] = i end
    local laneH = math_min(14, (TH - 8) / #keys)
    local top = ty + TH * 0.5 + laneH * #keys * 0.5
    local function ly(s) return top - (idx[math_floor(s + 0.5)] - 0.5) * laneH end
    local lit = {}
    for _, h in ipairs(hits) do lit[math_floor(h.semis + 0.5)] = math_max(lit[math_floor(h.semis + 0.5)] or 0, 1 - h.age) end
    love.graphics.setFont(self.fontTiny)
    for _, k in ipairs(keys) do
        local y = ly(k)
        local root = deg[k] == 1
        self:setColor(col, root and 0.22 or 0.12)
        love.graphics.line(x0, y, TX + TW - 6, y)
        local a = lit[k] or 0
        local lbl = tostring(deg[k])
        self:setColor(a > 0 and C.TEXT or (root and col or C.MUTED), a > 0 and 1 or 0.8)
        love.graphics.print(lbl, math_floor(TX + 9 - self.fontTiny:getWidth(lbl) * 0.5), math_floor(y - 6))
        if a > 0 then
            glow(self, col, x0, y, 4, a)
            self:drawStarGlint(x0, y, 6 + a * 3, C.TEXT, 1)
        else
            self:setColor(col, 0.45)
            love.graphics.circle("line", x0, y, 2.6)
        end
    end
    for _, nt in ipairs(notes) do
        local near = 1 - nt.ahead / window
        local x, y = x0 + nt.ahead * pps, ly(nt.semis)
        if inX(x) and x > x0 + 4 then
            if not nt.ghost then trail(self, col, x, y, math_min(nt.len, window * 0.25) * pps * 2.2, nt.accent and 3 or 2.2, 0.35 + 0.5 * near) end
            star(self, col, x, y, nt, near)
        end
    end
end

function LOOKS.MOON(self, col, ty, notes, hits, lo, hi, window)
    panel(self, col, ty, 0.8)
    local cx, R = TX - 30, 46
    local midY = ty + TH * 0.5
    local pps = (TW - 24) / window
    local function py(s) return ty + TH - 9 - (s - lo) / (hi - lo) * (TH - 18) end
    local function edgeX(y) local dy = y - midY; return cx + math_sqrt(math_max(0, R * R - dy * dy)) end
    local hit = strongestHit(hits)
    for i = 0, 8 do
        self:setColor(col, (0.06 + hit * 0.05) * (1 - i / 9))
        love.graphics.setLineWidth(3)
        love.graphics.arc("line", "open", cx, midY, R + i * 2.5, -0.45, 0.45)
    end
    self:setColor(col, 0.7 + hit * 0.3)
    love.graphics.setLineWidth(1.6)
    love.graphics.arc("line", "open", cx, midY, R, -0.5, 0.5)
    love.graphics.setLineWidth(1)
    flyIn(self, col, notes, hits, window, TX, py, {
        place = function(nt) local y = py(nt.semis); return edgeX(y) + nt.ahead * pps, y end,
        trail = function(nt) return math_min(nt.len, window * 0.25) * pps * 2.4 end,
    }, edgeX)
end

function LOOKS.WARP(self, col, ty, notes, hits, lo, hi, window)
    panel(self, col, ty, 1.2)
    local x0 = TX + 8
    local midY = ty + TH * 0.5
    local function base(s) return ty + TH - 9 - (s - lo) / (hi - lo) * (TH - 18) end
    local function py(s, near) return midY + (base(s) - midY) * (0.35 + 0.65 * near) end
    local function px(sec) return x0 + (TW - 16) * (math_max(0, sec / window) ^ 0.7) end
    for i = 0, 4 do
        local yy = ty + 6 + i * (TH - 12) / 4
        self:setColor(col, 0.08)
        love.graphics.line(x0, yy, TX + TW - 6, midY + (yy - midY) * 0.35)
    end
    edge(self, col, ty, strongestHit(hits), x0)
    flyIn(self, col, notes, hits, window, x0, py, {
        place = function(nt, near) return px(nt.ahead), py(nt.semis, near), 0.4 + 0.75 * near end,
        trail = function(nt, x) return px(nt.ahead + math_min(nt.len, window * 0.25) * 1.6) - x end,
    }, function() return x0 end)
end

-- ---------------------------------------------------------------------------
-- Entry: the Lead view calls this in place of the pitch trace
-- ---------------------------------------------------------------------------
function Chrome:leadSkyLook()
    local look = self.mockOpt and self.mockOpt.LEADSKY or "TRACE"
    return LOOKS[look] and look or nil
end

function Chrome:drawLeadSky(def, state, track, col, ty)
    local look = self:leadSkyLook()
    local stepSec = Looper:getLoopDuration() / (16 * Looper.bars)
    local window = AHEAD_STEPS * stepSec
    local notes = comingNotes(def, state, track, window)
    local hits = recentHits(state)
    local holds = (self.mockOpt and self.mockOpt.LEADHOLD == "OFF") and {} or holdingNotes(state)
    local lo, hi = easedRange(state, notes, hits, holds)
    local last = state.skyHits and state.skyHits[#state.skyHits]
    local ctx = { lastHit = last, lastAge = last and ((state.skyClock or 0) - last.t) / (stepSec * 8) or nil,
                  holds = holds, clock = state.skyClock or 0 }
    LOOKS[look](self, col, ty, notes, hits, lo, hi, window, ctx)
end

end
