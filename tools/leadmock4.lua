-- tools/leadmock4.lua — Lead / Arp bottom display: "left edge" variations (not game code).
-- Stars fly in from the right and play as they reach the left edge.
local Config = require("src.config")
local Theory = require("src.theory")
local floor, min, max, abs, pi, cos, sin = math.floor, math.min, math.max, math.abs, math.pi, math.cos, math.sin

return function(Chrome, variant, nowStep)

local C = Config.COLORS
local TX, TW = 206, 228
local TH = 52
local orig = Chrome.drawPitchTrace
local lg = love.graphics

local function timeline(def, state, from, to)
    local btn = state.arpBtn or "A"
    local steps = def:arpPreviewSteps(state, btn, state.activeDegree or 1)
    local degs = def:getPattern(state).degrees
    local n = #degs
    local out = {}
    for k = from, to do
        local s = steps[(k % #steps) + 1]
        if not s.rest then
            local r = s.rung + (s.oct or 0) * n
            local deg, oct = degs[(r % n) + 1], floor(r / n)
            out[#out + 1] = { k = k, r = r, deg = deg, oct = oct, semis = Theory:getScaleDegreeSemis(deg) + 12 * oct,
                              accent = s.accent, ghost = s.ghost, slide = s.slide,
                              len = s.ghost and 0.3 or (s.accent and 0.75 or 0.55) }
        end
    end
    return out
end

local function range(notes)
    local lo, hi
    for _, nt in ipairs(notes) do
        lo = lo and min(lo, nt.semis) or nt.semis; hi = hi and max(hi, nt.semis) or nt.semis
    end
    lo, hi = lo or 0, hi or 12
    if hi - lo < 12 then local m = (lo + hi) / 2; lo, hi = m - 6, m + 6 end
    return lo, hi
end

local function inX(x) return x > TX + 2 and x < TX + TW - 2 end

local function mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1 }
end

-- background: a vertical gradient panel with rounded corners
local function panel(self, col, ty, deep)
    local bands = 13
    for i = 0, bands - 1 do
        local t = i / (bands - 1)
        self:setColor(mix(C.BG, col, deep * (0.5 - abs(t - 0.5)) * 0.35))
        lg.rectangle("fill", TX + 1, ty + 1 + i * (TH - 2) / bands, TW - 2, (TH - 2) / bands + 1)
    end
    self:setColor(C.GRID); lg.rectangle("line", TX, ty, TW, TH, 6, 6)
end

-- the glowing left edge, brighter while a note lands
local function edge(self, col, ty, hit, x)
    x = x or (TX + 6)
    for i = 0, 9 do
        self:setColor(col, (0.05 + hit * 0.10) * (1 - i / 10))
        lg.rectangle("fill", x - 4 + i * 2, ty + 3, 2, TH - 6)
    end
    self:setColor(col, 0.55 + hit * 0.45); lg.setLineWidth(1.5)
    lg.line(x, ty + 5, x, ty + TH - 5); lg.setLineWidth(1)
end

-- tapered trail with a colour that cools from white-hot to the track colour
local function trail(self, col, x, y, len, w, a)
    local seg = 14
    for j = seg, 1, -1 do
        local t0, t1 = (j - 1) / seg, j / seg
        local x0, x1 = x + len * t0, x + len * t1
        if inX(x0) and inX(min(x1, TX + TW - 3)) then
            local c = mix(C.TEXT, col, min(1, t0 * 2.5))
            self:setColor(c, a * (1 - t1) ^ 1.15)
            lg.setLineWidth(max(0.5, w * (1 - t0 * 0.85)))
            lg.line(x0, y, min(x1, TX + TW - 3), y)
        end
    end
    lg.setLineWidth(1)
end

local function glow(self, col, x, y, r, a)
    for i = 4, 1, -1 do
        self:setColor(col, a * 0.07 * (5 - i))
        lg.circle("fill", x, y, r * (0.8 + i * 0.5))
    end
end

local function star(self, col, x, y, nt, near, hot)
    if nt.ghost then
        self:setColor(col, 0.35 + 0.4 * near); lg.circle("fill", x, y, 1.3)
        return
    end
    local r = (nt.accent and 4.6 or 3.6) * (0.85 + 0.25 * near)
    glow(self, col, x, y, r * 0.7, 0.6 + 0.4 * near)
    self:drawStarGlint(x, y, r, hot and C.TEXT or mix(col, C.TEXT, 0.35 * near), 0.7 + 0.3 * near)
end

local function burst(self, col, x, y, t, accent)
    local r = 3 + t * (accent and 13 or 10)
    self:setColor(col, 0.8 * (1 - t)); lg.setLineWidth(1.4); lg.circle("line", x, y, r); lg.setLineWidth(1)
    for i = 0, 5 do
        local a = i / 6 * 2 * pi + 0.3
        self:setColor(C.TEXT, 0.7 * (1 - t))
        lg.circle("fill", x + cos(a) * r * 1.15, y + sin(a) * r * 0.9, 0.8)
    end
    glow(self, col, x, y, 5, 1 - t * 0.5)
    self:drawStarGlint(x, y, accent and 9 or 7.5, C.TEXT, 1)
end

-- ---------------------------------------------------------------------------
-- A POLISHED: the round-3 look, finished: gradient panel, glowing edge,
-- white-hot heads cooling into the trail, burst ring with sparks on impact
-- ---------------------------------------------------------------------------
local function polished(self, def, state, col, ty)
    panel(self, col, ty, 1)
    local ahead = 12
    local x0 = TX + 8
    local pps = (TW - 14) / ahead
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + TH - 9 - (s - lo) / (hi - lo) * (TH - 18) end
    local hit = 0
    for _, nt in ipairs(notes) do local d = nt.k - nowStep; if d < 0 and d > -1 then hit = 1 + d end end
    edge(self, col, ty, hit, x0)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local y = py(nt.semis)
        if d >= 0 then
            local x = x0 + d * pps
            if inX(x) then
                local near = 1 - d / ahead
                if not nt.ghost then trail(self, col, x, y, nt.len * pps * 2.6, nt.accent and 3.2 or 2.4, 0.4 + 0.5 * near) end
                star(self, col, x, y, nt, near, false)
            end
        elseif d > -1 then
            burst(self, col, x0, y, -d, nt.accent)
        end
    end
end

-- ---------------------------------------------------------------------------
-- B LANES: one lane per note of the pattern (1 3 5 ...), labelled at the
-- edge, where a small receptor star lights as its lane's star arrives.
-- Reads like a rhythm game, turned sideways
-- ---------------------------------------------------------------------------
local function lanes(self, def, state, col, ty)
    panel(self, col, ty, 0.6)
    local ahead = 12
    local x0 = TX + 22
    local pps = (TX + TW - 8 - x0) / ahead
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local rs = {}
    local lo, hi
    for _, nt in ipairs(notes) do lo = lo and min(lo, nt.r) or nt.r; hi = hi and max(hi, nt.r) or nt.r end
    lo, hi = lo or 0, max(hi or 2, (lo or 0) + 2)
    local nl = hi - lo + 1
    local laneH = (TH - 8) / nl
    local function ly(r) return ty + TH - 4 - (r - lo + 0.5) * laneH end
    local degs = def:getPattern(state).degrees
    local active = {}
    for _, nt in ipairs(notes) do local d = nt.k - nowStep; if d < 0 and d > -1 then active[nt.r] = 1 + d end end
    for r = lo, hi do
        local y = ly(r)
        local deg = degs[(r % #degs) + 1]
        self:setColor(col, deg == 1 and 0.22 or 0.12); lg.line(x0, y, TX + TW - 6, y)
        local a = active[r] or 0
        self:setColor(a > 0 and C.TEXT or (deg == 1 and col or C.MUTED), a > 0 and 1 or 0.8)
        lg.setFont(self.fontTiny)
        local lbl = tostring(deg)
        lg.print(lbl, floor(TX + 8 - self.fontTiny:getWidth(lbl) * 0.5), floor(y - 6))
        if a > 0 then
            glow(self, col, x0, y, 4, a); self:drawStarGlint(x0, y, 6 + a * 3, C.TEXT, 1)
        else
            self:setColor(col, 0.45); lg.circle("line", x0, y, 2.6)
        end
    end
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        if d >= 0 then
            local x, y = x0 + d * pps, ly(nt.r)
            if inX(x) and x > x0 + 4 then
                local near = 1 - d / ahead
                if not nt.ghost then trail(self, col, x, y, nt.len * pps * 2.2, nt.accent and 3 or 2.2, 0.35 + 0.5 * near) end
                star(self, col, x, y, nt, near, false)
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- C MOON GATE: the edge is a glowing crescent; stars curve slightly as they
-- fall into it, and the crescent brightens where each one lands
-- ---------------------------------------------------------------------------
local function moon(self, def, state, col, ty)
    panel(self, col, ty, 0.8)
    local ahead = 11
    local cx = TX - 30
    local R = 46
    local pps = (TW - 24) / ahead
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local midY = ty + TH / 2
    local function py(s) return ty + TH - 9 - (s - lo) / (hi - lo) * (TH - 18) end
    local function edgeX(y) local dy = (y - midY); return cx + math.sqrt(max(0, R * R - dy * dy)) end
    -- crescent
    for i = 0, 8 do
        self:setColor(col, 0.06 * (1 - i / 9))
        lg.setLineWidth(3); lg.arc("line", "open", cx, midY, R + i * 2.5, -0.45, 0.45); lg.setLineWidth(1)
    end
    self:setColor(col, 0.7); lg.setLineWidth(1.6); lg.arc("line", "open", cx, midY, R, -0.5, 0.5); lg.setLineWidth(1)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local y = py(nt.semis)
        local ex = edgeX(y)
        if d >= 0 then
            local x = ex + d * pps
            if inX(x) then
                local near = 1 - d / ahead
                if not nt.ghost then trail(self, col, x, y, nt.len * pps * 2.4, nt.accent and 3.2 or 2.4, 0.4 + 0.5 * near) end
                star(self, col, x, y, nt, near, false)
            end
        elseif d > -1 then
            burst(self, col, ex, y, -d, nt.accent)
        end
    end
end

-- ---------------------------------------------------------------------------
-- D WARP: stars start small and far (top of a perspective) and grow as they
-- near the edge; trails stretch with speed; the edge is a bright gate
-- ---------------------------------------------------------------------------
local function warp(self, def, state, col, ty)
    panel(self, col, ty, 1.2)
    local ahead = 12
    local x0 = TX + 8
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local midY = ty + TH / 2
    local function py(s, near) local base = ty + TH - 9 - (s - lo) / (hi - lo) * (TH - 18); return midY + (base - midY) * (0.35 + 0.65 * near) end
    local function px(d) local t = d / ahead; return x0 + (TW - 16) * (t ^ 0.7) end
    -- perspective guides
    for i = 0, 4 do
        local yy = ty + 6 + i * (TH - 12) / 4
        self:setColor(col, 0.08); lg.line(x0, yy, TX + TW - 6, midY + (yy - midY) * 0.35)
    end
    local hit = 0
    for _, nt in ipairs(notes) do local d = nt.k - nowStep; if d < 0 and d > -1 then hit = 1 + d end end
    edge(self, col, ty, hit, x0)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        if d >= 0 then
            local near = 1 - d / ahead
            local x, y = px(d), py(nt.semis, near)
            if inX(x) then
                local tl = (px(d + nt.len * 1.6) - x)
                if not nt.ghost then trail(self, col, x, y, tl, (nt.accent and 3.4 or 2.6) * (0.4 + 0.6 * near), 0.3 + 0.6 * near) end
                local sz = { accent = nt.accent, ghost = nt.ghost }
                local r = (nt.accent and 4.8 or 3.8) * (0.4 + 0.75 * near)
                if nt.ghost then self:setColor(col, 0.3 + 0.4 * near); lg.circle("fill", x, y, 1.2)
                else glow(self, col, x, y, r * 0.7, 0.4 + 0.6 * near); self:drawStarGlint(x, y, r, mix(col, C.TEXT, 0.4 * near), 0.6 + 0.4 * near) end
            end
        elseif d > -1 then
            burst(self, col, x0, py(nt.semis, 1), -d, nt.accent)
        end
    end
end

-- ---------------------------------------------------------------------------
-- E BEAT GRID: Polished, plus faint beat columns sliding in with the stars
-- and a note name under each star as it lands, for timing at a glance
-- ---------------------------------------------------------------------------
local function grid(self, def, state, col, ty)
    panel(self, col, ty, 0.7)
    local ahead = 12
    local x0 = TX + 8
    local pps = (TW - 14) / ahead
    for b = math.ceil(nowStep / 4) * 4, floor(nowStep) + ahead, 4 do
        local x = x0 + (b - nowStep) * pps
        if inX(x) then
            local bar = b % 16 == 0
            self:setColor(col, bar and 0.28 or 0.12); lg.line(x, ty + 4, x, ty + TH - 4)
            if bar then self:drawStarGlint(x, ty + 5, 2.6, col, 0.6) end
        end
    end
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + TH - 14 - (s - lo) / (hi - lo) * (TH - 22) end
    local hit, landed = 0, nil
    for _, nt in ipairs(notes) do local d = nt.k - nowStep; if d < 0 and d > -1 then hit = 1 + d; landed = nt end end
    edge(self, col, ty, hit, x0)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local y = py(nt.semis)
        if d >= 0 then
            local x = x0 + d * pps
            if inX(x) then
                local near = 1 - d / ahead
                if not nt.ghost then trail(self, col, x, y, nt.len * pps * 2.6, nt.accent and 3.2 or 2.4, 0.4 + 0.5 * near) end
                star(self, col, x, y, nt, near, false)
            end
        elseif d > -1 then
            burst(self, col, x0, y, -d, nt.accent)
        end
    end
    if landed then
        local name = Theory.NOTE_NAMES[(landed.semis % 12) + 1]
        lg.setFont(self.fontTiny); self:setColor(C.TEXT)
        lg.print(name, x0 + 6, ty + TH - 12)
    end
end

local V = { polished = polished, lanes = lanes, moon = moon, warp = warp, grid = grid }
Chrome.drawPitchTrace = function(self, def, state, col, ty, th)
    if def.id ~= "lead" then return orig(self, def, state, col, ty, th) end
    V[variant](self, def, state, col, ty)
end

end
