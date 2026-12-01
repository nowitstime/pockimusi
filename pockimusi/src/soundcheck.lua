-- ============================================================================
-- src/soundcheck.lua — Phase N2b: Loudness-Matched V1 vs V2 A/B Sound Check
--
-- Menu-only audition and ear sign-off tool for every sound in the catalog
-- (34 pitched patches, 40 drums, 7 breaks). Never touches session, autosave,
-- or track state.
--
-- Architecture:
--   • V2 side renders offline in an isolated headless PockiEngine (via
--     BackendNative.createOfflineEngine) into a cached LÖVE SoundData/Source.
--   • V1 side plays the exact same fixed phrase live through backend_love.
--   • Loudness matching uses committed v1_levels.lua + measured V2 RMS and
--     attenuates the louder side (never > 1.0 gain, ±18 dB cap) so matching
--     works identically on OpenAL Soft (Windows/Android/RG35XX) without clipping.
--   • Verdicts & multi-select tags persist immediately to soundcheck.txt in
--     the save dir and auto-invalidate (preserving prev=) when a sound's
--     catalog `v2` status changes.
-- ============================================================================

local Config  = require("src.config")
local Catalog = require("src.synth.catalog")
local Breaks  = require("src.breaks")
local Input   = require("src.input")
local Synth   = require("src.synth")
local Looper  = require("src.looper")

local okFfi, ffi = pcall(require, "ffi")
local okV1, V1Levels = pcall(require, "src.synth.v1_levels")
if not okV1 or type(V1Levels) ~= "table" then V1Levels = {} end
local okV2H, V2Hashes = pcall(require, "src.synth.v2_hashes")
if not okV2H or type(V2Hashes) ~= "table" then V2Hashes = {} end

local math_floor = math.floor
local math_max   = math.max
local math_min   = math.min
local math_abs   = math.abs
local math_sqrt  = math.sqrt
local math_log   = math.log
local clamp      = Config.clamp

local LOG10 = math_log(10.0)
local function log10(x) return math_log(x) / LOG10 end

local SoundCheck = {
    SAVE_FILE = "soundcheck.txt",
    MAX_CACHE = 10,             -- LRU cap (~7 MB max on RG35XX Plus)
    MAX_MATCH_DB = 18.0,
    V2_SEED = 1337,
    -- Sounds whose render changed after the N3 ear sign-off (before `h=` existed)
    LEGACY_INVALIDATE = { pluck_stab = true },

    -- Future N4/N5 extension hooks (populated when FX/Export checks land)
    FUTURE_GROUPS = { "FX", "EXPORT" },
    extraGroups = {},

    VERDICTS = { false, "OK", "OFF", "GREAT" }, -- false = unchecked ("—")
    TAGS = {
        "TOO DULL", "TOO BRIGHT", "TOO QUIET", "TOO LOUD",
        "WRONG CHARACTER", "CLICKS", "TOO SHORT", "TOO LONG",
        "THIN", "MUDDY", "PITCH OFF",
    },

    GROUP_ORDER = { "BASS", "LEAD", "PAD", "PLUCK", "ODD", "CUSTOM", "DRUMS", "BREAKS" },
    GROUP_INST_COLOR = {
        BASS   = "bass",
        LEAD   = "lead",
        PAD    = "pad",
        PLUCK  = "harp",
        ODD    = "slide",
        CUSTOM = "lead",
        DRUMS  = "drums",
        BREAKS = "breaks",
    },

    -- Active UI state
    active = false,
    groups = {},                -- built from Catalog + Breaks
    itemById = {},
    groupIdx = 1,
    soundIdx = {},              -- per-group cursor (1..#items)
    phraseIdx = 1,
    side = "V1",                -- "V1" or "V2"
    matchOn = true,
    blind = false,
    blindSwap = {},             -- soundId -> bool (true = Side 1 is V2, Side 2 is V1)
    tagCursor = 1,              -- 1..#TAGS
    records = {},               -- soundId -> { verdict, tags = { [tag]=true }, v2, prev }

    -- Runtime playback / renderer state
    playingSide = nil,          -- "V1" | "V2" | nil
    playTime = 0.0,
    playDuration = 0.0,
    v1Events = nil,
    v1Cursor = 1,
    v1Voices = {},              -- slot -> Voice handle
    v1Vol = 1.0,
    v2Source = nil,
    v2Available = false,
    v2Error = nil,
    lastRawDb = nil,
    lastMatchGain = 1.0,
    audioError = nil,           -- non-nil when love.audio is off (V2 + MINIAUDIO)
    v1NeedsLove = false,        -- true when active engine ~= "love"
    statusMsg = nil,
    statusTimer = 0.0,

    -- Isolated offline V2 engine + bounded LRU cache
    _v2Lib = nil,
    _v2Eng = nil,
    _v2Arena = nil,
    _v2Buf = nil,
    _v2Opts = nil,
    _cache = {},                -- key -> entry
    _cacheOrder = {},           -- LRU order (oldest first)
    _wasLooperPlaying = false,
    _dryTrack = {
        id = 1, slot = 1, volume = 0.80, pan = 0.0, muted = false, pump = 1,
        fx = {
            slots = { X = "tone", Y = "drive", A = "echo", B = "space" },
            tone = 0.5, drive = 0.5, echo = 0.4, space = 0.5,
            on = { tone = false, drive = false, echo = false, space = false },
        },
    },
}

local MAX_GAIN = 10 ^ (SoundCheck.MAX_MATCH_DB / 20.0)
local MIN_GAIN = 1.0 / MAX_GAIN

-- ============================================================================
-- Catalog group & phrase assembly
-- ============================================================================
function SoundCheck:rebuildCatalog()
    local byGroup = {}
    for _, g in ipairs(self.GROUP_ORDER) do
        byGroup[g] = { id = g, label = g, instColor = self.GROUP_INST_COLOR[g], items = {} }
    end

    self.itemById = {}

    for _, p in ipairs(Catalog.PATCHES) do
        local g = byGroup[p.group]
        if g then
            local item = {
                id    = p.id,
                label = p.label or p.id,
                full  = p.full or p.label or p.id,
                kind  = "patch",
                group = p.group,
                v2    = p.v2 or "placeholder",
                hash  = V2Hashes[p.id],
                def   = p,
            }
            g.items[#g.items + 1] = item
            self.itemById[item.id] = item
        end
    end

    for _, d in ipairs(Catalog.DRUMS) do
        local item = {
            id    = d.id,
            label = d.short or d.id,
            full  = d.full or d.short or d.id,
            kind  = "drum",
            group = "DRUMS",
            v2    = d.v2 or "placeholder",
            hash  = V2Hashes[d.id],
            def   = d,
        }
        byGroup.DRUMS.items[#byGroup.DRUMS.items + 1] = item
        self.itemById[item.id] = item
    end

    for _, b in ipairs(Breaks.LIST) do
        local item = {
            id    = b.id,
            label = b.name or b.id,
            full  = (b.name or b.id) .. " (" .. (b.kit or "KIT") .. ")",
            kind  = "break",
            group = "BREAKS",
            v2    = b.v2 or "placeholder",
            hash  = V2Hashes[b.id],
            def   = b,
        }
        byGroup.BREAKS.items[#byGroup.BREAKS.items + 1] = item
        self.itemById[item.id] = item
    end

    self.groups = {}
    for i, gId in ipairs(self.GROUP_ORDER) do
        self.groups[i] = byGroup[gId]
        if not self.soundIdx[gId] or self.soundIdx[gId] > #byGroup[gId].items then
            self.soundIdx[gId] = 1
        end
    end
    for _, extra in ipairs(self.extraGroups) do
        self.groups[#self.groups + 1] = extra
        if not self.soundIdx[extra.id] then self.soundIdx[extra.id] = 1 end
    end
end

-- Hook for Phase N4 (FX) and Phase N5 (EXPORT) groups
function SoundCheck:registerExtraGroup(groupDef)
    if not (groupDef and groupDef.id and groupDef.items) then return end
    for i, g in ipairs(self.extraGroups) do
        if g.id == groupDef.id then
            self.extraGroups[i] = groupDef
            self:rebuildCatalog()
            return
        end
    end
    self.extraGroups[#self.extraGroups + 1] = groupDef
    self:rebuildCatalog()
end

-- Valid phrase list for any sound item
function SoundCheck.phrasesFor(item)
    if not item then return { "NOTE" } end
    if item.kind == "patch" then
        local p = item.def or {}
        if p.silent then return { "NOTE" } end
        local list = { "NOTE" }
        if item.group ~= "BASS" then list[#list + 1] = "CHORD" end
        list[#list + 1] = "LINE"
        list[#list + 1] = "BEND"
        list[#list + 1] = "VEL"
        if p.hasBright then list[#list + 1] = "TONE" end
        return list
    elseif item.kind == "drum" then
        return { "HIT", "GROOVE", "FAST" }
    elseif item.kind == "break" then
        return { "120", "174" }
    end
    return { "NOTE" }
end

local function addDrumGroove(events, item, bpm)
    local stepSec = (60.0 / bpm) / 4.0 -- 1/16 note
    local cat = item.def and item.def.cat or "PERC"
    local id  = item.id
    local function hit(step, drumId, vel)
        events[#events + 1] = { t = step * stepSec, kind = "drum", drumId = drumId, semis = 0, vel = vel, decay = 1.0, tone = 0.85 }
    end

    for bar = 0, 1 do
        local o = bar * 16
        if cat == "KICK" then
            -- Auditioned kick on 1, "and" of 2, 3, and bar-2 syncopation + hat/snare bed
            hit(o + 0,  id, 0.95)
            hit(o + 6,  id, 0.78)
            hit(o + 10, id, 0.90)
            if bar == 1 then hit(o + 14, id, 0.75) end
            hit(o + 4,  "snare_analog", 0.72)
            hit(o + 12, "snare_analog", 0.75)
            for s = 0, 14, 2 do hit(o + s, "hat_closed", (s % 4 == 0) and 0.55 or 0.35) end
        elseif cat == "SNARE" or cat == "CLAP" then
            -- Auditioned snare/clap on backbeats 2 & 4 + ghost hits over kick/hat bed
            hit(o + 0,  "kick_909", 0.80)
            hit(o + 10, "kick_909", 0.75)
            hit(o + 4,  id, 0.95)
            hit(o + 7,  id, 0.45)
            hit(o + 12, id, 0.95)
            if bar == 1 then hit(o + 15, id, 0.55) end
            for s = 0, 14, 2 do hit(o + s, "hat_closed", (s % 4 == 0) and 0.50 or 0.32) end
        elseif cat == "HAT" then
            -- Auditioned hat on driving 8ths/16ths over steady kick/snare bed
            hit(o + 0,  "kick_909", 0.78)
            hit(o + 10, "kick_909", 0.74)
            hit(o + 4,  "snare_analog", 0.72)
            hit(o + 12, "snare_analog", 0.74)
            for s = 0, 14, 2 do hit(o + s, id, (s % 4 == 0) and 0.90 or 0.58) end
            hit(o + 7, id, 0.45); hit(o + 15, id, 0.65)
        else
            -- CYM / TOM / PERC / BELL / FX featured prominently over kick + hat bed
            hit(o + 0,  "kick_909", 0.76)
            hit(o + 8,  "kick_909", 0.72)
            hit(o + 4,  "hat_closed", 0.45)
            hit(o + 12, "hat_closed", 0.45)
            hit(o + 2,  id, 0.85)
            hit(o + 6,  id, 0.65)
            hit(o + 10, id, 0.95)
            hit(o + 14, id, 0.78)
        end
    end
    return 32 * stepSec + 0.40
end

-- Build a fixed deterministic event list shared by BOTH V1 live and V2 offline
function SoundCheck.buildPhrase(item, phraseId)
    local events = {}
    local duration = 1.8

    if item.kind == "patch" then
        local p = item.def or {}
        local id = item.id
        if phraseId == "NOTE" then
            events[#events + 1] = { t = 0.0, kind = "noteOn", slot = 1, patchId = id, semis = 0, vel = 0.85, bright = 0.55, move = 0.35 }
            events[#events + 1] = { t = 1.0, kind = "noteOff", slot = 1 }
            duration = 1.8
        elseif phraseId == "CHORD" then
            local chord = { 0, 4, 7 }
            for i, semi in ipairs(chord) do
                events[#events + 1] = { t = (i - 1) * 0.015, kind = "noteOn", slot = i, patchId = id, semis = semi, vel = 0.72, bright = 0.55, move = 0.35 }
                events[#events + 1] = { t = 1.5, kind = "noteOff", slot = i }
            end
            duration = 2.4
        elseif phraseId == "LINE" then
            -- 8-note musical phrase at 120 BPM (eighth notes = 0.25s), staccato + legato
            local notes = {
                { s = 0, v = 0.85, g = 0.14 }, { s = 0, v = 0.70, g = 0.12 },
                { s = 3, v = 0.80, g = 0.24 }, { s = 5, v = 0.86, g = 0.24 },
                { s = 7, v = 0.92, g = 0.24 }, { s = 5, v = 0.76, g = 0.14 },
                { s = 3, v = 0.80, g = 0.24 }, { s = 2, v = 0.85, g = 0.35 },
            }
            for i, n in ipairs(notes) do
                local t0 = (i - 1) * 0.25
                events[#events + 1] = { t = t0, kind = "noteOn", slot = i, patchId = id, semis = n.s, vel = n.v, bright = 0.55, move = 0.35 }
                events[#events + 1] = { t = t0 + n.g, kind = "noteOff", slot = i }
            end
            duration = 2.6
        elseif phraseId == "BEND" then
            local fast = not p.hasLoop
            local tUp   = fast and 0.08 or 0.25
            local tBack = fast and 0.28 or 0.75
            local tOff  = fast and 0.85 or 1.25
            events[#events + 1] = { t = 0.0,   kind = "noteOn",  slot = 1, patchId = id, semis = 0, vel = 0.85, bright = 0.55, move = 0.30 }
            events[#events + 1] = { t = tUp,   kind = "pitch",   slot = 1, semis = 2, rate = 14 }
            events[#events + 1] = { t = tBack, kind = "pitch",   slot = 1, semis = 0, rate = 14 }
            events[#events + 1] = { t = tOff,  kind = "noteOff", slot = 1 }
            duration = fast and 1.4 or 1.9
        elseif phraseId == "VEL" then
            local vels = { 0.2, 0.5, 0.8, 1.0 }
            for i, v in ipairs(vels) do
                local t0 = (i - 1) * 0.50
                events[#events + 1] = { t = t0,        kind = "noteOn",  slot = i, patchId = id, semis = 0, vel = v, bright = 0.55, move = 0.35 }
                events[#events + 1] = { t = t0 + 0.35, kind = "noteOff", slot = i }
            end
            duration = 2.4
        elseif phraseId == "TONE" then
            events[#events + 1] = { t = 0.0, kind = "noteOn", slot = 1, patchId = id, semis = 0, vel = 0.85, bright = 0.0, move = 0.0 }
            for k = 1, 20 do
                events[#events + 1] = { t = k * 0.05, kind = "tone", slot = 1, bright = k / 20.0, move = 0.0 }
            end
            for k = 1, 20 do
                events[#events + 1] = { t = 1.0 + k * 0.05, kind = "tone", slot = 1, bright = 1.0, move = k / 20.0 }
            end
            events[#events + 1] = { t = 2.0, kind = "noteOff", slot = 1 }
            duration = 2.7
        end
    elseif item.kind == "drum" then
        if phraseId == "HIT" then
            local vels = { 0.3, 0.6, 1.0 }
            for i, v in ipairs(vels) do
                events[#events + 1] = { t = (i - 1) * 0.60, kind = "drum", drumId = item.id, semis = 0, vel = v, decay = 1.0, tone = 0.85 }
            end
            duration = 2.0
        elseif phraseId == "GROOVE" then
            duration = addDrumGroove(events, item, 120)
        elseif phraseId == "FAST" then
            duration = addDrumGroove(events, item, 174)
        end
    elseif item.kind == "break" then
        local bpm = (phraseId == "174") and 174 or 120
        local brk = item.def
        local loops = (brk.bars == 1) and 2 or 1
        local hits = Breaks.renderHits(brk.id, brk.kit, bpm, loops)
        for _, h in ipairs(hits) do
            events[#events + 1] = { t = h[1], kind = "drum", drumId = h[2], vel = h[3], semis = h[4] or 0, decay = 1.0, tone = 0.85 }
        end
        local secPerBar = (60.0 / bpm) * 4.0
        duration = secPerBar * brk.bars * loops + 0.40
    end

    table.sort(events, function(a, b)
        if a.t ~= b.t then return a.t < b.t end
        return (a.slot or 0) < (b.slot or 0)
    end)

    return {
        id = phraseId,
        label = (item.kind == "break") and (phraseId .. " BPM") or phraseId,
        duration = duration,
        events = events,
    }
end

-- ============================================================================
-- Loudness matching (±18 dB cap; attenuates louder side so gain never > 1.0)
-- ============================================================================
function SoundCheck.computeMatchGain(v1Rms, v2Rms, matchOn)
    if not (v1Rms and v2Rms and v1Rms > 1e-6 and v2Rms > 1e-6) then
        return 1.0, nil, 1.0, 1.0
    end
    local rawDb = 20.0 * log10(v2Rms / v1Rms)
    if not matchOn then
        return 1.0, rawDb, 1.0, 1.0
    end
    local gain = clamp(v1Rms / v2Rms, MIN_GAIN, MAX_GAIN)
    local v2Vol = math_min(1.0, gain)
    local v1Vol = math_min(1.0, 1.0 / gain)
    return gain, rawDb, v1Vol, v2Vol
end

function SoundCheck.getV1Rms(soundId, phraseId)
    local byPhrase = V1Levels[soundId]
    return byPhrase and byPhrase[phraseId] or nil
end

-- ============================================================================
-- Isolated headless V2 offline renderer + bounded LRU cache
-- ============================================================================
function SoundCheck:_ensureV2Engine()
    if self._v2Lib and self._v2Eng then return true end
    local okMod, BN = pcall(require, "src.synth.backend_native")
    if not (okMod and type(BN) == "table" and BN.createOfflineEngine) then
        self.v2Available = false
        self.v2Error = "backend_native unavailable"
        return false
    end
    local lib, eng, arena, errOrPath = BN.createOfflineEngine(self.V2_SEED)
    if not lib then
        self.v2Available = false
        self.v2Error = tostring(errOrPath or "libpockidsp not found")
        return false
    end
    self._v2Lib = lib
    self._v2Eng = eng
    self._v2Arena = arena
    self._v2Buf = ffi.new("float[?]", 256 * 2)
    self._v2Opts = ffi.new("PockiNoteOpts")
    self.v2Available = true
    self.v2Error = nil
    return true
end

function SoundCheck:_clearCache()
    for _, entry in pairs(self._cache) do
        if entry.source and entry.source.stop then pcall(entry.source.stop, entry.source) end
    end
    self._cache = {}
    self._cacheOrder = {}
end

function SoundCheck:_cachePut(key, entry)
    if self._cache[key] then
        for i, k in ipairs(self._cacheOrder) do
            if k == key then table.remove(self._cacheOrder, i); break end
        end
    elseif #self._cacheOrder >= self.MAX_CACHE then
        local oldest = table.remove(self._cacheOrder, 1)
        local old = oldest and self._cache[oldest]
        if old and old.source and old.source.stop then pcall(old.source.stop, old.source) end
        if oldest then self._cache[oldest] = nil end
    end
    self._cache[key] = entry
    self._cacheOrder[#self._cacheOrder + 1] = key
end

function SoundCheck:_cacheTouch(key)
    local entry = self._cache[key]
    if not entry then return nil end
    for i, k in ipairs(self._cacheOrder) do
        if k == key then
            table.remove(self._cacheOrder, i)
            self._cacheOrder[#self._cacheOrder + 1] = key
            break
        end
    end
    return entry
end

-- Offline V2 render of (item, phraseId). Returns:
--   { ok, rms, peak, finite, frames, hash, soundData, source, duration }
function SoundCheck:renderV2(item, phraseId, opts)
    opts = opts or {}
    local key = item.id .. ":" .. phraseId
    if not opts.noCache then
        local hit = self:_cacheTouch(key)
        if hit then return hit end
    end
    if not self:_ensureV2Engine() then
        return { ok = false, err = self.v2Error or "libpockidsp not found" }
    end

    local lib = self._v2Lib
    local eng = self._v2Eng
    local buf = self._v2Buf
    local cOpts = self._v2Opts
    local SR = Config.SAMPLE_RATE
    local phrase = self.buildPhrase(item, phraseId)
    local totalFrames = math_max(256, math_floor(phrase.duration * SR + 0.5))

    -- Fresh deterministic engine state matching v1 dry mix levels
    lib.pocki_init(eng, SR, self.V2_SEED)
    lib.pocki_cmd_master(eng, 0.85, 1.0, 120.0, 1, 0.0, 0)
    lib.pocki_cmd_track_mix(eng, 1, 0.80, 0.0, 0, 0)

    local sd, sdOut = nil, nil
    if not opts.noSoundData and love and love.sound and love.sound.newSoundData then
        sd = love.sound.newSoundData(totalFrames, SR, 16, 2)
        local ptr = okFfi and sd.getFFIPointer and sd:getFFIPointer()
        if ptr then sdOut = ffi.cast("int16_t *", ptr) end
    end

    local events = phrase.events
    local evIdx = 1
    local evCount = #events
    local nextVid = 1
    local slotVid = {}

    local function pushEvent(ev, atSample)
        if ev.kind == "noteOn" then
            local patchDef = Catalog.PATCH_BY_ID[ev.patchId]
            local patchIdx = patchDef and patchDef.index or 1
            local vid = nextVid; nextVid = nextVid + 1
            slotVid[ev.slot or 1] = vid
            cOpts.attack_sec  = -1.0
            cOpts.glide_from  = 0.0 / 0.0
            cOpts.glide_rate  = 18.0
            cOpts.bright      = ev.bright or 0.55
            cOpts.move        = ev.move or 0.35
            cOpts.vibrato     = 0
            cOpts.no_attack   = 0
            cOpts.register_oct = patchDef and patchDef.octave or 4
            cOpts.release_sec = patchDef and patchDef.release or 0.15
            cOpts.decay_mod   = 1.0
            lib.pocki_cmd_note_on(eng, atSample, vid, 1, patchIdx, ev.semis or 0, ev.vel or 0.85, cOpts)
        elseif ev.kind == "noteOff" then
            local vid = slotVid[ev.slot or 1]
            if vid then
                lib.pocki_cmd_note_off(eng, atSample, vid, 0.0)
                slotVid[ev.slot or 1] = nil
            end
        elseif ev.kind == "pitch" then
            local vid = slotVid[ev.slot or 1]
            if vid then
                lib.pocki_cmd_voice_pitch(eng, atSample, vid, ev.semis or 0, ev.rate or 14, 0)
            end
        elseif ev.kind == "tone" then
            local vid = slotVid[ev.slot or 1]
            if vid then
                lib.pocki_cmd_voice_tone(eng, atSample, vid, ev.bright or 0.5, ev.move or 0.0)
            end
        elseif ev.kind == "drum" then
            local dDef = Catalog.DRUM_BY_ID[ev.drumId]
            if dDef then
                lib.pocki_cmd_drum(eng, atSample, 1, dDef.index, ev.semis or 0, ev.vel or 0.85, ev.decay or 1.0, ev.tone or 0.85)
            end
        end
    end

    local sumSq = 0.0
    local peak  = 0.0
    local finite = true
    local hash = 17 -- exact integer rolling hash over quantized int16 samples
    local rendered = 0
    local blockF = 256

    while rendered < totalFrames do
        local n = math_min(blockF, totalFrames - rendered)
        local blockEnd = rendered + n
        while evIdx <= evCount do
            local ev = events[evIdx]
            local atSample = math_floor(ev.t * SR + 0.5)
            if atSample > blockEnd then break end
            pushEvent(ev, atSample)
            evIdx = evIdx + 1
        end

        lib.pocki_render(eng, buf, n)

        local baseIdx = rendered * 2
        for i = 0, n * 2 - 1 do
            local s = buf[i]
            if s ~= s or s == math.huge or s == -math.huge then
                finite = false
                s = 0.0
            end
            local a = math_abs(s)
            if a > peak then peak = a end
            sumSq = sumSq + s * s
            local cs = s > 1.0 and 1.0 or (s < -1.0 and -1.0 or s)
            local q = math_floor(cs * 32767.0 + (cs >= 0 and 0.5 or -0.5))
            hash = (hash * 131 + (q + 32768)) % 2147483647
            if sdOut then
                sdOut[baseIdx + i] = q
            elseif sd then
                sd:setSample(baseIdx + i, cs)
            end
        end

        rendered = blockEnd
    end

    local rms = math_sqrt(sumSq / math_max(1, totalFrames * 2))
    local src = nil
    if sd and love and love.audio and love.audio.newSource then
        src = love.audio.newSource(sd, "static")
    end

    local entry = {
        ok = true,
        rms = rms,
        peak = peak,
        finite = finite,
        frames = totalFrames,
        hash = hash,
        duration = phrase.duration,
        soundData = sd,
        source = src,
    }
    if not opts.noCache then
        self:_cachePut(key, entry)
    end
    return entry
end

-- ============================================================================
-- Persistence: soundcheck.txt + auto-invalidation on catalog `v2` change
-- ============================================================================
function SoundCheck:getBuildFingerprint()
    local fs = love and love.filesystem
    -- getInfo first: the web .love has no libs/, and on love.js reading a
    -- missing file breaks pcall and freezes the app
    if fs and fs.read and fs.getInfo and fs.getInfo("libs/manifest.txt") then
        local manifest = fs.read("libs/manifest.txt")
        if type(manifest) == "string" then
            local sha = manifest:match("linux%-x86_64/libpockidsp%.so%s+([%da-fA-F]+)")
                or manifest:match("%S+%s+([%da-fA-F]+)")
            if sha then return sha:sub(1, 8) end
        end
    end
    return "dev"
end

function SoundCheck:getRecord(soundId)
    local r = self.records[soundId]
    if not r then
        local item = self.itemById[soundId]
        r = {
            verdict = nil,
            tags = {},
            v2 = item and item.v2 or "placeholder",
            hash = item and item.hash or nil,
            prev = nil,
        }
        self.records[soundId] = r
    end
    return r
end

local function orderedTagsList(tagMap)
    local out = {}
    for _, tag in ipairs(SoundCheck.TAGS) do
        if tagMap and tagMap[tag] then out[#out + 1] = tag end
    end
    return out
end

function SoundCheck:serialize(dateStr)
    local today = dateStr or (os and os.date and os.date("%Y-%m-%d")) or "unknown"
    local lines = {
        string.format("# pockimusi sound check · engine v2 build %s · %s",
            self:getBuildFingerprint(), today),
    }

    for _, g in ipairs(self.groups) do
        for _, item in ipairs(g.items) do
            local r = self.records[item.id]
            if r then
                local tags = orderedTagsList(r.tags)
                if r.verdict or #tags > 0 or r.prev then
                    local vStr = r.verdict or "-"
                    local tagStr = table.concat(tags, ",")
                    local hVal = item.hash or r.hash
                    local hashPart = hVal and (" h=" .. hVal) or ""
                    local prevPart = r.prev and (" prev=" .. r.prev) or ""
                    lines[#lines + 1] = string.format("%-15s %-6s %-20s v2=%s%s%s",
                        item.id, vStr, tagStr, item.v2 or r.v2 or "placeholder", hashPart, prevPart)
                end
            end
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

function SoundCheck:parseText(text)
    self.records = {}
    if type(text) ~= "string" then return end
    for rawLine in text:gmatch("[^\r\n]+") do
        local line = rawLine:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local savedPrev = line:match("%s+prev=(%S+)")
            if savedPrev then line = line:gsub("%s+prev=%S+", "") end
            local savedHash = line:match("%s+h=(%S+)")
            if savedHash then line = line:gsub("%s+h=%S+", "") end
            local savedV2 = line:match("%s+v2=(%S+)")
            if savedV2 then line = line:gsub("%s+v2=%S+", "") end
            local id, verdict, rest = line:match("^(%S+)%s+(%S+)%s*(.-)%s*$")
            if id then
                local item = self.itemById[id]
                local curV2 = item and item.v2 or savedV2 or "placeholder"
                local curHash = item and item.hash or savedHash
                local validVerdict = (verdict == "OK" or verdict == "OFF" or verdict == "GREAT") and verdict or nil
                local tags = {}
                if rest and rest ~= "" then
                    for tok in rest:gmatch("[^,]+") do
                        local t = tok:match("^%s*(.-)%s*$")
                        if t ~= "" then tags[t] = true end
                    end
                end
                local rec = { verdict = validVerdict, tags = tags, v2 = curV2, hash = curHash, prev = savedPrev }
                -- Auto-invalidate verdict when the sound's catalog `v2` status OR render hash changed
                local v2Changed   = savedV2 and item and savedV2 ~= curV2
                local hashChanged = savedHash and curHash and savedHash ~= curHash
                local legacyDirty = (not savedHash) and item and self.LEGACY_INVALIDATE[id]
                if v2Changed or hashChanged or legacyDirty then
                    if validVerdict then rec.prev = validVerdict end
                    rec.verdict = nil
                    rec.tags = {}
                end
                self.records[id] = rec
            end
        end
    end
end

function SoundCheck:save()
    if love and love.filesystem and love.filesystem.write then
        pcall(love.filesystem.write, self.SAVE_FILE, self:serialize())
    end
end

function SoundCheck:load()
    local fs = love and love.filesystem
    if fs and fs.read and fs.getInfo and fs.getInfo(self.SAVE_FILE) then
        local data = fs.read(self.SAVE_FILE)
        if type(data) == "string" then
            self:parseText(data)
            return true
        end
    end
    return false
end

function SoundCheck:groupStats(group)
    local ok, off, great, total = 0, 0, 0, #group.items
    for _, item in ipairs(group.items) do
        local r = self.records[item.id]
        local v = r and r.verdict
        if v == "OK" then ok = ok + 1
        elseif v == "OFF" then off = off + 1
        elseif v == "GREAT" then great = great + 1 end
    end
    return ok, off, great, total
end

function SoundCheck:buildReport(dateStr)
    local body = self:serialize(dateStr)
    local summary = { "# summary" }
    for _, g in ipairs(self.groups) do
        local ok, off, great, total = self:groupStats(g)
        local done = ok + off + great
        summary[#summary + 1] = string.format("# %-7s %d/%d checked (%d OK · %d GREAT · %d OFF)",
            g.label, done, total, ok, great, off)
    end
    return body .. table.concat(summary, "\n") .. "\n"
end

-- ============================================================================
-- Playback (V1 live step player & V2 offline Source)
-- ============================================================================
function SoundCheck:stopPlayback()
    if self.v2Source and self.v2Source.stop then
        pcall(self.v2Source.stop, self.v2Source)
    end
    self.v2Source = nil
    for slot, voice in pairs(self.v1Voices) do
        if voice and voice.damp then voice:damp(0.02)
        elseif voice and voice.noteOff then voice:noteOff(0.02) end
        self.v1Voices[slot] = nil
    end
    self.v1Events = nil
    self.v1Cursor = 1
    self.playingSide = nil
    self.playTime = 0.0
    self.playDuration = 0.0
end

function SoundCheck:currentGroup()
    return self.groups[self.groupIdx] or self.groups[1]
end

function SoundCheck:currentItem()
    local g = self:currentGroup()
    if not g or #g.items == 0 then return nil end
    local idx = clamp(self.soundIdx[g.id] or 1, 1, #g.items)
    self.soundIdx[g.id] = idx
    return g.items[idx], idx, #g.items
end

function SoundCheck:currentPhraseId()
    local item = self:currentItem()
    local phrases = self.phrasesFor(item)
    if self.phraseIdx > #phrases then self.phraseIdx = 1 end
    return phrases[self.phraseIdx] or phrases[1], phrases
end

function SoundCheck:isRevealed(item)
    if not self.blind then return true end
    local r = item and self.records[item.id]
    return r ~= nil and r.verdict ~= nil
end

function SoundCheck:actualSideFor(item, shownSide)
    local s = shownSide or self.side
    if not self.blind or not item then return s end
    if self.blindSwap[item.id] then
        return (s == "V1") and "V2" or "V1"
    end
    return s
end

function SoundCheck:shownSideLabel(item)
    local actual = self:actualSideFor(item, self.side)
    if not self.blind then
        return (actual == "V1") and "V1 LOVE" or "V2 NATIVE"
    end
    local num = (self.side == "V1") and "1" or "2"
    if self:isRevealed(item) then
        return "SIDE " .. num .. " (" .. actual .. ")"
    end
    return "SIDE " .. num .. " (BLIND)"
end

function SoundCheck:say(msg)
    self.statusMsg = msg
    self.statusTimer = 2.4
end

function SoundCheck:_refreshLevels(item, phraseId)
    local v1Rms = self.getV1Rms(item.id, phraseId)
    local v2Entry = self:renderV2(item, phraseId)
    local v2Rms = (v2Entry and v2Entry.ok) and v2Entry.rms or nil
    local gain, rawDb, v1Vol, v2Vol = self.computeMatchGain(v1Rms, v2Rms, self.matchOn)
    self.lastMatchGain = gain
    self.lastRawDb = rawDb
    return v2Entry, v1Vol, v2Vol
end

function SoundCheck:playCurrent()
    self:stopPlayback()
    local item = self:currentItem()
    if not item then return false end

    if love and not love.audio then
        self.audioError = "SOUND CHECK NEEDS AUDIO ENGINE: V1 LOVE (RESTART)"
        self:say(self.audioError)
        return false
    end

    local phraseId = self:currentPhraseId()
    local actual = self:actualSideFor(item, self.side)
    local v2Entry, v1Vol, v2Vol = self:_refreshLevels(item, phraseId)

    if actual == "V2" then
        if not (v2Entry and v2Entry.ok) then
            self:say("V2: LIB NOT FOUND")
            return false
        end
        if v2Entry.source then
            pcall(v2Entry.source.setVolume, v2Entry.source, v2Vol)
            pcall(v2Entry.source.stop, v2Entry.source)
            pcall(v2Entry.source.play, v2Entry.source)
            self.v2Source = v2Entry.source
        end
        self.playingSide = "V2"
        self.playTime = 0.0
        self.playDuration = v2Entry.duration or 1.8
        return true
    end

    -- V1 live step playback (requires backend_love active)
    if Synth.backendName ~= "love" then
        self.v1NeedsLove = true
        self:say("SOUND CHECK NEEDS AUDIO ENGINE: V1 LOVE (RESTART)")
        return false
    end

    local phrase = self.buildPhrase(item, phraseId)
    -- Ensure lazy sound assets are built before stepping
    if item.kind == "patch" and not item.def.silent then
        Synth:preparePatch(item.id, 4)
    elseif item.kind == "drum" then
        Synth:ensureDrum(item.id)
        Synth:ensureDrum("kick_909")
        Synth:ensureDrum("snare_analog")
        Synth:ensureDrum("hat_closed")
    elseif item.kind == "break" then
        for _, ev in ipairs(phrase.events) do
            if ev.drumId then Synth:ensureDrum(ev.drumId) end
        end
    end

    self.v1Events = phrase.events
    self.v1Cursor = 1
    self.v1Vol = v1Vol
    self.playingSide = "V1"
    self.playTime = 0.0
    self.playDuration = phrase.duration
    self:_stepV1(0.0) -- fire t == 0 events immediately
    return true
end

function SoundCheck:_stepV1(dt)
    if not self.v1Events then return end
    self.playTime = self.playTime + dt
    local trk = self._dryTrack
    trk.volume = 0.80 * (self.v1Vol or 1.0)

    while self.v1Cursor <= #self.v1Events do
        local ev = self.v1Events[self.v1Cursor]
        if ev.t > self.playTime + 1e-6 then break end
        self.v1Cursor = self.v1Cursor + 1
        if ev.kind == "noteOn" then
            local v = Synth:noteOn(ev.patchId, ev.semis or 0, ev.vel or 0.85, {
                track = trk,
                bright = ev.bright or 0.55,
                move = ev.move or 0.35,
            })
            if v then self.v1Voices[ev.slot or 1] = v end
        elseif ev.kind == "noteOff" then
            local v = self.v1Voices[ev.slot or 1]
            if v then
                v:noteOff()
                self.v1Voices[ev.slot or 1] = nil
            end
        elseif ev.kind == "pitch" then
            local v = self.v1Voices[ev.slot or 1]
            if v then
                v:setGlideRate(ev.rate or 14)
                v:setPitch(ev.semis or 0, false)
            end
        elseif ev.kind == "tone" then
            local v = self.v1Voices[ev.slot or 1]
            if v then v:setTone(ev.bright, ev.move) end
        elseif ev.kind == "drum" then
            Synth:trigger(ev.drumId, ev.semis or 0, (ev.vel or 0.85) * (self.v1Vol or 1.0),
                ev.decay or 1.0, nil, 0.80, trk, ev.tone or 0.85)
        end
    end

    if self.playTime >= self.playDuration then
        self:stopPlayback()
    end
end

-- ============================================================================
-- Lifecycle & Input Handling
-- ============================================================================
function SoundCheck:open()
    self:rebuildCatalog()
    self:load()
    self.active = true
    self.statusMsg = nil
    self.statusTimer = 0.0
    self.audioError = (love and not love.audio) and "SOUND CHECK NEEDS AUDIO ENGINE: V1 LOVE (RESTART)" or nil
    self.v1NeedsLove = (Synth.backendName ~= "love")
    self._wasLooperPlaying = Looper.playing
    if Looper.playing then
        Looper:setPlaying(false)
    end
    self:_ensureV2Engine()
    local item = self:currentItem()
    if item then
        local phraseId = self:currentPhraseId()
        self:_refreshLevels(item, phraseId)
    end
end

function SoundCheck:close()
    self:stopPlayback()
    self:_clearCache()
    -- Release temporary 1.45 MB offline engine arena when leaving Sound Check
    self._v2Lib = nil
    self._v2Eng = nil
    self._v2Arena = nil
    self._v2Buf = nil
    self._v2Opts = nil
    self.active = false
    if self._wasLooperPlaying then
        Looper:setPlaying(true)
        self._wasLooperPlaying = false
    end
end

function SoundCheck:randomizeBlind()
    self.blindSwap = {}
    for _, g in ipairs(self.groups) do
        for _, item in ipairs(g.items) do
            self.blindSwap[item.id] = (math.random() < 0.5)
        end
    end
end

function SoundCheck:cycleVerdict(dir)
    local item = self:currentItem()
    if not item then return end
    local rec = self:getRecord(item.id)
    local cur = 1
    for i, v in ipairs(self.VERDICTS) do
        if (v or nil) == rec.verdict then cur = i; break end
    end
    local nxt = ((cur - 1 + (dir or 1)) % #self.VERDICTS) + 1
    local val = self.VERDICTS[nxt]
    rec.verdict = val or nil
    rec.v2 = item.v2
    if rec.verdict then rec.prev = nil end
    self:save()
    local reveal = self.blind and rec.verdict and (" - " .. self:shownSideLabel(item)) or ""
    self:say("VERDICT: " .. (rec.verdict or "CLEARED") .. reveal)
end

function SoundCheck:toggleCurrentTag()
    local item = self:currentItem()
    if not item then return end
    local rec = self:getRecord(item.id)
    local tag = self.TAGS[self.tagCursor]
    if not tag then return end
    rec.tags[tag] = not rec.tags[tag] or nil
    rec.v2 = item.v2
    self:save()
    self:say((rec.tags[tag] and "+ " or "- ") .. tag)
end

function SoundCheck:toggleMatch()
    self.matchOn = not self.matchOn
    local item = self:currentItem()
    if item then
        local phraseId = self:currentPhraseId()
        local _, v1Vol, v2Vol = self:_refreshLevels(item, phraseId)
        self.v1Vol = v1Vol
        if self.v2Source and self.v2Source.setVolume then
            pcall(self.v2Source.setVolume, self.v2Source, v2Vol)
        end
    end
    self:say("LOUDNESS MATCH: " .. (self.matchOn and "ON" or "OFF"))
end

function SoundCheck:copyReport()
    local report = self:buildReport()
    if love and love.system and love.system.setClipboardText then
        local ok = pcall(love.system.setClipboardText, report)
        if ok then
            self:say("REPORT COPIED TO CLIPBOARD")
            return report
        end
    end
    self:say("SAVED TO " .. self.SAVE_FILE)
    return report
end

-- Returns true if the user pressed A to go back to Menu root
function SoundCheck:update(dt)
    dt = dt or (1 / 60)
    if self.statusTimer > 0 then
        self.statusTimer = math_max(0.0, self.statusTimer - dt)
        if self.statusTimer <= 0 then self.statusMsg = nil end
    end

    if self.playingSide == "V1" then
        self:_stepV1(dt)
    elseif self.playingSide == "V2" then
        self.playTime = self.playTime + dt
        if self.playTime >= self.playDuration then
            self:stopPlayback()
        end
    end

    if Input.pressed.A then
        self:close()
        return true
    end

    local changed = false
    if Input.pressed.LEFT or Input.pressed.RIGHT then
        local dir = Input.pressed.LEFT and -1 or 1
        self.groupIdx = ((self.groupIdx - 1 + dir) % #self.groups) + 1
        self.phraseIdx = 1
        changed = true
    elseif Input.repeated.UP or Input.repeated.DOWN then
        local g = self:currentGroup()
        local dir = Input.repeated.UP and -1 or 1
        self.soundIdx[g.id] = (((self.soundIdx[g.id] or 1) - 1 + dir) % #g.items) + 1
        self.phraseIdx = 1
        changed = true
    end

    if changed then
        self:stopPlayback()
        local item = self:currentItem()
        if item then
            local phraseId = self:currentPhraseId()
            self:_refreshLevels(item, phraseId)
        end
    end

    if Input.pressed.B then
        self:playCurrent()
    elseif Input.pressed.X then
        self.side = (self.side == "V1") and "V2" or "V1"
        self:playCurrent()
    elseif Input.pressed.Y then
        local _, phrases = self:currentPhraseId()
        self.phraseIdx = (self.phraseIdx % #phrases) + 1
        self:stopPlayback()
        local item = self:currentItem()
        if item then
            local phraseId = self:currentPhraseId()
            self:_refreshLevels(item, phraseId)
        end
        self:playCurrent()
    elseif Input.pressed.L1 then
        self:cycleVerdict(1)
    elseif Input.pressed.R1 then
        self:toggleMatch()
    elseif Input.repeated.L2 then
        self.tagCursor = (self.tagCursor % #self.TAGS) + 1
    elseif Input.pressed.R2 then
        self:toggleCurrentTag()
    elseif Input.pressed.SELECT then
        self:copyReport()
    elseif Input.pressed.START then
        self.blind = not self.blind
        if self.blind then
            self:randomizeBlind()
            self:say("BLIND MODE ON (SIDES 1/2 RANDOMIZED)")
        else
            self:say("BLIND MODE OFF")
        end
    end

    return false
end

-- Initialize group table at require time so tests & UI can inspect immediately
SoundCheck:rebuildCatalog()

return SoundCheck
