-- ============================================================================
-- src/ui/chrome/battery.lua — the battery on the floor's right end
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- A small battery in house style: moon silver with a star where the charge
-- ends, gold with a bolt while charging, red when low. It sits in a section
-- of its own after MENU, and only when the floor's hints all still fit:
-- while recording (and on busy pages) it steps aside.
--
--   MENU -> DISPLAY -> BATTERY: AUTO (shown when the device has a battery),
--   LOW-ONLY (only when it runs low), OFF
--   TEST: BATTERY: CAP (Testing -> ONBOARDING): SPLIT = its own little box beside
--   the floor; CELL = an inset well at the floor's end; BAR = a divider
--
-- The numbers come from src/perf.lua (read every 5 s, also while the STATS
-- overlay is off).
-- ============================================================================

local Config = require("src.config")
local Perf   = require("src.perf")

local math_floor = math.floor
local math_max   = math.max

return function(Chrome)

Chrome.BAT_LOW    = 20         -- at or under this (and not charging) it goes red
Chrome.BAT_CAP_W  = 36         -- the section, from MENU's end to the floor's edge
Chrome.BAT_EDGE   = 628        -- the section's right edge
Chrome.BAT_SPLIT_X = 600       -- SPLIT: where the battery's own box starts
Chrome.BAT_SPLIT_GAP = 4       -- SPLIT: the gap between it and the floor

local BW, BH = 21, 10          -- the icon's body

function Chrome:batteryStyle()
    return (self.mockOpt and self.mockOpt.BATCAP) or "SPLIT"
end

function Chrome:batteryLow()
    return Perf.battery ~= nil and Perf.battery <= self.BAT_LOW and not Perf.charging
end

-- Reads the battery (every few seconds) and says whether the setting wants it
-- on screen. Call once a frame.
function Chrome:batteryWanted(dt)
    local opt = (self.mockOpt and self.mockOpt.BATTERY) or "AUTO"
    if opt == "OFF" then return false end
    Perf:pollBattery(dt or 0)
    if not Perf.battery then return false end
    if opt == "LOW-ONLY" then return self:batteryLow() end
    return true
end

-- The icon: capsule, diamond nub, the charge as one fill with a star at its
-- edge. x = left, cy = centre line. Returns its width (dry = measure only)
function Chrome:drawBatteryIcon(x, cy, level, charging, dry)
    local w = BW + 5
    if dry then return w end
    local C = Config.COLORS
    local lg = love.graphics
    local low = level <= self.BAT_LOW and not charging
    local col = charging and C.AMBER or (low and C.RED or C.SILVER)
    local y = cy - BH * 0.5
    self:setColor(Config.shade(col, 0.10))
    lg.rectangle("fill", x, y, BW, BH, 3, 3)
    self:setColor(col, low and 1 or 0.75)
    lg.setLineWidth(1.2)
    lg.rectangle("line", x + 0.5, y + 0.5, BW - 1, BH - 1, 3, 3)
    lg.setLineWidth(1)
    self:drawDiamond(x + BW + 2, cy, 2.6, Config.shade(col, low and 1 or 0.75))
    local iw = BW - 5
    local fw = math_max(1.5, iw * math.min(level, 100) / 100)
    self:setColor(col, 0.9)
    lg.rectangle("fill", x + 2.5, y + 2.5, fw, BH - 5, 1, 1)
    if charging then
        -- a bolt, outlined in the panel's colour so it reads over the fill
        local s, bx = 4, x + BW * 0.5
        local pts = { bx + 0.6 * s, cy - 1.2 * s, bx - 0.7 * s, cy + 0.15 * s, bx - 0.05 * s, cy + 0.15 * s,
                      bx - 0.6 * s, cy + 1.2 * s, bx + 0.7 * s, cy - 0.15 * s, bx + 0.05 * s, cy - 0.15 * s }
        self:setColor(C.PANEL)
        lg.setLineWidth(2.2)
        lg.polygon("line", pts)
        lg.setLineWidth(1)
        self:setColor(C.AMBER)
        lg.polygon("fill", pts)
    elseif level < 97 then
        self:drawStarGlint(x + 2.5 + fw, cy, 3.4, col, 0.95)
    end
    return w
end

-- The section at the floor's end (the floor itself is already drawn; SPLIT's
-- shorter floor is drawn by drawFloor). y, h = the floor's box
function Chrome:drawBatteryCap(y, h)
    local C = Config.COLORS
    local lg = love.graphics
    local style = self:batteryStyle()
    local mid = y + math_floor(h * 0.5)
    local level, charging = math_floor((Perf.battery or 0) + 0.5), Perf.charging
    local iw = self:drawBatteryIcon(0, 0, level, charging, true)
    local edge = self.BAT_EDGE
    if style == "SPLIT" then
        local x0 = self.BAT_SPLIT_X
        local w = 632 - x0
        self:setColor(C.PANEL)
        lg.rectangle("fill", x0, y, w, h, 4, 4)
        self:setColor(C.GRID)
        lg.rectangle("line", x0 + 0.5, y + 0.5, w - 1, h - 1, 4, 4)
        self:drawBatteryIcon(math_floor(x0 + (w - iw) * 0.5) + 1, mid, level, charging)
    elseif style == "CELL" then
        local x0 = edge - self.BAT_CAP_W + 6
        self:setColor(C.BG)
        lg.rectangle("fill", x0, y + 3, edge - x0, h - 6, 3, 3)
        self:setColor(C.GRID)
        lg.rectangle("line", x0 + 0.5, y + 3.5, edge - x0 - 1, h - 7, 3, 3)
        self:drawBatteryIcon(math_floor(x0 + (edge - x0 - iw) * 0.5) + 1, mid, level, charging)
    else
        self:setColor(C.GRID)
        lg.rectangle("fill", edge - self.BAT_CAP_W + 7, mid - 7, 1.5, 14)
        self:drawBatteryIcon(edge - iw - 1, mid, level, charging)
    end
end

end
