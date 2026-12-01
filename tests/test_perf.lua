-- The STATS overlay (src/perf.lua, src/ui/chrome/stats.lua)
local H = require("helpers")

local function freshPerf()
    package.loaded["src.perf"] = nil
    return require("src.perf")
end

-- A fake /sys/class/power_supply with one battery folder
local function fakeSupply(capacity, status)
    local dir = os.tmpname()
    os.remove(dir)
    assert(os.execute("mkdir -p '" .. dir .. "/axp2202-battery'"))
    local function put(name, text)
        local f = assert(io.open(dir .. "/axp2202-battery/" .. name, "w"))
        f:write(text .. "\n")
        f:close()
    end
    put("type", "Battery")
    put("capacity", tostring(capacity))
    put("status", status)
    return dir .. "/"
end

return {
    { "lines show FPS, CPU and battery", function()
        local P = freshPerf()
        P.fps, P.frameMs, P.cpu, P.battery, P.charging = 60, 16.66, 0.284, 84, true
        local l = P:lines()
        H.eq(l[1], "60 FPS 16.7MS", "fps line")
        H.eq(l[2], "CPU 28%  BAT 84%+", "cpu and battery, charging")
    end },

    { "no battery without a battery; CPU unknown shows dashes", function()
        local P = freshPerf()
        P.fps, P.cpu, P.battery = 30, nil, nil
        local l = P:lines()
        H.eq(#l, 2, "two lines")
        H.eq(l[2], "CPU --", "unknown cpu, no battery")
    end },

    { "CPU is measured from the process's own CPU time", function()
        local P = freshPerf()
        local saved = love.timer
        local t = 100
        love.timer = { getTime = function() return t end, getFPS = function() return 60 end }
        P._batTimer = 0                       -- skip the battery read
        P:reset()
        P:update(0.016)                       -- first sample: the baseline
        local x = 0
        for i = 1, 3e6 do x = x + i % 7 end   -- burn some CPU
        t = t + 0.5
        P:update(0.5)
        love.timer = saved
        H.eq(P.fps, 60, "fps from love.timer")
        if jit and (jit.os == "Linux" or jit.os == "OSX" or jit.os == "Windows") then
            H.truthy(P.cpu and P.cpu > 0, "cpu measured")
        end
    end },

    { "battery falls back to the kernel's power_supply files", function()
        local P = freshPerf()
        local saved = love.system
        love.system = { getPowerInfo = function() return "unknown", nil, nil end }
        P.SYS = fakeSupply(57, "Discharging")
        P:readBattery()
        H.eq(P.battery, 57, "capacity read")
        H.eq(P.charging, false, "discharging")
        P._sysBattery = nil
        P.SYS = fakeSupply(100, "Full")
        P:readBattery()
        H.eq(P.charging, true, "full counts as on the charger")
        love.system = saved
    end },

    { "getPowerInfo wins when it knows the battery", function()
        local P = freshPerf()
        local saved = love.system
        love.system = { getPowerInfo = function() return "charging", 42, nil end }
        P:readBattery()
        H.eq(P.battery, 42, "percent from LÖVE")
        H.eq(P.charging, true, "charging")
        love.system = { getPowerInfo = function() return "nobattery", nil, nil end }
        P:readBattery()
        H.eq(P.battery, nil, "desktop without a battery")
        love.system = saved
    end },

    { "the overlay draws only when STATS is on", function()
        local M = H.loadMain()
        local Chrome = M.Chrome or require("src.ui.chrome")
        H.eq(Chrome.mockOpt.STATS, "OFF", "off by default")
        H.truthy(pcall(function() Chrome:drawStats() end), "draws nothing while off")
        Chrome:setMockOpt("STATS", "ON")
        local ok, err = pcall(function() Chrome:drawStats() end)
        H.truthy(ok, "draws while on: " .. tostring(err))
        Chrome:setMockOpt("STATS", "OFF")
    end },
}
