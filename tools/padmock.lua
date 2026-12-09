-- tools/padmock.lua — Pad stage mock-ups (not game code).
-- Loaded by tools/screenshot.py scenes "padmock-*": replaces Chrome:drawPadView
-- with one of four centre-display concepts, drawn from fixed example state.
local Config = require("src.config")
local clamp = Config.clamp
local floor, sin, pi, min, max = math.floor, math.sin, math.pi, math.min, math.max

return function(Chrome, variant)

local C = Config.COLORS

-- shared: chord name and the line under it
local function header(self, col, name, sub, y)
    love.graphics.setFont(self.fontHuge)
    self:setColor(C.TEXT)
    love.graphics.print(name, floor(320 - self.fontHuge:getWidth(name) * 0.5), y or 100)
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.MUTED)
    love.graphics.print(sub, floor(320 - self.fontTiny:getWidth(sub) * 0.5), (y or 100) + 36)
end

local function centred(self, txt, cx, y, colr, a)
    self:setColor(colr, a)
    love.graphics.print(txt, floor(cx - self.fontTiny:getWidth(txt) * 0.5), y)
end

-- the face-button diamond with one position lit: which button a layer is on
local POS = { X = { 0, -1 }, B = { 0, 1 }, Y = { -1, 0 }, A = { 1, 0 } }
local function buttonGlyph(self, x, y, btn, col, on)
    for b, p in pairs(POS) do
        local px, py = x + p[1] * 4, y + p[2] * 4
        if b == btn then
            self:setColor(on and col or C.MUTED)
            love.graphics.circle("fill", px, py, 2.2)
        else
            self:setColor(C.DIM, 0.8)
            love.graphics.circle("line", px, py, 1.4)
        end
    end
end

local function panel(self, x, y, w, h)
    self:setColor(C.BG)
    love.graphics.rectangle("fill", x, y, w, h, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", x, y, w, h, 4, 4)
end

-- ---------------------------------------------------------------------------
-- A: tone field (left) + layer stack (right)
-- ---------------------------------------------------------------------------
local function toneField(self, col, x, y, s, bright, move, t)
    panel(self, x, y, s, s)
    self:setColor(C.GRID, 0.5)
    love.graphics.line(x + s * 0.5, y + 16, x + s * 0.5, y + s - 16)
    love.graphics.line(x + 30, y + s * 0.5, x + s - 30, y + s * 0.5)
    for i = 1, 3 do
        for j = 1, 3 do
            self:setColor(C.GRID); love.graphics.circle("fill", x + s * i / 4, y + s * j / 4, 0.9)
        end
    end
    love.graphics.setFont(self.fontTiny)
    centred(self, "BRIGHT", x + s * 0.5, y + 3, C.MUTED)
    centred(self, "DARK", x + s * 0.5, y + s - 13, C.MUTED)
    self:setColor(C.MUTED)
    love.graphics.print("STILL", x + 3, y + s * 0.5 - 6)
    love.graphics.print("ALIVE", x + s - 3 - self.fontTiny:getWidth("ALIVE"), y + s * 0.5 - 6)
    -- recorded sweep: a fading trail
    local pts = {}
    for i = 0, 10 do
        local k = i / 10
        local bx = clamp(move - 0.35 * (1 - k), 0, 1)
        local by = clamp(bright - 0.45 * (1 - k) + 0.08 * sin(k * pi), 0, 1)
        pts[#pts + 1] = x + 8 + bx * (s - 16)
        pts[#pts + 1] = y + s - 8 - by * (s - 16)
    end
    self:setColor(col, 0.35)
    love.graphics.setLineWidth(2)
    love.graphics.line(pts)
    love.graphics.setLineWidth(1)
    local dx, dy = x + 8 + move * (s - 16), y + s - 8 - bright * (s - 16)
    self:setColor(col, 0.25); love.graphics.circle("fill", dx, dy, 9)
    self:setColor(col, 0.5);  love.graphics.circle("fill", dx, dy, 6)
    self:setColor(C.TEXT);    love.graphics.circle("fill", dx, dy, 3)
end

local function layerStack(self, col, x, y, w, h, layers, t, pulse)
    local n = #layers
    local gap = 5
    local bh = (h - gap * (n - 1)) / n
    love.graphics.setFont(self.fontTiny)
    for i, L in ipairs(layers) do
        local by = y + (i - 1) * (bh + gap)
        panel(self, x, by, w, bh)
        buttonGlyph(self, x + 10, by + bh * 0.5, L.btn, col, L.on)
        self:setColor(L.on and C.TEXT or C.MUTED)
        love.graphics.print(L.label, x + 20, by + bh * 0.5 - 6)
        -- level: a band that breathes, cut into steps when PULSE is on
        local lx, lw = x + 64, w - 70
        if L.on then
            local steps = pulse and 8 or 1
            if L.rising then lw = lw * L.level / 0.85 end
            local sw = lw / steps
            for k = 0, steps - 1 do
                local gate = pulse and ((k % 2 == 0) and 1.0 or 0.35) or 1.0
                local lvl = (L.rising and 0.85 or L.level) * gate
                local hh = max(2, (bh - 8) * lvl)
                self:setColor(col, 0.25 + 0.55 * lvl)
                love.graphics.rectangle("fill", lx + k * sw + (pulse and 1 or 0), by + bh * 0.5 - hh * 0.5,
                                        sw - (pulse and 2 or 0), hh, 2, 2)
            end
        else
            self:setColor(C.DIM)
            love.graphics.print("OFF", lx + lw - self.fontTiny:getWidth("OFF"), by + bh * 0.5 - 6)
        end
    end
end

local function drawLayers(self, def, state, track, col, t, pulse)
    header(self, col, "Am", pulse and "LOW + CHORD LATCHED  -  PULSE 1/8" or "LOW + CHORD LATCHED  -  SWELL RISING", 98)
    toneField(self, col, 216, 156, 98, 0.62, 0.55, t)
    layerStack(self, col, 322, 156, 104, 98, {
        { btn = "Y", label = "AIR",   on = false, level = 0.0 },
        { btn = "X", label = "SWELL", on = not pulse, level = 0.4, rising = true },
        { btn = "B", label = "CHORD", on = true,  level = 0.85 },
        { btn = "A", label = "LOW",   on = true,  level = 0.7 },
    }, t, pulse)
end

-- ---------------------------------------------------------------------------
-- B: chord ribbon: the loop's chords with the voices running through them
-- ---------------------------------------------------------------------------
local function drawRibbon(self, def, state, track, col, t)
    header(self, col, "Am", "NEXT  F   -   E STEPS UP TO F", 98)
    local x, y, w, h = 214, 156, 214, 100
    panel(self, x, y, w, h)
    local chords = { "C", "Am", "F", "G" }
    local voices = {                  -- semitones from C, voice-led
        { 0, 0, 0, -1 }, { 4, 4, 5, 2 }, { 7, 9, 9, 7 }, { 12, 12, 12, 11 },
    }
    local cw = w / 4
    local play = 0.38
    local function py(s) return y + h - 10 - (s + 2) / 16 * (h - 26) end
    love.graphics.setFont(self.fontTiny)
    for i, name in ipairs(chords) do
        local cx = x + (i - 1) * cw
        local now = (i == 2)
        if now then
            self:setColor(col, 0.16)
            love.graphics.rectangle("fill", cx + 1, y + 1, cw - 2, h - 2, 3, 3)
        end
        if i > 1 then
            self:setColor(C.GRID)
            love.graphics.line(cx, y + 4, cx, y + h - 4)
        end
        centred(self, name, cx + cw * 0.5, y + 4, now and C.TEXT or C.MUTED)
    end
    -- voices: flat inside a chord, a short slope at each change
    for v = 1, 4 do
        local pts = {}
        for i = 1, 4 do
            local cx = x + (i - 1) * cw
            local s = voices[v][i]
            if i > 1 then
                pts[#pts + 1] = cx + 5; pts[#pts + 1] = py(s)
            else
                pts[#pts + 1] = cx + 4; pts[#pts + 1] = py(s)
            end
            pts[#pts + 1] = cx + cw - 5; pts[#pts + 1] = py(s)
        end
        self:setColor(col, 0.25)
        love.graphics.setLineWidth(5)
        love.graphics.line(pts)
        self:setColor(col)
        love.graphics.setLineWidth(1.6)
        love.graphics.line(pts)
        love.graphics.setLineWidth(1)
        -- a dot where a voice moves
        for i = 2, 4 do
            if voices[v][i] ~= voices[v][i - 1] then
                self:setColor(C.TEXT)
                love.graphics.circle("fill", x + (i - 1) * cw + 5, py(voices[v][i]), 2.2)
            end
        end
    end
    -- playhead
    local px = x + w * play
    self:setColor(C.TEXT, 0.9)
    love.graphics.line(px, y + 16, px, y + h - 3)
    centred(self, "LATCHED  -  FOLLOWING C", 320, y + h + 6, C.MUTED)
end

-- ---------------------------------------------------------------------------
-- C: aurora: the chord as light
-- ---------------------------------------------------------------------------
local function drawAurora(self, def, state, track, col, t)
    love.graphics.setFont(self.fontSmall)
    self:setColor(C.TEXT)
    local name = "Am"
    love.graphics.print(name, floor(320 - self.fontSmall:getWidth(name) * 0.5), 98)
    local x, y, w, h = 214, 120, 214, 150
    local bands = { 0.80, 0.62, 0.46, 0.30 }   -- note heights (fraction up the area)
    for i, hgt in ipairs(bands) do
        local pts = {}
        local base = y + h
        pts[#pts + 1] = x; pts[#pts + 1] = base
        for k = 0, 36 do
            local fx = k / 36
            local edge = sin(pi * fx)
            local yy = y + h * (1 - hgt) + sin(fx * 9 + i * 1.7 + t * 0.8) * 7 * edge
                       - edge * 10
            pts[#pts + 1] = x + fx * w; pts[#pts + 1] = yy
        end
        pts[#pts + 1] = x + w; pts[#pts + 1] = base
        self:setColor(col, 0.10 + 0.05 * i)
        love.graphics.polygon("fill", pts)
        -- the crest
        local crest = {}
        for k = 3, #pts - 2 do crest[#crest + 1] = pts[k] end
        self:setColor(col, 0.85 - i * 0.12)
        love.graphics.setLineWidth(1.6)
        love.graphics.line(crest)
    end
    love.graphics.setLineWidth(1)
    -- sparkles rise with brightness
    for k = 1, 9 do
        local sx = x + 12 + (k * 53) % (w - 24)
        local sy = y + 10 + (k * 37) % 60
        self:drawDiamond(sx, sy, 1.6 + (k % 3) * 0.6, C.TEXT)
    end
    -- pulse ticks along the floor
    for k = 0, 7 do
        self:setColor(col, (k % 2 == 0) and 0.9 or 0.3)
        love.graphics.rectangle("fill", x + 8 + k * (w - 16) / 8, y + h + 6, (w - 16) / 8 - 4, 3, 1, 1)
    end
    love.graphics.setFont(self.fontTiny)
    centred(self, "BRIGHT 62   -   ALIVE 55", 320, y + h + 14, C.MUTED)
end

-- ---------------------------------------------------------------------------
-- D: keyboard: the notes playing, and where each goes next
-- ---------------------------------------------------------------------------
local function drawKeyboard(self, def, state, track, col, t)
    header(self, col, "Am", "A  C  E  A   -   NEXT  F", 98)
    local x, y, w, h = 216, 170, 210, 64
    local whites = 14
    local ww = w / whites
    local now  = { [-3] = true, [0] = true, [4] = true, [9] = true }     -- A3 C4 E4 A4
    local nxt  = { [5] = true }                                         -- E -> F
    local WHITE = { 0, 2, 4, 5, 7, 9, 11 }
    local function whiteX(semis)  -- semis from C4, -12..+11 range starting at C3
        local o = floor((semis + 12) / 12)
        local pcv = (semis + 12) % 12
        for i, v in ipairs(WHITE) do if v == pcv then return x + (o * 7 + i - 1) * ww end end
    end
    for o = 0, 1 do
        for i, v in ipairs(WHITE) do
            local s = (o - 1) * 12 + v
            local kx = x + (o * 7 + i - 1) * ww
            if now[s] then self:setColor(col) elseif nxt[s] then self:setColor(col, 0.3) else self:setColor(C.PANEL_HI) end
            love.graphics.rectangle("fill", kx + 1, y, ww - 2, h, 2, 2)
            self:setColor(C.GRID)
            love.graphics.rectangle("line", kx + 1, y, ww - 2, h, 2, 2)
        end
        for _, v in ipairs({ 1, 3, 6, 8, 10 }) do
            local s = (o - 1) * 12 + v
            local left = whiteX(s - 1)
            self:setColor(now[s] and col or C.BG)
            love.graphics.rectangle("fill", left + ww * 0.62, y, ww * 0.76, h * 0.6, 2, 2)
        end
    end
    -- the voice that moves: an arrow from E to F
    local ex, fx = whiteX(4) + ww * 0.5, whiteX(5) + ww * 0.5
    self:setColor(C.TEXT)
    love.graphics.line(ex, y + h + 8, fx, y + h + 8)
    love.graphics.polygon("fill", fx, y + h + 8, fx - 4, y + h + 5, fx - 4, y + h + 11)
    love.graphics.setFont(self.fontTiny)
    centred(self, "ONE VOICE MOVES, THREE HOLD", 320, y + h + 16, C.MUTED)
end


-- ---------------------------------------------------------------------------
-- E: aurora in the house style: framed panel, one band per voice with its
-- note name, a small tone dot top right. `idle` = the chord a tap would play.
-- ---------------------------------------------------------------------------
local function drawAurora2(self, def, state, track, col, t, idle)
    header(self, col, "Am", idle and "WARM  -  TAP TO HOLD" or "WARM  -  CHORD + LOW LATCHED  -  E GLIDES TO F", 98)
    local x, y, w, h = 214, 154, 214, 116
    panel(self, x, y, w, h)
    local voices = {
        { "A4", 0.86, 0.8 }, { "E4", 0.62, 0.9, glide = 0.70, to = "F4" }, { "C4", 0.42, 0.8 },
        { "A3", 0.22, 0.75 }, { "A2", 0.05, 0.6, low = true },
    }
    local bright, move = 0.62, 0.55
    love.graphics.setFont(self.fontTiny)
    for i = #voices, 1, -1 do
        local v = voices[i]
        local pts = {}
        local lvl = idle and 0.2 or v[3]
        for k = 0, 40 do
            local fx = k / 40
            local hgt = v[2]
            if v.glide and not idle then hgt = hgt + (v.glide - hgt) * clamp((fx - 0.62) / 0.2, 0, 1) end
            local amp = idle and 0 or (1.5 + move * 4) * sin(pi * fx)
            local yy = y + h - 8 - hgt * (h - 22) + sin(fx * 10 + i * 1.9 + t * 1.3) * amp
            pts[#pts + 1] = x + 30 + fx * (w - 38); pts[#pts + 1] = yy
        end
        if not idle then
            -- curtains: soft streaks rising off the crest, taller with brightness
            for k = 1, #pts - 2, 4 do
                local px, py = pts[k], pts[k + 1]
                local tall = (6 + 14 * bright) * (0.6 + 0.4 * sin(k * 1.7 + i))
                for j = 1, 3 do
                    self:setColor(col, 0.05 * lvl * (4 - j))
                    love.graphics.setLineWidth(2)
                    love.graphics.line(px, py - 2, px, py - tall * j / 3)
                end
            end
            -- glow: wide faint strokes under a bright core
            for _, g in ipairs({ { 11, 0.06 }, { 7, 0.10 }, { 4, 0.18 } }) do
                self:setColor(col, g[2] * (0.5 + bright) * lvl)
                love.graphics.setLineWidth(g[1])
                love.graphics.line(pts)
            end
        end
        self:setColor(col, idle and 0.28 or (0.45 + 0.55 * lvl))
        love.graphics.setLineWidth(idle and 1 or 1.6)
        love.graphics.line(pts)
        love.graphics.setLineWidth(1)
        self:setColor(idle and C.DIM or (v.low and C.MUTED or C.TEXT))
        love.graphics.print(v[1], x + 6, pts[2] - 6)
        if v.glide and not idle then
            self:setColor(C.TEXT)
            love.graphics.print("> " .. v.to, x + w - 8 - self.fontTiny:getWidth("> " .. v.to), pts[#pts] - 15)
        end
    end
    if not idle then
        for k = 1, floor(3 + bright * 8) do
            self:drawDiamond(x + 40 + (k * 61) % (w - 70), y + 8 + (k * 23) % 34, 1.2 + (k % 3) * 0.5, C.TEXT)
        end
    end
    -- the tone dot: a small radar, top right
    local rx, ry, rr = x + w - 15, y + 15, 10
    self:setColor(C.BG); love.graphics.circle("fill", rx, ry, rr + 2)
    self:setColor(C.GRID); love.graphics.circle("line", rx, ry, rr)
    love.graphics.line(rx - rr, ry, rx + rr, ry); love.graphics.line(rx, ry - rr, rx, ry + rr)
    self:setColor(col); love.graphics.circle("fill", rx + (move - 0.5) * 2 * rr * 0.8, ry - (bright - 0.5) * 2 * rr * 0.8, 2.6)
end

local DRAW = { layers = drawLayers, pulse = function(s, d, st, tr, c, t) drawLayers(s, d, st, tr, c, t, true) end,
               ribbon = drawRibbon, aurora = drawAurora, aurora2 = drawAurora2,
               aurora2idle = function(s, d, st, tr, c, t) drawAurora2(s, d, st, tr, c, t, true) end, keyboard = drawKeyboard }

function Chrome:drawPadView(def, state, track, col, t)
    DRAW[variant](self, def, state, track, col, t or 0)
end

end
