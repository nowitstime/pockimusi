-- ============================================================================
-- src/synth/backend_native.lua — Audio Engine v2 LuaJIT FFI Backend
--
-- Binds libpockidsp via NativeLoader, shares V2Voice proxy with backend_web,
-- and delegates on-device CPU benchmarking to NativeBench.
-- ============================================================================

local Config       = require("src.config")
local Catalog      = require("src.synth.catalog")
local NativeLoader = require("src.synth.native_loader")
local NativeBench  = require("src.synth.native_bench")
local DrumBankCache = require("src.synth.drum_bank_cache")
local V2Voice      = require("src.synth.v2_voice")

local clamp    = Config.clamp
local math_min, math_max = math.min, math.max
local okFfi, ffi = NativeLoader.okFfi, NativeLoader.ffi
local loadNativeLib      = NativeLoader.loadNativeLib
local allocAlignedEngine = NativeLoader.allocAlignedEngine
local detectPlatform     = NativeLoader.detectPlatform
local queryPatchCount    = NativeLoader.queryPatchCount

local NAN = 0 / 0
local LIVE_STUTTER = V2Voice.LIVE_STUTTER
local LIVE_HALF    = V2Voice.LIVE_HALF
local LIVE_LP      = V2Voice.LIVE_LP
local LIVE_CRUSH   = V2Voice.LIVE_CRUSH

local function eventSampleOf(facade, explicit)
    if explicit ~= nil then return explicit end
    local s = facade and facade._eventSample
    return (s and s > 0) and s or 0
end

local BackendNative = {
    name = "native",
    _androidInternalDirs = NativeLoader.androidInternalDirs,
    _lib = nil,
    _libPath = nil,
    _arena = nil,
    _eng = nil,
    _telem = nil,
    _optsBuf = nil,
    _nextVoiceId = 1,
    _voices = {},
    _shimActive = "none",
    _thread = nil,
    _lastError = nil,
    _memBytes = 0,
    _lastSamplePos = 0,
    _lastActiveVoices = 0,
    _lastXruns = 0,
    _lastCmdDrops = 0,
    _lastNanResets = 0,
    _initMs = 0.0,
}

function BackendNative.getLastError()
    return BackendNative._lastError or NativeLoader.getLastError()
end

function BackendNative.isAvailable()
    local lib = loadNativeLib()
    return lib ~= nil
end

function BackendNative.getLibPath()
    local _, path = loadNativeLib()
    return path
end

function BackendNative:_eventSample(facade, explicit)
    return eventSampleOf(facade, explicit)
end
-- The engine's current sample and rate, in the same space as _eventSample
function BackendNative:_eventClock()
    return self:getSamplePos(), Config.SAMPLE_RATE or 44100
end
function BackendNative:_sendNoteOff(at, vid, dt)
    if self._lib and self._eng then self._lib.pocki_cmd_note_off(self._eng, at, vid, dt) end
end
function BackendNative:_sendVoiceResume(at, vid)
    if self._lib and self._eng then self._lib.pocki_cmd_voice_resume(self._eng, at, vid) end
end
function BackendNative:_sendVoicePitch(at, vid, semis, rate, instant)
    if self._lib and self._eng then self._lib.pocki_cmd_voice_pitch(self._eng, at, vid, semis, rate, instant) end
end
function BackendNative:_sendVoiceTone(at, vid, bright, move)
    if self._lib and self._eng then self._lib.pocki_cmd_voice_tone(self._eng, at, vid, bright, move) end
end
function BackendNative:_sendVoiceWobble(at, vid, rateHz, sh, depth, open)
    if self._lib and self._eng then self._lib.pocki_cmd_voice_wobble(self._eng, at, vid, rateHz, sh, depth, open) end
end

function BackendNative:install(facade)
    facade.patches = {}
    facade.patchOrder = {}
    for i, id in ipairs(Catalog.PATCH_ORDER) do
        facade.patches[id] = Catalog.clonePatch(id)
        facade.patchOrder[i] = id
    end
    facade.drumCatalog = Catalog.cloneDrums()
    facade.KICK_SOUNDS = Catalog.KICK_SOUNDS
end

function BackendNative:_startQueueableShim(blockFrames)
    if not (love and love.thread and love.audio and love.sound) then
        self._lastError = "love.thread/audio unavailable"
        return false
    end
    local okThr, thr = pcall(love.thread.newThread, "src/synth/audio_thread.lua")
    if not okThr or not thr then
        self._lastError = "newThread failed: " .. tostring(thr)
        return false
    end

    local ctrl = love.thread.getChannel("pocki_audio_ctrl")
    local stat = love.thread.getChannel("pocki_audio_stat")
    ctrl:clear()
    stat:clear()

    local ptrBox = ffi.new("union { void *p; uint32_t u[2]; }")
    ptrBox.p = self._eng

    thr:start()
    ctrl:push({
        libPath     = self._libPath,
        u0          = tonumber(ptrBox.u[0]),
        u1          = tonumber(ptrBox.u[1]),
        sampleRate  = Config.SAMPLE_RATE,
        blockFrames = blockFrames,
        bufferCount = Config.NATIVE_BUFFER_COUNT or 4,
    })

    local res = stat:demand(3.0)
    if type(res) == "table" and res.ok then
        self._thread = thr
        self._shimActive = "queueable"
        self._lastError = nil
        return true
    end
    -- Prevent a slow-starting audio thread from later racing with a fallback shim
    -- or touching self._eng after shutdown/GC. Wait briefly for it to exit; if it
    -- is still blocked in the driver, keep its reference and refuse to fall back
    -- onto the same PockiEngine* until shutdown joins it.
    ctrl:push("stop")
    self._lastError = (type(res) == "table" and res.err) or thr:getError() or "audio thread start timeout"
    if thr.isRunning and love and love.timer and love.timer.getTime and love.timer.sleep then
        local deadline = love.timer.getTime() + 1.0
        while thr:isRunning() and love.timer.getTime() < deadline do
            love.timer.sleep(0.01)
        end
    end
    if thr.isRunning and thr:isRunning() then
        self._thread = thr
        self._threadStuck = true
    else
        pcall(function() thr:wait() end)
    end
    return false
end

-- Whether this library build can open the device in the background (older
-- ones, still in a save folder, can't)
local function hasAsyncStart(lib)
    local ok, fn = pcall(function() return lib.pocki_host_start_async and lib.pocki_host_start_status end)
    return ok and fn ~= nil
end

-- async: open the sound device on a helper thread and carry on (some codecs
-- take a few hundred ms to power the speaker up); update() picks up the end
function BackendNative:_startMiniaudioShim(blockFrames, async)
    local lib = self._lib
    if async and hasAsyncStart(lib) then
        if lib.pocki_host_start_async(self._eng, Config.SAMPLE_RATE, blockFrames) == 1 then
            self._shimActive = "miniaudio"
            self._opening = { blockFrames = blockFrames }
            self._lastError = nil
            return true
        end
    end
    local ok = lib.pocki_host_start(self._eng, Config.SAMPLE_RATE, blockFrames)
    if ok == 1 then
        self._shimActive = "miniaudio"
        self._lastError = nil
        return true
    end
    self._lastError = "pocki_host_start failed"
    return false
end

local RETRY_OPEN_SEC, RETRY_OPEN_MAX = 3.0, 48.0    -- twice as long after each try

-- Once a frame while the device opens in the background: when it is done,
-- say how long it took; if it failed, fall back as a blocking start would
function BackendNative:_checkOpening(facade)
    local opening = self._opening
    if not opening then return end
    local st = self._lib.pocki_host_start_status()
    if st == 0 then return end
    self._opening = nil
    local okMs, ms = pcall(function() return tonumber(self._lib.pocki_host_open_ms()) end)
    ms = okMs and ms or 0
    self.openMs = ms
    if st == 1 then
        if print then print(string.format("[Pockimusi] sound device open: %d ms (in the background)", ms)) end
        return
    end
    self._shimActive = "none"
    self._lastError = "pocki_host_start failed"
    if print then print("[Pockimusi] sound device didn't open (" .. ms .. " ms)") end
    if love and love.audio and self:_startQueueableShim(opening.blockFrames) then return end
    -- nothing plays: keep trying, instead of staying silent until a restart
    self._retryWait = math.min(RETRY_OPEN_MAX, opening.retry and self._retryWait * 2 or RETRY_OPEN_SEC)
    self._retryBlock, self._retryIn = opening.blockFrames, self._retryWait
    if facade and not opening.retry then
        facade.bootWarning = "AUDIO V2 SHIM FAILED (" .. tostring(self._lastError or "unknown") .. ") - CHECK AUDIO SHIM IN MENU"
    end
end

-- No sound device opened: try again now and then (in the background)
function BackendNative:_retryOpening(facade, dt)
    self._retryIn = self._retryIn - (dt or 0)
    if self._retryIn > 0 or self._threadStuck then return end
    local block = self._retryBlock
    self._retryBlock = nil
    -- Nothing rendered meanwhile, so everything played since waits in the
    -- queue: play it into the void (no device: this thread may render), then
    -- start clean and send the mix and effects again
    self._scratch = self._scratch or ffi.new("float[?]", block * 2)
    self._lib.pocki_render(self._eng, self._scratch, block)
    self:panic(facade)
    self._lib.pocki_render(self._eng, self._scratch, block)
    facade._syncCache = nil
    if self:_startMiniaudioShim(block, true) then
        if self._opening then self._opening.retry = true end
        facade.bootWarning = nil
    else
        self._retryWait = math.min(RETRY_OPEN_MAX, self._retryWait * 2)
        self._retryBlock, self._retryIn = block, self._retryWait
    end
end

function BackendNative:shutdown()
    self._opening, self._retryBlock = nil, nil
    if self._thread then
        local ctrl = love and love.thread and love.thread.getChannel("pocki_audio_ctrl")
        if ctrl then ctrl:push("stop") end
        pcall(function() self._thread:wait() end)
        self._thread = nil
    end
    self._threadStuck = nil
    if self._lib and self._shimActive == "miniaudio" then
        pcall(function() self._lib.pocki_host_stop() end)
    end
    DrumBankCache.clearDonor()
    self._shimActive = "none"
end

function BackendNative:init(facade, opts)
    opts = opts or {}
    self:shutdown()
    self._customSent = nil
    self._hasCustomCmd = nil
    self._described = nil

    local clock = love and love.timer and love.timer.getTime
    local tLib0 = clock and clock() or 0
    local lib, path = loadNativeLib()
    local libMs = clock and (clock() - tLib0) * 1000.0 or 0
    if not lib then
        self._lastError = "libpockidsp not found"
        return false
    end
    self._lib = lib
    self._libPath = path

    self:install(facade)

    local sz = tonumber(lib.pocki_mem_size())
    self._memBytes = sz
    -- Allocate 16-byte aligned arena owned by LuaJIT GC
    self._arena, self._eng = allocAlignedEngine(sz)
    self._telem = ffi.new("PockiTelemetry")
    self._optsBuf = ffi.new("PockiNoteOpts")
    self._voices = {}
    self._nextVoiceId = 1

    local getTime = love and love.timer and love.timer.getTime
    local ti0 = getTime and getTime() or nil
    local ci0 = os and os.clock and os.clock() or 0
    -- The drum bank comes from the save folder when this library build saved
    -- one before; otherwise pocki_init renders it (and it is saved below)
    local sr = Config.SAMPLE_RATE
    local bankSource = DrumBankCache.prefill(lib, self._eng, sr, { disk = true })
    lib.pocki_init(self._eng, sr, opts.seed or 0x504F434B)
    local initSec = (ti0 and (getTime() - ti0)) or 0
    if initSec <= 0 and os and os.clock then initSec = os.clock() - ci0 end
    self._initMs = initSec * 1000.0
    self._bankSource = bankSource
    self._lastNanResets = 0
    DrumBankCache.setDonor(lib, self._eng, self._arena, sr)
    local bankSaved = false
    if bankSource == "render" then bankSaved = DrumBankCache.save(lib, self._eng, sr) end
    self._bankSaved = bankSaved

    local tDev0 = clock and clock() or 0
    local wantShim = opts.shim or Config.NATIVE_AUDIO_SHIM or "queueable"
    local blockFrames = opts.blockFrames or Config.NATIVE_BLOCK_FRAMES or 256
    if opts.headless or wantShim == "headless" or not (love and love.timer) then
        self._shimActive = "headless"
    elseif wantShim == "miniaudio" then
        if not self:_startMiniaudioShim(blockFrames, opts.asyncDevice ~= false) then
            -- Fallback to Shim A if love.audio is still available
            if love and love.audio then
                self:_startQueueableShim(blockFrames)
            end
        end
    else
        if not self:_startQueueableShim(blockFrames) then
            -- Fallback to Shim B only if the queueable thread has cleanly exited
            if not self._threadStuck then
                self:_startMiniaudioShim(blockFrames)
            end
        end
    end

    -- Opening the sound device can be slow (some codecs wait for the speaker
    -- amplifier before the first sound): the log says where the time went
    self._startMs = { lib = libMs, engine = self._initMs or 0, device = clock and (clock() - tDev0) * 1000.0 or 0 }

    if self._shimActive == "none" then
        facade.bootWarning = "AUDIO V2 SHIM FAILED (" .. tostring(self._lastError or "unknown") .. ") - CHECK AUDIO SHIM IN MENU"
    end

    if print then
        print(string.format("[Pockimusi] native init %.1f ms (drum bank: %s%s)", self._initMs or 0.0,
            tostring(self._bankSource), self._bankSaved and ", saved for next launch" or ""))
        print(string.format("[Pockimusi] native audio core ready (%s, shim=%s, arena=%d bytes)",
            tostring(path), self._shimActive, sz))
        print(string.format("[Pockimusi] audio start: library %.0f ms, engine %.0f ms, sound device %.0f ms%s",
            self._startMs.lib, self._startMs.engine, self._startMs.device,
            self._opening and " (opening in the background)" or ""))

    end
    return true
end

function BackendNative:preparePatch(facade, id)
    return facade.patches[id]
end

function BackendNative:noteOn(facade, patchId, semis, vel, opts)
    if not self._eng then return nil end
    local patch = facade.patches[patchId] or Catalog.PATCH_BY_ID[patchId]
    if not patch or patch.silent then return nil end
    opts = opts or {}

    local vid = self._nextVoiceId
    self._nextVoiceId = (vid % 0x7FFFFFFE) + 1

    local trackSlot = (opts.track and opts.track.slot) or 0
    local o = self._optsBuf
    o.attack_sec   = opts.attack or -1.0
    o.release_sec  = opts.release or -1.0
    o.glide_from   = opts.glideFrom or NAN
    o.glide_rate   = opts.glideRate or 18.0
    o.bright       = clamp(opts.bright or 0.5, 0.0, 1.0)
    o.move         = clamp(opts.move or 0.0, 0.0, 1.0)
    o.vibrato      = opts.vibrato and 1 or 0
    o.no_attack    = opts.noAttack and 1 or 0
    o.register_oct = opts.register or patch.octave or 4
    o.voice_budget = opts.voiceBudget or opts.voices or 0
    o.decay_mod    = opts.decay or 1.0

    local atSample = eventSampleOf(facade, opts.atSample)
    self._lib.pocki_cmd_note_on(
        self._eng, atSample, vid, trackSlot, patch.index,
        semis or 0.0, clamp(vel or 0.8, 0.0, 1.0), o
    )

    local v = setmetatable({
        id          = vid,
        patch       = patch,
        patchId     = patchId,
        trackSlot   = trackSlot,
        semis       = opts.glideFrom or (semis or 0.0),
        targetSemis = semis or 0.0,
        glideRate   = o.glide_rate,
        bright      = o.bright,
        move        = o.move,
        attackSec   = opts.attack or 0.008,
        sustainLvl  = patch.sustain or 0.60,
        releaseTime = opts.release or patch.release or 0.14,
        releaseFrom = patch.sustain or 0.60,
        vel         = clamp(vel or 0.8, 0.0, 1.0),
        env         = opts.noAttack and (patch.sustain or 0.60) or 0.0,
        age         = 0.0,
        oneShotDur  = V2Voice.oneShotDuration(patch, opts),
        releasedAt  = nil,
        released    = false,
        dead        = false,
        _eng        = self._eng,
        _lib        = self._lib,
        _facade     = facade,
        _backend    = self,
    }, V2Voice)

    self._voices[#self._voices + 1] = v
    return v
end

function BackendNative:killAllVoices()
    for _, v in ipairs(self._voices) do v:kill() end
    self._voices = {}
end

function BackendNative:trigger(facade, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
    if not self._eng then return nil end
    local trackSlot = (track and track.slot) or 0
    local vel = clamp((volume or 0.8), 0.0, 1.0)
    local atSample = eventSampleOf(facade)

    local drum = Catalog.DRUM_BY_ID[soundName]
    if drum then
        self._lib.pocki_cmd_drum(
            self._eng, atSample, trackSlot, drum.index,
            pitchSemis or 0.0, vel, decayMod or 1.0, tone or 1.0
        )
        return nil
    end

    -- Pitched one-shot plucks (e.g. Harp calls Synth:trigger("harp", ...))
    local patch = Catalog.PATCH_BY_ID[soundName]
    if patch and not patch.silent then
        local v = self:noteOn(facade, soundName, pitchSemis or 0.0, vel, {
            track = track,
            glideFrom = glideFromSemis,
            attack = 0.003,
            decay = decayMod or 1.0,
            release = (patch.release or 0.45) * (decayMod or 1.0),
            bright = tone or 0.7,
            atSample = atSample,
        })
        -- True one-shot patches (hasLoop ~= true) decay naturally to VOICE_OFF in C.
        -- Only sustaining patches triggered via trigger() need an automatic note-off.
        if v and patch.hasLoop == true then
            local base = (atSample > 0) and atSample or (self:getSamplePos() + (Config.NATIVE_BLOCK_FRAMES or 256))
            local offAt = base + math.floor(Config.SAMPLE_RATE * 0.025)
            self._lib.pocki_cmd_note_off(self._eng, offAt, v.id, v.releaseTime)
            v._schedRelDelay = 0.025
        end
        return v
    end
    return nil
end

function BackendNative:choke(_facade, _soundName)
    -- Hat choking is performed sample-accurately inside C CMD_DRUM
end

function BackendNative:chokeTrack(facade, track, fadeSec)
    if not self._eng then return end
    local slot = (type(track) == "table" and track.slot) or (type(track) == "number" and track) or 0
    if slot >= 1 and slot <= 4 then
        self._lib.pocki_cmd_choke_track(self._eng, eventSampleOf(facade), slot, fadeSec or 0.02)
        for _, v in ipairs(self._voices) do
            if v.trackSlot == slot and not v.released then
                v:_markReleased(fadeSec or 0.02)
            end
        end
    end
end

function BackendNative:getSamplePos()
    if self._eng and self._telem then
        self._lib.pocki_read_telemetry(self._eng, self._telem)
        self._lastSamplePos = tonumber(self._telem.sample_pos)
    end
    return self._lastSamplePos or 0
end

function BackendNative:hasHardwareClock()
    return self._eng ~= nil and (self._shimActive == "miniaudio" or self._shimActive == "queueable")
end

function BackendNative:supportsSampleTimestamps()
    return self._eng ~= nil
end

function BackendNative:cancelFuture(_facade, afterSample)
    if self._eng then
        self._lib.pocki_cmd_cancel_future(self._eng, afterSample or 0)
    end
end

function BackendNative:ensureDrum() end
function BackendNative:ensureAllDrums() end
function BackendNative:noteKick() end
function BackendNative:startPregen() end
function BackendNative:stopPregen() end
function BackendNative:stepPregen() end

local FX_SLOT_BUTTONS  = { "X", "Y", "A", "B" }
local DEFAULT_FX_SLOTS = { X = "tone", Y = "drive", A = "echo", B = "space" }

function BackendNative:configureTrackFx(_facade, track)
    if not (self._eng and track and track.slot) then return end
    local fx = track.fx
    if not fx then return end
    local slots = fx.slots or DEFAULT_FX_SLOTS
    local onMap = fx.on or {}
    local pMap = fx.params or {}
    local hasEx = pcall(function() return self._lib.pocki_cmd_track_fx_ex end)
    for s = 1, 4 do
        local id = slots[FX_SLOT_BUTTONS[s]]
        local def = id and Catalog.FX_BY_ID[id]
        local fxIdx = def and def.index or 0
        local on = (id and onMap[id]) and 1 or 0
        local p0 = (id and fx[id]) or (id and Catalog.getFxParamDefault(id, 1)) or 0.5
        if hasEx then
            local extra = id and pMap[id]
            local p1 = (extra and extra[1]) or (id and Catalog.getFxParamDefault(id, 2)) or 0.5
            local c0, c1, c2 = Catalog.resolveFxCParams(id, p0, p1)
            self._lib.pocki_cmd_track_fx_ex(self._eng, track.slot, s - 1, fxIdx, on, c0, c1, c2)
        else
            self._lib.pocki_cmd_track_fx(self._eng, track.slot, s - 1, fxIdx, on, p0)
        end
    end
    -- The track's CUSTOM synth only when it changed since last sent (this runs
    -- on every FX edit, session restore and pattern switch, for all tracks)
    if track.custom then
        self:_sendCustomPatch(track.slot, track.custom, false, false)
    end
end

-- A live CUSTOM edit: always sent, and mirrored to the aux bus (0) so a
-- preview of the patch there hears it too
function BackendNative:syncCustomPatch(_facade, trackSlot, custom)
    self:_sendCustomPatch(trackSlot, custom, true, true)
end

function BackendNative:_sendCustomPatch(trackSlot, custom, force, mirror)
    if not (self._eng and trackSlot and custom) then return end
    if self._hasCustomCmd == nil then
        self._hasCustomCmd = pcall(function() return self._lib.pocki_cmd_custom_param end)
    end
    if not self._hasCustomCmd then return end
    local resolved = Catalog.resolveCustomCParams(custom)
    self._customSent = self._customSent or {}
    local sent = self._customSent[trackSlot]
    if not force and sent then
        local same = true
        for cIdx = 0, 12 do
            if sent[cIdx] ~= (resolved[cIdx] or 0.0) then same = false; break end
        end
        if same then return end
    end
    sent = sent or {}
    self._customSent[trackSlot] = sent
    for cIdx = 0, 12 do
        local val = resolved[cIdx] or 0.0
        sent[cIdx] = val
        self._lib.pocki_cmd_custom_param(self._eng, trackSlot, cIdx, val)
        if mirror and trackSlot ~= 0 then
            self._lib.pocki_cmd_custom_param(self._eng, 0, cIdx, val)
        end
    end
end

function BackendNative:syncMix(_facade, state)
    if not self._eng then return end
    local mask = 0
    if state.fxBeatRepeat then mask = mask + LIVE_STUTTER end
    if state.fxHalfSpeed  then mask = mask + LIVE_HALF end
    if state.fxLowPass    then mask = mask + LIVE_LP end
    if state.fxBitcrush   then mask = mask + LIVE_CRUSH end

    local beatPhase, barBits = V2Voice.transportPhase(package.loaded["src.looper"])
    mask = mask + barBits

    self._lib.pocki_cmd_master(
        self._eng,
        state.masterVolume or 0.85,
        state.fadeGain or 1.0,
        state.bpm or 115.0,
        state.playing and 1 or 0,
        beatPhase,
        mask
    )

    local tracks = state.tracks or {}
    for slot = 1, 4 do
        local ct = tracks[slot]
        if ct then
            self._lib.pocki_cmd_track_mix(
                self._eng, slot,
                ct.volume or 0.8,
                ct.pan or 0.0,
                ct.muted and 1 or 0,
                ct.pump or 1
            )
        end
    end
end

function BackendNative:update(facade, dt)
    facade:runScheduled()

    if self._opening then self:_checkOpening(facade) end
    if self._retryBlock then self:_retryOpening(facade, dt) end
    -- Poll miniaudio device restart flag (handles headphone reroute / suspend recovery safely)
    if self._lib and self._shimActive == "miniaudio" and not self._opening then
        if self._lib.pocki_host_poll() == 1 and print then
            print("[Pockimusi] miniaudio recovered from device stop/reroute")
        end
    end

    -- Advance Lua-side visual mirrors and reap finished voices
    for i = #self._voices, 1, -1 do
        local v = self._voices[i]
        v:update(dt)
        if v.dead then table.remove(self._voices, i) end
    end

    -- Pull lock-free seqlock telemetry snapshot from C core
    if self._eng and self._telem then
        self._lib.pocki_read_telemetry(self._eng, self._telem)
        local t = self._telem
        self._lastSamplePos    = tonumber(t.sample_pos)
        self._lastActiveVoices = tonumber(t.active_voices)
        self._lastXruns        = tonumber(t.xruns)
        self._lastCmdDrops     = tonumber(t.cmd_drops)
        self._lastNanResets    = tonumber(t.nan_resets)

        -- Once sound is flowing: what the device really gave and the audio
        -- thread's priority, to the log (older libraries don't say)
        if not self._described and self._shimActive == "miniaudio" and self._lastSamplePos > 0 then
            self._described = true
            local okD, desc = pcall(function() return ffi.string(self._lib.pocki_host_describe()) end)
            if okD and print then print("[Pockimusi] sound device: " .. desc) end
        end

        local holdDecay = math_max(0, (dt or 0.016) * 0.75)
        for slot = 1, 4 do
            local m = facade.meters[slot]
            local lv = tonumber(t.track_rms[slot - 1])
            local pk = tonumber(t.track_peak[slot - 1])
            m.level = clamp(lv * 1.4, 0.0, 1.0)
            m.peak  = clamp(pk, 0.0, 1.0)
            m.hold  = math_max(m.peak, math_max(0.0, (m.hold or 0) - holdDecay))
            facade.pumpNow[slot] = tonumber(t.pump_now[slot - 1])
        end
        local mm = facade.meters.master
        local ml = math_max(tonumber(t.master_rms_l), tonumber(t.master_rms_r))
        local mp = math_max(tonumber(t.master_peak_l), tonumber(t.master_peak_r))
        local gr = tonumber(t.limiter_gr) or 0.0
        mm.level = clamp(ml * 1.4, 0.0, 1.0)
        -- Tie master hot indicator to actual limiter gain reduction / brickwall ceiling
        local hotPeak = (gr > 0.025) and math_max(mp, (facade.METER_HOT or 0.9) + 0.05) or mp
        mm.peak  = clamp(hotPeak, 0.0, 1.0)
        mm.hold  = math_max(mm.peak, math_max(0.0, (mm.hold or 0) - holdDecay))
        mm.limiterGr = gr
    end
end

function BackendNative:pumpGain(facade, track)
    local slot = track and track.slot
    return (slot and facade.pumpNow[slot]) or 1.0
end

function BackendNative:panic(_facade)
    self._voices = {}
    self._customSent = nil
    if self._eng then
        self._lib.pocki_reset(self._eng)
    end
end

-- Direct render helper for headless tests & offline export
function BackendNative:render(outBuf, frames)
    if not self._eng then return nil end
    local buf = outBuf or ffi.new("float[?]", frames * 2)
    self._lib.pocki_render(self._eng, buf, frames)
    return buf
end

-- ----------------------------------------------------------------------------
-- On-device Worst-Case DSP Benchmark (isolated temporary engine, safe even on v1)
-- scene: "typical" (default) or "heavy" (4 heaviest patches x 6 voices + mod/space)
-- ----------------------------------------------------------------------------
function BackendNative.runBench(audioSecs, blockFrames, scene)
    return NativeBench.runBench(BackendNative, audioSecs, blockFrames, scene)
end

function BackendNative.createOfflineEngine(seed)
    local lib, path = loadNativeLib()
    if not lib then return nil, nil, nil, NativeLoader.getLastError() or "libpockidsp not found" end
    local sz = tonumber(lib.pocki_mem_size())
    local arena, eng = allocAlignedEngine(sz)
    -- Borrow the live engine's drum bank rather than render another copy
    DrumBankCache.prefill(lib, eng, Config.SAMPLE_RATE, { disk = true })
    lib.pocki_init(eng, Config.SAMPLE_RATE, seed or 1337)
    return lib, eng, arena, path
end

-- Allocate an isolated headless BackendNative instance wrapping its own
-- PockiEngine arena, voice pool, and telemetry struct (for Phase N5 WAV Export).
function BackendNative.newOfflineBackend(seed)
    local lib, eng, arena, pathOrErr = BackendNative.createOfflineEngine(seed)
    if not lib then return nil, pathOrErr end
    local b = setmetatable({
        name              = "native",
        _lib              = lib,
        _libPath          = pathOrErr,
        _arena            = arena,
        _eng              = eng,
        _telem            = ffi.new("PockiTelemetry"),
        _optsBuf          = ffi.new("PockiNoteOpts"),
        _nextVoiceId      = 1,
        _voices           = {},
        _shimActive       = "headless",
        _thread           = nil,
        _lastError        = nil,
        _memBytes         = tonumber(lib.pocki_mem_size()),
        _lastSamplePos    = 0,
        _lastActiveVoices = 0,
        _lastXruns        = 0,
        _lastCmdDrops     = 0,
        _customSent       = {},
        _hasCustomCmd     = nil,
    }, { __index = BackendNative })
    return b, pathOrErr
end

function BackendNative:getDiagnostics()
    local lib, path = loadNativeLib()
    local target = detectPlatform()
    local jitState = "N/A"
    if jit and jit.status then
        jitState = jit.status() and "ON" or "OFF"
    end
    local hostName = "inactive"
    if lib and self._shimActive == "miniaudio" then
        hostName = ffi.string(lib.pocki_host_backend_name())
    elseif self._shimActive == "queueable" then
        hostName = "OpenAL Queueable"
    elseif self._shimActive == "headless" then
        hostName = "headless"
    end
    return {
        available    = lib ~= nil,
        active       = self._eng ~= nil and self._shimActive ~= "none",
        libPath      = path,
        platform     = target,
        jitStatus    = jitState,
        shim         = self._shimActive,
        hostBackend  = hostName,
        memBytes     = lib and tonumber(lib.pocki_mem_size()) or 0,
        patchCount   = lib and queryPatchCount(lib) or 0,
        samplePos    = self._lastSamplePos,
        activeVoices = self._lastActiveVoices,
        xruns        = self._lastXruns,
        cmdDrops     = self._lastCmdDrops,
        nanResets    = self._lastNanResets,
        initMs       = self._initMs,
        lastError    = self._lastError or NativeLoader.getLastError(),
    }
end

BackendNative.NativeVoice = V2Voice
BackendNative._androidInternalDirs = NativeLoader.androidInternalDirs

return BackendNative
