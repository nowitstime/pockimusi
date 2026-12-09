-- tools/bassmock2.lua — Bass stage mock-ups, round 2 (not game code).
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

function Chrome:drawBassView(def, state, track, col)
    local voice = def:getDisplayVoice(state)
    header(self, def, state, col, voice)
    if variant == "string" then
        drawString(self, def, state, col, 212, 172, 216, 86)
    elseif variant == "moon" then
        drawMoon(self, def, state, col, voice, 212, 172, 216, 86)
    elseif variant == "ribbon" then
        drawRibbon(self, def, state, col, voice, 212, 172, 216, 86)
    end
end

end
