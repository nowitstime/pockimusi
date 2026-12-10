-- ============================================================================
-- src/ui/chrome/breakslooks.lua — PROTOTYPE: candidate centre displays for
-- Breaks, picked on the Track page's LOOK (TEST) row. Each one shows the
-- break's hits by drum and the break as a waveform, in different balances.
--   STEMS    three thin waveforms stacked: kick, snare, tops (hats/ride/cymbals)
--   SPLIT    one waveform, kick hanging below the line, snare and tops above
--   WAVE+HITS the waveform, with a dot row per drum under it
--   KIT      a drawn drum kit that lights as it plays, the waveform under it
--   DECK     the slice that plays, big, its neighbours small at the sides
--   STARS    the break as a constellation: each hit a star at its drum's height
--   CLASSIC  the view before (the ring)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config = require("src.config")

local math_floor, math_min, math_max = math.floor, math.min, math.max
local math_sin, math_cos, math_exp, math_pi = math.sin, math.cos, math.exp, math.pi

return function(Chrome)

-- ---------------------------------------------------------------------------
-- The break's hits as three voices, and as waveforms (cached per break/swing)
-- ---------------------------------------------------------------------------
local VOICE = { kick = 1, snare = 2, ghost = 2, hat = 3, hat_open = 3, pedal = 3, ride = 3, crash = 3, perc1 = 3, perc2 = 3 }
local VOICE_NAMES = { "KICK", "SNARE", "TOPS" }
-- how long each sound rings, in ticks (1/16 = 120), and how loud it draws
local RING = { kick = 200, snare = 230, ghost = 90, hat = 60, pedal = 40, hat_open = 220, ride = 170, crash = 700, perc1 = 90, perc2 = 90 }
local LOUD = { kick = 1.0, snare = 0.9, ghost = 0.45, hat = 0.4, pedal = 0.3, hat_open = 0.55, ride = 0.45, crash = 0.8, perc1 = 0.5, perc2 = 0.5 }
local WAVE_N = 120

-- a fixed grain per column, so a waveform looks sampled rather than smooth
local function grain(k, seed)
    local x = math_sin(k * 12.9898 + seed * 78.233) * 43758.5453
    return 0.62 + 0.38 * (x - math_floor(x))
end

local waveCache = setmetatable({}, { __mode = "k" })
local function waves(state, hits, total)
    local c = waveCache[state]
    if c and c.key == state.hitsKey and c.hits == hits then return c end
    c = { key = state.hitsKey, hits = hits, all = {}, { }, { }, { } }
    for k = 1, WAVE_N do
        local tick = (k - 0.5) / WAVE_N * total
        local v = { 0, 0, 0 }
        for _, h in ipairs(hits) do
            local dt = tick - h.tick
            if dt < 0 then dt = dt + total end
            local ring = RING[h.role] or 100
            if dt < ring * 3 then
                local vi = VOICE[h.role] or 3
                v[vi] = v[vi] + h.vel * (LOUD[h.role] or 0.5) * math_exp(-dt / ring * 2.2)
            end
        end
        for vi = 1, 3 do c[vi][k] = math_min(1, v[vi] * grain(k, vi)) end
        c.all[k] = math_min(1, (v[1] + v[2] + v[3]) * grain(k, 7))
    end
    waveCache[state] = c
    return c
end

local function pulse() return 0.55 + 0.45 * math_sin(love.timer.getTime() * 12) end

local function info(def, state, track)
    local brk = def:getBreak(state)
    local hits = def:hitList(state, track)
    local lit = state.viewPos and (math_floor(state.viewPos * 8) % 8) or nil
    local pend = state.pendingSlice and (state.pendingSlice - 1) or nil
    local move = "HOLD B TO PLAY"
    if state.viewMode then
        local sp = state.want and state.want.speed or 1
        move = ({ play = "PLAYING", stutter = "STUTTER", reverse = "REVERSE", roll = "SNARE ROLL" })[state.viewMode] or "PLAYING"
        if sp == 0.5 then move = move .. "  -  HALF" elseif sp == 2 then move = move .. "  -  DOUBLE" end
    end
    if pend then move = move .. "  -  TO " .. (pend + 1) end
    return brk, hits, lit, pend, move
end

-- the voice's flash right now (0..1), from the roles that make it up
local function voiceFlash(state, vi)
    local f = 0
    for role, v in pairs(state.flash) do
        if (VOICE[role] or 3) == vi then f = math_max(f, v) end
    end
    return f
end

function Chrome:breaksHeader(state, brk, move, col, y)
    local C = Config.COLORS
    love.graphics.setFont(self.fontLarge)
    self:setColor(C.TEXT)
    love.graphics.print(brk.name, math_floor(320 - self.fontLarge:getWidth(brk.name) * 0.5), y)
    love.graphics.setFont(self.fontSmall)
    self:setColor(state.viewMode and col or C.MUTED)
    love.graphics.print(move, math_floor(320 - self.fontSmall:getWidth(move) * 0.5), y + 21)
end

function Chrome:breaksChips(def, state, brk, col, y)
    local C = Config.COLORS
    self:drawCapsuleRow(320, y, 14, {
        { def:kitName(state), C.GRID, C.PANEL_HI, col },
        { brk.bars .. (brk.bars == 1 and " BAR" or " BARS"), C.GRID, C.PANEL_HI, C.MUTED },
    })
end

-- the eight slice tabs along the top of a strip; returns nothing
function Chrome:breaksFlags(x0, y, w, lit, pend, col)
    local C = Config.COLORS
    love.graphics.setFont(self.fontTiny)
    for i = 0, 7 do
        local sx = math_floor(x0 + i * w / 8) + 0.5
        local lab = tostring(i + 1)
        local fw = self.fontTiny:getWidth(lab) + 6
        local on, q = (i == lit), (i == pend)
        if on then self:setColor(col)
        elseif q then self:setColor(C.TEXT, pulse())
        else self:setColor(C.PANEL_HI) end
        love.graphics.rectangle("fill", sx, y, fw, 11, 2, 2)
        self:setColor((on or q) and C.BG or C.MUTED)
        love.graphics.print(lab, sx + 3, y)
    end
end

-- slice lines and the lit / queued slice behind a strip
function Chrome:breaksSliceBands(x0, y, w, h, lit, pend, col)
    local C = Config.COLORS
    for i = 0, 7 do
        local sx = x0 + i * w / 8
        if i == lit then
            self:setColor(col, 0.16)
            love.graphics.rectangle("fill", sx, y, w / 8, h)
        end
        if i == pend then
            self:setColor(C.TEXT, 0.5 * pulse())
            love.graphics.rectangle("line", math_floor(sx) + 0.5, y + 0.5, math_floor(w / 8) - 1, h - 1)
        end
        if i > 0 then
            self:setColor(C.GRID)
            love.graphics.line(math_floor(sx) + 0.5, y, math_floor(sx) + 0.5, y + h)
        end
    end
end

function Chrome:breaksPlayhead(state, x0, y, w, h)
    if not state.viewPos then return end
    local C = Config.COLORS
    local px = math_floor(x0 + state.viewPos * w) + 0.5
    self:setColor(C.TEXT)
    love.graphics.setLineWidth(1.6)
    love.graphics.line(px, y, px, y + h)
    love.graphics.setLineWidth(1)
end

-- a waveform as bars: centred (mode "mid"), hanging down ("down") or standing up ("up")
function Chrome:breaksWave(arr, x0, yBase, w, hMax, mode, col, state, lit)
    local C = Config.COLORS
    local bw = w / WAVE_N
    for k = 1, WAVE_N do
        local u = (k - 0.5) / WAVE_N
        local a = 0.04 + arr[k] * 0.96
        local px = x0 + (k - 1) * bw
        local played = state.viewPos and u <= state.viewPos and u > state.viewPos - 0.125
        local inLit = lit and math_floor(u * 8) == lit
        self:setColor((played and inLit) and C.TEXT or col, (inLit or played) and 1.0 or 0.55)
        local hh = a * hMax
        local bwd = math_max(1, bw - 0.5)
        if mode == "mid" then love.graphics.rectangle("fill", px, yBase - hh * 0.5, bwd, hh)
        elseif mode == "down" then love.graphics.rectangle("fill", px, yBase, bwd, hh)
        else love.graphics.rectangle("fill", px, yBase - hh, bwd, hh) end
    end
end

-- ---------------------------------------------------------------------------
-- STEMS: kick, snare and tops as three thin waveforms, one slice grid
-- ---------------------------------------------------------------------------
local function drawStems(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local wv = waves(state, hits, brk.ticks)
    local x0, y0, w, lh = 252, 160, 178, 36
    self:drawSunkenPanel(x0 - 2, y0 - 2, w + 4, lh * 3 + 4)
    self:breaksSliceBands(x0, y0, w, lh * 3, lit, pend, col)
    self:breaksFlags(x0, y0 - 15, w, lit, pend, col)
    for vi = 1, 3 do
        local yb = y0 + (vi - 0.5) * lh
        self:breaksWave(wv[vi], x0, yb, w, lh - 6, "mid", col, state, lit)
        local f = voiceFlash(state, vi)
        love.graphics.setFont(self.fontTiny)
        self:setColor(f > 0.2 and C.TEXT or C.MUTED)
        local n = VOICE_NAMES[vi]
        love.graphics.print(n, x0 - 8 - self.fontTiny:getWidth(n), math_floor(yb - 5))
        if f > 0.05 then
            self:setColor(col, f)
            love.graphics.circle("fill", x0 - 4, yb + 6, 2)
        end
    end
    self:breaksPlayhead(state, x0, y0, w, lh * 3)
    self:breaksChips(def, state, brk, col, 278)
end

-- ---------------------------------------------------------------------------
-- SPLIT: one waveform; the kick hangs below the line, snare and tops above
-- ---------------------------------------------------------------------------
local function drawSplit(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local wv = waves(state, hits, brk.ticks)
    local x0, y0, w, h = 214, 160, 212, 104
    local mid = y0 + h * 0.56
    self:drawSunkenPanel(x0 - 2, y0 - 2, w + 4, h + 4)
    self:breaksSliceBands(x0, y0, w, h, lit, pend, col)
    self:breaksFlags(x0, y0 - 15, w, lit, pend, col)
    -- above: snare (solid), tops (thin, on top of the snare)
    local bw = w / WAVE_N
    for k = 1, WAVE_N do
        local u = (k - 0.5) / WAVE_N
        local px = x0 + (k - 1) * bw
        local inLit = lit and math_floor(u * 8) == lit
        local played = state.viewPos and u <= state.viewPos and u > state.viewPos - 0.125
        local hot = inLit or played
        local s = wv[2][k] * (mid - y0 - 8)
        local t = wv[3][k] * 18
        local kk = wv[1][k] * (y0 + h - mid - 4)
        self:setColor((hot and played) and C.TEXT or col, hot and 1 or 0.6)
        love.graphics.rectangle("fill", px, mid - 1 - s, math_max(1, bw - 0.5), s + 1)
        self:setColor(Config.shade(col, 0.6), hot and 1 or 0.6)
        love.graphics.rectangle("fill", px, mid - 2 - s - t, math_max(1, bw - 0.5), t)
        self:setColor((hot and played) and C.TEXT or col, hot and 0.9 or 0.45)
        love.graphics.rectangle("fill", px, mid + 1, math_max(1, bw - 0.5), kk)
    end
    self:setColor(C.GRID)
    love.graphics.line(x0, mid, x0 + w, mid)
    love.graphics.setFont(self.fontTiny)
    self:setColor(voiceFlash(state, 2) > 0.2 and C.TEXT or C.DIM)
    love.graphics.print("SNARE + TOPS", x0 + 3, y0 + 1)
    self:setColor(voiceFlash(state, 1) > 0.2 and C.TEXT or C.DIM)
    love.graphics.print("KICK", x0 + 3, y0 + h - 11)
    self:breaksPlayhead(state, x0, y0, w, h)
    self:breaksChips(def, state, brk, col, 278)
end

-- ---------------------------------------------------------------------------
-- WAVE+HITS: the waveform, a dot row per drum under it, one playhead
-- ---------------------------------------------------------------------------
local function drawWaveHits(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local wv = waves(state, hits, brk.ticks)
    local x0, y0, w = 252, 160, 178
    local wh, rh = 50, 16
    local H = wh + 6 + rh * 3
    self:drawSunkenPanel(x0 - 2, y0 - 2, w + 4, H + 4)
    self:breaksSliceBands(x0, y0, w, H, lit, pend, col)
    self:breaksFlags(x0, y0 - 15, w, lit, pend, col)
    self:breaksWave(wv.all, x0, y0 + wh * 0.5 + 1, w, wh - 4, "mid", col, state, lit)
    self:setColor(C.GRID)
    love.graphics.line(x0, y0 + wh + 3, x0 + w, y0 + wh + 3)
    for vi = 1, 3 do
        local ry = y0 + wh + 6 + (vi - 0.5) * rh
        local f = voiceFlash(state, vi)
        love.graphics.setFont(self.fontTiny)
        self:setColor(f > 0.2 and C.TEXT or C.MUTED)
        local n = VOICE_NAMES[vi]
        love.graphics.print(n, x0 - 8 - self.fontTiny:getWidth(n), math_floor(ry - 5))
    end
    for _, h in ipairs(hits) do
        local vi = VOICE[h.role] or 3
        local u = h.tick / brk.ticks
        local px = x0 + u * w
        local ry = y0 + wh + 6 + (vi - 0.5) * rh
        local inLit = lit and math_floor(u * 8) == lit
        local just = state.viewPos and u <= state.viewPos and u > state.viewPos - 0.03
        local r = (vi == 3) and (1.2 + h.vel * 1.2) or (1.8 + h.vel * 2.0)
        if just then
            self:drawStarGlint(px, ry, r + 3, C.TEXT, 1)
        else
            self:setColor(inLit and C.TEXT or col, 0.35 + 0.65 * h.vel)
            love.graphics.circle("fill", px, ry, r)
        end
    end
    self:breaksPlayhead(state, x0, y0, w, H)
    self:breaksChips(def, state, brk, col, 284)
end

-- ---------------------------------------------------------------------------
-- KIT: a drawn kit, each piece lighting as it is hit; the waveform under it
-- ---------------------------------------------------------------------------
local function ellipsePts(cx, cy, rx, ry, tilt)
    local pts = {}
    local ct, st = math_cos(tilt or 0), math_sin(tilt or 0)
    for i = 0, 23 do
        local a = i / 24 * math_pi * 2
        local x, y = math_cos(a) * rx, math_sin(a) * ry
        pts[#pts + 1] = cx + x * ct - y * st
        pts[#pts + 1] = cy + x * st + y * ct
    end
    return pts
end

-- a drum seen from the front and a little above: shell, then its head
local function drum(self, cx, top, rx, ry, h, fill, rim)
    self:setColor(fill)
    love.graphics.rectangle("fill", cx - rx, top, rx * 2, h)
    love.graphics.polygon("fill", ellipsePts(cx, top + h, rx, ry))
    self:setColor(rim)
    love.graphics.line(cx - rx, top, cx - rx, top + h)
    love.graphics.line(cx + rx, top, cx + rx, top + h)
    love.graphics.polygon("line", ellipsePts(cx, top + h, rx, ry))
    self:setColor({ math_min(1, fill[1] * 1.6 + 0.04), math_min(1, fill[2] * 1.6 + 0.04), math_min(1, fill[3] * 1.6 + 0.04), 1 })
    love.graphics.polygon("fill", ellipsePts(cx, top, rx, ry))
    self:setColor(rim)
    love.graphics.polygon("line", ellipsePts(cx, top, rx, ry))
end

local function cymbal(self, cx, cy, rx, tilt, fill, rim)
    local pts = ellipsePts(cx, cy, rx, rx * 0.2, tilt)
    self:setColor(fill)
    love.graphics.polygon("fill", pts)
    self:setColor(rim)
    love.graphics.polygon("line", pts)
    love.graphics.circle("fill", cx, cy, 1.6)
end

local function drawKit(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local fl = state.flash
    local function lightCol(f, base)
        f = math_min(1, f or 0)
        local b = Config.shade(col, base)
        return { b[1] + (col[1] - b[1]) * f, b[2] + (col[2] - b[2]) * f, b[3] + (col[3] - b[3]) * f, 1 }
    end
    local rim = Config.shade(col, 0.7)
    -- stands
    self:setColor(C.GRID)
    love.graphics.line(240, 182, 240, 272)
    love.graphics.line(398, 170, 398, 272)
    love.graphics.line(282, 156, 282, 200)
    love.graphics.line(262, 232, 262, 272)
    -- cymbals: crash (back left), ride (right), hats (left, opening on an open hat)
    cymbal(self, 282, 156, 26, -0.14, lightCol(fl.crash, 0.3), rim)
    cymbal(self, 398, 170, 32, 0.12, lightCol(fl.ride, 0.3), rim)
    local hatF = math_max(fl.hat or 0, fl.hat_open or 0, fl.pedal or 0)
    local open = (fl.hat_open or 0) > 0.1 and 5 or 2
    cymbal(self, 240, 182 - open, 22, 0, lightCol(hatF, 0.3), rim)
    cymbal(self, 240, 184, 22, 0, lightCol(hatF, 0.22), rim)
    -- rack tom and floor tom (percussion), behind the kick
    local pF = math_max(fl.perc1 or 0, fl.perc2 or 0)
    drum(self, 334, 188, 14, 5, 12, lightCol(pF, 0.22), rim)
    drum(self, 384, 214, 20, 6, 34, lightCol(pF, 0.22), rim)
    -- kick, front on, with its logo ring
    local kF = fl.kick or 0
    local kr = 34 + kF * 2
    self:setColor(lightCol(kF, 0.2))
    love.graphics.circle("fill", 320, 238, kr)
    self:setColor(rim)
    love.graphics.circle("line", 320, 238, kr)
    self:setColor(C.BG, 0.5)
    love.graphics.circle("fill", 320, 238, 19)
    self:setColor(kF > 0.2 and C.TEXT or Config.shade(col, 0.6))
    love.graphics.setFont(self.fontTiny)
    love.graphics.print("KICK", math_floor(320 - self.fontTiny:getWidth("KICK") * 0.5), 233)
    -- snare, in front, left of the kick
    local snF = math_max(fl.snare or 0, (fl.ghost or 0) * 0.6)
    drum(self, 262, 218, 20, 6, 14, lightCol(snF, 0.24), rim)
    -- the waveform strip with its slices
    local wv = waves(state, hits, brk.ticks)
    local x0, y0, w, h = 214, 282, 212, 18
    self:drawSunkenPanel(x0 - 2, y0 - 2, w + 4, h + 4)
    self:breaksSliceBands(x0, y0, w, h, lit, pend, col)
    self:breaksWave(wv.all, x0, y0 + h * 0.5, w, h - 3, "mid", col, state, lit)
    love.graphics.setFont(self.fontTiny)
    for i = 0, 7 do
        local lab = tostring(i + 1)
        self:setColor(i == lit and C.TEXT or (i == pend and col or C.DIM))
        love.graphics.print(lab, math_floor(x0 + (i + 0.5) * w / 8 - self.fontTiny:getWidth(lab) * 0.5), y0 + h + 2)
    end
    self:breaksPlayhead(state, x0, y0, w, h)
end

-- ---------------------------------------------------------------------------
-- DECK: the slice that plays as a big card (waveform + hits), its neighbours
-- as small cards, the eight slices as pips underneath
-- ---------------------------------------------------------------------------
local function sliceCard(self, wv, hits, total, i, x, y, w, h, col, state, big, lit, pend)
    local C = Config.COLORS
    local on = (i == lit)
    self:setColor(C.BG)
    love.graphics.rectangle("fill", x, y, w, h, 5, 5)
    self:setColor(on and col or (i == pend and C.TEXT or C.GRID), (i == pend) and pulse() or 1)
    love.graphics.setLineWidth((on or i == pend) and 1.6 or 1)
    love.graphics.rectangle("line", x, y, w, h, 5, 5)
    love.graphics.setLineWidth(1)
    local k0 = math_floor(i * WAVE_N / 8) + 1
    local n = WAVE_N / 8
    local wh = big and h * 0.5 or h * 0.62
    local wy = y + (big and 18 or 14) + wh * 0.5
    local bw = (w - 10) / n
    for k = 0, n - 1 do
        local a = 0.05 + wv.all[k0 + k] * 0.95
        local u = (i + (k + 0.5) / n) / 8
        local played = on and state.viewPos and u <= state.viewPos
        self:setColor(played and C.TEXT or col, (on or played) and 1 or 0.5)
        love.graphics.rectangle("fill", x + 5 + k * bw, wy - a * wh * 0.5, math_max(1, bw - 1), a * wh)
    end
    if big then
        local s0, s1 = i / 8 * total, (i + 1) / 8 * total
        for _, hh in ipairs(hits) do
            if hh.tick >= s0 and hh.tick < s1 then
                local vi = VOICE[hh.role] or 3
                local px = x + 5 + (hh.tick - s0) / (s1 - s0) * (w - 10)
                local py = y + h - 8 - (3 - vi) * 9
                self:setColor(col, 0.35 + 0.65 * hh.vel)
                love.graphics.circle("fill", px, py, (vi == 3) and 1.5 or 2.6)
            end
        end
        if on and state.viewPos then
            local px = x + 5 + (state.viewPos * 8 - i) * (w - 10)
            self:setColor(C.TEXT)
            love.graphics.line(px, y + 14, px, y + h - 3)
        end
        love.graphics.setFont(self.fontTiny)
        for vi = 1, 3 do
            self:setColor(C.DIM)
            love.graphics.print(VOICE_NAMES[vi]:sub(1, 1), x + w - 10, y + h - 13 - (3 - vi) * 9)
        end
    end
    love.graphics.setFont(big and self.fontSmall or self.fontTiny)
    self:setColor(on and C.TEXT or C.MUTED)
    love.graphics.print(tostring(i + 1), x + 5, y + 2)
end

local function drawDeck(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local wv = waves(state, hits, brk.ticks)
    local cur = lit or pend or 0
    local total = brk.ticks
    -- neighbours, then the big card on top
    sliceCard(self, wv, hits, total, (cur - 1) % 8, 212, 168, 44, 64, col, state, false, lit, pend)
    sliceCard(self, wv, hits, total, (cur + 1) % 8, 384, 168, 44, 64, col, state, false, lit, pend)
    sliceCard(self, wv, hits, total, cur, 266, 150, 108, 100, col, state, true, lit, pend)
    -- the eight slices as pips; the queued one ringed
    for i = 0, 7 do
        local px, py = 320 + (i - 3.5) * 16, 266
        if i == lit then
            self:drawStarGlint(px, py, 6, col, 1)
        else
            self:setColor(i == pend and C.TEXT or C.DIM, i == pend and pulse() or 1)
            love.graphics.circle(i == pend and "line" or "fill", px, py, i == pend and 4 or 2.5)
        end
    end
    self:breaksChips(def, state, brk, col, 280)
end

-- ---------------------------------------------------------------------------
-- STARS: each hit a star at its drum's height (kick low and big, snare in the
-- middle, tops high and small), joined voice by voice; the waveform a faint
-- horizon under them
-- ---------------------------------------------------------------------------
local function drawStars(self, def, state, track, col)
    local C = Config.COLORS
    local brk, hits, lit, pend, move = info(def, state, track)
    self:breaksHeader(state, brk, move, col, 98)
    local wv = waves(state, hits, brk.ticks)
    local x0, y0, w, h = 214, 158, 212, 112
    self:breaksSliceBands(x0, y0, w, h, lit, pend, col)
    self:breaksFlags(x0, y0 - 15, w, lit, pend, col)
    -- horizon: the waveform standing up from the floor, faint
    local bw = w / WAVE_N
    for k = 1, WAVE_N do
        local a = wv.all[k]
        self:setColor(Config.shade(col, 0.35), 0.9)
        love.graphics.rectangle("fill", x0 + (k - 1) * bw, y0 + h - a * 26, math_max(1, bw - 0.5), a * 26)
    end
    local ROW_Y = { y0 + h - 34, y0 + h * 0.42, y0 + 14 }
    local prev = {}
    for _, hh in ipairs(hits) do
        local vi = VOICE[hh.role] or 3
        local u = hh.tick / brk.ticks
        local px, py = x0 + u * w, ROW_Y[vi] - (hh.vel - 0.6) * 10
        if prev[vi] then
            self:setColor(col, 0.25)
            love.graphics.line(prev[vi][1], prev[vi][2], px, py)
        end
        prev[vi] = { px, py }
    end
    for _, hh in ipairs(hits) do
        local vi = VOICE[hh.role] or 3
        local u = hh.tick / brk.ticks
        local px, py = x0 + u * w, ROW_Y[vi] - (hh.vel - 0.6) * 10
        local inLit = lit and math_floor(u * 8) == lit
        local just = state.viewPos and u <= state.viewPos and u > state.viewPos - 0.03
        local size = (vi == 1 and 5.5 or (vi == 2 and 4.5 or 2.2)) * (0.6 + 0.5 * hh.vel)
        if just then
            self:drawStarGlint(px, py, size + 4, C.TEXT, 1)
        elseif vi == 3 then
            self:setColor(inLit and C.TEXT or col, 0.4 + 0.6 * hh.vel)
            love.graphics.circle("fill", px, py, size * 0.7)
        else
            self:fillStar(px, py, size, vi == 1 and 5 or 4, vi == 1 and 0.45 or 0.3, -90, inLit and C.TEXT or col)
        end
    end
    love.graphics.setFont(self.fontTiny)
    for vi = 1, 3 do
        self:setColor(voiceFlash(state, vi) > 0.2 and C.TEXT or C.DIM)
        love.graphics.print(VOICE_NAMES[vi], x0 + 2, math_floor(ROW_Y[vi] - 16))
    end
    self:breaksPlayhead(state, x0, y0, w, h)
    self:breaksChips(def, state, brk, col, 280)
end

Chrome.BREAKS_LOOKS = { STEMS = drawStems, SPLIT = drawSplit, ["WAVE+HITS"] = drawWaveHits,
                        KIT = drawKit, DECK = drawDeck, STARS = drawStars }

end
