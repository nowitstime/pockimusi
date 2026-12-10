-- Boot timeline: one line in the log (log.txt on the handheld) that splits
-- the wait from the launcher starting to the app taking input
local H = require("helpers")

local function capturePrints(fn)
    local lines, orig = {}, print
    print = function(...)
        local t = {}
        for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end
        lines[#lines + 1] = table.concat(t, " ")
    end
    local ok, err = pcall(fn)
    print = orig
    if not ok then error(err, 0) end
    return lines
end

local function timelines(lines)
    local out = {}
    for _, l in ipairs(lines) do
        if l:find("boot timeline", 1, true) then out[#out + 1] = l end
    end
    return out
end

return {
    { "boot timeline: the line reads each step, with or without the launcher's uptime", function()
        H.fresh()
        local B = require("src.boottime")
        local full = B.format({ launchUp = 20.0, mainUp = 21.5, code = 0.03, load = 0.21, audio = 0.05,
            frame = 0.02, bootScreen = 6.4, toPlayable = 6.7 })
        H.eq(full, "[Pockimusi] boot timeline: device on 20.0s at launch, launcher to LÖVE 1.50s, code 0.03s, "
            .. "load 0.21s (audio 0.05s), first frame 0.02s, boot screen 6.40s, "
            .. "playable 8.20s after launch (28.2s after power-on)", "on the handheld")
        H.eq(B.format({ launchUp = 2.0, confUp = 4.1, confDoneUp = 4.2, mainUp = 5.5, code = 0.16,
            toPlayable = 0.2 }),
            "[Pockimusi] boot timeline: device on 2.0s at launch, launcher to LÖVE 3.50s "
            .. "(runtime start 2.10s, window 1.30s), code 0.16s, "
            .. "playable 3.70s after launch (5.7s after power-on)", "conf.lua's marks split the start")
        H.eq(B.format({ mainUp = 21.5, code = 0.03, load = 0.21, frame = 0.02, toPlayable = 0.26 }),
            "[Pockimusi] boot timeline: code 0.03s, load 0.21s, first frame 0.02s, "
            .. "playable 0.26s after main.lua (21.8s after power-on)", "Linux without the launcher")
        H.eq(B.format({ code = 0.03, toPlayable = 0.26 }),
            "[Pockimusi] boot timeline: code 0.03s, playable 0.26s after main.lua", "no uptime (Windows)")
        H.eq(B.format({ code = 0.03, precompiled = 104, toPlayable = 0.26 }),
            "[Pockimusi] boot timeline: code 0.03s (104 precompiled), playable 0.26s after main.lua",
            "modules loaded from bytecode")

        local path = os.tmpname()
        local f = io.open(path, "wb"); f:write("123.45 456.78\n"); f:close()
        H.near(B.readUptime(path), 123.45, "reads the uptime", 1e-9)
        os.remove(path)
        H.eq(B.readUptime(path), nil, "no file, no uptime")
    end },

    { "boot timeline: printed once, when the app takes input after the boot screen", function()
        H.loadMain()
        local B = require("src.boottime")
        local C = require("src.ui.chrome")
        -- boot screen off: the first frame is already playable
        local lines = capturePrints(function() H.play(0.5) end)
        H.eq(#timelines(lines), 1, "one line with the boot screen off")
        H.truthy(not timelines(lines)[1]:find("boot screen", 1, true), "no boot screen part")
        H.truthy(timelines(lines)[1]:find("load %d+%.%d+s %(audio "), "load with its audio part")

        -- boot screen on: the line waits until it is over
        B.reported, B.t.frame = false, nil
        C:setMockOpt("BOOT", "ON"); C.bootPreview = true; C:startBoot()
        lines = capturePrints(function() H.play(1.0) end)
        H.eq(#timelines(lines), 0, "nothing while the boot screen is up")
        lines = capturePrints(function() H.play(6.0) end)
        local tl = timelines(lines)
        H.eq(#tl, 1, "one line once it is over")
        local secs = tonumber(tl[1]:match("boot screen (%d+%.%d+)s"))
        H.truthy(secs and math.abs(secs - C.BOOT_TIME) < 0.1, "the boot screen's share: " .. tostring(tl[1]))
        lines = capturePrints(function() H.play(1.0) end)
        H.eq(#timelines(lines), 0, "and never again")
        C:setMockOpt("BOOT", "OFF")
    end },
}
