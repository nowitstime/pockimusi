-- ============================================================================
-- src/theory.lua — Scales, Keys, and Diatonic / Borrowed Chord Voicings
-- ============================================================================

local math_floor = math.floor

local Theory = {
    NOTE_NAMES = { "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B" },
    SCALES = {
        { name = "MAJ", fullName = "Major",      intervals = { 0, 2, 4, 5, 7, 9, 11, 12 } },
        { name = "MIN", fullName = "Minor",      intervals = { 0, 2, 3, 5, 7, 8, 10, 12 } },
        { name = "DOR", fullName = "Dorian",     intervals = { 0, 2, 3, 5, 7, 9, 10, 12 } },
        { name = "MIX", fullName = "Mixolydian", intervals = { 0, 2, 4, 5, 7, 9, 10, 12 } },
    },
    rootIndex = 1,  -- 1 = C
    scaleIndex = 1, -- 1 = MAJ
}

function Theory:getRootSemis()
    return self.rootIndex - 1
end

local keyLabelCache = {}
function Theory:getKeyLabel()
    local k = self.scaleIndex * 16 + self.rootIndex
    local cached = keyLabelCache[k]
    if cached then return cached end
    local rootName = self.NOTE_NAMES[self.rootIndex]
    local scaleName = self.SCALES[self.scaleIndex].name
    cached = rootName .. " " .. scaleName
    keyLabelCache[k] = cached
    return cached
end

function Theory:cycleRoot(delta)
    self.rootIndex = ((self.rootIndex - 1 + delta) % #self.NOTE_NAMES) + 1
end

function Theory:cycleScale(delta)
    self.scaleIndex = ((self.scaleIndex - 1 + delta) % #self.SCALES) + 1
end

function Theory:getScaleDegreeSemis(degree)
    local intervals = self.SCALES[self.scaleIndex].intervals
    local len = 7
    local zeroIdx = degree - 1
    local octaves = math_floor(zeroIdx / len)
    local idx = (zeroIdx % len) + 1
    return self:getRootSemis() + intervals[idx] + (octaves * 12)
end

-- Chord colours (Track page COLOUR row). TRIAD is the default.
-- AUG and DIM change the chord itself (major 3rd + raised 5th, minor 3rd +
-- flat 5th), so followers play them too; the others change the voicing.
Theory.COLOURS = { "TRIAD", "7TH", "9TH", "SUS4", "ADD9", "SUS2", "6TH", "AUG", "DIM" }

-- On a diminished chord (ii in minor, vi in Dorian, iii in Mixolydian)
local DIM_SUFFIX = { TRIAD = "dim", ["7TH"] = "m7b5", ["9TH"] = "m9b5",
                     ADD9 = "dim(add9)", ["6TH"] = "dim7", DIM = "dim" }

-- Name suffix for a chord with the given third, fifth, seventh and colour
local function colourSuffix(colour, third, fifth, seventh)
    local minor = (third == 3)
    if minor and fifth == 6 and DIM_SUFFIX[colour] then return DIM_SUFFIX[colour] end
    if colour == "7TH" or colour == "9TH" then
        local n = (colour == "7TH") and "7" or "9"
        if minor then return (seventh == 11) and ("mMaj" .. n) or ("m" .. n) end
        return (seventh == 11) and ("maj" .. n) or n
    elseif colour == "SUS4" then
        return "sus4"
    elseif colour == "SUS2" then
        return "sus2"
    elseif colour == "6TH" then
        return minor and "m6" or "6"
    elseif colour == "AUG" then
        return "aug"
    elseif colour == "DIM" then
        return "dim"
    elseif colour == "ADD9" then
        return minor and "m(add9)" or "add9"
    end
    return minor and "m" or ""
end

local function buildFromScaleDegree(scale, deg, romanStr)
    local r = scale[deg]
    local t = scale[((deg + 1) % 7) + 1] + (deg + 2 > 7 and 12 or 0)
    local f = scale[((deg + 3) % 7) + 1] + (deg + 4 > 7 and 12 or 0)
    local s = scale[((deg + 5) % 7) + 1] + (deg + 6 > 7 and 12 or 0)
    local third = t - r
    return r, third, f - r, s - r, 14, romanStr, (third == 3) and "m" or ""
end

-- `colour` is one of Theory.COLOURS (nil = TRIAD). Strings 1-4 are, per colour:
--   TRIAD root 3rd 5th 8ve · 7TH root 3rd 5th 7th · 9TH root 3rd 7th 9th
--   SUS4  root 4th 5th 8ve · ADD9 root 3rd 5th 9th · SUS2 root 2nd 5th 8ve
--   6TH   root 3rd 5th 6th  · AUG  root 3rd #5th 8ve · DIM  root b3rd b5th 8ve
local chordDirCache = {}
function Theory:getChordForDirection(dirKey, l1, r1, colour)
    local dk = dirKey or "NEUTRAL"
    local colKey = colour or "TRIAD"
    local octBits = (l1 and 1 or 0) + (r1 and 2 or 0)
    local keyId = (self.scaleIndex * 16 + self.rootIndex) * 4 + octBits
    local byKey = chordDirCache[keyId]
    if not byKey then byKey = {}; chordDirCache[keyId] = byKey end
    local byDir = byKey[dk]
    if not byDir then byDir = {}; byKey[dk] = byDir end
    local cached = byDir[colKey]
    if cached then return cached end

    local scale = self.SCALES[self.scaleIndex].intervals
    local rootBase = self:getRootSemis()

    local roman = "I"
    local chordRootOffset = 0
    local thirdInterval = 4
    local fifthInterval = 7
    local seventhInterval = 11
    local ninthInterval = 14
    local quality = ""
    local borrowed = false       -- not built from the scale (followers use fixed intervals)

    if dirKey == "NEUTRAL" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 1, "I")
    elseif dirKey == "UP" then
        -- bVI (Ab in C major): with bVII gives the bVI - bVII - I lift
        chordRootOffset = 8
        thirdInterval = 4
        fifthInterval = 7
        seventhInterval = 11
        roman = "bVI"
        borrowed = true
    elseif dirKey == "LEFT" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 4, "IV")
    elseif dirKey == "RIGHT" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 5, "V")
    elseif dirKey == "DOWN" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 6, "vi")
    elseif dirKey == "UP_LEFT" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 2, "ii")
    elseif dirKey == "UP_RIGHT" then
        chordRootOffset, thirdInterval, fifthInterval, seventhInterval, ninthInterval, roman, quality =
            buildFromScaleDegree(scale, 3, "iii")
    elseif dirKey == "DOWN_LEFT" then
        chordRootOffset = 10
        thirdInterval = 4
        fifthInterval = 7
        seventhInterval = 10
        ninthInterval = 14
        roman = "bVII"
        quality = ""
        borrowed = true
    elseif dirKey == "DOWN_RIGHT" then
        chordRootOffset = 5
        thirdInterval = 3
        fifthInterval = 7
        seventhInterval = 10
        ninthInterval = 14
        roman = "IVm"
        quality = "m"
        borrowed = true
    end

    local absRoot = rootBase + chordRootOffset
    local noteName = self.NOTE_NAMES[(absRoot % 12) + 1]
    colour = colour or "TRIAD"
    if colour == "AUG" then
        thirdInterval, fifthInterval = 4, 8
    elseif colour == "DIM" then
        thirdInterval, fifthInterval = 3, 6
    end
    local octShift = 0
    if l1 and not r1 then
        octShift = -12
    elseif r1 and not l1 then
        octShift = 12
    end

    -- Chord tones as intervals above the root, by colour
    local second = (colour == "SUS4") and 5 or (colour == "SUS2") and 2 or thirdInterval  -- string 2
    local third  = (colour == "9TH") and seventhInterval or fifthInterval  -- string 3
    local top                                                     -- string 4
    if colour == "7TH" then top = seventhInterval
    elseif colour == "6TH" then top = 9
    elseif colour == "9TH" or colour == "ADD9" then top = ninthInterval
    else top = 12 end

    local voicings
    local isWide = (l1 and r1) and true or false
    if isWide then
        -- Spread voicing: bass an octave down, upper tones lifted
        local wideTop = (top == 12) and ninthInterval or top
        voicings = {
            absRoot - 12,
            absRoot + fifthInterval,
            absRoot + second + 12,
            absRoot + wideTop + 12,
        }
    else
        voicings = {
            absRoot + octShift,
            absRoot + second + octShift,
            absRoot + third + octShift,
            absRoot + top + octShift,
        }
    end

    local suffix = colourSuffix(colour, thirdInterval, fifthInterval, seventhInterval)
    local res = {
        name = noteName .. suffix .. (isWide and " (WIDE)" or ""),
        roman = roman,
        dirKey = dirKey,
        colour = colour,
        suffix = suffix,
        -- The chord itself, relative to the key (for Harmony and followers):
        -- root = semitones above the key root; the rest above the chord root
        root = chordRootOffset,
        third = thirdInterval,
        fifth = fifthInterval,
        seventh = seventhInterval,
        borrowed = borrowed,
        notes = voicings,
        octShift = octShift,
        isWide = isWide,
    }
    byDir[colKey] = res
    return res
end

-- Semitones to add to something recorded in key `recordedRoot` (0-11) so it
-- sits in the current key: the nearest way round (-6 .. +5)
function Theory:keyShift(recordedRoot)
    if type(recordedRoot) ~= "number" then return 0 end
    return ((self:getRootSemis() - recordedRoot + 6) % 12) - 6
end

-- A chord's display name in the current key, from its key-relative data
-- A chord a flat step above the key (b2, b3, b6, b7: Db Eb Ab Bb in C) is
-- spelled with a flat (bVI in C is Ab, not G#), and so is IV in F (Bb)
Theory.FLAT_NAMES = { "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B" }
local FLAT_STEPS = { [1] = true, [3] = true, [8] = true, [10] = true }

function Theory:chordName(chord)
    local key = self:getRootSemis() % 12
    local rel = (chord.root or 0) % 12
    local abs = (key + rel) % 12
    local flat = FLAT_STEPS[rel] or (key == 5 and rel == 5)
    local suffix = chord.suffix or ""
    if chord.third == 3 and chord.fifth == 6 then   -- songs saved before "dim" was named say "m"
        suffix = colourSuffix(chord.colour or "TRIAD", 3, 6, chord.seventh)
    end
    return (flat and self.FLAT_NAMES or self.NOTE_NAMES)[abs + 1] .. suffix
end

-- Roman numerals for the current scale, by semitones above the key root.
-- Minor keys count from the minor scale (A minor: i, III = C, VI = F,
-- VII = G); Major and Mixolydian from the major one. Case follows the
-- chord's own third, so "V" is major and "v" minor.
local function degrees(list)
    local out = {}
    for i, up in ipairs(list) do
        out[i - 1] = { major = up, minor = up:gsub("[IV]+", string.lower) }
    end
    return out
end
local MAJOR_DEGREES = degrees({ "I", "bII", "II", "bIII", "III", "IV", "bV", "V", "bVI", "VI", "bVII", "VII" })
local DEGREES = {
    MAJ = MAJOR_DEGREES,
    MIX = MAJOR_DEGREES,
    MIN = degrees({ "I", "bII", "II", "III", "#III", "IV", "bV", "V", "VI", "#VI", "VII", "#VII" }),
    DOR = degrees({ "I", "bII", "II", "III", "#III", "IV", "bV", "V", "bVI", "VI", "VII", "#VII" }),
}
-- Short tags after a numeral ("V7", "IVsus4"), and those on a diminished chord
local COLOUR_TAG = { TRIAD = "", ["7TH"] = "7", ["9TH"] = "9", SUS4 = "sus4", ADD9 = "add9",
                     SUS2 = "sus2", ["6TH"] = "6", AUG = "+", DIM = "dim" }
local DIM_TAG = { TRIAD = "dim", ["7TH"] = "7b5", ["9TH"] = "9b5", ADD9 = "dimadd9", ["6TH"] = "dim7" }

-- "V7", "vi", "IV+", "iidim": a chord (key-relative data as above) as a
-- numeral in the current scale. `chord.roman` is not this: it names the
-- chord's place on the D-pad and stays the same in every scale.
function Theory:numeral(chord)
    local colour = chord.colour or "TRIAD"
    local minor = (chord.third == 3)
    local d = DEGREES[self.SCALES[self.scaleIndex].name][(chord.root or 0) % 12]
    local tag = (minor and chord.fifth == 6 and DIM_TAG[colour]) or COLOUR_TAG[colour] or ""
    return (minor and d.minor or d.major) .. tag
end

-- The numeral of a D-pad direction's plain chord
function Theory:dirNumeral(dirKey)
    return self:numeral(self:getChordForDirection(dirKey, false, false))
end

-- Chord-follow (SPEC §5): the pitch of a D-pad degree played over `chord`
-- (key-relative data as above), in semitones like getScaleDegreeSemis.
--   1 = chord root, 3 = third, 5 = fifth, 7 = seventh, 8 = octave,
--   -2 = the fifth below. 2, 4, 6 walk the key's scale from the chord root
--   on chords built from the scale; on borrowed chords they are +2, +5 and
--   +8 (minor chord) / +9 (major).
-- Chord roots more than a tritone above the key root are played below it,
-- so a root-note bass line moves by the shortest way (V = G below C).
function Theory:getChordDegreeSemis(chord, degree)
    local rootOffset = chord.root or 0
    if rootOffset > 6 then rootOffset = rootOffset - 12 end
    local base = self:getRootSemis() + rootOffset
    local third, fifth, seventh = chord.third or 4, chord.fifth or 7, chord.seventh or 10

    if degree == 1 then return base end
    if degree == 3 then return base + third end
    if degree == 5 then return base + fifth end
    if degree == 7 then return base + seventh end
    if degree == 8 then return base + 12 end
    if degree == -2 then return base + fifth - 12 end

    -- 2, 4, 6 (and anything else): through the scale if the chord lives in it
    local scale = self.SCALES[self.scaleIndex].intervals
    local scaleDeg
    if not chord.borrowed then
        for i = 1, 7 do
            if scale[i] == (chord.root or 0) % 12 then scaleDeg = i break end
        end
    end
    if scaleDeg then
        local at = self:getScaleDegreeSemis(scaleDeg + degree - 1) - self:getScaleDegreeSemis(scaleDeg)
        return base + at
    end
    local fixed = { [2] = 2, [4] = 5, [6] = (third == 3) and 8 or 9 }
    return base + (fixed[degree] or 0)
end

-- Pad voicings (SPEC §7.4): the notes one Pad button plays over `chord`
-- (key-relative data as above), lowest first, around middle C.
--   FULL  root, 3rd, 5th, octave; the chord's colour changes the upper notes
--         (7TH: 7th on top · 9TH: 7th and 9th · SUS4 / SUS2: 4th / 2nd for the 3rd ·
--         ADD9: 9th on top · 6TH: 6th on top; AUG / DIM come in the chord's own 3rd and 5th)
--   OPEN  root, 5th, octave
--   HIGH  5th, octave, 3rd above it
-- Key roots and chord roots more than a tritone up are played below, so
-- chords stay close together; the whole voicing drops or rises an octave if
-- it would leave the range the patches can play.
Theory.PAD_RANGE = { low = -24, high = 31 }

function Theory:getPadVoicing(chord, shape, octave)
    local keyRoot = self:getRootSemis()
    if keyRoot > 5 then keyRoot = keyRoot - 12 end
    local rootOffset = chord.root or 0
    if rootOffset > 6 then rootOffset = rootOffset - 12 end
    local base = keyRoot + rootOffset + (octave or 0) * 12

    local third, fifth, seventh = chord.third or 4, chord.fifth or 7, chord.seventh or 10
    local colour = chord.colour or "TRIAD"
    local second = (colour == "SUS4") and 5 or (colour == "SUS2") and 2 or third

    local notes
    if shape == "OPEN" then
        notes = { 0, fifth, 12 }
    elseif shape == "HIGH" then
        notes = { fifth, 12, 12 + second }
    else
        local mid, top = fifth, 12
        if colour == "7TH" then top = seventh
        elseif colour == "9TH" then mid, top = seventh, 14
        elseif colour == "ADD9" then top = 14
        elseif colour == "6TH" then top = 9 end
        notes = { 0, second, mid, top }
    end

    while base + notes[#notes] > self.PAD_RANGE.high do base = base - 12 end
    while base + notes[1] < self.PAD_RANGE.low do base = base + 12 end
    for i = 1, #notes do notes[i] = base + notes[i] end
    return notes
end

-- The same chord? (two chord tables, compared by what they sound like)
function Theory:sameChord(a, b)
    if a == b then return true end
    if not a or not b then return false end
    return a.root == b.root and a.third == b.third and a.fifth == b.fifth
       and a.seventh == b.seventh and (a.colour or "TRIAD") == (b.colour or "TRIAD")
end

return Theory
