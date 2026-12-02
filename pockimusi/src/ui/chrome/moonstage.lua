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

local SX, SY, SW, SH = 9, 51, 622, 304      -- the stage, inside its frame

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

-- Run fn with love.graphics turned into a line-art pen (see the header).
-- The sky is drawn in WHITE, so a shape's colour tells how bright it was.
-- Shapes drawn one after another in the same colour (a cloud's puffs, a
-- sun's rays) are outlined as one: their outlines go down 2 px wide, then
-- their fills cover the inner half, leaving a 1 px line on the outside of
-- the group only.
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
        if pa > 0 then
            o.setColor(line[1], line[2], line[3], pa)
            o.setLineWidth(2)
            for i = 1, bn do drawShape(batch[i], "line") end
            o.setLineWidth(1)
        end
        if ba >= 0.35 then
            o.setColor(ground[1], ground[2], ground[3], 1)
            for i = 1, bn do drawShape(batch[i], "fill") end
        elseif pa > 0 then
            -- a faint glow layer: no cutout, a thin line only
            o.setColor(line[1], line[2], line[3], pa * 0.6)
            for i = 1, bn do drawShape(batch[i], "line") end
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

    o.setLineWidth(1)
    local ok, err = pcall(function() fn(); flush() end)
    for k, v in pairs(o) do g[k] = v end
    o.setLineWidth(1)
    if not ok then error(err, 0) end
end

-- The stage under a settings page; returns whether an instrument sky was drawn
function Chrome:drawModeStage(def, instCol, lx, ly, rx, ry)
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
    love.graphics.rectangle("fill", SX, SY, SW, SH, 6, 6)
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
