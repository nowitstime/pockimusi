-- Audio engine v2 (Phase N1): native C99 FFI backend, headless render verification,
-- on-device AUDIO BENCH menu page, and persisted engine/shim switches.
local H = require("helpers")

local function peakOf(buf, frames)
    local p = 0.0
    for i = 0, frames * 2 - 1 do
        local a = math.abs(buf[i])
        if a > p then p = a end
    end
    return p
end

local function isFinite(buf, frames)
    for i = 0, frames * 2 - 1 do
        local x = buf[i]
        if x ~= x or x == math.huge or x == -math.huge then return false end
    end
    return true
end

local function requireNativeOrSkip(BN, label)
    if BN.isAvailable() then return true end
    local req = os and os.getenv and os.getenv("POCKIDSP_REQUIRED")
    if req == "1" or req == "true" then
        error("POCKIDSP_REQUIRED=1 but libpockidsp unavailable: " .. tostring(BN.getLastError()), 0)
    end
    io.write("  SKIP  " .. label .. " (libpockidsp not staged; set POCKIDSP_REQUIRED=1 to fail)\n")
    return false
end

return {
    -- ------------------------------------------------------------------
    -- Rollout safety: "auto" stays on v1 until Phase N3 ear sign-off
    -- ------------------------------------------------------------------
    { "auto backend selection stays on v1 (backend_love) even if native lib is present", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        H.eq(S.backendName, "love", "auto defaults to v1 backend_love")
        S:selectBackend("auto")
        H.eq(S.backendName, "love", "explicit auto stays on v1")
    end },

    -- ------------------------------------------------------------------
    -- Display persistence & Menu TEST: AUDIO V2 controls + BENCH page
    -- ------------------------------------------------------------------
    { "Display defaults to Audio Engine v2, persists audio_v2 + audio_shim, and moves legacy installs to v2", function()
        local M = H.fresh()
        local Display = require("src.ui.display")
        local Chrome  = require("src.ui.chrome")
        Chrome:init()
        Display:init(Chrome)

        H.eq(Display.audioEngine, "NATIVE", "default audio engine is v2 (cutover)")
        H.eq(Display.audioShim, "MINIAUDIO", "default audio shim is MINIAUDIO on desktop/Linux")

        local msg1 = Display:cycleAudioEngine()
        H.truthy(msg1:find("V1 LOVE", 1, true), "engine toggle announces V1 LOVE")
        H.eq(Display.audioEngine, "LOVE", "engine switched to v1")
        H.truthy(H.files["display.txt"]:find("audio_v2=0", 1, true), "v1 choice saved as audio_v2=0")

        local msg2 = Display:cycleAudioShim()
        H.truthy(msg2:find("QUEUEABLE", 1, true), "shim toggle announces QUEUEABLE")
        H.eq(Display.audioShim, "QUEUEABLE", "shim switched to QUEUEABLE")

        -- Reset in-memory fields and reload from mock love.filesystem
        Display.audioEngine = "NATIVE"
        Display.audioShim   = "MINIAUDIO"
        Display:load()
        H.eq(Display.audioEngine, "LOVE", "v1 choice reloaded from display.txt")
        H.eq(Display.audioShim, "QUEUEABLE", "audio_shim reloaded from display.txt")

        -- Legacy display.txt (audio_engine=LOVE was written for everyone while v1
        -- was the default) moves to v2; an explicit audio_v2=0 keeps v1
        H.files["display.txt"] = "style=CRISP\naudio_engine=LOVE\naudio_shim=MINIAUDIO\n"
        Display.audioEngine = "NATIVE"
        Display:load()
        H.eq(Display.audioEngine, "NATIVE", "legacy audio_engine=LOVE install moves to v2")
        Display:save()
        H.truthy(H.files["display.txt"]:find("audio_v2=1", 1, true), "saved back as audio_v2=1")
        H.falsy(H.files["display.txt"]:find("audio_engine=", 1, true), "legacy key no longer written")
    end },

    { "Menu AUDIO BENCH screen opens, runs benchmark, handles B/Y/X/A, and draws cleanly", function()
        H.loadMain()
        local Menu   = require("src.menu")
        local Chrome = require("src.ui.chrome")
        H.play(0.1)

        -- Open Menu -> TESTING submenu and jump to AUDIO_BENCH
        Menu:openMenu()
        Menu.waitRelease = false
        Menu:openTesting()
        local benchIdx = nil
        for i, item in ipairs(Menu.TEST_ITEMS) do
            if item.id == "AUDIO_BENCH" then benchIdx = i; break end
        end
        H.truthy(benchIdx, "AUDIO_BENCH present in Menu.TEST_ITEMS")
        Menu.testRow = benchIdx

        H.tap("B")
        H.eq(Menu.page, "BENCH", "B on AUDIO_BENCH opens BENCH page")
        H.truthy(Menu.benchDiag, "bench diagnostics populated")
        H.truthy(Menu.benchResult, "bench result populated")

        Chrome:drawMenu()

        -- Y runs HEAVY scene; L1 toggles 128/256 block; X fires tap test; A returns to TESTING
        H.tap("Y")
        H.eq(Menu.benchScene, "heavy", "Y selects HEAVY scene benchmark")
        H.tap("L1")
        H.eq(Menu.benchBlock, 128, "L1 toggles 128-frame block benchmark")
        H.tap("X")
        H.truthy(Menu.message and Menu.message:find("TAP TEST", 1, true), "X triggers tap test")
        H.tap("A")
        H.eq(Menu.page, "TESTING", "A returns to TESTING submenu")
    end },

    -- ------------------------------------------------------------------
    -- Full LuaJIT FFI native backend verification (when libpockidsp built)
    -- ------------------------------------------------------------------
    { "BackendNative initializes headless, renders pitched/drum/FX audio, and updates telemetry", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "BackendNative headless render") then return end

        local ok, err = pcall(function()
            local chosen = S:selectBackend("native")
            H.eq(chosen, "native", "explicit native selection activates backend_native")
            H.truthy(S.backend == BN, "Synth.backend references active BackendNative module")
            H.truthy(BN:init(S, { headless = true, seed = 99 }), "headless native init succeeds")

            H.eq(#S.patchOrder, 43, "native backend installs all 43 patches")
            H.eq(#S.drumCatalog, 40, "native backend installs all 40 drums")

            -- Sync mix & REAL Looper track FX shape (track.fx.slots / track.fx.on / track.fx[id])
            local trk1 = L.tracks[1]
            local trk2 = L.tracks[2]
            trk2.pump = 4
            L:toggleTrackFx(1, "X")       -- TONE on
            L:adjustTrackFx(1, "X", -0.3) -- 20%
            L:toggleTrackFx(1, "A")       -- ECHO on
            L:adjustTrackFx(1, "A", 0.2)  -- 70%
            L:toggleTrackFx(1, "B")       -- SPACE on
            L:adjustTrackFx(1, "B", 0.3)  -- 80%
            S:syncState(L)

            -- Verify Track FX (echo + space) actually produce a ringing tail in C
            S:trigger("snare_analog", 0, 0.95, 0.4, nil, 0.8, trk1, 1.0)
            for _ = 1, 30 do BN:render(nil, 256) end -- ~174 ms (past dry snare decay)
            local tailBuf = BN:render(nil, 256)
            H.truthy(peakOf(tailBuf, 256) > 0.002, "real Looper Track FX (echo+space) rang out in C")
            S:panic()
            BN:render(nil, 512)

            -- Pitched note lifecycle + full N0 Voice facade methods
            local v = S:noteOn("bass_reese", 0, 0.9, { track = trk1, bright = 0.8, move = 0.4 })
            H.truthy(v, "noteOn returned NativeVoice handle")
            H.truthy(v:isSustaining(), "voice is sustaining")
            H.eq(v:getTargetPitch(), 0, "initial pitch 0")
            v:setGlideRate(24)
            v:setPitch(7, false)
            H.eq(v:getTargetPitch(), 7, "target pitch updated to 7")
            v:setTone(0.9, 0.6)
            H.near(v:getBright(), 0.9, "bright updated", 1e-4)
            H.near(v:getMove(), 0.6, "move updated", 1e-4)
            v:setWobble(4.0, "sine", 0.7, false)

            -- Render 10 blocks (~58 ms) and confirm finite non-silent audio
            local maxPeak = 0.0
            for _ = 1, 10 do
                local buf = BN:render(nil, 256)
                H.truthy(isFinite(buf, 256), "rendered audio finite")
                local p = peakOf(buf, 256)
                if p > maxPeak then maxPeak = p end
            end
            H.truthy(maxPeak > 0.02, "pitched voice produced audible output (peak=" .. maxPeak .. ")")

            -- Update facade telemetry from seqlock snapshot
            S:update(1 / 60)
            H.truthy(S.meters[1].peak > 0.01, "track 1 meter updated from native telemetry")
            H.truthy(S.meters.master.peak > 0.01, "master meter updated from native telemetry")

            -- Drum trigger + sidechain pump + one-shot harp pluck
            S:trigger("kick_909", 0, 0.95, 1.0, nil, 0.8, trk1, 1.0)
            S:trigger("harp", 12, 0.8, 0.8, nil, 0.8, trk2, 0.8)
            BN:render(nil, 256)
            S:update(1 / 60)
            H.truthy(S:pumpGain(trk2) < 0.5, "kick on track 1 ducked HARD pump on track 2")

            -- Note off, chokeTrack, panic -> exact silence
            v:damp(0.02)
            H.truthy(v:isReleased(), "voice marked released")
            S:chokeTrack(trk1, 0.01)
            S:panic()
            BN:render(nil, 512)
            local afterPanic = BN:render(nil, 512)
            H.eq(peakOf(afterPanic, 512), 0.0, "panic cleared all voices & FX tails to digital silence")

            -- On-device benchmark API (including silent-tail denormal check)
            local bench = S:runAudioBench(0.25, 256)
            H.truthy(bench.ok, "runAudioBench succeeded")
            H.truthy(bench.activeVoices >= 24, "benchmark exercised >= 24 voices")
            H.truthy(bench.cpuPct > 0 and bench.cpuPct < 35.0, "benchmark passed <35% gate")
            H.truthy(bench.denormalOk, "silent tail passed denormal check")
            H.truthy(bench.pass, "bench.pass is true")
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "When love.audio is nil and native fails to load, Synth falls back to silent backend without crashing", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        local origAudio = love.audio
        local origNative = package.loaded["src.synth.backend_native"]
        local origPreload = package.preload["src.synth.backend_native"]

        local ok, err = pcall(function()
            love.audio = nil
            package.loaded["src.synth.backend_native"] = {
                name = "native",
                isAvailable = function() return false end,
                getLastError = function() return "mock dlopen failure" end,
            }
            local chosen = S:selectBackend("native")
            H.eq(chosen, "silent", "selected safe silent backend instead of crashing in backend_love")
            H.truthy(S.bootWarning and S.bootWarning:find("AUDIO V2 FAILED", 1, true), "bootWarning populated")
            S:init()
            H.eq(#S.patchOrder, 43, "silent backend still populates patch catalog for UI/Menu")
            H.eq(S:noteOn("bass_saw", 0, 0.8), nil, "silent noteOn is safe no-op")
            S:update(1 / 60)
            S:panic()
        end)

        love.audio = origAudio
        package.loaded["src.synth.backend_native"] = origNative
        package.preload["src.synth.backend_native"] = origPreload
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "NativeVoice implements every public Voice method and runs every instrument without error", function()
        -- 1. Static parity check: every `function Voice:<name>` in voice.lua must exist on V2Voice
        local vf = assert(io.open("pockimusi/src/synth/voice.lua", "r"))
        local vsrc = vf:read("*a"); vf:close()
        local nf = assert(io.open("pockimusi/src/synth/v2_voice.lua", "r"))
        local nsrc = nf:read("*a"); nf:close()
        for method in vsrc:gmatch("function%s+Voice:([%w_]+)") do
            H.truthy(nsrc:find("function V2Voice:" .. method .. "%(", 1),
                "V2Voice missing Voice:" .. method)
        end

        -- 2. End-to-end instrument smoke test on backend_native (headless)
        local M = H.loadMain()
        local S = M.Synth
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "NativeVoice instrument sweep") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 7 }), "native init for instrument sweep")
            local Instruments = M.Instruments
            local Looper = M.Looper
            for _, id in ipairs(Instruments.ORDER) do
                Looper:setTrackInstrument(1, id, Instruments)
                Looper.activeTrack = 1
                H.hold("B"); H.play(0.15)
                H.hold("RIGHT"); H.play(0.10)
                H.release("RIGHT", "B"); H.play(0.15)
                love.draw()
            end
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    -- ------------------------------------------------------------------
    -- Phase N2: Sample-accurate timing bridge & 6-sound vertical slice
    -- ------------------------------------------------------------------
    { "Phase N2: Looper timestamps intra-frame events at 240 BPM with sample accuracy", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N2 intra-frame timing") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 42 }), "native init")

            L.bpm = 240 -- 1920 ticks/sec; 1/60s = 32 ticks
            L.playing = true
            L.tick = 0
            L.prevTick = 0
            L.lastClockTime = H.time
            L.resetPending = true

            local trk = L.tracks[1]
            trk.events = {
                { tick = 6,  len = 0, semis = 0, vel = 0.9, action = "B" },
                { tick = 22, len = 0, semis = 7, vel = 0.9, action = "A" },
            }

            local seen = {}
            H.time = H.time + (1 / 60)
            L:update(1 / 60, function(kind, ev)
                if kind == "on" then
                    seen[#seen + 1] = { tick = ev.tick, sample = S._eventSample }
                    -- Also push a no-attack note at the exact event sample for the first hit
                    if ev.tick == 6 then
                        S:noteOn("bass_saw", 0, 0.9, { track = trk, noAttack = true })
                    end
                end
            end)

            H.eq(#seen, 2, "both intra-frame 240 BPM events fired")
            local expectedDelta = math.floor((16 / 1920) * 44100 + 0.5) -- 368 samples
            local gotDelta = seen[2].sample - seen[1].sample
            H.truthy(math.abs(gotDelta - expectedDelta) <= 1,
                "exact sample spacing at 240 BPM (expected ~" .. expectedDelta .. ", got " .. gotDelta .. ")")

            -- Verify the C core renders exact silence until seen[1].sample + 96 (limiter lookahead)
            local total = seen[1].sample + 200
            local buf = BN:render(nil, total)
            local expectedOnset = seen[1].sample + 96
            for i = 0, expectedOnset - 1 do
                H.eq(buf[i * 2], 0.0, "silent before exact sample " .. expectedOnset)
            end
            local onset = math.max(math.abs(buf[expectedOnset * 2]), math.abs(buf[expectedOnset * 2 + 1]))
            H.truthy(onset > 1e-4, "audio impulse landed at exact scheduled sample + lookahead")

            -- Also exercise Looper:update under Synth:hasHardwareClock() == true (real audio-thread path)
            local prevShim = BN._shimActive
            BN._shimActive = "queueable"
            L.lastAudioSample = BN:getSamplePos()
            BN:render(nil, 735) -- advance hardware audio clock by 1/60s
            L:update(1 / 60, function() end)
            H.truthy(L.frameBaseSample > BN:getSamplePos(), "hardware clock lookahead placed frameBaseSample in future")
            BN._shimActive = prevShim
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "Phase N2: Song boundaryTick mid-frame split & fxBeatRepeat cancelFuture", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N2 boundary split & cancelFuture") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 43 }), "native init")

            -- 1. Mid-frame boundaryTick switching 120 BPM (960 tps) -> 180 BPM (1440 tps)
            L.bpm = 120
            L.playing = true
            L.tick = 0
            L.lastClockTime = H.time
            L.resetPending = true

            local trk = L.tracks[1]
            trk.events = { { tick = 4, len = 0, action = "B", tag = "pre" } }
            L.boundaryTick = 10
            L.boundaryHook = function()
                L.bpm = 180
                trk.events = { { tick = 6, len = 0, action = "A", tag = "post" } }
                return 0
            end

            local stamps = {}
            H.time = H.time + (1 / 60) -- 16 ticks @ 120 BPM -> 10 pre + 6 ticks (~9 @ 180 BPM) post
            L:update(1 / 60, function(kind, ev)
                if kind == "on" then stamps[ev.tag] = S._eventSample end
            end)

            H.truthy(stamps.pre and stamps.post, "both pre- and post-boundary notes fired")
            local expectedGap = math.floor((6 / 960) * 44100 + 0.5) + math.floor((6 / 1440) * 44100 + 0.5)
            local actualGap = stamps.post - stamps.pre
            H.truthy(math.abs(actualGap - expectedGap) <= 2,
                "boundary split preserved exact tempo-change sample gap (" .. actualGap .. " vs " .. expectedGap .. ")")

            -- 2. fxBeatRepeat backward jump cancels stale queued future C events
            S:panic()
            BN:render(nil, 256)
            -- Schedule a stale future note far ahead at sample + 2000 via Synth:schedule
            S:schedule(2000 / 44100, function()
                S:noteOn("lead_saw", 0, 0.9, { track = trk, noAttack = true })
            end)
            -- Trigger a stutter wrap right now inside Looper:update
            S.fxBeatRepeat = true
            L.bpm = 120
            L.stutterAnchorTick = 0
            L.tick = 115 -- 5 ticks before 1/16 window (120)
            L.lastClockTime = H.time
            trk.events = {}
            H.time = H.time + (1 / 60) -- crosses 120 -> backward jump cancels stale future commands
            L:update(1 / 60, function() end)

            BN:render(nil, 3000)
            local diag = BN:getDiagnostics()
            H.eq(diag.activeVoices, 0, "fxBeatRepeat backward jump cancelled stale future note in C")
            S.fxBeatRepeat = false
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "Phase N2: 6-sound vertical slice renders stereo unison & drums cleanly through Synth", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N2 6-sound vertical slice") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 44 }), "native init")
            local trk = L.tracks[1]

            local function measureStereo(fn, blocks)
                S:panic()
                BN:render(nil, 256)
                fn()
                local pk, diff = 0.0, 0.0
                for _ = 1, (blocks or 14) do
                    local buf = BN:render(nil, 256)
                    H.truthy(isFinite(buf, 256), "vertical slice finite")
                    for i = 0, 255 do
                        local l, r = buf[i * 2], buf[i * 2 + 1]
                        local a = math.max(math.abs(l), math.abs(r))
                        if a > pk then pk = a end
                        local d = math.abs(l - r)
                        if d > diff then diff = d end
                    end
                end
                return pk, diff
            end

            local pkSaw = measureStereo(function() S:noteOn("bass_saw", 0, 0.9, { track = trk, bright = 0.7 }) end)
            H.truthy(pkSaw > 0.05, "bass_saw audible")

            local pkReese, wReese = measureStereo(function() S:noteOn("bass_reese", 0, 0.9, { track = trk, bright = 0.7, move = 0.6 }) end)
            H.truthy(pkReese > 0.05 and wReese > 0.01, "bass_reese audible with true stereo width")

            local pkLead, wLead = measureStereo(function() S:noteOn("lead_saw", 0, 0.9, { track = trk, bright = 0.7 }) end)
            H.truthy(pkLead > 0.05 and wLead > 0.005, "lead_saw (Valves brass bloom) audible with stereo spread")

            local pkPad, wPad = measureStereo(function() S:noteOn("pad_warm", 0, 0.9, { track = trk, bright = 0.7, move = 0.6 }) end, 36)
            H.truthy(pkPad > 0.04 and wPad > 0.01, "pad_warm 4-osc unison audible with wide stereo")

            for _, drumId in ipairs({ "kick_909", "snare_analog", "hat_closed" }) do
                local pkD = measureStereo(function() S:trigger(drumId, 0, 0.95, 1.0, nil, 0.8, trk, 0.9) end)
                H.truthy(pkD > 0.05, drumId .. " audible")
            end
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "Phase N2: multi-frame block-quantized hardware clock maintains exact 16th-note gaps at 50/60/144 fps", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N2 cross-frame hardware clock timing") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 45 }), "native init")

            local prevShim = BN._shimActive
            BN._shimActive = "miniaudio" -- enable Synth:hasHardwareClock() == true

            local SR = 44100
            local blockF = 256
            -- 16th notes across 2 bars (32 steps @ 120 BPM; exact gap = 5512.5 samples)
            local trk = L.tracks[1]
            trk.events = {}
            for step = 0, 31 do
                trk.events[#trk.events + 1] = { tick = step * 120, len = 0, semis = 0, vel = 0.9, action = "B" }
            end

            for _, fps in ipairs({ 50, 60, 144 }) do
                L.bpm = 120
                L.bars = 2
                L.playing = true
                L:resetPlayhead()
                L.lastAudioSample = BN:getSamplePos()

                local stamps = {}
                local wallSec = 0.0
                local renderedSec = 0.0
                local dt = 1.0 / fps
                local totalFrames = math.floor(3.0 * fps)

                for _ = 1, totalFrames do
                    wallSec = wallSec + dt
                    -- Advance hardware audio clock in discrete 256-sample blocks
                    while renderedSec + (blockF / SR) <= wallSec + 1e-9 do
                        BN:render(nil, blockF)
                        renderedSec = renderedSec + (blockF / SR)
                    end
                    local curNow = BN:getSamplePos()
                    L:update(dt, function(kind)
                        if kind == "on" then
                            local at = S._eventSample
                            H.truthy(at > curNow,
                                string.format("%d fps: scheduled sample %d must be > curSample %d", fps, at, curNow))
                            stamps[#stamps + 1] = at
                        end
                    end)
                end

                H.truthy(#stamps >= 22, fps .. " fps: fired >= 22 consecutive 16th notes (got " .. #stamps .. ")")
                -- Every individual 16th-note gap must be exact (5512.5 -> 5512 or 5513, max error <= 1 sample!)
                -- and cumulative drift over 20+ notes must stay <= 1 sample!
                local first = stamps[1]
                for i = 2, #stamps do
                    local expectedCum = first + math.floor((i - 1) * 5512.5 + 0.5)
                    local cumErr = math.abs(stamps[i] - expectedCum)
                    H.truthy(cumErr <= 1,
                        string.format("%d fps note #%d cumulative sample drift %d > 1 (got %d vs %d)",
                            fps, i, cumErr, stamps[i], expectedCum))
                end
            end

            -- Also test irregular frame jitter + bursty 512-sample Shim A updates (10..24 ms frames)
            L.bpm = 120
            L.bars = 2
            L.playing = true
            L:resetPlayhead()
            L.lastAudioSample = BN:getSamplePos()
            local jitterDts = { 0.011, 0.023, 0.014, 0.021, 0.016, 0.019, 0.012, 0.024 }
            local jStamps = {}
            local wallSec, renderedSec = 0.0, 0.0
            for f = 1, 180 do
                local dt = jitterDts[((f - 1) % #jitterDts) + 1]
                wallSec = wallSec + dt
                -- Render in bursty 512-sample (2-block) chunks
                while renderedSec + (512 / SR) <= wallSec + 1e-9 do
                    BN:render(nil, 256)
                    BN:render(nil, 256)
                    renderedSec = renderedSec + (512 / SR)
                end
                L:update(dt, function(kind)
                    if kind == "on" then jStamps[#jStamps + 1] = S._eventSample end
                end)
            end
            H.truthy(#jStamps >= 22, "jittery Shim A burst test fired >= 22 notes (got " .. #jStamps .. ")")
            for i = 2, #jStamps do
                local expectedCum = jStamps[1] + math.floor((i - 1) * 5512.5 + 0.5)
                local cumErr = math.abs(jStamps[i] - expectedCum)
                H.truthy(cumErr <= 1,
                    string.format("jittery burst note #%d cumulative drift %d > 1", i, cumErr))
            end

            BN._shimActive = prevShim
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "Phase N2: stopping / immediate noteOff cancels pending noteOn & cancelFuture preserves noteOffs", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N2 stop & cancelFuture stuck-note guards") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 46 }), "native init")
            local trk = L.tracks[1]

            -- Repro 2: noteOn scheduled 900 samples ahead, then immediate v:noteOff() (stop/mute/erase)
            local now = BN:getSamplePos()
            local vPending
            S:withTimestamp(now + 900, function()
                vPending = S:noteOn("pad_warm", 0, 0.9, { track = trk })
            end)
            H.truthy(vPending, "pending noteOn returned voice")
            BN:render(nil, 256) -- drain into pending[] (still before now+900)
            vPending:noteOff()  -- immediate noteOff while noteOn is still pending
            for _ = 1, 520 do BN:render(nil, 256) end -- ~3.0 s
            H.eq(BN:getDiagnostics().activeVoices, 0, "immediate noteOff cancelled pending pad_warm (0 stuck voices)")

            -- Also verify Looper:setPlaying(false) cancels pending future notes
            now = BN:getSamplePos()
            S:withTimestamp(now + 900, function()
                S:noteOn("pad_warm", 4, 0.9, { track = trk })
            end)
            BN:render(nil, 256)
            L:setPlaying(false)
            for _ = 1, 520 do BN:render(nil, 256) end -- ~3.0 s
            H.eq(BN:getDiagnostics().activeVoices, 0, "Looper:setPlaying(false) cancelled pending future noteOn")

            -- Repro 3: noteOn @ now+100, noteOff @ now+5000, cancelFuture(now+2000) -> noteOff preserved!
            now = BN:getSamplePos()
            local vGated
            S:withTimestamp(now + 100, function()
                vGated = S:noteOn("pad_warm", 0, 0.9, { track = trk, release = 0.02 })
            end)
            S:withTimestamp(now + 5000, function()
                vGated:noteOff()
            end)
            S:cancelFuture(now + 2000)
            for _ = 1, 520 do BN:render(nil, 256) end -- ~3.0 s
            H.eq(BN:getDiagnostics().activeVoices, 0, "cancelFuture preserved scheduled noteOff (0 stuck voices)")
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    -- ------------------------------------------------------------------
    -- Phase N3: Full 5-topology synth pool + 40 hybrid drums coverage
    -- ------------------------------------------------------------------
    { "Phase N3: all 34 patches, 40 drums, 7 breaks are v2=done and all 5 topologies + acoustic break drums render cleanly", function()
        local Catalog = require("src.synth.catalog")
        local Breaks  = require("src.breaks")
        for _, p in ipairs(Catalog.PATCHES) do
            H.eq(p.v2, "done", "patch " .. p.id .. " marked v2=done")
        end
        for _, d in ipairs(Catalog.DRUMS) do
            H.eq(d.v2, "done", "drum " .. d.id .. " marked v2=done")
        end
        for _, b in ipairs(Breaks.LIST) do
            H.eq(b.v2, "done", "break " .. b.id .. " marked v2=done")
        end

        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N3 5-topology & acoustic break drum sweep") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 909 }), "native init")
            H.eq(BN:getDiagnostics().patchCount, #Catalog.PATCHES, "native lib patch count matches catalog (" .. #Catalog.PATCHES .. ")")
            local trk = L.tracks[1]
            local ffi = require("ffi")
            local buf = ffi.new("float[?]", 256 * 2)

            local function renderPeak(blocks)
                local pk = 0.0
                for _ = 1, blocks do
                    BN:render(buf, 256)
                    for i = 0, 511 do
                        local x = buf[i]
                        H.truthy(x == x and math.abs(x) < 1e9, "sample finite")
                        if math.abs(x) > pk then pk = math.abs(x) end
                    end
                end
                return pk
            end

            -- Representative patches across all 5 C topologies (SUB, FM, FORMANT, KS, WAVE) + all 8 Wave 1 patches
            local topoPatches = { "bass_reese", "bass_hoover", "bass_acid", "bass_fm",
                                  "lead_brass", "lead_muted", "lead_organ", "lead_flute",
                                  "pad_choir", "pad_shimmer", "harp", "pluck_nylon",
                                  "pluck_guitar", "pluck_kalimba", "pluck_stab", "odd_reverse", "odd_wave" }
            local seenWaveHash = {}
            for _, pid in ipairs(topoPatches) do
                BN:init(S, { headless = true, seed = 909 })
                local v = S:noteOn(pid, 0, 0.85, { track = trk, bright = 0.55, move = 0.35 })
                H.truthy(v, "noteOn " .. pid)
                local pk = 0.0
                local h = 2166136261
                for _ = 1, 150 do
                    BN:render(buf, 256)
                    for i = 0, 511 do
                        local x = buf[i]
                        H.truthy(x == x and math.abs(x) < 1e9, "sample finite")
                        if math.abs(x) > pk then pk = math.abs(x) end
                        h = (h * 31 + math.floor(x * 32767)) % 2147483647
                    end
                end
                H.truthy(pk > 0.02 and pk <= 1.0, pid .. " audible & <= 1.0 (pk=" .. pk .. ")")
                H.eq(seenWaveHash[h], nil, pid .. " has unique waveform (does not collide with " .. tostring(seenWaveHash[h]) .. ")")
                seenWaveHash[h] = pid
                v:noteOff(0.03)
                renderPeak(120)
                H.eq(BN:getDiagnostics().activeVoices, 0, pid .. " released to 0 active voices")
            end

            -- Acoustic break drums + hat_acoustic choking hat_half
            for _, did in ipairs({ "kick_funk", "snare_funk", "cym_ride_ac", "cym_bell", "fx_revcym" }) do
                S:trigger(did, 0, 0.9, 1.0, nil, 0.8, trk, 0.85)
                local pk = renderPeak(210)
                H.truthy(pk > 0.02 and pk <= 1.0, did .. " audible & <= 1.0 (pk=" .. pk .. ")")
                renderPeak(80)
                H.eq(BN:getDiagnostics().activeVoices, 0, did .. " finished cleanly")
            end

            S:trigger("hat_half", 0, 0.9, 1.0, nil, 0.8, trk, 0.85)
            renderPeak(4)
            S:trigger("hat_acoustic", 0, 0.9, 1.0, nil, 0.8, trk, 0.85)
            renderPeak(32)
            H.eq(BN:getDiagnostics().activeVoices, 0, "hat_acoustic choked hat_half cleanly")
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    -- ------------------------------------------------------------------
    -- Phase N4: All 10 per-track FX, stereo pan, master live FX & panic reset
    -- ------------------------------------------------------------------
    { "Phase N4: all 10 track FX slots, stereo pan, master live FX, limiter meters & panic reset work end-to-end", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Phase N4 10-FX rack & master bus") then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 404 }), "native init")
            local trk = L.tracks[1]
            local ffi = require("ffi")
            local buf = ffi.new("float[?]", 256 * 2)

            -- Configure 4-slot stacks covering all 10 FX via real Looper track.fx shape
            local fxStacks = {
                { X = "tone",  Y = "drive",  A = "chorus", B = "space" },
                { X = "hpf",   Y = "punch",  A = "flange", B = "echo"  },
                { X = "radio", Y = "ring",   A = "echo",   B = "space" },
            }
            for idx, stack in ipairs(fxStacks) do
                trk.fx.slots = stack
                trk.fx.on = {}
                for _, id in pairs(stack) do
                    trk.fx.on[id] = true
                    trk.fx[id] = 0.65
                end
                S:configureTrackFx(trk)
                local v = S:noteOn("bass_saw", 0, 0.85, { track = trk, bright = 0.7 })
                local pk, side = 0.0, 0.0
                for _ = 1, 45 do
                    BN:render(buf, 256)
                    for n = 0, 255 do
                        local l, r = buf[n * 2], buf[n * 2 + 1]
                        H.truthy(l == l and r == r and math.abs(l) < 10 and math.abs(r) < 10, "finite")
                        if math.abs(l) > pk then pk = math.abs(l) end
                        if math.abs(r) > pk then pk = math.abs(r) end
                        if math.abs(l - r) > side then side = math.abs(l - r) end
                    end
                end
                H.truthy(pk > 0.02 and pk <= 1.0, "FX stack #" .. idx .. " audible & within ceiling")
                H.truthy(side > 0.005, "FX stack #" .. idx .. " produces real stereo spread")
                v:noteOff(0.02)
                for _ = 1, 10 do BN:render(buf, 256) end
            end

            -- Master live FX + telemetry/limiterGr meter readback
            S:setLiveFx(false, false, true, true)
            S:syncState(L)
            local vHot = S:noteOn("lead_supersaw", 0, 1.0, { track = trk, bright = 1.0 })
            for _ = 1, 20 do BN:render(buf, 256) end
            S:update(1 / 60)
            H.truthy(S.meters.master.level > 0.01, "master meter level populated")
            H.truthy(type(S.meters.master.limiterGr) == "number", "master meter exposes limiterGr")
            vHot:noteOff(0.02)

            -- Panic resets all voices, mod buffers, echo, reverb, and master FX immediately
            S:panic()
            BN:render(buf, 256)
            local pAfter = 0.0
            for i = 0, 511 do
                if math.abs(buf[i]) > pAfter then pAfter = math.abs(buf[i]) end
            end
            H.eq(pAfter, 0.0, "Synth:panic() zeroes all FX/echo/reverb tails cleanly")
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    -- ------------------------------------------------------------------
    -- N2b-N4 review hardening: HEAVY bench, initMs, idleMs, nanResets telemetry
    -- ------------------------------------------------------------------
    { "AUDIO BENCH runs HEAVY scene, reports initMs/idleMs/nanResets, and draws cleanly", function()
        local M = H.loadMain()
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "heavy audio bench & diagnostics") then return end

        local S = M.Synth
        local res = S:runAudioBench(0.25, 256, "heavy")
        H.truthy(res and res.ok, "heavy bench ok")
        H.eq(res.scene, "heavy", "scene is heavy")
        H.eq(res.gatePct, 50.0, "heavy gate is 50%")
        H.eq(res.nanResets, 0, "heavy bench has 0 nan_resets")
        H.truthy(type(res.initMs) == "number" and res.initMs >= 0, "initMs reported")
        H.truthy(type(res.idleMs) == "number" and res.idleMs >= 0, "idleMs reported")
        H.truthy(res.peakL > 0.1 and res.peakL <= 0.968, "heavy bench peak valid & limited")
        H.truthy(res.pass, "heavy bench passes")

        local diag = S:getAudioDiagnostics()
        H.eq(diag.nanResets, 0, "diagnostics exposes nanResets")
        H.truthy(type(diag.initMs) == "number", "diagnostics exposes initMs")

        local Menu = require("src.menu")
        local Chrome = require("src.ui.chrome")
        Menu:openMenu()
        Menu.waitRelease = false
        Menu:openBench(256, "heavy")
        H.eq(Menu.page, "BENCH", "on BENCH page")
        H.eq(Menu.benchScene, "heavy", "heavy scene active")
        Chrome:draw()
        H.tap("L1")
        H.eq(Menu.benchBlock, 128, "L1 toggled block to 128f")
        Chrome:draw()
        H.tap("B")
        H.eq(Menu.benchScene, "typical", "B ran typical scene")
        Chrome:draw()
    end },

    { "Wave 2 FX (16 pedals, multi-filter) and CUSTOM patch render cleanly via BackendNative", function()
        local M = H.fresh({ realSynth = true })
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Wave 2 FX & CUSTOM patch") then return end

        local ffi = require("ffi")
        local S, L = M.Synth, M.Looper
        S:selectBackend("native")
        local ok, err = pcall(function()
            H.truthy(BN:init(S, { headless = true, seed = 123 }), "headless init")
            local buf = ffi.new("float[?]", 256 * 2)
            local trk = L.tracks[3]
            trk.fx.slots = { X = "hpf", Y = "tone", A = "phaser", B = "shimmer" }
            trk.fx.on = { hpf = true, tone = true, phaser = true, shimmer = true }
            trk.fx.hpf = 0.25; trk.fx.tone = 0.35; trk.fx.phaser = 0.65; trk.fx.shimmer = 0.70
            trk.fx.params = { phaser = { 0.75, 0.60 }, shimmer = { 0.75, 0.70 } }
            trk.custom.wave = 4
            trk.custom.cutoff = 0.75
            trk.custom.lfo_depth = 0.40
            S:configureTrackFx(trk)
            local v = S:noteOn("custom_1", 0, 0.9, { track = trk, bright = 0.7 })
            local pk = 0.0
            for _ = 1, 20 do
                BN:render(buf, 256)
                H.truthy(isFinite(buf, 256), "Wave 2 FX + CUSTOM finite")
                local p = peakOf(buf, 256)
                if p > pk then pk = p end
            end
            H.truthy(pk > 0.02 and pk <= 1.0, "Wave 2 FX + CUSTOM audible & limited")
            v:noteOff(0.02)
        end)
        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "Android internal lib path resolves /data/user/<uid>/<pkg>/files when externalstorage=true", function()
        local BN = require("src.synth.backend_native")
        local fakeFs = {
            getSaveDirectory    = function() return "/storage/emulated/10/Android/data/org.love2d.android/files/save/pockimusi" end,
            getAppdataDirectory = function() return "/storage/emulated/10/Android/data/org.love2d.android/files" end,
        }
        local dirs = BN._androidInternalDirs(fakeFs)
        H.truthy(#dirs >= 2, "resolved internal Android directories")
        H.eq(dirs[1], "/data/user/10/org.love2d.android/files", "user 10 internal files dir first")
        H.eq(dirs[2], "/data/user/10/org.love2d.android/cache", "user 10 internal cache fallback")
    end },

    { "CUSTOM synth Track Page preview reflects live WAVE changes immediately", function()
        local M = H.fresh({ realSynth = true })
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "CUSTOM preview wave change") then return end

        local ffi = require("ffi")
        local S, L = M.Synth, M.Looper
        local Patches = require("src.instruments.patches")
        S:selectBackend("native")
        local ok, err = pcall(function()
            H.truthy(BN:init(S, { headless = true, seed = 42 }), "headless init")
            L.activeTrack = 3
            local trk = L.tracks[3]
            local def = M.Instruments:getDefinition(trk.instrumentId)
            trk.state.patch = "custom_1"
            trk.custom.wave = 0 -- SAW
            S:syncCustomPatch(3, trk.custom)

            local function capturePreview()
                S:panic()
                BN:render(nil, 128)
                Patches.preview(def, trk.state, 0, 0.9, nil, 0.3)
                local out = {}
                local buf = ffi.new("float[?]", 256 * 2)
                for b = 1, 8 do
                    BN:render(buf, 256)
                    for i = 0, 511 do out[#out + 1] = buf[i] end
                end
                return out
            end

            local sawBuf = capturePreview()
            L:adjustTrackCustomParam(3, "wave", 3) -- SINE
            local sineBuf = capturePreview()

            local diff = 0
            for i = 1, #sawBuf do
                local d = math.abs(sawBuf[i] - sineBuf[i])
                if d > diff then diff = d end
            end
            H.truthy(diff > 0.05, "CUSTOM preview audibly changes from SAW to SINE (diff=" .. diff .. ")")
        end)
        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "muted track silences recorded playback while allowing live play through its DSP bus", function()
        local M = H.fresh({ realSynth = true })
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "muted track live play") then return end

        local ffi = require("ffi")
        local S, L = M.Synth, M.Looper
        S:selectBackend("native")
        local ok, err = pcall(function()
            H.truthy(BN:init(S, { headless = true, seed = 77 }), "headless init")
            L.activeTrack = 3
            local trk = L.tracks[3]
            local def = M.Instruments:getDefinition(trk.instrumentId)
            -- Mute track 3 and push mix state into the native engine
            trk.muted = true
            S:update(0.016, L)

            local buf = ffi.new("float[?]", 256 * 2)
            local function measurePeak(blocks)
                local pk = 0
                for _ = 1, blocks do
                    BN:render(buf, 256)
                    for i = 0, 511 do
                        local a = math.abs(buf[i])
                        if a > pk then pk = a end
                    end
                end
                return pk
            end

            -- Recorded playback on muted track produces silence
            L:recordEvent(3, { action = "B", degree = 1, octave = 0, semis = 0, vel = 0.9, len = 240 })
            L:setNoteHandler(function(kind, ev, track)
                M.Instruments:handleLooperNote(kind, ev, track)
            end)
            L:resetPlayhead()
            L:update(0.1)
            local recPk = measurePeak(8)
            H.near(recPk, 0.0, "muted track recorded loop stays silent", 1e-4)

            -- Live play on the muted track's instrument sounds through its track bus
            local h = M.Instruments:holdNote(trk, { action = "B", degree = 1, octave = 0, semis = 0, vel = 0.9 })
            local livePk = measurePeak(12)
            h:release()
            H.truthy(livePk > 0.05, "live play over muted track is audible (peak=" .. livePk .. ")")

            -- Patch preview on the muted track also routes through the track bus
            S:panic()
            BN:render(nil, 256)
            local Patches = require("src.instruments.patches")
            Patches.preview(def, trk.state, 0, 0.9, nil, 0.2)
            local prevPk = measurePeak(12)
            H.truthy(prevPk > 0.05, "preview on muted track is audible (peak=" .. prevPk .. ")")
        end)
        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },
    -- ------------------------------------------------------------------
    -- Drum bank cache: rendered once per library build, then loaded
    -- ------------------------------------------------------------------
    { "drum bank: saved under the library's fingerprint, loaded on the next launch, same engine and same sound", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "drum bank cache") then return end
        local Cache = require("src.synth.drum_bank_cache")
        local ffi = require("src.synth.native_loader").ffi
        local SR = M.Config.SAMPLE_RATE

        local function bankFiles()
            local n = 0
            for name in pairs(H.files) do
                if name:find(Cache.FILE, 1, true) then n = n + 1 end
            end
            return n
        end
        -- every drum, some twice in a row (round-robin variants), into one string
        local function drumRun()
            local parts = {}
            for i, item in ipairs(S.drumCatalog) do
                S:trigger(item.id, 0, 0.9, 1.0, nil, 0.8, L.tracks[1 + i % 4], 1.0)
                if i % 3 == 0 then S:trigger(item.id, 0, 0.7, 1.0, nil, 0.8, L.tracks[1], 1.0) end
                local buf = BN:render(nil, 256)
                parts[#parts + 1] = ffi.string(buf, 256 * 2 * 4)
            end
            for _ = 1, 40 do parts[#parts + 1] = ffi.string(BN:render(nil, 256), 256 * 2 * 4) end
            return table.concat(parts)
        end
        local function boot()
            Cache.clearDonor()   -- a fresh launch has no live engine to copy from
            H.truthy(BN:init(S, { headless = true, seed = 21 }), "native init")
            return ffi.string(BN._eng, BN._memBytes)
        end

        local ok, err = pcall(function()
            S:selectBackend("native")

            -- A dev library (no manifest fingerprint) renders and saves nothing
            Cache.forceTag = nil
            local memDev = boot()
            H.eq(BN._bankSource, "render", "dev library renders the bank")
            H.eq(bankFiles(), 0, "dev library saves no bank")

            -- First launch of a release build: rendered, then saved
            Cache.forceTag = "201234:0123456789abcdef"
            local mem1 = boot()
            H.eq(BN._bankSource, "render", "first launch renders the bank")
            H.truthy(BN._bankSaved, "first launch saves the bank")
            local key = Cache.key(SR)
            local saved = H.files[key.path]
            H.truthy(saved and saved:sub(1, #key.header) == key.header, "saved with its header")
            H.truthy(#saved > 500000, "the whole bank is saved (" .. tostring(saved and #saved) .. " bytes)")
            H.truthy(mem1 == memDev, "same engine either way")
            local snd1 = drumRun()

            -- Next launch: loaded, not rendered or saved again
            local mem2 = boot()
            H.eq(BN._bankSource, "disk", "next launch loads the saved bank")
            H.falsy(BN._bankSaved, "a loaded bank is not saved again")
            H.truthy(mem2 == mem1, "loaded engine is byte-identical to a rendered one")
            H.truthy(drumRun() == snd1, "loaded bank sounds identical, sample for sample")

            -- A damaged file is refused, rendered over and saved fresh
            local mid = #key.header + math.floor((#saved - #key.header) / 2)
            H.files[key.path] = saved:sub(1, mid - 1)
                .. string.char((saved:byte(mid) + 1) % 256) .. saved:sub(mid + 1)
            boot()
            H.eq(BN._bankSource, "render", "damaged bank is refused")
            H.truthy(H.files[key.path] == saved, "and saved again intact")

            H.files[key.path] = saved:sub(1, #saved - 100)
            boot()
            H.eq(BN._bankSource, "render", "truncated bank is refused")

            -- Another library build (new fingerprint) never uses the old file
            Cache.forceTag = "201234:fedcba9876543210"
            H.files[Cache.key(SR).path] = saved
            boot()
            H.eq(BN._bankSource, "render", "another build ignores the old bank")
            H.truthy(H.files[Cache.key(SR).path]:sub(1, #Cache.key(SR).header) == Cache.key(SR).header,
                "and saves its own")

            -- A full disk only means the next launch renders again
            Cache.forceTag = "201234:00000000000000aa"
            H.diskFull = true
            boot()
            H.eq(BN._bankSource, "render", "rendered")
            H.falsy(BN._bankSaved, "nothing saved on a full disk")
            H.diskFull = false

            -- A library without the bank functions just renders
            local staleLib = setmetatable({}, { __index = function(_, k) error("undefined symbol: " .. k) end })
            H.eq(Cache.prefill(staleLib, nil, SR, { disk = true }), "render", "older library renders as before")
            H.falsy(Cache.save(staleLib, nil, SR), "older library saves nothing")
        end)
        Cache.forceTag = nil
        H.diskFull = false
        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "drum bank: WAV export and sound check engines copy the live engine's bank", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "drum bank copy") then return end
        local Cache = require("src.synth.drum_bank_cache")
        local ffi = require("src.synth.native_loader").ffi

        local ok, err = pcall(function()
            Cache.forceTag = nil
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 3 }), "native init")

            local _, eng = BN.createOfflineEngine(1337)
            H.eq(Cache.lastSource, "copy", "offline engine copies the live bank")
            local copied = ffi.string(eng, BN._memBytes)

            Cache.clearDonor()
            local _, eng2 = BN.createOfflineEngine(1337)
            H.eq(Cache.lastSource, "render", "without a live engine it renders")
            H.truthy(ffi.string(eng2, BN._memBytes) == copied, "copied engine is byte-identical to a rendered one")

            local ob = BN.newOfflineBackend(77)
            H.truthy(ob and ob._eng ~= nil, "offline backend still builds")
        end)
        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "native backend: the sound device opens in the background, with a fallback if it fails", function()
        local BN = require("src.synth.backend_native")
        local state = { status = 0, calls = {} }
        local lib = {
            pocki_host_start_async = function() state.calls[#state.calls + 1] = "async"; return 1 end,
            pocki_host_start_status = function() return state.status end,
            pocki_host_open_ms = function() return 280 end,
            pocki_host_start = function() state.calls[#state.calls + 1] = "sync"; return 1 end,
        }
        local b = setmetatable({ _lib = lib, _eng = {}, _shimActive = "none" }, { __index = BN })
        local realPrint, realAudio, lines = print, love.audio, {}
        print = function(s) lines[#lines + 1] = s end
        local ok, err = pcall(function()
            H.truthy(b:_startMiniaudioShim(256, true), "taken")
            H.eq(state.calls[1], "async", "opened on the helper thread")
            H.eq(b._shimActive, "miniaudio", "the clock is the device's from now on")
            H.truthy(b:hasHardwareClock(), "the looper waits for it")
            b:_checkOpening({})
            H.truthy(b._opening, "still opening")
            state.status = 1
            b:_checkOpening({})
            H.falsy(b._opening, "done")
            H.eq(b.openMs, 280)
            H.truthy(lines[#lines]:find("sound device open: 280 ms", 1, true), "logged: " .. tostring(lines[#lines]))

            -- it failed, and there is no OpenAL to fall back on
            love.audio = nil
            state.status = 0
            H.truthy(b:_startMiniaudioShim(256, true))
            state.status = -1
            local facade = {}
            b:_checkOpening(facade)
            H.eq(b._shimActive, "none", "no sound device")
            H.truthy(facade.bootWarning, "says so on screen")
            H.falsy(b:hasHardwareClock(), "the looper runs on its own clock again")

            -- an older library (no async start): it opens straight away
            lib.pocki_host_start_async = nil
            state.calls = {}
            H.truthy(b:_startMiniaudioShim(256, true))
            H.eq(state.calls[1], "sync")
            H.falsy(b._opening)
        end)
        print, love.audio = realPrint, realAudio
        b._opening = nil
        if not ok then error(err, 0) end
    end },

    { "native loader: unpacked directory uses on-disk library directly without copying to save dir", function()
        H.fresh()
        local origLoader = package.loaded["src.synth.native_loader"]
        local origIoOpen = io.open
        local origSystem = love.system
        local origFs = love.filesystem

        local ok, err = pcall(function()
            package.loaded["src.synth.native_loader"] = nil
            local NL = require("src.synth.native_loader")
            local target, name = NL.detectPlatform()
            local arcPath = "libs/" .. target .. "/" .. name
            local tag = "516968:628431ddf48e2bef"
            local directPath = "/usr/share/pockimusi/" .. arcPath

            local writes = {}
            local fakeSrc = "/usr/share/pockimusi"
            local fakeFused = false
            local store = {
                [arcPath] = "FAKE_ELF_BYTES",
                ["libs/manifest.txt"] = arcPath .. "=" .. tag .. "\n",
            }
            love.filesystem = {
                getInfo = function(p) return store[p] and { type = "file", size = #store[p] } or nil end,
                read = function(p) return store[p] end,
                write = function(p, data) writes[#writes + 1] = p; store[p] = data; return true end,
                createDirectory = function() return true end,
                getSaveDirectory = function() return "/fake/save" end,
                getSource = function() return fakeSrc end,
                isFused = function() return fakeFused end,
            }
            io.open = function(p, mode)
                if p == directPath then
                    return { close = function() end }
                end
                return origIoOpen(p, mode)
            end

            -- 1. Unpacked directory: loads directly without writing to save dir, preserving manifestTag
            local p1 = NL._extractEmbeddedLib()
            H.eq(p1, directPath, "unpacked dir returns direct on-disk path")
            H.eq(#writes, 0, "unpacked dir does not copy library to save dir")
            local embPath, embTag = NL._getEmbeddedInfo()
            H.eq(embPath, directPath, "embeddedPath set to direct path")
            H.eq(embTag, tag, "manifestTag preserved for drum_bank_cache")

            -- 2. .love archive: extracts to save dir
            fakeSrc = "/mnt/POCKIMUSI/Pockimusi.love"
            local p2 = NL._extractEmbeddedLib()
            H.eq(p2, "/fake/save/native_libs/" .. target .. "/" .. name, ".love extracts to save dir")
            H.truthy(#writes > 0, ".love wrote extracted library")
            local embPath2, embTag2 = NL._getEmbeddedInfo()
            H.eq(embPath2, p2, "embeddedPath set to extracted path")
            H.eq(embTag2, tag, "manifestTag preserved after extraction")

            -- 3. Fused executable: ignores direct path and extracts to save dir
            writes = {}
            store["native_libs/" .. target .. "/" .. name] = nil
            store["native_libs/" .. target .. "/" .. name .. ".tag"] = nil
            fakeSrc = "/usr/share/pockimusi"
            fakeFused = true
            local p3 = NL._extractEmbeddedLib()
            H.eq(p3, "/fake/save/native_libs/" .. target .. "/" .. name, "fused binary extracts to save dir")
            H.truthy(#writes > 0, "fused binary wrote extracted library")

            -- 4. Android target never takes the direct unpacked path
            writes = {}
            fakeFused = false
            love.system = { getOS = function() return "Android" end }
            local aTarget, aName = NL.detectPlatform()
            local aArc = "libs/" .. aTarget .. "/" .. aName
            local aDirect = "/usr/share/pockimusi/" .. aArc
            store[aArc] = "FAKE_ANDROID_ELF"
            store["libs/manifest.txt"] = aArc .. "=" .. tag .. "\n"
            io.open = function(p, mode)
                if p == aDirect then return { close = function() end } end
                if p:match("^/data/") then return nil end
                return origIoOpen(p, mode)
            end
            local p4 = NL._extractEmbeddedLib()
            H.truthy(p4 ~= aDirect, "Android skips direct unpacked path")
        end)

        io.open = origIoOpen
        love.system = origSystem
        love.filesystem = origFs
        package.loaded["src.synth.native_loader"] = origLoader
        if not ok then error(err, 0) end
    end },
}
