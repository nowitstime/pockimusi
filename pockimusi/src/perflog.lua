-- ============================================================================
-- src/perflog.lua — A line in the log every few seconds: how smooth it runs
--
-- On the handheld nobody can watch a profiler, so the log carries it:
--   [Pockimusi] perf: 59.9 fps, worst frame 41 ms, 3 slow (>25 ms),
--     update 2.1/9.0 ms, draw 6.3/18.2 ms, cpu 48%, lua 9.1 MB (+0.4 MB/s),
--     voices 6, xruns +0
-- update and draw are the app's own time each frame (average/worst); wait
-- is the rest of the frame (the GPU and the screen). A frame that is slow
-- while update + draw stay small waited on the GPU; one where they are big
-- was the app's Lua. Draw calls (average/worst) count GPU batches. xruns count the sound
-- engine's dropouts in that time.
--
-- On by default where the handheld's launcher started the app (it sets
-- POCKIMUSI_UP0); POCKIMUSI_PERFLOG=1 turns it on anywhere, =0 off.
-- ============================================================================

local Perf = require("src.perf")

local PerfLog = {
    EVERY = 5.0,        -- seconds per line
    SLOW_MS = 25,       -- a frame longer than this is counted as slow
    SLOW_UPDATE_MS = 50, -- an update this long is broken down by part in the log
    _marks = {},        -- this update's parts: name, time, name, time...
    _nMarks = 0,
    on = nil,           -- nil until enabled() first decides
}

local function clock()
    local t = love and love.timer and love.timer.getTime
    return t and t() or os.clock()
end

function PerfLog:enabled()
    if self.on ~= nil then return self.on end
    local getenv = os and os.getenv
    local force = getenv and getenv("POCKIMUSI_PERFLOG")
    if force == "1" then self.on = true
    elseif force == "0" then self.on = false
    else self.on = (getenv and getenv("POCKIMUSI_UP0") or "") ~= "" end
    if self.on then self:reset() end
    return self.on
end

function PerfLog:reset()
    self._t0 = clock()
    self._frames, self._slow, self._worstDt = 0, 0, 0
    self._updSum, self._updMax, self._drawSum, self._drawMax = 0, 0, 0, 0
    self._callsSum, self._callsMax, self._dtSum = 0, 0, 0
    self._cpu0 = Perf:cpuSeconds()
    self._mem0 = collectgarbage("count")
    self._xruns0 = nil
end

function PerfLog:beginUpdate()
    if not self.on then return end
    self._tu = clock()
    self._nMarks = 0
end

-- The end of one part of the update (Input, Looper, Synth...)
function PerfLog:mark(name)
    if not (self.on and self._tu) then return end
    local n = self._nMarks
    self._marks[n + 1], self._marks[n + 2] = name, clock()
    self._nMarks = n + 2
end

function PerfLog:endUpdate()
    if not (self.on and self._tu) then return end
    local tEnd = clock()
    local ms = (tEnd - self._tu) * 1000
    self._updSum = self._updSum + ms
    if ms > self._updMax then self._updMax = ms end
    if ms >= self.SLOW_UPDATE_MS and self._nMarks > 0 then
        -- which parts took the time, biggest first
        local parts, prev = {}, self._tu
        for i = 1, self._nMarks, 2 do
            local name, t = self._marks[i], self._marks[i + 1]
            parts[#parts + 1] = { name = name, ms = (t - prev) * 1000 }
            prev = t
        end
        parts[#parts + 1] = { name = "rest", ms = (tEnd - prev) * 1000 }
        table.sort(parts, function(a, b) return a.ms > b.ms end)
        local out = {}
        for i = 1, math.min(3, #parts) do
            if parts[i].ms >= 1 then out[#out + 1] = string.format("%s %.0f ms", parts[i].name, parts[i].ms) end
        end
        if print then print(string.format("[Pockimusi] slow update %.0f ms: %s", ms, table.concat(out, ", "))) end
    end
end

function PerfLog:beginDraw() if self.on then self._td = clock() end end
function PerfLog:endDraw()
    if not (self.on and self._td) then return end
    local ms = (clock() - self._td) * 1000
    self._drawSum = self._drawSum + ms
    if ms > self._drawMax then self._drawMax = ms end
    local g = love and love.graphics
    local okS, stats = false, nil
    if g and g.getStats then okS, stats = pcall(g.getStats) end
    local calls = okS and type(stats) == "table" and stats.drawcalls
    if calls then
        self._callsSum = self._callsSum + calls
        if calls > self._callsMax then self._callsMax = calls end
    end
end

-- Once a frame with the frame's dt (seconds); synth: the Synth facade
-- (its backend's telemetry gives voices and xruns). Returns the line when
-- one is printed.
function PerfLog:frame(dt, synth)
    if not self:enabled() then return nil end
    local ms = (dt or 0) * 1000
    self._frames = self._frames + 1
    self._dtSum = self._dtSum + ms
    if ms > self.SLOW_MS then self._slow = self._slow + 1 end
    if ms > self._worstDt then self._worstDt = ms end

    local backend = synth and synth.backend
    local xruns = backend and backend._lastXruns
    if self._xruns0 == nil then self._xruns0 = xruns end

    local now = clock()
    local wall = now - self._t0
    if wall < self.EVERY then return nil end

    local n = math.max(self._frames, 1)
    local cpu1, mem1 = Perf:cpuSeconds(), collectgarbage("count")
    local parts = {
        string.format("%.1f fps", self._frames / wall),
        string.format("worst frame %.0f ms", self._worstDt),
        string.format("%d slow (>%d ms)", self._slow, self.SLOW_MS),
        string.format("update %.1f/%.1f ms", self._updSum / n, self._updMax),
        string.format("draw %.1f/%.1f ms", self._drawSum / n, self._drawMax),
        -- the rest of each frame: waiting for the GPU and the screen
        string.format("wait %.1f ms", math.max(0, (self._dtSum - self._updSum - self._drawSum) / n)),
    }
    if self._callsSum > 0 then
        parts[#parts + 1] = string.format("draw calls %d/%d", math.floor(self._callsSum / n + 0.5), self._callsMax)
    end
    if cpu1 and self._cpu0 then
        parts[#parts + 1] = string.format("cpu %d%%", math.floor((cpu1 - self._cpu0) / wall * 100 + 0.5))
    end
    parts[#parts + 1] = string.format("lua %.1f MB (%+.1f MB/s)", mem1 / 1024, (mem1 - self._mem0) / 1024 / wall)
    if backend and backend._lastActiveVoices then
        parts[#parts + 1] = string.format("voices %d", backend._lastActiveVoices)
    end
    if xruns and self._xruns0 then
        parts[#parts + 1] = string.format("xruns %+d", xruns - self._xruns0)
    end
    local line = "[Pockimusi] perf: " .. table.concat(parts, ", ")
    if print then print(line) end
    self:reset()
    return line
end

return PerfLog
