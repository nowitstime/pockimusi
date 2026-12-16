-- ============================================================================
-- src/ui/chrome/ornament.lua — Stage Frame Ornaments & Title Cartouches
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config = require("src.config")
local Looper = require("src.looper")

local math_floor = math.floor
local math_sin   = math.sin
local math_cos   = math.cos
local math_pi    = math.pi
local math_min   = math.min
local math_max   = math.max

return function(Chrome)

function Chrome:beatPulse()
    if not Looper.playing then return 0 end
    local ppq = Looper.PPQN or 480
    local f = ((Looper.tick or 0) % ppq) / ppq
    return math.exp(-f * 6)
end

local function motionOn(self) return self.mockOpt and self.mockOpt.MOTION == "ON" end
local function ornament(self) return self.mockOpt and self.mockOpt.ORNAMENT or "OFF" end

-- Ornament
-- ----------------------------------------------------------------------------

-- One corner flourish: a glint set in from the corner, two short engraved
-- scrolls running out along the edges, a dot at each end. (sx, sy) point
-- along the edges away from the corner (+1 / -1).
function Chrome:drawCornerFlourish(cx, cy, sx, sy, col, alpha, pulse)
    local lg = love.graphics
    local p = pulse or 0
    self:setColor(col, alpha)
    lg.setLineWidth(1)
    -- along the horizontal edge: a line ending in a small curl that turns inward
    local hx = cx + sx * 26
    lg.line(cx + sx * 7, cy, hx, cy)
    if sx > 0 then lg.arc("line", "open", hx, cy + sy * 3, 3, -math_pi * 0.5, math_pi * 0.5)
    else lg.arc("line", "open", hx, cy + sy * 3, 3, math_pi * 0.5, math_pi * 1.5) end
    -- along the vertical edge, the same
    local vy = cy + sy * 26
    lg.line(cx, cy + sy * 7, cx, vy)
    if sy > 0 then lg.arc("line", "open", cx + sx * 3, vy, 3, 0, math_pi)
    else lg.arc("line", "open", cx + sx * 3, vy, 3, math_pi, math_pi * 2) end
    -- a small diamond on the diagonal, and the glint in the corner
    self:drawDiamond(cx + sx * 12, cy + sy * 12, 1.8, col, nil, alpha * 0.9)
    self:drawStarGlint(cx, cy, 5 + p * 2.5, col, math_min(1, alpha * 1.6 + p * 0.4))
end

-- The four corner flourishes, set inside a frame
function Chrome:drawFrameCorners(x, y, w, h, col, alpha)
    local p = motionOn(self) and self:beatPulse() or 0
    local i = 10
    self:drawCornerFlourish(x + i, y + i, 1, 1, col, alpha, p)
    self:drawCornerFlourish(x + w - i, y + i, -1, 1, col, alpha, p)
    self:drawCornerFlourish(x + i, y + h - i, 1, -1, col, alpha, p)
    self:drawCornerFlourish(x + w - i, y + h - i, -1, -1, col, alpha, p)
end

local function drawRuleWing(self, lg, mx, my, vertical, col, alpha)
    self:setColor(col, alpha)
    if vertical then
        lg.line(mx, my - 14, mx, my - 5); lg.line(mx, my + 5, mx, my + 14)
    else
        lg.line(mx - 14, my, mx - 5, my); lg.line(mx + 5, my, mx + 14, my)
    end
    self:drawDiamond(mx, my, 3, col, nil, alpha)
end

-- FULL: a fine inner rule and a small winged diamond in the middle of each side
function Chrome:drawFrameRule(x, y, w, h, col, alpha, chamfer)
    local lg = love.graphics
    local k = 5
    self:setColor(col, alpha * 0.45)
    if chamfer then
        local c = 9
        lg.polygon("line", x + k + c, y + k, x + w - k - c, y + k, x + w - k, y + k + c, x + w - k, y + h - k - c,
            x + w - k - c, y + h - k, x + k + c, y + h - k, x + k, y + h - k - c, x + k, y + k + c)
    else
        lg.rectangle("line", x + k, y + k, w - 2 * k, h - 2 * k, 4, 4)
    end
    drawRuleWing(self, lg, x + k, y + h * 0.5, true, col, alpha)
    drawRuleWing(self, lg, x + w - k, y + h * 0.5, true, col, alpha)
end

-- The stage frame's ornament. `col` is the ornament tone; `chamfer` for the
-- cut-corner settings frame; `h` the visible height (the footer covers the bottom).
function Chrome:drawStageOrnament(x, y, w, h, col, chamfer)
    local o = ornament(self)
    if o == "OFF" or o == "CARTOUCHE" then return end
    if o == "FULL" then self:drawFrameRule(x, y, w, h, col, 0.5, chamfer) end
    self:drawFrameCorners(x, y, w, h, col, 0.55)
end

-- The page title on an engraved plaque: cut corners, diamond end caps and
-- hairlines running out towards the shoulders
function Chrome:drawCartouche(cx, ty, tw, col)
    local o = ornament(self)
    if o ~= "CARTOUCHE" and o ~= "FULL" then return end
    local lg = love.graphics
    local w, h = tw + 34, 22
    local x, y = math_floor(cx - w * 0.5) + 0.5, ty - 4.5
    local c = 6
    self:setColor(Config.COLORS.BG, 0.85)
    lg.polygon("fill", x + c, y, x + w - c, y, x + w, y + c, x + w, y + h - c,
        x + w - c, y + h, x + c, y + h, x, y + h - c, x, y + c)
    self:setColor(col, 0.55)
    lg.polygon("line", x + c, y, x + w - c, y, x + w, y + c, x + w, y + h - c,
        x + w - c, y + h, x + c, y + h, x, y + h - c, x, y + c)
    self:setColor(col, 0.22)
    lg.polygon("line", x + 3 + c, y + 3, x + w - 3 - c, y + 3, x + w - 3, y + 3 + c, x + w - 3, y + h - 3 - c,
        x + w - 3 - c, y + h - 3, x + 3 + c, y + h - 3, x + 3, y + h - 3 - c, x + 3, y + 3 + c)
    local my = y + h * 0.5
    self:drawDiamond(x - 5, my, 3, col, nil, 0.8)
    self:drawDiamond(x + w + 5, my, 3, col, nil, 0.8)
    self:setColor(col, 0.3)
    lg.line(x - 10, my, math_max(140, x - 60), my)
    lg.line(x + w + 10, my, math_min(500, x + w + 60), my)
    self:drawStarGlint(math_max(140, x - 60) - 3, my, 3, col, 0.6)
    self:drawStarGlint(math_min(500, x + w + 60) + 3, my, 3, col, 0.6)
end


end
