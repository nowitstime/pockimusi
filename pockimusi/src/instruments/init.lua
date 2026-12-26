-- ============================================================================
-- src/instruments/init.lua — Pluggable Instrument Registry & Track Router
-- ============================================================================

local Config = require("src.config")
local Input  = require("src.input")
local Looper = require("src.looper")
local Util   = require("src.instruments.util")
local Stats  = require("src.stats")

local Lane  = require("src.instruments.lane")    -- track C, never in a slot

local Instruments = {
    -- The catalogue, in order: grouped by the part each plays in a song
    -- (MUSICAL_PARTS.md §1), so the Track page's tabs run group by group.
    -- Each id is the module src/instruments/<id>.lua; an id whose module
    -- isn't there is skipped, so an instrument is added by adding its file
    -- (and its id here). A module marked `dev = true` (a test screen such as
    -- FINGERS) is in the catalogue only while Config.DEV_TOOLS is on.
    ORDER = {
        "drums", "hands", "breaks",          -- RHYTHM
        "bass", "roller", "wobble",          -- BASS
        "harp", "strum",                     -- CHORDS
        "pad",                               -- TEXTURE
        "lead", "dial", "slide", "valves",   -- LEAD
    },
    -- The groups, in tab order, with the colour of their mark and swap card
    GROUPS = {
        { id = "RHYTHM",  color = "FF8A4A" },
        { id = "BASS",    color = "8C6CFF" },
        { id = "CHORDS",  color = "FFD84D" },
        { id = "TEXTURE", color = "4FD8C4" },
        { id = "LEAD",    color = "FF7AC6" },
        { id = "TEST",    color = "9A98AE" },
    },
    catalog = {},
    byId = {},
}

-- An instrument's module, or nil if there is no such file. A module that
-- is there but fails to load is an error, not a missing instrument.
local function loadModule(id)
    local name = "src.instruments." .. id
    local ok, mod = pcall(require, name)
    if ok then return mod end
    if type(mod) == "string" and mod:find("module '" .. name .. "' not found", 1, true) then
        return nil
    end
    error(mod, 0)
end

-- (Re)build the catalogue: every instrument in ORDER that exist (test
-- screens only while Config.DEV_TOOLS is on)
function Instruments:buildCatalog()
    self.catalog, self.byId = {}, {}
    for _, id in ipairs(self.ORDER) do
        local inst = loadModule(id)
        if inst and (Config.DEV_TOOLS or not inst.dev) then
            self.catalog[#self.catalog + 1] = inst
        end
    end
    for _, inst in ipairs(self.catalog) do
        self.byId[inst.id] = inst
    end
    self.byId.lane = Lane          -- findable by id, but not offered for a slot
end

-- An instrument's group ({ id, color }); test screens and unknown ones are TEST
local groupById
function Instruments:groupOf(inst)
    if not groupById then
        groupById = {}
        for i, g in ipairs(self.GROUPS) do
            local h = g.color
            g.rgb = { tonumber(h:sub(1, 2), 16) / 255, tonumber(h:sub(3, 4), 16) / 255,
                      tonumber(h:sub(5, 6), 16) / 255, 1.0 }
            g.index = i
            groupById[g.id] = g
        end
    end
    local id = inst and (inst.dev and "TEST" or inst.group) or "TEST"
    return groupById[id] or groupById.TEST
end

Instruments:buildCatalog()

function Instruments:getDefinition(instrumentId)
    return self.byId[instrumentId] or (instrumentId == "lane" and Lane) or self.byId.drums
end

function Instruments:getTrackInstrument(trackSlot)
    local track = Looper.tracks[trackSlot or Looper.activeTrack]
    if not track then return self.byId.drums, nil, nil end
    local def = self:getDefinition(track.instrumentId)
    return def, track.state, track
end

-- Rows for the Track page. Instruments with a single patch get one PATCH row.
-- Row fields: key, label, value (text), kind (nil = sound, "setting", "fx"),
-- and either items + index (a list, shown in the picker) or amount (0..1, a
-- number shown as a bar). With `track`, its four effect amounts follow the
-- instrument's rows.
local FX_LABELS = { tone = "TONE", drive = "DRIVE", echo = "ECHO", space = "SPACE" }

function Instruments:previewCustom(def, state, track)
    -- If the loop is already playing recorded notes on this unmuted track, let
    -- the live sequence carry the tweak instead of clashing with a root note.
    if Looper.playing and track and not track.isLane and not track.muted
       and track.events and #track.events > 0 then
        return
    end
    local Patches = require("src.instruments.patches")
    local Theory  = require("src.theory")
    local opts = {}
    if track and not track.isLane then
        opts.track = track
    end
    -- Scale preview hold length with SHAPE (0.32s crisp pluck -> 0.95s blooming pad)
    local shape = (track and track.custom and track.custom.shape) or 0.50
    local holdLen = 0.32 + shape * shape * 0.63
    Patches.preview(def, state, Theory:getRootSemis(), 0.85, opts, holdLen)
end

-- Cache Track page sound rows across steady frames while drawing (avoids
-- rebuilding ~28 KB of row/FX tables 60 times/sec while viewing the Track
-- page). Invalidated whenever input happens, cycleRow runs, or track.rev
-- changes. Direct callers outside draw still build fresh rows every time.
function Instruments:invalidateRows()
    self._rowsVer = (self._rowsVer or 0) + 1
    local memo = self._rowsMemo
    if memo then
        for i = #memo, 1, -1 do memo[i] = nil end
    end
end

function Instruments:beginDrawMemo()
    self._rowsMemo = self._rowsMemo or {}
    self._rowsMemoOn = true
end

function Instruments:endDrawMemo()
    self._rowsMemoOn = false
end

function Instruments:getSoundRows(def, state, track)
    if not self._rowsMemoOn then return self:buildSoundRows(def, state, track) end
    local memo = self._rowsMemo
    local rev = track and track.rev or 0
    local ver = self._rowsVer or 0
    for i = 1, #memo do
        local m = memo[i]
        if m.def == def and m.state == state and m.track == track
            and m.rev == rev and m.ver == ver then
            return m.rows
        end
    end
    local rows = self:buildSoundRows(def, state, track)
    memo[#memo + 1] = { def = def, state = state, track = track, rev = rev, ver = ver, rows = rows }
    return rows
end

function Instruments:buildSoundRows(def, state, track)
    local rows
    if def.getSoundRows then
        rows = def:getSoundRows(state)
    else
        local name = def.patchName or def.name
        rows = { { key = "PATCH", label = "PATCH", value = name, items = { { label = name } }, index = 1 } }
    end
    for _, row in ipairs(rows) do
        row.section = row.section or "SOUND"
    end

    if track and not def.NO_FX then
        local Synth = require("src.synth")
        local Catalog = Synth.Catalog
        -- PUMP: duck under the kick (PHASE_L L3), kept with the track like its effects
        local items = {}
        for i, lvl in ipairs(Synth.PUMP_LEVELS) do items[i] = { label = lvl.label } end
        local pi = track.pump or 1
        if def.group ~= "RHYTHM" then         -- the rhythm instruments are what it listens to
            rows[#rows + 1] = { key = "PUMP", label = "PUMP", kind = "setting", section = "SOUND",
                                value = items[pi].label, items = items, index = pi }
        end

        -- CUSTOM SYNTH DESIGNER (3 symmetrical 2-dial macro sections, zero duplicates)
        if state and state.patch == "custom_1" then
            local custom = Looper:ensureTrackCustom(track.slot)
            local tplItems = {}
            for i, tpl in ipairs(Catalog.CUSTOM_TEMPLATES) do
                tplItems[i] = { label = tpl.label, full = tpl.full }
            end
            local tplIdx = custom.template or 1
            local curTpl = Catalog.CUSTOM_TEMPLATES[tplIdx] or Catalog.CUSTOM_TEMPLATES[1]
            rows[#rows + 1] = {
                key = "CUSTOM_BASE", label = "BASE", kind = "custom_base",
                section = "CUSTOM - TONE", customSec = "TONE",
                value = curTpl.label, items = tplItems, index = tplIdx,
            }
            for _, sec in ipairs(Catalog.CUSTOM_SECTIONS) do
                local secLabel = "CUSTOM - " .. sec.label
                for _, pid in ipairs(sec.params) do
                    local cp = Catalog.CUSTOM_PARAM_BY_ID[pid]
                    local val = custom[pid]
                    if val == nil then val = cp.default end
                    local norm = cp.isWave and (val / (#Catalog.CUSTOM_WAVES - 1)) or val
                    rows[#rows + 1] = {
                        key = "CUSTOM_P_" .. pid,
                        label = cp.label,
                        kind = "custom_param", section = secLabel,
                        customSec = sec.id, paramId = pid,
                        isWave = cp.isWave,
                        amount = norm,
                        value = Catalog.formatCustomParam(pid, val),
                    }
                end
            end
        end

        -- EFFECTS (4 slots X/Y/A/B: non-selectable slot subtitle + EFFECT + 2 musical knobs)
        for _, btn in ipairs(Looper.FX_BUTTON_ORDER) do
            local fxId = Looper:getTrackFxId(track.slot, btn)
            local fxDef = Synth.FX_BY_ID[fxId] or Synth.FX_CATALOG[1]
            local on = track.fx.on[fxId] == true
            local secTitle = string.format("%s - %s  (%s)", btn, fxDef.label, on and "ON" or "OFF")

            local usedOther = {}
            for _, b in ipairs(Looper.FX_BUTTON_ORDER) do
                if b ~= btn then usedOther[Looper:getTrackFxId(track.slot, b)] = true end
            end
            local fxItems = {}
            for i, f in ipairs(Synth.FX_CATALOG) do
                local dupSlot = usedOther[f.id] == true
                fxItems[i] = {
                    id = f.id, label = f.label, full = f.full, group = f.group,
                    disabled = dupSlot,
                }
            end
            rows[#rows + 1] = {
                key = "FX_TYPE_" .. btn,
                label = "EFFECT",
                kind = "fx_type", section = secTitle,
                button = btn, slot = fxId,
                value = fxDef.label,
                items = fxItems, index = fxDef.index,
            }
            local pSpecs = fxDef.params or {}
            for pIdx = 1, 2 do
                local ps = pSpecs[pIdx]
                local pv = Looper:getTrackFxParam(track.slot, fxId, pIdx)
                local key = (pIdx == 1) and ("FX_" .. btn) or ("FX_" .. btn .. "_P" .. pIdx)
                rows[#rows + 1] = {
                    key = key,
                    label = ps and ps.label or ("P" .. pIdx),
                    kind = "fx", section = secTitle,
                    slot = fxId, button = btn, paramIdx = pIdx,
                    on = on,
                    amount = pv,
                    value = on and Catalog.formatFxParam(fxId, pIdx, pv) or "OFF",
                }
            end
        end
    end
    return rows
end

-- LEFT / RIGHT on a Track page row: setting rows change their value, sound
-- rows change the sound (with a preview unless `quiet`), effect rows change
-- the active parameter, FX type row swaps the pedal in the active slot, and
-- custom rows sculpt the track's CUSTOM synth patch.
function Instruments:cycleRow(def, state, rowIdx, delta, track, quiet)
    self:invalidateRows()
    local row = self:getSoundRows(def, state, track)[rowIdx]
    if not row then return end
    if row.kind == "fx" then
        local pIdx = row.paramIdx or 1
        local step = (pIdx == 1) and (delta * 0.1) or (delta * 0.05)
        Looper:adjustTrackFxParam(track.slot, row.button or row.slot, pIdx, step)
    elseif row.kind == "fx_type" and track and row.items then
        local n = #row.items
        local idx = row.index or 1
        for _ = 1, n do
            idx = ((idx - 1 + delta) % n) + 1
            local cand = row.items[idx]
            if not cand.disabled then
                Looper:setTrackFxSlot(track.slot, row.button, cand.id)
                return
            end
        end
    elseif row.kind == "custom_base" and track then
        Looper:stepTrackCustomTemplate(track.slot, delta)
        if not quiet then self:previewCustom(def, state, track) end
    elseif row.kind == "custom_param" and track then
        Looper:adjustTrackCustomParam(track.slot, row.paramId, delta)
        if not quiet then self:previewCustom(def, state, track) end
    elseif row.key == "PUMP" and track then
        local n = #require("src.synth").PUMP_LEVELS
        track.pump = (((track.pump or 1) - 1 + delta) % n) + 1
    elseif row.kind == "setting" then
        if def.cycleSetting then def:cycleSetting(state, row.key, delta) end
    elseif def.cycleRowSound then
        def:cycleRowSound(state, rowIdx, delta, quiet)
    else
        Looper:showToast(def.name .. ": ONE PATCH", "warn")
    end
end

-- The instrument `delta` steps away from `instrumentId` in the catalog
function Instruments:stepInstrumentId(instrumentId, delta)
    local curIdx = 1
    for i, inst in ipairs(self.catalog) do
        if inst.id == instrumentId then
            curIdx = i
            break
        end
    end
    return self.catalog[((curIdx - 1 + delta) % #self.catalog) + 1].id
end

local function copyEvent(ev)
    local rec = {}
    for k, v in pairs(ev) do rec[k] = v end
    return rec
end
-- (a live event and its recording share subtables on purpose: Strum finds
-- its recording by the shared stack. Notes kept across a swap are deep copies.)

-- Put a different instrument in a slot. The old instrument, its state and
-- its events go on the undo stack, so undo brings the track back.
-- Instruments of the same event class (Bass and Lead: `eventClass`) play each
-- other's notes, so the new one starts with a copy of the track's notes.
function Instruments:swapTrackInstrument(trackSlot, instrumentId)
    local track = Looper.tracks[trackSlot]
    if not track or track.instrumentId == instrumentId then return end
    self:releaseAll(trackSlot)
    local oldDef, newDef = self:getDefinition(track.instrumentId), self:getDefinition(instrumentId)
    local keep = oldDef.eventClass ~= nil and oldDef.eventClass == newDef.eventClass
    local oldEvents, oldGrid = track.events, track.gridIndex
    Looper:pushUndo({
        kind = "swap",
        trackSlot = trackSlot,
        instrumentId = track.instrumentId,
        name = track.name,
        shortName = track.shortName,
        gridIndex = track.gridIndex,
        state = track.state,
        events = track.events,
    })
    Looper:setTrackInstrument(trackSlot, instrumentId, self)
    if keep then
        for i, ev in ipairs(oldEvents) do
            if not ev.open then track.events[#track.events + 1] = Looper.copyEvent(ev) end
        end
        track.gridIndex = oldGrid
        Looper:showToast(string.format("TRACK %d -> %s (%d NOTES KEPT)", trackSlot,
            newDef.name, #track.events), "state")
    end
end

-- ---------------------------------------------------------------------------
-- Notes (event format v2, SPEC §8.2)
--
-- Instrument API:
--   def:noteOn(ev, state, track, isPlayback)   live press or playback start
--   def:noteOff(ev, state, track, isPlayback)  live release or playback end (len > 0)
--   def:grace(ev, state, track)                 drum flam grace note (playback)
--   def:updateVoices(dt, state, track)          every frame, every track (optional)
--   def:updateInput(dt, state, track, play, hold)
--       play(ev)  a one-shot: sounds now, recorded with len = 0
--       hold(ev)  a held note: sounds now, released automatically when
--                 ev.action's button goes up (or a page takes the controls);
--                 recorded with the held length
--       hold(ev, { manual = true })  a held note that no button ends: the
--                 instrument calls h:release() (a page taking the controls
--                 or a change of track still ends it)
-- Events carry no track or instrument fields: the track owns them.
-- ---------------------------------------------------------------------------

Instruments.held = { {}, {}, {}, {}, {} }  -- per track (and track C): live held notes

local function defOf(self, track)
    return self:getDefinition(track.instrumentId)
end

-- One-shot from a live press
function Instruments:playNote(track, ev)
    local def = defOf(self, track)
    def:noteOn(ev, track.state, track, false)
    Stats:note(track, ev, def)
    if Input:isRecording() then
        Looper:recordEvent(track.slot, copyEvent(ev))
    end
end

-- ---------------------------------------------------------------------------
-- Held-note handles (returned by hold(ev))
--   h:release()      end the note now (otherwise it ends on button-up)
--   h:bend(fields)   a change while the note sounds: pitch { degree, octave,
--                    semis, acc } and / or Pad tone { bright, move }. The live
--                    voice follows (def:bendTo) and the recording gets a
--                    keyframe { dt, ...fields }. Works after release too,
--                    for as long as the instrument keeps bending the fading
--                    note; those keyframes land after len.
--   h:isHeld()
-- Time is counted in ticks since the press, frame by frame, so a note held
-- across the loop seam (or longer than half a loop) still measures right.
-- ---------------------------------------------------------------------------
local Handle = {}
Handle.__index = Handle

-- Ticks since the press; backward jumps (stutter FX) don't count
function Handle:advance()
    local loop = Looper:getLoopTicks()
    local d = (Looper.tick - self.lastTick) % loop
    if d < loop * 0.5 then self.elapsed = self.elapsed + d end
    self.lastTick = Looper.tick
    return self.elapsed
end

function Handle:isHeld()
    return self.held
end

function Handle:release()
    if not self.held then return end
    self.held = false
    local list = Instruments.held[self.track.slot]
    for i = #list, 1, -1 do
        if list[i] == self then table.remove(list, i) break end
    end
    -- A timed note ends at its own end sample at the latest (the next roll
    -- step cutting a mono note lands after it)
    local Synth = require("src.synth")
    if self.offSample and (Synth._eventSample or 0) > self.offSample then
        Synth:withTimestamp(self.offSample, function() Instruments:releaseNote(self.track, self) end)
    else
        Instruments:releaseNote(self.track, self)
    end
end

function Handle:bend(fields)
    local def = defOf(Instruments, self.track)
    if def.bendTo then def:bendTo(self.ev, fields, self.track.state, self.track) end

    local rec = self.rec
    if not rec then return end
    local loop = Looper:getLoopTicks()
    local e = self:advance()
    if e >= loop - 1 then return end           -- longer than a loop: stop recording bends
    local dt = math.floor(e + 0.5)
    rec.bend = rec.bend or {}
    local kf = { dt = dt, degree = fields.degree, octave = fields.octave, semis = fields.semis,
                 acc = fields.acc, bright = fields.bright, move = fields.move,
                 rate = fields.rate, open = fields.open }
    local last = rec.bend[#rec.bend]
    if last and last.dt == dt then
        rec.bend[#rec.bend] = kf                 -- several changes in one tick: keep the latest
    else
        table.insert(rec.bend, kf)
    end
end

-- Held note from a live press; returns its handle.
-- opts.fixedLen = ticks: the note lasts exactly that long whatever the button
-- does (staccato); it still ends early if a page takes the controls.
-- opts.recLen = ticks: the length to record, if different (an arp note
-- pressed a moment off its grid step still records the step's length).
-- opts.manual = true: the button going up does not end the note; the
-- instrument ends it with h:release().
function Instruments:holdNote(track, ev, opts)
    local def = defOf(self, track)
    def:noteOn(ev, track.state, track, false)
    Stats:note(track, ev, def)
    local h = setmetatable({ ev = ev, track = track, held = true, elapsed = 0.0, lastTick = Looper.tick,
                             ageSec = 0.0, fixedLen = opts and opts.fixedLen or nil,
                             recLen = opts and opts.recLen or nil,
                             manual = opts and opts.manual or nil }, Handle)
    -- A fixed-length note started at a sample timestamp (a roll or arp step
    -- placed on its grid line, Audio Engine v2) ends at one too. The note-on
    -- lands a little ahead of the audio, so a note-off sent "now" would cut it
    -- short, or land before it and cancel it (fast rolls went silent). Its
    -- length counts from the end of this frame's span, where Looper.tick is.
    local Synth = require("src.synth")
    if h.fixedLen and (Synth._eventSample or 0) > 0 and (Looper.frameBaseSample or 0) > 0
            and (Looper.frameSecPerTick or 0) > 0 then
        local samplesPerTick = Looper.frameSecPerTick * Config.SAMPLE_RATE
        local spanEnd = Looper.frameBaseSample + (Looper.frameTicks or 0) * samplesPerTick
        h.offSample = math.floor(spanEnd + h.fixedLen * samplesPerTick + 0.5)
    end
    if Input:isRecording() then
        local rec = copyEvent(ev)
        rec.open = true                    -- not played back until released
        h.rec = Looper:recordEvent(track.slot, rec)
    end
    table.insert(self.held[track.slot], h)
    return h
end

function Instruments:releaseNote(track, h)
    local def = defOf(self, track)
    if def.noteOff then def:noteOff(h.ev, track.state, track, false) end
    if h.rec then
        local loop = Looper:getLoopTicks()
        local len = h.recLen or h.fixedLen or math.floor(h:advance() + 0.5)
        h.rec.len = math.max(1, math.min(loop - 1, len))
        h.rec.open = nil
        Looper:touch(track)                -- now it plays (and counts for Harmony)
    end
end

-- Release every live held note on a track (or all tracks)
function Instruments:releaseAll(slot)
    for s = slot or 1, slot or 4 do
        local list = self.held[s]
        for i = #list, 1, -1 do
            list[i]:release()
        end
    end
end

-- The bend keyframe in effect `elapsed` ticks after a note's start, or nil
function Instruments:bendAt(ev, elapsed)
    return Util.bendAt(ev, elapsed)
end

-- Playback from the looper: kind = "on", "off" or "grace"
function Instruments:handleLooperNote(kind, ev, track)
    local def = defOf(self, track)
    if kind == "on" then
        def:noteOn(ev, track.state, track, true)
    elseif kind == "off" then
        if def.noteOff then def:noteOff(ev, track.state, track, true) end
    elseif kind == "grace" then
        if def.grace then def:grace(ev, track.state, track) end
    end
end

function Instruments:update(dt, controlsBlocked)
    -- Visual animations on all tracks, so background tracks decay smoothly
    for slot = 1, #Looper.tracks do
        local track = Looper.tracks[slot]
        local def = self:getDefinition(track.instrumentId)
        if def.updateVisuals then
            def:updateVisuals(dt, track.state, controlsBlocked, slot == Looper.activeTrack)
        end
    end

    -- Live input goes to the active track's instrument
    local def, state, track = self:getTrackInstrument(Looper.activeTrack)
    if not controlsBlocked and def.updateInput then
        def:updateInput(dt, state, track,
            function(ev) self:playNote(track, ev) end,
            function(ev, opts) return self:holdNote(track, ev, opts) end)
    end
    require("src.fastpads"):commit()

    -- Held notes end when their button goes up, a page takes the controls,
    -- or the track is no longer the active one
    for s = 1, 4 do
        local list = self.held[s]
        for i = #list, 1, -1 do
            local h = list[i]
            h:advance()
            h.ageSec = h.ageSec + dt
            local done
            if h.fixedLen then
                -- fixed length: by ticks, or by time when the clock is paused
                -- (time runs a frame ahead of the ticks, so it would end a
                -- note a frame early, or in the frame that started it)
                done = h.elapsed >= h.fixedLen
                    or (not Looper.playing and h.ageSec >= h.fixedLen / Looper:getTicksPerSecond())
            elseif not h.manual then
                done = not Input.down[h.ev.action]
            end
            if done and h.offSample then
                require("src.synth"):withTimestamp(h.offSample, function() h:release() end)
            elseif done or controlsBlocked or s ~= Looper.activeTrack then
                h:release()
            end
        end
    end

    -- Sounding notes on all tracks (bass bends, pad chord changes and tone)
    for slot = 1, #Looper.tracks do
        local trk = Looper.tracks[slot]
        local d = self:getDefinition(trk.instrumentId)
        if d.updateVoices then
            d:updateVoices(dt, trk.state, trk)
        end
    end
end

return Instruments
