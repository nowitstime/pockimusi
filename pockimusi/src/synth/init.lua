-- ============================================================================
-- src/synth/init.lua — Backend-Agnostic Audio Engine Facade (Phase N0)
--
-- Instruments, Looper, Modes, Song and UI talk to audio only through this
-- facade and the Voice handles returned by `Synth:noteOn`. Concrete backends:
--   • backend_love   — v1 LÖVE / OpenAL EFX engine (default fallback)
--   • backend_native — v2 C99 DSP core via LuaJIT FFI (Phase N1+)
--   • backend_web    — v2 C99 DSP core via WASM AudioWorklet (Phase N6+)
-- ============================================================================

local Config  = require("src.config")
local Catalog = require("src.synth.catalog")

local clamp = Config.clamp
local FX_BTNS = { "X", "Y", "A", "B" }

local Synth = {
    Catalog = Catalog,
    -- Shared catalog constants (read by instruments, Looper, Session, UI)
    FX_CATALOG = Catalog.FX_CATALOG,
    FX_BY_ID = Catalog.FX_BY_ID,
    FX_SEND_ORDER = Catalog.FX_SEND_ORDER,
    PUMP_LEVELS = Catalog.PUMP_LEVELS,
    PUMP_FALLBACK_BEATS = Catalog.PUMP_FALLBACK_BEATS,
    CHOKE_GROUP = Catalog.CHOKE_GROUP,
    CHOKEABLE = Catalog.CHOKEABLE,

    -- Sound pools populated on Synth:init()
    patches = {},
    patchOrder = {},
    drumCatalog = {},
    KICK_SOUNDS = {},

    -- Master Live Performance FX & mix state
    fxBeatRepeat = false,
    fxHalfSpeed  = false,
    fxLowPass    = false,
    fxBitcrush   = false,
    masterVolume = 0.85,
    fadeGain     = 1.0,
    METER_HOT    = 0.9,

    -- Level meters: [1..4] = tracks, master = sum. { level, peak, hold }
    meters = {
        { level = 0, peak = 0, hold = 0 }, { level = 0, peak = 0, hold = 0 },
        { level = 0, peak = 0, hold = 0 }, { level = 0, peak = 0, hold = 0 },
        master = { level = 0, peak = 0, hold = 0 },
    },
    pumpNow = { 1.0, 1.0, 1.0, 1.0 },

    -- Frame-resolution scheduler for v1 & cancellable strokes; sample-accurate
    -- timestamp scope (`_eventSample`) for v2 native/web backends (Phase N2)
    clock = 0.0,
    scheduled = {},
    _eventSample = 0,

    backend = nil,
    backendName = nil,
    bootWarning = nil,
    _syncCache = nil,
}

-- Safe silent no-op backend used ONLY when love.audio was disabled for Shim B
-- and the native library failed to load (prevents boot crash loops so the user
-- can still open the Menu and switch AUDIO ENGINE back to V1 LOVE).
local SilentBackend = { name = "silent" }
function SilentBackend:install(facade)
    facade.patches = {}
    facade.patchOrder = {}
    for i, id in ipairs(Catalog.PATCH_ORDER) do
        facade.patches[id] = Catalog.clonePatch(id)
        facade.patchOrder[i] = id
    end
    facade.drumCatalog = Catalog.cloneDrums()
    facade.KICK_SOUNDS = Catalog.KICK_SOUNDS
end
function SilentBackend:init(facade) self:install(facade) end
function SilentBackend:update(facade) facade:runScheduled() end
function SilentBackend:panic() end
function SilentBackend:noteOn() return nil end
function SilentBackend:trigger() return nil end
function SilentBackend:shutdown() end

function Synth:isFilterFx(id)
    return Catalog.isFilterFx(id)
end

-- ============================================================================
-- Backend selection & installation
-- ============================================================================
local function tryLoadBackend(modName)
    local ok, mod = pcall(require, modName)
    if ok and type(mod) == "table" and (not mod.isAvailable or mod.isAvailable()) then
        return mod
    end
    return nil
end

function Synth:setBackend(backend, name)
    if self.backend and self.backend ~= backend and self.backend.uninstall then
        self.backend:uninstall(self)
    end
    self.backend = backend
    self.backendName = name or backend.name or "custom"
    self._syncCache = nil
    if backend.install then backend:install(self) end
    return self.backendName
end

function Synth:selectBackend(want)
    want = want or Config.AUDIO_BACKEND or "auto"
    self.bootWarning = nil
    local chosen
    local nativeErr = nil
    if want == "auto" then
        -- On Web (love.js), prefer Audio Engine v2 via WASM AudioWorklet
        -- (falls back cleanly to backend_love if unavailable). On native
        -- platforms, keep "auto" on v1 until Phase N7 cutover.
        local isWeb = love and love.system and love.system.getOS and love.system.getOS() == "Web"
        if isWeb then
            chosen = tryLoadBackend("src.synth.backend_web")
        end
        if not chosen then
            chosen = (not love or love.audio) and require("src.synth.backend_love") or nil
        end
    elseif want == "native" then
        chosen = tryLoadBackend("src.synth.backend_native")
        if not chosen then
            local okM, mod = pcall(require, "src.synth.backend_native")
            nativeErr = (okM and type(mod) == "table" and mod.getLastError and mod.getLastError())
                or "libpockidsp failed to load"
        end
    elseif want == "web" then
        chosen = tryLoadBackend("src.synth.backend_web")
    end
    if not chosen then
        if love and not love.audio then
            -- Never select backend_love when conf.lua disabled t.modules.audio
            -- (would crash on love.audio.newSource every boot until display.txt is deleted)
            chosen = SilentBackend
            self.bootWarning = "AUDIO V2 FAILED: " .. tostring(nativeErr or "native unavailable")
                .. " - SWITCH AUDIO ENGINE IN MENU"
        else
            chosen = require("src.synth.backend_love")
            if nativeErr then
                self.bootWarning = "AUDIO V2 FAILED (" .. tostring(nativeErr) .. ") - USING V1"
            end
        end
    end
    return self:setBackend(chosen, chosen.name)
end

function Synth:shutdown()
    if self.backend and self.backend.shutdown then
        self.backend:shutdown(self)
    end
end

function Synth:runAudioBench(audioSecs, blockFrames, scene)
    if self.backend and self.backend.runBench then
        return self.backend.runBench(audioSecs, blockFrames, scene)
    end
    local ok, mod = pcall(require, "src.synth.backend_native")
    if not (ok and type(mod) == "table" and mod.runBench) then
        return { ok = false, err = "backend_native unavailable" }
    end
    return mod.runBench(audioSecs, blockFrames, scene)
end

function Synth:getAudioDiagnostics()
    if self.backend and self.backend.getDiagnostics then
        local d = self.backend:getDiagnostics()
        d.engine = self.backendName or "custom"
        return d
    end
    local ok, mod = pcall(require, "src.synth.backend_native")
    local nativeDiag = (ok and type(mod) == "table" and mod.getDiagnostics) and mod:getDiagnostics() or {
        available = false, active = false, shim = "none", hostBackend = "unavailable", memBytes = 0, xruns = 0,
    }
    nativeDiag.engine = self.backendName or "love"
    return nativeDiag
end

-- ============================================================================
-- Mix & live FX setters + per-frame diff sync for native/web backends
-- ============================================================================
function Synth:setMasterVolume(v)
    self.masterVolume = clamp(v or 0.85, 0.0, 1.0)
end

function Synth:setFadeGain(g)
    self.fadeGain = clamp(g or 1.0, 0.0, 1.0)
end

function Synth:setLiveFx(stutter, half, lowPass, bitcrush)
    self.fxBeatRepeat = stutter and true or false
    self.fxHalfSpeed  = half and true or false
    self.fxLowPass    = lowPass and true or false
    self.fxBitcrush   = bitcrush and true or false
end

-- Diff mix/transport/FX state against last push and notify backend:syncMix
-- whenever any value changed (covers both explicit setters and direct writes).
function Synth:syncState(looper)
    local backend = self.backend
    if not (backend and backend.syncMix) then return false end
    local Looper = looper or package.loaded["src.looper"]
    local c = self._syncCache
    if not c then
        c = { tracks = {} }
        for slot = 1, 4 do
            c.tracks[slot] = { fx = { {}, {}, {}, {} } }
        end
        self._syncCache = c
    end

    local dirty = false
    local bpm = Looper and Looper.bpm or Config.DEFAULT_BPM
    local playing = Looper and Looper.playing and true or false
    local syncRev = Looper and Looper._syncRev or 0
    if c.masterVolume ~= self.masterVolume or c.fadeGain ~= self.fadeGain
        or c.fxBeatRepeat ~= self.fxBeatRepeat or c.fxHalfSpeed ~= self.fxHalfSpeed
        or c.fxLowPass ~= self.fxLowPass or c.fxBitcrush ~= self.fxBitcrush
        or c.bpm ~= bpm or c.playing ~= playing or c.syncRev ~= syncRev then
        c.masterVolume, c.fadeGain = self.masterVolume, self.fadeGain
        c.fxBeatRepeat, c.fxHalfSpeed = self.fxBeatRepeat, self.fxHalfSpeed
        c.fxLowPass, c.fxBitcrush = self.fxLowPass, self.fxBitcrush
        c.bpm, c.playing, c.syncRev = bpm, playing, syncRev
        dirty = true
    end

    local tracks = Looper and Looper.tracks
    for slot = 1, 4 do
        local trk = tracks and tracks[slot]
        local ct = c.tracks[slot]
        local vol = trk and trk.volume or 0.8
        local pan = trk and trk.pan or 0.0
        -- Track mute is a sequencer mute (Looper skips recorded playback and
        -- releases sounding playback notes), so keep the DSP track bus open
        -- for live playing over muted tracks, previews, and natural FX tails.
        local muted = false
        local pump = trk and trk.pump or 1
        if ct.volume ~= vol or ct.pan ~= pan or ct.muted ~= muted or ct.pump ~= pump then
            ct.volume, ct.pan, ct.muted, ct.pump = vol, pan, muted, pump
            dirty = true
        end

        -- Diff per-track FX slots, on/off switches, and amounts directly
        -- (zero string/table allocations per frame) so session loads and
        -- pattern switches always sync Track FX into native/web backends.
        local fx = trk and trk.fx
        if fx and backend.configureTrackFx then
            local fxDirty = false
            local slots = fx.slots
            local onMap = fx.on
            local cfx = ct.fx
            local pMap = fx.params
            for s = 1, 4 do
                local btn = FX_BTNS[s]
                local id = (slots and slots[btn]) or ""
                local on = (onMap and id ~= "" and onMap[id]) and true or false
                local amt = (id ~= "" and fx[id]) or 0.5
                local extra = (pMap and id ~= "") and pMap[id] or nil
                local p2 = extra and extra[1] or nil
                local cs = cfx[s]
                if cs.id ~= id or cs.on ~= on or cs.amt ~= amt or cs.p2 ~= p2 then
                    cs.id, cs.on, cs.amt, cs.p2 = id, on, amt, p2
                    fxDirty = true
                end
            end
            if fxDirty then
                backend:configureTrackFx(self, trk)
            end
        end
    end

    if dirty then
        backend:syncMix(self, c)
    end
    return dirty
end

-- ============================================================================
-- Sample-Accurate Timestamp Scope & Scheduler (Phase N2)
-- ============================================================================
function Synth:withTimestamp(atSample, fn)
    local prev = self._eventSample
    self._eventSample = atSample or 0
    local ok, a, b, c = pcall(fn)
    self._eventSample = prev
    if not ok then error(a, 0) end
    return a, b, c
end

function Synth:getSamplePos()
    if self.backend and self.backend.getSamplePos then
        return self.backend:getSamplePos(self)
    end
    return 0
end

function Synth:hasHardwareClock()
    if self.backend and self.backend.hasHardwareClock then
        return self.backend:hasHardwareClock(self)
    end
    return false
end

function Synth:supportsSampleTimestamps()
    if self.backend and self.backend.supportsSampleTimestamps then
        return self.backend:supportsSampleTimestamps(self)
    end
    return false
end

function Synth:cancelFuture(afterSample)
    if self.backend and self.backend.cancelFuture then
        return self.backend:cancelFuture(self, afterSample)
    end
end

-- How far ahead of the audio a held (cancellable) job goes to the engine:
-- one block plus two frames, at least 24 ms, so it lands before its sample
function Synth:scheduleLead()
    local dt = self._frameDt or (1 / 60)
    return (Config.NATIVE_BLOCK_FRAMES or 256)
        + math.floor(math.max(0.024, 2 * dt) * (Config.SAMPLE_RATE or 44100) + 0.5)
end

function Synth:schedule(delay, fn, cancellable)
    delay = math.max(0.0, delay or 0.0)
    if self:supportsSampleTimestamps() then
        local base = (self._eventSample and self._eventSample > 0)
            and self._eventSample
            or (self:getSamplePos() + (Config.NATIVE_BLOCK_FRAMES or 256))
        local target = base + math.floor(delay * Config.SAMPLE_RATE + 0.5)
        if not cancellable then return self:withTimestamp(target, fn) end
        -- Cancellable (a strum's later strings): held here so a damp can still
        -- drop it, then run shortly before it is due with its exact sample, so
        -- it sounds in time, after a first string that was timestamped ahead
        table.insert(self.scheduled, { at = self.clock + delay, sample = target, fn = fn })
        return
    end
    table.insert(self.scheduled, { at = self.clock + delay, fn = fn })
end

function Synth:runScheduled()
    local list = self.scheduled
    local n = #list
    if n == 0 then return end
    local due, keep, horizon = nil, 0, nil
    for i = 1, n do
        local job = list[i]
        local ready = job.at <= self.clock
        if not ready and job.sample then
            horizon = horizon or (self:getSamplePos() + self:scheduleLead())
            ready = job.sample <= horizon
        end
        if ready then
            due = due or {}
            due[#due + 1] = job
        else
            keep = keep + 1
            list[keep] = job
        end
    end
    if not due then return end
    for i = keep + 1, n do list[i] = nil end
    -- in the order they were scheduled; jobs they schedule wait for next time
    for _, job in ipairs(due) do
        if job.sample then self:withTimestamp(job.sample, job.fn) else job.fn() end
    end
end

-- ============================================================================
-- Public backend-delegated facade methods
-- ============================================================================
function Synth:init()
    return self.backend:init(self)
end

function Synth:update(dt, looper)
    self.clock = self.clock + dt
    self._frameDt = dt
    self:syncState(looper)
    return self.backend:update(self, dt)
end

function Synth:panic()
    self.scheduled = {}
    return self.backend:panic(self)
end

function Synth:preparePatch(id, voices)
    if self.backend.preparePatch then
        return self.backend:preparePatch(self, id, voices)
    end
    return self.patches[id]
end

function Synth:noteOn(patchId, semis, vel, opts)
    return self.backend:noteOn(self, patchId, semis, vel, opts)
end

function Synth:killAllVoices()
    if self.backend.killAllVoices then
        return self.backend:killAllVoices(self)
    end
end

function Synth:trigger(soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
    return self.backend:trigger(self, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
end

function Synth:choke(soundName)
    if self.backend.choke then
        return self.backend:choke(self, soundName)
    end
end

function Synth:chokeTrack(track, fadeSec)
    if self.backend.chokeTrack then
        return self.backend:chokeTrack(self, track, fadeSec)
    end
end

function Synth:ensureDrum(id)
    if self.backend.ensureDrum then
        return self.backend:ensureDrum(self, id)
    end
end

function Synth:ensureAllDrums()
    if self.backend.ensureAllDrums then
        return self.backend:ensureAllDrums(self)
    end
end

function Synth:configureTrackFx(track)
    if self.backend.configureTrackFx then
        return self.backend:configureTrackFx(self, track)
    end
end

function Synth:syncCustomPatch(trackSlot, custom)
    if self.backend.syncCustomPatch then
        return self.backend:syncCustomPatch(self, trackSlot, custom)
    end
end

function Synth:noteKick(track)
    if self.backend.noteKick then
        return self.backend:noteKick(self, track)
    end
end

function Synth:pumpGain(track)
    if self.backend.pumpGain then
        return self.backend:pumpGain(self, track)
    end
    local slot = track and track.slot
    return slot and self.pumpNow[slot] or 1.0
end

function Synth:startPregen()
    if self.backend.startPregen then
        return self.backend:startPregen(self)
    end
end

function Synth:stopPregen()
    if self.backend.stopPregen then
        return self.backend:stopPregen(self)
    end
end

function Synth:stepPregen(budget)
    if self.backend.stepPregen then
        return self.backend:stepPregen(self, budget)
    end
end

-- Install default backend at require time so v1 constants/helpers are ready
Synth:selectBackend(Config.AUDIO_BACKEND)

return Synth
