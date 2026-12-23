-- The handheld's smoothness line in the log (src/perflog.lua)
local H = require("helpers")
if not love then H.installLove() end

-- A pretend handheld: /sys and /proc files in a temp folder
local function fakeDevice()
    local root = os.tmpname()
    os.remove(root)
    os.execute("mkdir -p " .. root .. "/sys/class/power_supply/battery " .. root ..
        "/sys/devices/system/cpu/cpufreq/policy0/stats " .. root .. "/sys/class/devfreq/1800000.gpu " ..
        root .. "/sys/class/thermal/thermal_zone0 " .. root .. "/proc")
    local dev = { root = root }
    function dev.put(path, text)
        local f = assert(io.open(root .. path, "w"))
        f:write(text, "\n")
        f:close()
    end
    function dev.battery(pct, mv, status, ma)
        dev.put("/sys/class/power_supply/battery/capacity", tostring(pct))
        dev.put("/sys/class/power_supply/battery/voltage_now", tostring(mv * 1000))
        dev.put("/sys/class/power_supply/battery/current_now", tostring((ma or 0) * 1000))
        dev.put("/sys/class/power_supply/battery/status", status or "Discharging")
    end
    function dev.clocks(t480, t1008)
        dev.put("/sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state",
            string.format("480000 %d\n1008000 %d", t480, t1008))
        dev.put("/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq", "480000")
        dev.put("/sys/class/devfreq/1800000.gpu/cur_freq", "420000000")
        dev.put("/sys/class/thermal/thermal_zone0/temp", "47120")
    end
    function dev.stat(busy, idle)
        dev.put("/proc/stat", string.format("cpu  %d 0 0 %d 0 0 0 0 0 0", busy, idle))
    end
    function dev.read(path)
        local f = io.open(root .. path, "r")
        if not f then return nil end
        local t = f:read("*a")
        f:close()
        return t
    end
    function dev.cleanup() os.execute("rm -rf " .. root) end
    return dev
end

-- A fresh PerfLog wired to the pretend device, with a clock the test moves
local function fresh(dev, env)
    package.loaded["src.perflog"] = nil
    package.loaded["src.devstats"] = nil
    local D = require("src.devstats")
    D.ROOT = dev.root
    local P = require("src.perflog")
    local realGetenv, realGetTime = os.getenv, love.timer.getTime
    local clock = { t = 0 }
    love.timer.getTime = function() return clock.t end
    os.getenv = function(k) if env[k] ~= nil then return env[k] end return realGetenv(k) end
    local function restore()
        os.getenv, love.timer.getTime = realGetenv, realGetTime
        package.loaded["src.perflog"], package.loaded["src.devstats"] = nil, nil
    end
    return P, D, clock, restore
end

return {
    { "perflog: one line per period with fps, slow frames, update/draw and xruns", function()
        package.loaded["src.perflog"] = nil
        local P = require("src.perflog")
        P.on = true
        P:reset()
        local t = 0
        local realGetTime = love.timer.getTime
        love.timer.getTime = function() return t end
        local synth = { backend = { _lastActiveVoices = 3, _lastXruns = 10 } }
        local line
        local ok, err = pcall(function()
            P._t0 = 0
            for i = 1, 300 do
                P:beginUpdate(); t = t + 0.002; P:endUpdate()
                P:beginDraw(); t = t + 0.005; P:endDraw()
                local dt = (i == 150) and 0.040 or 0.0167
                t = t + dt - 0.007
                if i == 200 then synth.backend._lastXruns = 12 end
                line = P:frame(dt, synth) or line
            end
        end)
        love.timer.getTime = realGetTime
        if not ok then error(err, 0) end
        H.truthy(line, "a line after 5 s")
        H.truthy(line:find("^%[Pockimusi%] perf: %d+%.%d fps"), "fps first: " .. tostring(line))
        H.truthy(line:find("worst frame 40 ms", 1, true), "the slow frame is the worst: " .. line)
        H.truthy(line:find("1 slow (>25 ms)", 1, true), "counted as slow")
        H.truthy(line:find("update 2.0/2.0 ms", 1, true), "update time: " .. line)
        H.truthy(line:find("draw 5.0/5.0 ms", 1, true), "draw time")
        H.truthy(line:find("voices 3", 1, true), "voices")
        H.truthy(line:find("xruns +2", 1, true), "xruns in the period")
    end },

    { "perflog: off unless the handheld launcher or POCKIMUSI_PERFLOG asks", function()
        package.loaded["src.perflog"] = nil
        local P = require("src.perflog")
        local realGetenv = os.getenv
        os.getenv = function(k) return nil end
        local on = P:enabled()
        os.getenv = realGetenv
        H.eq(on, false, "off on a desktop")
        H.eq(P:frame(1.0, nil), nil, "and prints nothing")
        package.loaded["src.perflog"] = nil
    end },

    { "devstats: battery, clocks, heat and busy cores from the kernel's files", function()
        local dev = fakeDevice()
        local ok, err = pcall(function()
            package.loaded["src.devstats"] = nil
            local D = require("src.devstats")
            D.ROOT = dev.root
            dev.battery(81, 3912, "Discharging")
            dev.clocks(300, 100)
            dev.stat(100, 300)
            local b = D:battery()
            H.eq(b.pct, 81, "capacity"); H.eq(b.mv, 3912, "voltage in mV"); H.eq(b.status, "D", "on battery")
            H.eq(D:cpuMHz(), 480, "clock now")
            H.eq(D:gpuMHz(), 420, "gpu clock")
            H.eq(D:tempC(), 47.1, "heat")
            local a = D:cpuTimeInState()
            dev.clocks(400, 200)   -- 1 s more at 480, 1 s more at 1008
            H.eq(D.avgMHz(a, (D:cpuTimeInState())), 744, "average clock between two reads")
            local busy, total = D:cpuTicks()
            H.eq(busy, 100, "busy ticks"); H.eq(total, 400, "all ticks")
            D.ROOT = "/nonexistent-pockimusi"
            D:reset()
            H.eq(D:battery(), nil, "no battery on a desktop")
            H.eq(D:cpuMHz(), nil, "no cpufreq")
        end)
        dev.cleanup()
        package.loaded["src.devstats"] = nil
        if not ok then error(err, 0) end
    end },

    { "perflog: live samples each second, moved aside after LIVE_MAX", function()
        local dev = fakeDevice()
        local live = dev.root .. "/perf-live.txt"
        local P, D, clock, restore = fresh(dev, { POCKIMUSI_PERFLOG = "1", POCKIMUSI_PERFLIVE = live })
        local ok, err = pcall(function()
            dev.battery(80, 3950); dev.clocks(0, 0); dev.stat(0, 0)
            P.LIVE_MAX = 3
            H.truthy(P:enabled(), "on")
            local synth = { backend = { _lastActiveVoices = 2, _lastXruns = 5 } }
            for i = 1, 60 * 4 + 5 do    -- just over 4 s at 60 fps
                clock.t = clock.t + 1 / 60
                P:frame(1 / 60, synth)
            end
            local prev = dev.read("/perf-live-prev.txt")
            H.truthy(prev, "a full file moved to -prev")
            local _, nPrev = prev:gsub("\n", "")
            H.eq(nPrev, 3, "LIVE_MAX lines in it")
            local cur = dev.read("/perf-live.txt")
            H.truthy(cur and cur:find("fps=60.0", 1, true), "fps in the live line: " .. tostring(cur))
            H.truthy(cur:find("bat=80 mv=3950", 1, true), "battery in the live line")
            H.truthy(cur:find("xr=0", 1, true), "xruns since the start")
            H.truthy(cur:find("mhz=480", 1, true), "clock")
        end)
        if P._liveFile then P._liveFile:close() end
        restore(); dev.cleanup()
        if not ok then error(err, 0) end
    end },

    { "perflog: a session line with percentiles, battery drain per hour, minus sleep", function()
        local dev = fakeDevice()
        local sumPath = dev.root .. "/perf-sessions.txt"
        local P, D, clock, restore = fresh(dev, { POCKIMUSI_PERFLOG = "1", POCKIMUSI_PERFSUMMARY = sumPath,
            POCKIMUSI_BUILD = "2400000:1766000000" })
        local realPrint = print
        print = function() end
        local ok, err = pcall(function()
            dev.battery(90, 4100); dev.clocks(0, 0); dev.stat(0, 0)
            H.truthy(P:enabled(), "on")
            local synth = { backend = { name = "native", _lastActiveVoices = 4, _lastXruns = 0 } }
            local pct, secs = 90, 0
            -- 30 minutes at 60 fps, one 1% step every 6 minutes (10%/h),
            -- with a 40 ms hitch every 1000 frames
            local frames = 0
            local function run(seconds)
                for _ = 1, seconds * 60 do
                    frames = frames + 1
                    local dt = (frames % 1000 == 0) and 0.040 or 1 / 60
                    clock.t = clock.t + dt
                    secs = secs + dt
                    if secs >= 360 then secs = secs - 360; pct = pct - 1; dev.battery(pct, 4100 - (90 - pct) * 10) end
                    P:frame(dt, synth)
                end
            end
            run(15 * 60)
            -- a 20-minute sleep: the battery drops 3% but none of it counts
            clock.t = clock.t + 1200
            pct = pct - 3; dev.battery(pct, 3990)
            P:frame(1200, synth)
            run(15 * 60)
            synth.backend._lastXruns = 2
            P:frame(1 / 60, synth)
            local line = P:finish(synth)
            H.truthy(line, "a summary line")
            H.truthy(line:find("build=2400000:1766000000", 1, true), "the build")
            H.truthy(line:find("min=30.", 1, true), "30 minutes awake, the sleep left out: " .. line)
            H.truthy(line:find("p50=16.5", 1, true), "median frame: " .. line)
            H.truthy(line:find("p99=16.5", 1, true), "p99 frame")
            H.truthy(line:find("worst=40", 1, true), "worst frame")
            H.truthy(line:find("xruns=2", 1, true), "audio dropouts")
            H.truthy(line:find("sleeps=1", 1, true), "the sleep counted")
            local drain = tonumber(line:match("drain=([%d.]+)%%/h"))
            H.truthy(drain and math.abs(drain - 10) < 0.6, "about 10%/h on battery: " .. line)
            H.truthy(line:find("life=10.", 1, true), "about 10 h from full")
            H.truthy(line:find("bat=90-", 1, true), "battery from-to")
            H.truthy(line:find("audio=native", 1, true), "audio engine")
            local file = dev.read("/perf-sessions.txt")
            H.truthy(file and file:find("^# Pockimusi perf sessions"), "a header on a new file")
            H.truthy(file:find(line, 1, true), "the line on the card")
            H.eq(P:finish(synth), nil, "once a session")
        end)
        print = realPrint
        restore(); dev.cleanup()
        if not ok then error(err, 0) end
    end },

    { "perflog: idle-throttled frames stay out of the percentiles", function()
        local dev = fakeDevice()
        local P, D, clock, restore = fresh(dev, { POCKIMUSI_PERFLOG = "1" })
        local ok, err = pcall(function()
            H.truthy(P:enabled(), "on")
            for i = 1, 60 * 40 do
                local idle = i > 60 * 10
                local dt = idle and 0.048 or 1 / 60
                clock.t = clock.t + dt
                if idle then P:idled() end   -- love.run rested before this frame
                P:frame(dt, nil)
            end
            local line = P:summary(nil)
            H.truthy(line, "a line")
            H.truthy(line:find("p99=16.5", 1, true), "the resting frames aren't counted: " .. line)
            H.truthy(line:find("slow=0.00%", 1, true), "nor as slow")
            local idle = tonumber(line:match("idle=(%d+)%%"))
            H.truthy(idle and idle >= 85, "most of the time resting: " .. line)
        end)
        restore(); dev.cleanup()
        if not ok then error(err, 0) end
    end },

    { "perflog: on the handheld, the word perf in conf/debug.txt turns it on", function()
        local dev = fakeDevice()
        os.execute("mkdir -p " .. dev.root .. "/conf")
        local P, D, clock, restore = fresh(dev, { POCKIMUSI_UP0 = "1.0", HOME = dev.root })
        local ok, err = pcall(function()
            H.eq(P:enabled(), false, "no debug.txt: off")
            package.loaded["src.perflog"] = nil
            P = require("src.perflog")
            dev.put("/conf/debug.txt", "perf")
            H.eq(P:enabled(), true, "perf in debug.txt: on")
            H.eq(P.summaryPath, dev.root .. "/logs/perf-sessions.txt", "the summary goes in logs/ on the drive")
        end)
        restore(); dev.cleanup()
        if not ok then error(err, 0) end
    end },

    { "perflog: fuel-gauge bounce does not corrupt drainPerHour", function()
        local dev = fakeDevice()
        local P, D, clock, restore = fresh(dev, { POCKIMUSI_PERFLOG = "1" })
        local ok, err = pcall(function()
            dev.battery(80, 3950, "Discharging")
            H.truthy(P:enabled(), "on")
            -- 80 -> 79 (t=360) -> bounce 80 (t=400) -> 79 (t=420) -> 78 (t=720) -> 77 (t=1080)
            P:_battery({ pct = 80, mv = 3950, status = "D" }, 0)
            P:_battery({ pct = 79, mv = 3940, status = "D" }, 360)
            P:_battery({ pct = 80, mv = 3945, status = "D" }, 400)
            P:_battery({ pct = 79, mv = 3940, status = "D" }, 420)
            P:_battery({ pct = 78, mv = 3930, status = "D" }, 720)
            P:_battery({ pct = 77, mv = 3920, status = "D" }, 1080)
            local drain, clean = P:drainPerHour()
            H.truthy(clean, "2 real steps recorded")
            H.near(drain, 10.0, "79->77 over 720 s is 10%/h despite bounce", 0.01)
        end)
        restore(); dev.cleanup()
        if not ok then error(err, 0) end
    end },
}
