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

local math_min, math_max = math.min, math.max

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
-- into runs of points, closed where they come back round.
local function outlineOf(polys)
    local function key(x, y) return string.format("%.2f,%.2f", x, y) end
    local pos, count, edges = {}, {}, {}
    for _, pts in ipairs(polys) do
        local n = #pts / 2
        for i = 1, n do
            local j = i % n + 1
            local x1, y1, x2, y2 = pts[2 * i - 1], pts[2 * i], pts[2 * j - 1], pts[2 * j]
            local a, b = key(x1, y1), key(x2, y2)
            if a ~= b then
                pos[a], pos[b] = { x1, y1 }, { x2, y2 }
                local ek = (a < b) and (a .. "|" .. b) or (b .. "|" .. a)
                if not count[ek] then edges[#edges + 1] = { ek, a, b } end
                count[ek] = (count[ek] or 0) + 1
            end
        end
    end
    local nbr = {}                                -- the outline's edges, by point
    for _, e in ipairs(edges) do
        if count[e[1]] == 1 then
            nbr[e[2]] = nbr[e[2]] or {}
            nbr[e[3]] = nbr[e[3]] or {}
            table.insert(nbr[e[2]], e[3])
            table.insert(nbr[e[3]], e[2])
        end
    end
    local used, runs = {}, {}
    local function ek(a, b) return (a < b) and (a .. "|" .. b) or (b .. "|" .. a) end
    for _, e in ipairs(edges) do
        if count[e[1]] == 1 and not used[e[1]] then
            local run, start, prev, cur = {}, e[2], nil, e[2]
            run[1], run[2] = pos[cur][1], pos[cur][2]
            repeat
                local nxt
                for _, c in ipairs(nbr[cur]) do
                    if not used[ek(cur, c)] then nxt = c; break end
                end
                if not nxt then break end
                used[ek(cur, nxt)] = true
                prev, cur = cur, nxt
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
local function asLineArt(fn, ground, line)
    local g = love.graphics
    local o = {
        setColor = g.setColor, setLineWidth = g.setLineWidth,
        polygon = g.polygon, circle = g.circle, ellipse = g.ellipse,
        arc = g.arc, rectangle = g.rectangle, line = g.line,
        setScissor = g.setScissor, intersectScissor = g.intersectScissor,
    }
    local floor = Chrome.STAGE_SHADE + 0.05     -- the stage and its cuts
    local cr, cg, cb, ca = 1, 1, 1, 1
    local batch, bn = {}, 0
    local br, bg, bb, ba                         -- the batch's colour

    local function penAlpha(r, gg, b, a)
        local l = 0.299 * r + 0.587 * gg + 0.114 * b
        if l <= floor then return 0 end
        local k = math_min(1, (l - floor) / (0.55 - floor))
        return (0.22 + 0.48 * k) * math_min(1, a * 1.6)
    end

    local function drawShape(e, mode)
        if e[1] == "arc" then
            if mode == "fill" then o.arc("fill", e[2], unpack(e, 3))
            else o.arc("line", "open", unpack(e, 3)) end
        else
            o[e[1]](mode, unpack(e, 2))
        end
    end

    local function flush()
        if bn == 0 then return end
        local pa = penAlpha(br, bg, bb, ba)
        local polys = {}
        for i = 1, bn do
            if batch[i][1] == "polygon" then polys[#polys + 1] = polyPoints(batch[i]) end
        end
        if pa > 0 then
            o.setColor(line[1], line[2], line[3], pa)
            o.setLineWidth(2)
            for i = 1, bn do
                if batch[i][1] ~= "polygon" then drawShape(batch[i], "line") end
            end
            o.setLineWidth(1)
        end
        if ba >= 0.35 then
            o.setColor(ground[1], ground[2], ground[3], 1)
            for i = 1, bn do drawShape(batch[i], "fill") end
        elseif pa > 0 then
            -- a faint glow layer: no cutout, a thin line only
            o.setColor(line[1], line[2], line[3], pa * 0.6)
            for i = 1, bn do
                if batch[i][1] ~= "polygon" then drawShape(batch[i], "line") end
            end
        end
        if pa > 0 and #polys > 0 then
            o.setColor(line[1], line[2], line[3], pa)
            for _, run in ipairs(outlineOf(polys)) do
                if run.closed and #run >= 6 then o.polygon("line", run)
                elseif #run >= 4 then o.line(run) end
            end
        end
        for i = 1, bn do batch[i] = nil end
        bn = 0
    end

    local function add(e)
        if bn > 0 and (br ~= cr or bg ~= cg or bb ~= cb or ba ~= ca) then flush() end
        br, bg, bb, ba = cr, cg, cb, ca
        bn = bn + 1
        batch[bn] = e
    end

    local function lineNow(fn2, ...)
        flush()
        local pa = penAlpha(cr, cg, cb, ca)
        if pa > 0 then
            o.setColor(line[1], line[2], line[3], pa)
            fn2(...)
        end
    end

    g.setColor = function(r, gg, b, a)
        if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
        cr, cg, cb, ca = r or 1, gg or 1, b or 1, a or 1
    end
    g.setLineWidth = function() end            -- one weight, like the star
    for _, name in ipairs({ "polygon", "circle", "ellipse", "rectangle" }) do
        g[name] = function(mode, ...)
            if mode == "fill" then return add({ name, ... }) end
            lineNow(o[name], "line", ...)
        end
    end
    g.arc = function(mode, a2, ...)
        local kind, rest = "open", { a2, ... }
        if type(a2) == "string" then kind, rest = a2, { ... } end
        if mode == "fill" then return add({ "arc", kind, unpack(rest) }) end
        lineNow(o.arc, "line", kind == "pie" and "open" or kind, unpack(rest))
    end
    g.line = function(...) lineNow(o.line, ...) end
    -- a clip change must not catch shapes queued before it
    g.setScissor = function(...) flush(); return o.setScissor(...) end
    g.intersectScissor = function(...) flush(); return o.intersectScissor(...) end

    -- A moon phase is lit in thin strips; outlined strip by strip its horns
    -- grow whiskers. In line art it is a cutout disc, its rim, and the one
    -- curve where light meets dark.
    local drawMoonPhase = Chrome.drawMoonPhase
    Chrome.drawMoonPhase = function(self, x, y, r, f, col, base)
        flush()
        if base then
            self:setColor(base)
            if ca >= 0.35 then
                o.setColor(ground[1], ground[2], ground[3], 1)
                o.circle("fill", x, y, r)
            end
        end
        self:setColor(col)
        local pa = penAlpha(cr, cg, cb, ca)
        if pa <= 0 then return end
        o.setColor(line[1], line[2], line[3], pa)
        o.circle("line", x, y, r)
        if f > 0.02 and f < 0.98 then
            local k, pts = 1 - 2 * f, {}
            for i = 0, 12 do
                local a = -math.pi * 0.5 + math.pi * i / 12
                pts[#pts + 1] = x + math.cos(a) * r * k
                pts[#pts + 1] = y + math.sin(a) * r
            end
            o.line(pts)
        end
    end

    o.setLineWidth(1)
    local join = g.getLineJoin()
    g.setLineJoin("miter")
    local ok, err = pcall(function() fn(); flush() end)
    g.setLineJoin(join)
    for k, v in pairs(o) do g[k] = v end
    Chrome.drawMoonPhase = drawMoonPhase
    o.setLineWidth(1)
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
    g.setCanvas(fadeCanvas)
    g.clear(0, 0, 0, 0)
    if sx then g.setScissor(sx, sy, sw, sh) end
    local ok, err = pcall(fn)
    g.setCanvas(prev)
    if sx then g.setScissor(sx, sy, sw, sh) else g.setScissor() end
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

-- Crossing between a playing page and a settings page, the instrument's
-- colourful sky and its moonlit one fade into each other (TEST: MOTION):
-- the colour sky goes down, the moon stage over it at the moon amount.
local function crossfade(self, m, def, instCol, lx, ly, rx, ry)
    local drawn = self:drawStageMood(def, instCol, lx, ly, rx, ry)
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

-- The settings-page stage in the chosen style (TEST: PAGES)
function Chrome:drawMoonStage(def, instCol, lx, ly, rx, ry)
    local style = self.mockOpt.PAGES or "MOON"
    if style == "COLOUR" then
        return self:drawStageMood(def, instCol, lx, ly, rx, ry)
    end
    if style == "TINT" then
        return self:drawStageMood(def, moonColor(instCol, 0.22), lx, ly, rx, ry)
    end
    -- MOON: a ground with a trace of the instrument's colour, then line art
    local ground = Config.shade(moonColor(instCol, 0.4), Chrome.STAGE_SHADE * 0.8)
    self:setColor(ground)
    love.graphics.rectangle("fill", SX, SY, SW, self:geom().stageH - 2, 6, 6)
    local line = moonColor(instCol, 0.18)
    local s = Config.COLORS.SILVER
    line = { (line[1] + s[1]) * 0.5, (line[2] + s[2]) * 0.5, (line[3] + s[3]) * 0.5 }
    local drawn = false
    asLineArt(function()
        drawn = self:drawStageMood(def, WHITE, lx, ly, rx, ry)
    end, ground, line)
    love.graphics.setColor(1, 1, 1, 1)
    return drawn
end

end
