-- ============================================================================
-- src/ui/chrome/prims.lua — Primitives: glint, diamond, tags, frames, capsules; view kind and page accent
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Input       = require("src.input")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Harmony     = require("src.harmony")
local Display     = require("src.ui.display")

local clamp      = Config.clamp
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin
local math_cos   = math.cos
local math_abs   = math.abs
local math_pi    = math.pi

return function(Chrome)

-- ============================================================================
-- CELESTIAL VECTOR PRIMITIVES
-- ============================================================================

-- 4-point concave star glint sparkle (✦) as 4 non-overlapping convex kites
-- (centre, inner corner, tip, inner corner): the same 0.22 inner-corner
-- silhouette as 8 triangles in half the polygon calls, with no overlap so
-- translucent glints blend evenly, and zero per-call allocation
function Chrome:drawStarGlint(cx, cy, r, col, alpha)
    self:setColor(col, alpha or 1.0)
    local i = r * 0.22
    local poly = love.graphics.polygon
    local ilx, irx, ity, iby = cx - i, cx + i, cy - i, cy + i
    poly("fill", cx, cy, ilx, ity, cx, cy - r, irx, ity)
    poly("fill", cx, cy, irx, ity, cx + r, cy, irx, iby)
    poly("fill", cx, cy, irx, iby, cx, cy + r, ilx, iby)
    poly("fill", cx, cy, ilx, iby, cx - r, cy, ilx, ity)
end

-- Crisp 4-vertex diamond (◇ / ◆) — raw coords, zero table allocation
function Chrome:drawDiamond(cx, cy, r, fillCol, strokeCol, fillAlpha)
    if fillCol then
        self:setColor(fillCol, fillAlpha)
        love.graphics.polygon("fill", cx, cy - r, cx + r, cy, cx, cy + r, cx - r, cy)
    end
    if strokeCol then
        self:setColor(strokeCol)
        love.graphics.polygon("line", cx, cy - r, cx + r, cy, cx, cy + r, cx - r, cy)
    end
end

-- Squarish-rounded tag (rx=4)
function Chrome:drawTag(x, y, w, h, text, strokeCol, fillCol, textCol, font, fillAlpha)
    fillCol = fillCol or Config.COLORS.PANEL_HI
    strokeCol = strokeCol or Config.COLORS.GRID
    textCol = textCol or Config.COLORS.TEXT
    font = font or self.fontSmall
    fillAlpha = fillAlpha or 1.0

    self:setColor(fillCol, fillAlpha)
    love.graphics.rectangle("fill", x, y, w, h, 4, 4)

    self:setColor(strokeCol)
    love.graphics.rectangle("line", x, y, w, h, 4, 4)

    self:setColor(textCol)
    love.graphics.setFont(font)
    local tw = font:getWidth(text)
    local th = self:lineHeight(font)
    love.graphics.print(text, math_floor(x + (w - tw) * 0.5), math_floor(y + (h - th) * 0.5))
end

-- Architectural frame (rx=6)
function Chrome:drawFrame(x, y, w, h, strokeCol, lineWidth)
    local C = Config.COLORS
    self:setColor(C.PANEL)
    love.graphics.rectangle("fill", x, y, w, h, 6, 6)

    self:setColor(strokeCol or C.GRID)
    love.graphics.setLineWidth(lineWidth or 1)
    love.graphics.rectangle("line", x, y, w, h, 6, 6)
    love.graphics.setLineWidth(1)
end

-- Pill-shaped capsule tag
function Chrome:drawCapsule(x, y, w, h, text, strokeCol, fillCol, textCol, font, fillAlpha)
    local C = Config.COLORS
    font = font or self.fontTiny
    local r = h * 0.5
    if fillCol then
        self:setColor(fillCol, fillAlpha or 1.0)
        love.graphics.rectangle("fill", x, y, w, h, r, r)
    end
    if strokeCol then
        self:setColor(strokeCol)
        love.graphics.rectangle("line", x, y, w, h, r, r)
    end
    self:setColor(textCol or C.TEXT)
    love.graphics.setFont(font)
    local tw = font:getWidth(text)
    love.graphics.print(text, math_floor(x + (w - tw) * 0.5), math_floor(y + (h - self:lineHeight(font)) * 0.5))
end

-- Lay out capsules centred on cx; items = { {text, stroke, fill, textCol, fillAlpha} }
-- Two-pass (all shapes then all text) to keep GPU batch count at 2 regardless of item count.
local capWidths, capTextW = {}, {}
function Chrome:drawCapsuleRow(cx, y, h, items, gap)
    gap = gap or 5
    local C = Config.COLORS
    local font = self.fontTiny
    local n = #items
    local total = 0
    for i = 1, n do
        local tw = font:getWidth(items[i][1])
        capTextW[i] = tw
        local w = tw + 18
        capWidths[i] = w
        total = total + w + (i > 1 and gap or 0)
    end
    local r = h * 0.5
    local x0 = cx - total * 0.5
    local x = x0
    for i = 1, n do
        local it = items[i]
        local rx, w = math_floor(x), capWidths[i]
        if it[3] then
            self:setColor(it[3], it[5] or 1.0)
            love.graphics.rectangle("fill", rx, y, w, h, r, r)
        end
        if it[2] then
            self:setColor(it[2])
            love.graphics.rectangle("line", rx, y, w, h, r, r)
        end
        x = x + w + gap
    end
    love.graphics.setFont(font)
    local ty = math_floor(y + (h - self:lineHeight(font)) * 0.5)
    x = x0
    for i = 1, n do
        local it = items[i]
        local rx, w = math_floor(x), capWidths[i]
        self:setColor(it[4] or C.TEXT)
        love.graphics.print(it[1], math_floor(rx + (w - capTextW[i]) * 0.5), ty)
        x = x + w + gap
    end
end

-- Which stage view draws an instrument: its `viewKind` ("drums", "bass",
-- "lab"), or the view that goes with its id. An instrument with neither gets
-- the plain lab view.
Chrome.VIEW_KINDS = { drums = true, harp = true, bass = true, lead = true, pad = true, strum = true, lane = true, lab = true,
                      breaks = true }

function Chrome:viewKind(def)
    local kind = def.viewKind or def.id
    return self.VIEW_KINDS[kind] and kind or "lab"
end

-- The colour of the instrument in a track slot
function Chrome:trackColor(slot)
    local def = Instruments:getTrackInstrument(slot)
    return (def and Config.INST_COLORS[def.id]) or Config.TRACK_COLORS[slot]
end

-- The colour of an instrument definition (its own colour, or its group's as fallback)
function Chrome:instrumentColor(inst, fallback)
    if inst and Config.INST_COLORS[inst.id] then return Config.INST_COLORS[inst.id] end
    if fallback then return fallback end
    local g = Instruments:groupOf(inst)
    return g and g.rgb or Config.COLORS.SILVER
end

-- The underlying stage mode while holding for the menu, or while the menu
-- covers / slides over the stage (so MENU_HOLD and Menu.closing never fall
-- through to the unstyled legacy stage)
function Chrome:stageMode(mode)
    mode = mode or Modes.current or "NORMAL"
    if mode == "MENU_HOLD" then
        local from = self.menuUnderMode or Modes.menuHoldFrom
        if from and from ~= "MENU_HOLD" and from ~= "MENU" then return from end
        return Input.recLatched and "REC_LATCH" or "NORMAL"
    end
    if mode == "MENU" then
        if self.menuUnderMode and self.menuUnderMode ~= "MENU_HOLD" and self.menuUnderMode ~= "MENU" then
            return self.menuUnderMode
        end
        return Input.recLatched and "REC_LATCH" or "NORMAL"
    end
    return mode
end

function Chrome:isPlayMode(mode)
    return mode == "NORMAL" or mode == "REC_LATCH" or mode == "REC_HOLD"
end

-- The page's colour: instrument colour while playing, mode colour on a settings page
function Chrome:getAccent(mode, instCol)
    if self:isPlayMode(mode) then return instCol end
    return Config.MODE_COLORS[mode] or instCol
end

end
