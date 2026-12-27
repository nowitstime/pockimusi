-- ============================================================================
-- src/instruments/lane.lua — TRACK C: the chord lane (Phase K, PHASE_K.md)
--
-- The song's chords on a silent built-in track outside the four slots
-- (Looper.tracks[Looper.LANE]). Its chords sit on the lane's own timeline,
-- 2 / 4 / 8 / 16 bars (BARS row), which can be longer than the loop.
--
-- One box = one GRID unit (GRID row: 1/2, 1, 2, 3 or 4 bars; default 1). The
-- same chord twice in a row joins into one on the timeline, so longer
-- chords are just the same chord again (or a box stepped over).
--
-- The playhead is the cursor; B writes where it is heading.
--   Clock running (live)
--     D-pad + B        change at the next box line (a press up to a 1/16
--                      late counts for the line just gone). Recording: it is
--                      written. Not recording: the followers play it for one
--                      box, nothing is written.
--     A held + D-pad   colour the chord playing
--     Y                clear the box playing (hold: keep clearing)
--   Clock stopped (writing it out)
--     D-pad + B        write the box under the playhead, step on
--     L1 / R1 tap      step back / on a box (the chord carries on)
--     A held + D-pad   colour the chord behind the playhead
--     Y                clear the box under the playhead (it doesn't move)
--   X = LIST (TESTING > CHORDS: X, the default): STAMP FIRST (2026-12-23)
--   The page opens on STAMP, the progression list; X goes to CUSTOM, the
--   compass above, where you play your own chords onto the lane and save
--   them as C1 to C8.
--   STAMP
--       D-pad          point at one (by mood, or C1-C8): the other tracks play
--                      it, the lane shows it as ghosts
--       B              stamp it from the box under the playhead (bar 1 while
--                      the song plays) to the end of the lane. From bar 1 the
--                      lane grows when one pass needs more bars. An empty
--                      custom slot goes to CUSTOM instead.
--       L1 / R1        shorter / longer chords: 1/2, 1, 2 or 4 bars each.
--                      AUTO (the start) is the one where a pass fills the
--                      bars it goes into once. FEEL (track settings) makes
--                      the chords long-short or short-long.
--       A              more: STANDARDS 1, STANDARDS 2, CUSTOMS C1-C8
--       Y              clear the box under the playhead (hold: keep clearing)
--       X              CUSTOM
--   CUSTOM: as "Clock running" / "Clock stopped" above; X saves the lane's
--   chords (SAVE: point at a slot, B saves, B again replaces a used one,
--   X skips, Y goes back to CUSTOM)
--   Both, X = WHEEL (as before)
--     X held           the progression wheel: point at one to hear it on the
--                      other tracks; L1 / R1 flip the page; let go = picked
--     X tap            stamp the picked progression from the box under the
--                      playhead, one chord a box (stopped: step past it).
--
-- Edits (stamp, colour, clear, stopped writes) are one undo per press.
-- Recording live is one undo per pass of the lane.
-- ============================================================================

local Theory  = require("src.theory")
local Input   = require("src.input")
local Synth   = require("src.synth")
local Looper  = require("src.looper")
local Patches = require("src.instruments.patches")
local ChordKit = require("src.chordkit")
local CustomProgs = require("src.customprogs")

local math_floor = math.floor
local math_max   = math.max
local math_min   = math.min

local Lane = {
    id = "lane",
    name = "CHORDS",
    shortName = "CHORD",
    viewKind = "lane",
    isLane = true,
    NO_FX = true,                 -- no effect rows: the lane is silent

    HOME_GROUP = "PLUCK",
    DEFAULT_PATCH = "harp",       -- the preview sound
    REGISTER = 4,
    VOICES = 8,
    GATE = 0.45,                  -- a sustaining preview sound is held this long
    STRUM_GAP = 0.02,

    BARS = { 2, 4, 8, 16 },
    GRIDS = { 0.5, 1, 2, 3, 4 },            -- one box, in bars (GRID row)
    GRID_LABELS = { "1/2 BAR", "1 BAR", "2 BARS", "3 BARS", "4 BARS" },
    PREVIEWS = { "STRUM", "STAB", "OFF" },
    LATE = 120,                   -- a press this soon after a line counts for that line
    TAP = 0.25,                   -- X held longer than this opens the wheel

    -- The progression wheel: two pages around the D-pad
    WHEEL = {
        { UP = "POP", UP_RIGHT = "50S", RIGHT = "SAD POP", DOWN_RIGHT = "ROCK",
          DOWN = "JAZZ ii-V-I", DOWN_LEFT = "ROYAL ROAD", LEFT = "MIXO", UP_LEFT = "CANON" },
        { UP = "DESCEND", UP_RIGHT = "HEROIC", RIGHT = "BITTERSWEET", DOWN_RIGHT = "BLUES 8" },
    },
    WHEEL_SHORT = { ["JAZZ ii-V-I"] = "JAZZ", ["ROYAL ROAD"] = "ROYAL", ["BITTERSWEET"] = "BITTER",
                    ["SAD POP"] = "SAD POP", ["BLUES 8"] = "BLUES" },

    -- The STAMP page (X = LIST): the pages A steps through (the standards,
    -- then the custom slots), chord lengths (L1 / R1) and feels
    CUSTOM_PAGE = { UP = "C1", UP_RIGHT = "C2", RIGHT = "C3", DOWN_RIGHT = "C4",
                    DOWN = "C5", DOWN_LEFT = "C6", LEFT = "C7", UP_LEFT = "C8" },
    PAGE_NAMES = { "STANDARDS 1 OF 2", "STANDARDS 2 OF 2", "CUSTOMS C1-C8" },
    LENGTHS = { 0.5, 1, 2, 4 },                     -- bars a chord
    LENGTH_LABELS = { "1/2 BAR", "1 BAR", "2 BARS", "4 BARS" },
    FEELS = { "EVEN", "LONG-SHORT", "SHORT-LONG" },
    FEEL_PATTERN = { EVEN = { 1 }, ["LONG-SHORT"] = { 1.5, 0.5 }, ["SHORT-LONG"] = { 0.5, 1.5 } },
    MOODS = { POP = "BRIGHT", ["50S"] = "SWEET", ["SAD POP"] = "WISTFUL", ROCK = "DRIVING",
              ["JAZZ ii-V-I"] = "SMOOTH", ["ROYAL ROAD"] = "LONGING", MIXO = "ANTHEM", CANON = "GRAND",
              DESCEND = "FALLING", HEROIC = "EPIC", BITTERSWEET = "TENDER", ["BLUES 8"] = "BLUESY" },

    -- How often one chord goes to the next (fit glow): a rough table, by ear
    MOVES = {
        I    = { IV = .9, V = .9, vi = .8, ii = .6, iii = .4, bVII = .5, bVI = .4, iv = .4, I = .3 },
        ii   = { V = .95, IV = .4, vi = .3, I = .3, bVII = .3, iii = .2, iv = .3, bVI = .2, ii = .2 },
        iii  = { vi = .9, IV = .8, ii = .5, I = .3, V = .3 },
        IV   = { V = .9, I = .8, ii = .5, vi = .5, iv = .6, bVII = .5, iii = .3, bVI = .3, IV = .2 },
        V    = { I = .95, vi = .8, IV = .5, iii = .3, ii = .2, bVI = .4, V = .2 },
        vi   = { IV = .9, ii = .7, V = .6, iii = .4, I = .5, bVII = .4, bVI = .4 },
        bVI  = { bVII = .9, V = .6, I = .6, IV = .4, iv = .5 },
        bVII = { I = .9, IV = .7, bVI = .4, V = .3 },
        iv   = { I = .9, V = .6, bVII = .5, bVI = .4 },
    },

    -- TESTING switches (src/ui/chrome/modeplate.lua sets these)
    X_MODE = "LIST",              -- CHORDS: X   "LIST" | "WHEEL"
    DPAD_NAMES = true,            -- CHORDS: D-PAD   chord names (else numerals)

    ERASE = { B = { actions = { "B" }, label = "CHORDS" } },

    VIEW = {
        dpad = {},
        face = { B = "STAMP", A = "MORE", Y = "CLEAR", X = "CUSTOM" },
    },
}

local WHEEL_LABELS = { NEUTRAL = "PLAIN", UP = "7", UP_RIGHT = "9", RIGHT = "ADD9", UP_LEFT = "6",
                       LEFT = "SUS4", DOWN_LEFT = "SUS2", DOWN = "DIM", DOWN_RIGHT = "AUG" }
local DIRS = { "NEUTRAL", "UP", "UP_RIGHT", "RIGHT", "DOWN_RIGHT", "DOWN", "DOWN_LEFT", "LEFT", "UP_LEFT" }

function Lane:newState()
    return {
        bars = 4,
        grid = 1,                  -- one box, in bars (GRID row)
        colour = "TRIAD",          -- colour new chords get
        spiceLevel = "OFF",
        spice = {},                -- [event] = coloured chord, this lane pass (Harmony)
        patch = self.DEFAULT_PATCH,
        previewStyle = "STRUM",    -- PREVIEW row
        picked = "POP",            -- the progression a tap of X puts down
        page = "STAMP",            -- X = LIST: "STAMP" | "CUSTOM" | "SAVE"
        length = "AUTO",           -- bars a stamped chord: "AUTO" or one of LENGTHS
        feel = "EVEN",             -- FEELS
        wheelOpen = false,
        wheelPage = 1,
        hover = nil,               -- the progression the wheel points at
        xHeld = 0.0,
        override = nil,            -- { chord, start, len } a live change (song ticks; Harmony)
        preview = nil,             -- { chords, start, len } the wheel's progression (Harmony)
        queued = nil,              -- { chord, at, len, rec } for the view
        currentChord = nil,
        flash = { B = 0, A = 0, Y = 0, X = 0 },
        recTake = nil,             -- { pass } the lane pass being recorded
    }
end

-- ---------------------------------------------------------------------------
-- Chords and progressions
-- ---------------------------------------------------------------------------
function Lane:chordFor(state, dirKey, colour)
    return Theory:getChordForDirection(dirKey, false, false, colour or state.colour)
end

-- A progression by name: { name, dirs, colours (customs only) }. A custom
-- slot (C1-C8) is nil while empty; an unknown name is the first standard.
function Lane:progression(name)
    if CustomProgs.isSlot(name) then
        local list = CustomProgs:get(name)
        if not list then return nil end
        local dirs, colours = {}, {}
        for i, c in ipairs(list) do dirs[i], colours[i] = c.dir, c.colour end
        return { name = name, dirs = dirs, colours = colours, custom = true }
    end
    for _, p in ipairs(ChordKit.PROGRESSIONS) do
        if p.name == name then return p end
    end
    return ChordKit.PROGRESSIONS[1]
end

-- Chord `i` of progression `p` (its own colour for a custom one)
function Lane:progressionChord(state, p, i)
    return ChordKit:chordData(self:chordFor(state, p.dirs[i], p.colours and p.colours[i] or nil))
end

function Lane:progressionChords(state, name)
    local p = self:progression(name)
    local out = {}
    if not p then return out end
    for i = 1, #p.dirs do out[i] = self:progressionChord(state, p, i) end
    return out
end

function Lane:numeral(chord)
    return Theory:numeral(chord)
end

-- One box (GRID row): its length in ticks, and its label
function Lane:unit(state)
    local g = state.grid or 1
    local label = "1 BAR"
    for i, v in ipairs(self.GRIDS) do
        if v == g then label = self.GRID_LABELS[i] end
    end
    return math_floor(g * Looper.BAR_TICKS + 0.5), label
end

-- The box holding lane position `pos`: its start and length (the last box
-- stops at the lane's end)
function Lane:boxAt(state, pos)
    local unit = self:unit(state)
    local laneT = Looper:getLaneTicks()
    local start = math_floor(pos / unit) * unit
    return start, math_min(unit, laneT - start), math_floor(pos / unit)
end

-- How many boxes the lane has
function Lane:boxCount(state)
    return math.ceil(Looper:getLaneTicks() / self:unit(state))
end

-- Where a box starts, as "BAR 5" or "BAR 5.3" (bar.beat)
function Lane:posLabel(pos)
    local bar = math_floor(pos / Looper.BAR_TICKS) + 1
    local beat = math_floor((pos % Looper.BAR_TICKS) / Looper.PPQN) + 1
    return beat == 1 and ("BAR " .. bar) or ("BAR " .. bar .. "." .. beat)
end

-- ---------------------------------------------------------------------------
-- The lane's chords
-- ---------------------------------------------------------------------------
local function cmpTick(a, b) return a.tick < b.tick end

local function chordEvents(track)
    local events = track.events
    local rev = track.rev
    local c = track._chordCache
    if c and c.events == events and c.rev == rev then
        return c.list
    end
    local list = {}
    for i = 1, #events do
        local ev = events[i]
        if ev.chord and not ev.open then list[#list + 1] = ev end
    end
    table.sort(list, cmpTick)
    track._chordCache = { events = events, rev = rev, list = list }
    return list
end
Lane.chordEvents = chordEvents

-- The chord event sounding at lane position `pos` (the latest at or before
-- it; before the first, the last carries over), and its index in track.events
function Lane:activeAt(track, pos)
    local best, bestD
    local laneT = Looper:getLaneTicks()
    for _, ev in ipairs(track.events) do
        if ev.chord and not ev.open then
            local d = (pos - ev.tick) % laneT
            if not bestD or d < bestD then best, bestD = ev, d end
        end
    end
    if not best then return nil end
    for i, ev in ipairs(track.events) do
        if ev == best then return best, i end
    end
end

-- Are two chords the same chord (name and colour)?
local function sameChord(a, b)
    return a and b and Theory:chordName(a) == Theory:chordName(b) and (a.colour or "TRIAD") == (b.colour or "TRIAD")
end

-- The same chord twice in a row joins into one: the later one goes. (The
-- lane's first chord is never joined to its last across the end.)
function Lane:joinRepeats(list)
    local chords = {}
    for _, ev in ipairs(list) do
        if ev.chord then chords[#chords + 1] = ev end
    end
    table.sort(chords, function(a, b) return a.tick < b.tick end)
    local drop, prev = {}, nil
    for _, ev in ipairs(chords) do
        if prev and sameChord(prev.chord, ev.chord) then drop[ev] = true else prev = ev end
    end
    if not next(drop) then return list end
    local out = {}
    for _, ev in ipairs(list) do
        if not drop[ev] then out[#out + 1] = ev end
    end
    return out
end

-- Replace the lane's events (repeats joined)
function Lane:setEvents(track, list)
    track.events = self:joinRepeats(list)
    Looper:touch(track)
    return track.events
end

-- Write `chord` over lane positions [pos, pos + len) (never past the lane's
-- end). What was there goes; if a chord was sounding at the end of the span
-- and more chords follow, it comes back there, so writing one box leaves the
-- rest of the lane as it was. Replaces track.events with a new list.
function Lane:write(track, chord, pos, len, via, takeId)
    local laneT = Looper:getLaneTicks()
    pos = math_floor(pos + 0.5) % laneT
    len = math_max(1, math_min(len, laneT - pos))
    local endPos = pos + len
    local active, after, atEnd
    for _, ev in ipairs(track.events) do
        if ev.chord and not ev.open then
            if ev.tick < endPos and (not active or ev.tick > active.tick) then active = ev end
            if ev.tick > endPos then after = true end
            if ev.tick == endPos then atEnd = true end
        end
    end
    local out = {}
    for _, ev in ipairs(track.events) do
        if not (ev.tick >= pos and ev.tick < endPos) then out[#out + 1] = ev end
    end
    if endPos < laneT and active and after and not atEnd then
        out[#out + 1] = { tick = endPos, len = 0, action = "B", via = active.via, chord = active.chord,
                          vel = active.vel or 0.75, takeId = active.takeId }
    end
    local newEv = { tick = pos, len = 0, action = "B", via = via or "B", chord = chord, vel = 0.75,
                    takeId = takeId or Looper.currentTakeId }
    out[#out + 1] = newEv
    local Stats = package.loaded["src.stats"]
    if Stats and Stats.note then Stats:note(track, newEv, self) end
    return self:setEvents(track, out)
end

-- One undo entry for an edit (the whole list as it was)
function Lane:pushEdit(track, label)
    local entry = { kind = "events", trackSlot = track.slot, events = track.events, label = label }
    Looper:pushUndo(entry)
    return entry
end

-- Recording live: one undo entry per pass of the lane
function Lane:recordUndo(state, track)
    local lanePass = math_floor(Looper:songTick() / Looper:getLaneTicks())
    if not state.recTake or state.recTake.pass ~= lanePass then
        Looper:beginRecordingTake()
        state.recTake = { pass = lanePass, id = Looper.currentTakeId }
        self:pushEdit(track, "LANE PASS")
    end
    return state.recTake.id
end

-- BARS row: a longer lane repeats what is there; a shorter one drops the end
function Lane:setBars(state, track, bars)
    if bars == state.bars then return end
    local oldT = Looper:getLaneTicks()
    if track then self:pushEdit(track, "BARS").laneBars = state.bars end
    state.bars = bars
    local newT = Looper:getLaneTicks()
    if track then
        local out = {}
        for _, ev in ipairs(track.events) do
            if ev.tick < newT then out[#out + 1] = ev end
        end
        if newT > oldT and #out > 0 then
            local base = {}
            for i, ev in ipairs(out) do base[i] = ev end
            local offset = oldT
            while offset < newT do
                for _, ev in ipairs(base) do
                    if ev.tick + offset < newT then
                        local copy = Looper.copyEvent(ev)
                        copy.tick = ev.tick + offset
                        out[#out + 1] = copy
                    end
                end
                offset = offset + oldT
            end
        end
        self:setEvents(track, out)
    end
    Looper:showToast(string.format("TRACK C: %d BARS%s", bars, newT > oldT and " (REPEATED)" or ""), "state")
end

-- ---------------------------------------------------------------------------
-- Preview sound (PREVIEW row): a soft strum or stab of a chord
-- ---------------------------------------------------------------------------
function Lane:getPatch(state)
    return Patches.get(self, state)
end

function Lane:previewChord(state, track, chord, vel)
    if state.previewStyle == "OFF" or not chord then return end
    local notes = Theory:getPadVoicing(chord, "FULL", 0)
    local stab = state.previewStyle == "STAB"
    vel = vel or 0.6
    for i, semis in ipairs(notes) do
        Synth:schedule(stab and 0 or (i - 1) * self.STRUM_GAP, function()
            local v = Patches.noteOn(self, state, semis, vel * (1.0 - 0.06 * (i - 1)), { track = track })
            if v then Synth:schedule(stab and 0.22 or self.GATE, function() v:noteOff() end) end
        end)
    end
end

-- ---------------------------------------------------------------------------
-- Live (clock running)
-- ---------------------------------------------------------------------------
-- The box a press lands on: the next one, or the one just begun if it is
-- less than LATE ticks old. Returns its song tick and length.
function Lane:landing(state)
    local song = Looper:songTick()
    local pos = Looper:lanePos(song)
    local start, len = self:boxAt(state, pos)
    if pos - start < self.LATE then return song - (pos - start), len end
    local nextPos = (start + len) % Looper:getLaneTicks()
    local _, nextLen = self:boxAt(state, nextPos)
    return song + (start + len - pos), nextLen
end

function Lane:liveChange(state, track)
    local _, label = self:unit(state)
    local chord = ChordKit:chordData(state.currentChord or self:chordFor(state, "NEUTRAL"))
    local at, len = self:landing(state)
    local rec = Input:isRecording()
    if rec then
        local take = self:recordUndo(state, track)
        self:write(track, chord, Looper:lanePos(at), len, "B", take)
    else
        state.override = { chord = chord, start = at, len = len }
    end
    state.queued = { chord = chord, at = at, len = len, rec = rec }
    state.flash.B = 1.0
    local soon = at > Looper:songTick()
    Looper:showToast(string.format("%s%s - %s%s", soon and "NEXT: " or "", Theory:chordName(chord), label,
        rec and "" or " (LIVE)"), "blip")
end

-- ---------------------------------------------------------------------------
-- Writing it out (clock stopped)
-- ---------------------------------------------------------------------------
local function barOf(pos) return math_floor(pos / Looper.BAR_TICKS) + 1 end

function Lane:stepWrite(state, track)
    local chord = ChordKit:chordData(state.currentChord or self:chordFor(state, "NEUTRAL"))
    local pos, len = self:boxAt(state, Looper:lanePos())
    self:pushEdit(track, "WRITE")
    self:write(track, chord, pos, len, "B")
    Looper:seekLane(pos + len)
    state.flash.B = 1.0
    self:previewChord(state, track, chord)
    Looper:showToast(string.format("%s: %s (%s)", self:posLabel(pos), Theory:chordName(chord), self:numeral(chord)), "blip")
end

-- L1 / R1 tap: back / on a box
function Lane:step(state, dir)
    local pos = Looper:lanePos()
    local start, len = self:boxAt(state, pos)
    local target
    if dir < 0 then
        if pos - start > 1 then
            target = start
        elseif start == 0 then
            target = (self:boxCount(state) - 1) * self:unit(state)      -- wrap to the last box
        else
            target = self:boxAt(state, start - 1)
        end
    else
        target = start + len
    end
    Looper:seekLane(target)
    local _, _, i = self:boxAt(state, Looper:lanePos())
    Looper:showToast(string.format("BOX %d OF %d - %s", i + 1, self:boxCount(state), self:posLabel(Looper:lanePos())), "blip")
end

-- Y: clear box `b` (from 0): the chords that start in it go. A chord
-- carried over from before it keeps playing there. `fresh` = the press
-- itself (not a box reached while Y is held). One undo per press: the entry
-- goes on with the first box that has something to clear, even when that is
-- a later box reached while Y is held.
function Lane:clearBox(state, track, b, fresh)
    if fresh then state.clearUndone = false end
    local unit = self:unit(state)
    local from, to = b * unit, math_min((b + 1) * unit, Looper:getLaneTicks())
    local out, gone = {}, {}
    for _, ev in ipairs(track.events) do
        if ev.chord and ev.tick >= from and ev.tick < to then gone[#gone + 1] = ev else out[#out + 1] = ev end
    end
    state.flash.Y = 1.0
    if #gone == 0 then
        if fresh then
            local carried = self:activeAt(track, from)
            Looper:showToast(string.format("%s: NOTHING TO CLEAR%s", self:posLabel(from),
                carried and (" (" .. Theory:chordName(carried.chord) .. " CARRIES ON)") or ""), "warn")
        end
        return
    end
    if not state.clearUndone then
        self:pushEdit(track, "CLEAR")
        state.clearUndone = true
    end
    self:setEvents(track, out)
    local names = {}
    for i, ev in ipairs(gone) do names[i] = Theory:chordName(ev.chord) end
    Looper:showToast(string.format("%s CLEARED (%s)", self:posLabel(from), table.concat(names, " ")), "warn")
end

-- ---------------------------------------------------------------------------
-- Colour and delete
-- ---------------------------------------------------------------------------
-- The chord being worked on: the one playing (running), the one behind the
-- playhead (stopped)
function Lane:targetChord(track)
    if Looper.playing then
        return self:activeAt(track, Looper:lanePos(Looper:songTick() + self.LATE))
    end
    return self:activeAt(track, (Looper:lanePos() - 1) % Looper:getLaneTicks())
end

function Lane:applyColour(state, track, colour, fresh)
    local ev, i = self:targetChord(track)
    if not ev then
        state.colour = colour
        Looper:showToast("NO CHORD HERE - NEW CHORDS: " .. colour, "warn")
        return
    end
    local chord = ChordKit:recolour(ev.chord, colour)
    if not chord then return end
    if fresh then self:pushEdit(track, "COLOUR") end
    local out = {}
    for k, e in ipairs(track.events) do out[k] = e end
    local copy = {}
    for k, v in pairs(ev) do copy[k] = v end
    copy.chord = chord
    out[i] = copy
    self:setEvents(track, out)
    state.flash.A = 1.0
    if not Looper.playing then self:previewChord(state, track, chord) end
    Looper:showToast(string.format("%s -> %s (%s)", Theory:chordName(ev.chord), Theory:chordName(chord), self:numeral(chord)), "blip")
end

-- ---------------------------------------------------------------------------
-- Stamp: hold X for the wheel, tap X to put the picked progression down
-- ---------------------------------------------------------------------------
-- The D-pad's pages: the standards (WHEEL), then (X = LIST) the custom slots
function Lane:onCustomPage(state)
    return self.X_MODE == "LIST" and (state.page == "SAVE" or state.wheelPage > #self.WHEEL)
end

function Lane:wheelPick(state, dir)
    if self:onCustomPage(state) then return self.CUSTOM_PAGE[dir] end
    local page = self.WHEEL[state.wheelPage] or self.WHEEL[1]
    return page[dir]
end

-- Point at a progression: the other tracks play it from the bar line (in
-- its chord lengths with X = LIST). `force` = again, for a new length.
-- An empty custom slot, or a slot on the SAVE page, plays nothing.
function Lane:setHover(state, track, name, force)
    if name == state.hover and not force then return end
    state.hover = name
    state.confirm = nil
    if not name or state.page == "SAVE" or not self:progression(name) then
        state.preview = nil
        return
    end
    local chords = self:progressionChords(state, name)
    local bar = Looper.BAR_TICKS
    state.preview = { chords = chords, start = math_floor(Looper:songTick() / bar) * bar, len = bar }
    if self.X_MODE == "LIST" then
        local lens, total = self:chordLens(state, track, name)
        state.preview.lens, state.preview.total = lens, total
    end
    if not Looper.playing and not force then self:previewChord(state, track, chords[1]) end
end

function Lane:closeWheel(state)
    state.wheelOpen = false
    state.hover = nil
    state.preview = nil
end

-- For the screen: a progression was just stamped, from `from` (0..1 of the
-- lane) to the end (src/ui/chrome/moves.lua runs a star along it)
Lane.stamps, Lane.stampFrom = 0, 0
function Lane:noteStamp(from)
    self.stamps, self.stampFrom = self.stamps + 1, from
end

function Lane:stamp(state, track)
    local p = self:progression(state.picked) or ChordKit.PROGRESSIONS[1]
    local unit, label = self:unit(state)
    local laneT = Looper:getLaneTicks()
    local running = Looper.playing
    local start = self:boxAt(state, Looper:lanePos())   -- the box under the playhead, running or stopped
    self:pushEdit(track, "STAMP")
    Looper:beginRecordingTake()
    local pos, n = start, 0
    for _, dir in ipairs(p.dirs) do
        if pos >= laneT then break end
        self:write(track, ChordKit:chordData(self:chordFor(state, dir)), pos, unit, "X")
        pos = math_min(pos + unit, laneT)
        n = n + 1
    end
    state.flash.X = 1.0
    self:noteStamp(start / laneT)
    state.spice, state.spiceKey = {}, nil
    if not running then
        Looper:seekLane(pos)
        self:previewChord(state, track, ChordKit:chordData(self:chordFor(state, p.dirs[1])))
    end
    local cut = (n < #p.dirs) and string.format(" (%d OF %d FIT)", n, #p.dirs) or ""
    Looper:showToast(string.format("STAMPED %s: BARS %d-%d%s", p.name, barOf(start),
        barOf(math_max(start, pos - 1)), cut), "state")
end

-- ---------------------------------------------------------------------------
-- The STAMP page (X = LIST): point, L1 / R1 for the length, B stamps
-- ---------------------------------------------------------------------------
function Lane:isEmpty(track)
    return #chordEvents(track) == 0
end

-- Where B stamps from: the box under the playhead when stopped, bar 1 while
-- the song plays or on an empty lane
function Lane:stampStart(state, track)
    if Looper.playing or self:isEmpty(track) then return 0 end
    return (self:boxAt(state, Looper:lanePos()))
end

-- AUTO: the longest length where one pass fits the bars from `start` to the
-- lane's end (the shortest when nothing fits)
function Lane:autoLength(state, track, name, start)
    local p = name and self:progression(name)
    local n = p and #p.dirs or 4
    local span = (Looper:getLaneTicks() - (start or self:stampStart(state, track))) / Looper.BAR_TICKS
    local best = self.LENGTHS[1]
    for _, l in ipairs(self.LENGTHS) do
        if l * n <= span + 1e-6 then best = l end
    end
    return best
end

-- Bars a chord of `name`, and whether that came from AUTO
function Lane:lengthOf(state, track, name, start)
    if state.length == "AUTO" then return self:autoLength(state, track, name, start), true end
    return state.length, false
end

function Lane:lengthLabel(bars)
    for i, l in ipairs(self.LENGTHS) do
        if l == bars then return self.LENGTH_LABELS[i] .. " EACH" end
    end
    return bars .. " BARS EACH"
end

-- Each chord's length (ticks) through `name`, and one pass's length. The
-- FEEL pattern repeats through the chords; 1/2-bar chords stay even.
function Lane:chordLens(state, track, name, start)
    local p = self:progression(name)
    local bars = self:lengthOf(state, track, name, start)
    local pat = self.FEEL_PATTERN[state.feel] or self.FEEL_PATTERN.EVEN
    if bars < 1 then pat = self.FEEL_PATTERN.EVEN end
    local lens, total = {}, 0
    for i = 1, (p and #p.dirs or 0) do
        lens[i] = math_floor(pat[((i - 1) % #pat) + 1] * bars * Looper.BAR_TICKS + 0.5)
        total = total + lens[i]
    end
    return lens, total
end

-- The GRID a stamp sets: the longest box every chord length divides into
function Lane:stampGrid(lens)
    for i = #self.GRIDS, 1, -1 do
        local unit = math_floor(self.GRIDS[i] * Looper.BAR_TICKS + 0.5)
        local fits = true
        for _, l in ipairs(lens) do
            if l % unit ~= 0 then fits = false; break end
        end
        if fits then return self.GRIDS[i] end
    end
    return self.GRIDS[1]
end

-- Where a stamp of `name` goes: { { pos, len, dir, colour } } from
-- Lane:stampStart to the lane's end, repeated to fill; the bars the lane
-- grows to (or nil: only from bar 1, when one pass needs more bars); how many
-- of the progression's chords fit; the start; the GRID it sets.
function Lane:stampPlan(state, track, name)
    local p = self:progression(name)
    if not p then return {}, nil, 0, 0, state.grid end
    local BAR = Looper.BAR_TICKS
    local laneT = Looper:getLaneTicks()
    local start = self:stampStart(state, track)
    local lens, pass = self:chordLens(state, track, name, start)
    local grow
    if start == 0 and pass > laneT then
        for _, b in ipairs(self.BARS) do
            if b * BAR >= pass then grow = b; break end
        end
        grow = grow or self.BARS[#self.BARS]
    end
    local endT = grow and grow * BAR or laneT
    local out, pos, i = {}, start, 1
    while pos < endT do
        local k = ((i - 1) % #p.dirs) + 1
        out[#out + 1] = { pos = pos, len = math_min(lens[k], endT - pos), dir = p.dirs[k],
                          colour = p.colours and p.colours[k] or nil }
        pos = pos + lens[k]
        i = i + 1
    end
    return out, grow, math_min(#out, #p.dirs), start, self:stampGrid(lens)
end

-- What a stamp of `name` does to the lane, in a few words
function Lane:stampEffect(state, track, name)
    local p = self:progression(name)
    if not p then return "EMPTY: B MAKES ONE" end
    local plan, grow, fit, start = self:stampPlan(state, track, name)
    if grow then return "LANE GROWS TO " .. grow .. " BARS" end
    local n = #p.dirs
    if fit < n then return string.format("%d OF %d CHORDS FIT", fit, n) end
    local where = start > 0 and (" FROM " .. self:posLabel(start)) or ""
    local passes = #plan / n
    if passes == 1 then return "FILLS ONCE" .. where end
    if passes == 2 then return "PLAYS TWICE" .. where end
    if passes % 1 == 0 then return "PLAYS " .. passes .. " TIMES" .. where end
    return string.format("FILLS %d BARS", math_floor((Looper:getLaneTicks() - start) / Looper.BAR_TICKS + 0.5)) .. where
end

-- L1 / R1: one length shorter (-1) or longer (+1). Landing on the length
-- AUTO would pick goes back to AUTO, so a new lane length still fits.
function Lane:stepLength(state, track, delta)
    local name = state.hover or state.picked
    local start = self:stampStart(state, track)
    local cur = self:lengthOf(state, track, name, start)
    local i = 1
    for k, l in ipairs(self.LENGTHS) do if l == cur then i = k end end
    local j = math_max(1, math_min(#self.LENGTHS, i + delta))
    if j == i then
        Looper:showToast((delta < 0 and "SHORTEST: " or "LONGEST: ") .. self:lengthLabel(cur), "warn")
        return
    end
    local v = self.LENGTHS[j]
    state.length = (v == self:autoLength(state, track, name, start)) and "AUTO" or v
    if state.hover then self:setHover(state, track, state.hover, true) end
    local p = state.hover and self:progression(state.hover)
    Looper:showToast(self:lengthLabel(v) .. (p and ("  -  " .. self:stampEffect(state, track, state.hover)) or ""), "blip")
end

function Lane:openList(state, track)
    state.page = "STAMP"
    state.wheelOpen = true
    state.hover = nil
    state.preview = nil
    state.confirm = nil
    state.flash.X = 1.0
end

function Lane:enterCustom(state, track)
    self:closeWheel(state)
    state.page = "CUSTOM"
    state.flash.X = 1.0
end

-- B on the STAMP page: stamp what it points at (the list stays open)
function Lane:stampList(state, track)
    local name = state.hover
    if not name then
        Looper:showToast("POINT AT ONE WITH THE D-PAD FIRST", "warn")
        return
    end
    local p = self:progression(name)
    if not p then
        self:enterCustom(state, track)
        Looper:showToast(name .. " IS EMPTY: PLAY YOUR CHORDS, THEN X SAVES", "state")
        return
    end
    local plan, grow, fit, start, grid = self:stampPlan(state, track, name)
    local bars = self:lengthOf(state, track, name, start)
    local effect = self:stampEffect(state, track, name)
    local running = Looper.playing
    local entry = self:pushEdit(track, "STAMP")
    entry.laneBars, entry.laneGrid = state.bars, state.grid
    if grow then state.bars = grow end
    state.grid = grid
    Looper:beginRecordingTake()
    local laneT = Looper:getLaneTicks()
    local last = start
    for _, st in ipairs(plan) do
        self:write(track, ChordKit:chordData(self:chordFor(state, st.dir, st.colour)), st.pos, st.len, "X")
        last = st.pos + st.len
    end
    state.picked = name
    self:noteStamp(start / laneT)
    state.preview = nil                          -- the lane plays what was written
    state.flash.B = 1.0
    state.spice, state.spiceKey = {}, nil
    if not running then
        Looper:seekLane(last % laneT)
        self:previewChord(state, track, self:progressionChord(state, p, 1))
    end
    Looper:showToast(string.format("STAMPED %s: BARS %d-%d, %s - %s", self.MOODS[name] or name, barOf(start),
        barOf(math_max(start, last - 1)), self:lengthLabel(bars), effect), "state")
end

-- ---------------------------------------------------------------------------
-- CUSTOM -> SAVE: the lane's chords become C1-C8
-- ---------------------------------------------------------------------------
-- The lane's chords in order as { dir, colour }; a progression stamped more
-- than once is kept as one pass
function Lane:draft(track)
    local out = {}
    for _, ev in ipairs(chordEvents(track)) do
        local dir = ev.chord.dirKey or ChordKit.DIR[ev.chord.roman]
        if dir then out[#out + 1] = { dir = dir, colour = ev.chord.colour or "TRIAD" } end
    end
    local n = #out
    for len = 1, n - 1 do
        if n % len == 0 then
            local same = true
            for i = len + 1, n do
                local a, b = out[i], out[((i - 1) % len) + 1]
                if a.dir ~= b.dir or a.colour ~= b.colour then same = false; break end
            end
            if same then
                for i = n, len + 1, -1 do out[i] = nil end
                break
            end
        end
    end
    return out
end

-- X on CUSTOM: point at a slot to save the lane's chords (an empty lane
-- goes back to STAMP)
function Lane:enterSave(state, track)
    local d = self:draft(track)
    if #d == 0 then
        self:openList(state, track)
        Looper:showToast("NO CHORDS TO SAVE - BACK TO STAMP", "warn")
        return
    end
    state.page = "SAVE"
    state.wheelOpen = true
    state.preview = nil
    state.confirm = nil
    state.hover = CustomProgs:firstEmpty() or CustomProgs.SLOTS[1]
    state.flash.X = 1.0
    Looper:showToast(string.format("SAVE %d CHORDS: POINT AT A SLOT, B SAVES", math_min(#d, CustomProgs.MAX_CHORDS)), "state")
end

-- B on SAVE: save to the slot pointed at (a used one needs B twice), then
-- STAMP with it picked
function Lane:saveDraft(state, track)
    local slot = state.hover
    if not slot then
        Looper:showToast("POINT AT A SLOT WITH THE D-PAD FIRST", "warn")
        return
    end
    if CustomProgs:get(slot) and state.confirm ~= slot then
        state.confirm = slot
        Looper:showToast(slot .. " IS USED: B AGAIN REPLACES IT", "warn")
        return
    end
    local d = self:draft(track)
    local cut = #d > CustomProgs.MAX_CHORDS
    if not CustomProgs:set(slot, d) then
        Looper:showToast("NOTHING TO SAVE", "warn")
        return
    end
    state.page = "STAMP"
    state.wheelOpen = true
    state.wheelPage = #self.WHEEL + 1
    state.picked = slot
    state.flash.B = 1.0
    self:setHover(state, track, slot, true)
    Looper:showToast("SAVED AS " .. slot .. (cut and " (FIRST 8 CHORDS)" or "") .. " - B STAMPS IT", "state")
end

-- Y: clear the box under the playhead; held while running, each box it reaches
function Lane:updateClear(state, track)
    local _, _, box = self:boxAt(state, Looper:lanePos())
    if Input.pressed.Y then
        self:clearBox(state, track, box, true)
        state.clearing = box
    elseif Input.down.Y and state.clearing and Looper.playing then
        if box ~= state.clearing then
            self:clearBox(state, track, box, false)
            state.clearing = box
        end
    elseif not Input.down.Y then
        state.clearing = nil
    end
end

-- The buttons on the STAMP and SAVE pages
function Lane:updateList(state, track)
    local dir = Input:get8WayDirection()
    local name = dir ~= "NEUTRAL" and self:wheelPick(state, dir) or nil
    if state.page == "SAVE" then
        if Input.pressed.X then
            self:openList(state, track)
            Looper:showToast("NOT SAVED", "blip")
            return
        end
        if Input.pressed.Y then
            self:enterCustom(state, track)
            return
        end
        if name then self:setHover(state, track, name) end
        if Input.pressed.B then self:saveDraft(state, track) end
        return
    end
    if Input.pressed.X then
        self:enterCustom(state, track)
        return
    end
    if Input.pressed.L1 then self:stepLength(state, track, -1) end
    if Input.pressed.R1 then self:stepLength(state, track, 1) end
    if Input.pressed.A then
        state.wheelPage = (state.wheelPage % (#self.WHEEL + 1)) + 1
        self:setHover(state, track, nil)
        Looper:showToast("MORE: " .. (self.PAGE_NAMES[state.wheelPage] or ""), "blip")
    end
    if name then self:setHover(state, track, name) end
    if Input.pressed.B then self:stampList(state, track) end
    self:updateClear(state, track)
end

-- ---------------------------------------------------------------------------
-- What the page shows (the ORBIT and GRID views, the compass)
-- ---------------------------------------------------------------------------
-- The box B lands on: running, the next line (Lane:landing); stopped, the
-- box under the playhead. Its index (from 1) and start.
function Lane:target(state)
    local pos = Looper:lanePos()
    if Looper.playing then pos = Looper:lanePos((self:landing(state))) end
    local s, _, i = self:boxAt(state, pos)
    return i + 1, s
end

local function romanOf(chord)
    return chord and ((chord.dirKey and ChordKit.ROMAN_LABELS[chord.dirKey]) or chord.roman)
end

function Lane:move(a, b)
    return (self.MOVES[a] and self.MOVES[a][b]) or 0.1
end

-- Fit glow: how well each D-pad chord sits between the chord before the box
-- B writes and the one after it: { [dirKey] = "hi" | "mid" | "lo" }, or nil
-- on an empty lane
function Lane:fitScores(state, track)
    local list = chordEvents(track)
    if #list == 0 then return nil end
    local tb = self:target(state)
    local unit = self:unit(state)
    local laneT = Looper:getLaneTicks()
    local from = (tb - 1) * unit
    local to = math_min(from + unit, laneT)
    local prev, nxt
    for i = #list, 1, -1 do
        if list[i].tick < from then prev = list[i]; break end
    end
    prev = prev or list[#list]              -- before the first, the last carries round
    if prev.tick >= from and prev.tick < to then prev = nil end
    for _, ev in ipairs(list) do
        if ev.tick >= to then nxt = ev; break end
    end
    nxt = nxt or list[1]
    if nxt.tick >= from and nxt.tick < to then nxt = nil end
    local p, n = romanOf(prev and prev.chord), romanOf(nxt and nxt.chord)
    local out = {}
    for _, d in ipairs(DIRS) do
        local r = ChordKit.ROMAN_LABELS[d]
        local sc = (p and self:move(p, r) or 0.5) * (n and self:move(r, n) or 0.5)
        out[d] = (sc >= 0.4) and "hi" or ((sc >= 0.15) and "mid" or "lo")
    end
    return out
end

-- The lane's chords as a path through the compass: their directions, the
-- one playing (index), and how far through it the playhead is (0..1)
function Lane:lanePath(state, track)
    local list = chordEvents(track)
    local dirs, idx = {}, {}
    for _, ev in ipairs(list) do
        if ev.chord.dirKey then
            dirs[#dirs + 1] = ev.chord.dirKey
            idx[ev] = #dirs
        end
    end
    local pos = Looper:lanePos()
    local ev = self:activeAt(track, pos)
    local cur = ev and idx[ev]
    local frac = 0
    if ev then
        local laneT = Looper:getLaneTicks()
        local nxt
        for i, e in ipairs(list) do
            if e == ev then nxt = list[(i % #list) + 1] end
        end
        local len = nxt and ((nxt.tick - ev.tick) % laneT) or laneT
        if len == 0 then len = laneT end
        frac = ((pos - ev.tick) % laneT) / len
    end
    return dirs, cur, frac
end

-- ---------------------------------------------------------------------------
-- Input
-- ---------------------------------------------------------------------------
-- A shoulder tap (stopped) steps; one used with B, X or the other shoulder doesn't
local function shoulderTaps(state)
    for _, s in ipairs({ "L1", "R1" }) do
        local other = (s == "L1") and "R1" or "L1"
        if Input.pressed[s] then
            state[s .. "used"] = Input.down[other] or false
            if Input.down[other] then state[other .. "used"] = true end
        end
    end
    if Input.pressed.X or state.wheelOpen then
        if Input.down.L1 then state.L1used = true end
        if Input.down.R1 then state.R1used = true end
    end
end

function Lane:updateInput(dt, state, track)
    shoulderTaps(state)

    -- X = LIST: a tap opens the progression list, which has the buttons
    -- while it is open
    if self.X_MODE == "LIST" then
        state.xOwned, state.xHeld = false, 0.0
        if state.page ~= "CUSTOM" then
            if not state.wheelOpen then self:openList(state, track) end
            self:updateList(state, track)
            return
        end
        if Input.pressed.X then
            self:enterSave(state, track)
            return
        end
    end

    -- X = WHEEL: hold for the wheel, tap to stamp
    if self.X_MODE ~= "LIST" and Input.pressed.X then state.xOwned = true end
    if Input.down.X and state.xOwned then
        state.xHeld = state.xHeld + dt
        if not state.wheelOpen and state.xHeld >= self.TAP then
            state.wheelOpen = true
            state.hover = nil
        end
        if state.wheelOpen then
            if Input.pressed.L1 or Input.pressed.R1 then
                state.wheelPage = (state.wheelPage % #self.WHEEL) + 1
                self:setHover(state, track, nil)
                Looper:showToast(string.format("WHEEL PAGE %d OF %d", state.wheelPage, #self.WHEEL), "blip")
            end
            local dir = Input:get8WayDirection()
            local name = dir ~= "NEUTRAL" and self:wheelPick(state, dir) or nil
            if name then self:setHover(state, track, name) end
        end
        return
    end
    if Input.released.X then
        if state.xOwned then
            if state.wheelOpen then
                if state.hover then
                    state.picked = state.hover
                    Looper:showToast("PICKED " .. state.picked, "blip", require("src.toast").HINT_STAMP)
                end
                self:closeWheel(state)
            else
                self:stamp(state, track)
            end
        end
        state.xOwned = false
        state.xHeld = 0.0
    end

    -- A: colour (the D-pad is the colour wheel while A is held)
    if Input.down.A then
        local dir = Input:get8WayDirection()
        if Input.pressed.A then
            self:applyColour(state, track, ChordKit.COLOUR_WHEEL[dir], true)
            state.colourDir = dir
        elseif dir ~= "NEUTRAL" and dir ~= state.colourDir then
            self:applyColour(state, track, ChordKit.COLOUR_WHEEL[dir], false)
            state.colourDir = dir
        end
        return
    end
    state.colourDir = nil

    if Looper.playing then
        if Input.pressed.B then self:liveChange(state, track) end
    end
    self:updateClear(state, track)
    if not Looper.playing then
        if Input.pressed.B then self:stepWrite(state, track) end
        if Input.released.L1 and not state.L1used and not Input.down.R1 then self:step(state, -1) end
        if Input.released.R1 and not state.R1used and not Input.down.L1 then self:step(state, 1) end
    end
end

-- ---------------------------------------------------------------------------
-- Every frame
-- ---------------------------------------------------------------------------
function Lane:updateVisuals(dt, state, controlsBlocked, isActive)
    for k, v in pairs(state.flash) do state.flash[k] = math_max(0.0, v - dt * 4.0) end
    local colouring = isActive and not controlsBlocked and Input.down.A
    local wheel = state.wheelOpen
    if (isActive and not colouring and not wheel) or not state.currentChord then
        local dirKey = (controlsBlocked or not isActive) and "NEUTRAL" or Input:get8WayDirection()
        state.currentChord = self:chordFor(state, dirKey)
    end
    if not isActive or controlsBlocked then
        if wheel then self:closeWheel(state) end
        state.xOwned, state.xHeld = false, 0.0
        state.L1used, state.R1used = true, true
    end
    if not isActive then return end
    if not controlsBlocked and self.X_MODE == "LIST" and state.page ~= "CUSTOM" and not state.wheelOpen then
        self:openList(state)                     -- back on the lane: the STAMP page
    end
    wheel = state.wheelOpen

    local dpad = self.VIEW.dpad
    local list = self.X_MODE == "LIST"
    for _, d in ipairs(DIRS) do dpad[d] = nil end
    if wheel and list and self:onCustomPage(state) then
        for d, slot in pairs(self.CUSTOM_PAGE) do dpad[d] = CustomProgs:get(slot) and slot or (slot .. " +") end
    elseif wheel and list then
        local page = self.WHEEL[state.wheelPage] or self.WHEEL[1]
        for d, name in pairs(page) do dpad[d] = self.MOODS[name] or name end
    elseif wheel then
        local page = self.WHEEL[state.wheelPage] or self.WHEEL[1]
        for d, name in pairs(page) do dpad[d] = self.WHEEL_SHORT[name] or name end
        dpad.NEUTRAL = "P" .. state.wheelPage
    elseif colouring then
        for k, v in pairs(WHEEL_LABELS) do dpad[k] = v end
    elseif self.DPAD_NAMES then
        for _, d in ipairs(DIRS) do dpad[d] = Theory:chordName(self:chordFor(state, d)) end
    else
        for _, d in ipairs(DIRS) do dpad[d] = Theory:dirNumeral(d) end
    end
    local face = self.VIEW.face
    if list then
        if wheel and state.page == "SAVE" then
            face.B, face.A, face.Y, face.X = "SAVE", "", "BACK", "SKIP"
            self.VIEW.l1, self.VIEW.r1, self.VIEW.both = "-", "-", nil
            return
        elseif wheel then
            face.B, face.A, face.Y, face.X = "STAMP", "MORE", "CLEAR", "CUSTOM"
            self.VIEW.l1, self.VIEW.r1, self.VIEW.both = "< SHORTER", "LONGER >", nil
            return
        end
        face.B, face.A, face.Y, face.X = "CHORD", "COLOUR", "CLEAR", "SAVE"
    else
        face.B, face.A, face.Y, face.X = "WRITE", "COLOUR", "CLEAR", "STAMP"
    end
    if wheel then
        self.VIEW.l1, self.VIEW.r1, self.VIEW.both = "PAGE", "PAGE", nil
    elseif Looper.playing then
        self.VIEW.l1, self.VIEW.r1, self.VIEW.both = "-", "-", nil
    else
        self.VIEW.l1, self.VIEW.r1, self.VIEW.both = "< BOX", "BOX >", nil
    end
end

-- Spice: on each pass of the lane some plain chords get a colour
function Lane:checkSpice(state, track)
    if state.spiceLevel == "OFF" then
        if next(state.spice) then state.spice = {} end
        state.spiceKey = nil
        return
    end
    local key = math_floor(Looper:songTick() / Looper:getLaneTicks())
    if state.spiceKey ~= key or state.spiceEvents ~= track.events then
        ChordKit:rollSpice(state, track)
        state.spiceKey, state.spiceEvents = key, track.events
    end
end

function Lane:updateVoices(dt, state, track)
    local song = Looper:songTick()
    local o = state.override
    if o and (not Looper.playing or song >= o.start + o.len) then state.override = nil end
    local q = state.queued
    if q and (song >= q.at + q.len or song < q.at - 4 * Looper.BAR_TICKS) then state.queued = nil end
    if not Input:isRecording() then state.recTake = nil end
    self:checkSpice(state, track)
end

-- ---------------------------------------------------------------------------
-- Track page rows: BARS, PREVIEW, SOUND (the preview sound), COLOUR, SPICE
-- ---------------------------------------------------------------------------
local function indexOf(list, value)
    for i, v in ipairs(list) do if v == value then return i end end
    return 1
end

local function listRow(key, label, labels, index, section)
    local items = {}
    for i, l in ipairs(labels) do items[i] = { label = l } end
    return { key = key, label = label, kind = "setting", section = section, value = labels[index], items = items, index = index }
end

Lane.SOUND_ROW = 4

-- The LENGTH row: AUTO, then Lane.LENGTHS
local LENGTH_ROW, LENGTH_ROW_LABELS = { "AUTO" }, { "AUTO" }
for i, l in ipairs(Lane.LENGTHS) do
    LENGTH_ROW[i + 1], LENGTH_ROW_LABELS[i + 1] = l, Lane.LENGTH_LABELS[i]
end

function Lane:getSoundRows(state)
    local bars = {}
    for i, b in ipairs(self.BARS) do bars[i] = b .. " BARS" end
    local sound = Patches.row(self, state)
    sound.label = "SOUND"
    sound.section = "PREVIEW"
    return {
        listRow("BARS", "BARS", bars, indexOf(self.BARS, state.bars), "LANE"),
        listRow("GRID", "GRID", self.GRID_LABELS, indexOf(self.GRIDS, state.grid), "LANE"),
        listRow("PREVIEW", "STYLE", self.PREVIEWS, indexOf(self.PREVIEWS, state.previewStyle), "PREVIEW"),
        sound,
        listRow("COLOUR", "COLOUR", Theory.COLOURS, indexOf(Theory.COLOURS, state.colour), "CHORDS"),
        listRow("SPICE", "SPICE", ChordKit.SPICES, indexOf(ChordKit.SPICES, state.spiceLevel), "CHORDS"),
        listRow("LENGTH", "LENGTH", LENGTH_ROW_LABELS, indexOf(LENGTH_ROW, state.length), "STAMP"),
        listRow("FEEL", "FEEL", self.FEELS, indexOf(self.FEELS, state.feel), "STAMP"),
    }
end

function Lane:cycleRowSound(state, rowIdx, delta, quiet)
    if rowIdx ~= self.SOUND_ROW then return end
    Patches.step(self, state, delta)
    if not quiet then self:previewRowSound(state, rowIdx) end
end

function Lane:previewRowSound(state, rowIdx)
    if rowIdx ~= self.SOUND_ROW then return end
    local was = state.previewStyle
    if was == "OFF" then state.previewStyle = "STRUM" end
    self:previewChord(state, Looper:getLane(), ChordKit:chordData(self:chordFor(state, "NEUTRAL")), 0.7)
    state.previewStyle = was
end

local function step(list, value, delta)
    return list[((indexOf(list, value) - 1 + delta) % #list) + 1]
end

function Lane:cycleSetting(state, key, delta)
    if key == "BARS" then
        self:setBars(state, Looper:getLane(), step(self.BARS, state.bars, delta))
    elseif key == "GRID" then
        state.grid = step(self.GRIDS, state.grid, delta)
    elseif key == "PREVIEW" then
        state.previewStyle = step(self.PREVIEWS, state.previewStyle, delta)
        self:previewChord(state, Looper:getLane(), ChordKit:chordData(self:chordFor(state, "NEUTRAL")), 0.7)
    elseif key == "COLOUR" then
        state.colour = step(Theory.COLOURS, state.colour, delta)
    elseif key == "SPICE" then
        state.spiceLevel = step(ChordKit.SPICES, state.spiceLevel, delta)
        state.spice, state.spiceKey = {}, nil
    elseif key == "LENGTH" then
        state.length = step(LENGTH_ROW, state.length, delta)
    elseif key == "FEEL" then
        state.feel = step(self.FEELS, state.feel, delta)
    end
end

-- The lane never sounds on playback (the looper doesn't play it)
function Lane:noteOn() end

-- ---------------------------------------------------------------------------
-- The chart (Chrome:drawLaneView) and the strip (Chrome:drawLaneStrip)
-- ---------------------------------------------------------------------------
local function shown(state, ev)
    return (state.spice and state.spice[ev]) or ev.chord
end

-- One entry per box: the chords starting in it ({ chord, frac }), or a
-- carried chord (`carry`), or nothing before the lane's first chord.
-- `from` is the box's start (lane ticks), `onBar` whether that is a bar line.
function Lane:cells(state, track)
    local list = chordEvents(track)
    local unit = self:unit(state)
    local laneT = Looper:getLaneTicks()
    local out = {}
    local n = self:boxCount(state)
    local k, current = 1, nil
    for b = 1, n do
        local from, to = (b - 1) * unit, math_min(b * unit, laneT)
        local cell = { starts = {}, index = b, from = from, onBar = (from % Looper.BAR_TICKS == 0),
                       bar = math_floor(from / Looper.BAR_TICKS) + 1 }
        while list[k] and list[k].tick < to do
            local ev = list[k]
            cell.starts[#cell.starts + 1] = { chord = shown(state, ev), frac = (ev.tick - from) / (to - from), ev = ev }
            current = ev
            k = k + 1
        end
        if #cell.starts == 0 and current then cell.carry = shown(state, current) end
        out[b] = cell
    end
    return out
end

-- The lane as spans for the strip: { from, to (0..1 of the lane), chord, ev }
function Lane:spans(state, track)
    local list = chordEvents(track)
    local laneT = Looper:getLaneTicks()
    local spans = {}
    for i, ev in ipairs(list) do
        local to = list[i + 1] and list[i + 1].tick or laneT
        spans[#spans + 1] = { from = ev.tick / laneT, to = to / laneT, chord = shown(state, ev), ev = ev }
    end
    return spans
end

function Lane:getDpadSubtitle(state)
    if state.wheelOpen and self.X_MODE == "LIST" then
        if state.page == "SAVE" then return "SAVE TO" end
        return self.PAGE_NAMES[state.wheelPage] or "PROGRESSIONS"
    end
    if state.wheelOpen then return "PROGRESSION" end
    if Input.down.A then return "COLOUR" end
    return Looper.playing and "CHORD" or "CHORD (B WRITES)"
end

-- ---------------------------------------------------------------------------
-- Save / load (the events are saved by Session with the lane)
-- ---------------------------------------------------------------------------
function Lane:saveState(state)
    return { bars = state.bars, grid = state.grid, colour = state.colour, spice = state.spiceLevel, patch = state.patch,
             preview = state.previewStyle, picked = state.picked, length = state.length, feel = state.feel }
end

function Lane:loadState(state, data)
    if type(data) ~= "table" then return end
    for _, b in ipairs(self.BARS) do
        if data.bars == b then state.bars = b end
    end
    for _, g in ipairs(self.GRIDS) do
        if data.grid == g then state.grid = g end
    end
    for _, c in ipairs(Theory.COLOURS) do
        if data.colour == c then state.colour = c end
    end
    for _, s in ipairs(ChordKit.SPICES) do
        if data.spice == s then state.spiceLevel = s end
    end
    for _, p in ipairs(self.PREVIEWS) do
        if data.preview == p then state.previewStyle = p end
    end
    for _, p in ipairs(ChordKit.PROGRESSIONS) do
        if data.picked == p.name then state.picked = p.name end
    end
    if CustomProgs.isSlot(data.picked) then state.picked = data.picked end
    for _, l in ipairs(LENGTH_ROW) do
        if data.length == l then state.length = l end
    end
    for _, f in ipairs(self.FEELS) do
        if data.feel == f then state.feel = f end
    end
    Patches.load(self, state, data.patch)
end

return Lane
