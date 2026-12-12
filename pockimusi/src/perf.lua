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
-- next to nothing. Only the battery is read while the overlay is off, for
-- the floor's battery (pollBattery).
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
    _capTimer = nil,          -- the same for pollBattery
    _lastCpu = nil,           -- process CPU seconds at the last sample
    _lastWall = nil,
    _frames = 0,
    _frameSum = 0,
    _cpuReader = nil,         -- false once we know there is none
    _sysBattery = nil,        -- a /sys/class/power_supply folder, false if none
    SYS = "/sys/class/power_supply/",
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

-- The floor's battery (src/ui/chrome/battery.lua): only the battery, every
-- BATTERY_EVERY seconds, whether or not the STATS overlay is on
function Perf:pollBattery(dt)
    self._capTimer = (self._capTimer or self.BATTERY_EVERY) + (dt or 0)
    if self._capTimer >= self.BATTERY_EVERY then
        self:readBattery()
        self._capTimer = 0
    end
end

-- Start over (the overlay was just switched on)
function Perf:reset()
    self._cpuTimer, self._batTimer = self.CPU_EVERY, nil
    self._lastCpu, self._lastWall = nil, nil
    self._frames, self._frameSum = 0, 0
    self.cpu = nil
end

return Perf
