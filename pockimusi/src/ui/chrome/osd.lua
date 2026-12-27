-- The volume / brightness pop-up (appliance image): a small floating pill at
-- the top of the screen, over every page and menu. Icon, a segmented bar and
-- the level. State and timing come from src/osd.lua.

local Config = require("src.config")
local Osd = require("src.osd")

local math_floor = math.floor
local clamp = Config.clamp
local W, H = 236, 30            -- pill size
local SEGMENTS = 16

return function(Chrome)
    local function speaker(g, x, y, muted)
        g.polygon("fill", x, y + 6, x + 4, y + 6, x + 9, y + 1, x + 9, y + 15, x + 4, y + 10, x, y + 10)
        if muted then
            g.line(x + 12, y + 4, x + 19, y + 12)
            g.line(x + 19, y + 4, x + 12, y + 12)
        else
            g.arc("line", "open", x + 9, y + 8, 5, -0.9, 0.9)
            g.arc("line", "open", x + 9, y + 8, 9, -0.9, 0.9)
        end
    end

    -- headphones (3.5 mm or USB): headband arc and two ear cups
    local function headphones(g, x, y, muted)
        g.arc("line", "open", x + 8, y + 9, 7, math.pi, 2 * math.pi)
        g.rectangle("fill", x, y + 8, 4, 7, 1, 1)
        g.rectangle("fill", x + 12, y + 8, 4, 7, 1, 1)
        if muted then
            g.line(x + 15, y + 1, x + 20, y + 6)
            g.line(x + 20, y + 1, x + 15, y + 6)
        end
    end

    local function sun(g, x, y)
        local cx, cy = x + 9, y + 8
        g.circle("fill", cx, cy, 3.5)
        for i = 0, 7 do
            local a = i * math.pi / 4
            g.line(cx + math.cos(a) * 5.5, cy + math.sin(a) * 5.5, cx + math.cos(a) * 8, cy + math.sin(a) * 8)
        end
    end

    function Chrome:drawOsd()
        local alpha = Osd:alpha()
        if alpha <= 0 then self.osdSince = nil; return end
        local now = love.timer.getTime()
        self.osdSince = self.osdSince or now
        if self:motionOn() then alpha = alpha * clamp((now - self.osdSince) / 0.1 + 0.15, 0, 1) end
        local g = love.graphics
        local C = Config.COLORS
        local accent = Osd.kind == "brightness" and C.AMBER or C.CYAN
        if Osd.muted then accent = C.MUTED end
        local x = math_floor((Config.SCREEN_W - W) / 2)
        local y = 10

        self:setColor(C.PANEL_HI, 0.94 * alpha)
        g.rectangle("fill", x, y, W, H, H / 2, H / 2)
        self:setColor(C.GRID, alpha)
        g.rectangle("line", x + 0.5, y + 0.5, W - 1, H - 1, H / 2, H / 2)

        self:setColor(accent, alpha)
        g.setLineWidth(1.5)
        if Osd.kind == "brightness" then
            sun(g, x + 12, y + 7)
        elseif Osd.output == "speaker" then
            speaker(g, x + 12, y + 7, Osd.muted)
        else
            headphones(g, x + 12, y + 7, Osd.muted)
        end
        g.setLineWidth(1)

        -- segmented bar
        local bx, by, bw, bh = x + 40, y + 11, 150, 8
        local frac = Osd.max > 0 and Osd.value / Osd.max or 0
        local lit = math_floor(frac * SEGMENTS + 0.5)
        if frac > 0 and lit == 0 then lit = 1 end
        local sw = bw / SEGMENTS
        for i = 0, SEGMENTS - 1 do
            if i < lit then self:setColor(accent, alpha) else self:setColor(C.DIM, alpha) end
            g.rectangle("fill", math_floor(bx + i * sw), by, math_floor(sw) - 2, bh)
        end

        -- readout
        local font = self.fontSmall or g.getFont()
        local text = Osd.muted and "MUTE" or tostring(math_floor(frac * 100 + 0.5))
        local prevFont = g.getFont()
        g.setFont(font)
        self:setColor(C.TEXT, alpha)
        g.print(text, math_floor(x + W - 14 - font:getWidth(text)), math_floor(y + (H - font:getHeight()) / 2))
        if prevFont then g.setFont(prevFont) end
    end
end
