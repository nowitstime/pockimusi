-- ============================================================================
-- src/ui/chrome/boot.lua — 3D Constellation Starfield Boot Screen
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config  = require("src.config")
local Input   = require("src.input")
local Display = require("src.ui.display")

local math_floor = math.floor
local math_sin   = math.sin
local math_cos   = math.cos
local math_pi    = math.pi
local math_min   = math.min
local math_max   = math.max
local clamp      = Config.clamp

return function(Chrome)

-- ----------------------------------------------------------------------------
-- Boot screen: a dense spiral galaxy; the camera rolls and zooms thousands of
-- times towards one spot on an arm, the stars streaming past; as they spread
-- apart the ones left on screen turn out to be the stars of the name, and
-- lines join them, letter by letter, into a constellation that spells it
-- ----------------------------------------------------------------------------
Chrome.BOOT_TIME = 6.4
Chrome.BOOT_ZOOM = { 0.6, 2.25 }    -- the flight: from a held view of the cloud to the stop
Chrome.BOOT_LINES = { 2.45, 3.75 }  -- the lines draw in over this window

-- The name as a constellation: each letter a list of strokes, each stroke a
-- list of stars in a unit box (x to the right, y down, height 1). The stars
-- are then nudged off the grid and given uneven brightness, as real stars are.
local GLYPHS = {
    P = { { { 0, 1 }, { 0.02, 0.5 }, { 0, 0 }, { 0.6, 0.12 }, { 0.5, 0.46 }, { 0.02, 0.5 } } },
    O = { { { 0.26, 0 }, { 0.66, 0.2 }, { 0.58, 0.86 }, { 0.14, 1 }, { 0, 0.4 }, { 0.26, 0 } } },
    C = { { { 0.66, 0.1 }, { 0.12, 0.12 }, { 0.04, 0.84 }, { 0.66, 0.94 } } },
    K = { { { 0, 0 }, { 0.02, 0.52 }, { 0, 1 } }, { { 0.62, 0 }, { 0.02, 0.52 }, { 0.66, 1 } } },
    I = { { { 0, 0 }, { 0.03, 1 } } },
    M = { { { 0, 1 }, { 0.04, 0 }, { 0.36, 0.58 }, { 0.7, 0.02 }, { 0.72, 1 } } },
    U = { { { 0, 0 }, { 0.08, 0.86 }, { 0.4, 1 }, { 0.66, 0.6 }, { 0.64, 0 } } },
    S = { { { 0.66, 0.14 }, { 0.3, 0 }, { 0.02, 0.24 }, { 0.62, 0.7 }, { 0.34, 1 }, { 0, 0.84 } } },
}
local GLYPH_W = { P = 0.66, O = 0.68, C = 0.68, K = 0.66, I = 0.03, M = 0.72, U = 0.66, S = 0.64 }
local TITLE = "POCKIMUSI"
local LETTER_H, LETTER_GAP = 62, 20           -- on screen, at the end of the zoom
local TITLE_Y = 192
-- The camera, in 3D: a point cloud ahead, the starfield's plane far beyond it
local FOCAL = 420                             -- perspective: screen pixels per unit at distance 1
local CAM_START, CAM_END = -6.8, 34           -- the camera's z: before the cloud, and where it stops
local PLANE_Z = 40                            -- the final starfield's plane
local PLANE_D = PLANE_Z - CAM_END             -- the plane's distance when the camera stops

-- Laid out once: the title's stars and lines (screen space at the stop), the
-- stars round them, and the point cloud (world space)
local BOOT = nil
local function bootData()
    if BOOT then return BOOT end
    local B = { segs = {}, stars = {}, near = {}, cloud = {} }
    local seed = 23
    local function rnd()
        seed = (seed * 16807) % 2147483647
        return seed / 2147483647
    end
    local function gauss() return (rnd() + rnd() + rnd() - 1.5) * 0.8 end
    -- the title, centred, each star nudged and given a magnitude
    local total = 0
    for i = 1, #TITLE do
        total = total + GLYPH_W[TITLE:sub(i, i)] * LETTER_H + (i > 1 and LETTER_GAP or 0)
    end
    local x = 320 - total * 0.5
    local index, length = {}, 0
    for i = 1, #TITLE do
        local ch = TITLE:sub(i, i)
        local base = (rnd() - 0.5) * 10
        for _, stroke in ipairs(GLYPHS[ch]) do
            local prev
            for k = 1, #stroke do
                local key = i .. ":" .. stroke[k][1] .. ":" .. stroke[k][2]
                local st = index[key]
                if not st then
                    st = { x = x + stroke[k][1] * LETTER_H + (rnd() - 0.5) * 7,
                           y = TITLE_Y + base + stroke[k][2] * LETTER_H + (rnd() - 0.5) * 9,
                           mag = 0.6 + rnd() * 0.4, letter = i, lit = math.huge }
                    st.bright = rnd() < 0.75
                    if st.bright then st.mag = 0.85 + rnd() * 0.15 end
                    -- how it looks before a line reaches it: like the field's stars
                    st.pre = (rnd() < 0.15) and (0.85 + rnd() * 0.15) or (0.3 + rnd() ^ 2 * 0.45)
                    index[key] = st
                    B.stars[#B.stars + 1] = st
                end
                if prev then
                    local len = math.sqrt((st.x - prev.x) ^ 2 + (st.y - prev.y) ^ 2)
                    B.segs[#B.segs + 1] = { a = prev, b = st, at = length, len = len }
                    prev.lit = math_min(prev.lit, length)
                    st.lit = math_min(st.lit, length + len)
                    length = length + len
                else
                    st.lit = math_min(st.lit, length)
                end
                prev = st
            end
        end
        x = x + GLYPH_W[ch] * LETTER_H + LETTER_GAP
    end
    B.length = length
    -- the stars round the name: one per cell of a grid over the whole screen
    -- (out past the screen's edges, so it never shows a border while it grows)
    local cell = 36
    for gy = -8, math_floor(480 / cell) + 8 do
        for gx = -10, math_floor(640 / cell) + 10 do
            local sx = gx * cell + 3 + rnd() * (cell - 6)
            local sy = gy * cell + 3 + rnd() * (cell - 6)
            local ok = true
            for _, st in ipairs(B.stars) do
                if math.abs(st.x - sx) < 12 and math.abs(st.y - sy) < 12 then ok = false break end
            end
            if ok then
                -- most stars faint; about one in twelve bright (decoys for the name's)
                local bright = rnd() < 0.085
                B.near[#B.near + 1] = { x = sx, y = sy, bright = bright, tw = rnd() < 0.12,
                                        mag = bright and (0.85 + rnd() * 0.15) or (0.3 + rnd() ^ 2 * 0.45) }
            end
        end
    end
    -- the point cloud: a loose ellipsoid of particles with a few denser
    -- knots in it, round the origin, in front of the camera
    local knots = {}
    for k = 1, 7 do knots[k] = { gauss() * 1.6, gauss() * 0.9, gauss() * 1.6 } end
    for i = 1, 2200 do
        local px, py, pz
        if i % 3 == 0 then
            local kn = knots[(i % 7) + 1]
            px, py, pz = kn[1] + gauss() * 0.45, kn[2] + gauss() * 0.3, kn[3] + gauss() * 0.45
        else
            px, py, pz = gauss() * 2.6, gauss() * 1.4, gauss() * 2.6
        end
        B.cloud[i] = { px, py, pz, 0.35 + rnd() * 0.65, (i * 0.618) % 6.283 }
    end
    -- loose particles all the way from the cloud to the plane, to stream past
    for i = 1, 500 do
        local d = 1 + rnd() * (PLANE_Z - 6)
        B.cloud[#B.cloud + 1] = { gauss() * 6, gauss() * 4.5, d, 0.4 + rnd() * 0.6, (i * 0.37) % 6.283, loose = true }
    end
    BOOT = B
    return B
end

function Chrome:startBoot()
    self.bootStart = love.timer.getTime()
    self.bootDone = false
    self.bootStats = nil
end

-- The boot screen is (or is about to be) up
function Chrome:bootActive()
    if self.bootDone then return false end
    return (self.mockOpt and self.mockOpt.BOOT == "ON") or self.bootPreview or false
end

-- Up and hiding everything: the app under it needn't be drawn
function Chrome:bootCovering()
    if not self:bootActive() then return false end
    if not self.bootStart then return true end
    return love.timer.getTime() - self.bootStart < self.BOOT_TIME - 0.5
end

-- Before the sounds are generated (love.load): show the boot screen's
-- opening frame at once, so the screen isn't black while the app loads.
-- The animation itself starts with the first real frame.
function Chrome:showBootFrame()
    if not self:bootActive() or not love.graphics.present then return end
    Display:draw(function() self:drawBoot() end)
    love.graphics.present()
    self.bootStart, self.bootStats = nil, nil
end

-- How the boot screen ran, to the log (log.txt on the device)
local function bootReport(self, e, how)
    local st = self.bootStats
    if not st then return end
    local fps = (st.frames > 1 and st.time > 0) and ((st.frames - 1) / st.time) or 0
    print(string.format("[Pockimusi] boot screen: %s at %.1fs, %d frames, %.0f fps%s",
        how, e, st.frames, fps, st.lite and " (lite: fewer stars, no streaks)" or ""))
end

-- Frames slower than this (seconds) for the first moments: draw it lighter
Chrome.BOOT_SLOW_FRAME = 1 / 28
-- The particles drawn with points, without making garbage every frame
local function pointList(pool, list, n, x, y, r, g, b, a)
    local t = pool[n]
    if not t then t = {}; pool[n] = t end
    t[1], t[2], t[3], t[4], t[5], t[6] = x, y, r, g, b, a
    list[n] = t
end
local function trimList(list, n)
    for i = #list, n + 1, -1 do list[i] = nil end
end

-- Run from love.update() before Modes/Instruments so skipping the boot screen
-- Free boot geometry/particle pools (~6,500 tables / ~1 MB) once the boot
-- sequence is finished so they don't bloat every subsequent GC mark cycle.
local function releaseBootMemory(self)
    BOOT = nil
    self.bootPool = nil
    self.bootStats = nil
end

local function bootProgress(self, t)
    local z0, z1 = self.BOOT_ZOOM[1], self.BOOT_ZOOM[2]
    return clamp((t - z0) / (z1 - z0), 0, 1)
end

local function bootCamZ(self, t)
    local z0 = self.BOOT_ZOOM[1]
    local drift = math_min(t, z0) * 0.8                          -- creeping in while held
    local p = bootProgress(self, t)
    p = p * p * (3 - 2 * p)                                      -- slow start, slow stop
    return CAM_START + drift + (CAM_END - CAM_START - z0 * 0.8) * p
end

-- never fires a note, pauses playback, or triggers a mode action on that frame.
function Chrome:updateBoot()
    if self:bootActive() then
        local now = love.timer.getTime()
        if not self.bootStart then self.bootStart = now end
        local e = now - self.bootStart
        local skipped
        if e > 0.3 then
            local list = Input.BUTTON_LIST
            if list then
                for i = 1, #list do
                    local b = list[i]
                    if Input.pressed[b] then e = self.BOOT_TIME; skipped = b; break end
                end
            end
        end
        if e >= self.BOOT_TIME then
            bootReport(self, now - self.bootStart, skipped and ("skipped with " .. skipped) or "done")
            self.bootDone, self.bootPreview = true, false
            releaseBootMemory(self)
            if skipped then self._bootSwallow = true end
        end
        return true
    end
    if self._bootSwallow then
        local list = Input.BUTTON_LIST
        if list then
            for i = 1, #list do
                if Input.down[list[i]] then return true end
            end
        end
        self._bootSwallow = false
    end
    return false
end

function Chrome:drawBoot()
    if self.bootDone then return end
    if not self:bootActive() then
        self.bootDone = true
        releaseBootMemory(self)
        return
    end
    local now = love.timer.getTime()
    if not self.bootStart then self.bootStart = now end
    local e = now - self.bootStart
    -- frame timing: after the first few frames, go lite if they are slow
    local st = self.bootStats
    if not st then
        st = { frames = 0, time = 0, last = now, lite = false }
        self.bootStats = st
    end
    st.frames = st.frames + 1
    if st.frames > 1 then st.time = st.time + (now - st.last) end
    st.last = now
    if not st.lite and st.frames == 8 and st.time / 7 > self.BOOT_SLOW_FRAME then
        st.lite = true
        print(string.format("[Pockimusi] boot screen: slow frames (%.0f ms), drawing it lite", st.time / 7 * 1000))
    end
    if e >= self.BOOT_TIME then
        bootReport(self, now - self.bootStart, "done")
        self.bootDone, self.bootPreview = true, false
        releaseBootMemory(self)
        return
    end
    local lite = st.lite
    local C = Config.COLORS
    local lg = love.graphics
    local B = bootData()
    local out = (e > self.BOOT_TIME - 0.5) and ((self.BOOT_TIME - e) / 0.5) or 1
    local fadeIn = clamp(e / 0.3, 0, 1)

    -- the flight: a slow drift, a sharp acceleration through the cloud, and
    -- a long brake onto the starfield (hoisted helpers avoid per-frame UCLO)
    local cz = bootCamZ(self, e)
    local czPrev = bootCamZ(self, e - 1 / 30)
    local speed = (cz - czPrev) * 30                              -- units per second
    -- the cloud turns slowly about its vertical axis while we approach
    local yaw = e * 0.35
    local cy, sy = math_cos(yaw), math_sin(yaw)

    self:setColor(C.BG, out)
    lg.rectangle("fill", 0, 0, 640, 480)

    -- the particles: crisp square points, brighter when nearer; while the
    -- camera rushes, a streak to where each was a moment ago
    local warp = lite and 0 or clamp((speed - 6) / 30, 0, 1)
    self.bootPool = self.bootPool or { pool = {}, pts = {}, faint = {}, bright = {}, poolF = {}, poolB = {} }
    local P = self.bootPool
    local pts, np = P.pts, 0
    local near = 0.25
    lg.setLineWidth(1)
    local stride = lite and 3 or 1
    for ci = 1, #B.cloud, stride do
        local p = B.cloud[ci]
        local wx, wy, wz = p[1], p[2], p[3]
        if not p.loose then
            wx, wz = wx * cy - wz * sy, wx * sy + wz * cy
        end
        local d = wz - cz
        if d > near then
            local x, y = 320 + FOCAL * wx / d, 240 + FOCAL * wy / d
            if x > -60 and x < 700 and y > -60 and y < 540 then
                local depth = clamp(1.4 - d / 14, 0.25, 1)
                local tw = 0.85 + 0.15 * math_sin(now * 3 + p[5])
                local a = p[4] * depth * tw * fadeIn * out
                -- loose particles appear only once the flight is under way
                if p.loose then a = a * clamp((cz - CAM_START - 1.5) / 4, 0, 1) end
                if a > 0.01 then
                    if warp > 0.05 then
                        local dPrev = wz - (cz - speed * 0.035 * (1 + warp))
                        if dPrev > near then
                            local x2, y2 = 320 + FOCAL * wx / dPrev, 240 + FOCAL * wy / dPrev
                            lg.setColor(0.62, 0.86, 1.0, a * 0.32 * warp)
                            lg.line(x, y, x2, y2)
                        end
                    end
                    np = np + 1
                    pointList(P.pool, pts, np, x, y, 0.7, 0.9, 1.0, lite and math_min(1, a * 1.4) or a)
                end
            end
        end
    end
    trimList(pts, np)
    lg.setColor(1, 1, 1, 1)          -- per-point colours are multiplied by this
    lg.setPointSize(2)
    if np > 0 then lg.points(pts) end
    lg.setPointSize(1)

    -- the starfield's plane: the name's stars and the ones round them, all
    -- alike; they fill the screen as the camera brakes onto them
    local dPlane = PLANE_Z - cz
    local scale = PLANE_D / dPlane                                -- 1 at the stop
    local arrive = clamp((scale - 0.3) / 0.6, 0, 1)
    local function place(px, py)
        return 320 + (px - 320) * scale, 240 + (py - 240) * scale
    end
    local L1, L2 = self.BOOT_LINES[1], self.BOOT_LINES[2]
    local lineT = clamp((e - L1) / (L2 - L1), 0, 1)
    local drawn = lineT * B.length
    local rate = B.length / (L2 - L1)                             -- line length per second
    -- once the name is drawn, the field dims a little so it stands out
    local settle = clamp((e - L2) / 0.6, 0, 1)
    local fieldDim = 1 - 0.4 * settle
    -- a shimmer runs along the name from left to right, once
    local waveX = -100 + (e - L2 - 0.35) * 520
    if arrive > 0 then
        local faint, bright, nf, nb = P.faint, P.bright, 0, 0
        for _, sn in ipairs(B.near) do
            local x, y = place(sn.x, sn.y)
            if x > -4 and x < 644 and y > -4 and y < 484 then
                local tw = sn.tw and (0.55 + 0.45 * math_sin(now * 3.1 + sn.x * 0.7)) or (0.88 + 0.12 * math_sin(now * 2 + sn.x))
                local a = sn.mag * tw * arrive * fieldDim * out
                if sn.bright then nb = nb + 1; pointList(P.poolB, bright, nb, x, y, 0.94, 0.96, 1.0, a)
                else nf = nf + 1; pointList(P.poolF, faint, nf, x, y, 0.86, 0.9, 1.0, a) end
            end
        end
        for _, sn in ipairs(B.stars) do
            if lineT <= 0 or drawn < sn.lit then
                local x, y = place(sn.x, sn.y)
                local a = sn.pre * arrive * fieldDim * out
                if sn.pre > 0.8 then nb = nb + 1; pointList(P.poolB, bright, nb, x, y, 0.94, 0.96, 1.0, a)
                else nf = nf + 1; pointList(P.poolF, faint, nf, x, y, 0.94, 0.96, 1.0, a) end
            end
        end
        trimList(faint, nf); trimList(bright, nb)
        lg.setColor(1, 1, 1, 1)
        lg.setPointSize(1.6)
        if nf > 0 then lg.points(faint) end
        lg.setPointSize(1)
        -- bright stars as small round dots with a faint halo
        for _, b in ipairs(bright) do
            lg.setColor(b[3], b[4], b[5], b[6] * 0.25)
            lg.circle("fill", b[1], b[2], 2.6, 10)
            lg.setColor(b[3], b[4], b[5], b[6])
            lg.circle("fill", b[1], b[2], 1.4, 8)
        end

        -- the lines: a spark traces each one, leaving a fine silver hairline
        for _, sg in ipairs(B.segs) do
            local k = clamp((drawn - sg.at) / sg.len, 0, 1)
            if lineT >= 1 or k > 0.999 then k = 1 end            -- finished (no spark left behind)
            if lineT > 0 and k > 0 then
                local ax, ay = place(sg.a.x, sg.a.y)
                local bx, by = place(sg.b.x, sg.b.y)
                local hx, hy = ax + (bx - ax) * k, ay + (by - ay) * k
                lg.setLineWidth(1)
                self:setColor(C.SILVER, 0.6 * out)
                lg.line(ax, ay, hx, hy)
                if k < 1 then
                    -- the spark: a brighter tail and a glint at the head
                    local tail = math_min(1, 16 / math.max(sg.len, 1))
                    local tk = math.max(0, k - tail)
                    lg.setLineWidth(2)
                    self:setColor(C.TEXT, 0.9 * out)
                    lg.line(ax + (bx - ax) * tk, ay + (by - ay) * tk, hx, hy)
                    lg.setLineWidth(1)
                    self:drawStarGlint(hx, hy, 4, C.TEXT, out)
                end
            end
        end
        lg.setLineWidth(1)

        -- the name's stars: as the spark reaches one it flares, a cross of
        -- light that settles; then the shimmer passes over them
        for _, st in ipairs(B.stars) do
            if lineT > 0 and drawn >= st.lit then
                local x, y = place(st.x, st.y)
                local since = (drawn - st.lit) / rate + math.max(0, e - L2)
                local flare = math.exp(-since * 5)
                local wave = math.exp(-((x - waveX) / 36) ^ 2)
                local base = 2 + st.mag * 2.2
                local tw = 0.9 + 0.1 * math_sin(now * 2.6 + st.x)
                self:drawStarGlint(x, y, base + flare * 4 + wave * 2.5, C.TEXT, math_min(1, (0.75 + 0.25 * st.mag) * tw + wave * 0.3) * out)
                local spike = flare * 12 + wave * 6
                if spike > 0.5 then
                    lg.setLineWidth(1)
                    self:setColor(C.TEXT, math_min(1, flare + wave * 0.5) * 0.55 * out)
                    lg.line(x - spike, y, x + spike, y)
                    lg.line(x, y - spike, x, y + spike)
                end
            end
        end
    end

    -- underneath, once the name is drawn
    local subIn = clamp((e - self.BOOT_LINES[2] + 0.1) / 0.45, 0, 1)
    if subIn > 0 then
        local sub = "POCKET  -  MUSIC"
        lg.setFont(self.fontSmall)
        self:setColor(C.MUTED, subIn * out)
        lg.print(sub, math_floor(320 - self.fontSmall:getWidth(sub) * 0.5), TITLE_Y + LETTER_H + 38)
        self:setColor(C.SILVER, subIn * 0.4 * out)
        lg.line(250, TITLE_Y + LETTER_H + 64, 390, TITLE_Y + LETTER_H + 64)
        self:drawDiamond(320, TITLE_Y + LETTER_H + 64, 2.5, { C.SILVER[1], C.SILVER[2], C.SILVER[3], subIn * 0.8 * out })
    end
end


end
