-- The STATS overlay (menu: PERF METER). ON: FPS and frame time, the app's
-- CPU use as a share of one core, and the battery, in a small plate in the
-- top-left corner of the stage, just under the shoulder pill. FULL: what a
-- frame costs (update, draw, wait), the GPU's draw calls, the panel cache,
-- the CPU and GPU clocks, memory, and the battery's power and drain, with a
-- graph of the last two seconds of frames. The numbers come from
-- src/perf.lua; PERF BENCH (src/perfbench.lua) draws its own plate here.

local Perf = require("src.perf")

local X, Y, PAD, LINE = 12, 84, 4, 11   -- under the stage's left shoulder pill
local GRAPH_H, GRAPH_MS = 30, 50        -- the graph's height, and the ms at its top

return function(Chrome)
    function Chrome:statsOn()
        return self.mockOpt and (self.mockOpt.STATS == "ON" or self.mockOpt.STATS == "FULL")
    end

    function Chrome:statsFull()
        return self.mockOpt and self.mockOpt.STATS == "FULL"
    end

    -- A dark plate with lines of text; warn(i) says which lines go amber.
    -- Returns the plate's bottom
    function Chrome:drawStatsPlate(x, y, lines, warn, minW, extraH)
        local g = love.graphics
        local font = self.fontTiny or g.getFont()
        local w = minW or 0
        for _, line in ipairs(lines) do w = math.max(w, font:getWidth(line)) end
        local h = #lines * LINE + PAD * 2 - 2 + (extraH or 0)
        g.setColor(0, 0, 0, 0.62)
        g.rectangle("fill", x, y, w + PAD * 2, h, 3, 3)
        g.setColor(1, 1, 1, 0.22)
        g.setLineWidth(1)
        g.rectangle("line", x + 0.5, y + 0.5, w + PAD * 2 - 1, h - 1, 3, 3)
        g.setFont(font)
        for i, line in ipairs(lines) do
            if warn and warn(i, line) then g.setColor(1.0, 0.75, 0.3, 1) else g.setColor(0.86, 0.89, 0.96, 0.95) end
            g.print(line, x + PAD, y + PAD + (i - 1) * LINE)
        end
        return y + h, w + PAD * 2
    end

    -- The last HISTORY frames: frame time (white) over the app's own CPU
    -- time per frame (amber), with a line at 16.7 ms (60 FPS)
    local graphPts = {}
    function Chrome:drawStatsGraph(x, y, w)
        local g = love.graphics
        local n = math.min(Perf.histN, Perf.HISTORY)
        if n < 2 then return end
        local step = w / (Perf.HISTORY - 1)
        local function ys(ms) return y + GRAPH_H - math.min(GRAPH_MS, ms) / GRAPH_MS * GRAPH_H end
        g.setColor(1, 1, 1, 0.18)
        g.line(x, ys(1000 / 60), x + w, ys(1000 / 60))
        for pass = 1, 2 do
            local src = (pass == 1) and Perf.histCpu or Perf.hist
            local k = 0
            for i = 1, n do
                -- oldest first
                local idx = (Perf.histN - n + i - 1) % Perf.HISTORY + 1
                graphPts[k + 1] = x + (Perf.HISTORY - n + i - 1) * step
                graphPts[k + 2] = ys(src[idx] or 0)
                k = k + 2
            end
            for i = #graphPts, k + 1, -1 do graphPts[i] = nil end
            if pass == 1 then g.setColor(1.0, 0.75, 0.3, 0.9) else g.setColor(0.86, 0.89, 0.96, 0.95) end
            g.line(graphPts)
        end
    end

    -- PERF BENCH: a line while it runs, then the result card
    local function fmt(v, f) return v and string.format(f, v) or "--" end
    function Chrome:drawPerfBench(Bench)
        local g = love.graphics
        if Bench.active then
            local p = Bench.PHASES[Bench.phase]
            if not p then return end
            local left = math.max(0, Bench.WARMUP + p.secs - Bench.t)
            self:drawStatsPlate(X, Y, {
                string.format("PERF BENCH %d/%d  %s  CACHE %s", Bench.phase, #Bench.PHASES, p.name, p.cache),
                string.format("%s  %dS LEFT  -  ANY BUTTON STOPS", Bench._measuring and "MEASURING" or "SETTLING",
                    math.ceil(left)),
            }, function() return false end)
            return
        end
        local res = Bench.result
        if res.cancelled then
            self:drawStatsPlate(X, Y, { "PERF BENCH STOPPED", "ANY BUTTON: CLOSE" }, function() return false end)
            return
        end
        -- the card: a row per part, the last run's numbers beside them
        local font = self.fontTiny or g.getFont()
        local cx, cy, cw = 16, 58, 608
        local cols = { 0, 104, 150, 196, 242, 288, 330, 380, 436, 492, 548 }
        local head = { "PART", "FPS", "MS", "P95", "UPD", "DRAW", "CALLS", "CPU", "CPU MHZ", "GPU MHZ", "WATTS" }
        local rows = {}
        local prev = Bench.previous
        for i, r in ipairs(res.runs) do
            rows[#rows + 1] = { (r.vsync and "60 " or "UNC ") .. "CACHE " .. r.cache,
                fmt(r.fps, "%.0f"), fmt(r.frameMs, "%.1f"), fmt(r.p95, "%.1f"), fmt(r.upd, "%.2f"),
                fmt(r.draw, "%.2f"), fmt(r.calls, "%.0f"), r.cpu and string.format("%d%%", math.floor(r.cpu * 100 + 0.5)) or "--",
                fmt(r.cpuMHz, "%.0f"), fmt(r.gpuMHz, "%.0f"), fmt(r.watts, "%.2f") }
            local pr = prev and prev.runs[i]
            if pr then
                rows[#rows + 1] = { "  LAST RUN", fmt(pr.fps, "%.0f"), fmt(pr.ms, "%.1f"), fmt(pr.p95, "%.1f"),
                    fmt(pr.upd, "%.2f"), fmt(pr.draw, "%.2f"), fmt(pr.calls, "%.0f"),
                    pr.cpu and string.format("%d%%", math.floor(pr.cpu * 100 + 0.5)) or "--",
                    fmt(pr.cpumhz, "%.0f"), fmt(pr.gpumhz, "%.0f"), fmt(pr.w, "%.2f"), dim = true }
            end
        end
        local title = string.format("PERF BENCH  MSAA %s", res.msaa and (res.msaa .. "X") or "?")
        if prev then title = title .. string.format("   (LAST RUN: MSAA %s, %s)", prev.msaa and (prev.msaa .. "X") or "?", prev.when or "") end
        local notes = { "SAVED TO PERFBENCH.TXT - ANY BUTTON CLOSES" }
        if res.vsyncStuck then table.insert(notes, 1, "VSYNC STAYED ON: UNCAPPED PARTS RAN AT 60 - COMPARE UPD AND DRAW") end
        local h = 14 + (2 + #rows) * 12 + #notes * 12 + 8
        g.setColor(0, 0, 0, 0.82)
        g.rectangle("fill", cx, cy, cw, h, 4, 4)
        g.setColor(1, 1, 1, 0.25)
        g.setLineWidth(1)
        g.rectangle("line", cx + 0.5, cy + 0.5, cw - 1, h - 1, 4, 4)
        g.setFont(font)
        local y = cy + 6
        g.setColor(1.0, 0.75, 0.3, 1)
        g.print(title, cx + 8, y)
        y = y + 14
        g.setColor(0.6, 0.64, 0.72, 1)
        for c, text in ipairs(head) do g.print(text, cx + 8 + cols[c], y) end
        y = y + 12
        for _, row in ipairs(rows) do
            if row.dim then g.setColor(0.55, 0.58, 0.66, 0.9) else g.setColor(0.86, 0.89, 0.96, 1) end
            for c = 1, #head do g.print(row[c], cx + 8 + cols[c], y) end
            y = y + 12
        end
        y = y + 4
        g.setColor(0.6, 0.64, 0.72, 1)
        for _, n in ipairs(notes) do g.print(n, cx + 8, y); y = y + 12 end
    end

    function Chrome:drawStats()
        local Bench = package.loaded["src.perfbench"]
        local benching = Bench and Bench.active
        if not self:statsOn() and not benching and not (Bench and Bench.result) then
            self._statsWasOn = false
            Perf.timing = false
            return
        end
        local timer = love.timer
        local dt = timer and timer.getDelta and timer.getDelta() or 0
        if Bench and (Bench.active or Bench.result) then
            return self:drawPerfBench(Bench)
        end
        if not self._statsWasOn then Perf:reset() end
        self._statsWasOn = true
        Perf:update(dt)

        if self:statsFull() then
            Perf.timing = true
            Perf:detailUpdate(dt)
            local lines = Perf:detailLines()
            local d = Perf.detail
            local bottom, w = self:drawStatsPlate(X, Y, lines, function(i, line)
                if i == 1 then return (d.fps or 60) < 50 end
                if line:find("^CPU") then return (Perf.cpu or 0) > 0.7 end
                if line:find("^BAT") then return Perf.battery and Perf.battery <= 15 and not Perf.charging end
                if line:find("^AUDIO") then return (d.xrunsNew or 0) > 0 end
                return false
            end, 240, GRAPH_H + 6)
            self:drawStatsGraph(X + PAD, bottom - GRAPH_H - PAD, w - PAD * 2)
            return
        end
        Perf.timing = false
        local lines = Perf:lines()
        self:drawStatsPlate(X, Y, lines, function(i)
            -- CPU and frame rate turn amber when they get tight
            return (i == 1 and Perf.fps > 0 and Perf.fps < 50)
                or (i == 2 and ((Perf.cpu and Perf.cpu > 0.7)
                    or (Perf.battery and Perf.battery <= 15 and not Perf.charging)))
        end)
    end
end
