-- ============================================================================
-- src/ui/chrome/pad.lua — Pad stage view
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Input       = require("src.input")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Harmony     = require("src.harmony")
local Display     = require("src.ui.display")

local clamp      = Config.clamp
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin
local math_cos   = math.cos
local math_abs   = math.abs
local math_pi    = math.pi

return function(Chrome)

-- ============================================================================
-- PAD VIEW: the chord being held, one glowing line per sounding note
-- (height = pitch, strength = level, wobble = movement, glow = brightness),
-- and the two D-pad values
-- ============================================================================
function Chrome:drawPadClassic(def, state, track, col, t)
    local C = Config.COLORS
    local live = def:getLiveNote(state)
    local sounding = def:getSounding(state)

    -- Chord: the one being held, else the one a press would play
    local chord = live and live.chord or (Harmony:current())
    local name = Theory:chordName(chord)
    self:setColor(live and C.TEXT or col)
    love.graphics.setFont(self.fontHuge)
    love.graphics.print(name, math_floor(320 - self.fontHuge:getWidth(name) * 0.5), 106)

    love.graphics.setFont(self.fontSmall)
    self:setColor(C.MUTED)
    local oct = live and (live.ev.octave or 0) or ((Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0))
    local shape = live and def:getActionLabel(state, live.ev.action) or (#sounding > 0 and "PLAYING" or "READY")
    local sub = string.format("%s  -  OCT %s%d", shape, (oct > 0 and "+" or ""), oct)
    if live and def:isLatched(state) and not Input.down[live.ev.action] then
        sub = string.format("%s  -  TAP %s TO LET GO", shape, live.ev.action)
    elseif not live and state.latch then
        sub = sub .. "  -  TAP TO HOLD"
    end
    love.graphics.print(sub, math_floor(320 - self.fontSmall:getWidth(sub) * 0.5), 142)

    local patch = def:getPatch(state)
    self:drawCapsuleRow(320, 160, 16, {
        { patch and patch.label or "?", C.GRID, C.PANEL_HI, col },
        { state.latch and "LATCH" or "HOLD", C.GRID, C.PANEL_HI, state.latch and C.MUTED or C.DIM },
        { Harmony:followChip(state.follow),
          C.GRID, C.PANEL_HI, state.follow and C.MUTED or C.DIM },
    })

    -- Note field
    local fx, fy, fw, fh = 212, 182, 216, 74
    self:setColor(C.BG)
    love.graphics.rectangle("fill", fx, fy, fw, fh, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", fx, fy, fw, fh, 4, 4)

    -- Two octaves tall at least, centred on what is sounding (or would be)
    local idle = Theory:getPadVoicing(chord, "FULL", oct)
    local lo, hi
    for _, s in ipairs(#sounding > 0 and sounding or idle) do
        local semis = type(s) == "table" and s.semis or s
        lo = lo and math_min(lo, semis) or semis
        hi = hi and math_max(hi, semis) or semis
    end
    local mid, span = (lo + hi) * 0.5, math_max(24, hi - lo + 6)
    lo, hi = mid - span * 0.5, mid + span * 0.5
    local function py(semis)
        return fy + fh - 6 - clamp((semis - lo) / (hi - lo), 0.0, 1.0) * (fh - 12)
    end
    local function wave(semis, idx, amp, speed)
        local pts = {}
        local y = py(semis)
        for x = 0, fw - 12, 6 do
            local edge = math_sin(math_pi * x / (fw - 12))          -- pinned at both ends
            pts[#pts + 1] = fx + 6 + x
            pts[#pts + 1] = y + math_sin(x * 0.07 + t * speed + idx * 1.9) * amp * edge
        end
        return pts
    end

    if #sounding == 0 then
        -- Idle: the full chord a press would play, faintly
        for i, semis in ipairs(idle) do
            self:setColor(col, 0.22)
            love.graphics.line(wave(semis, i, 0.0, 0.0))
        end
    else
        for i, s in ipairs(sounding) do
            local pts = wave(s.semis, i, 0.4 + s.move * 2.2, 1.2 + s.move * 3.0)
            self:setColor(col, s.level * (0.10 + 0.30 * s.bright))
            love.graphics.setLineWidth(3 + s.bright * 5)
            love.graphics.line(pts)
            self:setColor(s.held and col or C.MUTED, 0.25 + 0.75 * s.level)
            love.graphics.setLineWidth(1.6)
            love.graphics.line(pts)
        end
        love.graphics.setLineWidth(1)
    end

    -- The D-pad's two values
    local function meter(x, label, value, on)
        love.graphics.setFont(self.fontTiny)
        self:setColor(on and col or C.MUTED)
        love.graphics.print(label, x, 263)
        local bx, bw = x + 44, 56
        self:setColor(C.PANEL_HI)
        love.graphics.rectangle("fill", bx, 265, bw, 6, 3, 3)
        self:setColor(on and C.TEXT or col)
        love.graphics.rectangle("fill", bx, 265, math_max(3, bw * value), 6, 3, 3)
        self:setColor(C.GRID)
        love.graphics.rectangle("line", bx, 265, bw, 6, 3, 3)
    end
    local active = (Modes.current or "NORMAL") ~= "FX"
    meter(214, "BRIGHT", state.bright, active and (Input.down.UP or Input.down.DOWN))
    meter(326, "MOVE", state.move, active and (Input.down.LEFT or Input.down.RIGHT))
end


-- ============================================================================
-- AURORA VIEW (prototype, 2026-12-09): one glowing band per sounding note,
-- named on the left. Height = pitch, glow and curtains = brightness, ripple =
-- movement; a band gliding to the next chord bends and names where it goes.
-- The LOOK row picks where the tone (brightness x movement) is shown:
--   CORNER   a small radar in the panel's top-right corner
--   SIDE     a tone square to the left of the bands
--   BACKDROP the whole panel is the tone field: a glow behind the bands,
--            and the two bars under the panel (the default: round 3 pick)
--   BANDS    no radar; two bars under the panel
--   CLASSIC  the view before the prototype
-- ============================================================================
local NOTE_NAMES = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" }

-- 0 semitones = C4 (the Pad's register)
local function noteName(semis)
    local n = math_floor(semis + 0.5)
    return NOTE_NAMES[(n % 12) + 1] .. tostring(4 + math_floor(n / 12))
end

-- Sounding voices merged by pitch (layered buttons double notes), low to high
local function mergeVoices(sounding)
    local by, out = {}, {}
    for _, s in ipairs(sounding) do
        local key = math_floor(s.target + 0.5)
        local m = by[key]
        if not m then
            m = { semis = s.semis, target = s.target, level = 0, bright = s.bright, move = s.move, held = false }
            by[key] = m
            out[#out + 1] = m
        end
        if s.level > m.level then
            m.level, m.semis, m.bright, m.move = s.level, s.semis, s.bright, s.move
        end
        m.held = m.held or s.held
    end
    table.sort(out, function(a, b) return a.target < b.target end)
    return out
end

local function toneActive()
    return (Modes.current or "NORMAL") ~= "FX"
        and (Input.down.UP or Input.down.DOWN or Input.down.LEFT or Input.down.RIGHT)
end

-- A small round radar: the dot is (movement, brightness)
function Chrome:padRadar(cx, cy, r, bright, move, col)
    local C = Config.COLORS
    local on = toneActive()
    self:setColor(C.BG)
    love.graphics.circle("fill", cx, cy, r + 2)
    self:setColor(on and col or C.GRID)
    love.graphics.circle("line", cx, cy, r)
    self:setColor(C.GRID)
    love.graphics.line(cx - r, cy, cx + r, cy)
    love.graphics.line(cx, cy - r, cx, cy + r)
    local dx, dy = cx + (move - 0.5) * 2 * r * 0.8, cy - (bright - 0.5) * 2 * r * 0.8
    self:setColor(col, 0.35)
    love.graphics.circle("fill", dx, dy, r * 0.32)
    self:setColor(on and C.TEXT or col)
    love.graphics.circle("fill", dx, dy, math_max(2.2, r * 0.17))
end

-- A tone square with named edges (SIDE look)
function Chrome:padToneSquare(x, y, s, bright, move, col)
    local C = Config.COLORS
    local on = toneActive()
    self:setColor(C.BG)
    love.graphics.rectangle("fill", x, y, s, s, 4, 4)
    self:setColor(on and col or C.GRID)
    love.graphics.rectangle("line", x, y, s, s, 4, 4)
    self:setColor(C.GRID, 0.6)
    love.graphics.line(x + s * 0.5, y + 12, x + s * 0.5, y + s - 12)
    love.graphics.line(x + 6, y + s * 0.5, x + s - 6, y + s * 0.5)
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.MUTED)
    local function c(txt, cy) love.graphics.print(txt, math_floor(x + s * 0.5 - self.fontTiny:getWidth(txt) * 0.5), cy) end
    c("BRIGHT", y + 2)
    c("DARK", y + s - 12)
    self:setColor(C.DIM)
    love.graphics.print("-", x + 3, math_floor(y + s * 0.5 - 12))
    love.graphics.print("+", x + s - 3 - self.fontTiny:getWidth("+"), math_floor(y + s * 0.5 - 12))
    local dx, dy = x + 7 + move * (s - 14), y + s - 7 - bright * (s - 14)
    self:setColor(col, 0.3)
    love.graphics.circle("fill", dx, dy, 7)
    self:setColor(on and C.TEXT or col)
    love.graphics.circle("fill", dx, dy, 3)
end

function Chrome:drawPadView(def, state, track, col, t)
    local look = state.look or "BACKDROP"
    if look == "CLASSIC" then return self:drawPadClassic(def, state, track, col, t) end
    local C = Config.COLORS
    local live = def:getLiveNote(state)
    local voices = mergeVoices(def:getSounding(state))

    -- Header: the chord, then what's happening
    local chord = live and live.chord or (Harmony:current())
    local name = Theory:chordName(chord)
    self:setColor(live and C.TEXT or col)
    love.graphics.setFont(self.fontHuge)
    love.graphics.print(name, math_floor(320 - self.fontHuge:getWidth(name) * 0.5), 100)
    local oct = live and (live.ev.octave or 0) or ((Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0))
    local patch = def:getPatch(state)
    local parts = { patch and patch.label or "?" }
    if live then
        parts[#parts + 1] = def:getActionLabel(state, live.ev.action)
        if def:isLatched(state) and not Input.down[live.ev.action] then
            parts[#parts + 1] = "TAP " .. live.ev.action .. " TO LET GO"
        end
    elseif #voices > 0 then
        parts[#parts + 1] = "PLAYING"
    else
        parts[#parts + 1] = state.latch and "TAP TO HOLD" or "HOLD TO PLAY"
    end
    if oct ~= 0 then parts[#parts + 1] = string.format("OCT %s%d", oct > 0 and "+" or "", oct) end
    if not state.follow then parts[#parts + 1] = "FOLLOW OFF" end
    local sub = table.concat(parts, "  -  ")
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.MUTED)
    love.graphics.print(sub, math_floor(320 - self.fontTiny:getWidth(sub) * 0.5), 136)

    -- Panel
    local px, py, pw, ph = 212, 154, 216, 118
    if look == "BANDS" or look == "BACKDROP" then ph = 100 end   -- room for the bars
    local bx = px                          -- where the bands' area starts
    if look == "SIDE" then
        self:padToneSquare(px, py + (ph - 64) * 0.5, 64, state.bright, state.move, col)
        bx = px + 70
    end
    local bw = px + pw - bx
    self:setColor(C.BG)
    love.graphics.rectangle("fill", bx, py, bw, ph, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", bx, py, bw, ph, 4, 4)

    -- BACKDROP: the panel itself is the tone field
    if look == "BACKDROP" then
        local dx = bx + 10 + state.move * (bw - 20)
        local dy = py + ph - 10 - state.bright * (ph - 20)
        local on = toneActive()
        -- the glow stays inside the panel
        local gx, gy = clamp(dx, bx + 26, bx + bw - 26), clamp(dy, py + 26, py + ph - 26)
        for i, r in ipairs({ 25, 17, 10 }) do
            self:setColor(col, (on and 0.08 or 0.05) * i)
            love.graphics.circle("fill", gx, gy, r)
        end
        self:setColor(on and col or C.GRID, on and 0.7 or 0.8)
        love.graphics.line(dx, py + 3, dx, py + ph - 3)
        love.graphics.line(bx + 3, dy, bx + bw - 3, dy)
        love.graphics.setFont(self.fontTiny)
        self:setColor(C.DIM)
        love.graphics.print("BRIGHT", bx + bw - 4 - self.fontTiny:getWidth("BRIGHT"), py + 3)
        love.graphics.print("DARK", bx + bw - 4 - self.fontTiny:getWidth("DARK"), py + ph - 13)
    end

    -- The notes: sounding ones, else the chord a press would play (faint)
    local idle = #voices == 0
    if idle then
        for _, semis in ipairs(Theory:getPadVoicing(chord, "FULL", oct)) do
            voices[#voices + 1] = { semis = semis, target = semis, level = 0.0, bright = state.bright,
                                    move = state.move, held = false }
        end
    end
    local lo, hi
    for _, v in ipairs(voices) do
        lo = math_min(lo or v.target, v.target, v.semis)
        hi = math_max(hi or v.target, v.target, v.semis)
    end
    local mid, span = (lo + hi) * 0.5, math_max(24, hi - lo + 8)
    lo, hi = mid - span * 0.5, mid + span * 0.5
    local labelW = 32
    local x0, x1 = bx + labelW + 4, bx + bw - 8
    local top, bot = py + 18, py + ph - 10
    local function yOf(semis) return bot - clamp((semis - lo) / (hi - lo), 0.0, 1.0) * (bot - top) end

    love.graphics.setFont(self.fontTiny)
    local labels = {}
    for i, v in ipairs(voices) do
        local lvl = idle and 0.0 or v.level
        local bright, move = v.bright or state.bright, v.move or state.move
        local gliding = math_abs(v.target - v.semis) > 0.15
        local pts = {}
        local n = 36
        for k = 0, n do
            local fx = k / n
            local s = v.semis
            if gliding then s = v.semis + (v.target - v.semis) * clamp((fx - 0.55) / 0.3, 0.0, 1.0) end
            local edge = math_sin(math_pi * fx)
            local amp = idle and 0 or (0.8 + move * 4.0) * edge * (0.4 + 0.6 * lvl)
            pts[#pts + 1] = x0 + fx * (x1 - x0)
            pts[#pts + 1] = yOf(s) + math_sin(fx * 9 + t * (0.8 + move * 2.2) + i * 1.9) * amp
        end
        if not idle then
            -- curtains: streaks rising off the crest, taller and brighter with brightness
            local streak = 4 + 16 * bright
            for k = 1, #pts - 2, 6 do
                local sx, sy = pts[k], pts[k + 1]
                local tall = streak * (0.55 + 0.45 * math_sin(k * 1.3 + i * 2.1 + t * 0.7))
                self:setColor(col, 0.10 * lvl * (0.3 + bright))
                love.graphics.setLineWidth(2)
                love.graphics.line(sx, sy - 2, sx, sy - tall)
            end
            -- glow
            for _, g in ipairs({ { 4 + 8 * bright, 0.05 }, { 3 + 4 * bright, 0.10 } }) do
                self:setColor(col, g[2] * (0.4 + bright) * lvl)
                love.graphics.setLineWidth(g[1])
                love.graphics.line(pts)
            end
        end
        self:setColor(v.held and col or C.MUTED, idle and 0.25 or (0.35 + 0.65 * lvl))
        love.graphics.setLineWidth(idle and 1 or 1.6)
        love.graphics.line(pts)
        love.graphics.setLineWidth(1)
        labels[#labels + 1] = { name = noteName(v.target), y = yOf(v.target), held = v.held, lvl = lvl,
                                up = gliding and (v.target > v.semis) or nil, gliding = gliding and not idle }
    end

    -- note names on the left, at the note each band is (or is gliding to);
    -- held notes first, and none closer than a line to another
    table.sort(labels, function(a, b)
        if a.held ~= b.held then return a.held end
        return a.lvl > b.lvl
    end)
    local placed = {}
    local function free(y)
        if y < py + 6 or y > py + ph - 6 then return false end
        for _, p in ipairs(placed) do
            if math_abs(p - y) < 9 then return false end
        end
        return true
    end
    for _, lb in ipairs(labels) do
        -- at its band, else nudged up or down a little (no more than 8 px)
        local y
        for _, d in ipairs({ 0, -4, 4, -8, 8 }) do
            if free(lb.y + d) then y = lb.y + d break end
        end
        if y then
            lb.y = y
            placed[#placed + 1] = y
            self:setColor(idle and C.DIM or (lb.held and C.TEXT or C.MUTED))
            love.graphics.print(lb.name, bx + 5, math_floor(lb.y - 6))
            if lb.gliding then
                -- a chevron: this note is on its way here
                local cx, cy = bx + 7 + self.fontTiny:getWidth(lb.name) + 4, math_floor(lb.y)
                self:setColor(col)
                if lb.up then
                    love.graphics.polygon("fill", cx - 3, cy + 2, cx + 3, cy + 2, cx, cy - 3)
                else
                    love.graphics.polygon("fill", cx - 3, cy - 2, cx + 3, cy - 2, cx, cy + 3)
                end
            end
        end
    end

    -- sparkles over the top band: more with brightness
    if not idle then
        local count = math_floor(2 + state.bright * 9)
        for k = 1, count do
            local sx = x0 + 6 + ((k * 61) % math_max(1, math_floor(x1 - x0 - 12)))
            local sy = py + 5 + ((k * 23) % 26)
            local tw = 0.5 + 0.5 * math_sin(t * 2.0 + k * 1.7)
            self:drawDiamond(sx, sy, 0.9 + tw * 1.2, C.TEXT)
        end
    end

    if look == "CORNER" then
        self:padRadar(bx + bw - 17, py + 17, 13, state.bright, state.move, col)
    elseif look == "BANDS" or look == "BACKDROP" then
        local function meter(x, label, value, on)
            love.graphics.setFont(self.fontTiny)
            self:setColor(on and col or C.MUTED)
            love.graphics.print(label, x, py + ph + 6)
            local mx, mw = x + 44, 56
            self:setColor(C.PANEL_HI)
            love.graphics.rectangle("fill", mx, py + ph + 8, mw, 6, 3, 3)
            self:setColor(on and C.TEXT or col)
            love.graphics.rectangle("fill", mx, py + ph + 8, math_max(3, mw * value), 6, 3, 3)
        end
        local active = (Modes.current or "NORMAL") ~= "FX"
        meter(214, "BRIGHT", state.bright, active and (Input.down.UP or Input.down.DOWN))
        meter(326, "MOVE", state.move, active and (Input.down.LEFT or Input.down.RIGHT))
    end
end

end
