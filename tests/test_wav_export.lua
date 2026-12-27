-- Phase N5: Offline deterministic .wav export (Loop & Tail modes, 16/24-bit PCM,
-- isolated PockiEngine, live-session non-interference, and Menu EXPORT LOOP WAV UI).
local H = require("helpers")

local function requireNativeOrSkip(WavExport, label)
    if WavExport.isAvailable() then return true end
    local req = os and os.getenv and os.getenv("POCKIDSP_REQUIRED")
    if req == "1" or req == "true" then
        error("POCKIDSP_REQUIRED=1 but libpockidsp unavailable: " .. tostring(select(2, WavExport.isAvailable())), 0)
    end
    io.write("  SKIP  " .. label .. " (libpockidsp not staged; set POCKIDSP_REQUIRED=1 to fail)\n")
    return false
end

local function readU16LE(s, pos)
    local b0, b1 = s:byte(pos, pos + 1)
    return b0 + b1 * 256
end

local function readU32LE(s, pos)
    local b0, b1, b2, b3 = s:byte(pos, pos + 3)
    return b0 + b1 * 256 + b2 * 65536 + b3 * 16777216
end

local function parseWav(bytes)
    H.truthy(type(bytes) == "string" and #bytes >= 44, "wav has >= 44 bytes")
    local riff       = bytes:sub(1, 4)
    local riffSize   = readU32LE(bytes, 5)
    local wave       = bytes:sub(9, 12)
    local fmtId      = bytes:sub(13, 16)
    local fmtSize    = readU32LE(bytes, 17)
    local audioFmt   = readU16LE(bytes, 21)
    local channels   = readU16LE(bytes, 23)
    local sampleRate = readU32LE(bytes, 25)
    local byteRate   = readU32LE(bytes, 29)
    local blockAlign = readU16LE(bytes, 33)
    local bitDepth   = readU16LE(bytes, 35)
    local dataId     = bytes:sub(37, 40)
    local dataSize   = readU32LE(bytes, 41)

    H.eq(riff, "RIFF", "RIFF magic")
    H.eq(wave, "WAVE", "WAVE magic")
    H.eq(fmtId, "fmt ", "fmt chunk")
    H.eq(fmtSize, 16, "PCM fmt size")
    H.eq(audioFmt, 1, "PCM audio format")
    H.eq(channels, 2, "stereo channels")
    H.eq(sampleRate, 44100, "44.1 kHz sample rate")
    H.eq(blockAlign, channels * (bitDepth / 8), "blockAlign")
    H.eq(byteRate, sampleRate * blockAlign, "byteRate")
    H.eq(dataId, "data", "data chunk")
    H.eq(riffSize, 36 + dataSize, "RIFF chunk size")
    H.eq(#bytes, 44 + dataSize, "exact file size")

    return {
        channels   = channels,
        sampleRate = sampleRate,
        bitDepth   = bitDepth,
        blockAlign = blockAlign,
        dataSize   = dataSize,
        frames     = dataSize / blockAlign,
    }
end

-- Compute peak, L/R RMS, and L-R stereo difference RMS directly from PCM bytes
local function measureWavPcm(bytes, wav, startFrame, endFrame)
    local f0 = startFrame or 0
    local f1 = endFrame or wav.frames
    local bps = wav.bitDepth / 8
    local scale = (wav.bitDepth == 24) and 8388607.0 or 32767.0
    local half  = (wav.bitDepth == 24) and 8388608 or 32768
    local full  = (wav.bitDepth == 24) and 16777216 or 65536
    local peak, sqL, sqR, sqDiff = 0.0, 0.0, 0.0, 0.0
    local count = 0

    for f = f0, f1 - 1 do
        local base = 45 + f * wav.blockAlign
        local ul, ur
        if bps == 3 then
            local a, b, c, d, e, g = bytes:byte(base, base + 5)
            ul = a + b * 256 + c * 65536
            ur = d + e * 256 + g * 65536
        else
            local a, b, c, d = bytes:byte(base, base + 3)
            ul = a + b * 256
            ur = c + d * 256
        end
        if ul >= half then ul = ul - full end
        if ur >= half then ur = ur - full end
        local l, r = ul / scale, ur / scale
        local al, ar = math.abs(l), math.abs(r)
        if al > peak then peak = al end
        if ar > peak then peak = ar end
        sqL = sqL + l * l
        sqR = sqR + r * r
        local diff = l - r
        sqDiff = sqDiff + diff * diff
        count = count + 1
    end
    count = math.max(1, count)
    return {
        peak    = peak,
        rmsL    = math.sqrt(sqL / count),
        rmsR    = math.sqrt(sqR / count),
        diffRms = math.sqrt(sqDiff / count),
    }
end

-- Build a rich 2-bar groove: drums (kick/snare/hat + HUMAN variation + chance),
-- pumping bass with drive, and stereo pad with chorus + echo + space + pump.
local function populateFullGroove(M)
    local L = M.Looper
    local S = M.Synth
    S:init()
    L.bpm = 120
    L.bars = 2
    S:setMasterVolume(0.85)
    local loop = L:getLoopTicks() -- 3840 ticks (4.000 s @ 120 BPM)

    -- Track 1: Drums (kick on 1/3, snare on 2/4, 8th hats, HUMAN variation + chance hit)
    local t1 = L.tracks[1]
    t1.state.variation = "HUMAN"
    t1.events = {}
    for beat = 0, 7 do
        local tick = beat * L.PPQN
        if beat % 2 == 0 then
            t1.events[#t1.events + 1] = { tick = tick, len = 0, action = "B", soundId = "kick_808", vel = 0.95 }
        else
            t1.events[#t1.events + 1] = { tick = tick, len = 0, action = "A", soundId = "snare_tight", vel = 0.85 }
        end
        t1.events[#t1.events + 1] = { tick = tick, len = 0, action = "Y", soundId = "hat_closed", vel = 0.55 }
        t1.events[#t1.events + 1] = {
            tick = tick + L.PPQN / 2, len = 0, action = "Y",
            soundId = "hat_closed", vel = 0.42, chance = 0.7,
        }
    end

    -- Track 3: Bass (held sub/saw notes with DRIVE + HARD pump)
    local t3 = L.tracks[3]
    t3.pump = 4 -- HARD
    t3.fx.on.drive = true
    t3.fx.drive = 0.55
    t3.events = {
        { tick = 0,          len = 900, action = "B", vel = 0.90, degree = 1, octave = 0 },
        { tick = 960,        len = 840, action = "B", vel = 0.85, degree = 1, octave = 0 },
        { tick = 1920,       len = 900, action = "B", vel = 0.88, degree = 4, octave = 0 },
        { tick = 2880,       len = 840, action = "B", vel = 0.85, degree = 5, octave = 0 },
    }

    -- Track 4: Pad (warm stereo chord + ECHO + SPACE + MEDIUM pump)
    local t4 = L.tracks[4]
    t4.pump = 3 -- MEDIUM
    t4.fx.on.echo = true
    t4.fx.echo = 0.55
    t4.fx.on.space = true
    t4.fx.space = 0.65
    t4.events = {
        { tick = 0,    len = 1800, action = "B", vel = 0.80, chord = M.Theory:getChordForDirection("NEUTRAL", false, false) },
        { tick = 1920, len = 1800, action = "B", vel = 0.80, chord = M.Theory:getChordForDirection("UP", false, false) },
    }
    return loop
end

return {
    { "2-bar loop export (drums + bass + pad + echo/reverb + pump): valid WAV, exact frames, stereo, <= -0.3 dBFS, deterministic", function()
        local M = H.fresh({ realSynth = true })
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "wav export 16-bit full groove") then return end

        populateFullGroove(M)
        local Session = require("src.session")
        Session.patternSlot = "A"

        local job1 = WavExport.exportLoopSync({
            mode = "loop",
            bitDepth = 16,
            seed = 0x12345678,
            filename = "exports/test_run1.wav",
            keepBytes = true,
        })
        H.eq(job1.state, "done", "run1 finished: " .. tostring(job1.err))
        H.eq(job1.relPath, "exports/test_run1.wav", "relPath")
        H.truthy(H.files["exports/test_run1.wav"], "wav file written to exports/")
        H.eq(H.files["exports/test_run1.wav"], job1.wavBytes, "stored file matches wavBytes")

        local wav = parseWav(job1.wavBytes)
        H.eq(wav.bitDepth, 16, "16-bit PCM")
        -- 2 bars @ 120 BPM = 8 beats = 4.000 s = exactly 176,400 frames
        H.eq(wav.frames, 176400, "exact expected sample count")
        H.eq(job1.frames, 176400, "job.frames matches")

        local stats = measureWavPcm(job1.wavBytes, wav)
        H.truthy(stats.rmsL > 0.02, "left channel non-silent: " .. tostring(stats.rmsL))
        H.truthy(stats.rmsR > 0.02, "right channel non-silent: " .. tostring(stats.rmsR))
        H.truthy(stats.diffRms > 0.002, "true stereo separation L != R: " .. tostring(stats.diffRms))
        -- Brickwall limiter ceiling is -0.3 dBFS (~0.96605)
        H.truthy(stats.peak <= 0.968, "peak <= -0.3 dBFS: " .. tostring(stats.peak))
        H.truthy(job1.peak <= 0.968, "job.peak <= -0.3 dBFS: " .. tostring(job1.peak))

        -- Determinism check: a second run with the same seed produces byte-identical output
        local job2 = WavExport.exportLoopSync({
            mode = "loop",
            bitDepth = 16,
            seed = 0x12345678,
            filename = "exports/test_run2.wav",
            keepBytes = true,
        })
        H.eq(job2.state, "done", "run2 finished")
        H.eq(job2.bytes, job1.bytes, "identical byte count")
        H.truthy(job2.wavBytes == job1.wavBytes, "WAV output is bit-for-bit deterministic across runs")
    end },

    { "24-bit PCM stereo loop export produces valid 24-bit RIFF/WAVE within limiter ceiling", function()
        local M = H.fresh({ realSynth = true })
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "wav export 24-bit") then return end

        populateFullGroove(M)
        local job = WavExport.exportLoopSync({
            mode = "loop",
            bitDepth = 24,
            filename = "exports/test_24bit.wav",
            keepBytes = true,
        })
        H.eq(job.state, "done", "24-bit export finished: " .. tostring(job.err))
        local wav = parseWav(job.wavBytes)
        H.eq(wav.bitDepth, 24, "24-bit PCM")
        H.eq(wav.blockAlign, 6, "6 bytes per stereo frame")
        H.eq(wav.frames, 176400, "exact expected sample count")

        local stats = measureWavPcm(job.wavBytes, wav)
        H.truthy(stats.rmsL > 0.02 and stats.rmsR > 0.02, "non-silent 24-bit stereo")
        H.truthy(stats.peak <= 0.968, "24-bit peak <= -0.3 dBFS: " .. tostring(stats.peak))
    end },

    { "tail mode captures reverb/echo ring-out and auto-trims dry loops cleanly", function()
        local M = H.fresh({ realSynth = true })
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "wav export tail mode") then return end

        -- 1. Wet loop: heavy reverb + echo rings out past the 2-bar loop end
        populateFullGroove(M)
        local wet = WavExport.exportLoopSync({
            mode = "tail",
            bitDepth = 16,
            tailMaxSec = 2.0,
            filename = "exports/test_wet_tail.wav",
            keepBytes = true,
        })
        H.eq(wet.state, "done", "wet tail finished: " .. tostring(wet.err))
        local wetWav = parseWav(wet.wavBytes)
        H.truthy(wetWav.frames > 176400, "wet tail extends past loop end: " .. tostring(wetWav.frames))
        local tailStats = measureWavPcm(wet.wavBytes, wetWav, 176400, math.min(wetWav.frames, 176400 + 22050))
        H.truthy(tailStats.rmsL > 0.002 or tailStats.rmsR > 0.002, "audible reverb/echo ring-out in tail")

        -- 2. Dry loop: single early kick decays long before tailMaxSec, so auto-trim cuts short
        local M2 = H.fresh({ realSynth = true })
        local WavExport2 = require("src.export.wav")
        M2.Synth:init()
        M2.Looper.bpm = 120
        M2.Looper.bars = 2
        M2.Looper.tracks[1].events = {
            { tick = 0, len = 0, action = "B", soundId = "kick_909", vel = 0.9 },
        }
        local dry = WavExport2.exportLoopSync({
            mode = "tail",
            bitDepth = 16,
            tailMaxSec = 2.5,
            filename = "exports/test_dry_tail.wav",
            keepBytes = true,
        })
        H.eq(dry.state, "done", "dry tail finished")
        local dryWav = parseWav(dry.wavBytes)
        H.truthy(dryWav.frames >= 176400, "dry tail keeps full loop")
        H.truthy(dryWav.frames < 176400 + 22050, "dry loop auto-trimmed well before max tail: " .. tostring(dryWav.frames))
    end },

    { "chunked export uses an isolated PockiEngine and never disturbs live Looper/Synth/Theory state", function()
        local M = H.fresh({ realSynth = true })
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "wav export live isolation") then return end

        local S = M.Synth
        local L = M.Looper
        local T = M.Theory
        local Drums = require("src.instruments.drums")
        local ChordKit = require("src.chordkit")

        S:selectBackend("native")
        S.backend:init(S, { headless = true, seed = 77 })
        -- Populate groove without re-initializing S (keeps native headless shim)
        L.bpm = 120
        L.bars = 2
        S:setMasterVolume(0.85)
        L.tracks[1].events = {
            { tick = 0, len = 0, action = "B", soundId = "kick_808", vel = 0.95 },
            { tick = 960, len = 0, action = "A", soundId = "snare_tight", vel = 0.85 },
        }
        L.tracks[3].events = {
            { tick = 0, len = 900, action = "B", vel = 0.85, degree = 1, octave = 0 },
        }

        -- Put live session into a distinct mid-playback state
        L.tick = 1234.5
        L.prevTick = 1200.0
        L.pass = 3
        L.activeTrack = 3
        L.clickOn = true
        S.clock = 42.25
        S.fxLowPass = true
        T.rootIndex = 5
        local liveBackend = S.backend
        local liveTracks  = L.tracks
        local liveDrumsRng = Drums.random
        local liveChordRng = ChordKit.random

        local job = WavExport.startLoopExport({
            mode = "loop",
            bitDepth = 16,
            budgetSec = 0.004,
            filename = "exports/test_isolated.wav",
        })
        -- Advance fake love.timer slightly on every poll so coroutine genuinely yields across chunks
        local fakeT = H.time
        local origGetTime = love.timer.getTime
        love.timer.getTime = function()
            fakeT = fakeT + 0.0005
            return fakeT
        end
        local steps = 0
        local okLoop, loopErr = pcall(function()
            while job:isRunning() do
                job:step(0.004)
                steps = steps + 1
                -- After EVERY chunk, live singletons must be completely untouched
                H.eq(S.backend, liveBackend, "live backend untouched mid-export")
                H.eq(L.tracks, liveTracks, "live tracks untouched mid-export")
                H.near(L.tick, 1234.5, "live tick untouched mid-export")
                H.eq(L.pass, 3, "live pass untouched mid-export")
                H.eq(L.activeTrack, 3, "live activeTrack untouched mid-export")
                H.eq(L.clickOn, true, "live clickOn untouched mid-export")
                H.near(S.clock, 42.25, "live synth clock untouched mid-export")
                H.eq(S.fxLowPass, true, "live fxLowPass untouched mid-export")
                H.eq(T.rootIndex, 5, "live rootIndex untouched mid-export")
                H.eq(Drums.random, liveDrumsRng, "Drums.random restored")
                H.eq(ChordKit.random, liveChordRng, "ChordKit.random restored")
                if steps > 5000 then error("export did not finish in 5000 steps") end
            end
        end)
        love.timer.getTime = origGetTime
        if not okLoop then error(loopErr, 0) end
        H.truthy(steps > 2, "chunked export yielded across multiple frames: " .. tostring(steps))
        H.eq(job.state, "done", "chunked export completed")
        H.truthy(H.files["exports/test_isolated.wav"], "file written")
    end },

    { "Menu EXPORT LOOP WAV page toggles options, renders chunked progress, draws in PLATE & CLASSIC, handles errors, and supports cancel", function()
        local M = H.loadMain()
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "menu export wav ui") then return end

        local Menu   = require("src.menu")
        local Chrome = require("src.ui.chrome")
        H.play(0.1)

        -- Record a couple of drum hits so the loop is non-empty
        H.tap("L2"); H.tap("B"); H.play(0.25); H.tap("A"); H.tap("L2")

        -- Open Menu (hold SELECT + START)
        H.hold("SELECT", "START"); H.play(0.4)
        H.release("SELECT", "START"); H.play(0.1)
        H.truthy(Menu.open, "menu opened")

        -- Navigate to EXPORT_WAV
        local found = false
        for _ = 1, #Menu.ITEMS do
            if Menu.ITEMS[Menu.row].id == "EXPORT_WAV" then found = true break end
            H.tap("DOWN")
        end
        H.truthy(found, "EXPORT_WAV item exists in Menu.ITEMS")
        H.tap("B")
        H.eq(Menu.page, "EXPORT", "entered EXPORT page")

        -- Draw ready state
        Chrome:draw()

        -- Toggle MODE & BIT DEPTH options
        H.eq(Menu.exportModeIdx, 1, "starts on SEAMLESS LOOP")
        H.tap("RIGHT")
        H.eq(Menu.exportModeIdx, 2, "toggled to LOOP + TAIL")
        H.tap("LEFT")
        H.eq(Menu.exportModeIdx, 1, "back to SEAMLESS LOOP")
        H.tap("DOWN")
        H.eq(Menu.exportRow, 2, "moved to BIT DEPTH row")
        H.tap("RIGHT")
        H.eq(Menu.exportBitIdx, 2, "toggled to 24-BIT")
        H.tap("LEFT")
        H.eq(Menu.exportBitIdx, 1, "back to 16-BIT")

        -- Start export via B with advancing wall-clock timer so export spans multiple frames
        local copiedClip = nil
        love.system = love.system or {}
        love.system.setClipboardText = function(txt) copiedClip = txt end
        love.system.getClipboardText = function() return copiedClip end
        local fakeT = H.time
        local origGetTime = love.timer.getTime
        love.timer.getTime = function()
            fakeT = fakeT + 0.002
            return fakeT
        end
        local okUi, uiErr = pcall(function()
            H.tap("B")
            H.truthy(Menu.exportJob ~= nil and Menu.exportJob:isRunning(), "export job running across frames")
            Chrome:draw()

            local frames = 0
            while Menu.exportJob and Menu.exportJob:isRunning() and frames < 600 do
                H.play(0.016)
                Chrome:draw()
                frames = frames + 1
            end
            H.truthy(frames >= 1, "progress stepped across frames")
            H.eq(Menu.exportJob.state, "done", "menu export completed: " .. tostring(Menu.exportJob.err))
        end)
        love.timer.getTime = origGetTime
        if not okUi then error(uiErr, 0) end
        Chrome:draw()

        local rel = Menu.exportJob.relPath
        H.truthy(rel and rel:match("^exports/pockimusi_.*%.wav$") ~= nil, "expected exports filename: " .. tostring(rel))
        H.truthy(H.files[rel], "exported file exists in filesystem")
        H.truthy(Menu.exportJob.pathCopied == true, "export copies full path to clipboard")
        H.eq(love.system.getClipboardText(), Menu.exportJob.fullPath, "clipboard contains exported full path")
        H.truthy(Menu.exportJob.fullPath:find(rel, 1, true) ~= nil, "fullPath includes relPath")
        local wav = parseWav(H.files[rel])
        H.eq(wav.bitDepth, 16, "menu exported 16-bit wav")

        -- Verify conf.lua enables Android external storage for user-reachable WAV exports
        local confChunk = assert(loadfile("pockimusi/conf.lua"))
        local fakeT = { audio = {}, window = {}, modules = {} }
        local origConf = love.conf
        confChunk()
        love.conf(fakeT)
        love.conf = origConf
        H.eq(fakeT.externalstorage, true, "conf.lua enables t.externalstorage for Android WAV reachability")

        -- Disk-full write error surfaces cleanly without crashing UI
        H.diskFull = true
        Menu:startExport()
        while Menu.exportJob and Menu.exportJob:isRunning() do H.play(0.016) end
        H.diskFull = false
        H.eq(Menu.exportJob.state, "error", "disk full reports error")
        Chrome:draw()

        -- Start another export and cancel it cleanly with A
        Menu:startExport()
        H.truthy(Menu.exportJob:isRunning(), "cancel test export running")
        H.tap("A")
        H.eq(Menu.exportJob.state, "cancelled", "A cancelled running export cleanly")
    end },

    { "wav export: written in pieces across frames; a file that doesn't fit is removed", function()
        local M = H.loadMain()
        local WavExport = require("src.export.wav")
        if not requireNativeOrSkip(WavExport, "wav in pieces") then return end
        local room, writes = math.huge, 0
        love.filesystem.newFile = function(name)
            return {
                open = function() H.files[name] = ""; return true end,
                write = function(_, part)
                    writes = writes + 1
                    if #H.files[name] + #part > room then return false, "disk full" end
                    H.files[name] = H.files[name] .. part
                    return true
                end,
                close = function() return true end,
            }
        end
        local whole = WavExport.exportLoopSync({ writeFile = false, keepBytes = true })
        local job = WavExport.startLoopExport({ filename = "exports/x.wav" })
        local steps = 0
        while job.state == "running" do
            local before = writes
            H.time = H.time + 1
            job:step(0)                                 -- no time left: rest after every piece
            H.truthy(writes - before <= 1, "one piece per frame")
            steps = steps + 1
            H.truthy(steps < 1e5, "ends")
        end
        H.eq(job.state, "done", tostring(job.err))
        H.truthy(writes > 2, "in pieces")
        H.truthy(H.files["exports/x.wav"] == whole.wavBytes, "the same file")
        H.eq(job.bytes, #whole.wavBytes, "size")

        room = 300000
        local failed = WavExport.exportLoopSync({ filename = "exports/y.wav" })
        H.eq(failed.state, "error", "disk full")
        H.eq(H.files["exports/y.wav"], nil, "no partial file left on the card")
    end },
}
