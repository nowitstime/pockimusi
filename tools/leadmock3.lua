-- tools/leadmock3.lua — Lead / Arp bottom display: star-with-trail looks (not game code).
-- Keeps today's Lead stage; swaps the pitch-trace box for one comet concept,
-- drawn from the real arp preview laid out in time.
local Config = require("src.config")
local Theory = require("src.theory")
local floor, min, max, abs, pi, cos, sin, sqrt = math.floor, math.min, math.max, math.abs, math.pi, math.cos, math.sin, math.sqrt

return function(Chrome, variant, nowStep)

local C = Config.COLORS
local TX, TW = 206, 228
local orig = Chrome.drawPitchTrace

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
            out[#out + 1] = { k = k, deg = deg, semis = Theory:getScaleDegreeSemis(deg) + 12 * oct,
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

local function box(self, ty, th, glowLeft, glowRight, col)
    self:setColor(C.BG); love.graphics.rectangle("fill", TX, ty, TW, th, 4, 4)
    -- a soft edge glow where notes land
    for i = 0, 7 do
        local a = 0.10 * (1 - i / 8)
        self:setColor(col, a)
        if glowLeft then love.graphics.rectangle("fill", TX + 1 + i * 2, ty + 2, 2, th - 4) end
        if glowRight then love.graphics.rectangle("fill", TX + TW - 3 - i * 2, ty + 2, 2, th - 4) end
    end
    self:setColor(C.GRID); love.graphics.rectangle("line", TX, ty, TW, th, 4, 4)
end

local function clipX(x) return x > TX + 2 and x < TX + TW - 2 end

-- a tapered, fading trail from (x, y) back along dir, `len` px long
local function trail(self, col, x, y, dir, len, w, a)
    local seg = 10
    for j = seg, 1, -1 do
        local t0, t1 = (j - 1) / seg, j / seg
        local x0, x1 = x + dir * len * t0, x + dir * len * t1
        if clipX(x0) and clipX(x1) then
            self:setColor(col, min(1, a * 1.3) * (1 - t1) ^ 1.1)
            love.graphics.setLineWidth(max(0.6, w * (1 - t0)))
            love.graphics.line(x0, y, x1, y)
        end
    end
    love.graphics.setLineWidth(1)
end

local function halo(self, col, x, y, r, a)
    for i = 3, 1, -1 do
        self:setColor(col, a * 0.12 * (4 - i))
        love.graphics.circle("fill", x, y, r * (1 + i * 0.45))
    end
end

local function head(self, col, x, y, nt, bright)
    if nt.ghost then
        self:setColor(col, 0.5 * bright); love.graphics.circle("fill", x, y, 1.2)
    else
        local r = nt.accent and 5.0 or 3.8
        halo(self, col, x, y, r * 0.6, bright)
        self:drawStarGlint(x, y, r, bright > 0.95 and C.TEXT or col, bright)
    end
end

-- ---------------------------------------------------------------------------
-- 1 LEFT EDGE: stars stream in from the right; NOW is the left edge, where
-- each one bursts into a ring as it plays. What's coming is visible.
-- ---------------------------------------------------------------------------
local function leftEdge(self, def, state, col, ty, th)
    box(self, ty, th, true, false, col)
    local ahead = 12
    local pps = (TW - 14) / ahead
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + th - 8 - (s - lo) / (hi - lo) * (th - 16) end
    local x0 = TX + 8
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local y = py(nt.semis)
        if d >= -0.05 then
            local x = x0 + d * pps
            if clipX(x) then
                trail(self, col, x, y, 1, nt.len * pps * 2.6, nt.accent and 3.0 or 2.2, 0.7)
                head(self, col, x, y, nt, 0.55 + 0.45 * (1 - d / ahead))
            end
        elseif d > -1 then
            -- just played: burst ring on the edge
            local t = -d
            self:setColor(col, 0.8 * (1 - t)); love.graphics.circle("line", x0, y, 3 + t * 9)
            self:drawStarGlint(x0, y, nt.accent and 8 or 6.5, C.TEXT, 1)
        end
    end
end

-- ---------------------------------------------------------------------------
-- 2 RIGHT EDGE: each note is born at the right edge with a flash, then
-- shoots away left as a shooting star; trail = how long it sounded
-- ---------------------------------------------------------------------------
local function rightEdge(self, def, state, col, ty, th)
    box(self, ty, th, false, true, col)
    local past = 14
    local pps = (TW - 14) / past
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep))
    local lo, hi = range(notes)
    local function py(s) return ty + th - 8 - (s - lo) / (hi - lo) * (th - 16) end
    local x1 = TX + TW - 8
    for _, nt in ipairs(notes) do
        local age = nowStep - nt.k
        local x, y = x1 - age * pps, py(nt.semis)
        local fade = 1 - age / past
        if clipX(x) then
            trail(self, col, x, y, 1, min(x1 - x, nt.len * pps * 3.2), nt.accent and 3.2 or 2.4, 0.75 * fade + 0.25)
            if age < 1 then
                self:drawStarGlint(x, y, nt.accent and 9 or 7.5, C.TEXT, 1)
                halo(self, col, x, y, 5, 1)
            else
                head(self, col, x, y, nt, 0.35 + 0.6 * fade)
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- 3 SKY: no box border, a starry backdrop; comets cross right to left and
-- leave sparkle dust; the left edge is a faint horizon line
-- ---------------------------------------------------------------------------
local function sky(self, def, state, col, ty, th)
    self:setColor(C.BG, 0.85); love.graphics.rectangle("fill", TX, ty, TW, th, 10, 10)
    -- fixed background stars
    local seed = 7
    for i = 1, 26 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        local sx = TX + 6 + (seed % 1000) / 1000 * (TW - 12)
        seed = (seed * 1103515245 + 12345) % 2147483648
        local sy = ty + 4 + (seed % 1000) / 1000 * (th - 8)
        self:setColor(C.DIM, 0.6); love.graphics.circle("fill", sx, sy, 0.6)
    end
    local ahead, past = 8, 4
    local x0 = TX + TW * 0.28
    local pps = (TX + TW - 8 - x0) / ahead
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + th - 8 - (s - lo) / (hi - lo) * (th - 16) end
    self:setColor(col, 0.18); love.graphics.line(x0, ty + 6, x0, ty + th - 6)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local x, y = x0 + d * pps, py(nt.semis)
        if clipX(x) then
            if d > 0 then
                trail(self, col, x, y, 1, nt.len * pps * 2.4, nt.accent and 2.8 or 2.0, 0.6)
                head(self, col, x, y, nt, 0.6)
            else
                -- past: dust left behind, drifting
                local age = -d / past
                for j = 0, 4 do
                    self:setColor(col, 0.5 * (1 - age) * (1 - j / 5))
                    love.graphics.circle("fill", x + j * 4, y + ((j % 2 == 0) and -1.5 or 1.5) * j * 0.4, 0.9)
                end
                if -d < 1 then
                    self:drawStarGlint(x, y, nt.accent and 8.5 or 7, C.TEXT, 1)
                    halo(self, col, x, y, 5, 1)
                end
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- 4 RIBBON: the comets are joined by the pitch path, a glowing ribbon that
-- thickens on accents and bends on slides; stars ride it to the left edge
-- ---------------------------------------------------------------------------
local function ribbon(self, def, state, col, ty, th)
    box(self, ty, th, true, false, col)
    local ahead = 12
    local pps = (TW - 14) / ahead
    local notes = timeline(def, state, floor(nowStep) - 1, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + th - 8 - (s - lo) / (hi - lo) * (th - 16) end
    local x0 = TX + 8
    local prev
    for _, nt in ipairs(notes) do
        local d = max(0, nt.k - nowStep)
        local x, y = x0 + d * pps, py(nt.semis)
        if prev and clipX(x) then
            local a = 0.55 * (1 - d / ahead) + 0.15
            for w = 4, 1, -1 do
                self:setColor(col, a * 0.12 * (5 - w))
                love.graphics.setLineWidth(w * 1.6)
                love.graphics.line(prev[1], prev[2], x, y)
            end
            love.graphics.setLineWidth(1)
        end
        prev = { x, y }
    end
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local x, y = x0 + max(0, d) * pps, py(nt.semis)
        if clipX(x) then
            if d < 0.05 then
                self:drawStarGlint(x, y, nt.accent and 8.5 or 7, C.TEXT, 1)
                halo(self, col, x, y, 5, 1)
            else
                head(self, col, x, y, nt, 0.5 + 0.5 * (1 - d / ahead))
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- 5 TWO-WAY: coming notes approach from the right (dim, no trail); at the
-- centre they light and then streak off left with a full trail
-- ---------------------------------------------------------------------------
local function twoWay(self, def, state, col, ty, th)
    box(self, ty, th, false, false, col)
    local ahead, past = 6, 8
    local mid = TX + TW * 0.5
    local ppsA = (TX + TW - 8 - mid) / ahead
    local ppsP = (mid - TX - 8) / past
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + th - 8 - (s - lo) / (hi - lo) * (th - 16) end
    -- centre gate: two short ticks, not a full bar
    self:setColor(col, 0.5)
    love.graphics.line(mid, ty + 3, mid, ty + 7); love.graphics.line(mid, ty + th - 7, mid, ty + th - 3)
    for _, nt in ipairs(notes) do
        local d = nt.k - nowStep
        local y = py(nt.semis)
        if d > 0 then
            local x = mid + d * ppsA
            if clipX(x) then
                self:setColor(col, 0.25 + 0.4 * (1 - d / ahead))
                love.graphics.circle("line", x, y, nt.accent and 3 or 2.2)
            end
        else
            local x = mid + d * ppsP
            if clipX(x) then
                local fade = 1 + d / past
                trail(self, col, x, y, 1, min(mid - x + 2, nt.len * ppsP * 3.2), nt.accent and 3.2 or 2.4, 0.8 * fade + 0.2)
                if d > -1 then
                    self:drawStarGlint(x, y, nt.accent and 8.5 or 7, C.TEXT, 1)
                    halo(self, col, x, y, 5, 1)
                else
                    head(self, col, x, y, nt, 0.35 + 0.6 * fade)
                end
            end
        end
    end
end

local V = { left = leftEdge, right = rightEdge, sky = sky, ribbon = ribbon, twoway = twoWay }
Chrome.drawPitchTrace = function(self, def, state, col, ty, th)
    if def.id ~= "lead" then return orig(self, def, state, col, ty, th) end
    V[variant](self, def, state, col, ty, 52)
end

end
