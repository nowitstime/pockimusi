-- tools/leadmock.lua — Lead / Arp centre-display mock-ups (not game code).
-- Loaded by tools/leadmock_shots.py: replaces Chrome:drawLeadView with one
-- concept, drawn from the real arp preview data (def:arpPreviewSteps).
local Config = require("src.config")
local Theory = require("src.theory")
local floor, min, max, pi, cos, sin = math.floor, math.min, math.max, math.pi, math.cos, math.sin

return function(Chrome, variant)

local C = Config.COLORS

local function panel(self, x, y, w, h)
    self:setColor(C.BG)
    love.graphics.rectangle("fill", x, y, w, h, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", x, y, w, h, 4, 4)
end

local function text(self, font, s, x, y, colr, a, align)
    love.graphics.setFont(font)
    self:setColor(colr, a)
    local w = font:getWidth(s)
    if align == "c" then x = x - w * 0.5 elseif align == "r" then x = x - w end
    love.graphics.print(s, floor(x), floor(y))
end

-- the face-button diamond with one position lit
local POS = { X = { 0, -1 }, B = { 0, 1 }, Y = { -1, 0 }, A = { 1, 0 } }
local function glyph(self, x, y, btn, col, on)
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

-- normalised heights for a preview
local function shape(def, state, steps)
    local d = #(def:getPattern(state).degrees)
    local lo, hi, v = nil, nil, {}
    for i, s in ipairs(steps) do
        if not s.rest then
            v[i] = s.rung + (s.oct or 0) * d
            lo = lo and min(lo, v[i]) or v[i]; hi = hi and max(hi, v[i]) or v[i]
        end
    end
    lo, hi = lo or 0, hi or 0
    local norm = {}
    for i in pairs(v) do norm[i] = (hi > lo) and (v[i] - lo) / (hi - lo) or 0.5 end
    return norm
end

-- one step strip: dots by pitch, rests as rings, accents big, ghosts small
local function strip(self, def, state, col, steps, x, y, w, h, lit, playPos, cells)
    local norm = shape(def, state, steps)
    local n = cells or #steps
    for i = 1, n do
        local s = steps[((i - 1) % #steps) + 1]
        local i0 = ((i - 1) % #steps) + 1
        local px = x + (i - 0.5) / n * w
        local py = y + h - 3 - (norm[i0] or 0) * (h - 6)
        local here = lit and playPos == i - 1
        if s.rest then
            self:setColor(col, lit and 0.45 or 0.2)
            love.graphics.circle("line", px, y + h - 3, 1.6)
        elseif here then
            self:drawStarGlint(px, py, 6.5, C.TEXT, 1.0)
        elseif s.ghost then
            self:setColor(col, lit and 0.55 or 0.25); love.graphics.circle("fill", px, py, 1.2)
        else
            self:setColor(col, lit and (s.accent and 1.0 or 0.8) or (s.accent and 0.5 or 0.32))
            love.graphics.circle("fill", px, py, s.accent and 2.8 or 2.0)
        end
    end
end

local function noteHeader(self, def, state, col, y)
    local semis = Theory:getScaleDegreeSemis(state.activeDegree or 1)
    local name = Theory.NOTE_NAMES[(semis % 12) + 1]
    text(self, self.fontHuge, name, 320, y, C.TEXT, 1, "c")
end

local FACE = { "X", "Y", "A" }   -- the diamond's order, top to bottom (as Drums)

-- ---------------------------------------------------------------------------
-- A: LANES — all three arp buttons at once, like the Drums' four lanes
-- ---------------------------------------------------------------------------
local function lanes(self, def, state, track, col)
    noteHeader(self, def, state, col, 96)
    local sub = string.format("%s  -  %s  -  %s%s", state.style, state.pattern, state.rate, state.arpDouble and " x2" or "")
    text(self, self.fontTiny, sub, 320, 134, C.MUTED, 1, "c")
    local ox, oy, ow = 206, 152, 228
    panel(self, ox, oy, ow, 128)
    for i, btn in ipairs(FACE) do
        local y = oy + 6 + (i - 1) * 30
        local on = state.arpBtn == btn
        local bd = def:getButtonDef(state, btn)
        if on then
            self:setColor(col, 0.14); love.graphics.rectangle("fill", ox + 3, y - 2, ow - 6, 28, 3, 3)
        end
        glyph(self, ox + 12, y + 12, btn, col, on)
        text(self, self.fontTiny, bd.face, ox + 22, y + 6, on and col or C.MUTED, 1)
        strip(self, def, state, col, def:arpPreviewSteps(state, btn, state.activeDegree or 1),
            ox + 74, y, ow - 82, 24, on, state.arpPos, 16)
    end
    -- B: the held-note lane
    local y = oy + 96
    glyph(self, ox + 12, y + 12, "B", col, false)
    text(self, self.fontTiny, "NOTE", ox + 22, y + 6, C.MUTED, 1)
    self:setColor(col, 0.35)
    love.graphics.rectangle("fill", ox + 74, y + 11, 60, 3, 1, 1)
    love.graphics.rectangle("fill", ox + 150, y + 6, 40, 3, 1, 1)
    love.graphics.line(ox + 134, y + 12, ox + 150, y + 7)
    text(self, self.fontTiny, "GLIDE", ox + ow - 8, y + 6, C.DIM, 1, "r")
end

-- ---------------------------------------------------------------------------
-- B: RING — one bar as a clock face; the held pattern runs round it
-- ---------------------------------------------------------------------------
local function ring(self, def, state, track, col)
    local cx, cy, r = 320, 196, 74
    local btn = state.arpBtn or "A"
    local steps = def:arpPreviewSteps(state, btn, state.activeDegree or 1)
    local norm = shape(def, state, steps)
    self:setColor(C.GRID, 0.8); love.graphics.circle("line", cx, cy, r)
    self:setColor(C.GRID, 0.4); love.graphics.circle("line", cx, cy, r - 22)
    for i = 0, 15 do
        local a = -pi / 2 + i / 16 * 2 * pi
        local s = steps[(i % #steps) + 1]
        local i0 = (i % #steps) + 1
        local rr = r - 22 + (norm[i0] or 0) * 22
        local px, py = cx + cos(a) * rr, cy + sin(a) * rr
        if i % 4 == 0 then
            self:setColor(C.DIM); love.graphics.line(cx + cos(a) * (r + 3), cy + sin(a) * (r + 3), cx + cos(a) * (r + 8), cy + sin(a) * (r + 8))
        end
        if s.rest then
            self:setColor(col, 0.3); love.graphics.circle("line", cx + cos(a) * (r - 22), cy + sin(a) * (r - 22), 1.6)
        elseif state.arpPos == i then
            self:drawStarGlint(px, py, 7, C.TEXT, 1)
        else
            self:setColor(col, s.ghost and 0.35 or (s.accent and 1.0 or 0.75))
            love.graphics.circle("fill", px, py, s.ghost and 1.3 or (s.accent and 3.2 or 2.2))
        end
    end
    local semis = Theory:getScaleDegreeSemis(state.activeDegree or 1)
    text(self, self.fontHuge, Theory.NOTE_NAMES[(semis % 12) + 1], cx, cy - 26, C.TEXT, 1, "c")
    local bd = def:getButtonDef(state, btn)
    text(self, self.fontTiny, btn .. "  " .. bd.face, cx, cy + 10, col, 1, "c")
    text(self, self.fontTiny, state.style .. " - " .. state.rate, cx, cy + 22, C.MUTED, 1, "c")
end

-- ---------------------------------------------------------------------------
-- C: ROLL — the ARP NOTES pool as rungs, the pattern placed in time, and a
-- style strip that shows where a live flip would land
-- ---------------------------------------------------------------------------
local function roll(self, def, state, track, col)
    -- style strip
    local styles = def.STYLES
    local x = 320 - (#styles - 1) * 19
    for i, s in ipairs(styles) do
        local on = s == state.style
        local lbl = s:sub(1, 3)
        if on then
            self:setColor(col); love.graphics.rectangle("fill", x - 17, 98, 34, 15, 7, 7)
        else
            self:setColor(C.GRID); love.graphics.rectangle("line", x - 17, 98, 34, 15, 7, 7)
        end
        text(self, self.fontTiny, lbl, x, 100, on and C.BG or C.MUTED, 1, "c")
        x = x + 38
    end
    local semis = Theory:getScaleDegreeSemis(state.activeDegree or 1)
    text(self, self.fontSmall, Theory.NOTE_NAMES[(semis % 12) + 1] .. "  -  " .. state.pattern .. "  -  " .. state.rate,
        320, 120, C.TEXT, 1, "c")

    local ox, oy, ow, oh = 206, 140, 228, 140
    panel(self, ox, oy, ow, oh)
    local btn = state.arpBtn or "A"
    local steps = def:arpPreviewSteps(state, btn, state.activeDegree or 1)
    local pat = def:getPattern(state)
    local d = #pat.degrees
    local start = def:startRung(state, state.activeDegree or 1)
    local rungs = d * pat.octaves
    for _, s in ipairs(steps) do
        if not s.rest then rungs = max(rungs, s.rung - start + (s.oct or 0) * d + 1) end
    end
    local rowH = (oh - 16) / rungs
    for k = 0, rungs - 1 do
        local yy = oy + oh - 8 - (k + 0.5) * rowH
        local deg = pat.degrees[(k % d) + 1]
        local root = deg == 1
        self:setColor(root and col or C.GRID, root and 0.35 or 0.45)
        love.graphics.line(ox + 22, yy, ox + ow - 6, yy)
        text(self, self.fontTiny, tostring(deg), ox + 12, yy - 6, root and col or C.DIM, 1, "c")
    end
    local n = 16
    for i = 1, n do
        local s = steps[((i - 1) % #steps) + 1]
        local px = ox + 22 + (i - 0.5) / n * (ow - 28)
        if i % 4 == 1 then self:setColor(C.GRID, 0.6); love.graphics.line(px - 6, oy + 4, px - 6, oy + oh - 4) end
        if not s.rest then
            local k = s.rung - start + (s.oct or 0) * d
            local yy = oy + oh - 8 - (k + 0.5) * rowH
            local lit = state.arpPos == i - 1
            self:setColor(col, s.ghost and 0.35 or (s.accent and 1 or 0.7))
            love.graphics.rectangle("fill", px - 5, yy - 2.5, s.ghost and 5 or 10, 5, 2, 2)
            if lit then self:drawStarGlint(px, yy, 6.5, C.TEXT, 1) end
        end
    end
    local bd = def:getButtonDef(state, btn)
    text(self, self.fontTiny, btn .. " " .. bd.face, ox + ow - 6, oy + 3, col, 1, "r")
end

local V = { lanes = lanes, ring = ring, roll = roll }
Chrome.drawLeadView = function(self, def, state, track, col)
    V[variant](self, def, state, track, col)
end

end
