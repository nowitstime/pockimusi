-- ============================================================================
-- src/ui/chrome/moonstage.lua — Settings pages in moonlight (TEST: PAGES)
-- (part of src/ui/chrome.lua: adds Chrome:drawModeStage())
--
-- Colour means playing; a settings page (CLOCK, TRACK, MIX, LIVE FX, ERASE,
-- FRESH, the menu) washes the instrument's world into moonlight, keeping a
-- trace of its colour so you still know whose page it is.
--   MOON    the instrument's sky as thin silver line art (the same 1 px
--           vector line as the D-pad star) over a ground with a trace of
--           its colour (default)
--   TINT    the same sky, filled, nearly grey
--   COLOUR  the sky in full colour (before 2026-12-02)
--
-- MOON draws the instrument's own sky and halo code, with the drawing calls
-- swapped for a moment: every filled shape is laid down like a paper cutout,
-- its outline in silver (brighter for brighter shapes) and a fill in the
-- ground colour hiding the lines it covers; same-colour runs share one outline. A dark shape (a crescent's
-- cut, the stage itself) only fills, so it carves cleanly. Vector lines, so
-- they are as smooth as the rest of the screen at any size.
-- ============================================================================

local Config  = require("src.config")
local Display = require("src.ui.display")

local math_min, math_max, math_floor = math.min, math.max, math.floor

return function(Chrome)

local SX, SY, SW = 9, 51, 622              -- the stage, inside its frame (height: Chrome:geom)

local WHITE = { 1, 1, 1, 1 }

-- A colour pulled most of the way to grey (keep = how much hue stays)
function Chrome.moonColor(col, keep)
    local l = 0.299 * col[1] + 0.587 * col[2] + 0.114 * col[3]
    local s = Config.COLORS.SILVER
    local g = { l * s[1] / 0.9, l * s[2] / 0.9, l * s[3] / 0.9 }
    return {
        math_min(1, g[1] + (col[1] - g[1]) * keep),
        math_min(1, g[2] + (col[2] - g[2]) * keep),
        math_min(1, g[3] + (col[3] - g[3]) * keep),
        1.0,
    }
end
local moonColor = Chrome.moonColor

-- A queued polygon's points, flat: { x1, y1, x2, y2, ... }
local function polyPoints(e)
    if type(e[2]) == "table" then return e[2] end
    return { unpack(e, 2) }
end

-- The outline of polygons that tile one shape: every edge two pieces share
-- (in either direction) is inside it and drops out; what is left is chained
-- into runs of points, closed where they come back round. Uses exact integer
-- point keys (0.01 px grid) and nested edge tables to avoid per-frame string
-- formatting/concatenation.
local function ptKey(x, y)
    return math_floor(x * 100 + 0.5) * 1048576 + (math_floor(y * 100 + 0.5) + 524288)
end

local function outlineOf(polys)
    local pos, count, edges = {}, {}, {}
    for _, pts in ipairs(polys) do
        local n = #pts / 2
        for i = 1, n do
            local j = i % n + 1
            local x1, y1, x2, y2 = pts[2 * i - 1], pts[2 * i], pts[2 * j - 1], pts[2 * j]
            local a, b = ptKey(x1, y1), ptKey(x2, y2)
            if a ~= b then
                pos[a], pos[b] = { x1, y1 }, { x2, y2 }
                local lo, hi = a < b and a or b, a < b and b or a
                local row = count[lo]
                if not row then row = {}; count[lo] = row end
                local c = row[hi]
                if not c then
                    edges[#edges + 1] = { lo, hi }
                    row[hi] = 1
                else
                    row[hi] = c + 1
                end
            end
        end
    end
    local nbr = {}                                -- the outline's edges, by point
    for _, e in ipairs(edges) do
        if count[e[1]][e[2]] == 1 then
            local n1 = nbr[e[1]]; if not n1 then n1 = {}; nbr[e[1]] = n1 end
            local n2 = nbr[e[2]]; if not n2 then n2 = {}; nbr[e[2]] = n2 end
            n1[#n1 + 1] = e[2]
            n2[#n2 + 1] = e[1]
        end
    end
    local used, runs = {}, {}
    local function isUsed(a, b)
        local lo, hi = a < b and a or b, a < b and b or a
        local r = used[lo]
        return r and r[hi]
    end
    local function markUsed(a, b)
        local lo, hi = a < b and a or b, a < b and b or a
        local r = used[lo]
        if not r then r = {}; used[lo] = r end
        r[hi] = true
    end
    for _, e in ipairs(edges) do
        if count[e[1]][e[2]] == 1 and not isUsed(e[1], e[2]) then
            local run, start, cur = {}, e[1], e[1]
            run[1], run[2] = pos[cur][1], pos[cur][2]
            repeat
                local nxt
                for _, c in ipairs(nbr[cur]) do
                    if not isUsed(cur, c) then nxt = c; break end
                end
                if not nxt then break end
                markUsed(cur, nxt)
                cur = nxt
                if cur ~= start then
                    run[#run + 1] = pos[cur][1]
                    run[#run + 1] = pos[cur][2]
                end
            until cur == start
            run.closed = (cur == start)
            runs[#runs + 1] = run
        end
    end
    return runs
end

-- Run fn with love.graphics turned into a line-art pen (see the header).
-- The sky is drawn in WHITE, so a shape's colour tells how bright it was.
-- Shapes drawn one after another in the same colour (a cloud's puffs, a
-- sun's rays) are outlined as one: their outlines go down 2 px wide, then
-- their fills cover the inner half, leaving a 1 px line on the outside of
-- the group only. Polygons are different: a pointed shape is often filled
-- in pieces (a star as a fan of triangles, a crown or a flame as strips),
-- and outlining each piece forks every point into prongs. So a group's
-- polygons are joined into one outline (the edges two pieces share drop
-- out) and drawn as a 1 px line after the fills, with sharp, single points.
--
-- Pen state and love.graphics wrappers are hoisted to module scope so we
-- don't allocate ~15 closures every frame on settings pages.
local laOrig = {}
local laGround, laLine
local laCr, laCg, laCb, laCa = 1, 1, 1, 1
local laBatch, laBn = {}, 0
local laBr, laBg, laBb, laBa

local function laPenAlpha(r, gg, b, a)
    local floor = Chrome.STAGE_SHADE + 0.05     -- the stage and its cuts
    local l = 0.299 * r + 0.587 * gg + 0.114 * b
    if l <= floor then return 0 end
    local k = math_min(1, (l - floor) / (0.55 - floor))
    return (0.22 + 0.48 * k) * math_min(1, a * 1.6)
end

local function laDrawShape(e, mode)
    if e[1] == "arc" then
        if mode == "fill" then laOrig.arc("fill", e[2], unpack(e, 3))
        else laOrig.arc("line", "open", unpack(e, 3)) end
    else
        laOrig[e[1]](mode, unpack(e, 2))
    end
end

local function laFlush()
    if laBn == 0 then return end
    local pa = laPenAlpha(laBr, laBg, laBb, laBa)
    local polys = {}
    for i = 1, laBn do
        if laBatch[i][1] == "polygon" then polys[#polys + 1] = polyPoints(laBatch[i]) end
    end
    if pa > 0 then
        laOrig.setColor(laLine[1], laLine[2], laLine[3], pa)
        laOrig.setLineWidth(2)
        for i = 1, laBn do
            if laBatch[i][1] ~= "polygon" then laDrawShape(laBatch[i], "line") end
        end
        laOrig.setLineWidth(1)
    end
    if laBa >= 0.35 then
        laOrig.setColor(laGround[1], laGround[2], laGround[3], 1)
        for i = 1, laBn do laDrawShape(laBatch[i], "fill") end
    elseif pa > 0 then
        -- a faint glow layer: no cutout, a thin line only
        laOrig.setColor(laLine[1], laLine[2], laLine[3], pa * 0.6)
        for i = 1, laBn do
            if laBatch[i][1] ~= "polygon" then laDrawShape(laBatch[i], "line") end
        end
    end
    if pa > 0 and #polys > 0 then
        laOrig.setColor(laLine[1], laLine[2], laLine[3], pa)
        for _, run in ipairs(outlineOf(polys)) do
            if run.closed and #run >= 6 then laOrig.polygon("line", run)
            elseif #run >= 4 then laOrig.line(run) end
        end
    end
    for i = 1, laBn do laBatch[i] = nil end
    laBn = 0
end

local function laAdd(e)
    if laBn > 0 and (laBr ~= laCr or laBg ~= laCg or laBb ~= laCb or laBa ~= laCa) then laFlush() end
    laBr, laBg, laBb, laBa = laCr, laCg, laCb, laCa
    laBn = laBn + 1
    laBatch[laBn] = e
end

local function laLineNow(fn2, ...)
    laFlush()
    local pa = laPenAlpha(laCr, laCg, laCb, laCa)
    if pa > 0 then
        laOrig.setColor(laLine[1], laLine[2], laLine[3], pa)
        fn2(...)
    end
end

local laWrappers = {
    setColor = function(r, gg, b, a)
        if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
        laCr, laCg, laCb, laCa = r or 1, gg or 1, b or 1, a or 1
    end,
    setLineWidth = function() end,             -- one weight, like the star
    arc = function(mode, a2, ...)
        local kind, rest = "open", { a2, ... }
        if type(a2) == "string" then kind, rest = a2, { ... } end
        if mode == "fill" then return laAdd({ "arc", kind, unpack(rest) }) end
        laLineNow(laOrig.arc, "line", kind == "pie" and "open" or kind, unpack(rest))
    end,
    line = function(...) laLineNow(laOrig.line, ...) end,
    -- a clip change must not catch shapes queued before it
    setScissor = function(...) laFlush(); return laOrig.setScissor(...) end,
    intersectScissor = function(...) laFlush(); return laOrig.intersectScissor(...) end,
}
for _, name in ipairs({ "polygon", "circle", "ellipse", "rectangle" }) do
    laWrappers[name] = function(mode, ...)
        if mode == "fill" then return laAdd({ name, ... }) end
        laLineNow(laOrig[name], "line", ...)
    end
end

-- A moon phase is lit in thin strips; outlined strip by strip its horns
-- grow whiskers. In line art it is a cutout disc, its rim, and the one
-- curve where light meets dark.
local function laDrawMoonPhase(self, x, y, r, f, col, base)
    laFlush()
    if base then
        self:setColor(base)
        if laCa >= 0.35 then
            laOrig.setColor(laGround[1], laGround[2], laGround[3], 1)
            laOrig.circle("fill", x, y, r)
        end
    end
    self:setColor(col)
    local pa = laPenAlpha(laCr, laCg, laCb, laCa)
    if pa <= 0 then return end
    laOrig.setColor(laLine[1], laLine[2], laLine[3], pa)
    laOrig.circle("line", x, y, r)
    if f > 0.02 and f < 0.98 then
        local k, pts = 1 - 2 * f, {}
        for i = 0, 12 do
            local a = -math.pi * 0.5 + math.pi * i / 12
            pts[#pts + 1] = x + math.cos(a) * r * k
            pts[#pts + 1] = y + math.sin(a) * r
        end
        laOrig.line(pts)
    end
end

local function asLineArt(fn, ground, line)
    local g = love.graphics
    for k in pairs(laWrappers) do
        laOrig[k] = g[k]
        g[k] = laWrappers[k]
    end
    laGround, laLine = ground, line
    laCr, laCg, laCb, laCa = 1, 1, 1, 1
    laBn = 0
    local drawMoonPhase = Chrome.drawMoonPhase
    Chrome.drawMoonPhase = laDrawMoonPhase

    laOrig.setLineWidth(1)
    local join = g.getLineJoin()
    g.setLineJoin("miter")
    local ok, err = pcall(function() fn(); laFlush() end)
    g.setLineJoin(join)
    for k in pairs(laWrappers) do g[k] = laOrig[k] end
    Chrome.drawMoonPhase = drawMoonPhase
    laOrig.setLineWidth(1)
    if not ok then error(err, 0) end
end

-- Draw fn into a picture of its own, then lay that down at alpha, so a
-- layered drawing fades as one sheet (its shapes don't show through each
-- other). Falls back to drawing fn directly past halfway without canvases.
local fadeCanvas
function Chrome:drawFaded(alpha, fn)
    if alpha <= 0.003 then return end
    if alpha >= 0.997 then return fn() end
    local g = love.graphics
    local prev = g.getCanvas()
    local w, h, dpi
    if prev then
        w, h, dpi = prev:getWidth(), prev:getHeight(), prev:getDPIScale()
    else
        w, h, dpi = g.getWidth(), g.getHeight(), g.getDPIScale()
    end
    if not (fadeCanvas and fadeCanvas:getWidth() == w and fadeCanvas:getHeight() == h
            and fadeCanvas:getDPIScale() == dpi) then
        if fadeCanvas then fadeCanvas:release() end
        local ok, c = pcall(g.newCanvas, w, h, { dpiscale = dpi })
        fadeCanvas = ok and c or nil
    end
    if not fadeCanvas then
        if alpha >= 0.5 then fn() end
        return
    end
    local sx, sy, sw, sh = g.getScissor()
    g.setScissor()
    g.setCanvas(fadeCanvas)
    g.clear(0, 0, 0, 0)
    if sx then g.setScissor(sx, sy, sw, sh) end
    Chrome._inFade = true
    local ok, err = pcall(fn)
    Chrome._inFade = false
    g.setScissor()
    if prev then g.setCanvas(prev) else g.setCanvas() end
    if sx then g.setScissor(sx, sy, sw, sh) end
    if not ok then error(err, 0) end
    g.push()
    g.origin()
    g.setBlendMode("alpha", "premultiplied")
    g.setColor(alpha, alpha, alpha, alpha)
    g.draw(fadeCanvas, 0, 0)
    g.setBlendMode("alpha")
    g.pop()
    g.setColor(1, 1, 1, 1)
end

local drawMoonLineArt

-- Crossing between a playing page and a settings page, the instrument's
-- colourful sky and its moonlit one fade into each other (TEST: MOTION):
-- the colour sky goes down, the moon stage over it at the moon amount.
-- With separate LRU slots for "play" and "moon", both stages blit directly
-- with premultiplied alpha (2 quads, 0 KB alloc, 0 fadeCanvas FBO switch);
-- falls back to drawFaded only when canvases are unavailable.
local function crossfade(self, m, def, instCol, lx, ly, rx, ry)
    local drawn = self:drawStageMood(def, instCol, lx, ly, rx, ry)
    local style = self.mockOpt.PAGES or "MOON"
    if style == "MOON" and not self.stageCacheOff then
        if self:drawStageCachedAlpha("moon", drawMoonLineArt, def, instCol, lx, ly, rx, ry, m) then
            return drawn
        end
    end
    self:drawFaded(m, function() self:drawMoonStage(def, instCol, lx, ly, rx, ry) end)
    return drawn
end

-- The stage under a playing page; returns whether an instrument sky was drawn
function Chrome:drawPlayStage(def, instCol, lx, ly, rx, ry)
    local m = self.moonFade and self:moonFade()
    if m then return crossfade(self, m, def, instCol, lx, ly, rx, ry) end
    return self:drawStageMood(def, instCol, lx, ly, rx, ry)
end

-- The stage under a settings page; returns whether an instrument sky was drawn
function Chrome:drawModeStage(def, instCol, lx, ly, rx, ry)
    local m = self.moonFade and self:moonFade()
    if m then return crossfade(self, m, def, instCol, lx, ly, rx, ry) end
    return self:drawMoonStage(def, instCol, lx, ly, rx, ry)
end

-- MOON: a ground with a trace of the instrument's colour, then line art
drawMoonLineArt = function(self, def, instCol, lx, ly, rx, ry)
    local ground = Config.shade(moonColor(instCol, 0.4), Chrome.STAGE_SHADE * 0.8)
    self:setColor(ground)
    love.graphics.rectangle("fill", SX, SY, SW, self:geom().stageH - 2, 6, 6)
    local line = moonColor(instCol, 0.18)
    local s = Config.COLORS.SILVER
    line = { (line[1] + s[1]) * 0.5, (line[2] + s[2]) * 0.5, (line[3] + s[3]) * 0.5 }
    local drawn = false
    asLineArt(function()
        drawn = self:drawStageMoodDirect(def, WHITE, lx, ly, rx, ry)
    end, ground, line)
    love.graphics.setColor(1, 1, 1, 1)
    return drawn
end

-- ---------------------------------------------------------------------------
-- Per-kind stage backdrop cache (separate "play" and "moon" slots).
-- Keeping one dedicated slot per kindTag stops "play" and "moon" from
-- evicting or clobbering each other's stillness check (e.g. during Menu or
-- Play<->Settings crossfades), while reusing each slot's canvas across
-- instrument/colour changes with zero extra VRAM allocations.
-- ---------------------------------------------------------------------------
local stageCache = {
    gen = 0,
    slots = {},           -- [kindTag] = { canvas, key = {}, lastKey = {}, x, y, drawn }
    curKey = {},
    noMSAA = {},          -- [wantMSAA] = true if GPU can't match window MSAA on FBOs
}
local KEY_N = 23

-- Throw cached pictures away (the window changed, or the app came back and the
-- GPU may have dropped them)
function Chrome:invalidateStageCache()
    stageCache.gen = stageCache.gen + 1
    if self.panelCache then self.panelCache:invalidate() end
end

local function sameKey(a, b)
    if not (a and b) then return false end
    for i = 1, KEY_N do
        if a[i] ~= b[i] then return false end
    end
    return true
end

local function copyKey(dst, src)
    for i = 1, KEY_N do dst[i] = src[i] end
end

local function getSlot(kindTag)
    local tag = kindTag or "moon"
    local s = stageCache.slots[tag]
    if not s then
        s = { key = {}, lastKey = {} }
        stageCache.slots[tag] = s
    end
    return s
end

-- Everything the picture depends on, or nil when it can't be kept (no
-- canvases or transforms here, a turned or skewed transform, a fade)
local function stageKey(self, kindTag, def, col, lx, ly, rx, ry)
    if Chrome._inFade then return nil end
    local g = love.graphics
    if not (g.transformPoint and g.getCanvas and g.setCanvas and g.newCanvas) then return nil end
    local ox, oy = g.transformPoint(0, 0)
    if not oy then return nil end
    local ax, ay = g.transformPoint(1, 0)
    local bx, by = g.transformPoint(0, 1)
    if not (ay and by) or ay ~= oy or bx ~= ox then return nil end
    local target = g.getCanvas()
    local msaa, dpi, tw, th
    if target then
        msaa = target.getMSAA and target:getMSAA() or 0
        dpi = target.getDPIScale and target:getDPIScale() or 1
        tw, th = target:getWidth(), target:getHeight()
    else
        if stageCache.winGen ~= stageCache.gen then    -- asked once per window
            local win, flags = love.window, nil
            if win and win.getMode then flags = select(3, win.getMode()) end
            stageCache.winMSAA, stageCache.winGen = (flags and flags.msaa) or 0, stageCache.gen
        end
        msaa = stageCache.winMSAA
        dpi = g.getDPIScale and g.getDPIScale() or 1
        tw, th = g.getWidth and g.getWidth(), g.getHeight and g.getHeight()
    end
    if not (tw and th) or stageCache.noMSAA[msaa] then return nil end
    local scx, scy = ax - ox, by - oy
    local dx = (Display.translateX or 0) * scx
    local dy = (Display.translateY or 0) * scy
    local baseOx, baseOy = ox - dx, oy - dy
    local s = Config.COLORS.SILVER
    local k = stageCache.curKey
    k[1] = def and def.id or false
    k[2], k[3], k[4] = col[1], col[2], col[3]
    k[5], k[6] = self:geom().stageH, Chrome.STAGE_SHADE
    k[7], k[8], k[9], k[10] = baseOx, baseOy, scx, scy
    k[11], k[12], k[13], k[14] = msaa, dpi, tw, th
    k[15], k[16], k[17], k[18] = lx, ly, rx, ry
    k[19], k[20], k[21] = s[1], s[2], s[3]
    k[22] = stageCache.gen
    k[23] = kindTag or "moon"
    return k, target, dx, dy
end

-- Draw a static stage backdrop into its kindTag's cache slot, pixel for pixel
local function buildStage(self, slot, key, target, drawFn, def, instCol, lx, ly, rx, ry)
    local g = love.graphics
    local ox, oy, scx, scy, msaa, dpi = key[7], key[8], key[9], key[10], key[11], key[12]
    local bottom = SY + math_max(self:geom().stageH - 2, 271)
    local x0, y0 = ox + (SX - 2) * scx, oy + (SY - 2) * scy
    local x1, y1 = ox + (SX + SW + 2) * scx, oy + (bottom + 2) * scy
    local px0 = math_floor(math_min(x0, x1) * dpi)
    local py0 = math_floor(math_min(y0, y1) * dpi)
    local pw = math.ceil(math_max(x0, x1) * dpi) - px0
    local ph = math.ceil(math_max(y0, y1) * dpi) - py0
    if pw <= 0 or ph <= 0 then return false end
    local cw = math.ceil(pw / dpi)
    local ch = math.ceil(ph / dpi)
    local c = slot.canvas
    if not (c and c:getWidth() == cw and c:getHeight() == ch
            and c:getMSAA() == msaa and c:getDPIScale() == dpi) then
        if c then c:release() end
        slot.canvas = nil
        local ok
        ok, c = pcall(g.newCanvas, cw, ch, { dpiscale = dpi, msaa = msaa })
        if not ok or not c or c:getMSAA() ~= msaa then
            -- this GPU can't smooth a canvas like the screen: draw directly
            if ok and c then c:release() end
            stageCache.noMSAA[msaa] = true
            return false
        end
        c:setFilter("nearest", "nearest")
        slot.canvas = c
    end
    local cx, cy = px0 / dpi, py0 / dpi
    local onCanvas, dox, doy, dscale = Display.onCanvas, Display.offsetX, Display.offsetY, Display.scale
    local dtx, dty = Display.translateX, Display.translateY
    Display.offsetX = (onCanvas and 0 or (dox or 0)) - cx
    Display.offsetY = (onCanvas and 0 or (doy or 0)) - cy
    Display.scale = onCanvas and 1 or (dscale or 1)
    Display.onCanvas = false
    Display.translateX, Display.translateY = 0, 0
    local sx, sy, sw, sh = g.getScissor()
    g.setScissor()
    g.setCanvas(c)
    g.clear(0, 0, 0, 0)
    g.push("all")
    g.origin()
    g.translate(ox - cx, oy - cy)
    g.scale(scx, scy)
    local ok, res = pcall(drawFn, self, def, instCol, lx, ly, rx, ry)
    g.pop()
    g.setScissor()
    if target then g.setCanvas(target) else g.setCanvas() end
    if sx then g.setScissor(sx, sy, sw, sh) end
    Display.onCanvas, Display.offsetX, Display.offsetY, Display.scale = onCanvas, dox, doy, dscale
    Display.translateX, Display.translateY = dtx, dty
    if not ok then error(res, 0) end
    slot.x, slot.y, slot.drawn = cx, cy, res
    copyKey(slot.key, key)
    return true
end

local function blitStage(slot, alpha, dx, dy)
    local g = love.graphics
    local mode, alphaMode = g.getBlendMode()
    local a = alpha or 1
    g.push()
    g.origin()
    g.setColor(a, a, a, a)
    g.setBlendMode("alpha", "premultiplied")
    g.draw(slot.canvas, slot.x + (dx or 0), slot.y + (dy or 0))
    g.setBlendMode(mode, alphaMode)
    g.pop()
    return slot.drawn
end

function Chrome:drawStageCached(kindTag, drawFn, def, instCol, lx, ly, rx, ry)
    if self.stageCacheOff then return drawFn(self, def, instCol, lx, ly, rx, ry) end
    local key, target, dx, dy = stageKey(self, kindTag, def, instCol, lx, ly, rx, ry)
    if not key then return drawFn(self, def, instCol, lx, ly, rx, ry) end
    local slot = getSlot(kindTag)
    if slot.canvas and sameKey(key, slot.key) then return blitStage(slot, 1, dx, dy) end
    local still = sameKey(key, slot.lastKey)
    copyKey(slot.lastKey, key)
    if still and buildStage(self, slot, key, target, drawFn, def, instCol, lx, ly, rx, ry) then
        return blitStage(slot, 1, dx, dy)
    end
    return drawFn(self, def, instCol, lx, ly, rx, ry)
end

-- Blit a cached stage at fractional alpha (used by Play<->Settings crossfade).
-- Returns true if rendered from cache, false if caller should fall back.
function Chrome:drawStageCachedAlpha(kindTag, drawFn, def, instCol, lx, ly, rx, ry, alpha)
    if alpha <= 0.003 then return true end
    local key, target, dx, dy = stageKey(self, kindTag, def, instCol, lx, ly, rx, ry)
    if not key then return false end
    local slot = getSlot(kindTag)
    if not (slot.canvas and sameKey(key, slot.key)) then
        if not buildStage(self, slot, key, target, drawFn, def, instCol, lx, ly, rx, ry) then
            return false
        end
    end
    blitStage(slot, alpha, dx, dy)
    return true
end

-- The settings-page stage in the chosen style (TEST: PAGES)
function Chrome:drawMoonStage(def, instCol, lx, ly, rx, ry)
    local style = self.mockOpt.PAGES or "MOON"
    if style == "COLOUR" then
        return self:drawStageMood(def, instCol, lx, ly, rx, ry)
    end
    if style == "TINT" then
        return self:drawStageMood(def, moonColor(instCol, 0.22), lx, ly, rx, ry)
    end
    return self:drawStageCached("moon", drawMoonLineArt, def, instCol, lx, ly, rx, ry)
end

end
