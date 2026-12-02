-- ============================================================================
-- src/synth/native_bench.lua — On-Device Worst-Case C99 DSP Benchmark Harness
-- ============================================================================

local Config       = require("src.config")
local NativeLoader = require("src.synth.native_loader")

local ffi                = NativeLoader.ffi
local loadNativeLib      = NativeLoader.loadNativeLib
local allocAlignedEngine = NativeLoader.allocAlignedEngine
local math_max           = math.max
local NAN                = 0 / 0

local NativeBench = {}

function NativeBench.runBench(backend, audioSecs, blockFrames, scene)
    local lib, path = loadNativeLib()
    if not lib then
        return {
            ok = false,
            err = "libpockidsp not found",
            libPath = nil,
        }
    end

    audioSecs   = audioSecs or 1.0
    blockFrames = blockFrames or (Config.NATIVE_BLOCK_FRAMES or 256)
    local isHeavy = (scene == "heavy")
    local sr    = Config.SAMPLE_RATE or 44100
    local getTime = love and love.timer and love.timer.getTime

    local sz = tonumber(lib.pocki_mem_size())
    local arena, eng = allocAlignedEngine(sz)

    local ti0 = getTime and getTime() or nil
    local ci0 = os and os.clock and os.clock() or 0
    lib.pocki_init(eng, sr, 42)
    local initElapsed = (ti0 and (getTime() - ti0)) or 0
    if initElapsed <= 0 and os and os.clock then initElapsed = os.clock() - ci0 end
    local initMs = initElapsed * 1000.0

    local buf = ffi.new("float[?]", blockFrames * 2)

    -- Pure idle cost (0 voices, gated FX/reverb/limiter)
    local idleBlocks = math.max(1, math.floor((0.25 * sr) / blockFrames))
    local idleSecs   = (idleBlocks * blockFrames) / sr
    local tid0 = getTime and getTime() or nil
    local cid0 = os and os.clock and os.clock() or 0
    for _ = 1, idleBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local idleElapsed = (tid0 and (getTime() - tid0)) or 0
    if idleElapsed <= 0 and os and os.clock then idleElapsed = os.clock() - cid0 end
    local idleMs = (idleElapsed / idleSecs) * 1000.0

    if isHeavy then
        lib.pocki_bench_setup_heavy(eng)
    else
        lib.pocki_bench_setup(eng)
    end

    local warmBlocks = math.max(1, math.floor((0.2 * sr) / blockFrames))
    for _ = 1, warmBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end

    local totalBlocks = math.max(1, math.floor((audioSecs * sr) / blockFrames))
    local actualSecs  = (totalBlocks * blockFrames) / sr
    local gongPeriod  = math.max(1, math.floor((1.2 * sr) / blockFrames))
    local gongOpts    = isHeavy and ffi.new("PockiNoteOpts") or nil
    if gongOpts then
        gongOpts.attack_sec = 0.01
        gongOpts.release_sec = 0.5
        gongOpts.glide_from = NAN
        gongOpts.glide_rate = 18.0
        gongOpts.bright = 0.70
        gongOpts.move = 0.65
        gongOpts.register_oct = 4
        gongOpts.decay_mod = 1.0
    end
    local gongChord = { 0.0, 4.0, 7.0, 11.0, 14.0, 19.0 }

    local t0 = getTime and getTime() or nil
    local c0 = os and os.clock and os.clock() or 0

    for b = 0, totalBlocks - 1 do
        if (b % 64) == 0 then
            lib.pocki_cmd_drum(eng, 0, 1, 1, 0.0, 0.85, 1.0, 1.0)
        end
        if isHeavy and b > 0 and (b % gongPeriod) == 0 then
            for n = 1, 6 do
                lib.pocki_cmd_note_on(eng, 0, 12 + n, 3, 31, gongChord[n], 0.45, gongOpts)
            end
        end
        lib.pocki_render(eng, buf, blockFrames)
    end
    local elapsed = (t0 and (getTime() - t0)) or 0
    if elapsed <= 0 and os and os.clock then
        elapsed = os.clock() - c0
    end

    local telem = ffi.new("PockiTelemetry")
    lib.pocki_read_telemetry(eng, telem)

    -- Silent-tail denormal & idle-gate check: release all 24 voices, drain 12s, measure 0.5s
    for vid = 1, 24 do
        lib.pocki_cmd_note_off(eng, 0, vid, 0.0)
    end
    local drainBlocks = math.max(1, math.floor((12.0 * sr) / blockFrames))
    for _ = 1, drainBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local silentBlocks = math.max(1, math.floor((0.5 * sr) / blockFrames))
    local silentSecs   = (silentBlocks * blockFrames) / sr
    local ts0 = getTime and getTime() or nil
    local cs0 = os and os.clock and os.clock() or 0
    for _ = 1, silentBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local silentElapsed = (ts0 and (getTime() - ts0)) or 0
    if silentElapsed <= 0 and os and os.clock then
        silentElapsed = os.clock() - cs0
    end
    local silentPeak = 0.0
    for i = 0, blockFrames * 2 - 1 do
        local a = math.abs(buf[i])
        if a > silentPeak then silentPeak = a end
    end
    local _keep = arena[0] -- anchor GC arena until all FFI calls complete
    local _ = _keep

    local cpuPct       = (elapsed / actualSecs) * 100.0
    local renderMs     = (elapsed / actualSecs) * 1000.0
    local silentMs     = (silentElapsed / silentSecs) * 1000.0
    local silentCpuPct = (silentElapsed / silentSecs) * 100.0
    local denormalOk   = (silentMs <= renderMs * 1.25 + 5.0)
    local nanResets    = tonumber(telem.nan_resets) or 0
    local gatePct      = isHeavy and 50.0 or 35.0
    local hostName     = "none"
    if backend._shimActive == "miniaudio" then
        hostName = ffi.string(lib.pocki_host_backend_name())
    elseif backend._shimActive == "queueable" then
        hostName = "OpenAL Queueable"
    end

    return {
        ok           = true,
        scene        = isHeavy and "heavy" or "typical",
        gatePct      = gatePct,
        initMs       = initMs,
        idleMs       = idleMs,
        cpuPct       = cpuPct,
        renderMs     = renderMs,
        silentMs     = silentMs,
        silentCpuPct = silentCpuPct,
        silentPeak   = silentPeak,
        denormalOk   = denormalOk,
        nanResets    = nanResets,
        xRealtime    = actualSecs / math_max(1e-6, elapsed),
        audioSecs    = actualSecs,
        blockFrames  = blockFrames,
        memBytes     = sz,
        activeVoices = tonumber(telem.active_voices),
        peakL        = tonumber(telem.master_peak_l),
        peakR        = tonumber(telem.master_peak_r),
        limiterGr    = tonumber(telem.limiter_gr),
        pass         = (cpuPct < gatePct) and denormalOk and (nanResets == 0),
        libPath      = path,
        shim         = backend._shimActive,
        hostBackend  = hostName,
        xruns        = backend._lastXruns,
        cmdDrops     = backend._lastCmdDrops,
    }
end

-- Allocate an isolated headless PockiEngine for offline rendering (Sound Check, WAV Export)
-- without disturbing any active audio shim or duplicating FFI declarations.

return NativeBench
