-- The handheld's smoothness line in the log (src/perflog.lua)
local H = require("helpers")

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
}
