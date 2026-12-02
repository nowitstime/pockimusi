-- Phase N6: Web Audio Engine v2 (backend_web.lua) — batched @@PDSP: protocol,
-- MEMFS telemetry readback, 48kHz<->44.1kHz clock scaling, and v1 fallback.
local H = require("helpers")

return {
    { "auto selects backend_web on OS=Web, sends HELLO, and falls back to v1 when ready=-1", function()
        local M = H.fresh({ realSynth = true })
        love.system = { getOS = function() return "Web" end }

        local S = M.Synth
        local picked = S:selectBackend("auto")
        H.eq(picked, "web", "auto picks backend_web on Web OS")

        local emitted = {}
        S.backend:init(S, { emit = function(line) emitted[#emitted + 1] = line end })
        H.eq(#emitted, 1, "init emitted HELLO line")
        H.eq(emitted[1], "@@PDSP:HELLO,/fake/save", "HELLO includes exact save directory")
        H.falsy(S:hasHardwareClock(), "no hardware clock until worklet is ready")

        -- Simulate unsupported browser writing ready=-1 to MEMFS telemetry file
        H.files["_pockidsp_telem.txt"] = "-1,44100,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,0.0"
        S:update(1 / 60)
        H.eq(S.backendName, "love", "clean fallback to backend_love when AudioWorklet unavailable")
    end },

    { "backend_web batches all Synth/Voice/FX/Mix commands into one @@PDSP: line per frame", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BW = require("src.synth.backend_web")
        BW._forceAvailable = true
        S:selectBackend("web")

        local emitted = {}
        S.backend:init(S, { emit = function(line) emitted[#emitted + 1] = line end })
        H.eq(#emitted, 1, "HELLO emitted")

        -- Mark worklet ready at 44100 Hz with sample_pos = 1024
        H.files["_pockidsp_telem.txt"] =
            "1,44100,1024,2,0,0,0,0.20,0.10,0.05,0.00,0.40,0.20,0.10,0.00,0.30,0.28,0.60,0.58,0.05,0.50,0.80,1.00,1.00,12.5"
        S:update(1 / 60)
        H.truthy(S:hasHardwareClock(), "hardware clock active once ready=1 and sample_pos>0")
        H.truthy(S:supportsSampleTimestamps(), "sample timestamps supported when ready")
        H.eq(S:getSamplePos(), 1024, "sample_pos read from MEMFS")
        H.near(S.pumpNow[1], 0.50, "pumpNow[1] read from MEMFS", 1e-4)
        H.near(S.meters.master.limiterGr, 0.05, "limiterGr read from MEMFS", 1e-4)

        local diag = S:getAudioDiagnostics()
        H.eq(diag.engine, "web", "diagnostics reports web engine")
        H.eq(diag.active, true, "diagnostics active")
        H.eq(diag.activeVoices, 2, "diagnostics activeVoices")
        H.eq(diag.nanResets, 0, "diagnostics nanResets")
        H.near(diag.initMs, 12.5, "diagnostics initMs", 1e-3)

        -- Exercise full Phase N0 voice + drum + FX + mix API in one frame
        local beforeCount = #emitted
        local trk = L.tracks[1]
        trk.fx.slots = { X = "tone", Y = "punch", A = "chorus", B = "space" }
        trk.fx.on = { tone = true, punch = true, chorus = true, space = true }
        trk.fx.tone = 0.6; trk.fx.punch = 0.5; trk.fx.chorus = 0.4; trk.fx.space = 0.7
        S:configureTrackFx(trk)
        S:setLiveFx(false, false, true, false)

        local v = S:withTimestamp(1536, function()
            return S:noteOn("bass_neuro", 0, 0.9, { track = trk, bright = 0.7, move = 0.4, vibrato = true })
        end)
        H.truthy(v and v:isSounding(), "WebVoice returned and sounding")
        v:setPitch(7, false)
        v:setGlideRate(24)
        v:setTone(0.9, 0.3)
        v:setWobble(4.0, "saw", 0.8, true)
        S:trigger("kick_808", 0, 0.95, 1.0, nil, trk.volume, trk, 0.9)
        S:trigger("harp", 12, 0.8, 1.0, nil, trk.volume, trk, 0.8)
        v:noteOff(0.05)
        v:resume()
        S:chokeTrack(trk, 0.02)
        S:cancelFuture(2000)

        -- Before update(dt), nothing flushed yet (single batched line per frame!)
        H.eq(#emitted, beforeCount, "commands buffered until update(dt)")
        S:syncCustomPatch(1, M.Looper:ensureTrackCustom(1))
        S:update(1 / 60)
        H.eq(#emitted, beforeCount + 1, "all frame commands flushed in exactly ONE @@PDSP: line")

        local batch = emitted[#emitted]
        H.truthy(batch:sub(1, 7) == "@@PDSP:", "batch starts with @@PDSP:")
        H.truthy(batch:find("N,1536,", 1, true) ~= nil, "contains stamped NOTE_ON")
        H.truthy(batch:find(";P,", 1, true) ~= nil, "contains VOICE_PITCH")
        H.truthy(batch:find(";T,", 1, true) ~= nil, "contains VOICE_TONE")
        H.truthy(batch:find(";W,", 1, true) ~= nil, "contains VOICE_WOBBLE")
        H.truthy(batch:find(";D,", 1, true) ~= nil, "contains DRUM")
        H.truthy(batch:find(";F,", 1, true) ~= nil, "contains NOTE_OFF")
        H.truthy(batch:find(";U,", 1, true) ~= nil, "contains VOICE_RESUME")
        H.truthy(batch:find(";K,", 1, true) ~= nil, "contains CHOKE_TRACK")
        H.truthy(batch:find(";C,2000", 1, true) ~= nil, "contains CANCEL_FUTURE")
        H.truthy(batch:find(";XX,1,", 1, true) ~= nil, "contains 3-param TRACK_FX_EX (XX)")
        H.truthy(batch:find(";CP,1,", 1, true) ~= nil, "contains CUSTOM_PARAM (CP)")
        H.truthy(batch:find(";G,", 1, true) ~= nil, "contains MASTER sync")
        H.truthy(batch:find(";M,1,", 1, true) ~= nil, "contains TRACK_MIX sync")

        -- Panic flushes immediate R reset
        S:panic()
        H.eq(emitted[#emitted], "@@PDSP:R", "panic emits immediate reset")

        BW._forceAvailable = false
    end },

    { "backend_web scales sample_pos and timestamps accurately on 48 kHz browser AudioContext", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        local BW = require("src.synth.backend_web")
        BW._forceAvailable = true
        S:selectBackend("web")

        local emitted = {}
        S.backend:init(S, { emit = function(line) emitted[#emitted + 1] = line end })

        -- Browser AudioContext running at 48,000 Hz, sample_pos = 48,000 (1.000 s)
        H.files["_pockidsp_telem.txt"] =
            "1,48000,48000,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,5.0"
        S:update(1 / 60)
        -- Looper sees exact 44,100 samples (1.000 s on its 44.1 kHz clock!)
        H.eq(S:getSamplePos(), 44100, "48kHz sample_pos scaled cleanly to 44.1kHz Looper clock")

        -- Scheduling at 44,100 (1.000 s) in Looper emits 48,000 (1.000 s) to 48 kHz worklet
        S:withTimestamp(44100, function()
            S:trigger("kick_808", 0, 0.9, 1.0, nil, 0.8, M.Looper.tracks[1], 1.0)
        end)
        S:update(1 / 60)
        local line = emitted[#emitted]
        H.truthy(line:find("D,48000,", 1, true) ~= nil, "outgoing 44.1kHz timestamp scaled to 48kHz: " .. tostring(line))

        BW._forceAvailable = false
    end },

    { "backend_web resyncs full mix & 4x4 track FX when AudioWorklet transitions ready 0->1", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        local BW = require("src.synth.backend_web")
        BW._forceAvailable = true
        S:selectBackend("web")

        local emitted = {}
        S.backend:init(S, { emit = function(line) emitted[#emitted + 1] = line end })

        -- While waiting for user gesture (ready=0), initial syncState runs and populates _syncCache
        M.Looper.tracks[1].fx.on.echo = true
        H.files["_pockidsp_telem.txt"] =
            "0,44100,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,0.0"
        S:update(1 / 60)
        H.truthy(S._syncCache ~= nil, "sync cache populated before worklet wake")
        local beforeWake = #emitted

        -- User clicks -> AudioWorklet starts (ready transitions 0 -> 1)
        H.files["_pockidsp_telem.txt"] =
            "1,44100,256,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1,9.0"
        S:update(1 / 60)
        H.truthy(#emitted > beforeWake, "worklet wake immediately flushes fresh mix + FX resync")
        local resync = emitted[#emitted]
        H.truthy(resync:find("XX,1,", 1, true) ~= nil, "resync includes track 1 3-param FX (XX): " .. tostring(resync))
        H.truthy(resync:find("G,", 1, true) ~= nil, "resync includes master state")
        H.truthy(resync:find("M,1,", 1, true) ~= nil, "resync includes track mix")

        BW._forceAvailable = false
    end },

    { "Display defaults macOS to QUEUEABLE (cross-compiled dylib uses Shim A)", function()
        H.fresh()
        love.system = { getOS = function() return "OS X" end }
        package.loaded["src.ui.display"] = nil
        local Display = require("src.ui.display")
        H.eq(Display.audioShim, "QUEUEABLE", "macOS defaults to QUEUEABLE shim")
    end },

    -- Regression: on love.js, read() of a missing file raises inside the runtime and
    -- breaks pcall, so boot never reached the first frame (black screen on GitHub
    -- Pages). Make read() fail the same way and boot the real main.lua on Web.
    { "Web boot and Sound Check never read() a missing file (love.js black-screen regression)", function()
        local origInstall = H.installLove
        local missingReads = {}
        H.installLove = function(...)
            origInstall(...)
            love.system = { getOS = function() return "Web" end }
            local realRead = love.filesystem.read
            love.filesystem.read = function(name, ...)
                if not H.files[name] then
                    missingReads[#missingReads + 1] = name
                    error("Could not open file " .. tostring(name) .. ". Does not exist.")
                end
                return realRead(name, ...)
            end
        end
        local ok, err = pcall(function()
            local M = H.loadMain()
            H.eq(M.Synth.backendName, "web", "Web boot picks backend_web")
            for _ = 1, 3 do
                H.time = H.time + 1 / 60
                love.update(1 / 60)
                love.draw()
            end
            local SoundCheck = require("src.soundcheck")
            SoundCheck:load()
            SoundCheck:getBuildFingerprint()
        end)
        H.installLove = origInstall
        if not ok then error(err, 0) end
        H.eq(#missingReads, 0, "no read() of a missing file: " .. table.concat(missingReads, ", "))
    end },
}
