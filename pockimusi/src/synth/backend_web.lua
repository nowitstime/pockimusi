-- ============================================================================
-- src/synth/backend_web.lua — Audio Engine v2 WebAssembly AudioWorklet Backend (Phase N6)
--
-- Drives `pockidsp.wasm` inside `web/pockidsp-worklet.js` via `web/pockidsp-bridge.js`
-- when running in the browser (`love.js`). Implements the full Phase N0 Synth
-- backend contract with zero LuaJIT FFI requirement and zero `love.js` fork:
--
--   • Outgoing commands are batched per frame into a single `@@PDSP:` line
--     emitted through `print` (intercepted by `Module.print` in `pockidsp-bridge.js`).
--   • Incoming telemetry (`sample_pos`, L/R meters, limiter GR, pump, voices,
--     xruns, nan_resets) is read once per frame from Emscripten's in-memory
--     MEMFS file `_pockidsp_telem.txt`.
--   • Automatically scales timestamps & sample_pos between Looper's 44.1 kHz
--     timeline and the browser AudioContext's native hardware sample rate
--     (e.g. 44.1 kHz or 48 kHz).
-- ============================================================================

local Config  = require("src.config")
local Catalog = require("src.synth.catalog")
local V2Voice = require("src.synth.v2_voice")

local clamp      = Config.clamp
local math_floor = math.floor
local math_max   = math.max
local math_min   = math.min
local string_fmt = string.format
local tbl_concat = table.concat

local LIVE_STUTTER     = V2Voice.LIVE_STUTTER
local LIVE_HALF        = V2Voice.LIVE_HALF
local LIVE_LP          = V2Voice.LIVE_LP
local LIVE_CRUSH       = V2Voice.LIVE_CRUSH
local FX_SLOT_BUTTONS  = V2Voice.FX_SLOT_BUTTONS
local DEFAULT_FX_SLOTS = V2Voice.DEFAULT_FX_SLOTS

local function fmtNum(v)
    if v == nil or v ~= v then return "_" end
    if v == math_floor(v) and v >= -1e12 and v <= 1e12 then
        return string_fmt("%.0f", v)
    end
    return string_fmt("%.5g", v)
end

local function eventSampleOf(backend, facade, explicit)
    local s = (explicit and explicit > 0) and explicit
        or (facade and facade._eventSample and facade._eventSample > 0 and facade._eventSample)
        or 0
    if s <= 0 then return 0 end
    return backend:_toWorkletSample(s)
end

local BackendWeb = {
    name = "web",
    PREFIX = "@@PDSP:",
    TELEM_FILE = "_pockidsp_telem.txt",
    _forceAvailable = false, -- test hook for headless LuaJIT verification
    _emit = nil,
    _queue = {},
    _voices = {},
    _nextVoiceId = 1,
    _ready = false,
    _workletSr = 44100,
    _lastSamplePos = 0,
    _lastActiveVoices = 0,
    _lastXruns = 0,
    _lastCmdDrops = 0,
    _lastNanResets = 0,
    _initMs = 0.0,
    _helloSent = false,
}

function BackendWeb.isAvailable()
    if BackendWeb._forceAvailable then return true end
    local osName = love and love.system and love.system.getOS and love.system.getOS()
    return osName == "Web"
end

function BackendWeb:_toWorkletSample(s)
    if not s or s <= 0 then return 0 end
    local sr = self._workletSr or Config.SAMPLE_RATE
    if sr == Config.SAMPLE_RATE then return math_floor(s + 0.5) end
    return math_floor(s * (sr / Config.SAMPLE_RATE) + 0.5)
end

function BackendWeb:_fromWorkletSample(s)
    if not s or s <= 0 then return 0 end
    local sr = self._workletSr or Config.SAMPLE_RATE
    if sr == Config.SAMPLE_RATE then return math_floor(s + 0.5) end
    return math_floor(s * (Config.SAMPLE_RATE / sr) + 0.5)
end

function BackendWeb:_push(cmdStr)
    self._queue[#self._queue + 1] = cmdStr
end

function BackendWeb:_flush()
    if #self._queue == 0 then return end
    local emit = self._emit or print
    if emit then
        emit(self.PREFIX .. tbl_concat(self._queue, ";"))
    end
    self._queue = {}
end

function BackendWeb:_eventSample(facade, explicit)
    return eventSampleOf(self, facade, explicit)
end
-- The worklet's current sample and rate, in the same space as _eventSample
-- (events are converted to worklet samples; _lastSamplePos is kept in Lua's)
function BackendWeb:_eventClock()
    return self:_toWorkletSample(self._lastSamplePos or 0), self._workletSr or Config.SAMPLE_RATE or 44100
end
function BackendWeb:_sendNoteOff(at, vid, dt)
    self:_push(string_fmt("F,%s,%d,%s", fmtNum(at), vid, fmtNum(dt)))
end
function BackendWeb:_sendVoiceResume(at, vid)
    self:_push(string_fmt("U,%s,%d", fmtNum(at), vid))
end
function BackendWeb:_sendVoicePitch(at, vid, semis, rate, instant)
    self:_push(string_fmt("P,%s,%d,%s,%s,%d", fmtNum(at), vid, fmtNum(semis), fmtNum(rate), instant))
end
function BackendWeb:_sendVoiceTone(at, vid, bright, move)
    self:_push(string_fmt("T,%s,%d,%s,%s", fmtNum(at), vid, fmtNum(bright), fmtNum(move)))
end
function BackendWeb:_sendVoiceWobble(at, vid, rateHz, sh, depth, open)
    self:_push(string_fmt("W,%s,%d,%s,%s,%d,%d", fmtNum(at), vid, fmtNum(rateHz), fmtNum(depth), sh, open))
end

function BackendWeb:install(facade)
    facade.patches = {}
    facade.patchOrder = {}
    for i, id in ipairs(Catalog.PATCH_ORDER) do
        facade.patches[id] = Catalog.clonePatch(id)
        facade.patchOrder[i] = id
    end
    facade.drumCatalog = Catalog.cloneDrums()
    facade.KICK_SOUNDS = Catalog.KICK_SOUNDS
end

function BackendWeb:init(facade, opts)
    opts = opts or {}
    self:install(facade)
    self._emit = opts.emit or print
    self._queue = {}
    self._voices = {}
    self._customSent = nil
    self._nextVoiceId = 1
    self._ready = false
    self._workletSr = Config.SAMPLE_RATE or 44100
    self._lastSamplePos = 0
    self._lastActiveVoices = 0
    self._lastXruns = 0
    self._lastCmdDrops = 0
    self._lastNanResets = 0
    self._initMs = 0.0
    self._helloSent = true

    if love and love.filesystem and love.filesystem.createDirectory then
        pcall(love.filesystem.createDirectory, "")
    end
    local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
        and love.filesystem.getSaveDirectory() or ""
    if self._emit then
        self._emit(self.PREFIX .. "HELLO," .. saveDir)
    end
    self:_pollTelemetry(facade, 0.0)
    return true
end

function BackendWeb:shutdown()
    self._queue = {}
    self._voices = {}
    self._ready = false
end

function BackendWeb:preparePatch(facade, id)
    return facade.patches[id]
end

function BackendWeb:noteOn(facade, patchId, semis, vel, opts)
    local patch = facade.patches[patchId] or Catalog.PATCH_BY_ID[patchId]
    if not patch or patch.silent then return nil end
    opts = opts or {}

    local vid = self._nextVoiceId
    self._nextVoiceId = (vid % 0x7FFFFFFE) + 1

    local trackSlot = (opts.track and opts.track.slot) or 0
    local atk   = opts.attack or -1.0
    local rel   = opts.release or -1.0
    local gf    = opts.glideFrom
    local gr    = opts.glideRate or 18.0
    local br    = clamp(opts.bright or 0.5, 0.0, 1.0)
    local mv    = clamp(opts.move or 0.0, 0.0, 1.0)
    local flags = (opts.vibrato and 1 or 0) + (opts.noAttack and 2 or 0)
    local bud   = opts.voiceBudget or opts.voices or 0
    local oct   = opts.register or patch.octave or 4
    local dec   = opts.decay or 1.0
    local vclamp = clamp(vel or 0.8, 0.0, 1.0)
    local at = eventSampleOf(self, facade, opts.atSample)

    self:_push(string_fmt(
        "N,%.0f,%d,%d,%d,%s,%s,%s,%s,%s,%s,%s,%s,%d,%d,%d,%s",
        at, vid, trackSlot, patch.index,
        fmtNum(semis or 0.0), fmtNum(vclamp),
        fmtNum(atk), fmtNum(rel),
        gf ~= nil and fmtNum(gf) or "_",
        fmtNum(gr), fmtNum(br), fmtNum(mv),
        flags, bud, oct, fmtNum(dec)
    ))

    local v = setmetatable({
        id          = vid,
        patch       = patch,
        patchId     = patchId,
        trackSlot   = trackSlot,
        semis       = gf or (semis or 0.0),
        targetSemis = semis or 0.0,
        glideRate   = gr,
        bright      = br,
        move        = mv,
        attackSec   = opts.attack or 0.008,
        sustainLvl  = patch.sustain or 0.60,
        releaseTime = opts.release or patch.release or 0.14,
        releaseFrom = patch.sustain or 0.60,
        vel         = vclamp,
        env         = opts.noAttack and (patch.sustain or 0.60) or 0.0,
        age         = 0.0,
        oneShotDur  = V2Voice.oneShotDuration(patch, opts),
        releasedAt  = nil,
        released    = false,
        dead        = false,
        _facade     = facade,
        _backend    = self,
    }, V2Voice)

    self._voices[#self._voices + 1] = v
    return v
end

function BackendWeb:killAllVoices()
    for _, v in ipairs(self._voices) do v:kill() end
    self._voices = {}
end

function BackendWeb:trigger(facade, soundName, pitchSemis, volume, decayMod, glideFromSemis, _trackVolume, track, tone)
    local trackSlot = (track and track.slot) or 0
    local vel = clamp(volume or 0.8, 0.0, 1.0)
    local at = eventSampleOf(self, facade)

    local drum = Catalog.DRUM_BY_ID[soundName]
    if drum then
        self:_push(string_fmt("D,%.0f,%d,%d,%s,%s,%s,%s",
            at, trackSlot, drum.index,
            fmtNum(pitchSemis or 0.0), fmtNum(vel),
            fmtNum(decayMod or 1.0), fmtNum(tone or 1.0)))
        return nil
    end

    local patch = Catalog.PATCH_BY_ID[soundName]
    if patch and not patch.silent then
        local v = self:noteOn(facade, soundName, pitchSemis or 0.0, vel, {
            track = track,
            glideFrom = glideFromSemis,
            attack = 0.003,
            decay = decayMod or 1.0,
            release = (patch.release or 0.45) * (decayMod or 1.0),
            bright = tone or 0.7,
        })
        -- True one-shot patches (hasLoop ~= true: harp, pluck_nylon, pluck_guitar,
        -- pluck_kalimba, pluck_stab, odd_gong, odd_reverse) decay naturally to
        -- VOICE_OFF in C. Only sustaining patches triggered via trigger() need a
        -- scheduled note-off.
        if v and patch.hasLoop == true then
            if at > 0 then
                local sr = self._workletSr or Config.SAMPLE_RATE
                local offAt = at + math_floor(sr * 0.025)
                self:_push(string_fmt("F,%.0f,%d,%s", offAt, v.id, fmtNum(v.releaseTime)))
                v._schedRelDelay = 0.025
            else
                -- Live trigger (at == 0): defer noteOff via facade clock so
                -- frame/telemetry lag never fires NOTE_OFF on the NOTE_ON sample.
                facade:schedule(0.025, function() v:noteOff(v.releaseTime) end)
            end
        end
        return v
    end
    return nil
end

function BackendWeb:choke() end

function BackendWeb:chokeTrack(facade, track, fadeSec)
    local slot = (type(track) == "table" and track.slot) or (type(track) == "number" and track) or 0
    if slot >= 1 and slot <= 4 then
        local at = eventSampleOf(self, facade)
        self:_push(string_fmt("K,%.0f,%d,%s", at, slot, fmtNum(fadeSec or 0.02)))
        for _, v in ipairs(self._voices) do
            if v.trackSlot == slot and not v.released then
                v:_markReleased(fadeSec or 0.02)
            end
        end
    end
end

function BackendWeb:getSamplePos(facade)
    if not self._polledThisFrame and self._helloSent then
        self._polledThisFrame = true
        self:_pollTelemetry(facade, 0)
    end
    return self._lastSamplePos or 0
end

function BackendWeb:hasHardwareClock()
    return self._ready == true and (self._lastSamplePos or 0) > 0
end

function BackendWeb:supportsSampleTimestamps()
    return self._ready == true
end

function BackendWeb:cancelFuture(_facade, afterSample)
    local after = self:_toWorkletSample(afterSample or 0)
    self:_push(string_fmt("C,%.0f", after))
end

function BackendWeb:ensureDrum() end
function BackendWeb:ensureAllDrums() end
function BackendWeb:noteKick() end
function BackendWeb:startPregen() end
function BackendWeb:stopPregen() end
function BackendWeb:stepPregen() end

function BackendWeb:configureTrackFx(_facade, track)
    if not (track and track.slot) then return end
    local fx = track.fx
    if not fx then return end
    local slots = fx.slots or DEFAULT_FX_SLOTS
    local onMap = fx.on or {}
    local pMap = fx.params or {}
    for s = 1, 4 do
        local id = slots[FX_SLOT_BUTTONS[s]]
        local def = id and Catalog.FX_BY_ID[id]
        local fxIdx = def and def.index or 0
        local on = (id and onMap[id]) and 1 or 0
        local p0 = (id and fx[id]) or (id and Catalog.getFxParamDefault(id, 1)) or 0.5
        local extra = id and pMap[id]
        local p1 = (extra and extra[1]) or (id and Catalog.getFxParamDefault(id, 2)) or 0.5
        local c0, c1, c2 = Catalog.resolveFxCParams(id, p0, p1)
        self:_push(string_fmt("XX,%d,%d,%d,%d,%s,%s,%s",
            track.slot, s - 1, fxIdx, on, fmtNum(c0), fmtNum(c1), fmtNum(c2)))
    end
    -- The track's CUSTOM synth only when it changed since last sent (this runs
    -- on every FX edit, session restore and pattern switch, for all tracks)
    if track.custom then
        self:_sendCustomPatch(track.slot, track.custom, false, false)
    end
end

-- A live CUSTOM edit: always sent, and mirrored to the aux bus (0) so a
-- preview of the patch there hears it too
function BackendWeb:syncCustomPatch(_facade, trackSlot, custom)
    self:_sendCustomPatch(trackSlot, custom, true, true)
end

function BackendWeb:_sendCustomPatch(trackSlot, custom, force, mirror)
    if not (trackSlot and custom) then return end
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
        self:_push(string_fmt("CP,%d,%d,%s", trackSlot, cIdx, fmtNum(val)))
        if mirror and trackSlot ~= 0 then
            self:_push(string_fmt("CP,0,%d,%s", cIdx, fmtNum(val)))
        end
    end
end

function BackendWeb:syncMix(_facade, state)
    local mask = 0
    if state.fxBeatRepeat then mask = mask + LIVE_STUTTER end
    if state.fxHalfSpeed  then mask = mask + LIVE_HALF end
    if state.fxLowPass    then mask = mask + LIVE_LP end
    if state.fxBitcrush   then mask = mask + LIVE_CRUSH end

    local beatPhase, barBits = V2Voice.transportPhase(package.loaded["src.looper"])
    mask = mask + barBits

    self:_push(string_fmt("G,%s,%s,%s,%s,%d,%d",
        fmtNum(state.masterVolume or 0.85),
        fmtNum(state.fadeGain or 1.0),
        fmtNum(state.bpm or 115.0),
        fmtNum(beatPhase),
        state.playing and 1 or 0,
        mask))

    local tracks = state.tracks or {}
    for slot = 1, 4 do
        local ct = tracks[slot]
        if ct then
            self:_push(string_fmt("M,%d,%s,%s,%d,%d",
                slot,
                fmtNum(ct.volume or 0.8),
                fmtNum(ct.pan or 0.0),
                ct.muted and 1 or 0,
                ct.pump or 1))
        end
    end
end

function BackendWeb:_pollTelemetry(facade, dt)
    local fs = love and love.filesystem
    if not (fs and fs.read and fs.getInfo) then return false end
    -- Never read() a file that isn't there yet (the bridge creates it after
    -- HELLO): on love.js a missing-file read raises inside the runtime,
    -- breaks pcall, and boot never reaches the first frame (black screen)
    if not fs.getInfo(self.TELEM_FILE) then return false end
    local ok, text = pcall(fs.read, self.TELEM_FILE)
    if not ok or type(text) ~= "string" or #text == 0 then return false end

    local vals = {}
    for tok in text:gmatch("[^,\r\n]+") do
        vals[#vals + 1] = tonumber(tok) or 0
    end
    if #vals < 24 then return false end

    if vals[1] == -1 then
        -- Browser lacks AudioWorklet or WASM init failed: fall back cleanly to v1
        self._ready = false
        self._voices = {}
        self._queue = {}
        self._customSent = nil
        if facade and facade.backend == self and (not love or love.audio) then
            local loveBackend = require("src.synth.backend_love")
            facade:setBackend(loveBackend, loveBackend.name)
            facade:init()
            facade:startPregen()
            local Looper = package.loaded["src.looper"]
            if Looper and Looper.tracks then
                for i = 1, 4 do
                    if Looper.tracks[i] then facade:configureTrackFx(Looper.tracks[i]) end
                end
            end
        end
        return false
    end

    local wasReady = self._ready
    self._ready            = (vals[1] == 1)
    self._workletSr        = (vals[2] >= 8000 and vals[2] <= 192000) and vals[2] or Config.SAMPLE_RATE
    self._lastSamplePos    = self:_fromWorkletSample(vals[3])
    self._lastActiveVoices = vals[4]
    self._lastXruns        = vals[5]
    self._lastCmdDrops     = vals[6]
    self._lastNanResets    = vals[7]
    self._initMs           = vals[25] or self._initMs

    -- When the browser AudioWorklet first comes online after a user gesture,
    -- force a full mix + 4x4 track FX resync so the fresh WASM instance
    -- matches current session state even if the page sat idle beforehand.
    if self._ready and not wasReady and facade then
        facade._syncCache = nil
        self._customSent = nil   -- the fresh instance has default CUSTOM patches
        if facade.syncState then facade:syncState() end
        self:_flush()
    end

    local holdDecay = math_max(0, (dt or 0.016) * 0.75)
    for slot = 1, 4 do
        local m = facade.meters[slot]
        if m then
            local lv = vals[7 + slot] or 0
            local pk = vals[11 + slot] or 0
            m.level = clamp(lv * 1.4, 0.0, 1.0)
            m.peak  = clamp(pk, 0.0, 1.0)
            m.hold  = math_max(m.peak, math_max(0.0, (m.hold or 0) - holdDecay))
        end
        facade.pumpNow[slot] = vals[20 + slot] or 1.0
    end

    local mm = facade.meters.master
    if mm then
        local ml = math_max(vals[16] or 0, vals[17] or 0)
        local mp = math_max(vals[18] or 0, vals[19] or 0)
        local gr = vals[20] or 0
        mm.level = clamp(ml * 1.4, 0.0, 1.0)
        local hotPeak = (gr > 0.025) and math_max(mp, (facade.METER_HOT or 0.9) + 0.05) or mp
        mm.peak  = clamp(hotPeak, 0.0, 1.0)
        mm.hold  = math_max(mm.peak, math_max(0.0, (mm.hold or 0) - holdDecay))
        mm.limiterGr = gr
    end
    return true
end

function BackendWeb:update(facade, dt)
    facade:runScheduled()

    for i = #self._voices, 1, -1 do
        local v = self._voices[i]
        v:update(dt)
        if v.dead then table.remove(self._voices, i) end
    end

    self:_flush()
    if not self._polledThisFrame then
        self:_pollTelemetry(facade, dt)
    end
    self._polledThisFrame = false
end

function BackendWeb:pumpGain(facade, track)
    local slot = track and track.slot
    return (slot and facade.pumpNow[slot]) or 1.0
end

function BackendWeb:panic(_facade)
    self._customSent = nil
    self._voices = {}
    self._queue = {}
    self:_push("R")
    self:_flush()
end

function BackendWeb:requestDownload(relPath)
    if type(relPath) ~= "string" or #relPath == 0 then return end
    local emit = self._emit or print
    if emit then emit(self.PREFIX .. "DL:" .. relPath) end
end

function BackendWeb:getDiagnostics()
    return {
        available    = self.isAvailable(),
        active       = self._ready == true,
        platform     = "web-wasm",
        jitStatus    = "WASM",
        shim         = "audioworklet",
        hostBackend  = self._ready and string_fmt("AudioWorklet (%d Hz)", self._workletSr or 44100) or "waiting gesture",
        memBytes     = 0,
        samplePos    = self._lastSamplePos,
        activeVoices = self._lastActiveVoices,
        xruns        = self._lastXruns,
        cmdDrops     = self._lastCmdDrops,
        nanResets    = self._lastNanResets,
        initMs       = self._initMs,
        lastError    = nil,
    }
end

return BackendWeb
