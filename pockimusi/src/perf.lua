-- ============================================================================
-- src/perf.lua — The STATS overlay's numbers (menu: STATS, a test setting)
--
--   FPS      love.timer's frames per second, and the average frame time
--   CPU      the whole app's CPU time over wall time, as a share of one core.
--            It counts every thread, so the audio engine's thread is in it
--            (getrusage on Linux / Android / macOS, GetProcessTimes on Windows;
--            not available in the browser)
--   BATTERY  love.system.getPowerInfo(); on Linux handhelds whose SDL doesn't
--            report it, the kernel's /sys/class/power_supply files instead
--
-- Sampled every half second (battery every 5 s), so leaving it on costs
-- next to nothing. Nothing here runs while the overlay is off.
--
-- STATS FULL (and PERF BENCH, src/perfbench.lua) also measure, once a second
-- unless said otherwise:
--   FRAME    each frame's update, draw and wait (the rest: the GPU finishing
--            and the screen's vsync), worst frame, and a graph of the last
--            two seconds of frames (main.lua marks the parts)
--   GPU      draw calls, batched draws, canvas switches and texture memory
--            (love.graphics.getStats, each frame)
--   CACHE    how many panels were pasted from their kept pictures
--            (src/ui/panelcache.lua), and each panel's state
--   CLOCKS   the CPU's and GPU's clock now (they drop when there's less to
--            do, which is where the battery is saved) and the temperature
--   POWER    the battery's voltage, current and so watts, from the kernel
--            (Linux handhelds); how fast it has drained this session and
--            the time left at that rate
--   LUA      memory and how fast it grows (the garbage collector's work)
-- ============================================================================

local Perf = {
    CPU_EVERY = 0.5,          -- seconds between CPU samples
    BATTERY_EVERY = 5.0,      -- seconds between battery reads

    fps = 0,
    frameMs = 0,
    cpu = nil,                -- 0..1+ of one core, nil when unknown
    battery = nil,            -- 0..100, nil when unknown or no battery
    charging = false,

    _cpuTimer = 0,
    _batTimer = nil,          -- nil: read on the first update
    _lastCpu = nil,           -- process CPU seconds at the last sample
    _lastWall = nil,
    _frames = 0,
    _frameSum = 0,
    _cpuReader = nil,         -- false once we know there is none
    _sysBattery = nil,        -- a /sys/class/power_supply folder, false if none
    SYS = "/sys/class/power_supply/",

    -- STATS FULL / PERF BENCH ------------------------------------------------
    timing = false,           -- main.lua marks frame parts while this is on
    DETAIL_EVERY = 1.0,       -- seconds between clock / power / memory reads
    HISTORY = 120,            -- frames kept for the graph
    detail = {},              -- the latest detailed numbers (see detailUpdate)
    hist = {},                -- ring of the last HISTORY frames: dt, cpu ms
    histCpu = {},
    histN = 0,
    _t = {},                  -- this frame's marks
    _acc = nil,               -- sums since the last detail sample
    _statsBuf = {},
}

-- ---------------------------------------------------------------------------
-- Process CPU time in seconds (all threads), or nil
-- ---------------------------------------------------------------------------
local function makeCpuReader()
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi then return false end
    local os_ = ffi.os

    if os_ == "Windows" then
        local ok = pcall(ffi.cdef, [[
            typedef struct { uint32_t lo; uint32_t hi; } PkFileTime;
            void *GetCurrentProcess(void);
            int GetProcessTimes(void *h, PkFileTime *c, PkFileTime *e, PkFileTime *k, PkFileTime *u);
        ]])
        if not ok and not pcall(ffi.typeof, "PkFileTime") then return false end
        local c, e, k, u = ffi.new("PkFileTime"), ffi.new("PkFileTime"), ffi.new("PkFileTime"), ffi.new("PkFileTime")
        local proc = ffi.C.GetCurrentProcess()
        return function()
            if ffi.C.GetProcessTimes(proc, c, e, k, u) == 0 then return nil end
            local t = (k.hi + u.hi) * 4294967296.0 + k.lo + u.lo
            return t * 1e-7                       -- 100 ns units
        end
    end

    if os_ == "Linux" or os_ == "OSX" or os_ == "BSD" then
        -- struct rusage starts with two struct timevals (user, system time);
        -- macOS keeps tv_usec in 32 bits followed by padding
        local usec = (os_ == "OSX") and "int32_t tv_usec; int32_t pad;" or "long tv_usec;"
        local ok = pcall(ffi.cdef, [[
            typedef struct { long tv_sec; ]] .. usec .. [[ } PkTimeval;
            typedef struct { PkTimeval utime; PkTimeval stime; long rest[16]; } PkRusage;
            int getrusage(int who, PkRusage *usage);
        ]])
        if not ok and not pcall(ffi.typeof, "PkRusage") then return false end
        local ru = ffi.new("PkRusage")
        return function()
            if ffi.C.getrusage(0, ru) ~= 0 then return nil end   -- RUSAGE_SELF
            return tonumber(ru.utime.tv_sec) + tonumber(ru.utime.tv_usec) * 1e-6
                 + tonumber(ru.stime.tv_sec) + tonumber(ru.stime.tv_usec) * 1e-6
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Battery from the Linux kernel when SDL doesn't know it
-- ---------------------------------------------------------------------------
local KNOWN_SUPPLIES = { "axp2202-battery", "axp20x-battery", "battery", "BAT0", "BAT1" }

local function readFile(path)
    local f = io and io.open and io.open(path, "r")
    if not f then return nil end
    local text = f:read("*l")
    f:close()
    return text
end

local function findSysBattery(SYS)
    if not (io and io.open) then return false end
    -- Probe well-known Linux/handheld battery supplies first (no shell spawn)
    for i = 1, #KNOWN_SUPPLIES do
        local dir = SYS .. KNOWN_SUPPLIES[i] .. "/"
        if readFile(dir .. "type") == "Battery" and tonumber(readFile(dir .. "capacity")) then
            return dir
        end
    end
    if io.popen then
        local ok, p = pcall(io.popen, "ls " .. SYS .. " 2>/dev/null")
        if ok and p then
            local found = false
            for name in p:lines() do
                local dir = SYS .. name .. "/"
                if readFile(dir .. "type") == "Battery" and tonumber(readFile(dir .. "capacity")) then
                    found = dir
                    break
                end
            end
            p:close()
            if found then return found end
        end
    end
    return false
end

function Perf:readBattery()
    local getPower = love and love.system and love.system.getPowerInfo
    if getPower then
        local ok, state, percent = pcall(getPower)
        if ok and percent then
            self.battery = percent
            self.charging = (state == "charging" or state == "charged")
            return
        end
        if ok and state == "nobattery" then self.battery = nil return end
    end
    if self._sysBattery == nil then self._sysBattery = findSysBattery(self.SYS) end
    if self._sysBattery then
        local pct = tonumber(readFile(self._sysBattery .. "capacity"))
        local status = readFile(self._sysBattery .. "status") or ""
        self.battery = pct
        self.charging = (status == "Charging" or status == "Full")
    else
        self.battery = nil
    end
end

-- ---------------------------------------------------------------------------
-- Once a frame while the overlay is on
-- ---------------------------------------------------------------------------
function Perf:update(dt)
    dt = dt or 0
    self._frames = self._frames + 1
    self._frameSum = self._frameSum + dt

    self._cpuTimer = self._cpuTimer + dt
    if self._cpuTimer >= self.CPU_EVERY then
        local timer = love and love.timer
        self.fps = (timer and timer.getFPS and timer.getFPS()) or 0
        self.frameMs = (self._frames > 0) and (self._frameSum / self._frames * 1000) or 0
        self._frames, self._frameSum = 0, 0

        if self._cpuReader == nil then self._cpuReader = makeCpuReader() end
        local wall = timer and timer.getTime and timer.getTime()
        local cpuNow = self._cpuReader and self._cpuReader() or nil
        if cpuNow and wall and self._lastCpu and wall > self._lastWall then
            self.cpu = (cpuNow - self._lastCpu) / (wall - self._lastWall)
        end
        self._lastCpu, self._lastWall = cpuNow, wall
        self._cpuTimer = 0
    end

    self._batTimer = (self._batTimer or self.BATTERY_EVERY) + dt
    if self._batTimer >= self.BATTERY_EVERY then
        self:readBattery()
        self._batTimer = 0
    end
end

-- The whole app's CPU seconds so far (every thread), or nil where unknown
function Perf:cpuSeconds()
    if self._cpuReader == nil then self._cpuReader = makeCpuReader() end
    return self._cpuReader and self._cpuReader() or nil
end

-- The overlay's two lines, e.g. { "60 FPS 16.7MS", "CPU 28%  BAT 84%+" }
function Perf:lines()
    local out = { string.format("%d FPS %.1fMS", self.fps or 0, self.frameMs or 0) }
    local second = self.cpu and string.format("CPU %d%%", math.floor(self.cpu * 100 + 0.5)) or "CPU --"
    if self.battery then
        second = second .. string.format("  BAT %d%%%s", math.floor(self.battery + 0.5), self.charging and "+" or "")
    end
    out[2] = second
    return out
end

-- ---------------------------------------------------------------------------
-- Frame parts (main.lua): beginFrame before update, then markUpdate,
-- markDraw (after love.draw, before present) and endFrame (after present)
-- ---------------------------------------------------------------------------
local function now()
    local t = love and love.timer
    return (t and t.getTime and t.getTime()) or os.clock()
end

local function freshAcc()
    return { frames = 0, dt = 0, upd = 0, draw = 0, wait = 0, worst = 0,
             updMax = 0, drawMax = 0, calls = 0, batched = 0, switches = 0, tex = 0 }
end

function Perf:beginFrame(dt)
    if not self.timing then return end
    local t = self._t
    t.dt = dt or 0
    t.t0 = now()
end

function Perf:markUpdate() if self.timing then self._t.t1 = now() end end

function Perf:markDraw()
    if not self.timing then return end
    local t = self._t
    t.t2 = now()
    local g = love and love.graphics
    if g and g.getStats then
        local st = g.getStats(self._statsBuf)
        t.calls, t.batched = st.drawcalls or 0, st.drawcallsbatched or 0
        t.switches, t.tex = st.canvasswitches or 0, st.texturememory or 0
    end
end

-- After present: the frame is in the sums and the graph
function Perf:endFrame()
    if not (self.timing and self._t.t2 and self._t.t1 and self._t.t0) then return end
    local t = self._t
    local t3 = now()
    local upd, draw, wait = (t.t1 - t.t0) * 1000, (t.t2 - t.t1) * 1000, (t3 - t.t2) * 1000
    local a = self._acc
    if not a then a = freshAcc(); self._acc = a end
    a.frames = a.frames + 1
    a.dt = a.dt + t.dt
    a.upd, a.draw, a.wait = a.upd + upd, a.draw + draw, a.wait + wait
    if t.dt * 1000 > a.worst then a.worst = t.dt * 1000 end
    if upd > a.updMax then a.updMax = upd end
    if draw > a.drawMax then a.drawMax = draw end
    a.calls, a.batched = a.calls + (t.calls or 0), a.batched + (t.batched or 0)
    a.switches, a.tex = a.switches + (t.switches or 0), t.tex or a.tex
    local n = self.histN % self.HISTORY + 1
    self.histN = self.histN + 1
    self.hist[n], self.histCpu[n] = t.dt * 1000, upd + draw
    -- the bench listens to every frame
    if self.onFrame then self.onFrame(t.dt, upd, draw, wait, t.calls or 0) end
    t.t0, t.t1, t.t2 = nil, nil, nil
end

-- ---------------------------------------------------------------------------
-- Clocks, temperature and power (Linux sysfs; nil where there are none)
-- ---------------------------------------------------------------------------
local function readNum(path)
    local v = readFile(path)
    return v and tonumber(v)
end

local function firstExisting(paths)
    for _, p in ipairs(paths) do
        if readFile(p) then return p end
    end
    return false
end

local function listDir(dir)
    local out = {}
    if not (io and io.popen) then return out end
    local ok, p = pcall(io.popen, "ls " .. dir .. " 2>/dev/null")
    if ok and p then
        for name in p:lines() do out[#out + 1] = name end
        p:close()
    end
    return out
end

-- Where each number lives, found once
function Perf:findSensors()
    if self._sensors then return self._sensors end
    local s = {}
    s.cpuFreq = firstExisting({
        "/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq",
        "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq",
    })
    s.cpuGov = firstExisting({
        "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor",
        "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor",
    })
    s.gpuFreq = false
    for _, name in ipairs(listDir("/sys/class/devfreq/")) do
        local path = "/sys/class/devfreq/" .. name .. "/cur_freq"
        if name:lower():find("gpu") and readFile(path) then s.gpuFreq = path break end
    end
    s.temp = false
    local zones = listDir("/sys/class/thermal/")
    for _, name in ipairs(zones) do
        if name:match("^thermal_zone") then
            local kind = (readFile("/sys/class/thermal/" .. name .. "/type") or ""):lower()
            if kind:find("cpu") or kind:find("soc") then
                s.temp = "/sys/class/thermal/" .. name .. "/temp"
                break
            end
        end
    end
    if not s.temp then s.temp = firstExisting({ "/sys/class/thermal/thermal_zone0/temp" }) end
    if self._sysBattery == nil then self._sysBattery = findSysBattery(self.SYS) end
    s.bat = self._sysBattery
    self._sensors = s
    return s
end

-- The battery's voltage (V), current (A, positive while discharging),
-- power (W) and charge left (Ah), each nil where the kernel doesn't say
function Perf:readPower()
    local s = self:findSensors()
    local dir = s.bat
    if not dir then return nil end
    local uv = readNum(dir .. "voltage_now")
    local ua = readNum(dir .. "current_now")
    local uw = readNum(dir .. "power_now")
    local status = readFile(dir .. "status") or ""
    local v = uv and uv / 1e6
    -- some gauges (the AXP717's mainline driver) only report current while
    -- charging and read 0 otherwise: that's "unknown", not 0 mA
    if ua == 0 and status ~= "Charging" then ua = nil end
    if uw == 0 and status ~= "Charging" then uw = nil end
    local a = ua and math.abs(ua) / 1e6
    local w = uw and math.abs(uw) / 1e6 or ((v and a) and v * a or nil)
    local charge = readNum(dir .. "charge_now")
    local full = readNum(dir .. "charge_full") or readNum(dir .. "charge_full_design")
    local cap = readNum(dir .. "capacity")
    if not charge and full and cap then charge = full * cap / 100 end
    return v, a, w, charge and charge / 1e6, status
end

-- Once a second while detailed: clocks, power, memory, and the frame sums
function Perf:detailUpdate(dt)
    self._detTimer = (self._detTimer or self.DETAIL_EVERY) + (dt or 0)
    if self._detTimer < self.DETAIL_EVERY then return end
    local wall = self._detTimer
    self._detTimer = 0
    local d = self.detail
    local s = self:findSensors()
    local a = self._acc or freshAcc()
    self._acc = freshAcc()
    local n = math.max(1, a.frames)
    d.fps = a.frames / wall
    d.frameMs = a.dt / n * 1000
    d.worstMs = a.worst
    d.updMs, d.drawMs, d.waitMs = a.upd / n, a.draw / n, a.wait / n
    d.updMax, d.drawMax = a.updMax, a.drawMax
    d.calls, d.batched, d.switches = a.calls / n, a.batched / n, a.switches / n
    d.texMB = a.tex / (1024 * 1024)

    local PanelCache = package.loaded["src.ui.panelcache"]
    if PanelCache then
        local st = PanelCache:takeStats()
        local total = st.hits + st.builds + st.direct
        d.cacheOff = PanelCache.off
        d.cacheHit = total > 0 and st.hits / total or nil
        d.cacheBuilds = st.builds / wall
        d.panels = st.panels
    end

    d.cpuMHz = s.cpuFreq and (readNum(s.cpuFreq) or 0) / 1000 or nil
    d.governor = s.cpuGov and readFile(s.cpuGov) or nil
    local gf = s.gpuFreq and readNum(s.gpuFreq)
    d.gpuMHz = gf and gf / 1e6 or nil
    local tc = s.temp and readNum(s.temp)
    d.tempC = tc and (tc > 1000 and tc / 1000 or tc) or nil

    local mem = collectgarbage("count") / 1024
    d.luaMBs = d.luaMB and (mem - d.luaMB) / wall or 0
    d.luaMB = mem

    -- power: smoothed over ~10 s (the kernel's current jumps around)
    local v, amps, w, ah, status = self:readPower()
    d.volts, d.charging = v, (status == "Charging" or status == "Full")
    if amps then d.amps = d.amps and (d.amps * 0.8 + amps * 0.2) or amps end
    if w then d.watts = d.watts and (d.watts * 0.8 + w * 0.2) or w end
    d.chargeAh = ah
    -- time left at this current
    d.hoursLeft = (not d.charging and ah and d.amps and d.amps > 0.01) and ah / d.amps or nil
    -- how fast this session has drained (from the % the kernel reports)
    self:readBattery()
    local t = now()
    if self.battery and not self.charging then
        if not self._drain0 or self._drainCharging then
            self._drain0 = { t = t, pct = self.battery }
        end
        local el = t - self._drain0.t
        local drop = self._drain0.pct - self.battery
        d.drainPerHour = (el >= 120 and drop >= 1) and drop / (el / 3600) or nil
        d.drainMinutes = el / 60
    else
        self._drain0 = nil
        d.drainPerHour = nil
    end
    self._drainCharging = self.charging

    local backend = package.loaded["src.synth"] and package.loaded["src.synth"].backend
    d.voices = backend and backend._lastActiveVoices
    local xr = backend and backend._lastXruns
    if xr then
        d.xrunsNew = self._xr0 and (xr - self._xr0) or 0
        self._xr0 = xr
    end

    local win = love and love.window
    if win and win.getMode and not d.msaa then
        local _, _, flags = win.getMode()
        d.msaa = type(flags) == "table" and flags.msaa or nil
    end
    if win and win.getVSync then d.vsync = win.getVSync() end
    return d
end

local function hm(hours)
    local m = math.floor(hours * 60 + 0.5)
    return string.format("%dH%02dM", math.floor(m / 60), m % 60)
end

-- STATS FULL's lines
function Perf:detailLines()
    local d = self.detail
    local out = {}
    out[#out + 1] = string.format("%d FPS  %.1fMS  WORST %.0fMS", math.floor((d.fps or self.fps or 0) + 0.5),
        d.frameMs or self.frameMs or 0, d.worstMs or 0)
    out[#out + 1] = string.format("UPD %.1f  DRAW %.1f (MAX %.0f)  WAIT %.1f", d.updMs or 0, d.drawMs or 0,
        d.drawMax or 0, d.waitMs or 0)
    out[#out + 1] = string.format("CALLS %d  BATCH %d  CANVAS %.1f  TEX %.1fMB", math.floor((d.calls or 0) + 0.5),
        math.floor((d.batched or 0) + 0.5), d.switches or 0, d.texMB or 0)
    if d.cacheOff then
        out[#out + 1] = "CACHE OFF"
    elseif d.panels then
        local parts = {}
        for _, p in ipairs(d.panels) do parts[#parts + 1] = p.name:upper():sub(1, 5) .. " " .. p.last end
        out[#out + 1] = string.format("CACHE %s  %s", d.cacheHit and (math.floor(d.cacheHit * 100 + 0.5) .. "%") or "--",
            table.concat(parts, " "))
    end
    local clocks = self.cpu and string.format("CPU %d%%", math.floor(self.cpu * 100 + 0.5)) or "CPU --"
    if d.cpuMHz then clocks = clocks .. string.format(" %dMHZ", math.floor(d.cpuMHz + 0.5)) end
    if d.gpuMHz then clocks = clocks .. string.format("  GPU %dMHZ", math.floor(d.gpuMHz + 0.5)) end
    if d.tempC then clocks = clocks .. string.format("  %dC", math.floor(d.tempC + 0.5)) end
    out[#out + 1] = clocks
    out[#out + 1] = string.format("LUA %.1fMB %+.2fMB/S  MSAA %s  VSYNC %s", d.luaMB or 0, d.luaMBs or 0,
        d.msaa and (d.msaa .. "X") or "?", d.vsync == nil and "?" or tostring(d.vsync))
    if self.battery or d.volts then
        local bat = string.format("BAT %s%%%s", self.battery and math.floor(self.battery + 0.5) or "--",
            self.charging and "+" or "")
        if d.volts then bat = bat .. string.format("  %.2fV", d.volts) end
        if d.amps then bat = bat .. string.format("  %dMA", math.floor(d.amps * 1000 + 0.5)) end
        if d.watts then bat = bat .. string.format("  %.2fW", d.watts) end
        out[#out + 1] = bat
        local left
        if d.drainPerHour then
            left = string.format("DRAIN %.1f%%/H", d.drainPerHour)
            if self.battery then left = left .. "  ~" .. hm(self.battery / d.drainPerHour) .. " LEFT" end
        elseif d.hoursLeft then
            left = "~" .. hm(d.hoursLeft) .. " LEFT AT THIS DRAW"
        elseif not self.charging then
            left = string.format("DRAIN: MEASURING (%dM)", math.floor(d.drainMinutes or 0))
        end
        if left then out[#out + 1] = left end
    end
    if d.voices then
        out[#out + 1] = string.format("AUDIO %d VOICES  XRUNS %+d", d.voices, d.xrunsNew or 0)
    end
    return out
end

-- Start over (the overlay was just switched on)
function Perf:reset()
    self._cpuTimer, self._batTimer = self.CPU_EVERY, nil
    self._lastCpu, self._lastWall = nil, nil
    self._frames, self._frameSum = 0, 0
    self.cpu = nil
end

return Perf
