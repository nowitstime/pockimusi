-- ============================================================================
-- src/perfbench.lua — PERF BENCH (menu: TESTING): what a frame costs, and
-- what the battery pays, with the panel cache on and off
--
-- Runs on the play screen with the loop playing (it starts it, and puts it
-- back as it was), in four parts:
--   1. UNCAPPED, CACHE ON    vsync off: frames as fast as they go, so the
--   2. UNCAPPED, CACHE OFF   frame time is the real cost (CPU and GPU)
--   3. 60 FPS, CACHE ON      vsync on, as normal: the app's CPU share, the
--   4. 60 FPS, CACHE OFF     CPU and GPU clocks (they drop when there's less
--                            to do) and the battery's power, where the
--                            kernel reports it
-- Each part settles for a moment before it measures. About 45 seconds in
-- all; any button stops it. The result shows on screen until a button is
-- pressed, goes to the log, and is added to perfbench.txt in the save
-- folder, one line a run, with the window's MSAA. To compare 2x and 4x MSAA:
-- run it, switch TESTING -> SMOOTHING, restart, run it again; the card shows
-- the last run's numbers next to the new ones.
--
-- Where the driver won't turn vsync off (some handheld kernels), the
-- uncapped parts stay at 60 FPS: the card says so, and their draw and
-- update times (the app's own CPU work) still compare.
-- ============================================================================

local Perf = require("src.perf")

local PerfBench = {
    FILE = "perfbench.txt",
    WARMUP = 1.5,          -- seconds each part settles before it measures
    SAMPLE_EVERY = 0.5,    -- seconds between clock and power reads
    PHASES = {
        { cache = "ON",  vsync = false, secs = 6,  name = "UNCAPPED" },
        { cache = "OFF", vsync = false, secs = 6,  name = "UNCAPPED" },
        { cache = "ON",  vsync = true,  secs = 15, name = "60 FPS" },
        { cache = "OFF", vsync = true,  secs = 15, name = "60 FPS" },
    },

    active = false,        -- running
    uncapped = false,      -- this part runs with vsync off (main.lua skips its 1 ms nap)
    phase = 0,
    t = 0,                 -- seconds into this part
    result = nil,          -- the last run's numbers, shown until a button press
    previous = nil,        -- the run before it (from perfbench.txt)
    _saved = nil,          -- what to put back
}

local function chrome() return require("src.ui.chrome") end

local function setVSync(on)
    local w = love and love.window
    if w and w.setVSync then pcall(w.setVSync, on and 1 or 0) end
end

local function windowMSAA()
    local w = love and love.window
    if not (w and w.getMode) then return nil end
    local _, _, flags = w.getMode()
    return type(flags) == "table" and flags.msaa or nil
end

local function readNum(path)
    local f = io and io.open and io.open(path, "r")
    if not f then return nil end
    local v = tonumber(f:read("*l") or "")
    f:close()
    return v
end

-- ---------------------------------------------------------------------------
-- Running
-- ---------------------------------------------------------------------------
function PerfBench:start()
    if self.active then return end
    local Chrome, Looper = chrome(), require("src.looper")
    local w = love and love.window
    self._saved = {
        cache = Chrome.mockOpt.CACHE or "ON",
        vsync = w and w.getVSync and w.getVSync() or 1,
        playing = Looper.playing,
    }
    if not Looper.playing then Looper:setPlaying(true) end
    self.active, self.result = true, nil
    self.previous = self:readLast()
    self.runs = {}
    self.phase = 0
    self._age = 0
    Perf.onFrame = function(dt, upd, draw, wait, calls) self:frame(dt, upd, draw, wait, calls) end
    self:nextPhase()
end

function PerfBench:nextPhase()
    self.phase = self.phase + 1
    local p = self.PHASES[self.phase]
    if not p then return self:finish() end
    chrome():setMockOpt("CACHE", p.cache)
    setVSync(p.vsync)
    self.uncapped = not p.vsync
    self.t = 0
    self._sampleT = 0
    self.cur = { name = p.name, cache = p.cache, vsync = p.vsync, frames = 0, dts = {},
                 upd = 0, draw = 0, wait = 0, calls = 0,
                 nSample = 0, cpuMHz = 0, gpuMHz = 0, nPower = 0, watts = 0, amps = 0 }
    self._measuring = false
end

-- Every frame (Perf.onFrame, after present)
function PerfBench:frame(dt, upd, draw, wait, calls)
    local c = self.active and self._measuring and self.cur
    if not c then return end
    c.frames = c.frames + 1
    c.dts[c.frames] = dt * 1000
    c.upd, c.draw, c.wait, c.calls = c.upd + upd, c.draw + draw, c.wait + wait, c.calls + calls
end

function PerfBench:sample()
    local c = self.cur
    local s = Perf:findSensors()
    c.nSample = c.nSample + 1
    local cf = s.cpuFreq and readNum(s.cpuFreq)
    local gf = s.gpuFreq and readNum(s.gpuFreq)
    if cf and cf <= 0 then cf = nil end
    if gf and gf <= 0 then gf = nil end
    c.cpuMHz = c.cpuMHz + (cf and cf / 1000 or 0)
    c.gpuMHz = c.gpuMHz + (gf and gf / 1e6 or 0)
    c.hasCpuMHz, c.hasGpuMHz = c.hasCpuMHz or cf ~= nil, c.hasGpuMHz or gf ~= nil
    local _, amps, watts = Perf:readPower()
    if watts then
        c.nPower = c.nPower + 1
        c.watts, c.amps = c.watts + watts, c.amps + (amps or 0)
    end
end

-- Once a frame from love.update
function PerfBench:update(dt)
    if not self.active then
        -- the result card goes at the next press
        if self.result and self:anyPress() then self.result = nil end
        return
    end
    Perf.timing = true
    -- (the press that started it from the menu isn't a stop)
    self._age = (self._age or 0) + dt
    if self._age > 0.6 and self:anyPress() then return self:stop(true) end
    local p = self.PHASES[self.phase]
    self.t = self.t + dt
    if not self._measuring then
        if self.t >= self.WARMUP then
            self._measuring = true
            self.cur.cpu0 = Perf:cpuSeconds()
            self.cur.wall0 = love.timer.getTime()
        end
        return
    end
    self._sampleT = self._sampleT + dt
    if self._sampleT >= self.SAMPLE_EVERY then
        self._sampleT = 0
        self:sample()
    end
    if self.t >= self.WARMUP + p.secs then
        self:endPhase()
        self:nextPhase()
    end
end

function PerfBench:anyPress()
    local Input = require("src.input")
    for _, b in ipairs(Input.BUTTON_LIST) do
        if Input.pressed[b] then return true end
    end
    return false
end

local function percentile(list, n, q)
    if n == 0 then return 0 end
    local copy = {}
    for i = 1, n do copy[i] = list[i] end
    table.sort(copy)
    return copy[math.max(1, math.min(n, math.ceil(n * q)))]
end

function PerfBench:endPhase()
    local c = self.cur
    local wall = love.timer.getTime() - (c.wall0 or love.timer.getTime())
    local n = math.max(1, c.frames)
    local cpu1 = Perf:cpuSeconds()
    local r = {
        name = c.name, cache = c.cache, vsync = c.vsync,
        fps = wall > 0 and c.frames / wall or 0,
        frameMs = 0, p95 = percentile(c.dts, c.frames, 0.95),
        upd = c.upd / n, draw = c.draw / n, wait = c.wait / n, calls = c.calls / n,
        cpu = (cpu1 and c.cpu0 and wall > 0) and (cpu1 - c.cpu0) / wall or nil,
        cpuMHz = (c.hasCpuMHz and c.nSample > 0) and c.cpuMHz / c.nSample or nil,
        gpuMHz = (c.hasGpuMHz and c.nSample > 0) and c.gpuMHz / c.nSample or nil,
        watts = c.nPower > 0 and c.watts / c.nPower or nil,
        amps = c.nPower > 0 and c.amps / c.nPower or nil,
    }
    local sum = 0
    for i = 1, c.frames do sum = sum + c.dts[i] end
    r.frameMs = sum / n
    self.runs[#self.runs + 1] = r
end

-- Put everything back. cancelled: a button stopped it
function PerfBench:stop(cancelled)
    local s = self._saved or {}
    chrome():setMockOpt("CACHE", s.cache or "ON")
    setVSync((s.vsync or 1) ~= 0)
    local Looper = require("src.looper")
    if s.playing == false and Looper.playing then Looper:setPlaying(false) end
    self.active, self.uncapped, self._measuring = false, false, false
    Perf.onFrame = nil
    if cancelled then
        self.result = { cancelled = true, runs = self.runs or {} }
        print("[Pockimusi] perf bench: stopped by a button press")
    end
end

function PerfBench:finish()
    self:stop(false)
    local res = { runs = self.runs, msaa = windowMSAA(), when = os.date and os.date("%Y-%m-%d %H:%M") or "" }
    -- did vsync really go off in the uncapped parts?
    local r1 = self.runs[1]
    res.vsyncStuck = r1 and r1.fps < 63 and r1.fps > 55
    self.result = res
    local line = self:formatLine(res)
    print("[Pockimusi] perf bench: " .. line)
    local fs = love and love.filesystem
    if fs and fs.append then
        if fs.getInfo and fs.getInfo(self.FILE) then
            pcall(fs.append, self.FILE, line .. "\n")
        elseif fs.write then
            pcall(fs.write, self.FILE, line .. "\n")
        end
    end
end

-- ---------------------------------------------------------------------------
-- perfbench.txt: one line a run, "key=value" fields
-- ---------------------------------------------------------------------------
local KEYS = { "fps", "frameMs", "p95", "upd", "draw", "wait", "calls", "cpu", "cpuMHz", "gpuMHz", "watts", "amps" }
local SHORT = { "fps", "ms", "p95", "upd", "draw", "wait", "calls", "cpu", "cpumhz", "gpumhz", "w", "a" }

function PerfBench:formatLine(res)
    local parts = { res.when or "", "msaa=" .. tostring(res.msaa or "?") }
    if res.vsyncStuck then parts[#parts + 1] = "vsync_stuck=1" end
    for i, r in ipairs(res.runs) do
        local tag = string.format("p%d_%s_%s", i, r.vsync and "60" or "unc", r.cache:lower())
        for k, key in ipairs(KEYS) do
            local v = r[key]
            if v then
                parts[#parts + 1] = string.format("%s_%s=%s", tag, SHORT[k],
                    (key == "cpu") and string.format("%.3f", v) or (key == "watts" or key == "amps")
                        and string.format("%.3f", v) or string.format("%.2f", v))
            end
        end
    end
    return table.concat(parts, " ")
end

-- The last run in perfbench.txt, as { msaa, runs = { [i] = { key = value } } }
function PerfBench:readLast()
    local fs = love and love.filesystem
    if not (fs and fs.getInfo and fs.read and fs.getInfo(self.FILE)) then return nil end
    local ok, text = pcall(fs.read, self.FILE)
    if not ok or type(text) ~= "string" then return nil end
    local last
    for line in text:gmatch("[^\n]+") do last = line end
    if not last then return nil end
    local out = { msaa = tonumber(last:match("msaa=(%d+)")), when = last:match("^(%S+ %S+)"), runs = {} }
    for p, k, v in last:gmatch("p(%d)_%w+_%w+_(%w+)=([%d%.%-]+)") do
        local i = tonumber(p)
        out.runs[i] = out.runs[i] or {}
        out.runs[i][k] = tonumber(v)
    end
    return out
end

return PerfBench
