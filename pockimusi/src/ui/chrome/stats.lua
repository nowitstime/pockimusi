-- The STATS overlay (menu: STATS, a test setting): FPS and frame time, the
-- app's CPU use as a share of one core, and the battery, in a small plate in
-- the top-left corner of the stage, just under the shoulder pill. The numbers come from src/perf.lua.

local Perf = require("src.perf")

local X, Y, PAD, LINE = 12, 84, 4, 11   -- under the stage's left shoulder pill

return function(Chrome)
    function Chrome:statsOn()
        return self.mockOpt and self.mockOpt.STATS == "ON"
    end

    function Chrome:drawStats()
        if not self:statsOn() then
            self._statsWasOn = false
            return
        end
        if not self._statsWasOn then Perf:reset() end
        self._statsWasOn = true
        local timer = love.timer
        Perf:update(timer and timer.getDelta and timer.getDelta() or 0)

        local g = love.graphics
        local font = self.fontTiny or g.getFont()
        local lines = Perf:lines()
        local w = 0
        for _, line in ipairs(lines) do w = math.max(w, font:getWidth(line)) end
        local h = #lines * LINE + PAD * 2 - 2

        g.setColor(0, 0, 0, 0.62)
        g.rectangle("fill", X, Y, w + PAD * 2, h, 3, 3)
        g.setColor(1, 1, 1, 0.22)
        g.setLineWidth(1)
        g.rectangle("line", X + 0.5, Y + 0.5, w + PAD * 2 - 1, h - 1, 3, 3)
        g.setFont(font)
        for i, line in ipairs(lines) do
            -- CPU and frame rate turn amber when they get tight
            local warn = (i == 1 and Perf.fps > 0 and Perf.fps < 50)
                or (i == 2 and ((Perf.cpu and Perf.cpu > 0.7)
                    or (Perf.battery and Perf.battery <= 15 and not Perf.charging)))
            if warn then g.setColor(1.0, 0.75, 0.3, 1) else g.setColor(0.86, 0.89, 0.96, 0.95) end
            g.print(line, X + PAD, Y + PAD + (i - 1) * LINE)
        end
    end
end
