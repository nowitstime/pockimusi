-- PERF BENCH (src/perfbench.lua) and STATS FULL's lines (src/perf.lua)
local H = require("helpers")

local function fresh(name)
    package.loaded[name] = nil
    return require(name)
end

return {
    { "a run's line in perfbench.txt reads back", function()
        H.installLove()
        local B = fresh("src.perfbench")
        local res = { when = "2026-12-18 03:10", msaa = 2, runs = {
            { name = "UNCAPPED", cache = "ON", vsync = false, fps = 142.4, frameMs = 7.02, p95 = 8.1,
              upd = 1.2, draw = 3.1, wait = 2.7, calls = 20, cpu = 0.512, cpuMHz = 1008, gpuMHz = 600 },
            { name = "60 FPS", cache = "OFF", vsync = true, fps = 60, frameMs = 16.7, p95 = 17.0,
              upd = 1.2, draw = 5.3, wait = 10.2, calls = 57, cpu = 0.31, watts = 1.62, amps = 0.41 },
        } }
        local line = B:formatLine(res)
        H.truthy(line:find("msaa=2", 1, true), "msaa in the line")
        H.truthy(line:find("p1_unc_on_fps=142.40", 1, true), "uncapped fps")
        H.truthy(line:find("p2_60_off_w=1.620", 1, true), "watts")
        love.filesystem.write(B.FILE, "older line msaa=4\n" .. line .. "\n")
        local last = B:readLast()
        H.eq(last.msaa, 2, "msaa read back")
        H.eq(last.when, "2026-12-18 03:10", "when")
        H.near(last.runs[1].fps, 142.4, "fps read back", 1e-6)
        H.near(last.runs[1].cpu, 0.512, "cpu read back", 1e-6)
        H.near(last.runs[2].w, 1.62, "watts read back", 1e-6)
        H.falsy(last.runs[1].w, "no watts where none were measured")
    end },

    { "STATS FULL lines: frame parts, cache, power and time left", function()
        H.installLove()
        local P = fresh("src.perf")
        P.cpu, P.battery, P.charging = 0.31, 80, false
        P.detail = { fps = 59.6, frameMs = 16.8, worstMs = 24, updMs = 1.2, drawMs = 3.4, drawMax = 7,
            waitMs = 12.1, calls = 20, batched = 180, switches = 1, texMB = 6.2,
            cacheHit = 0.92, panels = { { name = "deck", last = "C" }, { name = "face", last = "D" } },
            cpuMHz = 480, gpuMHz = 300, tempC = 47, luaMB = 9.1, luaMBs = 0.12, msaa = 2, vsync = 1,
            volts = 3.91, amps = 0.412, watts = 1.61, drainPerHour = 12.5, voices = 6, xrunsNew = 0 }
        local text = table.concat(P:detailLines(), "\n")
        H.truthy(text:find("UPD 1.2  DRAW 3.4 (MAX 7)  WAIT 12.1", 1, true), "frame parts")
        H.truthy(text:find("CACHE 92%  DECK C FACE D", 1, true), "cache line")
        H.truthy(text:find("CPU 31% 480MHZ  GPU 300MHZ  47C", 1, true), "clocks")
        H.truthy(text:find("BAT 80%  3.91V  412MA  1.61W", 1, true), "power")
        H.truthy(text:find("DRAIN 12.5%/H  ~6H24M LEFT", 1, true), "time left: " .. text)
    end },

    { "power from a fake battery folder", function()
        H.installLove()
        local P = fresh("src.perf")
        local dir = os.tmpname()
        os.remove(dir)
        assert(os.execute("mkdir -p '" .. dir .. "/axp2202-battery'"))
        local function put(name, text)
            local f = assert(io.open(dir .. "/axp2202-battery/" .. name, "w"))
            f:write(text .. "\n")
            f:close()
        end
        put("type", "Battery"); put("capacity", "75"); put("status", "Discharging")
        put("voltage_now", "3900000"); put("current_now", "-500000"); put("charge_full", "3200000")
        P.SYS = dir .. "/"
        local v, a, w, ah, status = P:readPower()
        H.near(v, 3.9, "volts", 1e-9)
        H.near(a, 0.5, "amps, discharging as positive", 1e-9)
        H.near(w, 1.95, "watts = V x A", 1e-9)
        H.near(ah, 2.4, "charge left from capacity", 1e-9)
        H.eq(status, "Discharging", "status")

        -- unplugging on an AXP717-style gauge (current_now=0 while Discharging)
        -- must clear stale charging amps/watts and hoursLeft
        put("status", "Charging"); put("current_now", "800000")
        P:detailUpdate(1.0)
        H.truthy(P.detail.amps and P.detail.watts, "charging reports amps and watts")
        put("status", "Discharging"); put("current_now", "0")
        P:detailUpdate(1.0)
        H.eq(P.detail.amps, nil, "stale charging amps cleared on unplug")
        H.eq(P.detail.watts, nil, "stale charging watts cleared on unplug")
        H.eq(P.detail.hoursLeft, nil, "no bogus hoursLeft from stale charging current")
        os.execute("rm -rf '" .. dir .. "'")
    end },
}
