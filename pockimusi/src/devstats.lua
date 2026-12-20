-- ============================================================================
-- src/devstats.lua — What the handheld itself says: battery, clocks, heat
--
-- Read from the Linux kernel's files, only while the perf log is on
-- (src/perflog.lua), a few times a second at most:
--
--   battery   /sys/class/power_supply/battery (the AXP717 power chip):
--             capacity (%), voltage_now (uV), current_now (uA), status.
--             On the AXP717 the kernel's current_now is the charge current
--             only, so battery use comes from how fast the fuel gauge's %
--             and the voltage fall.
--   cpu       cpufreq policy0 (all four cores share it): the clock now and
--             time_in_state, so the average clock over any stretch is exact
--   gpu       the GPU's devfreq clock now
--   heat      the hottest thermal zone, in degrees C
--   system    /proc/stat: how busy all cores were (every process, kernel too)
--
-- Every read returns nil where a file is missing (a desktop, the browser),
-- so the callers just leave that number out.
-- ============================================================================

local DevStats = {
    ROOT = "",   -- tests point this at a folder of fake /sys and /proc files
    BATTERIES = { "battery", "axp20x-battery", "axp2202-battery", "BAT0", "BAT1" },
    CPU = "/sys/devices/system/cpu/cpufreq/policy0/",
    GPUS = { "/sys/class/devfreq/1800000.gpu/" },
    THERMAL = "/sys/class/thermal/thermal_zone",
    _bat = nil,        -- battery folder, false when there is none
    _zones = nil,      -- thermal zone temp files
}

local function readLine(path)
    local f = io and io.open and io.open(path, "r")
    if not f then return nil end
    local s = f:read("*l")
    f:close()
    return s
end

local function readNum(path)
    local s = readLine(path)
    return s and tonumber(s:match("^%s*(-?%d+)")) or nil
end

function DevStats:reset()
    self._bat, self._zones, self._gpu = nil, nil, nil
end

local function batteryDir(self)
    if self._bat ~= nil then return self._bat end
    self._bat = false
    for _, name in ipairs(self.BATTERIES) do
        local dir = self.ROOT .. "/sys/class/power_supply/" .. name .. "/"
        if readNum(dir .. "capacity") then self._bat = dir break end
    end
    return self._bat
end

-- { pct, mv, ma, status = "D" | "C" | "F" | "?" } or nil.
-- ma > 0 means current flowing in (charging) where the kernel reports it.
function DevStats:battery()
    local dir = batteryDir(self)
    if not dir then return nil end
    local pct = readNum(dir .. "capacity")
    if not pct then return nil end
    local uv = readNum(dir .. "voltage_now")
    local ua = readNum(dir .. "current_now")
    local st = readLine(dir .. "status") or ""
    local s = (st == "Discharging" or st == "Not charging") and "D"
        or (st == "Charging") and "C" or (st == "Full") and "F" or "?"
    return {
        pct = pct,
        mv = uv and math.floor(uv / 1000 + 0.5) or nil,
        ma = ua and math.floor(ua / 1000 + 0.5) or nil,
        status = s,
    }
end

-- Battery voltage (V), current (A, magnitude), power (W), charge left (Ah)
-- and raw status string. Optional dir overrides batteryDir (used by Perf tests).
function DevStats:power(dir)
    dir = dir or batteryDir(self)
    if not dir then return nil end
    local uv = readNum(dir .. "voltage_now")
    local ua = readNum(dir .. "current_now")
    local uw = readNum(dir .. "power_now")
    local status = readLine(dir .. "status") or ""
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

-- CPU clock now, MHz
function DevStats:cpuMHz()
    local khz = readNum(self.ROOT .. self.CPU .. "scaling_cur_freq")
        or readNum(self.ROOT .. "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq")
    return khz and math.floor(khz / 1000 + 0.5) or nil
end

-- CPU frequency governor name, or nil
function DevStats:cpuGovernor()
    return readLine(self.ROOT .. self.CPU .. "scaling_governor")
        or readLine(self.ROOT .. "/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
end

-- cpufreq time_in_state: { [kHz] = seconds } and the total seconds, or nil
function DevStats:cpuTimeInState()
    local f = io and io.open and io.open(self.ROOT .. self.CPU .. "stats/time_in_state", "r")
    if not f then return nil end
    local t, total = {}, 0
    for line in f:lines() do
        local khz, ticks = line:match("^(%d+)%s+(%d+)")
        if khz then
            local s = tonumber(ticks) / 100        -- USER_HZ ticks (10 ms)
            t[tonumber(khz)] = s
            total = total + s
        end
    end
    f:close()
    if total <= 0 then return nil end
    return t, total
end

-- Average clock (MHz) between two time_in_state readings, or nil
function DevStats.avgMHz(a, b)
    if not (a and b) then return nil end
    local sum, secs = 0, 0
    for khz, s in pairs(b) do
        local d = s - (a[khz] or 0)
        if d > 0 then sum, secs = sum + khz * d, secs + d end
    end
    if secs <= 0 then return nil end
    return math.floor(sum / secs / 1000 + 0.5)
end

function DevStats:gpuMHz()
    if self._gpu == nil then
        self._gpu = false
        for _, d in ipairs(self.GPUS) do
            if readNum(self.ROOT .. d .. "cur_freq") then self._gpu = self.ROOT .. d break end
        end
    end
    if not self._gpu then return nil end
    local hz = readNum(self._gpu .. "cur_freq")
    return hz and math.floor(hz / 1e6 + 0.5) or nil
end

-- Hottest thermal zone, degrees C (one decimal)
function DevStats:tempC()
    if self._zones == nil then
        self._zones = {}
        for i = 0, 7 do
            local p = self.ROOT .. self.THERMAL .. i .. "/temp"
            if readNum(p) then self._zones[#self._zones + 1] = p end
        end
    end
    local hot
    for i = 1, #self._zones do
        local m = readNum(self._zones[i])
        if m and (not hot or m > hot) then hot = m end
    end
    return hot and math.floor(hot / 100 + 0.5) / 10 or nil
end

-- /proc/stat's first line: busy and total jiffies over all cores, or nil
function DevStats:cpuTicks()
    local s = readLine(self.ROOT .. "/proc/stat")
    if not s or s:sub(1, 4) ~= "cpu " then return nil end
    local total, idle, i = 0, 0, 0
    for n in s:gmatch("%d+") do
        i = i + 1
        local v = tonumber(n)
        if i <= 8 then                      -- user nice system idle iowait irq softirq steal
            total = total + v
            if i == 4 or i == 5 then idle = idle + v end
        end
    end
    if total <= 0 then return nil end
    return total - idle, total
end

return DevStats
