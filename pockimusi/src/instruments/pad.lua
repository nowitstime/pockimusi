-- ============================================================================
-- src/instruments/pad.lua — Chord Pad (SPEC §7.4, plan: PHASE_E.md)
--
-- Each face button holds the current chord as a sustained voicing:
--   B full · A open (root, 5th, octave) · Y high · X swell (full, slow attack)
-- L1 / R1 = octave, read at the press. Buttons layer.
-- LATCH ON (default): a tap holds the chord until the same button is tapped
-- again; tapping another shape swaps to it; pressing one while another is
-- still down layers the two. LATCH OFF: a chord sounds while its button is held.
-- D-pad = tone: UP / DOWN brightness, LEFT / RIGHT movement. The values stay
-- where they are left; sweeps while a chord sounds are recorded as keyframes.
-- FOLLOW ON: a held or recorded chord moves with the chord track, each voice
-- gliding to the nearest note of the new chord (voice leading).
-- FOLLOW OFF: it stays as played / recorded.
-- ============================================================================

local Config  = require("src.config")
local Theory  = require("src.theory")
local Input   = require("src.input")
local Synth   = require("src.synth")
local Looper  = require("src.looper")
local Harmony = require("src.harmony")
local Patches = require("src.instruments.patches")
local Util    = require("src.instruments.util")

local clamp     = Config.clamp
local math_abs  = math.abs
local math_max  = math.max
local math_min  = math.min
local math_sqrt = math.sqrt
local math_floor = math.floor

local Pad = {
    id = "pad",
    group = "TEXTURE",
    name = "PAD",
    shortName = "PAD",
    desc = "SUSTAINED CHORD WASH WITH LIVE TONE SWEEPS",
    cue  = "FACE: VOICINGS · D-PAD: TONE",
    defaultGridIndex = 5, -- FREE

    SHAPES = {
        B = { shape = "FULL", label = "FULL" },
        A = { shape = "OPEN", label = "OPEN" },
        Y = { shape = "HIGH", label = "HIGH" },
        X = { shape = "FULL", label = "SWELL", swell = true },
    },

    -- Track page rows
    HOME_GROUP = "PAD",
    DEFAULT_PATCH = "pad_warm",
    REGISTER = 4,             -- 0 semitones = C4
    VOICES = 12,              -- two four-note chords and a tail
    NEEDS_LOOP = true,        -- a held chord needs a patch that sustains
    ATTACKS = { "FAST", "MEDIUM", "SLOW" },
    ATTACK_TIMES = { FAST = 0.03, MEDIUM = 0.25, SLOW = 0.9 },
    RELEASES = { "SHORT", "MEDIUM", "LONG" },
    RELEASE_TIMES = { SHORT = 0.25, MEDIUM = 0.9, LONG = 2.5 },

    SWELL_FACTOR = 3.0,       -- X: this many times the ATTACK row...
    SWELL_MIN = 1.2,          -- ...and at least this long (seconds)
    STRIKE_MAX_ATTACK = 0.1,  -- a patch's attack one-shot plays on attacks up to this
    CHORD_GLIDE = 14.0,       -- how fast notes move to a new chord (as the bass's glide rates)
    SWEEP_RATE = 0.65,        -- D-pad: brightness / movement change per second
    TONE_STEP = 0.04,         -- a recorded sweep gets a keyframe per this much change
    LEVEL = 0.9,              -- a chord's level, shared between its notes
    FACE = { "B", "A", "Y", "X" },
    -- Stage looks: BACKDROP is the default (blind test round 3, 2026-12-23);
    -- the others stay on the LOOK (TEST) row for more testing
    LOOKS = { "BACKDROP", "SIDE", "BANDS", "CORNER", "CLASSIC" },
    LEAD_DRIFT = 2.5,         -- voice leading: cost per semitone the chord's centre drifts past LEAD_SLACK from home
    LEAD_SLACK = 2,
    LEAD_SPREAD = 1.0,        -- ...and per semitone it spreads wider than home (+ LEAD_SLACK)
}

function Pad:newState()
    return {
        patch = "pad_warm",        -- Track page PATCH row
        latch = true,              -- Track page LATCH row
        look = "BACKDROP",         -- Track page LOOK (TEST) row
        follow = true,             -- Track page FOLLOW row
        attack = "MEDIUM",         -- Track page ATTACK row
        release = "MEDIUM",        -- Track page RELEASE row
        bright = 0.35,             -- D-pad UP / DOWN
        move = 0.30,               -- D-pad LEFT / RIGHT

        live = {},                 -- [live ev] = note
        playing = {},              -- [recorded ev] = note
        tails = {},                -- released voices still fading (for the stage view)
        lastLabel = nil,           -- the last button's shape, for the stage view
        lastChord = nil,
        lastLive = nil,            -- the newest live note
    }
end

-- ---------------------------------------------------------------------------
-- Track page rows: PATCH (sound), FOLLOW, ATTACK, RELEASE (settings)
-- ---------------------------------------------------------------------------
local indexOf, itemsOf, step = Util.indexOf, Util.itemsOf, Util.stepIndex
local ON_OFF = Util.ON_OFF

function Pad:getPatch(state)
    return Patches.get(self, state)
end

function Pad:getAttackTime(state, swell)
    local t = self.ATTACK_TIMES[state.attack] or self.ATTACK_TIMES.MEDIUM
    if swell then t = math_max(self.SWELL_MIN, t * self.SWELL_FACTOR) end
    return t
end

function Pad:getReleaseTime(state)
    return self.RELEASE_TIMES[state.release] or self.RELEASE_TIMES.MEDIUM
end

function Pad:getSoundRows(state)
    return {
        Patches.row(self, state),
        { key = "LATCH", label = "LATCH", value = state.latch and "ON" or "OFF", kind = "setting",
          items = ON_OFF, index = state.latch and 2 or 1 },
        { key = "FOLLOW", label = "FOLLOW", value = state.follow and "ON" or "OFF", kind = "setting",
          items = ON_OFF, index = state.follow and 2 or 1 },
        { key = "ATTACK", label = "ATTACK", value = state.attack, kind = "setting",
          items = itemsOf(self.ATTACKS), index = indexOf(self.ATTACKS, state.attack) },
        { key = "RELEASE", label = "RELEASE", value = state.release, kind = "setting",
          items = itemsOf(self.RELEASES), index = indexOf(self.RELEASES, state.release) },
        { key = "LOOK", label = "LOOK (TEST)", value = state.look, kind = "setting",
          items = itemsOf(self.LOOKS), index = indexOf(self.LOOKS, state.look) },
    }
end

function Pad:cycleRowSound(state, rowIdx, delta, quiet)
    if rowIdx ~= 1 then return end
    Patches.step(self, state, delta)
    if not quiet then self:previewRowSound(state, rowIdx) end
end

-- A short note on the key's root
function Pad:previewRowSound(state, rowIdx)
    if rowIdx ~= 1 or not self:getPatch(state) then return end
    local root = Theory:getPadVoicing(Harmony:tonic(), "OPEN", 0)[1]
    Patches.preview(self, state, root, 0.6, { attack = 0.03, release = 0.5, bright = state.bright, move = state.move }, 0.45)
end

function Pad:cycleSetting(state, key, delta)
    if key == "LATCH" then
        state.latch = not state.latch
    elseif key == "FOLLOW" then
        state.follow = not state.follow
    elseif key == "ATTACK" then
        state.attack = step(self.ATTACKS, state.attack, delta)
    elseif key == "RELEASE" then
        state.release = step(self.RELEASES, state.release, delta)
    elseif key == "LOOK" then
        state.look = step(self.LOOKS, state.look, delta)
    end
end

-- Erase page: the button's shape instead of its letter
function Pad:getActionLabel(state, btn)
    local s = self.SHAPES[btn]
    return s and s.label or btn
end

-- ---------------------------------------------------------------------------
-- Live input
-- ---------------------------------------------------------------------------
function Pad:updateInput(dt, state, track, play, hold)
    -- D-pad: tone. The values stay where they are left.
    local sweep = dt * self.SWEEP_RATE
    if Input.down.UP then state.bright = clamp(state.bright + sweep, 0.0, 1.0)
    elseif Input.down.DOWN then state.bright = clamp(state.bright - sweep, 0.0, 1.0) end
    if Input.down.RIGHT then state.move = clamp(state.move + sweep, 0.0, 1.0)
    elseif Input.down.LEFT then state.move = clamp(state.move - sweep, 0.0, 1.0) end

    local octave = (Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0)

    for _, btn in ipairs(self.FACE) do
        if Input.pressed[btn] then
            if state.latch and self:latchPress(state, btn) then
                -- tapped a sounding chord's button again: let it go
            else
                -- The chord now (FOLLOW OFF too: it only stops chords from moving later)
                local chord = Harmony:chordAt(Looper.tick)
                local notes = Theory:getPadVoicing(chord, self.SHAPES[btn].shape, octave)
                local ev = { action = btn, octave = octave, notes = notes, semis = notes[1],
                             key = Theory:getRootSemis(), vel = 0.6,
                             bright = state.bright, move = state.move }
                state.pressChord = chord
                local h = hold(ev, state.latch and { manual = true } or nil)
                state.pressChord = nil
                local note = state.live[ev]
                if note then note.handle = h end
            end
        end
    end

    -- A sweep while holding is recorded on every held note
    for _, note in pairs(state.live) do
        local h = note.handle
        if h and h:isHeld() and (math_abs(state.bright - note.bright) >= self.TONE_STEP
                                 or math_abs(state.move - note.move) >= self.TONE_STEP) then
            note.bright, note.move = state.bright, state.move
            h:bend({ bright = state.bright, move = state.move })
        end
    end
end

-- LATCH: a press on a face button. Tapping the button of a sounding chord lets
-- it go (returns true: nothing new starts). Otherwise, unless another face
-- button is still down (layering), the chords sounding now are let go so the
-- new one takes their place.
function Pad:latchPress(state, btn)
    local same, others = {}, {}
    for ev, note in pairs(state.live) do
        if ev.action == btn then same[#same + 1] = note else others[#others + 1] = note end
    end
    local function letGo(list)
        for _, note in ipairs(list) do
            if note.handle then note.handle:release()
            else state.live[note.ev] = nil; self:releaseNote(note, state) end
        end
    end
    if #same > 0 then
        letGo(same)
        return true
    end
    for _, b in ipairs(self.FACE) do
        if b ~= btn and Input.down[b] then return false end      -- layering
    end
    letGo(others)
    return false
end

-- True while LATCH holds a chord the player isn't pressing
function Pad:isLatched(state)
    if not state.latch then return false end
    return next(state.live) ~= nil
end

-- ---------------------------------------------------------------------------
-- Sound
-- ---------------------------------------------------------------------------
local function unit(v, default)
    if type(v) ~= "number" or v ~= v then return default end
    return clamp(v, 0.0, 1.0)
end

-- The notes a recorded event plays when it isn't following: as recorded,
-- moved with the key. Checked, because events can come from a save file.
function Pad:storedNotes(ev)
    local shift = Theory:keyShift(ev.key)
    local out = {}
    if type(ev.notes) == "table" then
        for i = 1, 4 do
            local n = ev.notes[i]
            if type(n) == "number" and n == n then
                out[#out + 1] = clamp(n + shift, Theory.PAD_RANGE.low - 12, Theory.PAD_RANGE.high + 12)
            end
        end
    end
    if #out > 0 then return out end
    return nil
end

function Pad:voicingFor(ev, chord)
    local shape = self.SHAPES[ev.action] or self.SHAPES.B
    local octave = (type(ev.octave) == "number") and clamp(math.floor(ev.octave), -1, 1) or 0
    return Theory:getPadVoicing(chord, shape.shape, octave)
end

-- Start a chord: one voice per note
function Pad:startNote(ev, state, track, notes, chord, bright, move)
    local shape = self.SHAPES[ev.action] or self.SHAPES.B
    local attack = self:getAttackTime(state, shape.swell)
    local vel = clamp((ev.vel or 0.6) / 0.6, 0.0, 1.0) * self.LEVEL / math_sqrt(#notes)
    local note = { ev = ev, voices = {}, pitches = {}, chord = chord, rootIndex = Theory.rootIndex,
                   bright = bright, move = move }
    -- the chord sounding exactly now (the note's own chord may be one that
    -- starts a moment later): changes of this one move a following note
    note.exact = Harmony:chordAt(Looper.tick, 0)
    for i, semis in ipairs(notes) do
        local v = Patches.noteOn(self, state, semis, vel, {
            track = track,
            attack = attack,
            release = self:getReleaseTime(state),
            bright = bright,
            move = move,
            glideRate = self.CHORD_GLIDE,
            noAttack = attack > self.STRIKE_MAX_ATTACK,
        })
        if v then
            note.voices[#note.voices + 1] = v
            note.pitches[#note.voices] = semis
        end
    end
    state.lastLabel, state.lastChord = shape.label, chord
    return note
end

function Pad:noteOn(ev, state, track, isPlayback)
    if not isPlayback then
        local chord = state.pressChord or Harmony:chordAt(Looper.tick)
        local notes = self:storedNotes(ev) or self:voicingFor(ev, chord)
        local note = self:startNote(ev, state, track, notes, chord, state.bright, state.move)
        state.live[ev] = note
        state.lastLive = note
        return
    end

    local chord = Harmony:chordAt(ev.tick)
    local notes = (not state.follow) and self:storedNotes(ev) or self:voicingFor(ev, chord)
    local old = state.playing[ev]
    if old then self:releaseNote(old, state) end        -- shouldn't happen; never leave a note hanging
    local note = self:startNote(ev, state, track, notes, chord, unit(ev.bright, state.bright), unit(ev.move, state.move))
    note.elapsed, note.lastTick = 0.0, Looper.tick
    state.playing[ev] = note
end

function Pad:releaseNote(note, state)
    for _, v in ipairs(note.voices) do
        v:noteOff()
        state.tails[#state.tails + 1] = v
    end
end

function Pad:noteOff(ev, state, track, isPlayback)
    local set = isPlayback and state.playing or state.live
    local note = set[ev]
    if not note then return end
    set[ev] = nil
    self:releaseNote(note, state)
end

-- Voice leading: the new chord's notes (`home`, the shape's own voicing)
-- given to the voices now at `prev` so each moves as little as it can. Each
-- voice takes one of the chord's pitch classes, in whatever octave is
-- nearest, and every pitch class is used. A doubled note other than the
-- root costs a little, no two voices share a pitch, all stay in the pad's
-- range, and the chord's centre is kept near the shape's own so a long
-- progression doesn't wander off.
local function pc(n) return n % 12 end

function Pad:leadVoices(prev, home)
    local n = #prev
    if n ~= #home or n == 0 or n > 4 then return home end
    local lo, hi = Theory.PAD_RANGE.low, Theory.PAD_RANGE.high
    local classes, seen, homeSum = {}, {}, 0
    local homeLo, homeHi = home[1], home[1]
    for i = 1, n do
        homeSum = homeSum + home[i]
        homeLo, homeHi = math_min(homeLo, home[i]), math_max(homeHi, home[i])
        local c = pc(home[i])
        if not seen[c] then seen[c] = true; classes[#classes + 1] = home[i] end
    end
    local k, rootPc = #classes, pc(home[1])
    local best, bestCost
    local pick, cand, used = {}, {}, {}
    local function score()
        for j = 1, k do used[j] = 0 end
        local cost, sum = 0, 0
        for i = 1, n do
            local j = pick[i]
            used[j] = used[j] + 1
            local target = classes[j]
            local c = target + 12 * math_floor((prev[i] - target) / 12 + 0.5)
            while c < lo do c = c + 12 end
            while c > hi do c = c - 12 end
            cand[i] = c
            cost = cost + math_abs(c - prev[i])
            sum = sum + c
        end
        for j = 1, k do
            if used[j] == 0 then return end                       -- every note of the chord
            if used[j] > 1 and pc(classes[j]) ~= rootPc then cost = cost + 1.5 end
        end
        for i = 1, n - 1 do
            for j = i + 1, n do
                if cand[i] == cand[j] then return end             -- no unisons
            end
        end
        local cLo, cHi = cand[1], cand[1]
        for i = 2, n do cLo, cHi = math_min(cLo, cand[i]), math_max(cHi, cand[i]) end
        local slack = self.LEAD_SLACK
        cost = cost + self.LEAD_DRIFT * math_max(0, math_abs(sum - homeSum) / n - slack)
                    + self.LEAD_SPREAD * math_max(0, (cHi - cLo) - (homeHi - homeLo) - slack)
        if not bestCost or cost < bestCost - 1e-9 then
            bestCost, best = cost, { unpack(cand, 1, n) }
        end
    end
    local function walk(i)
        if i > n then score() return end
        for j = 1, k do pick[i] = j; walk(i + 1) end
    end
    walk(1)
    if not best then return home end
    return best
end

-- FOLLOW ON: when the chord at the playhead changes, the note's voices glide
-- to the nearest notes of the same shape on the new chord (and when the key
-- changes)
function Pad:followChord(note, exact)
    exact = exact or Harmony:chordAt(Looper.tick, 0)
    local rootIdx = Theory.rootIndex
    if note.rootIndex == rootIdx and Theory:sameChord(exact, note.exact) then return end
    note.exact = exact
    if note.rootIndex == rootIdx and Theory:sameChord(exact, note.chord) then return end
    note.chord = exact
    note.rootIndex = rootIdx
    local notes = self:leadVoices(note.pitches, self:voicingFor(note.ev, exact))
    for i, v in ipairs(note.voices) do
        if notes[i] then
            if v.setGlideRate then v:setGlideRate(self.CHORD_GLIDE) end
            v:setPitch(notes[i])
            note.pitches[i] = notes[i]
        end
    end
end

local function setTone(note)
    for _, v in ipairs(note.voices) do
        if v.setTone then v:setTone(note.bright, note.move) end
    end
end

-- The latest tone keyframe at `elapsed` ticks into a recorded note
-- (skips pitch-only keyframes, unlike Util.bendAt)
local function toneAt(ev, elapsed)
    local bend, found = ev.bend, nil
    if type(bend) ~= "table" then return nil end
    for i = 1, #bend do
        local kf = bend[i]
        if type(kf) ~= "table" or type(kf.dt) ~= "number" or kf.dt > elapsed then break end
        if kf.bright or kf.move then found = kf end
    end
    return found
end

-- Every frame, every track: tone and chord changes on sounding notes
function Pad:updateVoices(dt, state, track)
    local exactChord = nil
    -- Live notes: only push setTone when bright/move actually changed
    for _, note in pairs(state.live) do
        if note._sentBright ~= state.bright or note._sentMove ~= state.move then
            note._sentBright = state.bright
            note._sentMove   = state.move
            for i = 1, #note.voices do
                local v = note.voices[i]
                if v.setTone then v:setTone(state.bright, state.move) end
            end
        end
        if state.follow then
            if not exactChord then exactChord = Harmony:chordAt(Looper.tick, 0) end
            self:followChord(note, exactChord)
            state.lastChord = note.chord
        end
    end

    -- Recorded notes: the tone stored on the event, then its keyframes
    for ev, note in pairs(state.playing) do
        Util.advanceElapsed(note)
        local kf = toneAt(ev, note.elapsed)
        if kf then
            local nb = unit(kf.bright, note.bright)
            local nm = unit(kf.move, note.move)
            if nb ~= note.bright or nm ~= note.move then
                note.bright = nb
                note.move = nm
                setTone(note)
            end
        end
        if state.follow then
            if not exactChord then exactChord = Harmony:chordAt(Looper.tick, 0) end
            self:followChord(note, exactChord)
        end
    end

    for i = #state.tails, 1, -1 do
        if not state.tails[i]:isSounding() then table.remove(state.tails, i) end
    end
end

-- ---------------------------------------------------------------------------
-- Stage view helpers
-- ---------------------------------------------------------------------------
-- Every sounding voice: { semis, level (0..1), bright, held }
function Pad:getSounding(state)
    local out = {}
    local function add(v, held)
        if v:isSounding() then
            out[#out + 1] = { semis = v:getPitch(), target = v.getTargetPitch and v:getTargetPitch() or v:getPitch(),
                              level = clamp(v:getLevel() * 3.0, 0.0, 1.0),
                              bright = v:getBright(), move = v:getMove(), held = held }
        end
    end
    for _, v in ipairs(state.tails) do add(v, false) end
    for _, note in pairs(state.playing) do
        for _, v in ipairs(note.voices) do add(v, true) end
    end
    for _, note in pairs(state.live) do
        for _, v in ipairs(note.voices) do add(v, true) end
    end
    return out
end

-- The newest live note (the one the stage view names), or nil
function Pad:getLiveNote(state)
    local note = state.lastLive
    if note and state.live[note.ev] == note then return note end
    local _, any = next(state.live)
    return any
end

-- ---------------------------------------------------------------------------
-- Save / load (Phase C)
-- ---------------------------------------------------------------------------
function Pad:saveState(state)
    return { patch = state.patch, latch = state.latch, look = state.look, follow = state.follow, attack = state.attack, release = state.release,
             bright = state.bright, move = state.move }
end

function Pad:loadState(state, data)
    if type(data) ~= "table" then return end
    Patches.load(self, state, data.patch)
    for _, a in ipairs(self.ATTACKS) do
        if data.attack == a then state.attack = a end
    end
    for _, r in ipairs(self.RELEASES) do
        if data.release == r then state.release = r end
    end
    if type(data.follow) == "boolean" then state.follow = data.follow end
    if type(data.latch) == "boolean" then state.latch = data.latch end
    for _, l in ipairs(self.LOOKS) do
        if data.look == l then state.look = l end
    end
    state.bright = unit(data.bright, state.bright)
    state.move = unit(data.move, state.move)
end

return Pad
