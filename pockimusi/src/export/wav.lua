-- ============================================================================
-- src/export/wav.lua — Phase N5: Offline Deterministic .wav Export
--
-- Renders the current loop (and provides reusable infrastructure for future
-- Song Mode export) using a second, completely isolated headless PockiEngine.
--
-- Design guarantees:
--   • Never disturbs live playback, live PockiEngine, or live FX tails
--   • Works whether the live app is running Audio Engine v1 or v2 (as long as
--     libpockidsp is available)
--   • Deterministic sample-accurate stepping in fixed 128-sample slices with
--     limiter lookahead latency compensation (96 samples) and seeded PRNG
--   • Supports two loop modes:
--       - "loop": 2-pass seamless wrap (Pass 2 written; reverb/echo/pump wrap
--                 cleanly across the loop seam)
--       - "tail": 1 pass + auto-trimmed reverb/echo ring-out tail
--   • Writes standard 44.1 kHz stereo 16-bit or 24-bit PCM RIFF/WAVE files to
--     `exports/pockimusi_<slot>_<timestamp>.wav` inside the save folder
--   • Chunked coroutine stepping (~10 ms/frame) keeps UI responsive with live
--     progress updates and clean cancellation
-- ============================================================================

local Config      = require("src.config")
local Catalog     = require("src.synth.catalog")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Theory      = require("src.theory")
local Harmony     = require("src.harmony")
local Instruments = require("src.instruments")
local Session     = require("src.session")
local Drums       = require("src.instruments.drums")
local ChordKit    = require("src.chordkit")

local okFfi, ffi = pcall(require, "ffi")
local okBit, bit = pcall(require, "bit")

local clamp       = Config.clamp
local math_floor  = math.floor
local math_max    = math.max
local math_min    = math.min
local math_abs    = math.abs
local math_sqrt   = math.sqrt
local math_log    = math.log
local string_char = string.char

local LOG10 = math_log(10.0)
local function log10(x) return math_log(x) / LOG10 end

local WavExport = {
    SLICE_FRAMES        = 128,
    PRE_ROLL_FRAMES     = 1024,      -- ~23.2 ms warm-up so mix/FX ramps settle & baseSample > 0
    LIMITER_LATENCY     = 96,        -- matches POCKI_LIMITER_LOOKAHEAD in native/src/pocki_internal.h
    DEFAULT_BUDGET_SEC  = 0.010,     -- ~10 ms/frame chunk budget for responsive 60 fps UI
    DEFAULT_TAIL_MAX    = 2.5,       -- max ring-out seconds in "tail" mode
    TAIL_SILENCE_THRESH = 0.00025,   -- ~-72 dBFS silence floor for tail auto-trim
    TAIL_HOLD_FRAMES    = 2205,      -- 50 ms of continuous silence before stopping tail
    TAIL_MARGIN_FRAMES  = 441,       -- 10 ms clean margin after last audible sample
    TAIL_FADE_FRAMES    = 882,       -- 20 ms fade-out if tail hits max cap while still audible
    DEFAULT_SEED        = 0x504F434B,
    EXPORT_DIR          = "exports",

    MODES = {
        { id = "loop", label = "SEAMLESS LOOP", desc = "2 PASSES (PASS 2 WRITTEN) - REVERB & ECHO WRAP CLEANLY" },
        { id = "tail", label = "LOOP + TAIL",   desc = "1 PASS + AUTO-TRIMMED REVERB & ECHO RING-OUT" },
    },
    BIT_DEPTHS = { 16, 24 },
}

-- ----------------------------------------------------------------------------
-- Endian-safe integer helpers & deterministic PRNG
-- ----------------------------------------------------------------------------
local function u16le(n)
    local v = math_floor(n) % 65536
    return string_char(v % 256, math_floor(v / 256) % 256)
end

local function u32le(n)
    local v = math_floor(n) % 4294967296
    return string_char(
        v % 256,
        math_floor(v / 256) % 256,
        math_floor(v / 65536) % 256,
        math_floor(v / 16777216) % 256
    )
end

local function makePrng(seed)
    local s = math_floor(seed or WavExport.DEFAULT_SEED) % 4294967296
    if s == 0 then s = 0x504F434B end
    if okBit and bit then
        local bxor, lshift, rshift, band = bit.bxor, bit.lshift, bit.rshift, bit.band
        return function()
            s = bxor(s, lshift(s, 13))
            s = bxor(s, rshift(s, 17))
            s = bxor(s, lshift(s, 5))
            local u = band(s, 0x7FFFFFFF)
            return u / 2147483648.0
        end
    end
    return function()
        s = (s * 1664525 + 1013904223) % 4294967296
        return s / 4294967296.0
    end
end

local function getTimeSec()
    if love and love.timer and love.timer.getTime then
        return love.timer.getTime()
    end
    if os and os.clock then
        return os.clock()
    end
    return 0.0
end

local function copyPlain(v, depth)
    if type(v) ~= "table" then return v end
    if (depth or 0) > 10 then return nil end
    local out = {}
    for k, x in pairs(v) do out[k] = copyPlain(x, (depth or 0) + 1) end
    return out
end

-- ----------------------------------------------------------------------------
-- RIFF/WAVE Header & PCM Encoding (16-bit & 24-bit Stereo)
-- ----------------------------------------------------------------------------
function WavExport.buildHeader(numFrames, sampleRate, bitDepth, channels)
    sampleRate = sampleRate or Config.SAMPLE_RATE or 44100
    bitDepth   = (bitDepth == 24) and 24 or 16
    channels   = channels or 2
    local bytesPerSample = bitDepth / 8
    local blockAlign     = channels * bytesPerSample
    local byteRate       = sampleRate * blockAlign
    local dataBytes      = numFrames * blockAlign
    local riffSize       = 36 + dataBytes

    return table.concat({
        "RIFF", u32le(riffSize), "WAVE",
        "fmt ", u32le(16), u16le(1), u16le(channels),
        u32le(sampleRate), u32le(byteRate), u16le(blockAlign), u16le(bitDepth),
        "data", u32le(dataBytes),
    })
end

local function writeSample16(dst, byteOff, x)
    if x > 1.0 then x = 1.0 elseif x < -1.0 then x = -1.0 end
    local s = math_floor(x * 32767.0 + (x >= 0 and 0.5 or -0.5))
    if s > 32767 then s = 32767 elseif s < -32768 then s = -32768 end
    if s < 0 then s = s + 65536 end
    dst[byteOff]     = s % 256
    dst[byteOff + 1] = math_floor(s / 256) % 256
end

local function writeSample24(dst, byteOff, x)
    if x > 1.0 then x = 1.0 elseif x < -1.0 then x = -1.0 end
    local s = math_floor(x * 8388607.0 + (x >= 0 and 0.5 or -0.5))
    if s > 8388607 then s = 8388607 elseif s < -8388608 then s = -8388608 end
    if s < 0 then s = s + 16777216 end
    dst[byteOff]     = s % 256
    dst[byteOff + 1] = math_floor(s / 256) % 256
    dst[byteOff + 2] = math_floor(s / 65536) % 256
end

-- Apply a linear fade-out over the last `fadeFrames` samples of a PCM buffer
local function fadeOutPcmTail(pcmBuf, totalFrames, fadeFrames, bitDepth)
    local n = math_min(fadeFrames, totalFrames)
    if n <= 1 then return end
    local bps = bitDepth / 8
    local frameBytes = bps * 2
    local startFrame = totalFrames - n
    for i = 0, n - 1 do
        local g = (n - 1 - i) / (n - 1)
        local base = (startFrame + i) * frameBytes
        for ch = 0, 1 do
            local off = base + ch * bps
            if bitDepth == 24 then
                local u = pcmBuf[off] + pcmBuf[off + 1] * 256 + pcmBuf[off + 2] * 65536
                if u >= 8388608 then u = u - 16777216 end
                writeSample24(pcmBuf, off, (u / 8388607.0) * g)
            else
                local u = pcmBuf[off] + pcmBuf[off + 1] * 256
                if u >= 32768 then u = u - 65536 end
                writeSample16(pcmBuf, off, (u / 32767.0) * g)
            end
        end
    end
end

-- ----------------------------------------------------------------------------
-- Filename generation & session inspection
-- ----------------------------------------------------------------------------
function WavExport.isAvailable()
    if not okFfi then return false, "LuaJIT FFI unavailable" end
    local okMod, mod = pcall(require, "src.synth.backend_native")
    if not (okMod and type(mod) == "table" and mod.isAvailable and mod.newOfflineBackend) then
        return false, "native audio backend unavailable"
    end
    if not mod.isAvailable() then
        return false, mod.getLastError() or "libpockidsp not found"
    end
    return true
end

function WavExport.makeFilename(slot, suffix)
    local tag = (type(slot) == "string" and #slot > 0) and slot:lower():gsub("[^%w_-]", "") or "loop"
    local stamp
    if os and os.date then
        local okD, s = pcall(os.date, "%Y%m%d_%H%M%S")
        if okD and type(s) == "string" and #s > 0 then stamp = s end
    end
    if not stamp then
        stamp = tostring((os and os.time) and os.time() or 0)
    end
    local extra = (type(suffix) == "string" and #suffix > 0) and ("_" .. suffix) or ""
    local base = string.format("%s/pockimusi_%s_%s%s", WavExport.EXPORT_DIR, tag, stamp, extra)
    local fs = love and love.filesystem
    local path = base .. ".wav"
    if fs and fs.getInfo and fs.getInfo(path) then
        for i = 2, 99 do
            local cand = string.format("%s_%d.wav", base, i)
            if not fs.getInfo(cand) then
                path = cand
                break
            end
        end
    end
    return path
end

-- Compute cycle length & summary info for a session snapshot (used by UI & exporter)
function WavExport.describeSnapshot(snap)
    snap = snap or Session.snapshot()
    local bpm = clamp(tonumber(snap.bpm) or Config.DEFAULT_BPM, Config.MIN_BPM, Config.MAX_BPM)
    local bars = (snap.bars == 4) and 4 or 2
    local loopTicks = bars * Looper.BAR_TICKS

    -- If Track C (chord lane) has recorded chords beyond `bars`, export the full
    -- chord-lane cycle so the entire progression is captured cleanly.
    local exportBars = bars
    local laneDriven = false
    if type(snap.lane) == "table" and type(snap.lane.events) == "table" then
        local laneBars = tonumber(snap.lane.settings and snap.lane.settings.bars) or 4
        if laneBars > bars then
            for _, ev in ipairs(snap.lane.events) do
                if type(ev) == "table" and ev.chord and ev.chord.root and (tonumber(ev.tick) or 0) >= loopTicks then
                    exportBars = laneBars
                    laneDriven = true
                    break
                end
            end
        end
    end

    local activeTracks = 0
    local totalNotes = 0
    local tracks = type(snap.tracks) == "table" and snap.tracks or {}
    for slot = 1, 4 do
        local tr = tracks[slot]
        if type(tr) == "table" and not tr.muted then
            local n = (type(tr.events) == "table") and #tr.events or 0
            if n > 0 then
                activeTracks = activeTracks + 1
                totalNotes = totalNotes + n
            end
        end
    end

    local durationSec = (60.0 / bpm) * (exportBars * 4)
    local sr = Config.SAMPLE_RATE or 44100
    local frames = math_max(1, math_floor(durationSec * sr + 0.5))

    return {
        slot         = snap.patternSlot,
        bpm          = bpm,
        bars         = bars,
        exportBars   = exportBars,
        laneDriven   = laneDriven,
        activeTracks = activeTracks,
        totalNotes   = totalNotes,
        durationSec  = durationSec,
        frames       = frames,
        sampleRate   = sr,
    }
end

-- ----------------------------------------------------------------------------
-- Isolated offline session builder & singleton context swapper
-- ----------------------------------------------------------------------------
local function buildOfflineTracks(snap, bpm, bars)
    local loopTicks = bars * Looper.BAR_TICKS
    local rawTracks = type(snap.tracks) == "table" and snap.tracks or {}
    local tracks = {}

    for slot = 1, 4 do
        local raw = type(rawTracks[slot]) == "table" and rawTracks[slot] or {}
        local instId = Session.REPLACED[raw.instrumentId] or raw.instrumentId
        local instDef = type(instId) == "string" and Instruments.byId[instId] or nil
        local missing = (type(instId) == "string") and (not instDef or instDef.isLane)
        if type(instId) ~= "string" or missing then
            instId = Session.DEFAULT_INSTRUMENTS[slot]
        end
        local def = Instruments:getDefinition(instId)
        local state = def:newState()
        if def.loadState and not missing and raw.settings then
            def:loadState(state, copyPlain(raw.settings))
        end

        local fxRaw = type(raw.fx) == "table" and raw.fx or {}
        local onRaw = type(fxRaw.on) == "table" and fxRaw.on or {}
        local slotsRaw = type(fxRaw.slots) == "table" and fxRaw.slots or {}
        local paramsRaw = type(fxRaw.params) == "table" and fxRaw.params or {}
        local fx = {
            slots = { X = "tone", Y = "drive", A = "echo", B = "space" },
            tone = 0.5, drive = 0.5, echo = 0.4, space = 0.5,
            params = {},
            on = {},
        }
        local usedFx = {}
        for _, btn in ipairs(Looper.FX_BUTTON_ORDER) do
            local cand = slotsRaw[btn]
            if type(cand) == "string" and Catalog.FX_BY_ID[cand] and not usedFx[cand] then
                fx.slots[btn] = cand
                usedFx[cand] = true
            end
        end
        local slotSet = {}
        for _, id in pairs(fx.slots) do slotSet[id] = true end
        for _, defFx in ipairs(Catalog.FX_CATALOG) do
            local id = defFx.id
            if fxRaw[id] ~= nil or slotSet[id] then
                fx[id] = clamp(tonumber(fxRaw[id]) or fx[id] or Catalog.getFxParamDefault(id, 1), 0.0, 1.0)
            end
            if onRaw[id] ~= nil or slotSet[id] then
                fx.on[id] = (onRaw[id] == true)
            end
            if type(paramsRaw[id]) == "table" or slotSet[id] then
                local rp = type(paramsRaw[id]) == "table" and paramsRaw[id] or {}
                fx.params[id] = {
                    clamp(tonumber(rp[1]) or Catalog.getFxParamDefault(id, 2), 0.0, 1.0),
                }
            end
        end
        local custom = Catalog.newCustomPatch()
        if type(raw.custom) == "table" then
            local legacy = { width = "detune", bright = "cutoff", bite = "reso", motion = "lfo_depth" }
            for _, cp in ipairs(Catalog.CUSTOM_PARAMS) do
                local hi = cp.isWave and (#Catalog.CUSTOM_WAVES - 1) or 1.0
                local rv = raw.custom[cp.id]
                if rv == nil and legacy[cp.id] then rv = raw.custom[legacy[cp.id]] end
                if tonumber(rv) then
                    custom[cp.id] = clamp(tonumber(rv), 0.0, hi)
                end
            end
        end

        local events = {}
        if type(raw.events) == "table" and not missing then
            for _, rawEv in ipairs(raw.events) do
                local ev = Session.restoreEvent(rawEv, loopTicks)
                if ev then events[#events + 1] = ev end
            end
        end

        tracks[slot] = {
            id           = slot,
            slot         = slot,
            instrumentId = instId,
            name         = def.name,
            shortName    = def.shortName,
            gridIndex    = clamp(math_floor(tonumber(raw.gridIndex) or def.defaultGridIndex or 3), 1, #Looper.GRID_MODES),
            swing        = clamp(tonumber(raw.swing) or 0.50, 0.50, 0.75),
            volume       = clamp(tonumber(raw.volume) or 0.80, 0.0, 1.0),
            pan          = clamp(tonumber(raw.pan) or 0.0, -1.0, 1.0),
            pump         = clamp(math_floor(tonumber(raw.pump) or 1), 1, #Catalog.PUMP_LEVELS),
            muted        = (raw.muted == true),
            fx           = fx,
            custom       = custom,
            events       = events,
            rev          = 1,
            sounding     = {},
            state        = state,
        }
    end

    -- Track C (chord lane)
    local laneDef = Instruments:getDefinition("lane")
    local rawLane = type(snap.lane) == "table" and snap.lane or {}
    local laneState = laneDef:newState()
    if laneDef.loadState and rawLane.settings then
        laneDef:loadState(laneState, copyPlain(rawLane.settings))
    end
    local laneBars = tonumber(laneState.bars) or 4
    local laneTicks = laneBars * Looper.BAR_TICKS
    local laneEvents = {}
    if type(rawLane.events) == "table" then
        for _, rawEv in ipairs(rawLane.events) do
            local ev = Session.restoreEvent(rawEv, laneTicks)
            if ev and ev.chord then laneEvents[#laneEvents + 1] = ev end
        end
    end
    tracks[Looper.LANE] = {
        id           = Looper.LANE,
        slot         = Looper.LANE,
        isLane       = true,
        instrumentId = "lane",
        name         = laneDef.name,
        shortName    = laneDef.shortName,
        gridIndex    = 1,
        swing        = 0.50,
        volume       = 0.80,
        pan          = 0.0,
        pump         = 1,
        muted        = false,
        fx           = { tone = 0.5, drive = 0.5, echo = 0.4, space = 0.5,
                         on = { tone = false, drive = false, echo = false, space = false } },
        events       = laneEvents,
        rev          = 1,
        sounding     = {},
        state        = laneState,
    }

    return tracks
end

-- Execute `fn()` with Synth, Looper, Theory, Harmony, Drums.random, and
-- ChordKit.random temporarily pointed at the isolated offline context `ctx`.
-- Restores every live singleton field unconditionally even if `fn()` errors.
local SYNTH_KEYS = {
    "backend", "backendName", "clock", "scheduled", "_eventSample", "_syncCache",
    "masterVolume", "fadeGain", "fxBeatRepeat", "fxHalfSpeed", "fxLowPass",
    "fxBitcrush", "pumpNow", "meters", "patches", "patchOrder", "drumCatalog",
    "KICK_SOUNDS",
}
local LOOPER_KEYS = {
    "bpm", "bars", "playing", "tick", "prevTick", "phase", "prevPhase", "pass",
    "currentBeat", "currentStep", "tracks", "activeTrack", "resetPending",
    "frameBaseSample", "_nextBaseSample", "frameStartTick", "frameSecPerTick",
    "frameTicks", "boundaryTick", "boundaryHook", "silenceHook", "clickOn",
    "countIn", "counting", "stutterAnchorTick", "noteHandler", "toastText",
    "toastTimer",
}

local function withOfflineContext(ctx, fn)
    -- Save live Synth and Looper fields (by explicit key list so nil-valued
    -- fields like _syncCache, boundaryHook, and silenceHook are restored too)
    local sLive, lLive = {}, {}
    for i = 1, #SYNTH_KEYS do local k = SYNTH_KEYS[i]; sLive[k] = Synth[k] end
    for i = 1, #LOOPER_KEYS do local k = LOOPER_KEYS[i]; lLive[k] = Looper[k] end
    local tRoot, tScale  = Theory.rootIndex, Theory.scaleIndex
    local hCache         = Harmony.cache
    local dRand, cRand   = Drums.random, ChordKit.random

    -- Install offline context
    local sc = ctx.synth
    Synth.backend      = sc.backend
    Synth.backendName  = "native"
    Synth.clock        = sc.clock
    Synth.scheduled    = sc.scheduled
    Synth._eventSample = sc._eventSample
    Synth._syncCache   = sc._syncCache
    Synth.masterVolume = sc.masterVolume
    Synth.fadeGain     = sc.fadeGain
    Synth.fxBeatRepeat = false
    Synth.fxHalfSpeed  = false
    Synth.fxLowPass    = false
    Synth.fxBitcrush   = false
    Synth.pumpNow      = sc.pumpNow
    Synth.meters       = sc.meters
    Synth.patches      = sc.patches
    Synth.patchOrder   = sc.patchOrder
    Synth.drumCatalog  = sc.drumCatalog
    Synth.KICK_SOUNDS  = sc.KICK_SOUNDS

    local lc = ctx.looper
    Looper.bpm               = lc.bpm
    Looper.bars              = lc.bars
    Looper.playing           = lc.playing
    Looper.tick              = lc.tick
    Looper.prevTick          = lc.prevTick
    Looper.phase             = lc.phase
    Looper.prevPhase         = lc.prevPhase
    Looper.pass              = lc.pass
    Looper.currentBeat       = lc.currentBeat
    Looper.currentStep       = lc.currentStep
    Looper.tracks            = lc.tracks
    Looper.activeTrack       = lc.activeTrack
    Looper.resetPending      = lc.resetPending
    Looper.frameBaseSample   = lc.frameBaseSample
    Looper._nextBaseSample   = nil
    Looper.frameStartTick    = lc.frameStartTick
    Looper.frameSecPerTick   = lc.frameSecPerTick
    Looper.frameTicks        = lc.frameTicks
    Looper.boundaryTick      = nil
    Looper.boundaryHook      = nil
    Looper.silenceHook       = nil
    Looper.clickOn           = false
    Looper.countIn           = false
    Looper.counting          = false
    Looper.stutterAnchorTick = 0
    Looper.noteHandler       = ctx.noteHandler

    Theory.rootIndex  = ctx.rootIndex
    Theory.scaleIndex = ctx.scaleIndex
    Harmony.cache     = ctx.harmonyCache
    Drums.random      = ctx.prng
    ChordKit.random   = ctx.prng

    local ok, err = xpcall(fn, debug.traceback)

    -- Persist mutated offline context fields back into ctx
    sc.clock        = Synth.clock
    sc.scheduled    = Synth.scheduled
    sc._eventSample = Synth._eventSample
    sc._syncCache   = Synth._syncCache

    lc.playing         = Looper.playing
    lc.tick            = Looper.tick
    lc.prevTick        = Looper.prevTick
    lc.phase           = Looper.phase
    lc.prevPhase       = Looper.prevPhase
    lc.pass            = Looper.pass
    lc.currentBeat     = Looper.currentBeat
    lc.currentStep     = Looper.currentStep
    lc.resetPending    = Looper.resetPending
    lc.frameBaseSample = Looper.frameBaseSample
    lc.frameStartTick  = Looper.frameStartTick
    lc.frameSecPerTick = Looper.frameSecPerTick
    lc.frameTicks      = Looper.frameTicks

    ctx.harmonyCache = Harmony.cache

    -- Unconditionally restore live singletons (including nil-valued keys)
    for i = 1, #SYNTH_KEYS do local k = SYNTH_KEYS[i]; Synth[k] = sLive[k] end
    for i = 1, #LOOPER_KEYS do local k = LOOPER_KEYS[i]; Looper[k] = lLive[k] end
    Theory.rootIndex  = tRoot
    Theory.scaleIndex = tScale
    Harmony.cache     = hCache
    Drums.random      = dRand
    ChordKit.random   = cRand

    if not ok then error(err, 0) end
end

-- Build a complete isolated offline render context from a session snapshot
function WavExport.createContext(snap, opts)
    opts = opts or {}
    local avail, availErr = WavExport.isAvailable()
    if not avail then return nil, availErr end

    local BackendNative = require("src.synth.backend_native")
    local seed = opts.seed or WavExport.DEFAULT_SEED
    local backend, libErr = BackendNative.newOfflineBackend(seed)
    if not backend then return nil, libErr or "failed to create offline engine" end

    local info = WavExport.describeSnapshot(snap)

    -- Populate isolated catalog tables for Synth facade during offline steps
    local synthHolder = {
        backend      = backend,
        clock        = 0.0,
        scheduled    = {},
        _eventSample = 0,
        _syncCache   = nil,
        masterVolume = clamp(tonumber(snap.masterVolume) or Synth.masterVolume or 0.85, 0.0, 1.0),
        fadeGain     = 1.0,
        pumpNow      = { 1.0, 1.0, 1.0, 1.0 },
        meters       = {
            { level = 0, peak = 0, hold = 0 }, { level = 0, peak = 0, hold = 0 },
            { level = 0, peak = 0, hold = 0 }, { level = 0, peak = 0, hold = 0 },
            master = { level = 0, peak = 0, hold = 0 },
        },
        patches      = {},
        patchOrder   = {},
        drumCatalog  = {},
        KICK_SOUNDS  = {},
    }
    backend:install(synthHolder)

    local ctx = {
        info        = info,
        backend     = backend,
        lib         = backend._lib,
        eng         = backend._eng,
        arena       = backend._arena,
        synth       = synthHolder,
        looper      = {
            bpm             = info.bpm,
            bars            = info.bars,
            playing         = false,
            tick            = 0.0,
            prevTick        = 0.0,
            phase           = 0.0,
            prevPhase       = 0.0,
            pass            = 0,
            currentBeat     = 1,
            currentStep     = 1,
            tracks          = {},
            activeTrack     = 1,
            resetPending    = true,
            frameBaseSample = 0,
            frameStartTick  = 0.0,
            frameSecPerTick = 0.0,
            frameTicks      = 0.0,
        },
        rootIndex    = clamp(math_floor(tonumber(snap.rootIndex) or 1), 1, #Theory.NOTE_NAMES),
        scaleIndex   = clamp(math_floor(tonumber(snap.scaleIndex) or 1), 1, #Theory.SCALES),
        harmonyCache = nil,
        prng         = makePrng(seed),
        noteHandler  = function(kind, ev, track)
            Instruments:handleLooperNote(kind, ev, track)
        end,
    }
    -- Build offline tracks inside the isolated offline context so Patches.load()
    -- resolves against the offline native catalog and never mutates live Synth pools.
    withOfflineContext(ctx, function()
        ctx.looper.tracks = buildOfflineTracks(snap, info.bpm, info.bars)
        Looper.tracks = ctx.looper.tracks
    end)
    return ctx
end

-- Step one 128-sample slice of offline playback (called inside withOfflineContext)
local function stepOfflineSlice(ctx, curSample, sliceFrames, dt, stepLoop, targetTick, targetPass, silenceAt)
    local backend = ctx.backend
    backend._lastSamplePos = curSample

    -- Roll Track C SPICE before Looper:stepOffline so tick-0 playback sees the
    -- spiced chord on Pass 1 ("tail" mode) and across lane boundaries.
    local lane = Looper.tracks[Looper.LANE]
    if lane then
        local laneDef = Instruments:getDefinition(lane.instrumentId)
        if laneDef and laneDef.updateVoices then
            Synth:withTimestamp(curSample, function()
                laneDef:updateVoices(dt, lane.state, lane)
            end)
        end
    end

    if stepLoop then
        Looper:stepOffline(dt, curSample, ctx.noteHandler, targetTick, targetPass)
    end
    if silenceAt then
        Synth:withTimestamp(silenceAt, function()
            Looper:silenceAll()
        end)
    end

    -- Update sustaining instrument voices & Track C SPICE on all 5 tracks
    Synth:withTimestamp(curSample, function()
        for slot = 1, #Looper.tracks do
            local trk = Looper.tracks[slot]
            local def = Instruments:getDefinition(trk.instrumentId)
            if def and def.updateVoices then
                def:updateVoices(dt, trk.state, trk)
            end
        end
    end)

    -- Advance scheduled strokes (e.g. Strum cancellable strings) & voice mirrors
    Synth.clock = Synth.clock + dt
    Synth:withTimestamp(curSample, function()
        Synth:runScheduled()
    end)
    for i = #backend._voices, 1, -1 do
        local v = backend._voices[i]
        v:update(dt)
        if v.dead then table.remove(backend._voices, i) end
    end

    Synth:syncState(Looper)
    ctx.lib.pocki_render(ctx.eng, ctx.floatBuf, sliceFrames)
end

-- ----------------------------------------------------------------------------
-- Chunked Coroutine Export Job (Loop Export; reusable core for Song Export)
-- ----------------------------------------------------------------------------
local Job = {}
Job.__index = Job

function Job:isRunning()
    return self.state == "running"
end

function Job:cancel()
    if self.state == "running" then
        self.state = "cancelled"
        self.phase = "CANCELLED"
        self._co = nil
        self._ctx = nil
        self._pcmBuf = nil
    end
end

function Job:step(budgetSec)
    if self.state ~= "running" or not self._co then return self.state end
    local budget = budgetSec or self.budgetSec or WavExport.DEFAULT_BUDGET_SEC
    local t0 = getTimeSec()
    local ok, err = coroutine.resume(self._co, t0 + budget)
    if not ok then
        self.state = "error"
        self.phase = "ERROR"
        self.err = tostring(err)
        self._co = nil
        self._ctx = nil
        self._pcmBuf = nil
    elseif coroutine.status(self._co) == "dead" then
        self._co = nil
        self._ctx = nil
        self._pcmBuf = nil
    end
    return self.state
end

-- Write the file in pieces, resting between them, so the music and the screen
-- carry on (a long 24-bit export is over 15 MB). A file that couldn't be
-- finished is removed: it would only keep a full card full.
local WRITE_CHUNK = 256 * 1024
local function writeWavFile(fs, relPath, parts, rest)
    local function fail(err)
        if fs.remove then pcall(fs.remove, relPath) end
        return false, err
    end
    local file = fs.newFile and fs.newFile(relPath)
    if not file then
        local ok, err = fs.write(relPath, table.concat(parts))
        if not ok then return fail(err) end
        return true
    end
    local opened, openErr = file:open("w")
    if not opened then return fail(openErr) end
    for _, part in ipairs(parts) do
        for from = 1, #part, WRITE_CHUNK do
            local ok, err = file:write(part:sub(from, from + WRITE_CHUNK - 1))
            if not ok then
                file:close()
                return fail(err)
            end
            rest()
        end
    end
    if file:close() == false then return fail("couldn't close the file") end
    return true
end

-- Start an offline loop export job.
-- opts = {
--   snapshot  = table (default: Session.snapshot()),
--   mode      = "loop" | "tail" (default: "loop"),
--   bitDepth  = 16 | 24 (default: 16),
--   tailMaxSec= number (default: 2.5, used in "tail" mode),
--   seed      = number (default: 0x504F434B),
--   filename  = string (optional relative path; default exports/pockimusi_<slot>_<ts>.wav),
--   budgetSec = number (default: 0.010),
--   writeFile = boolean (default: true; set false to keep only in memory),
--   keepBytes = boolean (default: false; set true to expose job.wavBytes),
-- }
function WavExport.startLoopExport(opts)
    opts = opts or {}
    local mode = (opts.mode == "tail") and "tail" or "loop"
    local bitDepth = (opts.bitDepth == 24) and 24 or 16
    local snap = opts.snapshot or Session.snapshot()

    local job = setmetatable({
        state       = "running",
        phase       = "PREPARING",
        progress    = 0.0,
        mode        = mode,
        bitDepth    = bitDepth,
        budgetSec   = opts.budgetSec or WavExport.DEFAULT_BUDGET_SEC,
        sampleRate  = Config.SAMPLE_RATE or 44100,
        relPath     = nil,
        fullPath    = nil,
        bytes       = 0,
        frames      = 0,
        durationSec = 0.0,
        peak        = 0.0,
        peakDb      = -math.huge,
        rmsL        = 0.0,
        rmsR        = 0.0,
        wavBytes    = nil,
        err         = nil,
        startedAt   = getTimeSec(),
        elapsedSec  = 0.0,
    }, Job)

    local ctx, err = WavExport.createContext(snap, opts)
    if not ctx then
        job.state = "error"
        job.phase = "ERROR"
        job.err = tostring(err or "native DSP unavailable")
        return job
    end

    local info       = ctx.info
    local SR         = info.sampleRate
    local SLICE      = WavExport.SLICE_FRAMES
    local PRE_ROLL   = WavExport.PRE_ROLL_FRAMES
    local LATENCY    = WavExport.LIMITER_LATENCY
    local dt         = SLICE / SR
    local loopFrames = info.frames
    local bpm        = info.bpm
    local baseLoopT  = info.bars * Looper.BAR_TICKS
    local cycleTicks = info.exportBars * Looper.BAR_TICKS
    local tps        = (bpm / 60.0) * Looper.PPQN
    local bps        = bitDepth / 8
    local frameBytes = bps * 2
    local writeSample = (bitDepth == 24) and writeSample24 or writeSample16

    local tailMaxFrames = (mode == "tail")
        and math_max(SLICE, math_floor((opts.tailMaxSec or WavExport.DEFAULT_TAIL_MAX) * SR + 0.5))
        or 0
    local maxRecFrames  = loopFrames + tailMaxFrames
    local recordStart   = (mode == "loop") and (PRE_ROLL + loopFrames + LATENCY) or (PRE_ROLL + LATENCY)
    local recordEnd     = recordStart + maxRecFrames
    local loopStopAt    = (mode == "loop") and recordEnd or (PRE_ROLL + loopFrames)
    local totalWork     = recordEnd

    ctx.floatBuf = ffi.new("float[?]", SLICE * 2)
    local pcmBuf = ffi.new("uint8_t[?]", maxRecFrames * frameBytes)
    job._ctx     = ctx
    job._pcmBuf  = pcmBuf
    job.info     = info

    local function runExport(deadline)
        local curSample    = 0
        local recFrames    = 0
        local peakAbs      = 0.0
        local sumSqL       = 0.0
        local sumSqR       = 0.0
        local silentRun    = 0
        local lastAudible  = loopFrames
        local tailTrimmed  = false
        local silencedLoop = false

        local function maybeYield()
            if deadline < math.huge and getTimeSec() >= deadline then
                deadline = coroutine.yield()
                return true
            end
            return false
        end

        -- 1. Pre-roll: push initial mix + all 4 track FX racks and let smoothers settle
        -- Keep transport stopped during pre-roll so GATE / fallback PUMP beat_phase
        -- stays pinned at 0.0 until tick 0 begins at curSample == PRE_ROLL.
        job.phase = "PREPARING"
        withOfflineContext(ctx, function()
            Looper.playing = false
            Synth:syncState(Looper)
            while curSample < PRE_ROLL do
                ctx.lib.pocki_render(ctx.eng, ctx.floatBuf, SLICE)
                curSample = curSample + SLICE
            end
            Looper.playing = true
            Synth:syncState(Looper)
        end)
        job.progress = clamp(curSample / totalWork, 0.0, 0.98)
        maybeYield()

        -- 2. Main deterministic render loop, chunked by wall-clock budget
        while curSample < recordEnd do
            local chunkDone = false
            withOfflineContext(ctx, function()
                while curSample < recordEnd do
                    local elapsed = curSample - PRE_ROLL
                    local sliceEnd = curSample + SLICE
                    local stepLoop = (curSample < loopStopAt)
                    local targetTick, targetPass, silenceAt = nil, nil, nil

                    if stepLoop then
                        local nextElapsed = elapsed + SLICE
                        if mode == "tail" and sliceEnd >= loopStopAt then
                            -- Final slice of Pass 1 in "tail" mode: finish the cycle
                            -- without wrapping across tick 0 into Pass 2, then release
                            -- sustained notes at the exact loop-end sample.
                            targetPass = math_max(0, math_floor(cycleTicks / baseLoopT) - 1)
                            targetTick = baseLoopT - 1e-4
                            silenceAt = loopStopAt
                            silencedLoop = true
                        else
                            local rawTicks = (nextElapsed / SR) * tps
                            local cycPos = rawTicks % cycleTicks
                            targetPass = math_floor(cycPos / baseLoopT)
                            targetTick = cycPos - targetPass * baseLoopT
                        end
                    elseif mode == "tail" and not silencedLoop then
                        silencedLoop = true
                        silenceAt = curSample
                    end

                    stepOfflineSlice(ctx, curSample, SLICE, dt, stepLoop, targetTick, targetPass, silenceAt)

                    -- Copy any frames overlapping [recordStart, recordEnd) into PCM buffer
                    if sliceEnd > recordStart and curSample < recordEnd then
                        local i0 = math_max(0, recordStart - curSample)
                        local i1 = math_min(SLICE, recordEnd - curSample)
                        local fbuf = ctx.floatBuf
                        for i = i0, i1 - 1 do
                            local l = fbuf[i * 2]
                            local r = fbuf[i * 2 + 1]
                            local al = math_abs(l)
                            local ar = math_abs(r)
                            local mx = (al > ar) and al or ar
                            if mx > peakAbs then peakAbs = mx end
                            sumSqL = sumSqL + l * l
                            sumSqR = sumSqR + r * r

                            local off = recFrames * frameBytes
                            writeSample(pcmBuf, off, l)
                            writeSample(pcmBuf, off + bps, r)
                            recFrames = recFrames + 1

                            if mode == "tail" and recFrames > loopFrames then
                                if mx >= WavExport.TAIL_SILENCE_THRESH then
                                    silentRun = 0
                                    lastAudible = recFrames
                                else
                                    silentRun = silentRun + 1
                                end
                            end
                        end
                    end

                    curSample = sliceEnd

                    if mode == "tail" and recFrames > loopFrames and silentRun >= WavExport.TAIL_HOLD_FRAMES then
                        tailTrimmed = true
                        curSample = recordEnd
                        break
                    end

                    if deadline < math.huge and getTimeSec() >= deadline then
                        chunkDone = true
                        break
                    end
                end
            end)

            -- Update phase label & progress for UI
            if mode == "loop" then
                if curSample < PRE_ROLL + loopFrames then
                    job.phase = "WARMING PASS 1"
                else
                    job.phase = "RENDERING PASS 2"
                end
            else
                if curSample < PRE_ROLL + loopFrames then
                    job.phase = "RENDERING LOOP"
                else
                    job.phase = "RENDERING TAIL"
                end
            end
            job.progress = clamp(curSample / totalWork, 0.0, 0.97)
            if chunkDone and curSample < recordEnd then
                deadline = coroutine.yield()
            end
        end

        -- 3. Finalize frame count (auto-trim silent tail in "tail" mode)
        local finalFrames = recFrames
        if mode == "tail" then
            if tailTrimmed then
                finalFrames = math_min(recFrames, math_max(loopFrames, lastAudible + WavExport.TAIL_MARGIN_FRAMES))
            else
                -- Hit max tail cap while still audible: apply a short click-free fade-out
                fadeOutPcmTail(pcmBuf, finalFrames, WavExport.TAIL_FADE_FRAMES, bitDepth)
            end
        else
            finalFrames = loopFrames
        end

        -- Compute RMS over finalFrames (accurate even after tail trim)
        local rmsL = (finalFrames > 0) and math_sqrt(sumSqL / math_max(1, finalFrames)) or 0.0
        local rmsR = (finalFrames > 0) and math_sqrt(sumSqR / math_max(1, finalFrames)) or 0.0

        job.phase = "WRITING WAV"
        job.progress = 0.98

        local header = WavExport.buildHeader(finalFrames, SR, bitDepth, 2)
        local pcmStr = ffi.string(pcmBuf, finalFrames * frameBytes)

        -- Keep arena alive until after all FFI work is done
        local _keep = ctx.arena[0]
        local _ = _keep

        local relPath = opts.filename or WavExport.makeFilename(info.slot, (mode == "tail") and "tail" or nil)
        local fullPath = relPath
        if opts.writeFile ~= false then
            local fs = love and love.filesystem
            if not (fs and fs.write) then
                job.state = "error"
                job.phase = "ERROR"
                job.err = "filesystem unavailable"
                return
            end
            if fs.createDirectory then
                local dir = relPath:match("^(.+)/[^/]+$")
                if dir and #dir > 0 then pcall(fs.createDirectory, dir) end
            end
            local okW, errW = writeWavFile(fs, relPath, { header, pcmStr }, maybeYield)
            if not okW then
                job.state = "error"
                job.phase = "ERROR"
                job.err = "write failed: " .. tostring(errW or "disk error")
                return
            end
            if fs.getSaveDirectory then
                fullPath = fs.getSaveDirectory() .. "/" .. relPath
            end
        end

        job.relPath     = relPath
        job.fullPath    = fullPath
        job.bytes       = #header + #pcmStr
        job.frames      = finalFrames
        job.durationSec = finalFrames / SR
        job.peak        = peakAbs
        job.peakDb      = (peakAbs > 1e-7) and (20.0 * log10(peakAbs)) or -120.0
        job.rmsL        = rmsL
        job.rmsR        = rmsR
        if opts.keepBytes then job.wavBytes = header .. pcmStr end
        job.progress    = 1.0
        job.phase       = "DONE"
        job.state       = "done"
        job.elapsedSec  = getTimeSec() - job.startedAt
    end

    job._co = coroutine.create(runExport)
    return job
end

-- Synchronous convenience helper (tests / CLI / offline verification)
function WavExport.exportLoopSync(opts)
    local job = WavExport.startLoopExport(opts)
    while job.state == "running" do
        job:step(math.huge)
    end
    return job
end

return WavExport
