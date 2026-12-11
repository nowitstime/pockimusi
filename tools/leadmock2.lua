-- tools/leadmock2.lua — Lead / Arp bottom-display mock-ups (not game code).
-- Keeps today's Lead stage and swaps the pitch-trace box for one concept,
-- drawn from the real arp preview (def:arpPreviewSteps) laid out in time.
local Config = require("src.config")
local Theory = require("src.theory")
local floor, min, max, abs, pi, cos, sin = math.floor, math.min, math.max, math.abs, math.pi, math.cos, math.sin

return function(Chrome, variant, nowStep)

local C = Config.COLORS
local TX, TW = 206, 228
local orig = Chrome.drawPitchTrace

-- the arp as a timeline: notes at step k (past and coming), from the preview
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
            local semis = Theory:getScaleDegreeSemis(deg) + 12 * oct
            out[#out + 1] = { k = k, deg = deg, oct = oct, semis = semis, accent = s.accent, ghost = s.ghost,
                              len = s.ghost and 0.3 or (s.accent and 0.7 or 0.55) }
        end
    end
    return out
end

local function box(self, ty, th)
    self:setColor(C.BG); love.graphics.rectangle("fill", TX, ty, TW, th, 4, 4)
    self:setColor(C.GRID); love.graphics.rectangle("line", TX, ty, TW, th, 4, 4)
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

local function tiny(self, s, x, y, colr, a, align)
    love.graphics.setFont(self.fontTiny)
    self:setColor(colr, a)
    local w = self.fontTiny:getWidth(s)
    if align == "c" then x = x - w * 0.5 elseif align == "r" then x = x - w end
    love.graphics.print(s, floor(x), floor(y))
end

-- ---------------------------------------------------------------------------
-- 1 COMETS: coming notes fly in from the right as dim stars; at the NOW line
-- they flash; played notes drift left as comets whose tails = note length
-- ---------------------------------------------------------------------------
local function comets(self, def, state, col, ty, th)
    box(self, ty, th)
    local past, ahead = 14, 7
    local nowX = TX + TW * 0.68
    local pxPerStep = (nowX - TX - 8) / past
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep) + ahead)
    local lo, hi = range(notes)
    local function py(s) return ty + th - 7 - (s - lo) / (hi - lo) * (th - 14) end
    -- NOW line
    self:setColor(col, 0.35); love.graphics.line(nowX, ty + 4, nowX, ty + th - 4)
    for _, nt in ipairs(notes) do
        local dx = (nt.k - nowStep) * pxPerStep
        local x, y = nowX + dx, py(nt.semis)
        if x > TX + 3 and x < TX + TW - 3 then
            if dx > 0 then
                -- coming: small dim star, brighter as it nears
                local a = 0.25 + 0.5 * (1 - dx / (ahead * pxPerStep))
                self:drawStarGlint(x, y, nt.accent and 3.6 or 2.8, col, a)
            else
                local tail = nt.len * pxPerStep * 2.2
                local age = -dx / (past * pxPerStep)
                for j = 1, 6 do
                    self:setColor(col, (1 - age) * 0.55 * (1 - j / 7))
                    love.graphics.circle("fill", x + tail * j / 6, y, max(0.6, (nt.ghost and 1.2 or 2.2) * (1 - j / 8)))
                end
                local here = dx > -pxPerStep
                if here then
                    self:drawStarGlint(x, y, nt.accent and 8 or 6.5, C.TEXT, 1)
                else
                    self:setColor(col, 1 - age * 0.8)
                    love.graphics.circle("fill", x, y, nt.ghost and 1.3 or (nt.accent and 2.8 or 2.1))
                end
            end
        end
    end
    tiny(self, "NOW", nowX + 3, ty + th - 13, col, 0.6)
end

-- ---------------------------------------------------------------------------
-- 2 STAFF: the ARP NOTES pool as labelled rows (1 3 5 1'); notes scroll left
-- as bars on their row, so you read exactly which degree played and how long
-- ---------------------------------------------------------------------------
local function staff(self, def, state, col, ty, th)
    box(self, ty, th)
    local past = 16
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep))
    local rows, order = {}, {}
    for _, nt in ipairs(notes) do
        local key = nt.oct * 10 + nt.deg
        if not rows[key] then rows[key] = true; order[#order + 1] = key end
    end
    table.sort(order)
    local idx = {}
    for i, key in ipairs(order) do idx[key] = i end
    local nr = max(1, #order)
    local rowH = (th - 8) / nr
    local x0, x1 = TX + 22, TX + TW - 8
    local pxPerStep = (x1 - x0) / past
    for i, key in ipairs(order) do
        local y = ty + th - 4 - (i - 0.5) * rowH
        local deg, oct = key % 10, floor(key / 10)
        local root = deg == 1
        self:setColor(root and col or C.GRID, root and 0.3 or 0.5); love.graphics.line(x0, y, x1, y)
        tiny(self, tostring(deg) .. (oct > 0 and "'" or ""), TX + 11, y - 6, root and col or C.MUTED, 1, "c")
    end
    for b = floor(nowStep / 4) * 4, floor(nowStep) - past, -4 do
        local x = x1 - (nowStep - b) * pxPerStep
        if x > x0 then self:setColor(C.GRID, 0.5); love.graphics.line(x, ty + 3, x, ty + th - 3) end
    end
    for _, nt in ipairs(notes) do
        local y = ty + th - 4 - (idx[nt.oct * 10 + nt.deg] - 0.5) * rowH
        local x = x1 - (nowStep - nt.k) * pxPerStep
        local w = nt.len * pxPerStep
        local newest = nowStep - nt.k < 1
        local age = (nowStep - nt.k) / past
        self:setColor(col, nt.ghost and 0.3 or (0.9 - age * 0.55))
        love.graphics.rectangle("fill", x, y - (nt.accent and 2.5 or 1.8), w, nt.accent and 5 or 3.6, 1.5, 1.5)
        if newest then self:drawStarGlint(x, y, 6.5, C.TEXT, 1) end
    end
end

-- ---------------------------------------------------------------------------
-- 3 CONSTELLATION: the last notes as named stars joined into a shape that
-- drifts left; the newest burns brightest
-- ---------------------------------------------------------------------------
local function constellation(self, def, state, col, ty, th)
    box(self, ty, th)
    local past = 10
    local notes = timeline(def, state, floor(nowStep) - past, floor(nowStep))
    local lo, hi = range(notes)
    local function py(s) return ty + th - 15 - (s - lo) / (hi - lo) * (th - 24) end
    local x1 = TX + TW - 16
    local pxPerStep = (TW - 30) / past
    local prev
    for _, nt in ipairs(notes) do
        local x, y = x1 - (nowStep - nt.k) * pxPerStep, py(nt.semis)
        local age = (nowStep - nt.k) / past
        if prev then
            self:setColor(col, 0.15 + (1 - age) * 0.45)
            love.graphics.setLineWidth(1.2); love.graphics.line(prev[1], prev[2], x, y); love.graphics.setLineWidth(1)
        end
        prev = { x, y }
    end
    for _, nt in ipairs(notes) do
        local x, y = x1 - (nowStep - nt.k) * pxPerStep, py(nt.semis)
        local age = (nowStep - nt.k) / past
        local newest = nowStep - nt.k < 1
        if newest then
            self:drawStarGlint(x, y, 8, C.TEXT, 1)
        else
            self:drawStarGlint(x, y, nt.ghost and 2.4 or (nt.accent and 4.6 or 3.6), col, 0.9 - age * 0.6)
        end
        if not nt.ghost then
            local name = Theory.NOTE_NAMES[(nt.semis % 12) + 1]
            tiny(self, name, x, ty + th - 12, newest and C.TEXT or C.MUTED, newest and 1 or (0.85 - age * 0.6), "c")
        end
    end
end

-- ---------------------------------------------------------------------------
-- 4 STARFALL: a one-octave keyboard; notes fall as stars onto their key and
-- the key glows, fading; trails show the last few notes' path
-- ---------------------------------------------------------------------------
local function starfall(self, def, state, col, ty, th)
    box(self, ty, th)
    local keysY, keysH = ty + th - 15, 11
    local x0, kw = TX + 10, (TW - 20) / 14   -- two octaves of white keys
    local WHITE = { 0, 2, 4, 5, 7, 9, 11 }
    local function keyX(semis)
        local oct = floor(semis / 12); local pc = semis % 12
        local wi
        for i, w in ipairs(WHITE) do if w <= pc then wi = i end end
        local sharp = pc ~= WHITE[wi]
        return x0 + (oct * 7 + wi - 1 + (sharp and 0.5 or 0) + 0.5) * kw, sharp
    end
    local notes = timeline(def, state, floor(nowStep) - 8, floor(nowStep))
    local glow = {}
    for _, nt in ipairs(notes) do
        local s = (nt.semis % 24 + 24) % 24
        glow[s] = max(glow[s] or 0, 1 - (nowStep - nt.k) / 8)
    end
    for i = 0, 13 do
        local x = x0 + i * kw
        local semis = floor(i / 7) * 12 + WHITE[(i % 7) + 1]
        local g = glow[semis] or 0
        self:setColor(g > 0 and col or C.GRID, g > 0 and (0.25 + g * 0.75) or 0.6)
        love.graphics.rectangle(g > 0 and "fill" or "line", x + 1, keysY, kw - 2, keysH, 2, 2)
    end
    -- falling stars with trails (the newest still falling)
    local prevX, prevY
    for _, nt in ipairs(notes) do
        local s = (nt.semis % 24 + 24) % 24
        local x = keyX(s)
        local fall = min(1, (nowStep - nt.k) * 2.5)
        local y = ty + 6 + fall * (keysY - ty - 10)
        local age = (nowStep - nt.k) / 8
        self:setColor(col, 0.5 * (1 - age))
        love.graphics.line(x, ty + 4, x, y)
        if prevX then
            self:setColor(col, 0.2 * (1 - age)); love.graphics.line(prevX, prevY, x, y)
        end
        prevX, prevY = x, y
        if fall < 1 then
            self:drawStarGlint(x, y, 6, C.TEXT, 1)
        else
            self:setColor(col, 1 - age * 0.8); love.graphics.circle("fill", x, y, nt.accent and 2.6 or 1.8)
        end
    end
end

local V = { comets = comets, staff = staff, constellation = constellation, starfall = starfall }
Chrome.drawPitchTrace = function(self, def, state, col, ty, th)
    if def.id ~= "lead" then return orig(self, def, state, col, ty, th) end
    V[variant](self, def, state, col, ty, 52)
end

end
