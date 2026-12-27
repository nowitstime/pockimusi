-- ============================================================================
-- src/ui/chrome/leadsky.lua — Lead "note sky"
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- The Lead stage's lower box as stars that fly in from the right and play as
-- they reach the glowing left edge. Coming notes are real: the track's
-- recorded notes ahead of the playhead, and the steps a held arp is about to
-- play. Notes that sound (live or playback) burst on the edge.
-- The note letter sits bottom-left; a held B note parks a star on the edge
-- that follows its pitch.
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
local math_pi    = math.pi

return function(Chrome)

local TX, TW, TH = 206, 228, 52
local AHEAD_STEPS = 12          -- the box shows this many 1/16s ahead
local BURST = 0.28              -- seconds a landed note's burst lasts

local function mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1 }
end

-- setColor(mix(a, b, t), alpha) without making the table (it runs for every
-- piece of every star's trail)
local function setMixed(a, b, t, alpha)
    love.graphics.setColor(a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, alpha or 1)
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
    -- 15% of the way each 60th of a second, whatever the frame rate
    local dt = love.timer.getDelta and love.timer.getDelta() or 1 / 60
    local k = 1 - 0.85 ^ (math_min(dt, 0.1) * 60)
    state.skyLo = state.skyLo and (state.skyLo + (lo - state.skyLo) * k) or lo
    state.skyHi = state.skyHi and (state.skyHi + (hi - state.skyHi) * k) or hi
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
        setMixed(C.BG, col, deep * (0.5 - math_abs(t - 0.5)) * 0.35)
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
            setMixed(C.TEXT, col, math_min(1, t0 * 2.5), a * (1 - t1) ^ 1.15)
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
local function heldStars(self, col, holds, x, py)
    local C = Config.COLORS
    for _, hd in ipairs(holds) do
        local y = py(hd.semis, 1)
        local pulse = self:beatWave(1)
        glow(self, col, x, y, 4 + pulse * 0.6, 0.5)
        self:setColor(col, 0.25 + 0.15 * pulse)
        love.graphics.circle("line", x, y, 5 + pulse * 0.8)
        self:drawStarGlint(x, y, 5, mix(col, C.TEXT, 0.6), 0.9)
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
-- The sky
-- ---------------------------------------------------------------------------
local function drawSky(self, col, ty, notes, hits, lo, hi, window, ctx)
    panel(self, col, ty, 1)
    local x0 = TX + 8
    local pps = (TW - 14) / window
    -- (the bottom row is kept clear for the note letter)
    local function py(s) return ty + TH - 14 - (s - lo) / (hi - lo) * (TH - 22) end
    edge(self, col, ty, math_min(1, strongestHit(hits) + (ctx.holds[1] and 0.15 or 0)), x0)
    flyIn(self, col, notes, hits, window, x0, py, {
        place = function(nt) return x0 + nt.ahead * pps, py(nt.semis) end,
        trail = function(nt) return math_min(nt.len, window * 0.25) * pps * 2.6 end,
    }, function() return x0 end)
    heldStars(self, col, ctx.holds, x0, py)
    noteLetter(self, ty, x0, ctx.holds, ctx)
end

-- ---------------------------------------------------------------------------
-- Entry: the Lead view calls this in place of the pitch trace
-- ---------------------------------------------------------------------------
function Chrome:drawLeadSky(def, state, track, col, ty)
    local stepSec = Looper:getLoopDuration() / (16 * Looper.bars)
    local window = AHEAD_STEPS * stepSec
    local notes = comingNotes(def, state, track, window)
    local hits = recentHits(state)
    local holds = holdingNotes(state)
    local lo, hi = easedRange(state, notes, hits, holds)
    local last = state.skyHits and state.skyHits[#state.skyHits]
    local ctx = { lastHit = last, lastAge = last and ((state.skyClock or 0) - last.t) / (stepSec * 8) or nil,
                  holds = holds }
    drawSky(self, col, ty, notes, hits, lo, hi, window, ctx)
end

end
