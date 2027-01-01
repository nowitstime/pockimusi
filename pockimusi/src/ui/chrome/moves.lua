-- ============================================================================
-- src/ui/chrome/moves.lua — Glides, page fades and the moments of the loop
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- One style for everything that moves (2026-12-27): stars, thin lines that
-- draw, rings that open, moon phases; 0.12-0.35 s, fast first and soft at the
-- end; colour while playing, silver on settings pages, red for recording. The
-- sound never waits for any of it, and MOTION: OFF turns all of it off.
--
--   glide()        a value that eases to its target (selected rows, faders...)
--   the last frame a picture of the screen as it was, faded or cut away over
--                  the new one: pages, the next track, an instrument swap
--   effects        short one-off moves (self.fx), started by watchMoves() when
--                  it sees something change, drawn by drawMoves()
--
-- The last frame is only kept while a key that can change the page is down
-- (SELECT, START, L2, R2) or the menu is open: Display draws those frames
-- into a canvas and pastes it. Playing with those keys up costs nothing.
-- Without canvases the new page simply appears.
-- ============================================================================

local Config      = require("src.config")
local Input       = require("src.input")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Display     = require("src.ui.display")
local Song        = require("src.song")

local math_pi    = math.pi
local math_cos   = math.cos
local math_sin   = math.sin
local math_min   = math.min
local math_max   = math.max
local math_floor = math.floor
local clamp      = Config.clamp

return function(Chrome)

Chrome.MOVE_TIME   = 0.18      -- a page fade, a shelf sliding up
Chrome.GLIDE_TIME  = 0.12      -- a selection moving to the next row
Chrome.TRACK_TIME  = 0.30      -- the next track scrolling in
Chrome.SWAP_TIME   = 0.42
Chrome.REC_TIME    = 0.32
Chrome.STAMP_TIME  = 0.45
Chrome.NOTE_OUT, Chrome.NOTE_IN = 0.38, 0.34
Chrome.SHELF_DROP  = 118       -- how far a shelf slides: its height and the edge
Chrome.MAX_NOTES   = 48        -- notes that sparkle at once, per track

local SX, SY, SW = 8, 50, 624             -- the stage (its height: Chrome:geom())
local LX, RX, CY = 102, 538, 188          -- the two hands
local PADS = { X = { 538, 134 }, Y = { 484, 188 }, A = { 592, 188 }, B = { 538, 242 } }
local BTNS = { "X", "Y", "A", "B" }
local MUTE_PADS = { "B", "A", "Y", "X" }  -- by track

-- ---------------------------------------------------------------------------
-- Easing
-- ---------------------------------------------------------------------------
local function out(e)
    if e <= 0 then return 0 elseif e >= 1 then return 1 end
    return 1 - (1 - e) ^ 3
end
local function smooth(e)
    if e <= 0 then return 0 elseif e >= 1 then return 1 end
    return e * e * (3 - 2 * e)
end
Chrome.easeOut, Chrome.easeInOut = out, smooth

function Chrome:motionOn()
    return self.mockOpt ~= nil and self.mockOpt.MOTION == "ON"
end

-- How far into the beat's pulse we are: 1 on the beat, gone by the next. The
-- top star, the corner stars, Live FX and FOUND all breathe with it.
function Chrome:beatEnv()
    if not Looper.playing then return 0 end
    local f = 1 - (Looper.tick % Looper.PPQN) / Looper.PPQN
    return f * f
end

-- A steady 0..1 wave, `perBeat` times a beat (a slow one while stopped)
function Chrome:beatWave(perBeat)
    if not self:motionOn() then return 1 end
    local turn = Looper.playing and (Looper.tick / Looper.PPQN * perBeat) or love.timer.getTime() * 0.8
    return 0.5 + 0.5 * math_cos(turn * 2 * math_pi)
end

-- A value that eases to `target` when it changes. It starts at the target
-- when it wasn't on screen the frame before.
local glides, frameNo, glideUntil = {}, 0, 0
function Chrome:glide(key, target, dur)
    if not self:motionOn() then return target end
    local now = love.timer.getTime()
    dur = dur or self.GLIDE_TIME
    local g = glides[key]
    if not g then g = { seen = -9 }; glides[key] = g end
    if g.seen < frameNo - 1 then g.v, g.from, g.to, g.t0 = target, target, target, now - dur end
    g.seen = frameNo
    if g.to ~= target then
        g.from, g.to, g.t0 = g.v, target, now
        glideUntil = math_max(glideUntil, now + dur)
    end
    g.v = g.from + (g.to - g.from) * out((now - g.t0) / dur)
    return g.v
end

-- The same for an angle: it goes the short way round
function Chrome:glideAngle(key, target, dur)
    local g = glides[key]
    if g and g.to and g.seen >= frameNo - 1 then
        target = target - 2 * math_pi * math_floor((target - g.to) / (2 * math_pi) + 0.5)
    end
    return self:glide(key, target, dur)
end

-- ---------------------------------------------------------------------------
-- Effects: name -> { t0, dur, ... }
-- ---------------------------------------------------------------------------
Chrome.fx = {}

function Chrome:startFx(name, dur, t)
    t = t or {}
    t.t0, t.dur = love.timer.getTime(), dur
    self.fx[name] = t
    return t
end

-- 0..1 through the effect and its table, or nil when it isn't running
function Chrome:fxAge(name)
    local f = self.fx[name]
    if not f then return nil end
    local e = (love.timer.getTime() - f.t0) / f.dur
    if e >= 1 then self.fx[name] = nil; return nil end
    return math_max(0, e), f
end

-- Something here still moves: main.lua keeps the full frame rate
function Chrome:motionBusy()
    if not self:motionOn() then return false end
    local now = love.timer.getTime()
    if now < glideUntil then return true end
    for name, f in pairs(self.fx) do
        if now - f.t0 < f.dur then return true end
        self.fx[name] = nil
    end
    if #self.leaving > 0 or #self.landing > 0 then return true end
    local p = Modes.current == "TRANSPORT" and Modes.transportPicker
        or Modes.current == "TRACK" and Modes.trackPage.picker or nil
    return p and (p.timer or 1) < 0.25 or false          -- a shelf on its way down
end

-- ---------------------------------------------------------------------------
-- The last frame
-- ---------------------------------------------------------------------------
-- Does this frame need keeping? (Display:draw asks)
function Chrome:keepsFrame()
    if not self:motionOn() then return false end
    if self.bootCovering and self:bootCovering() then return false end
    local d, Menu = Input.down, package.loaded["src.menu"]
    return (d.SELECT or d.START or d.L2 or d.R2 or (Menu and Menu.open)) and true or false
end

-- Paste the kept picture over a part of the screen (layout pixels), moved by
-- (dx, dy)
function Chrome:drawOld(x, y, w, h, alpha, dx, dy)
    if w <= 0 or h <= 0 or alpha <= 0 or not Display.oldFrame then return end
    local clip = Display:pushClip(x, y, w, h)
    Display:drawOldFrame(alpha, dx, dy)
    Display:popClip(clip)
end

-- Everything but two circles of radius R round the hands: a strip from each
-- circle to the edge of its half of the stage, textured with the old picture
local RAYS = {}
do
    local RAY_N = 56
    for i = 0, RAY_N do RAYS[i + 1] = { a = i / RAY_N * 2 * math_pi } end
end
local swapMesh = {}
local function drawOldOutside(self, R, stageH)
    local tex = Display.oldFrame
    if not (tex and love.graphics.newMesh) then return end
    local y0, y1 = SY - 1, SY + stageH + 1
    for side = 1, 2 do
        local cx = (side == 1) and LX or RX
        local x0 = (side == 1) and SX - 1 or 320
        local x1 = (side == 1) and 320 or SX + SW + 1
        local m = swapMesh[side]
        if not m then
            m = { rays = {}, verts = {} }
            -- the evenly spaced rays and one to each corner, in order
            for i = 1, #RAYS do m.rays[i] = RAYS[i].a end
            for _, c in ipairs({ { x0, y0 }, { x1, y0 }, { x0, y1 }, { x1, y1 } }) do
                m.rays[#m.rays + 1] = math.atan2(c[2] - CY, c[1] - cx) % (2 * math_pi)
            end
            table.sort(m.rays)
            for i = 1, #m.rays * 2 do m.verts[i] = { 0, 0, 0, 0 } end
            local ok, mesh = pcall(love.graphics.newMesh, #m.verts, "strip", "stream")
            if not ok or not mesh then return end
            m.mesh = mesh
            swapMesh[side] = m
        end
        for i, a in ipairs(m.rays) do
            local c, s = math_cos(a), math_sin(a)
            local tx = (c > 1e-6) and (x1 - cx) / c or ((c < -1e-6) and (x0 - cx) / c or math.huge)
            local ty = (s > 1e-6) and (y1 - CY) / s or ((s < -1e-6) and (y0 - CY) / s or math.huge)
            local far = math_min(tx, ty)
            local near = math_min(R, far)
            for k = 0, 1 do
                local r = (k == 0) and near or far
                local v = m.verts[(i - 1) * 2 + 1 + k]
                v[1], v[2] = cx + c * r, CY + s * r
                v[3], v[4] = Display:oldFrameUV(v[1], v[2])
            end
        end
        m.mesh:setVertices(m.verts)
        m.mesh:setTexture(tex)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(m.mesh)
    end
end

-- ---------------------------------------------------------------------------
-- Shelves over the deck
-- ---------------------------------------------------------------------------
-- Which shelf the page lays over the deck now: "pick" (a list), "inst" (the
-- instruments), "fx" (the effect rack) or nil; and a list's picker
function Chrome:shelfKind()
    local mode = self:stageMode(Modes.current or "NORMAL")
    if mode == "TRANSPORT" then
        return Modes.transportPicker and "pick" or nil, Modes.transportPicker
    end
    if mode ~= "TRACK" or Song.page then return nil end
    local track = Looper.tracks[Looper.activeTrack]
    if not track then return nil end
    if track.isLane then return Modes.trackPage.picker and "pick" or nil, Modes.trackPage.picker end
    if Modes.trackPage.pending then return "inst" end
    if Modes.trackPage.picker then return "pick", Modes.trackPage.picker end
    local def, state = Instruments:getTrackInstrument(Looper.activeTrack)
    local cur = Instruments:getSoundRows(def, state, track)[Modes.trackPage.row]
    local k = cur and cur.kind
    if k == "fx" or k == "fx_type" or k == "custom_param" or k == "custom_base" then return "fx" end
    return nil
end

-- How far down the shelf still is: it slides up over the deck like the menu,
-- and a list slides away as its time runs out
function Chrome:shelfOffset()
    if not self:motionOn() then return 0 end
    local e = self:fxAge("shelfUp")
    local dy = e and (1 - out(e)) * self.SHELF_DROP or 0
    local kind, picker = self:shelfKind()
    if kind == "pick" and picker and (picker.timer or 1) < 0.25 then
        dy = math_max(dy, smooth(1 - picker.timer / 0.25) * self.SHELF_DROP)
    end
    return math_floor(dy + 0.5)
end

function Chrome:drawShelves()
    local dy = self:shelfOffset()
    local clip
    if dy > 0 then
        local top = self:geom().shelfY - 2
        local floor = self:geom().floor
        clip = Display:pushClip(0, top + dy, Config.SCREEN_W, math_max(0, (floor and floor.y or Config.SCREEN_H) - top - dy))
        love.graphics.push()
        love.graphics.translate(0, dy)
        Display.translateY = dy
    end
    self:drawStarRackShelf()
    self:drawPickerShelf()
    if clip then
        Display.translateY = 0
        love.graphics.pop()
        Display:popClip(clip)
    end
end

-- ---------------------------------------------------------------------------
-- Notes that leave the deck and notes that land on it
-- ---------------------------------------------------------------------------
Chrome.leaving, Chrome.landing = {}, {}

-- What each track's events were when they last changed
local shadows = { {}, {}, {}, {} }

local function remember(sh, track, loop)
    sh.events, sh.rev, sh.inst, sh.loop, sh.n = track.events, track.rev, track.instrumentId, loop, #track.events
    local list = {}
    for i = 1, #track.events do list[i] = track.events[i] end
    sh.list = list
end

-- Where a note sits on the deck
local function markOf(self, t, ev, instId, col, loop)
    local g = self:deckGeom()
    local L = g.lanes[t]
    local w = g.lw - 4
    return {
        x = g.lx + Looper:evPhase(ev) * w,
        y = L.cy + self:eventRow(Instruments:getDefinition(instId), ev) * L.spread,
        w = (ev.len or 0) / loop * w, col = col, at = (Looper:evPhase(ev)),
    }
end

-- `n` marks into `list`, left to right over `spread` seconds. A crowded lane
-- shows every other one (or fewer).
local function sprinkle(self, list, evs, t, instId, col, loop, wait, spread, big)
    local now = love.timer.getTime()
    local step = math.ceil(#evs / self.MAX_NOTES)
    for i = 1, #evs, math_max(1, step) do
        local m = markOf(self, t, evs[i], instId, col, loop)
        m.t0, m.big = now + wait + m.at * spread, big
        list[#list + 1] = m
    end
end

local function watchNotes(self, recording, wasRecording, wait, quiet)
    local loop = Looper:getLoopTicks()
    for t = 1, 4 do
        local track, sh = Looper.tracks[t], shadows[t]
        local changed = sh.events ~= track.events or sh.rev ~= track.rev or sh.n ~= #track.events
            or sh.inst ~= track.instrumentId or sh.loop ~= loop
        if changed then
            if sh.list and not quiet and not recording and not wasRecording and sh.loop == loop then
                local before, after, gone, came = {}, {}, {}, {}
                for _, ev in ipairs(sh.list) do before[ev] = true end
                for _, ev in ipairs(track.events) do
                    after[ev] = true
                    if not before[ev] then came[#came + 1] = ev end
                end
                for _, ev in ipairs(sh.list) do if not after[ev] then gone[#gone + 1] = ev end end
                local oldCol = Config.INST_COLORS[sh.inst] and self:instrumentColor(Instruments:getDefinition(sh.inst)) or self:trackColor(t)
                sprinkle(self, self.leaving, gone, t, sh.inst, oldCol, loop, wait, 0.18)
                sprinkle(self, self.landing, came, t, track.instrumentId, self:trackColor(t), loop, wait, 0.30)
            end
            remember(sh, track, loop)
        end
        -- a take that was kept answers note by note
        if wasRecording and not recording and not quiet and t == Looper.activeTrack then
            local kept = {}
            local from = Modes.takeFrom or Looper.currentTakeId
            for _, ev in ipairs(track.events) do
                if (ev.takeId or -1) >= from then kept[#kept + 1] = ev end
            end
            sprinkle(self, self.landing, kept, t, track.instrumentId, self:trackColor(t), loop, 0.05, 0.40, true)
        end
    end
end

local function drawNotes(self)
    local TEXT, lg = Config.COLORS.TEXT, love.graphics
    local now = love.timer.getTime()
    local list, n = self.leaving, 0
    for i = 1, #list do
        local p = list[i]
        local e = (now - p.t0) / self.NOTE_OUT
        if e < 1 then
            n = n + 1; list[n] = p
            local k = math_max(0, e)
            local a, hot = 1 - k, k > 0 and k < 0.3
            if p.w > 1 then
                self:setColor(hot and TEXT or p.col, 0.8 * a)
                lg.rectangle("fill", p.x, p.y - 2, math_max(1, p.w * (1 - out(k))), 4, 2, 2)
            end
            self:drawStarGlint(p.x, p.y, (k <= 0) and 5 or (4 + 7 * a), hot and TEXT or p.col, a)
            if k > 0 then
                self:setColor(p.col, 0.9 * a * a)
                for q = 0, 2 do
                    local ang = q * 2.1 + p.x
                    lg.circle("fill", p.x + math_cos(ang) * 12 * out(k), p.y + math_sin(ang) * 8 * out(k), 1.2)
                end
            end
        end
    end
    for i = #list, n + 1, -1 do list[i] = nil end

    list, n = self.landing, 0
    for i = 1, #list do
        local p = list[i]
        local e = (now - p.t0) / self.NOTE_IN
        if e < 1 then
            n = n + 1; list[n] = p
            if e >= 0 then
                local a = 1 - e
                self:setColor(p.col, 0.35 * a)
                lg.circle("fill", p.x, p.y, 4 + 5 * out(e))
                if p.w > 1 then
                    self:setColor(TEXT, 0.7 * a)
                    lg.rectangle("fill", p.x, p.y - 2, p.w * out(e * 1.6), 4, 2, 2)
                end
                self:drawStarGlint(p.x, p.y, 5 + (p.big and 9 or 7) * a, TEXT, a)
            end
        end
    end
    for i = #list, n + 1, -1 do list[i] = nil end
end

-- ---------------------------------------------------------------------------
-- Watching for what changed (once per frame, from Chrome:motionUpdate)
-- ---------------------------------------------------------------------------
local last = { mute = {}, down = {} }
local MENU_DEPTH = { ROOT = 0, CONTROLS = 2, FOUND = 2, BENCH = 2, SOUND_CHECK = 2 }

-- The deck row (or chord strip) a track's star sits on
local function deckStarY(self, stop)
    if type(stop) == "number" and stop >= 1 and stop <= 4 then return self:deckGeom().lanes[stop].cy end
    return self:geom().laneY + self:geom().laneH * 0.5
end

-- Where a stop is along the floor: S (the song) comes first, then 1-4 and C
local function stopRank(stop) return type(stop) == "number" and stop or 0 end

function Chrome:watchMoves()
    frameNo = frameNo + 1
    local L = last
    local Menu = package.loaded["src.menu"]
    local menuOpen = Menu and Menu.open and true or false
    local eff = self:stageMode(Modes.current or "NORMAL")
    local play = self:isPlayMode(eff)
    local recording = (Input:isRecording() or Song.recording) and true or false
    local redLine = (play and (eff ~= "NORMAL" or Song.recording)) and true or false
    local stop = Song.page and "S" or Looper.activeTrack
    local pending = (eff == "TRACK") and Modes.trackPage.pending or nil
    local shelf = self:shelfKind()
    local on = self:motionOn() and L.eff ~= nil and not (self.bootCovering and self:bootCovering())
    local calm = not menuOpen and not L.menuOpen and (self.menuSlide or 0) < 0.01

    if on and calm then
        local swapped = L.pending and not pending and play and stop == L.stop
            and Looper.tracks[stop] and Looper.tracks[stop].instrumentId ~= L.inst
        if swapped then
            if Display:holdOldFrame() then self:startFx("swap", self.SWAP_TIME, { col = self:trackColor(stop) }) end
            self.fx.track, self.fx.page = nil, nil
        elseif stop ~= L.stop then
            local held = Display:holdOldFrame()
            self.fx.page, self.fx.swap = nil, nil
            if play then
                self:startFx("track", self.TRACK_TIME, { fade = held, step = stopRank(stop) - stopRank(L.stop), x0 = L.chipX, y0 = deckStarY(self, L.stop), y1 = deckStarY(self, stop),
                    col = (stop == "S") and Config.COLORS.SONG or self:trackColor(stop) })
            elseif held then self:startFx("page", self.MOVE_TIME) end
        elseif eff ~= L.eff and not (play and L.play) then
            if Display:holdOldFrame() then self:startFx("page", self.MOVE_TIME) end
            self.fx.track, self.fx.swap = nil, nil
        elseif pending ~= L.pending and pending then
            if Display:holdOldFrame() then self:startFx("card", 0.14) end
        end
        if redLine ~= L.redLine and play and L.play then self:startFx("rec", self.REC_TIME, { on = redLine }) end
        if shelf and not L.shelf then
            self:startFx("shelfUp", self.MOVE_TIME)
            self.fx.shelfDown = nil
        elseif L.shelf and not shelf and L.shelf ~= "pick" and eff == L.eff then
            if Display:holdOldFrame() then self:startFx("shelfDown", self.MOVE_TIME) end
        end
    end

    -- The menu's pages: deeper comes from the right, back from the left
    local slotPage = nil
    if menuOpen then
        local p = Menu.page
        if p == "GOTO" or p == "COPY" or p == "CLEAR" then
            slotPage = math_floor((Menu.slotRow - 1) / require("src.patterns").PAGE_SIZE)
        end
        if on and L.menuOpen and (self.menuSlide or 1) >= 0.999 then
            local dir
            if p ~= L.menuPage then
                dir = ((MENU_DEPTH[p] or 1) >= (MENU_DEPTH[L.menuPage] or 1)) and 1 or -1
            elseif slotPage and L.slotPage and slotPage ~= L.slotPage then
                dir = (slotPage > L.slotPage) and 1 or -1
            end
            if dir and Display:holdOldFrame() then self:startFx("menuPage", 0.20, { dir = dir }) end
        end
    end

    if on then
        for t = 1, 4 do
            local m = Looper.tracks[t].muted and true or false
            if Song.pendingMutes and Song.pendingMutes[t] ~= nil then m = Song.pendingMutes[t] and true or false end
            if L.mute[t] ~= nil and m ~= L.mute[t] and eff == L.eff and (eff == "MIX" or eff == "FX") then
                self:startFx("mute" .. t, 0.26, { off = m })
            end
            L.mute[t] = m
        end
        if Looper.playing ~= L.playing and not recording then self:startFx("transport", 0.40, { on = Looper.playing }) end
        if Modes.newFired and not L.newFired and eff == "NEW" then self:startFx("fresh", 0.55) end
        -- a button let go of: its light goes out softly. Views that flash
        -- their own pads (drums, chords) already do this.
        local _, state = Instruments:getTrackInstrument(Looper.activeTrack)
        local ownFlash = state and (state.padFlash or state.flash or state.strings)
        for _, b in ipairs(BTNS) do
            local d = Input.down[b] and true or false
            if L.down[b] and not d and play and not Song.page and not menuOpen and not ownFlash then
                self:startFx("up" .. b, 0.22, { col = self:trackColor(Looper.activeTrack) })
            end
            L.down[b] = d
        end
    end

    -- Notes: a page or a menu on its way out goes first
    local wait = (self.fx.swap and 0.20) or ((menuOpen or L.menuOpen) and self.MENU_CLOSE_TIME) or 0
    watchNotes(self, recording, L.recording, wait, not on)

    -- Chords stamped on track C (Lane counts them)
    local lane = Instruments:getDefinition("lane")
    local stamps = lane and lane.stamps or 0
    if on and L.stamps and stamps ~= L.stamps then self:startFx("stamp", self.STAMP_TIME, { from = lane.stampFrom or 0 }) end

    L.eff, L.play, L.recording, L.redLine, L.stop, L.pending, L.shelf = eff, play, recording, redLine, stop, pending, shelf
    L.inst = Looper.tracks[Looper.activeTrack] and Looper.tracks[Looper.activeTrack].instrumentId
    L.menuOpen, L.menuPage, L.slotPage = menuOpen, menuOpen and Menu.page or nil, slotPage
    L.playing, L.newFired, L.stamps, L.chipX = Looper.playing, Modes.newFired and true or false, stamps, self.floorChipX
end

-- ---------------------------------------------------------------------------
-- The record line: from the L2 corner round the stage, both ways
-- ---------------------------------------------------------------------------
-- How much of it is drawn (0..1), or nil when it isn't moving
function Chrome:recLine()
    local e, f = self:fxAge("rec")
    if not e then return nil end
    return f.on and out(e) or 1 - out(e)
end

-- The two halves of the stage's frame, from the middle of its top left corner
-- to the middle of the bottom right one: { x, y, x, y, ... }, with how far
-- along each point is. The corners are round, like the frame's.
local FRAME_R, CORNER_STEPS = 6, 8
local frameHalves = { h = nil }

local function halvesOf(h)
    if frameHalves.h == h then return frameHalves end
    local x0, y0, x1, y1, r = SX, SY, SX + SW, SY + h, FRAME_R
    local function half(corners)
        local pts, at = {}, { 0 }
        for _, c in ipairs(corners) do           -- centre, from angle, to angle
            local steps = math_floor(CORNER_STEPS * math.abs(c[4] - c[3]) / 90 + 0.5)
            for i = 0, steps do
                local a = math.rad(c[3] + (c[4] - c[3]) * i / steps)
                pts[#pts + 1], pts[#pts + 2] = c[1] + math_cos(a) * r, c[2] + math_sin(a) * r
            end
        end
        for i = 4, #pts, 2 do
            at[i / 2] = at[i / 2 - 1] + math.sqrt((pts[i - 1] - pts[i - 3]) ^ 2 + (pts[i] - pts[i - 2]) ^ 2)
        end
        return { pts = pts, at = at }
    end
    frameHalves = { h = h,
        half({ { x0 + r, y0 + r, 225, 270 }, { x1 - r, y0 + r, 270, 360 }, { x1 - r, y1 - r, 0, 45 } }),
        half({ { x0 + r, y0 + r, 225, 180 }, { x0 + r, y1 - r, 180, 90 }, { x1 - r, y1 - r, 90, 45 } }),
    }
    return frameHalves
end

-- Where the line's star is on a half when `k` (0..1) of it is drawn, and the
-- number of points passed
local function recEnd(half, k)
    local pts, at = half.pts, half.at
    local d = k * at[#at]
    local n = 1
    while n < #at - 1 and at[n + 1] <= d do n = n + 1 end
    local t = clamp((d - at[n]) / (at[n + 1] - at[n]), 0, 1)
    local i = n * 2 - 1
    return pts[i] + (pts[i + 2] - pts[i]) * t, pts[i + 1] + (pts[i + 3] - pts[i + 1]) * t, n
end

function Chrome:recLineEnds(k)
    local halves = halvesOf(self:geom().stageH)
    local x1, y1 = recEnd(halves[1], k)
    local x2, y2 = recEnd(halves[2], k)
    return x1, y1, x2, y2
end

function Chrome:drawRecLine(k)
    if k <= 0 then return end
    local halves, lg = halvesOf(self:geom().stageH), love.graphics
    self:setColor(Config.COLORS.RED)
    lg.setLineWidth(2)
    for s = 1, 2 do
        local x, y, n = recEnd(halves[s], k)
        local line = {}
        for i = 1, n * 2 do line[i] = halves[s].pts[i] end
        -- (the end can land on the last corner point: a line needs two)
        if n == 1 or math.abs(x - line[n * 2 - 1]) + math.abs(y - line[n * 2]) > 0.01 then
            line[#line + 1], line[#line + 2] = x, y
        end
        lg.line(line)
    end
    lg.setLineWidth(1)
end

-- ---------------------------------------------------------------------------
-- The count-in: four stars in the title's place, joined up one a beat
-- ---------------------------------------------------------------------------
function Chrome:drawCountIn()
    local left = Modes:countInBeats()
    if not self:motionOn() then self.countLit = nil; return false end
    if not left then
        -- all four stay lit while the red line runs out
        if not (self.countLit and self.fx.rec and self.fx.rec.on) then self.countLit = nil; return false end
        left = 0
    else
        self.countLit = true
    end
    local C, lg = Config.COLORS, love.graphics
    local total = 4
    local lit = total - math_min(left, total) + (left > 0 and 1 or 0)
    local env = self:beatEnv()
    self:setColor(C.BG)
    lg.rectangle("fill", 246, 54, 148, 27, 6, 6)
    self:setColor(C.RED, 0.6)
    lg.rectangle("line", 246.5, 54.5, 147, 26, 6, 6)
    for i = 2, total do
        local x, y = 266 + (i - 1) * 36, (i % 2 == 0) and 63.5 or 71.5
        local px, py = x - 36, (i % 2 == 0) and 71.5 or 63.5
        local k = (i < lit and 1) or (i == lit and out((1 - math.sqrt(env)) * 3)) or 0
        self:setColor(C.RED, 0.2)
        lg.line(px, py, x, y)
        if k > 0 then
            self:setColor(C.RED, 0.95)
            lg.setLineWidth(1.5)
            lg.line(px, py, px + (x - px) * k, py + (y - py) * k)
            lg.setLineWidth(1)
        end
    end
    for i = 1, total do
        local x, y = 266 + (i - 1) * 36, (i % 2 == 0) and 63.5 or 71.5
        if i <= lit then
            local b = (i == lit) and env or 0
            self:setColor(C.RED, 0.18 + 0.3 * b)
            lg.circle("fill", x, y, 6 + 6 * b)
            self:drawStarGlint(x, y, 7 + 5 * b, i == lit and C.TEXT or C.RED, 1)
        else
            self:drawDiamond(x, y, 2.6, C.DIM)
        end
    end
    return true
end

-- ---------------------------------------------------------------------------
-- A stamp runs round track C's ring and along its strip
-- ---------------------------------------------------------------------------
-- For a chord from `a` to `b` (0..1 of the lane): where it is drawn to (nil =
-- not reached yet), how brightly it still glows, and whether the star is on it
function Chrome:stampReveal(a, b)
    local e, f = self:fxAge("stamp")
    if not e or a < f.from - 1e-6 then return b, 0, false end
    local span = 1 - f.from
    local edge = f.from + span * smooth(e)
    if edge <= a + 1e-4 then return nil, 0, false end
    return math_min(b, edge), clamp(1 - (edge - a) / (span * 0.5), 0, 1), edge <= b
end

-- ---------------------------------------------------------------------------
-- Drawing (over the stage, the deck and the floor; under the menu)
-- ---------------------------------------------------------------------------
local function ring(self, x, y, r, col, a, wide)
    if a <= 0 then return end
    local lg = love.graphics
    self:setColor(col, a * 0.22)
    lg.setLineWidth(wide or 8)
    lg.circle("line", x, y, r)
    self:setColor(col, a)
    lg.setLineWidth(1.8)
    lg.circle("line", x, y, r)
    lg.setLineWidth(1)
end

-- The next track: the stages scroll like the deck's list. The next track, one
-- row down, comes up from below; track C, over the rows, from above. The star
-- steps along the floor and down the deck with it.
Chrome.STAGE_GAP = 16          -- between two stages scrolling past

-- How far down the new stage and the old one are from home, or nil when the
-- stage stays put
function Chrome:trackShift()
    local e, f = self:fxAge("track")
    if not (e and f.fade) then return nil end
    local down = f.y1 - f.y0
    if down == 0 then down = f.step end
    local d = (down >= 0 and 1 or -1) * (self:geom().stageH + self.STAGE_GAP)
    local k = out(e * 1.05)
    return math_floor(d * (1 - k) + 0.5), -math_floor(d * k + 0.5)
end

function Chrome:drawMovingStage()
    local dy = self:motionOn() and self:trackShift() or 0
    if dy == 0 then return self:drawCenterStage() end
    local clip = Display:pushClip(0, SY - 1, Config.SCREEN_W, self:geom().stageH + 2)
    love.graphics.push()
    love.graphics.translate(0, dy)
    Display.translateY = dy
    self:drawCenterStage()
    Display.translateY = 0
    love.graphics.pop()
    Display:popClip(clip)
end

local function drawTrackMove(self, e, f)
    local C, lg = Config.COLORS, love.graphics
    local TEXT = C.TEXT
    local W, H, top, stageH = Config.SCREEN_W, Config.SCREEN_H, SY - 1, self:geom().stageH + 2
    local _, oy = self:trackShift()
    if oy then
        local fade = 1 - smooth(e * 1.5)
        self:drawOld(0, 0, W, top, fade)
        self:drawOld(0, top + stageH, W, H - top - stageH, fade)
        self:drawOld(0, top + math_max(0, oy), W, stageH - math.abs(oy), 1, 0, oy)
    end
    local a = 1 - math_max(0, (e - 0.55) / 0.45)
    local y = f.y0 + (f.y1 - f.y0) * out(e * 1.36)
    self:setColor(f.col, 0.8 * a)
    lg.rectangle("fill", 11, y - 9, 2.5, 18, 1, 1)
    local floor, x1 = self:geom().floor, self.floorChipX
    local mid = floor and (floor.y + math_floor(floor.h * 0.5))
    for j = 4, 0, -1 do
        local m = out((e - j * 0.05) * 1.36)
        local col, r, k = f.col, 5 - j, 0.35 * a
        if j == 0 then col, r, k = TEXT, 7, a end
        self:drawStarGlint(19, f.y0 + (f.y1 - f.y0) * m, r, col, k)
        if mid and f.x0 and x1 then self:drawStarGlint(f.x0 + (x1 - f.x0) * m, mid, r, col, k) end
    end
end

-- A new instrument opens out of both hands
local function drawSwapMove(self, e, f)
    local H = self:geom().stageH
    local TEXT = Config.COLORS.TEXT
    local R = 10 + 330 * out(e)
    drawOldOutside(self, R, H)
    self:drawOld(0, 0, Config.SCREEN_W, SY - 1, 1 - smooth(e * 2))
    self:drawOld(0, SY + H + 1, Config.SCREEN_W, Config.SCREEN_H - SY - H - 1, 1 - smooth(e * 1.6))
    local clip = Display:pushClip(SX, SY, SW, H)
    for i = 1, 2 do ring(self, i == 1 and LX or RX, CY, R, f.col, 1 - e, 12) end
    Display:popClip(clip)
    self:drawStarGlint(LX, CY, 30 * (1 - e), TEXT, 1 - e)
    self:drawStarGlint(RX, CY, 30 * (1 - e), TEXT, 1 - e)
end

-- A disc lit from the right: `lit` 1 = full moon, 0 = new
local function drawMoonDisc(self, x, y, r, col, lit, a)
    if lit <= 0.01 then return end
    self:setColor(col, 0.55 * a)
    local n, kx = 20, 1 - 2 * lit
    for i = 0, n - 1 do
        local a0, a1 = -math_pi / 2 + math_pi * i / n, -math_pi / 2 + math_pi * (i + 1) / n
        local c0, s0, c1, s1 = math_cos(a0) * r, math_sin(a0) * r, math_cos(a1) * r, math_sin(a1) * r
        love.graphics.polygon("fill", x + c0, y + s0, x + c1, y + s1, x + c1 * kx, y + s1, x + c0 * kx, y + s0)
    end
end

function Chrome:drawMoves()
    if not self:motionOn() then return end
    if next(self.fx) == nil and #self.leaving == 0 and #self.landing == 0 then return end
    local C, lg = Config.COLORS, love.graphics
    local W, H = Config.SCREEN_W, Config.SCREEN_H
    local stageH = self:geom().stageH
    local eff = self:stageMode(Modes.current or "NORMAL")

    if not self:deckCovered() then drawNotes(self) end         -- first: they lie on the deck
    local e, f = self:fxAge("page")
    if e then self:drawOld(0, 0, W, H, 1 - smooth(e)) end
    e = self:fxAge("card")
    if e then self:drawOld(SX, SY, SW, stageH + 1, 1 - smooth(e)) end
    e, f = self:fxAge("track")
    if e then drawTrackMove(self, e, f) end
    e, f = self:fxAge("swap")
    if e then drawSwapMove(self, e, f) end
    e = self:fxAge("shelfDown")
    if e then
        local floor = self:geom().floor
        local top, bottom = self:geom().shelfY - 1, floor and floor.y or H
        local dy = out(e) * self.SHELF_DROP
        self:drawOld(0, top + dy, W, bottom - top - dy, 1, 0, dy)
    end

    local k = self:recLine()
    if k then
        local x1, y1, x2, y2 = self:recLineEnds(k)
        self:drawStarGlint(x1, y1, 11, C.RED, 1); self:drawStarGlint(x1, y1, 6, C.TEXT, 1)
        self:drawStarGlint(x2, y2, 11, C.RED, 1); self:drawStarGlint(x2, y2, 6, C.TEXT, 1)
    end

    -- mutes wane and wax like the effects' moons
    if eff == "MIX" or eff == "FX" then
        for t = 1, 4 do
            e, f = self:fxAge("mute" .. t)
            if e then
                local p = PADS[MUTE_PADS[t]]
                drawMoonDisc(self, p[1], p[2], 23, self:trackColor(t), f.off and 1 - smooth(e) or smooth(e * 1.6),
                    f.off and 1 or 1 - smooth(e * 2.5 - 1.5))
            end
        end
    end

    -- pause: a ring closes on the playhead; play: it opens
    e, f = self:fxAge("transport")
    if e and self.playheadX and not self:deckCovered() then
        local y = 380 + self:deckGeom().dy
        local a = f.on and 1 - e or math_sin(e * math_pi)
        ring(self, self.playheadX, y, f.on and 4 + 22 * out(e) or 26 - 22 * out(e), C.TEXT, 0.9 * a, 6)
        self:drawStarGlint(self.playheadX, y, 6 + 8 * a, C.TEXT, a)
    end

    e = self:fxAge("fresh")
    if e and eff == "NEW" then
        for j = 0, 2 do
            local q = e * 1.4 - j * 0.16
            if q > 0 and q < 1 then
                self:setColor(C.SILVER, (1 - q) * 0.8)
                lg.setLineWidth(2 - j * 0.5)
                lg.circle("line", 320, 162, 34 + 60 * out(q))
            end
        end
        lg.setLineWidth(1)
        self:drawStarGlint(320, 162, 12 + 22 * (1 - e), C.TEXT, 1)
    end

    for _, b in ipairs(BTNS) do
        e, f = self:fxAge("up" .. b)
        if e and self:isPlayMode(eff) and not Input.down[b] then
            local p = PADS[b]
            self:setColor(f.col, 0.6 * (1 - e) ^ 2)
            lg.circle("fill", p[1], p[2], 23)
            self:setColor(f.col, 0.9 * (1 - e))
            lg.setLineWidth(1.5)
            lg.circle("line", p[1], p[2], 26 - 3 * e)
            lg.setLineWidth(1)
        end
    end
end

end
