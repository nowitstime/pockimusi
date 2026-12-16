-- ============================================================================
-- src/ui/chrome/dpad.lua — Zone 1: the 8-point star D-pad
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
-- ZONE 1: 8-POINT WIREFRAME STAR D-PAD (cx=102, cy=188)
-- ============================================================================
-- `guideDirKey` (optional): a direction to suggest (an instrument's
-- def:getGuideDir); its label is lit in the accent with a dot under it
-- `deco` (optional, track C): { fit = { [dirKey] = "hi" | "mid" | "lo" },
-- path = { dirs, cur, frac } }: chords that fit glow and the rest dim; the
-- lane's chords drawn as a constellation over the compass
local DPAD_CARD_R  = 55
local DPAD_DIAG_R  = 39
local DPAD_INNER_R = 17
local DPAD_DIR_DEFS = {
    { k = "UP",         ang = -math_pi * 0.5,  r = DPAD_CARD_R, lr = DPAD_CARD_R + 15, short = "U"  },
    { k = "UP_RIGHT",   ang = -math_pi * 0.25, r = DPAD_DIAG_R, lr = DPAD_DIAG_R + 15, short = "UR" },
    { k = "RIGHT",      ang = 0,               r = DPAD_CARD_R, lr = DPAD_CARD_R + 16, short = "R"  },
    { k = "DOWN_RIGHT", ang = math_pi * 0.25,  r = DPAD_DIAG_R, lr = DPAD_DIAG_R + 15, short = "DR" },
    { k = "DOWN",       ang = math_pi * 0.5,   r = DPAD_CARD_R, lr = DPAD_CARD_R + 16, short = "D"  },
    { k = "DOWN_LEFT",  ang = math_pi * 0.75,  r = DPAD_DIAG_R, lr = DPAD_DIAG_R + 15, short = "DL" },
    { k = "LEFT",       ang = math_pi,         r = DPAD_CARD_R, lr = DPAD_CARD_R + 16, short = "L"  },
    { k = "UP_LEFT",    ang = -math_pi * 0.75, r = DPAD_DIAG_R, lr = DPAD_DIAG_R + 15, short = "UL" },
}
local dpadGeomCache = {}
local function getDpadGeom(cx, cy)
    if dpadGeomCache.cx == cx and dpadGeomCache.cy == cy then
        return dpadGeomCache.starPts, dpadGeomCache.tipCoords, dpadGeomCache.ringVerts
    end
    local starPts, tipCoords, ringVerts = {}, {}, {}
    for i = 1, #DPAD_DIR_DEFS do
        local d = DPAD_DIR_DEFS[i]
        local tx = cx + math_cos(d.ang) * d.r
        local ty = cy + math_sin(d.ang) * d.r
        local vAng = d.ang + (math_pi / 8.0)
        local vx = cx + math_cos(vAng) * DPAD_INNER_R
        local vy = cy + math_sin(vAng) * DPAD_INNER_R
        starPts[#starPts + 1] = tx
        starPts[#starPts + 1] = ty
        starPts[#starPts + 1] = vx
        starPts[#starPts + 1] = vy
        ringVerts[#ringVerts + 1] = { x = tx, y = ty }
        ringVerts[#ringVerts + 1] = { x = vx, y = vy }
        tipCoords[d.k] = { tx = tx, ty = ty, vx = vx, vy = vy, d = d }
    end
    dpadGeomCache.cx, dpadGeomCache.cy = cx, cy
    dpadGeomCache.starPts, dpadGeomCache.tipCoords, dpadGeomCache.ringVerts = starPts, tipCoords, ringVerts
    return starPts, tipCoords, ringVerts
end

local dpadLblText, dpadLblX, dpadLblY, dpadLblW, dpadLblActive, dpadLblGuide, dpadLblFit = {}, {}, {}, {}, {}, {}, {}

function Chrome:drawStarDpad(cx, cy, labels, col, activeDirKey, guideDirKey, deco)
    local fit = deco and deco.fit
    local C = Config.COLORS
    local shade = Config.shade

    -- Pass 1: all shapes (astrolabe ring, star fill/outline/axes/glint, active wedge,
    -- tip diamonds, fit glows, active chip, guide dots, chord path)
    self:setColor(shade(col, 0.45))
    love.graphics.circle("line", cx, cy, 68)
    for i = 0, 3 do
        local a = (math_pi * 0.25) + i * (math_pi * 0.5)
        self:drawDiamond(cx + math_cos(a) * 68, cy + math_sin(a) * 68, 2.4, shade(col, 0.7))
    end

    local dirDefs = DPAD_DIR_DEFS
    local starPts, tipCoords, ringVerts = getDpadGeom(cx, cy)

    -- Star fill rendered as 16 convex triangles from center to avoid triangulation overlap at vertex 1 (UP)
    self:setColor(shade(col, 0.16))
    local nVerts = #ringVerts
    for i = 1, nVerts do
        local v1 = ringVerts[i]
        local v2 = ringVerts[(i % nVerts) + 1]
        love.graphics.polygon("fill", cx, cy, v1.x, v1.y, v2.x, v2.y)
    end

    -- Clean single wireframe outline
    self:setColor(shade(col, 0.6))
    love.graphics.polygon("line", starPts)

    -- Internal axis lines
    self:setColor(shade(col, 0.35))
    for i = 1, #dirDefs do
        local coord = tipCoords[dirDefs[i].k]
        love.graphics.line(cx, cy, coord.tx, coord.ty)
    end

    -- Center core sparkle
    local anyActive = (activeDirKey and activeDirKey ~= "NEUTRAL")
    self:drawStarGlint(cx, cy, anyActive and 10 or 7, anyActive and C.TEXT or shade(col, 0.8), 1.0)

    local neutralText = labels and labels.NEUTRAL
    local neutralFit = fit and fit.NEUTRAL
    local lhTiny = self:lineHeight(self.fontTiny)
    if neutralText then
        if neutralFit == "hi" then self:drawFitGlow(cx, cy + 12 + lhTiny * 0.5, col, 0.8) end
        if guideDirKey == "NEUTRAL" or neutralFit == "hi" then
            self:setColor(col)
            love.graphics.circle("fill", cx, cy + 12 + lhTiny + 2, 1.8)
        end
    end

    local fs = self.fontSmall
    local thSmall = self:lineHeight(fs)
    local nLbl = 0
    for i = 1, #dirDefs do
        local d = dirDefs[i]
        local coord = tipCoords[d.k]
        local text = labels and labels[d.k]
        local has = text and text ~= ""
        local isActive = (activeDirKey == d.k)

        if isActive then
            local tipIdx = (i - 1) * 2 + 1
            local leftValleyIdx = ((tipIdx - 2 + nVerts) % nVerts) + 1
            local rightValleyIdx = (tipIdx % nVerts) + 1
            local vLeft = ringVerts[leftValleyIdx]
            local vTip = ringVerts[tipIdx]
            local vRight = ringVerts[rightValleyIdx]

            self:setColor(col)
            love.graphics.polygon("fill", cx, cy, vLeft.x, vLeft.y, vTip.x, vTip.y, vRight.x, vRight.y)
            love.graphics.setLineWidth(2.2)
            love.graphics.line(vLeft.x, vLeft.y, vTip.x, vTip.y, vRight.x, vRight.y)
            love.graphics.setLineWidth(1)
        end

        self:drawDiamond(coord.tx, coord.ty, isActive and 3.5 or (has and 2.5 or 1.5),
            isActive and C.TEXT or (has and col or C.DIM))

        if has then
            local isShortRadial = text:match("^[IVXLCDMivxlcdm]+$") or text:match("^%d+$")
            local lx, ly
            if isShortRadial then
                lx = cx + math_cos(d.ang) * d.lr
                ly = cy + math_sin(d.ang) * d.lr
            elseif d.k == "LEFT" then
                lx, ly = coord.tx + 4, coord.ty + 14
            elseif d.k == "RIGHT" then
                lx, ly = coord.tx - 4, coord.ty + 14
            elseif d.k == "UP" then
                lx, ly = coord.tx, coord.ty - 13
            elseif d.k == "DOWN" then
                lx, ly = coord.tx, coord.ty + 14
            else
                lx = cx + math_cos(d.ang) * d.lr
                ly = cy + math_sin(d.ang) * d.lr
            end

            local tw = fs:getWidth(text)
            local f = fit and fit[d.k]
            local isGuide = (guideDirKey == d.k) or f == "hi"
            if f == "hi" and not isActive then self:drawFitGlow(lx, ly, col, 1) end
            if isActive then
                self:setColor(col)
                love.graphics.rectangle("fill", math_floor(lx - tw * 0.5) - 5, math_floor(ly - thSmall * 0.5) - 1, tw + 10, thSmall + 2, 3, 3)
            elseif isGuide then
                self:setColor(col)
                love.graphics.circle("fill", lx, math_floor(ly + thSmall * 0.5) + 3, 1.8)
            end

            nLbl = nLbl + 1
            dpadLblText[nLbl] = text
            dpadLblX[nLbl] = lx
            dpadLblY[nLbl] = ly
            dpadLblW[nLbl] = tw
            dpadLblActive[nLbl] = isActive
            dpadLblGuide[nLbl] = isGuide
            dpadLblFit[nLbl] = f
        end
    end

    if deco and deco.path then
        local p = deco.path
        self:drawChordPath(cx, cy, 1, p.dirs, p.cur, p.frac)
    end

    -- Pass 2A: neutral fontTiny label
    if neutralText then
        love.graphics.setFont(self.fontTiny)
        self:setColor(anyActive and C.MUTED or col, anyActive and 0.6 or 1.0)
        if guideDirKey == "NEUTRAL" and anyActive then self:setColor(col) end
        if neutralFit == "mid" and not anyActive then self:setColor(C.MUTED, 0.9) end
        if neutralFit == "lo" and not anyActive then self:setColor(C.DIM, 0.75) end
        love.graphics.print(neutralText, math_floor(cx - self.fontTiny:getWidth(neutralText) * 0.5), cy + 12)
    end

    -- Pass 2B: all 8 directional fontSmall labels in one batch
    if nLbl > 0 then
        love.graphics.setFont(fs)
        for i = 1, nLbl do
            local isActive = dpadLblActive[i]
            local f = dpadLblFit[i]
            local isGuide = dpadLblGuide[i]
            self:setColor(isActive and C.BG or (isGuide and (f == "hi" and C.TEXT or col) or C.TEXT))
            if not isActive and f == "mid" then self:setColor(C.MUTED, 0.9) end
            if not isActive and f == "lo" then self:setColor(C.DIM, 0.75) end
            love.graphics.print(dpadLblText[i], math_floor(dpadLblX[i] - dpadLblW[i] * 0.5), math_floor(dpadLblY[i] - thSmall * 0.5))
        end
    end
end

-- A soft glow under a label (fit glow)
function Chrome:drawFitGlow(x, y, col, s)
    for k = 3, 1, -1 do
        self:setColor(col, 0.07 * (4 - k))
        love.graphics.circle("fill", x, y, (7 + k * 4) * (s or 1))
    end
end

-- Where a direction's point is on the compass (scale `s`)
local POINT_ANG = { UP = -0.5, UP_RIGHT = -0.25, RIGHT = 0, DOWN_RIGHT = 0.25, DOWN = 0.5, DOWN_LEFT = 0.75,
                    LEFT = 1, UP_LEFT = -0.75 }
local CARDINAL = { UP = true, DOWN = true, LEFT = true, RIGHT = true }
function Chrome:compassPoint(cx, cy, dir, s)
    s = s or 1
    if dir == "NEUTRAL" or not POINT_ANG[dir] then return cx, cy end
    local a = POINT_ANG[dir] * math_pi
    local r = CARDINAL[dir] and 55 or 39
    return cx + math_cos(a) * r * s, cy + math_sin(a) * r * s
end

local function diamond(x, y, r)
    love.graphics.polygon("fill", x, y - r, x + r, y, x, y + r, x - r, y)
end

-- A progression as a constellation through the compass's points: every leg
-- once, faint; the leg being played bright with a spark `frac` along it;
-- a glint on the chord playing (`cur`, an index into `dirs`)
function Chrome:drawChordPath(cx, cy, s, dirs, cur, frac, strong)
    local C = Config.COLORS
    local lg = love.graphics
    if not dirs or #dirs == 0 then return end
    local seen = {}
    lg.setLineWidth(s < 0.5 and 1 or 1.3)
    for i = 1, #dirs do
        local a, b = dirs[i], dirs[(i % #dirs) + 1]
        local key = (a < b) and (a .. b) or (b .. a)
        if a ~= b and not seen[key] then
            seen[key] = true
            local x1, y1 = self:compassPoint(cx, cy, a, s)
            local x2, y2 = self:compassPoint(cx, cy, b, s)
            self:setColor(C.TEXT, strong and 0.75 or 0.38)
            lg.line(x1, y1, x2, y2)
        end
    end
    lg.setLineWidth(1)
    if cur and dirs[cur] then
        local a, b = dirs[cur], dirs[(cur % #dirs) + 1]
        if a ~= b then
            local x1, y1 = self:compassPoint(cx, cy, a, s)
            local x2, y2 = self:compassPoint(cx, cy, b, s)
            self:setColor(C.TEXT, 0.95)
            lg.setLineWidth(2)
            lg.line(x1, y1, x2, y2)
            lg.setLineWidth(1)
            local f = math_max(0, math_min(1, frac or 0))
            self:setColor(C.TEXT)
            lg.circle("fill", x1 + (x2 - x1) * f, y1 + (y2 - y1) * f, 2.2)
        end
    end
    local pts = {}
    for _, d in ipairs(dirs) do pts[d] = true end
    for d in pairs(pts) do
        local x, y = self:compassPoint(cx, cy, d, s)
        self:setColor(C.TEXT, 0.9)
        diamond(x, y, s < 0.5 and 1.6 or 2.6)
    end
    if cur and dirs[cur] then
        local x, y = self:compassPoint(cx, cy, dirs[cur], s)
        self:drawStarGlint(x, y, s < 0.5 and 4.5 or 8, C.TEXT, 1)
    end
end

end
