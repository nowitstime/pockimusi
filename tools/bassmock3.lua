-- tools/bassmock3.lua — Bass stage mock-ups, round 3 (not game code).
-- Same information as today's Bass view (note, line under it, capsules,
-- live waveform, 1.2 s pitch trace), restyled three ways.
local Config  = require("src.config")
local Theory  = require("src.theory")
local Looper  = require("src.looper")
local Harmony = require("src.harmony")
local Input   = require("src.input")
local floor, sin, cos, pi, min, max = math.floor, math.sin, math.cos, math.pi, math.min, math.max

return function(Chrome, variant, Bass)

local C = Config.COLORS
local NN = Theory.NOTE_NAMES
local function nn(s) return NN[(floor(s + 0.5) % 12) + 1] end
local DEG_NAME = { [1] = "ROOT", [2] = "2ND", [3] = "3RD", [4] = "4TH", [5] = "5TH", [6] = "6TH", [7] = "7TH", [8] = "OCTAVE", [-2] = "LOW 5TH" }

-- the trace also remembers the articulation of each moment (mock only)
local orig = Bass.sampleTrace
Bass.sampleTrace = function(self, state)
    orig(self, state)
    local smp = state.trace[state.traceHead]
    if smp then smp.art = state.lastArticulation end
end

local function centred(self, font, txt, cx, y, colr, a)
    love.graphics.setFont(font)
    self:setColor(colr, a)
    love.graphics.print(txt, floor(cx - font:getWidth(txt) * 0.5), y)
end

local function panel(self, x, y, w, h, fill)
    self:setColor(fill or C.BG)
    love.graphics.rectangle("fill", x, y, w, h, 6, 6)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", x, y, w, h, 6, 6)
end

local function header(self, def, state, col, voice)
    local semis = voice and voice:getPitch() or def:pitchFor(state, state.activeDegree or 1, 0, (Harmony:chordAt(Looper.tick)))
    local chord = Harmony:chordAt(Looper.tick)
    centred(self, self.fontHuge, nn(semis), 320, 100, voice and C.TEXT or col)
    local sub = string.format("%s OF %s  -  %s", DEG_NAME[state.activeDegree or 1] or "", Theory:chordName(chord),
        voice and (state.lastArticulation or "HOLD") or "READY")
    centred(self, self.fontTiny, sub, 320, 136, C.MUTED)
    local patch = def:getPatch(state)
    self:drawCapsuleRow(320, 152, 14, {
        { patch and patch.label or "?", C.GRID, C.PANEL_HI, col },
        { "GLIDE " .. (state.glide or "MEDIUM"), C.GRID, C.PANEL_HI, C.MUTED },
        { Harmony:followChip(state.follow), C.GRID, C.PANEL_HI, C.MUTED },
    })
end

-- pitch window for the trace: at least an octave, centred on what was played
local function window(trace)
    local lo, hi
    for _, s in ipairs(trace) do
        if s then lo = lo and min(lo, s.semis) or s.semis; hi = hi and max(hi, s.semis) or s.semis end
    end
    if not lo then return nil end
    local mid, span = (lo + hi) * 0.5, max(12, hi - lo + 4)
    return mid - span * 0.5, mid + span * 0.5
end

-- chord tones of the chord now as horizontal guides inside a pitch window
local function chordGuides(self, def, state, col, x, y, w, h, lo, hi, labelX)
    local chord = Harmony:chordAt(Looper.tick)
    for _, d in ipairs({ -2, 1, 3, 5, 8 }) do
        for o = -1, 1 do
            local s = def:pitchFor(state, d, o, chord)
            if s >= lo and s <= hi and not (d == 8 and o == 1) and not (d == -2 and o ~= 0) then
                local gy = y + h - 4 - (s - lo) / (hi - lo) * (h - 8)
                self:setColor(d == 1 and col or C.GRID, d == 1 and 0.35 or 0.7)
                love.graphics.line(x + 18, gy, x + w - 4, gy)
                love.graphics.setFont(self.fontTiny)
                self:setColor(d == 1 and col or C.DIM)
                love.graphics.print(nn(s), labelX or (x + 4), floor(gy - 6))
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- A. STRING: the trace is a glowing string over the chord's notes; its
-- newest stretch vibrates with the live waveform
-- ---------------------------------------------------------------------------
local function drawString(self, def, state, col, x, y, w, h)
    panel(self, x, y, w, h)
    local trace = def:getTrace(state)
    local lo, hi = window(trace)
    if not lo then centred(self, self.fontTiny, "PLAY A NOTE", x + w / 2, y + h / 2 - 6, C.DIM); return end
    chordGuides(self, def, state, col, x, y, w, h, lo, hi)
    local n = #trace
    local function px(i) return x + 22 + (i - 1) / (n - 1) * (w - 30) end
    local function py(s) return y + h - 4 - (s - lo) / (hi - lo) * (h - 8) end
    for pass = 1, 2 do
        love.graphics.setLineWidth(pass == 1 and 6 or 2)
        for i = 2, n do
            local a, b = trace[i - 1], trace[i]
            if a and b then
                local vib = 0
                if i > n - 22 then
                    local k = (i - (n - 22)) / 22
                    vib = sin(i * 1.7 * state.oscFreqRatio + state.oscPhase) * 5 * b.level * k
                end
                self:setColor(col, (pass == 1 and 0.18 or 1) * (0.4 + 0.6 * min(1, b.level * 1.6)))
                love.graphics.line(px(i - 1), py(a.semis) + (i > n - 21 and vib * 0.9 or 0), px(i), py(b.semis) + vib)
            end
        end
    end
    love.graphics.setLineWidth(1)
    local last = trace[n]
    if last then
        self:drawStarGlint(px(n), py(last.semis), 7, C.TEXT, 1)
    end
end

-- ---------------------------------------------------------------------------
-- B. MOON: the waveform wraps round a moon (left), the trace is a star trail
-- over the chord's notes (right)
-- ---------------------------------------------------------------------------
local function drawMoon(self, def, state, col, voice, x, y, w, h)
    panel(self, x, y, w, h)
    local cx, cy, r = x + 40, y + h / 2, 22
    self:setColor(C.PANEL_HI); love.graphics.circle("fill", cx, cy, r)
    self:setColor(col, 0.25); love.graphics.circle("fill", cx + 6, cy - 4, r * 0.8)
    self:setColor(C.BG); love.graphics.circle("fill", cx + 11, cy - 7, r * 0.72)
    local pts = {}
    for i = 0, 96 do
        local t = i / 96 * pi * 2
        local w1 = t * 6 * state.oscFreqRatio + state.oscPhase
        local wave = (sin(w1) + 0.5 * sin(w1 * 2) + 0.25 * sin(w1 * 3)) * 0.6
        local rr = r + 8 + wave * 7 * state.oscAmp
        pts[#pts + 1] = cx + cos(t) * rr; pts[#pts + 1] = cy + sin(t) * rr
    end
    self:setColor(col, voice and 1 or 0.35)
    love.graphics.setLineWidth(1.6); love.graphics.line(pts); love.graphics.setLineWidth(1)
    -- star trail
    local tx, tw = x + 84, w - 88
    local trace = def:getTrace(state)
    local lo, hi = window(trace)
    if not lo then return end
    chordGuides(self, def, state, col, tx - 16, y, tw + 16, h, lo, hi, x + w - 16)
    local n = #trace
    for i = 1, n, 2 do
        local s = trace[i]
        if s then
            local k = i / n
            local sx = tx + (i - 1) / (n - 1) * (tw - 18)
            local sy = y + h - 4 - (s.semis - lo) / (hi - lo) * (h - 8)
            self:setColor(s.art == "ACCENT" and C.AMBER or col, (0.15 + 0.85 * k) * (0.4 + 0.6 * min(1, s.level * 1.6)))
            love.graphics.circle("fill", sx, sy, 0.6 + 2.2 * k * min(1, s.level * 1.6))
        end
    end
    local last = trace[n]
    if last then
        self:drawStarGlint(tx + tw - 18, y + h - 4 - (last.semis - lo) / (hi - lo) * (h - 8), 8, C.TEXT, 1)
    end
end

-- ---------------------------------------------------------------------------
-- C. RIBBON: the trace is a ribbon whose thickness is the note's level (you
-- see attack, hold and release); the head carries the live waveform;
-- accents flash, staccato notes are short beads
-- ---------------------------------------------------------------------------
local function drawRibbon(self, def, state, col, voice, x, y, w, h)
    panel(self, x, y, w, h)
    local trace = def:getTrace(state)
    local lo, hi = window(trace)
    if not lo then centred(self, self.fontTiny, "PLAY A NOTE", x + w / 2, y + h / 2 - 6, C.DIM); return end
    chordGuides(self, def, state, col, x, y, w, h, lo, hi)
    local n = #trace
    local headW = 40
    local function px(i) return x + 22 + (i - 1) / (n - 1) * (w - 30 - headW) end
    local function py(s) return y + h - 4 - (s - lo) / (hi - lo) * (h - 8) end
    for i = 2, n do
        local a, b = trace[i - 1], trace[i]
        if a and b then
            local ta, tb = 1 + 9 * min(1, a.level * 1.6), 1 + 9 * min(1, b.level * 1.6)
            local x1, x2, y1, y2 = px(i - 1), px(i), py(a.semis), py(b.semis)
            self:setColor(b.art == "ACCENT" and C.AMBER or col, b.released and 0.35 or 0.75)
            love.graphics.polygon("fill", x1, y1 - ta / 2, x2, y2 - tb / 2, x2, y2 + tb / 2, x1, y1 + ta / 2)
        end
    end
    -- head: the live waveform, at the current pitch
    local last = trace[n]
    if last then
        local hx, hy = px(n), py(last.semis)
        local pts = {}
        for i = 0, headW, 2 do
            local w1 = (i / headW) * pi * 2 * 2.5 * state.oscFreqRatio + state.oscPhase
            local wave = (sin(w1) + 0.5 * sin(w1 * 2) + 0.25 * sin(w1 * 3)) * 0.6
            pts[#pts + 1] = hx + i; pts[#pts + 1] = hy + wave * 9 * state.oscAmp
        end
        self:setColor(C.TEXT, voice and 1 or 0.4)
        love.graphics.setLineWidth(1.4); love.graphics.line(pts); love.graphics.setLineWidth(1)
    end
end


-- ---------------------------------------------------------------------------
-- D. ASTROLABE: pitch is an angle round a dial of the 12 notes (chord tones
-- named), the trace spirals outward with time, the waveform sits in the hub
-- ---------------------------------------------------------------------------
local function drawAstrolabe(self, def, state, col, voice, x, y, w, h)
    panel(self, x, y, w, h)
    local cx, cy = x + w / 2, y + h / 2
    local R = h / 2 - 14
    local chord = Harmony:chordAt(Looper.tick)
    local tones = {}
    for _, d in ipairs({ 1, 3, 5 }) do tones[def:pitchFor(state, d, 0, chord) % 12] = d end
    local root = Theory:getRootSemis()
    local function ang(s) return -pi / 2 + ((s - root) % 12) / 12 * pi * 2 end
    self:setColor(C.GRID); love.graphics.circle("line", cx, cy, R); love.graphics.circle("line", cx, cy, R * 0.45)
    for pc = 0, 11 do
        local a = ang(root + pc)
        local d = tones[(root + pc) % 12]
        local r1, r2 = R - (d and 5 or 3), R
        self:setColor(d and col or C.DIM)
        love.graphics.line(cx + cos(a) * r1, cy + sin(a) * r1, cx + cos(a) * r2, cy + sin(a) * r2)
        if d then
            local lx, ly = cx + cos(a) * (R + 8), cy + sin(a) * (R + 8)
            centred(self, self.fontTiny, nn(root + pc), lx, ly - 6, d == 1 and C.TEXT or col)
        end
    end
    -- spiral trace: angle = pitch, radius = age (newest outside)
    local trace = def:getTrace(state)
    local n = #trace
    local prev
    love.graphics.setLineWidth(1.8)
    for i = 1, n do
        local s = trace[i]
        if s then
            local r = R * 0.5 + (i / n) * R * 0.42
            local a = ang(s.semis)
            local px, py = cx + cos(a) * r, cy + sin(a) * r
            if prev then
                self:setColor(s.art == "ACCENT" and C.AMBER or col, (0.2 + 0.8 * i / n) * (0.4 + 0.6 * min(1, s.level * 1.6)))
                love.graphics.line(prev[1], prev[2], px, py)
            end
            prev = { px, py }
        else
            prev = nil
        end
    end
    love.graphics.setLineWidth(1)
    if prev then self:drawStarGlint(prev[1], prev[2], 7, C.TEXT, 1) end
    -- hub: the live waveform
    local pts, hr = {}, R * 0.4
    for i = 0, 24 do
        local t = i / 24
        local w1 = t * pi * 2 * 2 * state.oscFreqRatio + state.oscPhase
        local wave = (sin(w1) + 0.5 * sin(w1 * 2) + 0.25 * sin(w1 * 3)) * 0.6
        pts[#pts + 1] = cx - hr * 0.8 + t * hr * 1.6; pts[#pts + 1] = cy + wave * hr * 0.5 * state.oscAmp
    end
    self:setColor(col, voice and 1 or 0.35); love.graphics.line(pts)
    -- now / next on the sides
    local nxt = Harmony:nextChordAt(Looper.tick)
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.MUTED); love.graphics.print("NOW", x + 8, y + 8)
    self:setColor(C.TEXT); love.graphics.print(Theory:chordName(chord), x + 8, y + 22)
    self:setColor(C.DIM); love.graphics.print("NEXT", x + w - 8 - self.fontTiny:getWidth("NEXT"), y + 8)
    self:setColor(C.MUTED); love.graphics.print(Theory:chordName(nxt), x + w - 8 - self.fontTiny:getWidth(Theory:chordName(nxt)), y + 22)
end

-- ---------------------------------------------------------------------------
-- E. NECK: pitch runs left to right across frets (chord tones as inlays),
-- time falls downward like a waterfall; the string at the top vibrates with
-- the live waveform where the note is being played
-- ---------------------------------------------------------------------------
local function drawNeck(self, def, state, col, voice, x, y, w, h)
    panel(self, x, y, w, h)
    local trace = def:getTrace(state)
    local lo, hi = window(trace)
    if not lo then lo, hi = -2, 14 end
    lo, hi = floor(lo), floor(hi) + 1
    local function px(s) return x + 8 + (s - lo) / (hi - lo) * (w - 16) end
    local chord = Harmony:chordAt(Looper.tick)
    local tones = {}
    for _, d in ipairs({ 1, 3, 5 }) do tones[def:pitchFor(state, d, 0, chord) % 12] = d end
    local top = y + 22
    for s = lo, hi do
        local fx = px(s)
        self:setColor(C.GRID, 0.8); love.graphics.line(fx, top, fx, y + h - 4)
        local d = tones[s % 12]
        if d then
            self:setColor(d == 1 and col or C.PANEL_HI); love.graphics.circle("fill", fx, y + h - 10, 3)
            centred(self, self.fontTiny, nn(s), fx, y + 3, d == 1 and C.TEXT or C.MUTED)
        end
    end
    -- waterfall: newest at the top
    local n = #trace
    for i = n, 2, -1 do
        local a, b = trace[i], trace[i - 1]
        if a and b then
            local ya = top + (n - i) / n * (y + h - 16 - top)
            local yb = top + (n - i + 1) / n * (y + h - 16 - top)
            local t = 1 + 5 * min(1, a.level * 1.6)
            self:setColor(a.art == "ACCENT" and C.AMBER or col, (0.25 + 0.75 * i / n))
            love.graphics.setLineWidth(t)
            love.graphics.line(px(a.semis), ya, px(b.semis), yb)
        end
    end
    love.graphics.setLineWidth(1)
    -- the string: flat, vibrating round the sounding note
    local last = trace[n]
    local pts = {}
    for sx = x + 6, x + w - 6, 2 do
        local wob = 0
        if last and voice then
            local d = math.abs(sx - px(last.semis))
            local env = max(0, 1 - d / 40)
            local w1 = sx * 0.4 * state.oscFreqRatio + state.oscPhase
            wob = (sin(w1) + 0.5 * sin(w1 * 2)) * 4 * env * state.oscAmp
        end
        pts[#pts + 1] = sx; pts[#pts + 1] = top + wob
    end
    self:setColor(C.TEXT, 0.9); love.graphics.line(pts)
    if last then self:drawStarGlint(px(last.semis), top, 6, C.TEXT, 1) end
end

-- ---------------------------------------------------------------------------
-- F. MOON + RIBBON: B's moon scope on the left, C's ribbon trace on the right
-- ---------------------------------------------------------------------------
local function drawMoonRibbon(self, def, state, col, voice, x, y, w, h)
    panel(self, x, y, w, h)
    local cx, cy, r = x + 34, y + h / 2, 18
    self:setColor(C.PANEL_HI); love.graphics.circle("fill", cx, cy, r)
    self:setColor(col, 0.25); love.graphics.circle("fill", cx + 5, cy - 3, r * 0.8)
    self:setColor(C.BG); love.graphics.circle("fill", cx + 9, cy - 6, r * 0.72)
    local pts = {}
    for i = 0, 96 do
        local t = i / 96 * pi * 2
        local w1 = t * 6 * state.oscFreqRatio + state.oscPhase
        local wave = (sin(w1) + 0.5 * sin(w1 * 2) + 0.25 * sin(w1 * 3)) * 0.6
        local rr = r + 7 + wave * 6 * state.oscAmp
        pts[#pts + 1] = cx + cos(t) * rr; pts[#pts + 1] = cy + sin(t) * rr
    end
    self:setColor(col, voice and 1 or 0.35)
    love.graphics.setLineWidth(1.6); love.graphics.line(pts); love.graphics.setLineWidth(1)
    local tx, tw = x + 66, w - 70
    local trace = def:getTrace(state)
    local lo, hi = window(trace)
    if not lo then return end
    chordGuides(self, def, state, col, tx - 4, y, tw + 4, h, lo, hi, x + w - 16)
    local n = #trace
    local function px(i) return tx + 14 + (i - 1) / (n - 1) * (tw - 34) end
    local function py(s) return y + h - 4 - (s - lo) / (hi - lo) * (h - 8) end
    for i = 2, n do
        local a, b = trace[i - 1], trace[i]
        if a and b then
            local ta, tb = 1 + 8 * min(1, a.level * 1.6), 1 + 8 * min(1, b.level * 1.6)
            local x1, x2, y1, y2 = px(i - 1), px(i), py(a.semis), py(b.semis)
            self:setColor(b.art == "ACCENT" and C.AMBER or col, b.released and 0.35 or 0.8)
            love.graphics.polygon("fill", x1, y1 - ta / 2, x2, y2 - tb / 2, x2, y2 + tb / 2, x1, y1 + ta / 2)
        end
    end
    local last = trace[n]
    if last then self:drawStarGlint(px(n), py(last.semis), 7, C.TEXT, 1) end
end

function Chrome:drawBassView(def, state, track, col)
    local voice = def:getDisplayVoice(state)
    header(self, def, state, col, voice)
    if variant == "astrolabe" then
        drawAstrolabe(self, def, state, col, voice, 212, 172, 216, 86)
    elseif variant == "neck" then
        drawNeck(self, def, state, col, voice, 212, 172, 216, 86)
    elseif variant == "moonribbon" then
        drawMoonRibbon(self, def, state, col, voice, 212, 172, 216, 86)
    end
end

end
