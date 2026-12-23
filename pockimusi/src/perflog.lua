-- ============================================================================
-- src/perflog.lua — How smooth it runs, and what it costs the battery
--
-- On the handheld nobody can watch a profiler, so the log carries it. Three
-- outputs, all off unless asked for (POCKIMUSI_PERFLOG=1; on the handheld,
-- the word "perf" in POCKIMUSI/conf/debug.txt sets it):
--
-- 1. A line in the app log every 5 s:
--   [Pockimusi] perf: 59.9 fps, worst frame 41 ms, 3 slow (>25 ms),
--     update 2.1/9.0 ms, draw 6.3/18.2 ms, cpu 48%, lua 9.1 MB (+0.4 MB/s),
--     voices 6, xruns +0, clock 612 MHz, gpu 420 MHz, 47.1 C, sys 22%,
--     battery 78% 3.91 V
--   update and draw are the app's own time each frame (average/worst); wait
--   is the rest of the frame (the GPU and the screen). A frame that is slow
--   while update + draw stay small waited on the GPU; one where they are big
--   was the app's Lua. Draw calls (average/worst) count GPU batches. xruns
--   count the sound engine's dropouts in that time. clock is the CPU's
--   average speed over the 5 s (cpufreq time_in_state), the best stand-in
--   for power the handheld has; sys is how busy all four cores were.
--
-- 2. A live sample each second, appended to POCKIMUSI_PERFLIVE (on the
--   handheld /run/logs/perf-live.txt, in RAM), which the USB web updater
--   shows as live graphs. After LIVE_MAX lines it moves to perf-live-prev.txt
--   and starts again, so it never grows.
--
-- 3. One summary line per session, written once when the game quits, to
--   POCKIMUSI_PERFSUMMARY (on the handheld logs/perf-sessions.txt on the
--   card; elsewhere perf-sessions.txt in the save folder). Builds and
--   settings can be compared line by line without wearing out the card.
--
-- Sleep (or anything that stops the game for over GAP seconds) is left out:
-- its time, its frames and the battery it used. Frames after the game chose
-- to idle (the 20-30 fps throttle when nothing moves) are kept apart, so the
-- frame-time percentiles describe the frames that had to be quick.
-- ============================================================================

local Perf     = require("src.perf")
local DevStats = require("src.devstats")

local PerfLog = {
    EVERY = 5.0,        -- seconds per log line
    LIVE_EVERY = 1.0,   -- seconds per live sample
    LIVE_MAX = 120,     -- live samples per file before it moves to -prev
    BAT_EVERY = 5.0,    -- seconds between battery / heat reads
    GAP = 1.5,          -- a frame longer than this was a sleep or a stall
    SLOW_MS = 25,       -- a frame longer than this is counted as slow
    IDLE_SLACK_MS = 80, -- after a chosen rest (up to 48 ms), slow only past this
    SLOW_UPDATE_MS = 50, -- an update this long is broken down by part in the log
    MIN_SESSION = 30,   -- seconds awake before a session gets a summary line
    HIST_MAX = 200,     -- frame-time histogram: 1 ms buckets up to here
    _marks = {},        -- this update's parts: name, time, name, time...
    _nMarks = 0,
    _statsBuf = {},     -- reused by love.graphics.getStats(buf) to avoid GC
    on = nil,           -- nil until enabled() first decides
    livePath = nil,
    summaryPath = nil,
    build = nil,
}

local function clock()
    local lt = love and love.timer
    if lt and lt.getTime then return lt.getTime() end
    return os.clock()
end

local function getenv(k)
    local g = os and os.getenv
    local v = g and g(k)
    return (v and v ~= "") and v or nil
end

-- On the handheld (pocki-init sets POCKIMUSI_UP0 and HOME = the POCKIMUSI
-- drive), "perf" in conf/debug.txt, for an image whose pocki-init predates
-- the switch: the same files it would have named
local function handheldSwitch()
    local home = getenv("POCKIMUSI_UP0") and getenv("HOME")
    local f = home and io and io.open and io.open(home .. "/conf/debug.txt", "r")
    if not f then return nil end
    local text = f:read("*a") or ""
    f:close()
    if not text:find("perf", 1, true) then return nil end
    local run = io.open("/run/logs/boot.txt", "r") or io.open("/run/logs/pockimusi.txt", "r")
    if run then run:close() end
    return run and "/run/logs/perf-live.txt" or nil, home .. "/logs/perf-sessions.txt"
end

function PerfLog:enabled()
    if self.on ~= nil then return self.on end
    self.on = (getenv("POCKIMUSI_PERFLOG") == "1")
    local live, summary = getenv("POCKIMUSI_PERFLIVE"), getenv("POCKIMUSI_PERFSUMMARY")
    if not self.on then
        live, summary = handheldSwitch()
        self.on = summary ~= nil
    end
    if self.on then
        self.livePath = live
        self.summaryPath = summary
        self.build = getenv("POCKIMUSI_BUILD")
        self:reset()
        self:startSession()
    end
    return self.on
end

-- The 5 s line's counters
function PerfLog:reset()
    self._t0 = clock()
    self._frames, self._slow, self._worstDt = 0, 0, 0
    self._updSum, self._updMax, self._drawSum, self._drawMax = 0, 0, 0, 0
    self._callsSum, self._callsMax, self._dtSum = 0, 0, 0
    self._cpu0 = Perf:cpuSeconds()
    self._mem0 = collectgarbage("count")
    self._xruns0 = nil
    self._tis0 = DevStats:cpuTimeInState()
    self._busy0, self._ticks0 = DevStats:cpuTicks()
end

-- ---------------------------------------------------------------------------
-- The session: everything since the game started (or the log was turned on)
-- ---------------------------------------------------------------------------
function PerfLog:startSession()
    local hist = {}
    for i = 1, self.HIST_MAX + 1 do hist[i] = 0 end
    local busy, ticks = DevStats:cpuTicks()
    self._ses = {
        started = os and os.time and os.time() or nil,
        awake = 0, frames = 0, busyFrames = 0, hist = hist,
        worst = 0, slow = 0, idleSecs = 0,
        updSum = 0, drawSum = 0, callsSum = 0,
        cpu0 = Perf:cpuSeconds(),
        busy0 = busy, ticks0 = ticks,
        tis0 = DevStats:cpuTimeInState(),
        gpuSum = 0, gpuN = 0,
        tempSum = 0, tempN = 0, tempMax = nil,
        luaMax = 0, voicesMax = 0,
        xr0 = nil, xr = nil,
        gaps = 0, gapSecs = 0,
        -- battery: the stretches on battery between sleeps and charging
        bat0 = nil, batLast = nil, seg = nil,
        drop = 0, dropSecs = 0, steps = 0, stepSecs = 0, mvDrop = 0,
        maSum = 0, maN = 0, charged = false,
    }
    self._idleNext = false
    self._live = { t0 = clock(), frames = 0, dtSum = 0, worst = 0, slow = 0,
        updSum = 0, drawSum = 0, cpu0 = Perf:cpuSeconds(), busy0 = busy, ticks0 = ticks }
    self._liveN = 0
    self._batTimer = nil
    self._bat, self._temp = nil, nil
end

-- love.run calls this when it chose to sleep after a frame (nothing moving):
-- the next frame's time is the game resting, not working
function PerfLog:idled()
    if self.on then self._idleNext = true end
end

-- A battery reading into the session's stretches on battery
function PerfLog:_battery(b, now)
    local s = self._ses
    if not (s and b) then return end
    if not s.bat0 then s.bat0 = b end
    s.batLast = b
    if b.status ~= "D" then
        if b.status == "C" or b.status == "F" then s.charged = true end
        self:_closeSegment()
        return
    end
    if b.ma and b.ma ~= 0 then s.maSum, s.maN = s.maSum + math.abs(b.ma), s.maN + 1 end
    local g = s.seg
    if not g then
        s.seg = { t0 = now, pct0 = b.pct, minPct = b.pct, mv0 = b.mv, t = now, pct = b.pct, mv = b.mv }
        return
    end
    if b.pct < g.minPct then
        -- the gauge reached a new low: time step to step is the clean measure
        -- (ignoring +1% / -1% fuel-gauge bounce)
        g.minPct = b.pct
        if not g.tStep then g.tStep, g.pctStep = now, b.pct
        else g.tLastStep, g.pctLastStep = now, b.pct end
    end
    g.t, g.pct, g.mv = now, b.pct, b.mv
end

function PerfLog:_closeSegment()
    local s = self._ses
    local g = s and s.seg
    if not g then return end
    s.seg = nil
    local secs = g.t - g.t0
    if secs <= 0 then return end
    s.drop = s.drop + math.max(0, g.pct0 - g.pct)
    s.dropSecs = s.dropSecs + secs
    if g.mv0 and g.mv then s.mvDrop = s.mvDrop + (g.mv0 - g.mv) end
    if g.tLastStep and g.tLastStep > g.tStep then
        s.steps = s.steps + (g.pctStep - g.pctLastStep)
        s.stepSecs = s.stepSecs + (g.tLastStep - g.tStep)
    end
end

-- Battery use while awake on battery, % per hour, or nil (too little yet)
function PerfLog:drainPerHour()
    local s = self._ses
    if not s then return nil end
    local steps, stepSecs, drop, dropSecs = s.steps, s.stepSecs, s.drop, s.dropSecs
    local g = s.seg
    if g then   -- the open stretch counts too
        dropSecs = dropSecs + (g.t - g.t0)
        drop = drop + math.max(0, g.pct0 - g.pct)
        if g.tLastStep and g.tLastStep > g.tStep then
            steps = steps + (g.pctStep - g.pctLastStep)
            stepSecs = stepSecs + (g.tLastStep - g.tStep)
        end
    end
    if steps >= 2 and stepSecs >= 300 then return steps / stepSecs * 3600, true end
    if dropSecs >= 600 and drop >= 1 then return drop / dropSecs * 3600, false end
    return nil
end

local function percentile(hist, n, p)
    if n <= 0 then return nil end
    local want, acc = n * p, 0
    for i = 1, #hist do
        acc = acc + hist[i]
        if acc >= want then return i - 0.5 end   -- bucket i holds [i-1, i) ms
    end
    return #hist
end

-- ---------------------------------------------------------------------------
-- Frame timing
-- ---------------------------------------------------------------------------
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
    if self._live then self._live.updSum = self._live.updSum + ms end
    if self._ses then self._ses.updSum = self._ses.updSum + ms end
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
    if self._live then self._live.drawSum = self._live.drawSum + ms end
    if self._ses then self._ses.drawSum = self._ses.drawSum + ms end
    local g = love and love.graphics
    if g and g.getStats then
        local stats = g.getStats(self._statsBuf)
        local calls = type(stats) == "table" and stats.drawcalls
        if calls then
            self._callsSum = self._callsSum + calls
            if calls > self._callsMax then self._callsMax = calls end
            if self._ses then self._ses.callsSum = self._ses.callsSum + calls end
        end
    end
end

-- A sleep or a long stall: none of it counts
function PerfLog:_gap(dt)
    local s = self._ses
    if s then
        s.gaps, s.gapSecs = s.gaps + 1, s.gapSecs + dt
        self:_closeSegment()
    end
    self:reset()
    if self._live then
        local L = self._live
        L.t0, L.frames, L.dtSum, L.worst, L.slow, L.updSum, L.drawSum = clock(), 0, 0, 0, 0, 0, 0
        L.cpu0 = Perf:cpuSeconds()
        L.busy0, L.ticks0 = DevStats:cpuTicks()
    end
    self._batTimer = nil   -- read the battery again straight away
end

-- Once a frame with the frame's dt (seconds); synth: the Synth facade
-- (its backend's telemetry gives voices and xruns). Returns the line when
-- one is printed.
function PerfLog:frame(dt, synth)
    if not self:enabled() then return nil end
    dt = dt or 0
    local idle = self._idleNext
    self._idleNext = false
    if dt > self.GAP then
        self:_gap(dt)
        return nil
    end
    local ms = dt * 1000
    -- a frame after a chosen rest is long on purpose: it only counts as slow
    -- (or as the worst) when it ran well past the longest rest
    local hitch = idle and (ms > self.IDLE_SLACK_MS) and ms or (not idle and ms) or 0
    self._frames = self._frames + 1
    self._dtSum = self._dtSum + ms
    if hitch > self.SLOW_MS then self._slow = self._slow + 1 end
    if hitch > self._worstDt then self._worstDt = hitch end

    local backend = synth and synth.backend
    local xruns = backend and backend._lastXruns
    if self._xruns0 == nil then self._xruns0 = xruns end
    local voices = backend and backend._lastActiveVoices

    local now = clock()
    local s = self._ses
    if s then
        s.awake = s.awake + dt
        s.frames = s.frames + 1
        if idle then
            s.idleSecs = s.idleSecs + dt
        else
            s.busyFrames = s.busyFrames + 1
            local b = math.floor(ms) + 1
            if b > self.HIST_MAX + 1 then b = self.HIST_MAX + 1 end
            s.hist[b] = s.hist[b] + 1
            if ms > self.SLOW_MS then s.slow = s.slow + 1 end
        end
        if hitch > s.worst then s.worst = hitch end
        if s.xr0 == nil then s.xr0 = xruns end
        s.xr = xruns
        if voices and voices > s.voicesMax then s.voicesMax = voices end

        self._batTimer = (self._batTimer or self.BAT_EVERY) + dt
        if self._batTimer >= self.BAT_EVERY then
            self._batTimer = 0
            self._bat = DevStats:battery()
            self:_battery(self._bat, now)
            self._temp = DevStats:tempC()
            if self._temp then
                s.tempSum, s.tempN = s.tempSum + self._temp, s.tempN + 1
                if not s.tempMax or self._temp > s.tempMax then s.tempMax = self._temp end
            end
            local lua = collectgarbage("count") / 1024
            if lua > s.luaMax then s.luaMax = lua end
        end
    end

    if self.livePath and self._live then self:_liveFrame(ms, hitch, now, xruns, voices) end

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
    if voices then parts[#parts + 1] = string.format("voices %d", voices) end
    if xruns and self._xruns0 then
        parts[#parts + 1] = string.format("xruns %+d", xruns - self._xruns0)
    end
    -- the handheld's own numbers (left out where the files aren't there)
    local mhz = DevStats.avgMHz(self._tis0, (DevStats:cpuTimeInState()))
    if mhz then parts[#parts + 1] = string.format("clock %d MHz", mhz) end
    local gpu = DevStats:gpuMHz()
    if gpu then
        parts[#parts + 1] = string.format("gpu %d MHz", gpu)
        if s then s.gpuSum, s.gpuN = s.gpuSum + gpu, s.gpuN + 1 end
    end
    if self._temp then parts[#parts + 1] = string.format("%.1f C", self._temp) end
    local busy, ticks = DevStats:cpuTicks()
    if busy and self._busy0 and ticks > self._ticks0 then
        parts[#parts + 1] = string.format("sys %d%%", math.floor((busy - self._busy0) / (ticks - self._ticks0) * 100 + 0.5))
    end
    local b = self._bat
    if b then
        local bat = string.format("battery %d%%", b.pct)
        if b.mv then bat = bat .. string.format(" %.2f V", b.mv / 1000) end
        if b.status == "C" then bat = bat .. (b.ma and b.ma > 0 and string.format(" charging %d mA", b.ma) or " charging") end
        parts[#parts + 1] = bat
    end
    local line = "[Pockimusi] perf: " .. table.concat(parts, ", ")
    if print then print(line) end
    self:reset()
    return line
end

-- ---------------------------------------------------------------------------
-- Live samples (once a second, to a file in RAM)
-- ---------------------------------------------------------------------------
function PerfLog:_liveFrame(ms, hitch, now, xruns, voices)
    local L = self._live
    L.frames = L.frames + 1
    L.dtSum = L.dtSum + ms
    if hitch > L.worst then L.worst = hitch end
    if hitch > self.SLOW_MS then L.slow = L.slow + 1 end
    local wall = now - L.t0
    if wall < self.LIVE_EVERY then return end

    local n = math.max(L.frames, 1)
    local f = string.format
    local parts = {
        f("t=%.1f", self._ses and self._ses.awake or wall),
        f("fps=%.1f", L.frames / wall),
        f("ft=%.1f", L.dtSum / n),
        f("worst=%.0f", L.worst),
        f("slow=%d", L.slow),
        f("upd=%.1f", L.updSum / n),
        f("draw=%.1f", L.drawSum / n),
    }
    local cpu1 = Perf:cpuSeconds()
    if cpu1 and L.cpu0 then parts[#parts + 1] = f("cpu=%d", math.floor((cpu1 - L.cpu0) / wall * 100 + 0.5)) end
    local busy, ticks = DevStats:cpuTicks()
    if busy and L.busy0 and ticks > L.ticks0 then
        parts[#parts + 1] = f("sys=%d", math.floor((busy - L.busy0) / (ticks - L.ticks0) * 100 + 0.5))
    end
    local mhz = DevStats:cpuMHz()
    if mhz then parts[#parts + 1] = f("mhz=%d", mhz) end
    local gpu = DevStats:gpuMHz()
    if gpu then parts[#parts + 1] = f("gpu=%d", gpu) end
    if self._temp then parts[#parts + 1] = f("temp=%.1f", self._temp) end
    parts[#parts + 1] = f("lua=%.1f", collectgarbage("count") / 1024)
    if voices then parts[#parts + 1] = f("voices=%d", voices) end
    local s = self._ses
    if xruns and s and s.xr0 then parts[#parts + 1] = f("xr=%d", xruns - s.xr0) end
    local b = self._bat
    if b then
        parts[#parts + 1] = f("bat=%d", b.pct)
        if b.mv then parts[#parts + 1] = f("mv=%d", b.mv) end
        if b.ma then parts[#parts + 1] = f("ma=%d", b.ma) end
        parts[#parts + 1] = "st=" .. b.status
    end
    local drain = self:drainPerHour()
    if drain then parts[#parts + 1] = f("drain=%.1f", drain) end
    self:_writeLive(table.concat(parts, " "))

    L.t0, L.frames, L.dtSum, L.worst, L.slow, L.updSum, L.drawSum = now, 0, 0, 0, 0, 0, 0
    L.cpu0, L.busy0, L.ticks0 = cpu1, busy, ticks
end

function PerfLog:_writeLive(line)
    if self._liveN >= self.LIVE_MAX then
        if self._liveFile then self._liveFile:close() self._liveFile = nil end
        local prev = self.livePath:gsub("%.txt$", "") .. "-prev.txt"
        os.remove(prev)
        os.rename(self.livePath, prev)
        self._liveN = 0
    end
    if not self._liveFile then
        -- a fresh file each session and after each move
        self._liveFile = io.open(self.livePath, self._liveOpened and "a" or "w")
        self._liveOpened = true
        if not self._liveFile then self.livePath = nil return end
        self._liveFile:setvbuf("line")
    end
    self._liveFile:write(line, "\n")
    self._liveN = self._liveN + 1
end

-- ---------------------------------------------------------------------------
-- The session's summary line
-- ---------------------------------------------------------------------------

-- Test settings and audio options that aren't the default, so lines from
-- different settings can be told apart. e.g. "STATS:ON,CHVIEW:GRID"
local function settingsTag()
    local Chrome = package.loaded["src.ui.chrome"]
    local out = {}
    if Chrome and Chrome.mockOpt and Chrome.MOCK_OPT_DEFAULTS and Chrome.MOCK_OPT_ORDER then
        for _, k in ipairs(Chrome.MOCK_OPT_ORDER) do
            local v, d = Chrome.mockOpt[k], Chrome.MOCK_OPT_DEFAULTS[k]
            if v ~= nil and v ~= d then out[#out + 1] = k .. ":" .. tostring(v) end
        end
    end
    return #out > 0 and table.concat(out, ",") or "default"
end

-- The summary as a line of key=value words (nil before MIN_SESSION awake)
function PerfLog:summary(synth)
    local s = self._ses
    if not (self.on and s) or s.awake < self.MIN_SESSION then return nil end
    self:_closeSegment()
    local f = string.format
    local parts = {}
    local function add(k, v) if v ~= nil then parts[#parts + 1] = k .. "=" .. v end end
    if s.started and os.date then add("when", os.date("%Y-%m-%dT%H:%M", s.started)) end
    add("build", self.build or "dev")
    add("min", f("%.1f", s.awake / 60))
    add("fps", f("%.1f", s.frames / s.awake))
    local bn = s.busyFrames
    add("p50", bn > 0 and f("%.1f", percentile(s.hist, bn, 0.50)) or nil)
    add("p95", bn > 0 and f("%.1f", percentile(s.hist, bn, 0.95)) or nil)
    add("p99", bn > 0 and f("%.1f", percentile(s.hist, bn, 0.99)) or nil)
    add("worst", f("%.0f", s.worst))
    add("slow", bn > 0 and f("%.2f%%", s.slow / bn * 100) or nil)
    add("idle", f("%d%%", math.floor(s.idleSecs / s.awake * 100 + 0.5)))
    local n = math.max(s.frames, 1)
    add("upd", f("%.2f", s.updSum / n))
    add("draw", f("%.2f", s.drawSum / n))
    if s.callsSum > 0 then add("calls", f("%d", math.floor(s.callsSum / n + 0.5))) end
    local cpu1 = Perf:cpuSeconds()
    if cpu1 and s.cpu0 then add("cpu", f("%d%%", math.floor((cpu1 - s.cpu0) / s.awake * 100 + 0.5))) end
    local busy, ticks = DevStats:cpuTicks()
    if busy and s.busy0 and ticks > s.ticks0 then
        add("sys", f("%d%%", math.floor((busy - s.busy0) / (ticks - s.ticks0) * 100 + 0.5)))
    end
    add("mhz", DevStats.avgMHz(s.tis0, (DevStats:cpuTimeInState())))
    if s.gpuN > 0 then add("gpu", f("%d", math.floor(s.gpuSum / s.gpuN + 0.5))) end
    if s.tempN > 0 then add("temp", f("%.1f/%.1f", s.tempSum / s.tempN, s.tempMax)) end
    add("lua", f("%.1f", math.max(s.luaMax, collectgarbage("count") / 1024)))
    add("voices", s.voicesMax > 0 and s.voicesMax or nil)
    if s.xr and s.xr0 then add("xruns", s.xr - s.xr0) end
    local b0, b1 = s.bat0, s.batLast
    if b0 and b1 then
        add("bat", f("%d-%d", b0.pct, b1.pct))
        if b0.mv and b1.mv then add("mv", f("%d-%d", b0.mv, b1.mv)) end
        local drain, clean = self:drainPerHour()
        if drain then
            add("drain", f("%.1f%%/h%s", drain, clean and "" or "~"))
            if drain > 0 then add("life", f("%.1fh", 100 / drain)) end
        end
        if s.dropSecs > 0 and s.mvDrop ~= 0 then add("mvh", f("%.0f", s.mvDrop / s.dropSecs * 3600)) end
        if s.maN > 0 then add("ma", f("%d", math.floor(s.maSum / s.maN + 0.5))) end
        if s.charged then add("charging", "yes") end
    end
    add("sleeps", s.gaps > 0 and s.gaps or nil)
    local D = package.loaded["src.ui.display"]
    if D then add("style", D.style) end
    local Config = package.loaded["src.config"]
    local backend = synth and synth.backend
    if backend then add("audio", tostring(backend.name or "love")) end
    if Config and Config.NATIVE_BLOCK_FRAMES then add("block", Config.NATIVE_BLOCK_FRAMES) end
    add("opts", settingsTag())
    return table.concat(parts, " ")
end

-- When the game quits: the summary goes in the log and on the card
function PerfLog:finish(synth)
    if not self.on then return nil end
    if self._liveFile then self._liveFile:close() self._liveFile = nil end
    local line = self:summary(synth)
    if not line then return nil end
    if print then print("[Pockimusi] perf session: " .. line) end
    local header = "# Pockimusi perf sessions: one line a session (src/perflog.lua)\n"
    if self.summaryPath then
        local exists = io.open(self.summaryPath, "r")
        if exists then exists:close() end
        local out = io.open(self.summaryPath, "a")
        if out then
            if not exists then out:write(header) end
            out:write(line, "\n")
            out:close()
        end
    else
        local fs = love and love.filesystem
        if fs and fs.append then
            if not (fs.getInfo and fs.getInfo("perf-sessions.txt")) then pcall(fs.write, "perf-sessions.txt", header) end
            pcall(fs.append, "perf-sessions.txt", line .. "\n")
        end
    end
    self._ses = nil   -- once a session
    return line
end

return PerfLog
