-- ============================================================================
-- src/ui/chrome/tapedeck.lua — Region 3: Chord Strip & 4-Track Tape Deck
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- Consolidated deck layout (CHAMFER frame, DIVIDER header with integrated
-- divider meter, BAR playhead, star hits, STAR-RIBBON / STAR-THREAD held
-- notes). Surviving test switches in Chrome.mockOpt:
--   LANES  EVEN | SOFT | FOCUS
--   ROWS   CENTRE | BUTTON
--   INK    STAR-RIBBON | STAR-THREAD
--   BEND   TICKS | CARET | DOT | LINE
--   LIFE   OFF | ON | RING | GLOW
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")

local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin

return function(Chrome)

-- Held notes sit on one sub-row per button, ordered like the button diamond
Chrome.RIBBON_ROW = { X = -6, Y = -2, A = 2, B = 6 }
-- The four sub-rows, top to bottom, for an instrument's LANES
Chrome.LANE_ROW = { -6, -2, 2, 6 }

-- Where an event sits on its track's lane, as pixels from the lane's centre line
function Chrome:eventRow(def, ev)
    local lane = def.LANES and def.LANES[ev.action]
    if lane and self.LANE_ROW[lane] then return self.LANE_ROW[lane] end
    if (ev.len or 0) > 0 or ev.open or (self.mockOpt and self.mockOpt.ROWS == "BUTTON") then
        return self.RIBBON_ROW[ev.action] or 0
    end
    return 0
end

-- Geometry for the consolidated DIVIDER deck (active lane opens on SOFT/FOCUS)
function Chrome:deckGeom()
    local o = self.mockOpt or {}
    local dy = self:geom().deckDy        -- CORNERS: the deck sits higher, the floor under it
    local g = { div = 124, lx = 134, lw = 486, top = 381 + dy, bot = 469 + dy, dy = dy }
    local a = Looper.activeTrack
    local mode = (o.LANES == "FOCUS" or o.LANES == "SOFT") and a >= 1 and a <= 4 and o.LANES or nil
    local focus = mode and a or nil
    g.focus = focus
    local OPEN = (mode == "SOFT") and { 28, 1.4, 1.1 } or { 40, 2, 1.25 }
    local SHUT = (mode == "SOFT") and { 20, 0.9, 0.95 } or { 16, 0.5, 0.7 }
    local y = g.top
    g.lanes = {}
    for i = 1, 4 do
        local spec = focus and ((i == focus) and OPEN or SHUT) or { 22, 1, 1 }
        local h = spec[1]
        g.lanes[i] = { y = y, h = h, cy = y + h * 0.5, spread = spec[2], size = spec[3] }
        y = y + h
    end
    return g
end

-- ----------------------------------------------------------------------------
-- Marks (ribbons, threads, bends, star hits)
-- ----------------------------------------------------------------------------
function Chrome:drawRibbon(x, w, x0, x1, cy, col, lit, open, h)
    local C = Config.COLORS
    w = math_max(w, 3)
    h = h or 5
    local segs = { { x, math_min(w, x1 - x) } }
    if x + w > x1 then segs[#segs + 1] = { x0, x + w - x1 } end
    for _, sg in ipairs(segs) do
        local sx, sw = sg[1], math_max(sg[2], 1)
        self:setColor(col, lit and 0.35 or 0.18)
        love.graphics.rectangle("fill", sx, cy - h * 0.5, sw, h, 2, 2)
        self:setColor(col, lit and 1.0 or 0.75)
        love.graphics.rectangle("fill", sx, cy - 1, sw, 2, 1, 1)
    end
    self:setColor(lit and C.TEXT or col)
    love.graphics.circle("fill", x, cy, lit and 2.3 or 1.9)
    if open then
        local ex = x + w
        if ex > x1 then ex = x0 + (ex - x1) end
        local pulse = 0.6 + 0.4 * math_sin(love.timer.getTime() * 10)
        self:setColor(C.TEXT, pulse)
        love.graphics.circle("fill", ex, cy, 1.8)
    end
end

function Chrome:drawThread(x, w, x0, x1, cy, col, lit, open, s)
    local C = Config.COLORS
    w = math_max(w, 3)
    local segs = { { x, math_min(w, x1 - x) } }
    if x + w > x1 then segs[#segs + 1] = { x0, x + w - x1 } end
    for _, sg in ipairs(segs) do
        local sx, sw = sg[1], math_max(sg[2], 1)
        self:setColor(col, lit and 0.22 or 0.12)
        love.graphics.rectangle("fill", sx, cy - 2 * s, sw, 4 * s, 2, 2)
        self:setColor(col, lit and 1.0 or 0.8)
        love.graphics.setLineWidth(1.4)
        love.graphics.line(sx, cy, sx + sw, cy)
        love.graphics.setLineWidth(1)
    end
    local ex = x + w
    if ex > x1 then ex = x0 + (ex - x1) end
    if open then
        local pulse = 0.6 + 0.4 * math_sin(love.timer.getTime() * 10)
        self:setColor(C.TEXT, pulse)
        love.graphics.circle("fill", ex, cy, 1.6 * s)
    else
        self:setColor(col, lit and 1.0 or 0.8)
        love.graphics.circle("fill", ex, cy, 1.1 * s)
    end
    if lit then
        self:setColor(col, 0.3)
        love.graphics.circle("fill", x, cy, 3.6 * s)
    end
    self:drawStarGlint(x, cy, 3.6 * s, lit and C.TEXT or col, 1.0)
end

function Chrome:drawBendMarks(ev, x, x1, laneW, ey, col, s, loopTicks, style, age, len)
    local C = Config.COLORS
    local prevSemis = ev.semis or 0
    local bend = ev.bend
    for k, kf in ipairs(bend) do
        if kf.semis then
            local bx = x + kf.dt / loopTicks * laneW
            if bx > x1 then bx = bx - laneW end
            local up = kf.semis >= prevSemis
            prevSemis = kf.semis
            local d = up and -1 or 1
            local nextDt = (bend[k + 1] and bend[k + 1].dt) or len
            local on = age and age >= kf.dt and age < nextDt
            local my = ey + d * 4 * s
            if on then
                self:setColor(col, 0.35)
                love.graphics.circle("fill", bx, my, 3.6 * s)
                self:setColor(C.TEXT)
            else
                self:setColor(col, 0.6)
            end
            if style == "CARET" then
                local y0 = ey + d * 3 * s
                love.graphics.setLineWidth(on and 1.6 or 1.2)
                love.graphics.line(bx - 2.2 * s, y0, bx, y0 + d * 2.4 * s, bx + 2.2 * s, y0)
                love.graphics.setLineWidth(1)
            elseif style == "DOT" then
                love.graphics.circle("fill", bx, ey + d * 4.2 * s, (on and 1.5 or 1.2) * s)
            else
                love.graphics.setLineWidth(1.5)
                love.graphics.line(bx, ey + d, bx, ey + d * (1 + 4 * s))
                love.graphics.setLineWidth(1)
            end
        end
    end
end

function Chrome:drawBentRibbon(ev, x, w, x0, x1, cy, col, lit, open, s, loopTicks, laneW, thread, age, spread)
    local C = Config.COLORS
    local base = ev.semis or 0
    local amp = math_max(1.5, 3 * (spread or 1))
    local function off(semis) return -math_max(-amp, math_min(amp, (semis - base) * amp * 0.45)) end
    local ramp = 3 * s
    local pts = { { x, 0 } }
    local cur = 0
    for _, kf in ipairs(ev.bend) do
        if kf.semis then
            local bx = x + kf.dt / loopTicks * laneW
            if bx < x + w then
                local nv = off(kf.semis)
                pts[#pts + 1] = { bx, cur }
                pts[#pts + 1] = { math_min(bx + ramp, x + w), nv }
                cur = nv
            end
        end
    end
    pts[#pts + 1] = { x + w, cur }
    local runs, run = {}, {}
    for i, p in ipairs(pts) do
        if i > 1 then
            local q = pts[i - 1]
            if q[1] < x1 and p[1] > x1 then
                local t = (x1 - q[1]) / (p[1] - q[1])
                local yy = q[2] + (p[2] - q[2]) * t
                run[#run + 1] = x1; run[#run + 1] = cy + yy
                runs[#runs + 1] = run
                run = { x0, cy + yy }
            end
        end
        local px = (p[1] > x1) and (p[1] - laneW) or p[1]
        run[#run + 1] = px; run[#run + 1] = cy + p[2]
    end
    runs[#runs + 1] = run
    local bandW = (thread and 4 or 5) * s
    local bandA = thread and (lit and 0.22 or 0.12) or (lit and 0.35 or 0.18)
    local coreW = thread and 1.4 or 2
    local coreA = thread and (lit and 1.0 or 0.8) or (lit and 1.0 or 0.75)
    for _, r in ipairs(runs) do
        if #r >= 4 then
            self:setColor(col, bandA)
            love.graphics.setLineWidth(bandW)
            love.graphics.line(r)
            self:setColor(col, coreA)
            love.graphics.setLineWidth(coreW)
            love.graphics.line(r)
        end
    end
    love.graphics.setLineWidth(1)
    local ex = x + w
    if ex > x1 then ex = x0 + (ex - x1) end
    if open then
        local pulse = 0.6 + 0.4 * math_sin(love.timer.getTime() * 10)
        self:setColor(C.TEXT, pulse)
        love.graphics.circle("fill", ex, cy + cur, 1.8 * s)
    elseif thread then
        self:setColor(col, lit and 1.0 or 0.8)
        love.graphics.circle("fill", ex, cy + cur, 1.1 * s)
    end
    if age and age < w / laneW * loopTicks then
        local ax = x + age / loopTicks * laneW
        local ay = 0
        for i = 2, #pts do
            local q, p = pts[i - 1], pts[i]
            if ax >= q[1] and ax <= p[1] then
                ay = (p[1] > q[1]) and (q[2] + (p[2] - q[2]) * (ax - q[1]) / (p[1] - q[1])) or p[2]
            end
        end
        if ax > x1 then ax = ax - laneW end
        self:setColor(col, 0.35)
        love.graphics.circle("fill", ax, cy + ay, 3.4 * s)
        self:setColor(C.TEXT)
        love.graphics.circle("fill", ax, cy + ay, 1.5 * s)
    end
end

function Chrome:drawHitStar(x, y, vel, col, s, chance, muted)
    local C = Config.COLORS
    local r = (2.4 + vel * 3.0) * s
    if chance then
        self:setColor(col, 0.85)
        love.graphics.setLineWidth(1.1)
        local q = r * 0.75
        love.graphics.polygon("line", x, y - q, x + q, y, x, y + q, x - q, y)
        love.graphics.setLineWidth(1)
        return
    end
    self:setColor(col, 0.14)
    love.graphics.circle("fill", x, y, r * 0.9)
    self:drawStarGlint(x, y, r, col, vel < 0.5 and 0.6 or 0.95)
    if vel >= 0.88 and not muted then
        self:setColor(C.TEXT)
        love.graphics.circle("fill", x, y, math_max(1.1, r * 0.26))
    end
end

-- ----------------------------------------------------------------------------
-- Track header (DIVIDER style, with Song mode pending-mute dashed indicator)
-- ----------------------------------------------------------------------------
local function drawDeckHeader(self, t, L, g, isSel, col, track, grid, SongM)
    local C = Config.COLORS
    local cy = L.cy
    if isSel then
        self:setColor(Config.shade(col, 0.24))
        love.graphics.rectangle("fill", 12, L.y + 1, g.div - 16, L.h - 2, 3, 3)
        self:setColor(col)
        love.graphics.rectangle("fill", 12, L.y + 3, 2, L.h - 6, 1, 1)
        self:drawStarGlint(20, cy, 4.5, col, 1.0)
    else
        self:drawDiamond(20, cy, 2.0, track.muted and C.DIM or col)
    end
    local fs = (L.h >= 20) and self.fontSmall or self.fontTiny
    love.graphics.setFont(fs)
    self:setColor(track.muted and C.DIM or (isSel and C.TEXT or C.MUTED))
    love.graphics.print(string.format("%d %s", t, track.shortName or "TRK"), 29, math_floor(cy - self:lineHeight(fs) * 0.5))
    love.graphics.setFont(self.fontTiny)
    local gy = math_floor(cy - self:lineHeight(self.fontTiny) * 0.5)
    local pending = SongM and SongM.pendingMutes and SongM.pendingMutes[t]
    if pending ~= nil then
        local ts = math_min(14, L.h - 4)
        local ty = math_floor(cy - ts * 0.5)
        self:setColor(pending and C.RED or col)
        self:dashedRect(g.div - 19, ty, 14, ts)
        if track.muted then
            self:setColor(C.RED)
            love.graphics.print("M", g.div - 15, gy)
        end
    elseif track.muted then
        local ts = math_min(14, L.h - 4)
        self:drawTag(g.div - 19, math_floor(cy - ts * 0.5), 14, ts, "M", C.RED, C.RED, C.BG, self.fontTiny)
    else
        self:setColor((grid.id ~= "FREE") and col or C.DIM)
        love.graphics.print(grid.label, g.div - 6 - self.fontTiny:getWidth(grid.label), gy)
    end
end

-- ----------------------------------------------------------------------------
-- Main Tape Deck renderer
-- ----------------------------------------------------------------------------
function Chrome:drawTapeDeck()
    local C = Config.COLORS
    local o = self.mockOpt or {}
    local g = self:deckGeom()
    local lx, lw = g.lx, g.lw
    local ink = o.INK or "STAR-RIBBON"
    local life = (o.LIFE or "ON") ~= "OFF"
    local totalSixteenths = Looper:getTotalSixteenths()
    local loopTicks = Looper:getLoopTicks()
    local laneW = lw - 4
    local SongM = package.loaded["src.song"]
    local isRec = (Modes.current == "REC_LATCH" or Modes.current == "REC_HOLD") or (SongM and SongM.recording)
    local playCol = isRec and C.RED or C.TEXT

    -- Chord Strip above the deck + CHAMFER frame
    self:drawLaneStrip(lx, lw, { hdr = g.div })
    self:setColor(C.PANEL)
    love.graphics.polygon("fill", self.mockChamfer(8, 376 + g.dy, 624, 98, 7))
    self:setColor(C.GRID)
    love.graphics.polygon("line", self.mockChamfer(8.5, 376.5 + g.dy, 623, 97, 7))
    love.graphics.line(g.div, g.top, g.div, g.bot)

    -- Bar shading and beat/bar grid
    local bars = math_max(1, math_floor(totalSixteenths / 16))
    local barW = lw / bars
    for b = 2, bars, 2 do
        self:setColor(C.TEXT, 0.035)
        love.graphics.rectangle("fill", lx + (b - 1) * barW, g.top, barW, g.bot - g.top)
    end
    for s = 0, totalSixteenths, 4 do
        local sx = lx + (s / totalSixteenths) * lw
        local isBar = (s % 16 == 0)
        self:setColor(isBar and C.DIM or C.GRID, isBar and 0.9 or 0.55)
        love.graphics.line(sx, g.top + 2, sx, g.bot - 2)
        if isBar then
            self:drawDiamond(sx, g.top, 2.0, C.MUTED)
            self:drawDiamond(sx, g.bot, 2.0, C.MUTED)
        end
    end

    -- Loop wrap shimmer
    if life and Looper.playing and Looper.phase < 0.05 then
        local a = 1 - Looper.phase / 0.05
        self:setColor(C.TEXT, 0.05 * a)
        love.graphics.rectangle("fill", lx, g.top, lw, g.bot - g.top)
    end

    for t = 1, 4 do
        local L = g.lanes[t]
        local cy = L.cy
        local isSel = (Looper.activeTrack == t)
        local tColor = self:trackColor(t)
        local track = Looper.tracks[t]
        local grid = Looper:getTrackGrid(t)
        local meter = Synth.meters[t]
        local peak = math_min(1.0, meter and meter.level or 0)

        drawDeckHeader(self, t, L, g, isSel, tColor, track, grid, SongM)

        -- Lane backdrop & guide line(s)
        if isSel then
            self:setColor(Config.shade(tColor, 0.12))
            love.graphics.rectangle("fill", lx - 2, L.y + 1, lw + 4, L.h - 2, 3, 3)
            if life and isRec then
                self:setColor(C.RED, 0.75)
                love.graphics.rectangle("line", lx - 2, L.y + 1, lw + 4, L.h - 2, 3, 3)
            end
        end
        local col = track.muted and C.DIM or tColor
        if o.ROWS == "BUTTON" and L.spread >= 2 then
            for _, r in ipairs(self.LANE_ROW) do
                self:setColor(Config.shade(tColor, 0.32))
                love.graphics.line(lx, cy + r * L.spread, lx + lw, cy + r * L.spread)
            end
        else
            self:setColor(Config.shade(tColor, isSel and 0.5 or 0.3))
            love.graphics.line(lx, cy, lx + lw, cy)
        end
        local endR = (isSel and 2.8 or 2.2) * math_min(1, L.size)
        self:drawDiamond(lx, cy, endR, tColor)
        self:drawDiamond(lx + lw, cy, endR, tColor)

        -- Events
        local def = Instruments:getDefinition(track.instrumentId)
        local s = L.size
        for _, ev in ipairs(track.events) do
            local x = lx + Looper:evPhase(ev) * laneW
            local len = ev.len or 0
            if ev.open then len = (Looper.tick - ev.tick) % loopTicks end
            local ey = cy + self:eventRow(def, ev) * L.spread
            if len > 0 or ev.open then
                local lit = track.sounding[ev] or ev.open
                local w = len / loopTicks * laneW
                local age
                if Looper.playing and not track.muted then
                    local a = (Looper.tick - ev.tick) % loopTicks
                    if a < len then age = a end
                end
                local bentLine = ev.bend and o.BEND == "LINE"
                local isThread = (ink == "STAR-THREAD")
                if bentLine then
                    self:drawBentRibbon(ev, x, w, lx, lx + laneW, ey, col, lit, ev.open, s, loopTicks, laneW,
                        isThread, age, L.spread)
                elseif isThread then
                    self:drawThread(x, w, lx, lx + laneW, ey, col, lit, ev.open, s)
                else
                    self:drawRibbon(x, w, lx, lx + laneW, ey, col, lit, ev.open, math_max(3, 5 * s))
                end
                if not isThread or bentLine then
                    if lit then
                        self:setColor(col, 0.3)
                        love.graphics.circle("fill", x, ey, 3.8 * s)
                    end
                    self:drawStarGlint(x, ey, (isThread and 3.6 or 3.8) * s, lit and C.TEXT or col, 1.0)
                end
                if ev.bend and not bentLine then
                    self:drawBendMarks(ev, x, lx + laneW, laneW, ey, col, s, loopTicks, o.BEND, age, len)
                end
            else
                self:drawHitStar(x, ey, ev.vel or 0.85, col, s, ev.chance, track.muted)
            end

            -- LIFE animation as playhead passes
            if life and Looper.playing and not track.muted and not ev.open then
                local age = (Looper.tick - ev.tick) % loopTicks
                local span = Looper.PPQN * ((o.LIFE == "RING") and 0.75 or 0.5)
                if age < span then
                    local f = 1 - age / span
                    if o.LIFE == "RING" then
                        self:setColor(col, 0.9 * f)
                        love.graphics.setLineWidth(1.2)
                        love.graphics.circle("line", x, ey, (3 + 9 * (1 - f)) * s)
                        love.graphics.setLineWidth(1)
                        self:setColor(C.TEXT, 0.9 * f)
                        love.graphics.circle("fill", x, ey, 1.6 * s)
                    elseif o.LIFE == "GLOW" then
                        self:setColor(col, 0.16 * f)
                        love.graphics.rectangle("fill", x - 7, L.y + 1, 14, L.h - 2, 3, 3)
                        self:setColor(col, 0.3 * f)
                        love.graphics.rectangle("fill", x - 3, L.y + 1, 6, L.h - 2, 2, 2)
                        self:setColor(C.TEXT, 0.95 * f)
                        love.graphics.circle("fill", x, ey, 1.8 * s)
                    else
                        self:setColor(col, 0.22 * f)
                        love.graphics.circle("fill", x, ey, (3 + 3 * f) * s)
                        self:drawStarGlint(x, ey, (4 + 4 * f) * s, C.TEXT, 0.8 * f)
                    end
                end
            end
        end

        -- Level meter in the header divider
        local top, bot = L.y + 2, L.y + L.h - 2
        local mh = math_floor((bot - top) * peak)
        if mh > 0 then
            self:setColor(col)
            love.graphics.setLineWidth(2)
            love.graphics.line(g.div, bot - mh, g.div, bot)
            love.graphics.setLineWidth(1)
            self:drawDiamond(g.div, bot - mh, 2.0, col)
        end
    end

    -- BAR playhead
    local px = lx + Looper.phase * lw
    local y0 = 380 + g.dy
    local wakeW = math_min(14, px - lx)
    if wakeW > 1 then
        self:setColor(playCol, 0.08)
        love.graphics.rectangle("fill", px - wakeW, g.top, wakeW, g.bot - g.top)
        self:setColor(playCol, 0.14)
        love.graphics.rectangle("fill", px - wakeW * 0.45, g.top, wakeW * 0.45, g.bot - g.top)
    end
    self:setColor(playCol)
    love.graphics.setLineWidth(1.5)
    love.graphics.line(px, y0, px, 471 + g.dy)
    love.graphics.setLineWidth(1)
    self:drawStarGlint(px, y0, 6.0, playCol, 1.0)
    self:drawStarGlint(px, 471 + g.dy, 5.0, playCol, 0.9)
    self:drawDiamond(px, y0, 2.5, C.TEXT)

    -- Dim the deck while a settings page has focus
    local mode = Modes.current or "NORMAL"
    if mode == "TRACK" or mode == "TRANSPORT" or mode == "MIX" then
        local ly = self:geom().laneY
        self:setColor(C.BG, 0.55)
        love.graphics.rectangle("fill", 7, ly - 1, 626, 476 + g.dy - ly)
    end
end

-- ============================================================================
-- THE CHORD STRIP: track C's whole lane at once, above the tape deck
-- ============================================================================
function Chrome:drawLaneStrip(lx, lw, opt)
    local Song = package.loaded["src.song"]
    if Song and Song:isOn() then return self:drawSongStrip(lx, lw) end
    local hdr = opt and opt.hdr or 124
    local lane = Looper:getLane()
    if not lane then return end
    local C = Config.COLORS
    local def = Instruments:getDefinition("lane")
    local col = self:trackColor(Looper.LANE)
    local isSel = (Looper.activeTrack == Looper.LANE)
    local G = self:geom()
    local y, h = G.laneY, G.laneH
    local cy = y + h * 0.5
    local tall = h >= 20                  -- CORNERS: a taller strip, bigger words

    self:setColor(C.BG)
    love.graphics.rectangle("fill", 8, y, 624, h, 4, 4)
    self:setColor(isSel and Config.shade(col, 0.85) or C.GRID)
    love.graphics.rectangle("line", 8, y, 624, h, 4, 4)

    if isSel then
        self:setColor(Config.shade(col, 0.24))
        love.graphics.rectangle("fill", 11, y + 2, hdr - 14, h - 4, 3, 3)
        if tall then
            self:setColor(col)
            love.graphics.rectangle("fill", 12, y + 4, 2, h - 8, 1, 1)
        end
        self:drawStarGlint(tall and 20 or 19, cy, tall and 4.5 or 4.0, col, 1.0)
    else
        self:drawDiamond(tall and 20 or 19, cy, 2.0, col)
    end
    local fh = self:lineHeight(self.fontTiny)
    local ty = math_floor(cy - fh * 0.5)
    if tall then
        local f = self.fontSmall
        local nty = math_floor(cy - self:lineHeight(f) * 0.5)
        love.graphics.setFont(f)
        self:setColor(isSel and C.TEXT or Config.shade(col, 0.8))
        love.graphics.print("C CHORDS", 29, nty)
        self:setColor(col)
        self:printBold(Looper:getLaneBars() .. "B", 29 + f:getWidth("C CHORDS") + 6, nty)
    else
        love.graphics.setFont(self.fontTiny)
        self:setColor(isSel and C.TEXT or Config.shade(col, 0.8))
        love.graphics.print("C CHORDS", 28, ty)
        self:setColor(col)
        love.graphics.print(Looper:getLaneBars() .. "B", 81, ty)
    end
    love.graphics.setFont(self.fontTiny)
    local laneT, loopT = Looper:getLaneTicks(), Looper:getLoopTicks()
    local passes = math.max(1, math_floor(laneT / loopT))
    local pass = (Looper.pass % passes) + 1
    if passes > 4 then
        local txt = pass .. "/" .. passes
        self:setColor(col)
        love.graphics.print(txt, hdr - 5 - self.fontTiny:getWidth(txt), ty)
    elseif passes > 1 then
        for i = 1, passes do
            local px = hdr - 5 - (passes - i) * 6 - 4
            self:setColor(i == pass and col or C.DIM)
            love.graphics.rectangle("fill", px, cy - 2, 4, 4, 1, 1)
        end
    end
    self:setColor(C.GRID)
    love.graphics.line(hdr, y + 3, hdr, y + h - 3)

    local spans = def:spans(lane.state, lane)
    local nowPos = Looper:lanePos() / laneT
    if #spans == 0 and tall then
        -- CORNERS: plain words, from the left
        local f = self.fontTiny
        local a, b = "NO CHORDS YET", "PLAYING IN " .. Theory:getKeyLabel()
        local x = lx + 2
        self:setColor(C.MUTED)
        love.graphics.print(a, x, ty)
        x = x + f:getWidth(a) + 8
        self:drawDiamond(x, cy, 1.4, C.DIM)
        self:setColor(C.MUTED, 0.75)
        love.graphics.print(b, x + 8, ty)
    elseif #spans == 0 then
        local msg = "EMPTY  -  PLAYS IN " .. Theory:getKeyLabel() .. "  (SELECT TO ADD)"
        self:setColor(C.MUTED, 0.65)
        love.graphics.print(msg, math_floor(lx + (lw - self.fontTiny:getWidth(msg)) * 0.5), ty)
    else
        local carry = nowPos < spans[1].from
        local namesOnly = Looper:getLaneBars() >= 16
        for i, sp in ipairs(spans) do
            local x0, x1 = lx + sp.from * lw, lx + sp.to * lw
            local w = x1 - x0
            local now = (nowPos >= sp.from and nowPos < sp.to) or (carry and i == #spans)
            self:setColor(col, now and 0.34 or 0.10)
            love.graphics.rectangle("fill", x0 + 0.5, y + 2, math_max(1, w - 1), h - 4, 2, 2)
            self:setColor(col, 0.35)
            love.graphics.rectangle("line", x0 + 0.5, y + 2, math_max(1, w - 1), h - 4, 2, 2)
            local name = Theory:chordName(sp.chord)
            local label = namesOnly and name or (name .. " " .. def:numeral(sp.chord))
            -- a tall strip has room for the bigger words where they fit
            local f = (tall and self.fontSmall:getWidth(label) <= w - 6) and self.fontSmall or self.fontTiny
            if f:getWidth(label) > w - 4 then label = name end
            if f:getWidth(label) <= w - 4 then
                love.graphics.setFont(f)
                self:setColor(now and C.TEXT or col)
                love.graphics.print(label, math_floor(x0 + (tall and 4 or 3)), math_floor(cy - self:lineHeight(f) * 0.5))
                love.graphics.setFont(self.fontTiny)
            end
        end
    end

    local o = lane.state.override
    if o and Looper.playing then
        local ox = lx + Looper:lanePos(o.start) / laneT * lw
        local ow = math_min(o.len / laneT * lw, lx + lw - ox)
        self:setColor(C.TEXT, 0.7)
        self:dashedRect(ox, y + 1, ow, h - 2)
    end

    if laneT > loopT and #spans > 0 then
        local wpos = (Looper.pass * loopT) % laneT
        local wx = lx + wpos / laneT * lw
        local ww = loopT / laneT * lw
        self:setColor(C.TEXT, 0.7)
        love.graphics.setLineWidth(1.2)
        love.graphics.rectangle("line", wx - 1, y + 1, ww + 2, h - 2, 3, 3)
        love.graphics.setLineWidth(1)
    end

    if #spans > 0 then
        local px = lx + nowPos * lw
        self:setColor(C.TEXT)
        love.graphics.setLineWidth(1.5)
        love.graphics.line(px, y + 1, px, y + h - 1)
        love.graphics.setLineWidth(1)
    end
end

function Chrome:dashedRect(x, y, w, h)
    local dash = 3
    local function seg(x1, y1, x2, y2)
        local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
        local n = math_floor(len / (dash * 2))
        for i = 0, n do
            local a, b = (i * 2 * dash) / len, math_min(1, (i * 2 + 1) * dash / len)
            if a < 1 then love.graphics.line(x1 + (x2 - x1) * a, y1 + (y2 - y1) * a, x1 + (x2 - x1) * b, y1 + (y2 - y1) * b) end
        end
    end
    seg(x, y, x + w, y); seg(x + w, y, x + w, y + h); seg(x + w, y + h, x, y + h); seg(x, y + h, x, y)
end

end
