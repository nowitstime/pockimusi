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
    { "Display persists audio_engine and audio_shim in display.txt", function()
        local M = H.fresh()
        local Display = require("src.ui.display")
        local Chrome  = require("src.ui.chrome")
        Chrome:init()
        Display:init(Chrome)

        H.eq(Display.audioEngine, "LOVE", "default audio engine is LOVE")
        H.eq(Display.audioShim, "MINIAUDIO", "default audio shim is MINIAUDIO on desktop/Linux")

        local msg1 = Display:cycleAudioEngine()
        H.truthy(msg1:find("V2 NATIVE", 1, true), "engine toggle announces V2 NATIVE")
        H.eq(Display.audioEngine, "NATIVE", "engine switched to NATIVE")

        local msg2 = Display:cycleAudioShim()
        H.truthy(msg2:find("QUEUEABLE", 1, true), "shim toggle announces QUEUEABLE")
        H.eq(Display.audioShim, "QUEUEABLE", "shim switched to QUEUEABLE")

        -- Reset in-memory fields and reload from mock love.filesystem
        Display.audioEngine = "LOVE"
        Display.audioShim   = "MINIAUDIO"
        Display:load()
        H.eq(Display.audioEngine, "NATIVE", "audio_engine reloaded from display.txt")
        H.eq(Display.audioShim, "QUEUEABLE", "audio_shim reloaded from display.txt")
    end },

    { "Menu AUDIO BENCH screen opens, runs benchmark, handles B/Y/X/A, and draws cleanly", function()
        H.loadMain()
        local Menu   = require("src.menu")
        local Chrome = require("src.ui.chrome")
        H.play(0.1)

        -- Open Menu directly and jump to AUDIO_BENCH
        Menu:openMenu()
        Menu.waitRelease = false
        local benchIdx = nil
        for i, item in ipairs(Menu.ITEMS) do
            if item.id == "AUDIO_BENCH" then benchIdx = i; break end
        end
        H.truthy(benchIdx, "AUDIO_BENCH present in Menu.ITEMS")
        Menu.row = benchIdx

        H.tap("B")
        H.eq(Menu.page, "BENCH", "B on AUDIO_BENCH opens BENCH page")
        H.truthy(Menu.benchDiag, "bench diagnostics populated")
        H.truthy(Menu.benchResult, "bench result populated")

        -- Render both PLATE and CLASSIC looks without error
        Chrome:setLook("PLATE")
        Chrome:drawMenu()
        Chrome:setLook("CLASSIC")
        Chrome:drawMenu()

        -- Y runs 128-frame block bench; X fires tap test; A returns to ROOT
        H.tap("Y")
        H.eq(Menu.benchBlock, 128, "Y selects 128-frame block benchmark")
        H.tap("X")
        H.truthy(Menu.message and Menu.message:find("TAP TEST", 1, true), "X triggers tap test")
        H.tap("A")
        H.eq(Menu.page, "ROOT", "A returns to menu root")
    end },

    -- ------------------------------------------------------------------
    -- Full LuaJIT FFI native backend verification (when libpockidsp built)
    -- ------------------------------------------------------------------
    { "BackendNative initializes headless, renders pitched/drum/FX audio, and updates telemetry", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        if not BN.isAvailable() then
            -- Skip FFI execution cleanly when native library hasn't been compiled
            return
        end

        local ok, err = pcall(function()
            local chosen = S:selectBackend("native")
            H.eq(chosen, "native", "explicit native selection activates backend_native")
            H.truthy(S.backend == BN, "Synth.backend references active BackendNative module")
            H.truthy(BN:init(S, { headless = true, seed = 99 }), "headless native init succeeds")

            H.eq(#S.patchOrder, 34, "native backend installs all 34 patches")
            H.eq(#S.drumCatalog, 40, "native backend installs all 40 drums")

            -- Sync mix & track FX
            local trk1 = L.tracks[1]
            local trk2 = L.tracks[2]
            trk2.pump = 4
            trk1.fx = { "tone", "drive", "echo", "space" }
            trk1.fxActive = { tone = true, drive = false, echo = true, space = true }
            trk1.fxAmount = { tone = 0.2, drive = 0.2, echo = 0.4, space = 0.4 }
            S:configureTrackFx(trk1)
            S:syncState(L)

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

            -- On-device benchmark API
            local bench = S:runAudioBench(0.25, 256)
            H.truthy(bench.ok, "runAudioBench succeeded")
            H.truthy(bench.activeVoices >= 24, "benchmark exercised >= 24 voices")
            H.truthy(bench.cpuPct > 0 and bench.cpuPct < 35.0, "benchmark passed <35% gate")
            H.truthy(bench.pass, "bench.pass is true")
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },

    { "NativeVoice implements every public Voice method and runs every instrument without error", function()
        -- 1. Static parity check: every `function Voice:<name>` in voice.lua must exist on NativeVoice
        local vf = assert(io.open("pockimusi/src/synth/voice.lua", "r"))
        local vsrc = vf:read("*a"); vf:close()
        local nf = assert(io.open("pockimusi/src/synth/backend_native.lua", "r"))
        local nsrc = nf:read("*a"); nf:close()
        for method in vsrc:gmatch("function%s+Voice:([%w_]+)") do
            H.truthy(nsrc:find("function NativeVoice:" .. method .. "%(", 1),
                "NativeVoice missing Voice:" .. method)
        end

        -- 2. End-to-end instrument smoke test on backend_native (headless)
        local M = H.loadMain()
        local S = M.Synth
        local BN = require("src.synth.backend_native")
        if not BN.isAvailable() then return end

        local ok, err = pcall(function()
            S:selectBackend("native")
            H.truthy(BN:init(S, { headless = true, seed = 7 }), "native init for instrument sweep")
            local Instruments = M.Instruments
            local Looper = M.Looper
            for _, id in ipairs(Instruments.ORDER) do
                if id ~= "fingers" then
                    Looper:setTrackInstrument(1, id, Instruments)
                    Looper.activeTrack = 1
                    H.hold("B"); H.play(0.15)
                    H.hold("RIGHT"); H.play(0.10)
                    H.release("RIGHT", "B"); H.play(0.15)
                    love.draw()
                end
            end
        end)

        BN:shutdown()
        S:selectBackend("love")
        if not ok then error(err, 0) end
    end },
}
