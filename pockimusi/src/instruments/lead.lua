-- ============================================================================
-- src/instruments/lead.lua — Lead / Arp (SPEC §7.5, plan: PHASE_F.md)
--
-- Built on the Bass: the same D-pad degrees, event fields, follow rule,
-- voices and playback (everything not defined here comes from bass.lua).
--   B  a held note; D-pad and shoulders glide it while held (recorded bends)
--   A / Y / X  three arp patterns from the active ARP STYLE, running while held
-- The arp draws pitches from a ladder over the current chord (ARP PATTERN),
-- starting from the D-pad's degree, locked to ARP RATE with the track's swing.
-- REGISTER shifts the whole track (LOW C3 / MID C4 / HIGH C5); L1 / R1 = live
-- octave; both = rate x2.
-- Every arp step is an ordinary recorded note, so playback, chord-follow,
-- erase and Bass <-> Lead swaps need nothing special.
-- ============================================================================

local Theory  = require("src.theory")
local Input   = require("src.input")
local Synth   = require("src.synth")
local Looper  = require("src.looper")
local Harmony = require("src.harmony")
local Bass    = require("src.instruments.bass")
local Patches = require("src.instruments.patches")

local math_floor  = math.floor
local math_max    = math.max
local math_min    = math.min
local math_random = math.random

-- 16-step bar-locked groove masks for ACID and GROOVE SKIP.
-- false = rest; table = { hit, acc, anchor, slide, oct, gate }
local GROOVE_MASKS = {
    DRIVE = {
        { acc = true,  gate = 0.65 },  -- 1  (beat 1)
        false,                         -- 2
        { acc = false, gate = 0.45 },  -- 3
        { acc = true,  gate = 0.55 },  -- 4  (303 push)
        false,                         -- 5  (beat 2)
        { acc = false, gate = 0.45 },  -- 6
        { acc = true,  gate = 0.65 },  -- 7
        { acc = false, gate = 0.45 },  -- 8
        { acc = true,  gate = 0.65 },  -- 9  (beat 3)
        false,                         -- 10
        { acc = false, gate = 0.45 },  -- 11
        { acc = false, gate = 0.45 },  -- 12
        { acc = true,  gate = 0.65 },  -- 13 (beat 4)
        false,                         -- 14
        { acc = true,  gate = 0.60 },  -- 15
        { acc = false, gate = 0.45 },  -- 16
    },
    SLIDE = {
        { anchor = true,  acc = true,  gate = 0.65 },               -- 1
        { anchor = true,  acc = false, gate = 0.48 },               -- 2
        { anchor = false, acc = false, slide = true, gate = 1.05 }, -- 3 -> slides into 4
        { anchor = false, acc = true,  gate = 0.65 },               -- 4
        false,                                                      -- 5
        { anchor = true,  acc = false, gate = 0.50 },               -- 6
        { anchor = false, acc = true,  slide = true, gate = 1.05 }, -- 7 -> slides into 8
        { anchor = true,  acc = false, gate = 0.55 },               -- 8
        { anchor = true,  acc = true,  gate = 0.65 },               -- 9
        false,                                                      -- 10
        { anchor = false, acc = false, slide = true, gate = 1.05 }, -- 11 -> slides into 12
        { anchor = false, acc = true,  gate = 0.65 },               -- 12
        { anchor = true,  acc = false, gate = 0.50 },               -- 13
        { anchor = false, acc = false, slide = true, gate = 1.05 }, -- 14 -> slides into 15
        { anchor = false, acc = true,  gate = 0.65 },               -- 15
        false,                                                      -- 16
    },
    BOUNCE = {
        { anchor = true,  oct = 0, acc = true,  gate = 0.55 }, -- 1
        false,                                                 -- 2
        { anchor = true,  oct = 1, acc = true,  gate = 0.45 }, -- 3  (+1 oct snap)
        { anchor = false, oct = 0, acc = false, gate = 0.42 }, -- 4
        { anchor = true,  oct = 0, acc = false, gate = 0.45 }, -- 5
        { anchor = false, oct = 1, acc = true,  gate = 0.55 }, -- 6  (+1 oct accent)
        false,                                                 -- 7
        { anchor = true,  oct = 0, acc = false, gate = 0.42 }, -- 8
        { anchor = true,  oct = 0, acc = true,  gate = 0.55 }, -- 9
        { anchor = true,  oct = 1, acc = false, gate = 0.42 }, -- 10
        false,                                                 -- 11
        { anchor = false, oct = 1, acc = true,  gate = 0.60 }, -- 12
        false,                                                 -- 13
        { anchor = true,  oct = 0, acc = false, gate = 0.42 }, -- 14
        { anchor = false, oct = 1, acc = true,  gate = 0.55 }, -- 15
        { anchor = false, oct = 0, acc = false, gate = 0.42 }, -- 16
    },
    -- POP PLUCK: a syncopated, short pluck rising through the chord
    PLUCK = {
        { anchor = true,  acc = true,  gate = 0.40 }, -- 1
        false,                                        -- 2
        false,                                        -- 3
        { anchor = false, acc = false, gate = 0.35 }, -- 4
        false,                                        -- 5
        false,                                        -- 6
        { anchor = false, acc = true,  gate = 0.40 }, -- 7
        false,                                        -- 8
        false,                                        -- 9
        { anchor = false, acc = false, gate = 0.35 }, -- 10
        { anchor = false, acc = true,  gate = 0.40 }, -- 11
        false,                                        -- 12
        { anchor = true,  acc = false, gate = 0.35 }, -- 13
        false,                                        -- 14
        { anchor = false, acc = true,  gate = 0.40 }, -- 15
        false,                                        -- 16
    },
    -- DNB ROLL: two-step roller, accents on the kick spots, ghost notes between
    ROLL = {
        { anchor = true,  acc = true,  gate = 0.55 }, -- 1  (kick)
        { ghost = true,                gate = 0.30 }, -- 2
        { anchor = false, acc = false, gate = 0.45 }, -- 3
        { ghost = true,                gate = 0.30 }, -- 4
        false,                                        -- 5  (snare: leave room)
        { ghost = true,                gate = 0.30 }, -- 6
        { anchor = false, acc = true,  gate = 0.50 }, -- 7
        { ghost = true,                gate = 0.30 }, -- 8
        false,                                        -- 9
        { ghost = true,                gate = 0.30 }, -- 10
        { anchor = true,  acc = true,  gate = 0.55 }, -- 11 (kick)
        { anchor = false, acc = false, gate = 0.45 }, -- 12
        false,                                        -- 13 (snare)
        { ghost = true,                gate = 0.30 }, -- 14
        { anchor = false, acc = true,  gate = 0.45 }, -- 15
        { ghost = true,                gate = 0.30 }, -- 16
    },
    -- DNB STAB: jungle / reggae skank: short stabs on the off-beats
    STAB = {
        false,                                        -- 1
        false,                                        -- 2
        { anchor = true,  acc = true,  gate = 0.30 }, -- 3
        false,                                        -- 4
        false,                                        -- 5
        false,                                        -- 6
        { anchor = false, acc = true,  gate = 0.30 }, -- 7
        { ghost = true,                gate = 0.22 }, -- 8
        false,                                        -- 9
        false,                                        -- 10
        { anchor = true,  acc = true,  gate = 0.30 }, -- 11
        false,                                        -- 12
        false,                                        -- 13
        false,                                        -- 14
        { anchor = false, acc = true,  gate = 0.30 }, -- 15
        { ghost = true,                gate = 0.22 }, -- 16
    },
    SKIP = {
        { acc = true,  gate = 0.65 }, -- 1  (3)
        false,                        -- 2
        false,                        -- 3
        { acc = false, gate = 0.60 }, -- 4  (3)
        false,                        -- 5
        false,                        -- 6
        { acc = true,  gate = 0.65 }, -- 7  (2)
        false,                        -- 8
        { acc = true,  gate = 0.65 }, -- 9  (3)
        false,                        -- 10
        false,                        -- 11
        { acc = false, gate = 0.60 }, -- 12 (3)
        false,                        -- 13
        false,                        -- 14
        { acc = true,  gate = 0.65 }, -- 15 (2)
        false,                        -- 16
    },
}

local Lead = setmetatable({
    id = "lead",
    group = "LEAD",
    name = "LEAD & ARP",
    shortName = "LEAD",
    desc = "GLIDING SYNTH LEAD & CLOCK-LOCKED ARPEGGIATOR",
    cue  = "B: GLIDE · A/Y/X: ARP",
    defaultGridIndex = 3, -- 1/16
    eventClass = "mono",

    HOME_GROUP = "LEAD",
    DEFAULT_PATCH = "lead_square",
    REGISTER = 4,              -- 0 semitones = C4 (MID)
    VOICES = 8,

    -- Track page REGISTER row: shifts the track's voice register (live & playback)
    REGISTERS = { "LOW", "MID", "HIGH" },
    REGISTER_OFFSETS = { LOW = -1, MID = 0, HIGH = 1 },

    -- Track page ARP RATE row: steps per bar
    RATES = { "1/4", "1/8", "1/16", "1/8T" },
    RATE_STEPS = { ["1/4"] = 4, ["1/8"] = 8, ["1/16"] = 16, ["1/8T"] = 12 },

    -- Track page ARP PATTERN row: the ladder's degrees and how many octaves
    -- of it one pass covers
    PATTERNS = { "CHORD", "CHORD 2 OCT", "7TH", "7TH 2 OCT", "SCALE" },
    PATTERN_DEFS = {
        ["CHORD"]       = { degrees = { 1, 3, 5 },             octaves = 1 },
        ["CHORD 2 OCT"] = { degrees = { 1, 3, 5 },             octaves = 2 },
        ["7TH"]         = { degrees = { 1, 3, 5, 7 },          octaves = 1 },
        ["7TH 2 OCT"]   = { degrees = { 1, 3, 5, 7 },          octaves = 2 },
        ["SCALE"]       = { degrees = { 1, 2, 3, 4, 5, 6, 7 }, octaves = 1 },
    },

    -- Track page ARP STYLE row: curated A / Y / X button sets (B is always NOTE)
    STYLES = { "CLASSIC", "POP", "DNB", "ACID", "GROOVE", "WILD" },
    STYLE_DEFS = {
        CLASSIC = {
            A = { mode = "UP",     face = "ARP UP",   action = "ARP UP" },
            Y = { mode = "DOWN",   face = "ARP DOWN", action = "ARP DOWN" },
            X = { mode = "PEDAL",  face = "PEDAL",    action = "PEDAL" },
        },
        POP = {
            A = { mode = "BROKEN",  face = "BROKEN",  action = "BROKEN" },
            Y = { mode = "PLUCK",   face = "PLUCK",   action = "POP PLUCK",   barLocked = true },
            X = { mode = "SPARKLE", face = "SPARKLE", action = "SPARKLE" },
        },
        DNB = {
            A = { mode = "ROLL",    face = "ROLL",    action = "DNB ROLL",    barLocked = true },
            Y = { mode = "STAB",    face = "STAB",    action = "DNB STAB",    barLocked = true },
            X = { mode = "RUSH",    face = "RUSH",    action = "DNB RUSH" },
        },
        ACID = {
            A = { mode = "DRIVE",  face = "DRIVE",    action = "ACID DRIVE",  barLocked = true },
            Y = { mode = "SLIDE",  face = "SLIDE",    action = "ACID SLIDE",  barLocked = true },
            X = { mode = "BOUNCE", face = "BOUNCE",   action = "ACID BOUNCE", barLocked = true },
        },
        GROOVE = {
            A = { mode = "OCTAVE", face = "OCTAVE",   action = "OCTAVE" },
            Y = { mode = "SKIP",   face = "SKIP",     action = "SKIP",        barLocked = true },
            X = { mode = "WEAVE",  face = "WEAVE",    action = "WEAVE" },
        },
        WILD = {
            A = { mode = "WALK",   face = "WALK",     action = "WALK" },
            Y = { mode = "DOUBLE", face = "DOUBLE",   action = "DOUBLE",      doubleRate = true },
            X = { mode = "CHAOS",  face = "CHAOS",    action = "CHAOS" },
        },
    },
    GROOVE_MASKS = GROOVE_MASKS,
    -- What each style is for, shown under the ARP STYLE row and on the stage
    STYLE_HINTS = {
        CLASSIC = "UP / DOWN / PEDAL",
        POP     = "BROKEN CHORD / PLUCK / SPARKLE",
        DNB     = "ROLLER / OFFBEAT STAB / RUSH",
        ACID    = "303 DRIVE / SLIDE / BOUNCE",
        GROOVE  = "OCTAVE / 3-3-2 SKIP / WEAVE",
        WILD    = "WALK / DOUBLE / CHAOS",
    },

    -- Legacy fallback maps (kept in sync with CLASSIC)
    ARP_MODES = { A = "UP", Y = "DOWN", X = "PEDAL" },
    ACTION_LABELS = { B = "NOTE", A = "ARP UP", Y = "ARP DOWN", X = "PEDAL" },

    GATE = 0.8,                -- default arp note length (fraction of a step)
    SNAP_WINDOW = 0.045,       -- seconds: a press this close to a step is that step
    TOP_SEMIS = 29,            -- C4 + 29 = F6 ceiling (scaled by REGISTER)
    -- Chord-follow lookahead in ticks (the bass uses a whole 1/16): under half
    -- of the fastest arp step, so the step before a chord change keeps the
    -- old chord, live and on playback
    CHORD_LOOKAHEAD = 59,
}, { __index = Bass })

function Lead:newState()
    local state = Bass.newState(self)
    state.patch = "lead_square"
    state.glide = "FAST"
    state.lastArticulation = "NOTE"
    state.register = "MID"         -- Track page REGISTER row
    state.rate = "1/16"            -- Track page ARP RATE row
    state.pattern = "CHORD"        -- Track page ARP PATTERN row
    state.style = "CLASSIC"        -- Track page ARP STYLE row
    -- Arp
    state.arpBtn = nil             -- the arp button in charge (newest held)
    state.arpStep = 0              -- steps played since it started
    state.arpHitIdx = 0            -- active hits played (for groove masks)
    state.arpSkip = nil            -- grid step already played by an early press
    state.arpTimer = 0.0           -- free-running timer (clock paused)
    state.arpDouble = false        -- rate x2 (both shoulders)
    state.arpPos = nil             -- position in the sequence of the last step (stage view)
    state.arpWalkIdx = nil         -- current ladder offset for WALK
    state.arpLastWasSlide = false  -- previous step marked legato slide into next
    state.arpLastSemis = nil       -- previous arp note pitch (for glideFrom)
    state.arpLastDeg = nil
    state.arpLastOct = nil
    return state
end

-- ---------------------------------------------------------------------------
-- Track page rows: PATCH, ARP STYLE, ARP NOTES (pattern), ARP RATE, REGISTER, FOLLOW
-- ---------------------------------------------------------------------------
local function indexOf(list, value)
    for i, v in ipairs(list) do
        if v == value then return i end
    end
    return 1
end

local function step(list, value, delta)
    return list[((indexOf(list, value) - 1 + delta) % #list) + 1]
end

-- Picker items for a list row of plain labels
local function itemsOf(list)
    local items = {}
    for i, v in ipairs(list) do items[i] = { label = v } end
    return items
end
local ON_OFF = { { label = "OFF" }, { label = "ON" } }

function Lead:getRegisterOffset(state)
    return self.REGISTER_OFFSETS[(state and state.register) or "MID"] or 0
end

function Lead:getRegister(state)
    return self.REGISTER + self:getRegisterOffset(state)
end

function Lead:getStyleDef(state)
    return self.STYLE_DEFS[(state and state.style) or "CLASSIC"] or self.STYLE_DEFS.CLASSIC
end

function Lead:getButtonDef(state, btn)
    return self:getStyleDef(state)[btn]
end

function Lead:getFaceLabels(state)
    local sd = self:getStyleDef(state)
    return {
        B = "NOTE",
        A = sd.A.face,
        Y = sd.Y.face,
        X = sd.X.face,
    }
end

-- Rows in the order you reach for them: the sound, then what the buttons
-- play (STYLE), the notes they use (PATTERN) and how fast (RATE), then range
function Lead:getSoundRows(state)
    return {
        Patches.row(self, state),
        { key = "STYLE", label = "ARP STYLE", value = state.style, kind = "setting",
          items = itemsOf(self.STYLES), index = indexOf(self.STYLES, state.style) },
        { key = "PATTERN", label = "ARP NOTES", value = state.pattern, kind = "setting",
          items = itemsOf(self.PATTERNS), index = indexOf(self.PATTERNS, state.pattern) },
        { key = "RATE", label = "ARP RATE", value = state.rate, kind = "setting",
          items = itemsOf(self.RATES), index = indexOf(self.RATES, state.rate) },
        { key = "REGISTER", label = "REGISTER", value = state.register, kind = "setting",
          items = itemsOf(self.REGISTERS), index = indexOf(self.REGISTERS, state.register) },
        { key = "FOLLOW", label = "FOLLOW", value = state.follow and "ON" or "OFF", kind = "setting",
          items = ON_OFF, index = state.follow and 2 or 1 },
    }
end

function Lead:cycleRowSound(state, rowIdx, delta, quiet)
    if rowIdx ~= 1 then return end
    Patches.step(self, state, delta)
    if not quiet then self:previewRowSound(state, rowIdx) end
end

function Lead:previewRowSound(state, rowIdx)
    if rowIdx ~= 1 then return end
    Patches.preview(self, state, Theory:getRootSemis(), 0.8, { register = self:getRegister(state) }, 0.25)
end

function Lead:cycleSetting(state, key, delta)
    if key == "REGISTER" then
        state.register = step(self.REGISTERS, state.register, delta)
    elseif key == "FOLLOW" then
        state.follow = not state.follow
    elseif key == "RATE" then
        state.rate = step(self.RATES, state.rate, delta)
    elseif key == "PATTERN" then
        state.pattern = step(self.PATTERNS, state.pattern, delta)
    elseif key == "STYLE" then
        state.style = step(self.STYLES, state.style, delta)
    end
end

-- Erase page: what the button plays instead of its letter
function Lead:getActionLabel(state, btn)
    if btn == "B" then return "NOTE" end
    local bd = self:getButtonDef(state, btn)
    return (bd and bd.action) or self.ACTION_LABELS[btn] or btn
end

-- ---------------------------------------------------------------------------
-- The arp's notes
-- ---------------------------------------------------------------------------
function Lead:getPattern(state)
    return self.PATTERN_DEFS[state.pattern] or self.PATTERN_DEFS.CHORD
end

-- Rung `r` of the ladder (0 = the pattern's first degree in the home octave;
-- negative rungs go below) -> degree, octave
local function rungNote(degrees, r)
    local n = #degrees
    return degrees[(r % n) + 1], math_floor(r / n)
end

-- The rung a D-pad degree starts from: the nearest ladder note at or below it
function Lead:startRung(state, dpadDegree)
    local degrees = self:getPattern(state).degrees
    local deg, oct = dpadDegree, 0
    if deg == -2 then deg, oct = 5, -1            -- the 5th below
    elseif deg >= 8 then deg, oct = deg - 7, 1 end -- the octave
    local idx = 1
    for i, d in ipairs(degrees) do
        if d <= deg then idx = i end
    end
    return (idx - 1) + oct * #degrees
end

-- One pass of a pure-sequence arp as a list of rungs
function Lead:arpSequence(state, mode, dpadDegree)
    local pat = self:getPattern(state)
    local start = self:startRung(state, dpadDegree)
    local n = #pat.degrees * pat.octaves
    local seq = {}
    if mode == "DOWN" then
        for i = n - 1, 0, -1 do seq[#seq + 1] = start + i end
    elseif mode == "PEDAL" then
        if n <= 1 then
            seq[1] = start
        else
            for i = 1, n - 1 do
                seq[#seq + 1] = start
                seq[#seq + 1] = start + i
            end
        end
    elseif mode == "WEAVE" then
        local lo, hi = 0, n - 1
        while lo <= hi do
            seq[#seq + 1] = start + lo
            if lo ~= hi then seq[#seq + 1] = start + hi end
            lo, hi = lo + 1, hi - 1
        end
    elseif mode == "DOUBLE" then
        for i = 0, n - 1 do
            seq[#seq + 1] = start + i
            seq[#seq + 1] = start + i
        end
    elseif mode == "BROKEN" then
        -- 1-5-3-5 (Alberti) per octave of the ladder
        local d = #pat.degrees
        if d < 3 then
            for i = 0, n - 1 do seq[#seq + 1] = start + i end
        else
            for o = 0, pat.octaves - 1 do
                local b = start + o * d
                seq[#seq + 1] = b
                seq[#seq + 1] = b + 2
                seq[#seq + 1] = b + 1
                seq[#seq + 1] = b + 2
            end
        end
    elseif mode == "SPARKLE" then
        -- a high pedal: the top note an octave up rings between chord tones
        local top = start + #pat.degrees * pat.octaves
        for i = 0, n - 1 do
            seq[#seq + 1] = start + i
            seq[#seq + 1] = top
        end
    elseif mode == "RUSH" then
        -- a run down from an octave above the pass
        for i = n + #pat.degrees - 1, 0, -1 do seq[#seq + 1] = start + i end
    else
        for i = 0, n - 1 do seq[#seq + 1] = start + i end
        if mode == "UPDOWN" then
            for i = n - 2, 1, -1 do seq[#seq + 1] = start + i end   -- the ends aren't repeated
        end
    end
    return seq
end

-- Preview steps for the stage view's arp ladder box:
-- list of { rung = int, rest = bool, accent = bool, slide = bool, oct = int }
function Lead:arpPreviewSteps(state, btn, dpadDegree)
    local bd = self:getButtonDef(state, btn or "A") or self.STYLE_DEFS.CLASSIC.A
    local mode = bd.mode
    local pat = self:getPattern(state)
    local start = self:startRung(state, dpadDegree)
    local n = #pat.degrees * pat.octaves
    local steps = {}

    local mask = self.GROOVE_MASKS[mode]
    if mask then
        local hitIdx = 0
        for i = 1, #mask do
            local cell = mask[i]
            if not cell then
                steps[i] = { rung = start, rest = true }
            else
                local rung
                if cell.anchor then
                    rung = start
                else
                    hitIdx = hitIdx + 1
                    if mode == "SLIDE" or mode == "BOUNCE" then
                        rung = start + ((hitIdx - 1) % math_max(1, n - 1)) + (n > 1 and 1 or 0)
                    else
                        rung = start + ((hitIdx - 1) % n)
                    end
                end
                steps[i] = {
                    rung = rung,
                    rest = false,
                    accent = cell.acc == true,
                    ghost = cell.ghost == true,
                    slide = cell.slide == true,
                    oct = cell.oct or 0,
                }
            end
        end
        return steps
    end

    if mode == "OCTAVE" then
        for i = 0, n - 1 do
            steps[#steps + 1] = { rung = start + i, oct = 0, accent = false }
            steps[#steps + 1] = { rung = start + i, oct = 1, accent = true }
        end
        return steps
    end

    if mode == "WALK" or mode == "CHAOS" then
        for i = 0, n - 1 do
            steps[#steps + 1] = { rung = start + i, accent = (i == 0) }
        end
        return steps
    end

    local seq = self:arpSequence(state, mode, dpadDegree)
    for i, r in ipairs(seq) do
        local acc = (i == 1)
        if mode == "DOUBLE" then acc = (i % 2 == 1)
        elseif mode == "RUSH" then local k = (i - 1) % 8; acc = (k == 0 or k == 3 or k == 6)
        elseif mode == "SPARKLE" then acc = (i % 2 == 0) end
        steps[i] = { rung = r, accent = acc }
    end
    return steps
end

-- The arp's rate right now, in steps per bar
function Lead:getArpSteps(state)
    local bd = state.arpBtn and self:getButtonDef(state, state.arpBtn)
    local mult = (state.arpDouble and 2 or 1) * ((bd and bd.doubleRate) and 2 or 1)
    return (self.RATE_STEPS[state.rate] or 16) * mult
end

-- ---------------------------------------------------------------------------
-- Sound: as the bass, without the accent vibrato, using the track's REGISTER
-- ---------------------------------------------------------------------------
function Lead:startVoice(ev, state, track, semis, glideFrom)
    semis = semis or ev.semis or 0
    if glideFrom == nil then glideFrom = ev.glideFrom end
    return Patches.noteOn(self, state, semis, ev.vel or 0.85, {
        track = track,
        register = self:getRegister(state),
        glideFrom = glideFrom,
        glideRate = self:getGlideRate(state),
    })
end

-- Every note that sounds, live or playback, lands on the note sky's edge
-- (testing: LEAD: NOTE SKY); the last few are kept with their time
function Lead:noteOn(ev, state, track, isPlayback)
    Bass.noteOn(self, ev, state, track, isPlayback)
    local hits = state.skyHits
    if not hits then hits = {}; state.skyHits = hits end
    local semis = ev.semis or 0
    if isPlayback and state.follow and ev.degree then
        local p = state.playing and state.playing[ev]
        if p then semis = p.semis end
    end
    local vel = ev.vel or 0.8
    hits[#hits + 1] = { t = state.skyClock or 0, semis = semis, deg = ev.degree or 1, accent = vel >= 0.9 }
    if #hits > 8 then table.remove(hits, 1) end
end

-- ---------------------------------------------------------------------------
-- Live input
-- ---------------------------------------------------------------------------
-- Grid steps sit at integers; odd steps are pushed late by `sw` (swing)
local function lastStepAt(u, sw)
    local base = math_floor(u)
    if base % 2 == 1 and (u - base) < sw then return base - 1 end
    return base
end

local function stepTime(i, sw)
    return i + ((i % 2 == 1) and sw or 0.0)
end

-- Held right now? (arp notes have a fixed length and don't depend on a button)
local function physicallyHeld(h)
    return h:isHeld() and (h.fixedLen ~= nil or Input.down[h.ev.action])
end

function Lead:forgetFinished(state)
    for i = #state.handles - 1, 1, -1 do
        local h = state.handles[i]
        local v = state.voices[h.ev]
        if not h:isHeld() and not (v and v:isSounding()) then
            state.voices[h.ev] = nil
            table.remove(state.handles, i)
        end
    end
end

-- Start a note; a mono patch ends the one before, or takes over its voice on
-- legato (used by ACID SLIDE for filter-intact 303 pitch glides)
function Lead:startHeld(state, track, hold, ev, opts, chord)
    local patch = self:getPatch(state)
    local mono = not (patch and patch.rings)
    local prev = state.handles[#state.handles]
    local cut = mono and prev and physicallyHeld(prev)
    if ev.legato and cut then
        state.takeover = state.voices[prev.ev]
        state.voices[prev.ev] = nil          -- so releasing prev doesn't stop the voice
    end
    if cut then prev:release() end

    local h = hold(ev, opts)
    h.bentSemis, h.bentOctave = ev.semis, ev.octave
    h.chord = chord
    table.insert(state.handles, h)
    state.takeover = nil

    if cut and prev.rec and h.rec then
        local len = (h.rec.tick - prev.rec.tick) % Looper:getLoopTicks()
        if len > 0 then prev.rec.len = len end
    end
    return h
end

function Lead:updateInput(dt, state, track, play, hold)
    local deg = self.COMPASS_DEGREE_MAP[Input:get8WayDirection()] or 1
    state.activeDegree = deg
    local both = Input.down.L1 and Input.down.R1
    local octave = both and 0 or ((Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0))
    state.arpDouble = both and true or false
    state.liveOctave = octave             -- (the note sky's coming arp steps)
    local chordNow = state.follow and Harmony:chordAt(Looper.tick, self.CHORD_LOOKAHEAD) or nil

    self:forgetFinished(state)

    -- B: a held note
    if Input.pressed.B then
        local semis = self:pitchFor(state, deg, octave, chordNow)
        state.lastArticulation = "NOTE"
        self:startHeld(state, track, hold, { action = "B", degree = deg, octave = octave, semis = semis, vel = 0.85 },
            nil, chordNow)
    end

    -- ... which glides when the D-pad or shoulders move (and in its fading
    -- tail, when a direction is held), as on the bass
    local h = state.handles[#state.handles]
    if h and h.ev.action == "B" then
        local v = state.voices[h.ev]
        if h:isHeld() or (v and v:isSounding()) then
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

    self:updateArp(dt, state, track, hold, deg, octave)
end

-- Resolve the next arp step: { rest, rung, oct, vel, gate, slide, pos }
function Lead:resolveArpStep(state, bd, deg, stepIdx, isFirst)
    local mode = bd.mode
    local pat = self:getPattern(state)
    local start = self:startRung(state, deg)
    local n = #pat.degrees * pat.octaves

    -- Bar-locked 16-step groove masks (ACID DRIVE/SLIDE/BOUNCE, GROOVE SKIP)
    local mask = self.GROOVE_MASKS[mode]
    if mask then
        local slot = (((bd.barLocked and stepIdx) or state.arpStep) % #mask) + 1
        local cell = mask[slot]
        if not cell then
            if isFirst then
                -- Fresh press on a rest step still sounds the anchor note
                return { rung = start, oct = 0, vel = 0.85, gate = 0.55, slide = false, pos = slot - 1 }
            end
            return { rest = true, pos = slot - 1 }
        end
        local rung
        if cell.anchor then
            rung = start
        elseif cell.ghost then
            -- ghost notes repeat the last note, quietly
            rung = state.arpGhostRung or start
        else
            state.arpHitIdx = (state.arpHitIdx or 0) + 1
            if mode == "SLIDE" or mode == "BOUNCE" then
                rung = start + ((state.arpHitIdx - 1) % math_max(1, n - 1)) + (n > 1 and 1 or 0)
            else
                rung = start + ((state.arpHitIdx - 1) % n)
            end
        end
        if not cell.ghost then state.arpGhostRung = rung end
        return {
            rung = rung,
            oct = cell.oct or 0,
            vel = cell.ghost and 0.52 or (cell.acc and 0.98 or 0.72),
            gate = cell.gate or 0.55,
            slide = cell.slide == true,
            pos = slot - 1,
        }
    end

    -- GROOVE OCTAVE: alternating base rung and +1 octave
    if mode == "OCTAVE" then
        local len = n * 2
        local pos = state.arpStep % len
        local rungIdx = math_floor(pos / 2)
        local isHi = (pos % 2 == 1)
        return {
            rung = start + rungIdx,
            oct = isHi and 1 or 0,
            vel = isHi and 0.92 or 0.80,
            gate = 0.65,
            pos = pos,
        }
    end

    -- WILD WALK: melodic random walk (+/-1 or +/-2 rungs inside ladder bounds)
    if mode == "WALK" then
        local idx
        if isFirst or state.arpWalkIdx == nil then
            idx = 0
        elseif n <= 1 then
            idx = 0
        else
            local cur = math_max(0, math_min(n - 1, state.arpWalkIdx))
            local mag = (math_random() < 0.7) and 1 or math_min(2, n - 1)
            local dir = (math_random() < 0.5) and -1 or 1
            idx = cur + dir * mag
            if idx < 0 or idx >= n then
                idx = cur - dir * mag
            end
            idx = math_max(0, math_min(n - 1, idx))
        end
        state.arpWalkIdx = idx
        return {
            rung = start + idx,
            oct = 0,
            vel = (idx == 0) and 0.90 or 0.80,
            gate = 0.75,
            pos = idx,
        }
    end

    -- WILD CHAOS: controlled randomness (anchor on first step, occasional rest/oct/accent)
    if mode == "CHAOS" then
        if isFirst then
            return { rung = start, oct = 0, vel = 0.90, gate = 0.65, pos = 0 }
        end
        if math_random() < 0.15 then
            return { rest = true, pos = state.arpPos }
        end
        local idx = (n > 1) and math_random(0, n - 1) or 0
        local acc = (math_random() < 0.25)
        return {
            rung = start + idx,
            oct = (math_random() < 0.20) and 1 or 0,
            vel = acc and 0.98 or 0.76,
            gate = acc and 0.78 or (0.45 + math_random() * 0.30),
            pos = idx,
        }
    end

    -- Pure sequence modes: UP, DOWN, UPDOWN, PEDAL, WEAVE, DOUBLE
    local seq = self:arpSequence(state, mode, deg)
    local pos = state.arpStep % #seq
    -- Accents follow the beat, not just the start of the pass, so a pattern
    -- whose length doesn't fit the bar still grooves with the drums
    local perBar = self:getArpSteps(state)
    local inBar = (stepIdx or state.arpStep) % perBar
    local perBeat = math_max(1, math_floor(perBar / 4 + 0.5))
    local vel
    if inBar % perBeat == 0 then
        vel = (inBar == 0) and 0.92 or 0.86
    elseif perBeat % 2 == 0 and inBar % (perBeat / 2) == 0 then
        vel = 0.80
    else
        vel = 0.72
    end
    if pos == 0 and isFirst then vel = math_max(vel, 0.90) end
    vel = vel + (math_random() - 0.5) * 0.04       -- a little life
    local gate = self.GATE
    if mode == "PEDAL" then
        gate = 0.75
        if pos % 2 == 1 then vel = 0.86 end
    elseif mode == "WEAVE" then
        gate = 0.75
    elseif mode == "DOUBLE" then
        gate = 0.48
        vel = (pos % 2 == 0) and 0.90 or 0.62
    elseif mode == "BROKEN" then
        gate = 0.55
    elseif mode == "SPARKLE" then
        gate = 0.45
        if pos % 2 == 1 then vel = vel - 0.10 end   -- the high pedal sits back
    elseif mode == "RUSH" then
        gate = 0.50
        local k = inBar % 8
        vel = (k == 0 or k == 3 or k == 6) and 0.92 or 0.62
    end
    return { rung = seq[pos + 1], oct = 0, vel = vel, gate = gate, pos = pos }
end

-- Play the arp's next note. `offset` = ticks the playhead is past the grid
-- step this note stands for (negative: before it), so it still ends on time.
-- `maxLen` = optional cap on live fixedLen (used for mid-step pickup presses).
function Lead:arpFire(state, track, hold, deg, octave, stepsPerLoop, offset, stepIdx, isFirst, maxLen)
    local btn = state.arpBtn
    local bd = self:getButtonDef(state, btn) or self.STYLE_DEFS.CLASSIC.A
    local info = self:resolveArpStep(state, bd, deg, stepIdx, isFirst)
    state.arpStep = state.arpStep + 1
    state.arpPos = info.pos

    if info.rest then
        state.arpLastWasSlide = false
        return
    end

    local degrees = self:getPattern(state).degrees
    local noteDeg, noteOct = rungNote(degrees, info.rung)
    noteOct = noteOct + octave + (info.oct or 0)
    -- every step reads the chord, so a held arp follows the changes
    local chord = state.follow and Harmony:chordAt(Looper.tick, self.CHORD_LOOKAHEAD) or nil
    local semis = self:pitchFor(state, noteDeg, noteOct, chord)
    local maxSemis = self.TOP_SEMIS - self:getRegisterOffset(state) * 12
    while semis > maxSemis do
        semis, noteOct = semis - 12, noteOct - 1
    end

    local stepTicks = Looper:getLoopTicks() / stepsPerLoop
    local gate = math_max(1, math_floor(stepTicks * (info.gate or self.GATE)))
    local liveLen = math_max(1, math_floor(gate - (offset or 0)))
    if maxLen and liveLen > maxLen then liveLen = math_max(1, math_floor(maxLen)) end

    local ev = {
        action = btn,
        degree = noteDeg,
        octave = noteOct,
        semis = semis,
        vel = info.vel or 0.78,
        overrideGridSteps = stepsPerLoop,            -- recorded on the arp's own grid
    }
    if state.arpLastWasSlide and not isFirst and state.arpLastSemis ~= nil then
        ev.legato = true
        ev.glideFrom = state.arpLastSemis
        ev.glideFromDegree = state.arpLastDeg
        ev.glideFromOctave = state.arpLastOct
    end

    state.lastArticulation = bd.action
    state.arpLastWasSlide = (info.slide == true)
    state.arpLastSemis, state.arpLastDeg, state.arpLastOct = semis, noteDeg, noteOct

    self:startHeld(state, track, hold, ev, { fixedLen = liveLen, recLen = gate }, chord)
end

function Lead:updateVisuals(dt, state, controlsBlocked, isActive)
    Bass.updateVisuals(self, dt, state)
    state.skyClock = (state.skyClock or 0) + dt   -- the note sky's clock (seconds)
    if not isActive or controlsBlocked then
        state.arpBtn, state.arpSkip, state.arpPos = nil, nil, nil
        state.arpLastWasSlide = false
    end
end

function Lead:updateArp(dt, state, track, hold, deg, octave)
    -- The newest held arp button is in charge
    local pressed
    for _, btn in ipairs({ "A", "Y", "X" }) do
        if Input.pressed[btn] then pressed = btn end
    end
    if pressed then
        state.arpBtn = pressed
        state.arpStep = 0
        state.arpHitIdx = 0
        state.arpGhostRung = nil
        state.arpSkip = nil
        state.arpTimer = 0.0
        state.arpWalkIdx = nil
        state.arpLastWasSlide = false
    elseif state.arpBtn and not Input.down[state.arpBtn] then
        state.arpBtn = nil
        state.arpLastWasSlide = false
        for _, btn in ipairs({ "A", "Y", "X" }) do
            if Input.down[btn] then state.arpBtn = btn end      -- another one is still held
        end
    end
    if not state.arpBtn then
        state.arpSkip, state.arpPos = nil, nil
        return
    end

    local stepsPerBar = self:getArpSteps(state)
    local total = stepsPerBar * Looper.bars

    if not Looper.playing then
        -- Clock paused: the arp keeps its own time
        local stepDur = Looper:getLoopDuration() / total
        if pressed then
            state.arpTimer = stepDur
            self:arpFire(state, track, hold, deg, octave, total, 0, nil, true)
        else
            state.arpTimer = state.arpTimer - dt
            if state.arpTimer <= 0.0 then
                state.arpTimer = state.arpTimer + stepDur
                self:arpFire(state, track, hold, deg, octave, total, 0, nil, false)
            end
        end
        return
    end

    -- Locked to the clock, with the track's swing (the drum repeat's rule)
    local sw = Looper:getLiveSwing(track.slot, stepsPerBar)
    local subDur = Looper:getLoopDuration() / total
    local u, uPrev = Looper.phase * total, Looper.prevPhase * total
    local stepNow = lastStepAt(u, sw)
    local crossed = (stepNow ~= lastStepAt(uPrev, sw))
    local stepIdx = stepNow % total

    if pressed then
        local sinceStep = (u - stepTime(stepNow, sw)) * subDur
        local toNext = (stepTime(stepNow + 1, sw) - u) * subDur
        local tps = Looper:getTicksPerSecond()
        if crossed or sinceStep <= self.SNAP_WINDOW then
            self:arpFire(state, track, hold, deg, octave, total, sinceStep * tps, stepIdx, true)
        elseif toNext <= self.SNAP_WINDOW then
            local nextIdx = (stepNow + 1) % total
            state.arpSkip = nextIdx
            self:arpFire(state, track, hold, deg, octave, total, -toNext * tps, nextIdx, true)
        else
            -- Mid-step press: sound step 0 immediately (capped to the next beat)
            -- so slow rates like 1/4 feel instant, then lock onto the next beat
            local maxLen = math_max(1, math_floor(toNext * tps))
            self:arpFire(state, track, hold, deg, octave, total, 0, stepIdx, true, maxLen)
        end
    elseif crossed then
        if state.arpSkip == stepIdx then
            state.arpSkip = nil
        else
            local offsetTicks = (u - stepTime(stepNow, sw)) * subDur * Looper:getTicksPerSecond()
            local atSample = Looper:sampleAtOffsetTicks(math_max(0.0, (Looper.frameTicks or 0.0) - offsetTicks))
            Synth:withTimestamp(atSample, function()
                self:arpFire(state, track, hold, deg, octave, total, offsetTicks, stepIdx, false)
            end)
        end
    end
end

-- ---------------------------------------------------------------------------
-- Save / load (Phase C)
-- ---------------------------------------------------------------------------
function Lead:saveState(state)
    return {
        patch = state.patch,
        register = state.register,
        follow = state.follow,
        rate = state.rate,
        pattern = state.pattern,
        style = state.style,
    }
end

function Lead:loadState(state, data)
    if type(data) ~= "table" then return end
    Patches.load(self, state, data.patch)
    for _, reg in ipairs(self.REGISTERS) do
        if data.register == reg then state.register = reg end
    end
    for _, r in ipairs(self.RATES) do
        if data.rate == r then state.rate = r end
    end
    for _, p in ipairs(self.PATTERNS) do
        if data.pattern == p then state.pattern = p end
    end
    for _, s in ipairs(self.STYLES) do
        if data.style == s then state.style = s end
    end
    if type(data.follow) == "boolean" then state.follow = data.follow end
end

return Lead
