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

-- Geometry for the consolidated DIVIDER deck (active lane opens on SOFT/FOCUS).
-- Reuses a single geometry table + 4 lane tables to avoid 8 table allocs/frame.
local DECK_EVEN_SPEC = { 22, 1, 1 }
local DECK_SOFT_OPEN, DECK_SOFT_SHUT = { 28, 1.4, 1.1 }, { 20, 0.9, 0.95 }
local DECK_FOCUS_OPEN, DECK_FOCUS_SHUT = { 40, 2, 1.25 }, { 16, 0.5, 0.7 }
local deckGeomBuf = {
    div = 124, lx = 134, lw = 486, top = 381, bot = 469, dy = 0, focus = nil,
    lanes = { {}, {}, {}, {} },
}

function Chrome:deckGeom()
    local o = self.mockOpt
    local dy = self:geom().deckDy        -- CORNERS: the deck sits higher, the floor under it
    local g = deckGeomBuf
    g.top = 381 + dy
    g.bot = 469 + dy
    g.dy = dy
    local a = Looper.activeTrack
    local lanesOpt = o and o.LANES
    local mode = (lanesOpt == "FOCUS" or lanesOpt == "SOFT") and a >= 1 and a <= 4 and lanesOpt or nil
    local focus = mode and a or nil
    g.focus = focus
    local OPEN = (mode == "SOFT") and DECK_SOFT_OPEN or DECK_FOCUS_OPEN
    local SHUT = (mode == "SOFT") and DECK_SOFT_SHUT or DECK_FOCUS_SHUT
    local y = g.top
    local lanes = g.lanes
    for i = 1, 4 do
        local spec = focus and ((i == focus) and OPEN or SHUT) or DECK_EVEN_SPEC
        local h = spec[1]
        local L = lanes[i]
        L.y = y
        L.h = h
        L.cy = y + h * 0.5
        L.spread = spec[2]
        L.size = spec[3]
        y = y + h
    end
    return g
end

-- ----------------------------------------------------------------------------
-- Marks (ribbons, threads, bends, star hits) — zero per-event table allocs
-- ----------------------------------------------------------------------------
-- A lit note is drawn over its resting picture (`over`), so its band only adds
-- what is missing to the lit strength: 1 - (1 - rest) * (1 - over) = lit
local RIBBON_REST, RIBBON_LIT = 0.18, 0.35
local THREAD_REST, THREAD_LIT = 0.12, 0.22
local RIBBON_OVER = 1 - (1 - RIBBON_LIT) / (1 - RIBBON_REST)
local THREAD_OVER = 1 - (1 - THREAD_LIT) / (1 - THREAD_REST)

local function drawRibbonSeg(self, sx, sw, cy, h, col, lit, over)
    sw = math_max(sw, 1)
    self:setColor(col, lit and (over and RIBBON_OVER or RIBBON_LIT) or RIBBON_REST)
    love.graphics.rectangle("fill", sx, cy - h * 0.5, sw, h, 2, 2)
    self:setColor(col, lit and 1.0 or 0.75)
    love.graphics.rectangle("fill", sx, cy - 1, sw, 2, 1, 1)
end

function Chrome:drawRibbon(x, w, x0, x1, cy, col, lit, open, h, over)
    local C = Config.COLORS
    w = math_max(w, 3)
    h = h or 5
    drawRibbonSeg(self, x, math_min(w, x1 - x), cy, h, col, lit, over)
    if x + w > x1 then
        drawRibbonSeg(self, x0, x + w - x1, cy, h, col, lit, over)
    end
    self:setColor(lit and C.TEXT or col)
    love.graphics.circle("fill", x, cy, lit and 2.3 or 1.9)
    if open then
        local ex = x + w
        if ex > x1 then ex = x0 + (ex - x1) end
        local pulse = 0.2 + 0.8 * self:beatWave(2)
        self:setColor(C.TEXT, pulse)
        love.graphics.circle("fill", ex, cy, 1.8)
    end
end

local function drawThreadSeg(self, sx, sw, cy, col, lit, s, over)
    sw = math_max(sw, 1)
    self:setColor(col, lit and (over and THREAD_OVER or THREAD_LIT) or THREAD_REST)
    love.graphics.rectangle("fill", sx, cy - 2 * s, sw, 4 * s, 2, 2)
    self:setColor(col, lit and 1.0 or 0.8)
    love.graphics.setLineWidth(1.4)
    love.graphics.line(sx, cy, sx + sw, cy)
    love.graphics.setLineWidth(1)
end

function Chrome:drawThread(x, w, x0, x1, cy, col, lit, open, s, over)
    local C = Config.COLORS
    w = math_max(w, 3)
    drawThreadSeg(self, x, math_min(w, x1 - x), cy, col, lit, s, over)
    if x + w > x1 then
        drawThreadSeg(self, x0, x + w - x1, cy, col, lit, s, over)
    end
    local ex = x + w
    if ex > x1 then ex = x0 + (ex - x1) end
    if open then
        local pulse = 0.2 + 0.8 * self:beatWave(2)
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

function Chrome:drawBendMarks(ev, x, x1, laneW, ey, col, s, loopTicks, style, age, len, over)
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
            local shown = on or not over       -- (the rest are in the picture)
            if on then
                self:setColor(col, 0.35)
                love.graphics.circle("fill", bx, my, 3.6 * s)
                self:setColor(C.TEXT)
            else
                self:setColor(col, 0.6)
            end
            if not shown then
                -- nothing
            elseif style == "CARET" then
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

function Chrome:drawBentRibbon(ev, x, w, x0, x1, cy, col, lit, open, s, loopTicks, laneW, thread, age, spread, over)
    local C = Config.COLORS
    local base = ev.semis or 0
    local amp = math_max(1.5, 3 * (spread or 1))
    local function off(semis) return -math_max(-amp, math_min(amp, (semis - base) * amp * 0.45)) end
    local ramp = 3 * s
    local kfs = {}
    for _, kf in ipairs(ev.bend) do
        if kf.semis then
            local bx = x + kf.dt / loopTicks * laneW
            if bx < x + w then kfs[#kfs + 1] = { x = bx, y = off(kf.semis) } end
        end
    end
    local pts = { { x, 0 } }
    local cur, lastX = 0, x
    for i, kf in ipairs(kfs) do
        local bx = math_max(lastX, kf.x)
        local lim = kfs[i + 1] and kfs[i + 1].x or (x + w)
        lim = math_min(x + w, math_max(bx, lim))
        local rx = math_min(bx + ramp, lim)
        if bx > lastX then
            pts[#pts + 1] = { bx, cur }
        end
        pts[#pts + 1] = { rx, kf.y }
        lastX, cur = rx, kf.y
    end
    if x + w > lastX then
        pts[#pts + 1] = { x + w, cur }
    end
    local runs, run = {}, {}
    for i, p in ipairs(pts) do
        if i > 1 then
            local q = pts[i - 1]
            if q[1] <= x1 and p[1] > x1 then
                local yy = (q[1] < x1)
                    and (q[2] + (p[2] - q[2]) * ((x1 - q[1]) / (p[1] - q[1])))
                    or q[2]
                if q[1] < x1 then
                    run[#run + 1] = x1; run[#run + 1] = cy + yy
                end
                runs[#runs + 1] = run
                run = { x0, cy + yy }
            end
        end
        local px = (p[1] > x1) and (p[1] - laneW) or p[1]
        run[#run + 1] = px; run[#run + 1] = cy + p[2]
    end
    runs[#runs + 1] = run
    local bandW = (thread and 4 or 5) * s
    local bandA
    if thread then bandA = lit and (over and THREAD_OVER or THREAD_LIT) or THREAD_REST
    else bandA = lit and (over and RIBBON_OVER or RIBBON_LIT) or RIBBON_REST end
    local coreW = thread and 1.4 or 2
    local coreA = thread and (lit and 1.0 or 0.8) or (lit and 1.0 or 0.75)
    for _, r in ipairs(runs) do
        if #r >= 4 and (lit or not over) then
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
        local pulse = 0.2 + 0.8 * self:beatWave(2)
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
-- Track header shapes (Pass 1) and text (Pass 2) — split so the entire 4-track
-- Tape Deck renders all shapes in one batch before switching to text fonts.
-- ----------------------------------------------------------------------------
local function drawDeckHeaderShapes(self, t, L, g, isSel, col, track, SongM)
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
    local pending = SongM and SongM.pendingMutes and SongM.pendingMutes[t]
    if pending ~= nil then
        local ts = math_min(14, L.h - 4)
        local ty = math_floor(cy - ts * 0.5)
        self:setColor(pending and C.RED or col)
        self:dashedRect(g.div - 19, ty, 14, ts)
    elseif track.muted then
        local ts = math_min(14, L.h - 4)
        local ty = math_floor(cy - ts * 0.5)
        self:setColor(C.RED)
        love.graphics.rectangle("fill", g.div - 19, ty, 14, ts, 4, 4)
        love.graphics.rectangle("line", g.div - 19, ty, 14, ts, 4, 4)
    end
end

local deckColors = {}
local deckGrids  = {}

local function drawDeckHeaderText(self, g, SongM)
    local C = Config.COLORS
    local fs, ft = self.fontSmall, self.fontTiny
    local lhSmall = self:lineHeight(fs)
    local lhTiny = self:lineHeight(ft)
    local active = Looper.activeTrack

    -- Font pass A: fontSmall track titles (all tracks with L.h >= 20)
    love.graphics.setFont(fs)
    for t = 1, 4 do
        local L = g.lanes[t]
        if L.h >= 20 then
            local track = Looper.tracks[t]
            local isSel = (active == t)
            self:setColor(track.muted and C.DIM or (isSel and C.TEXT or C.MUTED))
            love.graphics.print(t .. " " .. (track.shortName or "TRK"), 29, math_floor(L.cy - lhSmall * 0.5))
        end
    end

    -- Font pass B: fontTiny (narrow track titles + M / grid labels)
    love.graphics.setFont(ft)
    for t = 1, 4 do
        local L = g.lanes[t]
        local cy = L.cy
        local track = Looper.tracks[t]
        local isSel = (active == t)
        local col = deckColors[t]
        local gy = math_floor(cy - lhTiny * 0.5)
        if L.h < 20 then
            self:setColor(track.muted and C.DIM or (isSel and C.TEXT or C.MUTED))
            love.graphics.print(t .. " " .. (track.shortName or "TRK"), 29, gy)
        end
        local pending = SongM and SongM.pendingMutes and SongM.pendingMutes[t]
        if pending ~= nil then
            if track.muted then
                self:setColor(C.RED)
                love.graphics.print("M", g.div - 15, gy)
            end
        elseif track.muted then
            local ts = math_min(14, L.h - 4)
            local ty = math_floor(cy - ts * 0.5)
            local mw = ft:getWidth("M")
            self:setColor(C.BG)
            love.graphics.print("M", math_floor(g.div - 19 + (14 - mw) * 0.5), math_floor(ty + (ts - lhTiny) * 0.5))
        else
            local grid = deckGrids[t]
            self:setColor((grid.id ~= "FREE") and col or C.DIM)
            love.graphics.print(grid.label, g.div - 6 - ft:getWidth(grid.label), gy)
        end
    end
end

-- ----------------------------------------------------------------------------
-- Main Tape Deck renderer
--
-- Drawn as two panels (src/ui/panelcache.lua): the chord strip, and the deck.
-- What stays still (frame, grid, headers, lanes, hits, held notes at rest) is
-- kept as a picture; what moves while playing is drawn on top through
-- PanelCache:live(): the playhead, the meters, the LIFE flares, notes being
-- recorded, and what lights up on the held notes sounding right now.
-- ----------------------------------------------------------------------------

-- Per-frame values the event drawers share (no per-frame allocation)
local F = { lanes = { {}, {}, {}, {} } }

-- One event, as the deck shows it. mode: nil = all of it (a note being
-- recorded), "REST" = as it looks when it isn't sounding, "OVER" = what
-- sounding adds, drawn on top of the REST picture
local function drawDeckEvent(self, t, ev, mode)
    local C = Config.COLORS
    local o, Lc = F.o, F.lanes[t]
    local lx, laneW, loopTicks = F.lx, F.laneW, F.loopTicks
    local track, def, col, s, spread = Lc.track, Lc.def, Lc.col, Lc.s, Lc.spread
    local x = lx + Looper:evPhase(ev) * laneW
    local len = ev.len or 0
    if ev.open then
        local raw = (Looper.tick - ev.tick) % loopTicks
        len = (ev.skipOnce and raw > loopTicks * 0.5) and 0 or raw
    end
    local ey = Lc.cy + self:eventRow(def, ev) * spread
    if len > 0 or ev.open then
        local over = (mode == "OVER")
        local lit = mode ~= "REST" and (track.sounding[ev] or ev.open)
        local w = len / loopTicks * laneW
        local age
        if mode ~= "REST" and Looper.playing and not track.muted then
            local a = (Looper.tick - ev.tick) % loopTicks
            if a < len then age = a end
        end
        local ink = F.ink
        local bentLine = ev.bend and o.BEND == "LINE"
        local isThread = (ink == "STAR-THREAD")
        if bentLine then
            self:drawBentRibbon(ev, x, w, lx, lx + laneW, ey, col, lit, ev.open, s, loopTicks, laneW,
                isThread, age, spread, over)
        elseif isThread then
            self:drawThread(x, w, lx, lx + laneW, ey, col, lit, ev.open, s, over)
        else
            self:drawRibbon(x, w, lx, lx + laneW, ey, col, lit, ev.open, math_max(3, 5 * s), over)
        end
        if not isThread or bentLine then
            if lit then
                self:setColor(col, 0.3)
                love.graphics.circle("fill", x, ey, 3.8 * s)
            end
            self:drawStarGlint(x, ey, (isThread and 3.6 or 3.8) * s, lit and C.TEXT or col, 1.0)
        end
        if ev.bend and not bentLine then
            self:drawBendMarks(ev, x, lx + laneW, laneW, ey, col, s, loopTicks, o.BEND, age, len, over)
        end
    else
        self:drawHitStar(x, ey, ev.vel or 0.85, col, s, ev.chance, track.muted)
    end
end

-- The LIFE flare of an event the playhead just passed (f: 1 -> 0)
local function drawDeckLife(self, t, ev, f)
    local C = Config.COLORS
    local o, Lc = F.o, F.lanes[t]
    local col, s, L = Lc.col, Lc.s, Lc.L
    local x = F.lx + Looper:evPhase(ev) * F.laneW
    local ey = Lc.cy + self:eventRow(Lc.def, ev) * Lc.spread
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

-- A track's level meter in the header divider
local function drawDeckMeter(self, t)
    local g, Lc = F.g, F.lanes[t]
    local L = Lc.L
    local meter = Synth.meters[t]
    local peak = math_min(1.0, meter and meter.level or 0)
    local top, bot = L.y + 2, L.y + L.h - 2
    local mh = math_floor((bot - top) * peak)
    if mh > 0 then
        self:setColor(Lc.col)
        love.graphics.setLineWidth(2)
        love.graphics.line(g.div, bot - mh, g.div, bot)
        love.graphics.setLineWidth(1)
        self:drawDiamond(g.div, bot - mh, 2.0, Lc.col)
    end
end

-- The BAR playhead and its wake
local function drawDeckPlayhead(self)
    local C = Config.COLORS
    local g, lx, lw = F.g, F.lx, F.lw
    local playCol = F.playCol
    local px = lx + Looper.phase * lw
    local y0 = 380 + g.dy
    local wakeW = math_min(14, px - lx)
    if wakeW > 1 then
        self:setColor(playCol, 0.08)
        love.graphics.rectangle("fill", px - wakeW, g.top, wakeW, g.bot - g.top)
        self:setColor(playCol, 0.14)
        love.graphics.rectangle("fill", px - wakeW * 0.45, g.top, wakeW * 0.45, g.bot - g.top)
    end
    -- it rests while the clock is paused
    local on = self:glide("playhead", Looper.playing and 1 or 0, 0.25)
    if not self:motionOn() then on = 1 end
    self.playheadX = px
    self:setColor(playCol, 0.4 + 0.6 * on)
    love.graphics.setLineWidth(1.5)
    love.graphics.line(px, y0, px, 471 + g.dy)
    love.graphics.setLineWidth(1)
    self:drawStarGlint(px, y0, 3.5 + 2.5 * on, playCol, 1.0)
    self:drawStarGlint(px, 471 + g.dy, 2.5 + 2.5 * on, playCol, 0.9)
    self:drawDiamond(px, y0, 2.5, C.TEXT)
end

-- Loop wrap shimmer: brief full-lane flash when the playhead wraps
local function drawDeckShimmer(self, lx, top, lw, h, a)
    self:setColor(Config.COLORS.TEXT, 0.05 * a)
    love.graphics.rectangle("fill", lx, top, lw, h)
end

-- The deck panel: everything that holds still, the rest handed to live()
local function drawDeckPanel(self)
    local C = Config.COLORS
    local Panels = self.panelCache
    local o, g = F.o, F.g
    local lx, lw = F.lx, F.lw
    local life = F.life
    local totalSixteenths = F.totalSixteenths
    local loopTicks = F.loopTicks
    local SongM = F.SongM
    local isRec = F.isRec

    -- CHAMFER frame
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

    -- Loop wrap shimmer: drawn on top so loop wraps don't rebuild the deck canvas
    if life and Looper.playing and Looper.phase < 0.05 then
        local a = 1 - Looper.phase / 0.05
        Panels:live(drawDeckShimmer, self, lx, g.top, lw, g.bot - g.top, a)
    end

    local playing = Looper.playing
    local lifeSpan = Looper.PPQN * ((o.LIFE == "RING") and 0.75 or 0.5)
    for t = 1, 4 do
        local Lc = F.lanes[t]
        local L = g.lanes[t]
        local cy = L.cy
        local isSel = (Looper.activeTrack == t)
        local tColor = self:trackColor(t)
        local track = Looper.tracks[t]
        local grid = Looper:getTrackGrid(t)
        deckColors[t] = tColor
        deckGrids[t] = grid
        local col = track.muted and C.DIM or tColor
        Lc.L, Lc.cy, Lc.track, Lc.col, Lc.s, Lc.spread = L, cy, track, col, L.size, L.spread
        Lc.def = Instruments:getDefinition(track.instrumentId)

        drawDeckHeaderShapes(self, t, L, g, isSel, tColor, track, SongM)

        -- Lane backdrop & guide line(s)
        if isSel then
            self:setColor(Config.shade(tColor, 0.12))
            love.graphics.rectangle("fill", lx - 2, L.y + 1, lw + 4, L.h - 2, 3, 3)
            if life and isRec then
                self:setColor(C.RED, 0.75)
                love.graphics.rectangle("line", lx - 2, L.y + 1, lw + 4, L.h - 2, 3, 3)
            end
        end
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

        -- Events: hits and held notes stay in the picture; a held note that
        -- sounds (or bends under the playhead) is lit on top of it
        local sounding = track.sounding
        local passing = playing and not track.muted
        local events = track.events
        for i = 1, #events do
            local ev = events[i]
            if ev.open then
                Panels:live(drawDeckEvent, self, t, ev)
            else
                drawDeckEvent(self, t, ev, "REST")
                local len = ev.len or 0
                if len > 0 and (sounding[ev]
                        or (passing and ev.bend and (Looper.tick - ev.tick) % loopTicks < len)) then
                    Panels:live(drawDeckEvent, self, t, ev, "OVER")
                end
            end
            -- LIFE animation as the playhead passes
            if life and playing and not track.muted and not ev.open then
                local age = (Looper.tick - ev.tick) % loopTicks
                if age < lifeSpan then
                    Panels:live(drawDeckLife, self, t, ev, 1 - age / lifeSpan)
                end
            end
        end

        Panels:live(drawDeckMeter, self, t)
    end

    Panels:live(drawDeckPlayhead, self)

    -- Pass 2: batched header text (fontSmall then fontTiny)
    drawDeckHeaderText(self, g, SongM)
end

local function drawStripPanel(self, lx, lw, hdr)
    self:drawLaneStrip(lx, lw, hdr)
end

function Chrome:drawTapeDeck()
    local C = Config.COLORS
    local o = self.mockOpt or {}
    local g = self:deckGeom()
    local SongM = package.loaded["src.song"]
    local isRec = (Modes.current == "REC_LATCH" or Modes.current == "REC_HOLD") or (SongM and SongM.recording)
    F.o, F.g, F.lx, F.lw = o, g, g.lx, g.lw
    F.laneW = g.lw - 4
    F.ink = o.INK or "STAR-RIBBON"
    F.life = (o.LIFE or "ON") ~= "OFF"
    F.totalSixteenths = Looper:getTotalSixteenths()
    F.loopTicks = Looper:getLoopTicks()
    F.SongM, F.isRec = SongM, isRec
    F.playCol = isRec and C.RED or C.TEXT

    -- Chord Strip above the deck, then the deck
    local Panels = self.panelCache
    Panels:run("strip", drawStripPanel, self, g.lx, g.lw, g.div)
    Panels:run("deck", drawDeckPanel, self)

    -- Dim the deck while a settings page has focus
    local mode = self:stageMode(Modes.current or "NORMAL")
    if mode == "TRACK" or mode == "TRANSPORT" or mode == "MIX" then
        local ly = self:geom().laneY
        self:setColor(C.BG, 0.55)
        love.graphics.rectangle("fill", 7, ly - 1, 626, 476 + g.dy - ly)
    end
end

-- ============================================================================
-- THE CHORD STRIP: track C's whole lane at once, above the tape deck
-- ============================================================================
local _laneMuted = { 0, 0, 0, 1 }

-- The strip's playhead (drawn on top of the kept strip: src/ui/panelcache.lua)
local function drawStripPlayhead(self, px, y, h)
    self:setColor(Config.COLORS.TEXT)
    love.graphics.setLineWidth(1.5)
    love.graphics.line(px, y + 1, px, y + h - 1)
    love.graphics.setLineWidth(1)
end

-- hdr: where the header ends (a number, or an old-style { hdr = n })
function Chrome:drawLaneStrip(lx, lw, hdr)
    local Song = package.loaded["src.song"]
    if Song and Song:isOn() then return self:drawSongStrip(lx, lw) end
    if type(hdr) == "table" then hdr = hdr.hdr end
    hdr = hdr or 124
    local lane = Looper:getLane()
    if not lane then return end
    local C = Config.COLORS
    local def = Instruments:getDefinition("lane")
    local col = self:trackColor(Looper.LANE)
    local isSel = (Looper.activeTrack == Looper.LANE)
    local spans = def:spans(lane.state, lane)
    local empty = (#spans == 0)
    local hdrCol = col
    if empty and not isSel then
        _laneMuted[1] = C.MUTED[1] * 0.72 + col[1] * 0.28
        _laneMuted[2] = C.MUTED[2] * 0.72 + col[2] * 0.28
        _laneMuted[3] = C.MUTED[3] * 0.72 + col[3] * 0.28
        _laneMuted[4] = 1.0
        hdrCol = _laneMuted
    end
    local G = self:geom()
    local y, h = G.laneY, G.laneH
    local cy = y + h * 0.5

    self:setColor(C.BG)
    love.graphics.rectangle("fill", 8, y, 624, h, 4, 4)
    self:setColor(isSel and Config.shade(col, 0.85) or C.GRID)
    love.graphics.rectangle("line", 8, y, 624, h, 4, 4)

    -- TEST: TRACK C MARK = TRIAD: the mark in place of the star and the letter
    local triad = self:triadMark()
    if isSel then
        self:setColor(Config.shade(col, 0.24))
        love.graphics.rectangle("fill", 11, y + 2, hdr - 14, h - 4, 3, 3)
    end
    if triad then
        self:drawTriadMark(19, cy, hdrCol, 0.85)
    elseif isSel then
        self:drawStarGlint(19, cy, 4.0, col, 1.0)
    else
        self:drawDiamond(19, cy, 2.0, hdrCol)
    end
    local fh = self:lineHeight(self.fontTiny)
    local ty = math_floor(cy - fh * 0.5)
    love.graphics.setFont(self.fontTiny)
    local label = triad and "CHORDS" or "C CHORDS"
    self:setColor(isSel and C.TEXT or (empty and hdrCol or Config.shade(col, 0.8)))
    love.graphics.print(label, 28, ty)
    self:setColor(hdrCol)
    love.graphics.print(Looper:getLaneBars() .. "B", triad and (28 + self.fontTiny:getWidth(label) + 5) or 81, ty)
    love.graphics.setFont(self.fontTiny)
    local laneT, loopT = Looper:getLaneTicks(), Looper:getLoopTicks()
    local passes = math.max(1, math_floor(laneT / loopT))
    local pass = (Looper.pass % passes) + 1
    if passes > 4 then
        local txt = pass .. "/" .. passes
        self:setColor(hdrCol)
        love.graphics.print(txt, hdr - 5 - self.fontTiny:getWidth(txt), ty)
    elseif passes > 1 then
        for i = 1, passes do
            local px = hdr - 5 - (passes - i) * 6 - 4
            self:setColor(i == pass and hdrCol or C.DIM)
            love.graphics.rectangle("fill", px, cy - 2, 4, 4, 1, 1)
        end
    end
    self:setColor(C.GRID)
    love.graphics.line(hdr, y + 3, hdr, y + h - 3)

    local nowPos = Looper:lanePos() / laneT
    if empty then
        local onLane = Looper.activeTrack == Looper.LANE
        local msg = Theory:getKeyLabel() .. (onLane and "  ·  POINT, THEN B STAMPS CHORDS" or "  ·  SELECT TO ADD CHORDS")
        self:setColor(C.MUTED, 0.55)
        love.graphics.print(msg, math_floor(lx + (lw - self.fontTiny:getWidth(msg)) * 0.5), ty)
    else
        local carry = nowPos < spans[1].from
        local namesOnly = Looper:getLaneBars() >= 16
        for i, sp in ipairs(spans) do
          local to, glow, star = self:stampReveal(sp.from, sp.to)      -- a stamp runs along the strip
          if to then
            local x0, x1 = lx + sp.from * lw, lx + to * lw
            local w = x1 - x0
            local now = (nowPos >= sp.from and nowPos < sp.to) or (carry and i == #spans)
            self:setColor(col, now and 0.34 or 0.10)
            love.graphics.rectangle("fill", x0 + 0.5, y + 2, math_max(1, w - 1), h - 4, 2, 2)
            self:setColor(col, 0.35)
            love.graphics.rectangle("line", x0 + 0.5, y + 2, math_max(1, w - 1), h - 4, 2, 2)
            local name = Theory:chordName(sp.chord)
            local label = namesOnly and name or (name .. " " .. def:numeral(sp.chord))
            if self.fontTiny:getWidth(label) > w - 4 then label = name end
            if self.fontTiny:getWidth(label) <= w - 4 then
                self:setColor(now and C.TEXT or col)
                love.graphics.print(label, math_floor(x0 + 3), ty)
            end
            if glow > 0 then
                self:setColor(col, 0.5 * glow)
                love.graphics.rectangle("fill", x0 + 0.5, y + 2, math_max(1, w - 1), h - 4, 2, 2)
            end
            if star then self:drawStarGlint(x1, cy, 7, C.TEXT, 1) end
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
        self.panelCache:live(drawStripPlayhead, self, lx + nowPos * lw, y, h)
    end
end

function Chrome:dashedRect(x, y, w, h)
    if w <= 0 or h <= 0 then return end
    local dash = 3
    local function seg(x1, y1, x2, y2)
        local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
        if len <= 1e-6 then return end
        local n = math_floor(len / (dash * 2))
        for i = 0, n do
            local a, b = (i * 2 * dash) / len, math_min(1, (i * 2 + 1) * dash / len)
            if a < 1 then love.graphics.line(x1 + (x2 - x1) * a, y1 + (y2 - y1) * a, x1 + (x2 - x1) * b, y1 + (y2 - y1) * b) end
        end
    end
    seg(x, y, x + w, y); seg(x + w, y, x + w, y + h); seg(x + w, y + h, x, y + h); seg(x, y + h, x, y)
end

end
