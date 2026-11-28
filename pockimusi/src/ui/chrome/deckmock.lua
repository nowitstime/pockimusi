-- ============================================================================
-- src/ui/chrome/deckmock.lua — Tape deck style tests (menu: TEST: TAPE DECK)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- Seven switches, each one idea, so they can be mixed and compared on device:
--   LANES    EVEN | FOCUS        the selected lane opens up, the others thin out
--   ROWS     CENTRE | BUTTON     hits on their button's row, like held notes
--   INK      CLASSIC | STARS     dots and ribbons, or stars and comets
--   HEADER   FULL | SLIM         slim headers give the lanes more width
--   RIM      OFF | SCALE         one frame with the chords, a graduated edge,
--                               chord changes guided down through the lanes
--   PLAYHEAD BAR | MERIDIAN      the bright bar, or a thin line with a sun
--   LIFE     OFF | ON            notes flare as they play, a record edge
-- With every switch at its first value the original drawTapeDeck runs.
-- ============================================================================

local Config      = require("src.config")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")

local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_cos   = math.cos
local math_sin   = math.sin
local math_pi    = math.pi

return function(Chrome)

local DEFAULTS = { LANES = "EVEN", ROWS = "CENTRE", INK = "CLASSIC", HEADER = "FULL",
                   RIM = "OFF", PLAYHEAD = "BAR", LIFE = "OFF" }

function Chrome:deckMockOn()
    local o = self.mockOpt
    if not o then return false end
    for k, v in pairs(DEFAULTS) do
        if o[k] and o[k] ~= v then return true end
    end
    return false
end

-- Where everything goes, for the switches as they are now
function Chrome:deckGeom()
    local o = self.mockOpt
    local g = {}
    g.slim  = (o.HEADER == "SLIM")
    g.rim   = (o.RIM == "SCALE")
    g.div   = g.slim and 84 or 136
    g.lx    = g.slim and 94 or 148
    g.lw    = (g.slim and 620 or 604) - g.lx
    g.top, g.bot = 381, 469
    local a = Looper.activeTrack
    local focus = (o.LANES == "FOCUS") and a >= 1 and a <= 4 and a or nil
    g.focus = focus
    local y = g.top
    g.lanes = {}
    for i = 1, 4 do
        local h = focus and ((i == focus) and 40 or 16) or 22
        g.lanes[i] = {
            y = y, h = h, cy = y + h * 0.5,
            -- how far apart the button rows sit, and how big the marks are
            spread = focus and ((i == focus) and 2 or 0.5) or 1,
            size   = focus and ((i == focus) and 1.25 or 0.7) or 1,
        }
        y = y + h
    end
    return g
end

-- Pixels from the lane centre for an event, before the lane's spread
function Chrome:deckRow(def, ev)
    local lane = def.LANES and def.LANES[ev.action]
    if lane and self.LANE_ROW[lane] then return self.LANE_ROW[lane] end
    if (ev.len or 0) > 0 or ev.open or self.mockOpt.ROWS == "BUTTON" then
        return self.RIBBON_ROW[ev.action] or 0
    end
    return 0
end

-- ----------------------------------------------------------------------------
-- Marks
-- ----------------------------------------------------------------------------

-- A filled trapezoid from xa to xb, half-height ha at xa narrowing to hb
local function trap(xa, xb, cy, ha, hb)
    if xb - xa < 0.5 then return end
    love.graphics.polygon("fill", xa, cy - ha, xb, cy - hb, xb, cy + hb, xa, cy + ha)
end

-- A comet for a held note: a star at its start, a bright head that tapers
-- into a steady trail for the rest of the note. Wraps from the lane end (x1)
-- back to its start (x0).
function Chrome:drawComet(x, w, x0, x1, cy, col, lit, open, s)
    local C = Config.COLORS
    w = math_max(w, 4)
    local laneW = x1 - x0
    local function band(a, b, ha, hb)
        if a >= x1 then trap(a - laneW, b - laneW, cy, ha, hb)
        elseif b > x1 then
            local hm = ha + (hb - ha) * (x1 - a) / (b - a)
            trap(a, x1, cy, ha, hm); trap(x0, b - laneW, cy, hm, hb)
        else trap(a, b, cy, ha, hb) end
    end
    -- the trail: the whole note, thin and steady
    local th = 1.4 * s
    self:setColor(col, lit and 0.75 or 0.5)
    band(x, x + w, th, th)
    -- the head: wide at the start, tapering into the trail
    local hw = math_min(w, 14 * s)
    self:setColor(col, lit and 0.55 or 0.32)
    band(x, x + hw, 3.0 * s, th)
    -- core line through the head
    self:setColor(lit and C.TEXT or col, 0.9)
    love.graphics.line(x, cy, math_min(x + hw, x1), cy)
    if lit then
        self:setColor(col, 0.3)
        love.graphics.circle("fill", x, cy, 3.8 * s)
    end
    self:drawStarGlint(x, cy, 3.4 * s, lit and C.TEXT or col, 1.0)
    -- the end: a small cap so the length reads
    local ex = x + w
    if ex > x1 then ex = x0 + (ex - x1) end
    if open then
        local pulse = 0.6 + 0.4 * math_sin(love.timer.getTime() * 10)
        self:setColor(C.TEXT, pulse)
        love.graphics.circle("fill", ex, cy, 1.6 * s)
    else
        self:setColor(col, lit and 0.9 or 0.6)
        love.graphics.line(ex, cy - th - 0.5, ex, cy + th + 0.5)
    end
end

-- A bend as a pitch line over the note: up for a glide up, down for down
function Chrome:drawBendLine(ev, x, x0, x1, cy, col, lit, s, loopTicks, laneW)
    local base = ev.semis or 0
    local prev = base
    local pts = { x, cy }
    local px = x
    for _, kf in ipairs(ev.bend) do
        if kf.semis then
            local bx = x + kf.dt / loopTicks * laneW
            if bx > x1 then break end           -- (a wrapping bend keeps to the first part)
            local off = math_max(-5 * s, math_min(5 * s, (kf.semis - base) * 1.6 * s))
            pts[#pts + 1] = bx; pts[#pts + 1] = cy - off
            prev, px = kf.semis, bx
        end
    end
    if #pts >= 4 then
        self:setColor(lit and Config.COLORS.TEXT or col, 0.95)
        love.graphics.setLineWidth(1.3)
        love.graphics.line(pts)
        love.graphics.setLineWidth(1)
        love.graphics.circle("fill", pts[#pts - 1], pts[#pts], 1.3 * s)
    end
end

-- A hit as a star: size from velocity; chance hits hollow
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

-- The original marks, sized for the lane
function Chrome:drawHitClassic(x, y, vel, col, s, chance, muted)
    local C = Config.COLORS
    if chance then
        self:setColor(col, 0.9)
        love.graphics.setLineWidth(1.3)
        love.graphics.circle("line", x, y, (2.2 + vel * 1.4) * s)
        love.graphics.setLineWidth(1)
    elseif vel >= 0.88 and not muted then
        self:drawStarGlint(x, y, 5.5 * s, col, 0.95)
        self:setColor(C.TEXT)
        love.graphics.circle("fill", x, y, 1.8 * s)
    else
        local radius = (2.0 + vel * 1.6) * s
        self:setColor(col, 0.22)
        love.graphics.circle("fill", x, y, radius + 1.5 * s)
        self:setColor(col)
        love.graphics.circle("fill", x, y, radius)
    end
end

-- ----------------------------------------------------------------------------
-- Headers
-- ----------------------------------------------------------------------------

-- The selected header: a pill with an accent stripe, like the top bar's track
function Chrome:deckSelPill(x, y, w, h, col)
    self:setColor(Config.shade(col, 0.24))
    love.graphics.rectangle("fill", x, y, w, h, 3, 3)
    self:setColor(col)
    love.graphics.rectangle("fill", x, y + 2, 2, h - 4, 1, 1)
end

function Chrome:deckHeaderFull(t, L, g, isSel, col, track, grid)
    local C = Config.COLORS
    local ry, h, cy = L.y + 1, L.h - 2, L.cy
    if isSel then
        self:deckSelPill(12, ry, 120, h, col)
        self:drawStarGlint(19, cy, 4.5, col, 1.0)
    else
        self:drawDiamond(19, cy, 2.0, track.muted and C.DIM or col)
    end
    local fs = (L.h >= 20) and self.fontSmall or self.fontTiny
    local fh = self:lineHeight(fs)
    love.graphics.setFont(fs)
    self:setColor(isSel and C.TEXT or C.MUTED)
    love.graphics.print(string.format("%d %s", t, track.shortName or "TRK"), 28, math_floor(cy - fh * 0.5))
    love.graphics.setFont(self.fontTiny)
    self:setColor((grid.id ~= "FREE") and col or C.DIM)
    love.graphics.print(grid.label, 84, math_floor(cy - self:lineHeight(self.fontTiny) * 0.5))
    local ts = math_min(16, L.h - 4)
    local tx, ty = 113, math_floor(cy - ts * 0.5)
    if track.muted then
        self:drawTag(tx, ty, 16, ts, "M", C.RED, C.RED, C.BG, self.fontTiny)
    else
        self:drawTag(tx, ty, 16, ts, "", C.GRID, C.PANEL_HI, col, self.fontTiny)
        self:drawDiamond(121, cy, 2.4, col)
    end
end

-- Slim: the star (its glow is the level meter), the name, a comb when the
-- track snaps to a grid. Muted: hollow star, name struck through in red.
-- The open lane in FOCUS gets a second line: track number and grid.
function Chrome:deckHeaderSlim(t, L, g, isSel, col, track, grid, peak)
    local C = Config.COLORS
    local cy = L.cy
    if isSel then self:deckSelPill(12, L.y + 1, g.div - 16, L.h - 2, col) end
    if peak > 0.02 and not track.muted then
        self:setColor(col, 0.10 + 0.22 * peak)
        love.graphics.circle("fill", 20, (L.h >= 34) and (cy - 6) or cy, 3 + peak * 5)
    end
    local two = (L.h >= 34)
    local ny = two and (cy - 6) or cy
    if track.muted then
        self:setColor(C.RED, 0.9)
        love.graphics.polygon("line", 20, ny - 3, 23, ny, 20, ny + 3, 17, ny)
    elseif isSel then
        self:drawStarGlint(20, ny, 4.5, col, 1.0)
    else
        self:drawDiamond(20, ny, 2.2, col)
    end
    local fs = (L.h >= 20) and self.fontSmall or self.fontTiny
    local fh = self:lineHeight(fs)
    love.graphics.setFont(fs)
    local name = track.shortName or "TRK"
    self:setColor(track.muted and C.DIM or (isSel and C.TEXT or C.MUTED))
    love.graphics.print(name, 29, math_floor(ny - fh * 0.5))
    local nw = fs:getWidth(name)
    if track.muted then
        self:setColor(C.RED, 0.85)
        love.graphics.line(28, ny + 0.5, 30 + nw, ny + 0.5)
    end
    if two then
        love.graphics.setFont(self.fontTiny)
        local sub = t .. "  " .. grid.label
        self:setColor((grid.id ~= "FREE") and col or C.MUTED)
        love.graphics.print(sub, 29, math_floor(cy + 7 - self:lineHeight(self.fontTiny) * 0.5))
    elseif grid.id ~= "FREE" then
        -- a little comb: snaps to a grid
        local gx = math_min(g.div - 10, 32 + nw)
        self:setColor(col, isSel and 0.9 or 0.6)
        for k = 0, 2 do love.graphics.line(gx + k * 3, ny + 2.5, gx + k * 3, ny - 0.5) end
        love.graphics.line(gx - 0.5, ny + 2.5, gx + 6.5, ny + 2.5)
    end
end

-- ----------------------------------------------------------------------------
-- The deck
-- ----------------------------------------------------------------------------

function Chrome:drawTapeDeckMock()
    local C = Config.COLORS
    local o = self.mockOpt
    local g = self:deckGeom()
    local lx, lw = g.lx, g.lw
    local stars = (o.INK == "STARS")
    local life = (o.LIFE == "ON")
    local meridian = (o.PLAYHEAD == "MERIDIAN")
    local totalSixteenths = Looper:getTotalSixteenths()
    local loopTicks = Looper:getLoopTicks()
    local laneW = lw - 4
    local SongM = package.loaded["src.song"]
    local isRec = (Modes.current == "REC_LATCH" or Modes.current == "REC_HOLD") or (SongM and SongM.recording)
    local playCol = isRec and C.RED or C.TEXT

    -- Frame (with RIM, one frame around the chords and the lanes)
    if g.rim then
        self:drawFrame(8, 356, 624, 118, C.GRID, 1)
        self:drawLaneStrip(lx, lw, { hdr = g.div, merged = true })
        self:setColor(C.GRID)
        love.graphics.line(12, 374.5, 628, 374.5)
    else
        self:drawLaneStrip(lx, lw, { hdr = g.div })
        self:drawFrame(8, 376, 624, 98, C.GRID, 1)
    end
    self:setColor(C.GRID)
    love.graphics.line(g.div, g.top, g.div, g.bot)

    -- Bar shading and the grid, kept quiet: the notes come first
    local bars = math_max(1, math_floor(totalSixteenths / 16))
    local barW = lw / bars
    for b = 2, bars, 2 do
        self:setColor(C.TEXT, 0.03)
        love.graphics.rectangle("fill", lx + (b - 1) * barW, g.top, barW, g.bot - g.top)
    end
    for s = 0, totalSixteenths, 4 do
        local sx = lx + (s / totalSixteenths) * lw
        local isBar = (s % 16 == 0)
        self:setColor(isBar and C.DIM or C.GRID, isBar and 0.7 or 0.35)
        love.graphics.line(sx, g.top + 2, sx, g.bot - 2)
        if isBar and not g.rim then
            self:drawDiamond(sx, g.top, 2.0, C.MUTED)
            self:drawDiamond(sx, g.bot, 2.0, C.MUTED)
        end
    end

    -- RIM: a graduated edge under the chords, lit through the bar playing now
    if g.rim then
        local stepPx = lw / totalSixteenths
        local nowStep = Looper.phase * totalSixteenths
        local barStart = math_floor(nowStep / 16) * 16
        for s = 0, totalSixteenths do
            local sx = lx + s * stepPx
            local isBar, isBeat = (s % 16 == 0), (s % 4 == 0)
            if isBar or isBeat or stepPx >= 5 then
                local len = isBar and 5 or (isBeat and 3 or 1.5)
                local lit = Looper.playing and s >= barStart and s <= nowStep
                if lit then
                    self:setColor(playCol, isBar and 0.95 or 0.7)
                else
                    self:setColor(isBar and C.MUTED or (isBeat and C.DIM or C.GRID), isBar and 0.9 or 0.8)
                end
                love.graphics.line(sx, 375, sx, 375 + len)
                if isBeat and not isBar then love.graphics.line(sx, g.bot + 3, sx, g.bot + 1) end
            end
            if isBar then self:drawDiamond(sx, g.bot + 1.5, 1.8, C.MUTED) end
        end
        -- chord changes, guided down through the lanes (this pass only)
        local lane = Looper:getLane()
        local SongOn = SongM and SongM.isOn and SongM:isOn()
        if lane and not SongOn then
            local def = Instruments:getDefinition("lane")
            local spans = def:spans(lane.state, lane)
            local laneT = Looper:getLaneTicks()
            local wpos = (laneT > loopTicks) and ((Looper.pass * loopTicks) % laneT) or 0
            local ccol = self:trackColor(Looper.LANE)
            for _, sp in ipairs(spans) do
                local t = sp.from * laneT - wpos
                if t > 1 and t < loopTicks - 1 then
                    local x = lx + t / loopTicks * lw
                    self:setColor(ccol, 0.28)
                    for yy = g.top + 1, g.bot - 3, 4 do love.graphics.line(x, yy, x, yy + 2) end
                end
            end
        end
    end

    -- Loop wrap: a soft shimmer as the loop comes round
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

        -- Header
        if g.slim then
            self:deckHeaderSlim(t, L, g, isSel, tColor, track, grid, peak)
        else
            self:deckHeaderFull(t, L, g, isSel, tColor, track, grid)
        end

        -- Lane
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
            -- the open lane shows its four rows like a staff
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
            local ey = cy + self:deckRow(def, ev) * L.spread
            local lit
            if len > 0 or ev.open then
                lit = track.sounding[ev] or ev.open
                local w = len / loopTicks * laneW
                if stars then
                    self:drawComet(x, w, lx, lx + laneW, ey, col, lit, ev.open, s)
                    if ev.bend then self:drawBendLine(ev, x, lx, lx + laneW, ey, col, lit, s, loopTicks, laneW) end
                else
                    self:drawRibbon(x, w, lx, lx + laneW, ey, col, lit, ev.open, math_max(3, 5 * s))
                    if ev.bend then
                        local prevSemis = ev.semis or 0
                        for _, kf in ipairs(ev.bend) do
                            if kf.semis then
                                local bx = x + kf.dt / loopTicks * laneW
                                if bx > lx + laneW then bx = bx - laneW end
                                local up = kf.semis >= prevSemis
                                prevSemis = kf.semis
                                self:setColor(lit and C.TEXT or col)
                                love.graphics.setLineWidth(1.5)
                                local d = 4 * s
                                if up then love.graphics.line(bx, ey - 1, bx, ey - 1 - d)
                                else love.graphics.line(bx, ey + 1, bx, ey + 1 + d) end
                                love.graphics.setLineWidth(1)
                            end
                        end
                    end
                end
            else
                local vel = ev.vel or 0.85
                if stars then
                    self:drawHitStar(x, ey, vel, col, s, ev.chance, track.muted)
                else
                    self:drawHitClassic(x, ey, vel, col, s, ev.chance, track.muted)
                end
            end
            -- LIFE: a flare as the playhead passes
            if life and Looper.playing and not track.muted and not ev.open then
                local age = (Looper.tick - ev.tick) % loopTicks
                local span = Looper.PPQN * 0.5
                if age < span then
                    local f = 1 - age / span
                    self:setColor(col, 0.22 * f)
                    love.graphics.circle("fill", x, ey, (3 + 3 * f) * s)
                    self:drawStarGlint(x, ey, (4 + 4 * f) * s, C.TEXT, 0.8 * f)
                end
            end
        end

        -- Full header: the level meter on the far right, as before
        if not g.slim then
            local top, bot = L.y + 3, L.y + L.h - 3
            self:setColor(C.GRID)
            love.graphics.setLineWidth(2)
            love.graphics.line(616, top, 616, bot)
            local mh = math_floor((bot - top) * peak)
            if mh > 0 then
                self:setColor(col)
                love.graphics.setLineWidth(2.5)
                love.graphics.line(616, bot - mh, 616, bot)
                self:drawDiamond(616, bot - mh, 2.2, col)
            end
            love.graphics.setLineWidth(1)
        end
    end

    -- Playhead
    local px = lx + Looper.phase * lw
    local y0 = g.rim and 375 or 380
    if meridian then
        local wakeW = math_min(10, px - lx)
        if wakeW > 1 then
            self:setColor(playCol, 0.06)
            love.graphics.rectangle("fill", px - wakeW, g.top, wakeW, g.bot - g.top)
        end
        self:setColor(playCol, 0.75)
        love.graphics.line(px, y0 + 3, px, 472)
        if g.focus then
            local L = g.lanes[g.focus]
            self:setColor(playCol)
            love.graphics.setLineWidth(1.6)
            love.graphics.line(px, L.y + 1, px, L.y + L.h - 1)
            love.graphics.setLineWidth(1)
        end
        -- the sun
        local sy = y0 + 2
        self:setColor(playCol, 0.18)
        love.graphics.circle("fill", px, sy, 5.5)
        self:setColor(playCol, 0.85)
        for k = 0, 7 do
            local a = k * math_pi / 4
            local r0, r1 = 3.4, (k % 2 == 0) and 6 or 4.6
            love.graphics.line(px + math_cos(a) * r0, sy + math_sin(a) * r0, px + math_cos(a) * r1, sy + math_sin(a) * r1)
        end
        self:setColor(playCol)
        love.graphics.circle("fill", px, sy, 2.4)
        self:drawDiamond(px, 472, 2.0, playCol)
    else
        local wakeW = math_min(14, px - lx)
        if wakeW > 1 then
            self:setColor(playCol, 0.08)
            love.graphics.rectangle("fill", px - wakeW, g.top, wakeW, g.bot - g.top)
            self:setColor(playCol, 0.14)
            love.graphics.rectangle("fill", px - wakeW * 0.45, g.top, wakeW * 0.45, g.bot - g.top)
        end
        self:setColor(playCol)
        love.graphics.setLineWidth(1.5)
        love.graphics.line(px, y0, px, 471)
        love.graphics.setLineWidth(1)
        self:drawStarGlint(px, y0, 6.0, playCol, 1.0)
        self:drawStarGlint(px, 471, 5.0, playCol, 0.9)
        self:drawDiamond(px, y0, 2.5, C.TEXT)
    end

    -- Dim the deck while a settings page has focus
    local mode = Modes.current or "NORMAL"
    if mode == "TRACK" or mode == "TRANSPORT" or mode == "MIX" then
        self:setColor(C.BG, 0.55)
        love.graphics.rectangle("fill", 7, g.rim and 355 or 358, 626, g.rim and 120 or 117)
    end
end

end
