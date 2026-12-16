-- ============================================================================
-- src/instruments/patches.lua — An instrument's view of the sound pool
--
-- Every pitched instrument picks from the same catalogue (SPEC §6,
-- src/synth/synths_bank.lua). An instrument says what it needs:
--   HOME_GROUP     the group listed first (its own sounds)
--   DEFAULT_PATCH  the patch a new track starts with
--   REGISTER       the octave of C its 0 semitones plays (Bass 3, others 4)
--   VOICES         how many voices it can sound at once
--   NEEDS_LOOP     true = only patches that sustain (the Pad)
--   NEEDS_BRIGHT   true = only patches with a bright layer (Wobble)
--   ALLOW_SILENT   true = the silent patch is offered (chord instruments)
-- and gets its list, the Track page PATCH row and the note calls from here.
-- ============================================================================

local Synth  = require("src.synth")
local Looper = require("src.looper")

local Patches = {}

function Patches.allowed(def, patch)
    if not patch or not patch.group then return false end
    if patch.silent then return def.ALLOW_SILENT == true end
    if patch.custom and (def.isLane or def.NO_CUSTOM) then return false end
    if def.NEEDS_LOOP and not (patch.hasLoop or patch.loop) then return false end
    -- Audio Engine v2 (native/web) gives every pitched patch a real-time
    -- resonant filter + audio-rate wobble LFO, lifting V1's bright-layer gate.
    local isV2 = (Synth.backendName ~= nil and Synth.backendName ~= "love")
    if def.NEEDS_BRIGHT and not isV2 and not (patch.hasBright or patch.bright) then return false end
    return true
end

-- The ids this instrument can play: its home group first, then the other
-- groups in catalogue order
function Patches.list(def)
    local order = Synth.patchOrder or {}
    local backend = Synth.backendName or "love"
    local cache = rawget(def, "_patchList")
    if cache and cache.count == #order and cache.backend == backend then return cache.ids end
    local ids = {}
    for pass = 1, 2 do
        for _, id in ipairs(order) do
            local p = Synth.patches[id]
            if Patches.allowed(def, p) and ((p.group == def.HOME_GROUP) == (pass == 1)) then
                ids[#ids + 1] = id
            end
        end
    end
    def._patchList = { count = #order, backend = backend, ids = ids }
    return ids
end

function Patches.indexOf(def, id)
    for i, v in ipairs(Patches.list(def)) do
        if v == id then return i end
    end
    return 1
end

-- The track's patch, or the instrument's default if it can't play that one
function Patches.get(def, state)
    local p = Synth.patches[state.patch]
    if Patches.allowed(def, p) then return p end
    return Synth.patches[def.DEFAULT_PATCH]
end

-- The Track page PATCH row: picker items grouped as the catalogue is
function Patches.row(def, state)
    local patch = Patches.get(def, state)
    local items = {}
    for i, id in ipairs(Patches.list(def)) do
        local p = Synth.patches[id]
        items[i] = { label = p.label, group = p.group, full = p.full }
    end
    if #items == 0 then items[1] = { label = state.patch } end
    return { key = "PATCH", label = "PATCH", value = patch and patch.label or state.patch,
             items = items, index = Patches.indexOf(def, state.patch) }
end

-- LEFT / RIGHT on the PATCH row
function Patches.step(def, state, delta)
    local ids = Patches.list(def)
    if #ids == 0 then return nil end
    state.patch = ids[((Patches.indexOf(def, state.patch) - 1 + delta) % #ids) + 1]
    local patch = Synth.patches[state.patch]
    Synth:preparePatch(state.patch, def.VOICES)       -- generated now, not on the first note
    Looper:showToast(def.shortName .. " PATCH: " .. (patch.full or patch.label), "blip")
    return patch
end

-- A saved patch id: kept only if this instrument can play it
function Patches.load(def, state, id)
    if type(id) == "string" and Patches.allowed(def, Synth.patches[id]) then
        state.patch = id
        Synth:preparePatch(id, def.VOICES)
    end
end

-- Start a note on the track's patch, in the instrument's register
function Patches.noteOn(def, state, semis, vel, opts)
    opts = opts or {}
    opts.register = opts.register or def.REGISTER
    opts.voices = opts.voices or def.VOICES
    local patch = Patches.get(def, state)
    return patch and Synth:noteOn(patch.id, semis, vel, opts) or nil
end

-- A short note to hear the patch (Track page). Stops any prior preview so
-- stepping waveforms/patches is crisp and always routes through the active
-- track's custom synth & FX (even when the track's recorded loop is muted).
function Patches.preview(def, state, semis, vel, opts, length)
    if Patches._lastPreview then
        local prev = Patches._lastPreview
        Patches._lastPreview = nil
        pcall(function()
            if prev.damp then prev:damp(0.02)
            elseif prev.noteOff then prev:noteOff(0.02) end
        end)
    end
    local pOpts = {}
    if opts then
        for k, val in pairs(opts) do pOpts[k] = val end
    end
    if not pOpts.track then
        local trk = Looper.tracks and Looper.tracks[Looper.activeTrack]
        if trk and not trk.isLane then
            pOpts.track = trk
        end
    end
    if state and state.patch == "custom_1" then
        local trk = pOpts.track or (Looper.tracks and Looper.tracks[Looper.activeTrack])
        if trk and trk.slot and not trk.isLane then
            Synth:syncCustomPatch(trk.slot, Looper:ensureTrackCustom(trk.slot))
        end
    end
    local v = Patches.noteOn(def, state, semis, vel or 0.8, pOpts)
    Patches._lastPreview = v
    if v and v.isSustaining and v:isSustaining() then
        -- Cancellable so on v2 it doesn't run synchronously and clear _lastPreview
        -- before the next rapid preview step can cut it.
        Synth:schedule(length or 0.35, function()
            if Patches._lastPreview == v then Patches._lastPreview = nil end
            if not (v.isReleased and v:isReleased()) then v:noteOff() end
        end, true)
    end
    return v
end

return Patches
