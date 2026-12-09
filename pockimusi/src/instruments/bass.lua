-- ============================================================================
-- src/instruments/bass.lua — "Compass" Ribbon Bass & Lead Instrument Module
-- ============================================================================

local Theory = require("src.theory")
local Input  = require("src.input")
local Synth  = require("src.synth")
local Looper = require("src.looper")
local Harmony = require("src.harmony")
local Patches = require("src.instruments.patches")
local Util    = require("src.instruments.util")

local math_max           = math.max
local Instruments_bendAt = Util.bendAt

local Bass = {
    id = "bass",
    group = "BASS",
    name = "BASS",
    shortName = "BASS",
    eventClass = "mono",     -- Bass and Lead play each other's notes (kept on a swap)
    defaultGridIndex = 3, -- 1/16

    -- Track page PATCH row: the sound pool (src/instruments/patches.lua)
    HOME_GROUP = "BASS",
    DEFAULT_PATCH = "bass_saw",
    REGISTER = 3,            -- 0 semitones = C3
    VOICES = 6,
    -- Track page GLIDE row: how fast legato and bends reach the new pitch
    -- (fraction of the remaining distance covered per second)
    GLIDES = { "FAST", "MEDIUM", "SLOW" },
    GLIDE_RATES = { FAST = 40.0, MEDIUM = 18.0, SLOW = 8.0 },
    -- L1 + R1 = APPROACH: the note leads into the NEXT chord's root.
    -- D-pad up (any up direction) = a half step above it, down = the root
    -- itself, early (an anticipation); neutral or sideways = a half step below.
    APPROACH_OFFSET = { BELOW = -1, ABOVE = 1, PUSH = 0 },
    COMPASS_DEGREE_MAP = {
        DOWN       = -2,      -- the 5th below the root (shown as "L5")
        DOWN_LEFT  = 2,
        LEFT       = 3,
        UP_LEFT    = 4,
        UP         = 5,
        UP_RIGHT   = 6,
        RIGHT      = 7,
        DOWN_RIGHT = 8,
        NEUTRAL    = 1,       -- resting D-pad = the root
    },
}

function Bass:newState()
    return {
        activeDegree = 1,
        lastSemis = 0,
        oscPhase = 0.0,
        oscAmp = 0.08,
        oscFreqRatio = 1.0,
        lastArticulation = "HOLD",
        patch = "bass_saw",        -- Track page PATCH row
        glide = "MEDIUM",          -- Track page GLIDE row
        follow = true,             -- Track page FOLLOW row

        -- Live playing
        voices = {},               -- [live ev] = voice
        handles = {},              -- live held-note handles, newest last (kept while their tail sounds)
        -- Playback
        playing = {},              -- [recorded ev] = { voice, elapsed, lastTick, semis }
        lastPlay = nil,            -- newest playback entry (legato takes its voice over)
        -- Stage view: the sounding voice's pitch and level, one sample per frame
        trace = {},                -- ring of { semis, level, released } or false (silent)
        traceHead = 0,
    }
end
-- The approach for a D-pad direction while L1 + R1 are held
local APPROACH_FOR = {
    NEUTRAL = "BELOW", LEFT = "BELOW", RIGHT = "BELOW",
    UP = "ABOVE", UP_LEFT = "ABOVE", UP_RIGHT = "ABOVE",
    DOWN = "PUSH", DOWN_LEFT = "PUSH", DOWN_RIGHT = "PUSH",
}
Bass.APPROACH_FOR = APPROACH_FOR

-- How a degree is shown: 1..8, and "L5" for the 5th below the root (-2)
function Bass:degreeLabel(deg)
    if deg == -2 then return "L5" end
    return tostring(deg)
end

-- ---------------------------------------------------------------------------
-- Track page rows: PATCH (sound) and GLIDE (setting)
-- ---------------------------------------------------------------------------
local indexOf = Util.indexOf
local itemsOf = Util.itemsOf
local ON_OFF  = Util.ON_OFF

function Bass:getPatch(state)
    return Patches.get(self, state)
end

function Bass:getGlideRate(state)
    return self.GLIDE_RATES[state.glide] or self.GLIDE_RATES.MEDIUM
end

function Bass:getSoundRows(state)
    return {
        Patches.row(self, state),
        { key = "GLIDE", label = "GLIDE", value = state.glide, kind = "setting",
          items = itemsOf(self.GLIDES), index = indexOf(self.GLIDES, state.glide) },
        { key = "FOLLOW", label = "FOLLOW", value = state.follow and "ON" or "OFF", kind = "setting",
          items = ON_OFF, index = state.follow and 2 or 1 },
    }
end

function Bass:cycleRowSound(state, rowIdx, delta, quiet)
    if rowIdx ~= 1 then return end
    Patches.step(self, state, delta)
    if not quiet then self:previewRowSound(state, rowIdx) end
end

function Bass:previewRowSound(state, rowIdx)
    if rowIdx ~= 1 then return end
    Patches.preview(self, state, Theory:getRootSemis(), 0.85)
end

-- The pitch of a D-pad degree: over `chord` when following, else in the key.
-- `acc`: a semitone accidental (Dial's flat / sharp; Bass notes have none).
function Bass:pitchFor(state, degree, octave, chord, acc)
    if state.follow and chord then
        return Theory:getChordDegreeSemis(chord, degree) + (octave or 0) * 12 + (acc or 0)
    end
    return Theory:getScaleDegreeSemis(degree) + (octave or 0) * 12 + (acc or 0)
end

-- An approach note's pitch: a half step below / above the root of `chord`
-- (the chord it leads into), or that root itself (PUSH)
function Bass:approachPitch(state, kind, chord)
    chord = chord or Harmony:tonic()
    return Theory:getChordDegreeSemis(chord, 1) + (self.APPROACH_OFFSET[kind] or -1)
end

-- The chord an approach note at loop tick `tick` leads into. FOLLOW OFF
-- ignores track C, so the line leads home to the key's root.
function Bass:approachChord(state, tick)
    if state.follow then return Harmony:nextChordAt(tick) end
    return Harmony:tonic()
end

-- The loop tick a note pressed now will be recorded on (snapped to the
-- track's grid, as Looper:recordEvent does). Live notes read their chord
-- there, so a note sounds the same live and on playback.
function Bass:noteTick(track)
    local t = Looper.tick
    local grid = track and Looper:getTrackGrid(track.slot)
    local step = grid and grid.stepTicks
    if step then t = (math.floor(t / step + 0.5) * step) % Looper:getLoopTicks() end
    return t
end

function Bass:cycleSetting(state, key, delta)
    if key == "FOLLOW" then
        state.follow = not state.follow
        return
    end
    if key ~= "GLIDE" then return end
    local n = #self.GLIDES
    state.glide = self.GLIDES[((indexOf(self.GLIDES, state.glide) - 1 + delta) % n) + 1]
end

-- Stage subtitle under the D-pad: only while L1 + R1 pick an approach
-- (nil = the usual "SCALE DEGREE"; instruments built on the Bass never set it)
function Bass:getDpadSubtitle(state)
    if state.approach then return "APPROACH" end
    return nil
end

function Bass:updateVisuals(dt, state)
    state.oscAmp = math_max(0.08, state.oscAmp - dt * 2.2)
    state.oscPhase = state.oscPhase + dt * 18.0 * state.oscFreqRatio
end

-- ---------------------------------------------------------------------------
-- Live input
--   B hold · A legato · Y staccato (one grid step) · X accent + vibrato
--   D-pad = degree, L1/R1 = octave. While a note is held, or still fading
--   after release, pitch changes glide and are recorded as bends.
-- ---------------------------------------------------------------------------
local ARTICULATION = { B = "HOLD", A = "LEGATO", Y = "STACCATO", X = "ACCENT" }

-- Held right now? The handle is released a moment after its button goes up
-- (after this instrument has read the input), so check the button too.
-- Staccato notes (fixed length) don't depend on the button.
local function physicallyHeld(h)
    return h:isHeld() and (h.fixedLen ~= nil or Input.down[h.ev.action])
end

-- The note that pitch changes go to: the newest held note, or the newest
-- note's fading tail
local function bendTarget(state)
    local h = state.handles[#state.handles]
    if not h then return nil end
    local v = state.voices[h.ev]
    if h:isHeld() or (v and v:isSounding()) then return h end
    return nil
end

function Bass:updateInput(dt, state, track, play, hold)
    local dir = Input:get8WayDirection()
    local deg = self.COMPASS_DEGREE_MAP[dir] or 1
    state.activeDegree = deg
    -- Where a note pressed now lands, and the chord it follows there (read
    -- once, at the note's start; playback reads the same tick)
    local tickNow = self:noteTick(track)
    local chordNow = state.follow and Harmony:chordAt(tickNow) or nil
    -- L1 + R1: approach notes into the next chord, instead of an octave
    local approach = (Input.down.L1 and Input.down.R1) and APPROACH_FOR[dir] or nil
    local octave = approach and 0 or ((Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0))
    local semis
    if approach then
        local into = self:approachChord(state, tickNow)
        semis = self:approachPitch(state, approach, into)
        state.approachInto = into
    else
        semis = self:pitchFor(state, deg, octave, chordNow)
        state.approachInto = nil
    end
    state.approach = approach

    -- Forget handles whose notes are over (keep the newest: its tail may still bend)
    for i = #state.handles - 1, 1, -1 do
        local h = state.handles[i]
        local v = state.voices[h.ev]
        if not h:isHeld() and not (v and v:isSounding()) then
            state.voices[h.ev] = nil
            table.remove(state.handles, i)
        end
    end

    local patch = self:getPatch(state)
    local mono = not (patch and patch.rings)

    for _, btn in ipairs({ "B", "A", "Y", "X" }) do
        if Input.pressed[btn] then
            local prev = state.handles[#state.handles]
            local ev = { action = btn, degree = deg, octave = octave, semis = semis,
                         vel = (btn == "X") and 1.0 or 0.85, approach = approach }
            if approach then ev.degree = 1 end      -- other instruments: the root
            local opts

            if btn == "A" then
                ev.glideFrom = state.lastSemis
                ev.glideFromDegree, ev.glideFromOctave = state.lastDegree, state.lastOctave
                -- Legato: take over the held note's voice (no new attack)
                if prev and physicallyHeld(prev) and mono then
                    state.takeover = state.voices[prev.ev]
                    state.voices[prev.ev] = nil      -- so releasing it doesn't stop the voice
                    ev.legato = true                 -- replays on the same voice too
                end
            elseif btn == "Y" then
                local grid = Looper:getTrackGrid(track.slot)
                opts = { fixedLen = grid.stepTicks or (Looper.PPQN / 4) }
            end

            local cut = mono and prev and physicallyHeld(prev)
            if cut then
                prev:release()                       -- mono: the new note ends the old one here
            end

            state.lastArticulation = ARTICULATION[btn]
            local h = hold(ev, opts)
            h.bentSemis, h.bentOctave = semis, octave
            h.chord = chordNow                       -- its bends stay over the same chord
            h.approach = approach                    -- approach notes don't bend
            table.insert(state.handles, h)
            state.takeover = nil
            if approach then
                -- a legato note after it glides from the approach pitch
                state.lastSemis, state.lastDegree, state.lastOctave = semis, nil, nil
            end

            -- Both notes snap to the grid on their own: make the old one end
            -- exactly where the new one starts, so playback has no gap or overlap
            if cut and prev.rec and h.rec then
                local len = (h.rec.tick - prev.rec.tick) % Looper:getLoopTicks()
                if len > 0 then prev.rec.len = len end
            end
        end
    end

    -- Pitch changes glide the held note (or its fading tail) and are recorded.
    -- In the tail, only a D-pad direction moves the note: letting go of the
    -- D-pad or a shoulder together with the button doesn't drag it down.
    local h = bendTarget(state)
    if h and not h.approach then
        local tDeg, tOct = deg, octave
        if not physicallyHeld(h) then
            if Input:get8WayDirection() == "NEUTRAL" then tDeg = nil end
            if not (Input.down.L1 or Input.down.R1) then tOct = h.bentOctave end
        end
        if tDeg then
            local tSemis = self:pitchFor(state, tDeg, tOct, h.chord)
            if tSemis ~= h.bentSemis then
                h.bentSemis, h.bentOctave = tSemis, tOct
                h:bend({ degree = tDeg, octave = tOct, semis = tSemis })
                state.lastSemis, state.lastDegree, state.lastOctave = tSemis, tDeg, tOct
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Sound
-- ---------------------------------------------------------------------------
function Bass:startVoice(ev, state, track, semis, glideFrom)
    semis = semis or ev.semis or 0
    if glideFrom == nil then glideFrom = ev.glideFrom end
    return Patches.noteOn(self, state, semis, ev.vel or 0.85, {
        track = track,
        glideFrom = glideFrom,
        glideRate = self:getGlideRate(state),
        vibrato = (ev.action == "X"),
    })
end

function Bass:showNote(state, semis)
    state.lastSemis = semis
    state.oscAmp = 1.0
    state.oscFreqRatio = 2.0 ^ (semis / 12.0)
end

function Bass:noteOn(ev, state, track, isPlayback)
    local semis = ev.semis or 0
    if not isPlayback then
        local voice = state.takeover
        if voice and voice:isSounding() then
            voice:resume()
            if voice.setGlideRate then voice:setGlideRate(self:getGlideRate(state)) end
            voice:setPitch(semis)                     -- legato: glide, no new attack
        else
            voice = self:startVoice(ev, state, track)
        end
        state.voices[ev] = voice
        state.lastDegree, state.lastOctave = ev.degree, ev.octave
    else
        -- Following: the stored degree is played over the chord at the note's
        -- start (so chords recorded or changed later re-harmonise the line)
        local chord, glideFrom
        if ev.approach then
            -- an approach note leads into the chord after its own tick
            semis = self:approachPitch(state, ev.approach, self:approachChord(state, ev.tick))
        elseif state.follow and ev.degree then
            chord = Harmony:chordAt(ev.tick, self.CHORD_LOOKAHEAD)   -- nil = the default 1/16
            semis = self:pitchFor(state, ev.degree, ev.octave, chord, ev.acc)
            if ev.glideFromDegree then
                glideFrom = self:pitchFor(state, ev.glideFromDegree, ev.glideFromOctave, chord)
            end
        end
        -- Legato on playback: a note recorded as legato takes over the
        -- previous note's voice if it is still sounding or released only just
        -- now (the old note ends on this note's tick)
        local voice
        local prev = state.lastPlay
        if ev.legato and prev and prev.voice and prev.voice:isSounding() then
            local since = prev.voice:releasedFor()
            if not since or since <= 0.05 then
                voice = prev.voice
                voice:resume()
                if voice.setGlideRate then voice:setGlideRate(self:getGlideRate(state)) end
                voice:setPitch(semis)
                for e, p in pairs(state.playing) do
                    if p == prev then state.playing[e] = nil end
                end
            end
        end
        voice = voice or self:startVoice(ev, state, track, semis, glideFrom)
        if voice then
            local entry = { voice = voice, elapsed = 0.0, lastTick = Looper.tick, semis = semis, base = semis, chord = chord }
            state.playing[ev] = entry
            state.lastPlay = entry
        end
    end
    self:showNote(state, semis)
end

function Bass:noteOff(ev, state, track, isPlayback)
    local voice
    if isPlayback then
        local p = state.playing[ev]
        voice = p and p.voice                         -- entry stays: its tail may still bend
    else
        voice = state.voices[ev]
    end
    if voice and voice.noteOff then voice:noteOff() end
end

-- Live pitch change from a handle (B5)
function Bass:bendTo(ev, fields, state, track)
    local voice = state.voices[ev]
    if voice and voice.setPitch then
        if voice.setGlideRate then voice:setGlideRate(self:getGlideRate(state)) end
        voice:setPitch(fields.semis)
        self:showNote(state, fields.semis)
    end
end

Bass.TRACE_SAMPLES = 72            -- 1.2 s at 60 fps

-- The voice the stage view follows: the newest live note while it sounds,
-- otherwise the newest playback note
function Bass:getDisplayVoice(state)
    local h = state.handles[#state.handles]
    local v = h and state.voices[h.ev]
    if v and v.isSounding and v:isSounding() then return v, h.ev end
    local p = state.lastPlay
    if p and p.voice and p.voice.isSounding and p.voice:isSounding() then return p.voice end
    return nil
end

-- Pitch trace samples, oldest first (false = silent)
function Bass:getTrace(state)
    local out, n = {}, self.TRACE_SAMPLES
    for i = 1, n do
        local idx = ((state.traceHead + i - 1) % n) + 1
        local v = state.trace[idx]
        if v == nil then v = false end
        out[i] = v
    end
    return out
end

function Bass:sampleTrace(state)
    local v = self:getDisplayVoice(state)
    local n = self.TRACE_SAMPLES
    state.traceHead = (state.traceHead % n) + 1
    if v and v.getLevel then
        local level = v:getLevel()
        local pitch = v:getPitch()
        state.trace[state.traceHead] = { semis = pitch, level = level, released = v:isReleased() }
        -- the oscilloscope follows the real voice
        state.oscFreqRatio = 2.0 ^ (pitch / 12.0)
        state.oscAmp = math_max(0.08, math.min(1.0, level * 1.6))
    else
        state.trace[state.traceHead] = false
    end
end

-- Playback: apply recorded bends (including the release tail); drop notes
-- that have gone silent
function Bass:updateVoices(dt, state, track)
    self:sampleTrace(state)
    local loop = Looper:getLoopTicks()
    for ev, p in pairs(state.playing) do
        local v = p.voice
        if not (v and v.isSounding and v:isSounding()) then
            state.playing[ev] = nil
            if state.lastPlay == p then state.lastPlay = nil end
        else
            local d = (Looper.tick - p.lastTick) % loop
            if d < loop * 0.5 then p.elapsed = p.elapsed + d end
            p.lastTick = Looper.tick
            local kf = Instruments_bendAt(ev, p.elapsed)
            -- no bend yet: the note's own pitch; bends follow the same chord
            local target = p.base or ev.semis
            if kf then
                if p.chord and kf.degree then
                    target = self:pitchFor(state, kf.degree, kf.octave, p.chord, kf.acc)
                else
                    target = kf.semis
                end
            end
            if target and target ~= p.semis then
                p.semis = target
                if v.setGlideRate then v:setGlideRate(self:getGlideRate(state)) end
                v:setPitch(target)
                self:showNote(state, target)
            end
        end
    end
end

-- Save / load (Phase C)
function Bass:saveState(state)
    return { patch = state.patch, glide = state.glide, follow = state.follow }
end

function Bass:loadState(state, data)
    if type(data) ~= "table" then return end
    Patches.load(self, state, data.patch)
    for _, g in ipairs(self.GLIDES) do
        if data.glide == g then state.glide = g end
    end
    if type(data.follow) == "boolean" then state.follow = data.follow end
end

return Bass
