-- TRACK C, the chord lane (src/instruments/lane.lua, PHASE_K.md): the song's
-- chords outside the four slots, on their own 2..16-bar timeline.
local H = require("helpers")

local function boot()
    local M = H.loadMain()
    M.Harmony = require("src.harmony")
    M.Chords = require("src.chordkit")
    H.play(0.1)
    local L = M.Looper
    local lane = L:getLane()
    return M, L, lane, M.Instruments:getDefinition("lane")
end

local DIR = { I = "NEUTRAL", ii = "UP_LEFT", iii = "UP_RIGHT", IV = "LEFT", V = "RIGHT", vi = "DOWN" }

local function chord(M, roman)
    return M.Chords:chordData(M.Theory:getChordForDirection(DIR[roman], false, false, "TRIAD"))
end

-- Put chords on the lane, one per bar from bar 1: { "I", "V", ... }
local function fill(M, L, lane, romans, bars)
    lane.state.bars = bars or #romans
    lane.events = {}
    for i, r in ipairs(romans) do
        lane.events[i] = { tick = (i - 1) * L.BAR_TICKS, len = 0, action = "B", chord = chord(M, r), vel = 0.75 }
    end
    L:touch(lane)
end

-- The lane's chords as "bar.beat:name" in time order
local function laneOf(M, L, lane)
    local list = {}
    for _, ev in ipairs(lane.events) do list[#list + 1] = ev end
    table.sort(list, function(a, b) return a.tick < b.tick end)
    local out = {}
    for i, ev in ipairs(list) do
        local bar = math.floor(ev.tick / L.BAR_TICKS) + 1
        local beat = math.floor((ev.tick % L.BAR_TICKS) / L.PPQN) + 1
        out[i] = bar .. "." .. beat .. ":" .. M.Theory:chordName(ev.chord)
    end
    return table.concat(out, " ")
end

-- The chord Harmony gives at a lane position (bars from 1, fraction of a bar)
local function chordAtLane(M, L, bar, frac)
    local pos = ((bar - 1) + (frac or 0.5)) * L.BAR_TICKS
    L.pass = math.floor(pos / L:getLoopTicks())
    L:seek((pos % L:getLoopTicks()) / L:getLoopTicks())
    return M.Theory:chordName((M.Harmony:chordAt(L.tick, 0)))
end

local function stopped(L) L:setPlaying(false); L:seekLane(0) end
-- The CUSTOM page (the compass); track C opens on STAMP (X = LIST)
local function custom(lane) lane.state.page = "CUSTOM"; lane.state.wheelOpen = false end
local function lanePos(L) return L:lanePos() / L.BAR_TICKS + 1 end      -- in bars, from 1

return {
    { "track C is a lane outside the four slots, reached by SELECT after track 4", function()
        local M, L, lane, def = boot()
        H.truthy(lane and lane.isLane, "tracks[LANE] is the lane")
        H.eq(lane.instrumentId, "lane", "it plays the lane")
        for _, inst in ipairs(M.Instruments.catalog) do
            H.falsy(inst.id == "lane", "never offered for a slot")
        end
        local seen = {}
        L.activeTrack = 1
        for _ = 1, 5 do
            H.tap("SELECT")
            seen[#seen + 1] = L:slotLabel(L.activeTrack)
        end
        H.eq(table.concat(seen, " "), "2 3 4 C 1", "1 -> 2 -> 3 -> 4 -> C -> 1")
        local rows = M.Instruments:getSoundRows(def, lane.state, lane)
        local keys = {}
        for i, r in ipairs(rows) do keys[i] = r.key end
        H.eq(table.concat(keys, " "), "BARS GRID PREVIEW PATCH COLOUR SPICE LENGTH FEEL", "its rows; no effect rows")
    end },

    { "an 8-bar lane over a 2-bar loop: each pass gets its own chords", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV", "ii", "V", "I", "iii" })
        local got = {}
        for bar = 1, 8 do got[bar] = chordAtLane(M, L, bar) end
        H.eq(table.concat(got, " "), "C G Am F Dm G C Em", "bar by bar")
        H.eq(M.Harmony:source(), lane, "the lane is the chord source")
    end },

    { "a lane shorter than the loop repeats inside it", function()
        local M, L, lane = boot()
        L:toggleBars()                          -- 4-bar loop
        fill(M, L, lane, { "I", "vi" })         -- 2-bar lane
        H.eq(chordAtLane(M, L, 3), "C", "bar 3 = bar 1 of the lane")
        H.eq(chordAtLane(M, L, 4), "Am", "bar 4 = bar 2")
    end },

    { "the playhead counts passes; a double START tap goes back to pass 1", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        L:seek(0.0); L.pass = 0
        H.run(L, H.loopSeconds(L) * 1.25)
        H.eq(L.pass, 1, "one wrap, one pass")
        H.eq(M.Theory:chordName((M.Harmony:current())), "Am", "pass 2 plays bars 3-4")
        H.tap("START"); H.tap("START")
        H.eq(L.pass, 0, "reset")
    end },

    { "the lane is saved and restored; a fresh session clears it and undo brings it back", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV", "I", "V", "IV", "V" })
        lane.state.picked = "CANON"
        local text = M.Save.encode(M.Session.snapshot())
        fill(M, L, lane, { "ii" }, 2)
        H.truthy(M.Session.restore(M.Save.decode(text)), "restored")
        lane = L:getLane()
        H.eq(lane.state.bars, 8, "bars")
        H.eq(lane.state.picked, "CANON", "picked progression")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F 5.1:C 6.1:G 7.1:F 8.1:G", "chords")
        L:freshSession()
        H.eq(#lane.events, 0, "fresh clears track C")
        L:undo()
        H.eq(#lane.events, 8, "undo brings it back")
    end },

    { "running: B changes on the next bar line; live unless recording", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        L.activeTrack = L.LANE
        custom(lane)
        L.pass = 0; L:seek(0.3)                -- in bar 1
        H.play(0.05, { "LEFT", "B" })          -- IV
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "not recording: nothing written")
        H.eq(M.Theory:chordName((M.Harmony:chordAt(L.tick, 0))), "C", "bar 1 still C")
        H.eq(chordAtLane(M, L, 2, 0.2), "F", "bar 2 plays the live F")
        H.eq(chordAtLane(M, L, 3, 0.2), "Am", "and bar 3 the lane again")

        H.play(0.05)
        M.Input.recLatched = true
        L.pass = 0; L:seek(0.3)
        H.play(0.05, { "DOWN", "B" })          -- vi, recorded
        M.Input.recLatched = false
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:Am 4.1:F", "written on bar 2 (joins the Am after it)")
        L:undo()
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "one undo per lane pass")
    end },

    { "running: GRID sets the box a change lands on", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        lane.state.grid = 0.5
        M.Input.recLatched = true
        L.activeTrack = L.LANE
        custom(lane)
        L.pass = 0; L:seek(0.1)                -- early in bar 1
        H.play(0.05, { "LEFT", "B" })          -- IV on the half bar
        H.eq(laneOf(M, L, lane), "1.1:C 1.3:F 2.1:G 3.1:Am 4.1:F", "a 1/2-bar box: lands half way through bar 1")
        M.Input.recLatched = false
    end },

    { "stopped: B writes the box under the playhead and steps on", function()
        local M, L, lane, def = boot()
        lane.state.bars = 8
        L.activeTrack = L.LANE
        custom(lane)
        stopped(L)
        H.tap("B")                             -- C in bar 1
        H.play(0.05, { "RIGHT", "B" }); H.play(0.05)   -- G in bar 2
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G", "two boxes")
        H.eq(lanePos(L), 3, "playhead on bar 3")
        H.tap("R1")                            -- step on: G carries on
        H.play(0.05, { "DOWN", "B" }); H.play(0.05)          -- Am
        H.play(0.05, { "DOWN", "B" }); H.play(0.05)          -- Am again: joins
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 4.1:Am", "carry, then the same chord twice = one 2-bar chord")
        H.eq(lanePos(L), 6, "stepped 2 boxes")
        H.tap("L1"); H.tap("L1")
        H.eq(lanePos(L), 4, "L1 taps step back")
        H.tap("Y")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G", "Y clears the box under the playhead")
        H.eq(lanePos(L), 4, "and the playhead stays")
        H.tap("Y")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G", "an empty box: nothing to clear")
    end },

    { "writing one box over a full lane leaves the rest as it was", function()
        local M, L, lane, def = boot()
        fill(M, L, lane, { "I", "IV" }, 4)     -- C over bars 1, F over bars 2-4
        def:write(lane, chord(M, "V"), 2 * L.BAR_TICKS, L.BAR_TICKS, "B")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:F 3.1:G", "nothing after: G carries on")
        fill(M, L, lane, { "I", "IV", "IV", "V" }, 4)
        table.remove(lane.events, 3)           -- bars 2-3 are one F
        def:write(lane, chord(M, "ii"), L.BAR_TICKS, L.BAR_TICKS, "B")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:Dm 3.1:F 4.1:G", "F comes back after the box")
    end },

    { "stamp (X = WHEEL): tap X puts the picked progression down and steps past it", function()
        local M, L, lane, def = boot()
        def.X_MODE = "WHEEL"
        lane.state.bars = 16
        L.activeTrack = L.LANE
        stopped(L)
        H.tap("X")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "POP in bars 1-4")
        H.eq(lanePos(L), 5, "playhead on bar 5")
        H.tap("X")
        H.eq(#lane.events, 8, "a second tap: bars 5-8")
        H.tap("L1")
        H.tap("Y")
        H.eq(#lane.events, 7, "Y clears one box of it")
        L:undo()
        H.eq(#lane.events, 8, "undo brings it back")
    end },

    { "stamp (X = WHEEL): hold X for the wheel, point, let go = picked, nothing written", function()
        local M, L, lane, def = boot()
        def.X_MODE = "WHEEL"
        lane.state.bars = 8
        L.activeTrack = L.LANE
        L.pass = 0; L:seek(0.1)
        H.hold("X"); H.play(0.4)
        H.truthy(lane.state.wheelOpen, "the wheel opens")
        H.hold("DOWN"); H.play(0.1)            -- JAZZ ii-V-I
        H.eq(lane.state.hover, "JAZZ ii-V-I", "pointing at it")
        H.eq(M.Theory:chordName((M.Harmony:current())), "Dm", "the other tracks hear it")
        H.release("X", "DOWN"); H.play(0.05)
        H.falsy(lane.state.wheelOpen, "closed")
        H.eq(lane.state.picked, "JAZZ ii-V-I", "picked")
        H.eq(#lane.events, 0, "nothing written")
        H.hold("X"); H.play(0.4); H.tap("R1"); H.hold("UP"); H.play(0.1)
        H.eq(lane.state.hover, "DESCEND", "L1 / R1 flip the page")
        H.release("X", "UP"); H.play(0.05)

        stopped(L)
        lane.state.picked = "JAZZ ii-V-I"
        lane.state.grid = 2
        H.tap("X")
        H.eq(laneOf(M, L, lane), "1.1:Dm 3.1:G 5.1:C", "GRID 2 bars: two bars a chord; I I joins into one")
        H.eq(lanePos(L), 1, "stepped past it (wraps to bar 1)")
    end },

    { "stamp (X = WHEEL) while running starts in the box the playhead is on", function()
        local M, L, lane, def = boot()
        def.X_MODE = "WHEEL"
        lane.state.bars = 8
        L.activeTrack = L.LANE
        L.pass = 0; L:seek(0.3)                -- in bar 1
        H.tap("X")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "from bar 1, no waiting")
    end },

    { "STAMP is the page track C opens on: point, B stamps from bar 1 to fill, the list stays open", function()
        local M, L, lane, def = boot()
        H.eq(def.X_MODE, "LIST", "the list is the default")
        lane.state.bars = 8
        L.activeTrack = L.LANE
        stopped(L)
        H.play(0.05)
        H.truthy(lane.state.wheelOpen, "open on arrival")
        H.eq(lane.state.page, "STAMP", "the STAMP page")
        H.eq(def.VIEW.dpad.UP, "BRIGHT", "the D-pad names them by mood")
        H.eq(table.concat({ def.VIEW.face.B, def.VIEW.face.A, def.VIEW.face.Y, def.VIEW.face.X }, " "),
            "STAMP MORE CLEAR CUSTOM", "the pads")
        H.eq(def.VIEW.l1 .. " " .. def.VIEW.r1, "< SHORTER LONGER >", "the shoulders")
        H.tap("B")
        H.eq(#lane.events, 0, "B with nothing pointed at writes nothing")
        H.tap("UP")
        H.eq(lane.state.hover, "POP", "pointing at BRIGHT (POP)")
        H.eq(#lane.events, 0, "pointing writes nothing")
        H.eq(def:stampEffect(lane.state, lane, "POP"), "FILLS ONCE", "AUTO: one pass fills the 8 bars")
        H.tap("B")
        H.eq(laneOf(M, L, lane), "1.1:C 3.1:G 5.1:Am 7.1:F", "2 bars each from bar 1")
        H.eq(lane.state.grid, 2, "GRID follows the length")
        H.truthy(lane.state.wheelOpen, "the list stays open")
        H.eq(lane.state.picked, "POP", "picked")
        L:undo()
        H.eq(#lane.events, 0, "one undo")
        H.eq(lane.state.grid, 1, "undo puts GRID back")
        H.tap("X")
        H.eq(lane.state.page, "CUSTOM", "X: CUSTOM")
        H.falsy(lane.state.wheelOpen, "the compass")
        H.play(0.05)
        H.eq(table.concat({ def.VIEW.face.B, def.VIEW.face.A, def.VIEW.face.Y, def.VIEW.face.X }, " "),
            "CHORD COLOUR CLEAR SAVE", "the pads on CUSTOM")
        H.tap("X")
        H.eq(lane.state.page, "STAMP", "X on an empty lane: nothing to save, back to STAMP")
        H.truthy(lane.state.wheelOpen, "the list again")
    end },

    { "STAMP: L1 / R1 shorter / longer, back to AUTO; longer grows an empty lane; A pages", function()
        local M, L, lane, def = boot()
        lane.state.bars = 4
        L.activeTrack = L.LANE
        stopped(L)
        H.play(0.05)
        H.tap("UP")                            -- POP
        H.eq(def:lengthOf(lane.state, lane, "POP"), 1, "AUTO in 4 bars: 1 bar each")
        H.tap("L1")
        H.eq(lane.state.length, 0.5, "L1: shorter")
        H.eq(def:stampEffect(lane.state, lane, "POP"), "PLAYS TWICE", "twice through 4 bars")
        H.tap("B")
        H.eq(laneOf(M, L, lane), "1.1:C 1.3:G 2.1:Am 2.3:F 3.1:C 3.3:G 4.1:Am 4.3:F", "half bars")
        H.eq(lane.state.grid, 0.5, "GRID: half bars")
        L:undo()
        H.tap("L1")
        H.eq(lane.state.length, 0.5, "already the shortest")
        H.tap("R1")
        H.eq(lane.state.length, "AUTO", "R1 lands on what AUTO picks: AUTO again")
        H.tap("R1")
        H.eq(lane.state.length, 2, "R1: longer")
        H.eq(def:stampEffect(lane.state, lane, "POP"), "LANE GROWS TO 8 BARS", "says the lane will grow")
        H.tap("B")
        H.eq(lane.state.bars, 8, "the lane grows to fit")
        H.eq(laneOf(M, L, lane), "1.1:C 3.1:G 5.1:Am 7.1:F", "two bars each")
        L:undo()
        H.eq(lane.state.bars, 4, "undo puts BARS back")
        H.tap("R1"); H.tap("R1")
        H.eq(lane.state.length, 4, "the longest")
        H.tap("A")
        H.eq(lane.state.wheelPage, 2, "A: more")
        H.eq(def.VIEW.dpad.UP, "FALLING", "page 2 by mood")
        H.eq(def:getDpadSubtitle(lane.state), "STANDARDS 2 OF 2", "named under the compass")
        H.tap("A")
        H.eq(def.VIEW.dpad.UP, "C1 +", "page 3: the custom slots, empty")
        H.eq(def:getDpadSubtitle(lane.state), "CUSTOMS C1-C8", "named")
        H.tap("A")
        H.eq(lane.state.wheelPage, 1, "and round")
    end },

    { "STAMP on a lane with chords, stopped: from the box under the playhead to the end", function()
        local M, L, lane, def = boot()
        fill(M, L, lane, { "I", "I", "I", "I", "I", "I", "I", "I" })
        L.activeTrack = L.LANE
        stopped(L)
        H.play(0.05)
        L:seekLane(4 * L.BAR_TICKS)            -- bar 5
        H.tap("DOWN")                          -- SMOOTH (JAZZ ii-V-I)
        H.eq(def:lengthOf(lane.state, lane, "JAZZ ii-V-I"), 1, "AUTO fits the 4 bars left")
        H.tap("B")
        H.eq(laneOf(M, L, lane), "1.1:C 5.1:Dm 6.1:G 7.1:C", "bars 1-4 as they were, ii V I I from bar 5")
        H.eq(lanePos(L), 1, "the playhead goes round to bar 1")
    end },

    { "STAMP running: pointing plays the progression in its lengths; FEEL long-short", function()
        local M, L, lane, def = boot()
        lane.state.bars = 8
        lane.state.length = 1
        lane.state.feel = "LONG-SHORT"
        L.activeTrack = L.LANE
        L.pass = 0; L:seek(0.05)
        H.play(0.05)
        H.hold("UP"); H.play(0.05); H.release("UP"); H.play(0.05)
        H.eq(lane.state.hover, "POP", "pointing")
        local pv = lane.state.preview
        H.truthy(pv and pv.lens, "the preview has the lengths")
        H.eq(pv.lens[1] .. " " .. pv.lens[2], (1.5 * L.BAR_TICKS) .. " " .. (0.5 * L.BAR_TICKS), "long then short")
        local start = pv.start
        H.eq(M.Theory:chordName((M.Harmony:overrideAt(start + L.BAR_TICKS))), "C", "C holds through bar 2's start")
        H.eq(M.Theory:chordName((M.Harmony:overrideAt(start + 1.6 * L.BAR_TICKS))), "G", "G is the short one")
        H.eq(#lane.events, 0, "nothing written")
        L:setPlaying(false); L:seekLane(0)
        lane.state.length = "AUTO"
        H.tap("B")
        H.eq(laneOf(M, L, lane), "1.1:C 4.1:G 5.1:Am 8.1:F", "AUTO 2 bars, long-short: 3 + 1")
        H.eq(lane.state.grid, 1, "GRID: bars")
        H.eq(lane.state.preview, nil, "after a stamp the lane plays what was written")
    end },

    { "CUSTOM: play chords, X saves to the first free slot as C1, which stamps like a standard", function()
        local M, L, lane, def = boot()
        local CP = require("src.customprogs")
        lane.state.bars = 4
        L.activeTrack = L.LANE
        stopped(L)
        H.play(0.05)
        H.tap("X")
        H.eq(lane.state.page, "CUSTOM", "CUSTOM")
        H.tap("B")                                            -- C
        H.play(0.05, { "RIGHT", "B" }); H.play(0.05)          -- G
        H.play(0.05, { "DOWN", "B" }); H.play(0.05)           -- Am
        H.play(0.05, { "LEFT", "B" }); H.play(0.05)           -- F
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "played onto the lane")
        H.tap("X")
        H.eq(lane.state.page, "SAVE", "X: SAVE")
        H.eq(lane.state.hover, "C1", "points at the first free slot")
        H.play(0.05)
        H.eq(table.concat({ def.VIEW.face.B, def.VIEW.face.Y, def.VIEW.face.X }, " "), "SAVE BACK SKIP", "the pads")
        H.eq(def.VIEW.dpad.UP, "C1 +", "the slots")
        H.tap("B")
        H.eq(#CP:get("C1"), 4, "saved: 4 chords")
        H.truthy(H.files["chordprogs.txt"], "written to chordprogs.txt")
        H.eq(lane.state.page, "STAMP", "back to STAMP")
        H.eq(lane.state.hover, "C1", "pointing at it")
        H.eq(lane.state.picked, "C1", "picked")
        H.play(0.05)
        H.eq(def.VIEW.dpad.UP .. " " .. def.VIEW.dpad.UP_RIGHT, "C1 C2 +", "C1 used, C2 free")
        CP.data = nil
        H.eq(#CP:get("C1"), 4, "read back from the file")
        lane.events = {}
        L:touch(lane)
        lane.state.bars = 8
        stopped(L)
        H.tap("B")
        H.eq(laneOf(M, L, lane), "1.1:C 3.1:G 5.1:Am 7.1:F", "C1 stamped, AUTO 2 bars each")
        M.Theory.rootIndex = 6                 -- F: a custom follows the key
        H.eq(M.Theory:chordName(def:progressionChords(lane.state, "C1")[2]), "C", "V in F")
    end },

    { "SAVE: a used slot needs B twice; Y goes back, X skips; a repeated progression saves one pass", function()
        local M, L, lane, def = boot()
        local CP = require("src.customprogs")
        CP:set("C1", { { dir = "UP", colour = "TRIAD" } })
        fill(M, L, lane, { "I", "V", "vi", "IV", "I", "V", "vi", "IV" })
        H.eq(#def:draft(lane), 4, "two passes of POP: one pass")
        lane.events[2].chord = M.Chords:recolour(lane.events[2].chord, "7TH")
        L:touch(lane)
        L.activeTrack = L.LANE
        custom(lane)
        stopped(L)
        H.play(0.05)
        H.tap("X")
        H.eq(lane.state.hover, "C2", "the first free slot")
        H.tap("Y")
        H.eq(lane.state.page, "CUSTOM", "Y: back to CUSTOM")
        H.tap("X"); H.tap("X")
        H.eq(lane.state.page, "STAMP", "X on SAVE: skip")
        H.falsy(CP:get("C2"), "nothing saved")
        H.tap("X"); H.tap("X")
        H.tap("UP")
        H.eq(lane.state.hover, "C1", "pointing at the used C1")
        H.tap("B")
        H.eq(#CP:get("C1"), 1, "B once: not replaced yet")
        H.tap("B")
        H.eq(#CP:get("C1"), 8, "B again: replaced (the 7th breaks the repeat: 8 chords)")
        H.eq(CP:get("C1")[2].colour, "7TH", "colours are kept")
    end },

    { "STAMP: an empty custom slot plays nothing, and B on it goes to CUSTOM", function()
        local M, L, lane, def = boot()
        L.activeTrack = L.LANE
        stopped(L)
        H.play(0.05)
        H.tap("A"); H.tap("A")
        H.tap("RIGHT")
        H.eq(lane.state.hover, "C3", "pointing at C3")
        H.eq(lane.state.preview, nil, "nothing to hear")
        H.eq(def:stampEffect(lane.state, lane, "C3"), "EMPTY: B MAKES ONE", "says so")
        H.tap("B")
        H.eq(lane.state.page, "CUSTOM", "B: CUSTOM, to make one")
        H.eq(#lane.events, 0, "nothing written")
    end },

    { "LENGTH and FEEL are track settings, saved with the song", function()
        local M, L, lane, def = boot()
        def:cycleSetting(lane.state, "LENGTH", 1)
        H.eq(lane.state.length, 0.5, "LENGTH: AUTO -> 1/2 BAR")
        def:cycleSetting(lane.state, "FEEL", 1)
        H.eq(lane.state.feel, "LONG-SHORT", "FEEL: EVEN -> LONG-SHORT")
        local text = M.Save.encode(M.Session.snapshot())
        lane.state.length, lane.state.feel = "AUTO", "EVEN"
        H.truthy(M.Session.restore(M.Save.decode(text)), "restored")
        lane = L:getLane()
        H.eq(lane.state.length, 0.5, "length restored")
        H.eq(lane.state.feel, "LONG-SHORT", "feel restored")
    end },

    { "fit glow and the lane's path", function()
        local M, L, lane, def = boot()
        H.eq(def:fitScores(lane.state, lane), nil, "an empty lane: no glow")
        fill(M, L, lane, { "I", "I", "V", "V" })
        def:setEvents(lane, lane.events)       -- repeats join: C (2 bars), G (2 bars)
        L.activeTrack = L.LANE
        stopped(L)
        L:seekLane(1 * L.BAR_TICKS)            -- bar 2, between C and G
        local fit = def:fitScores(lane.state, lane)
        H.eq(fit.UP_LEFT, "hi", "ii between I and V fits")
        H.eq(fit.LEFT, "hi", "IV between I and V fits")
        H.eq(fit.UP_RIGHT, "lo", "iii between I and V less so")
        local dirs, cur = def:lanePath(lane.state, lane)
        H.eq(table.concat(dirs, " "), "NEUTRAL RIGHT", "the path: C then G (repeats joined)")
        H.eq(cur, 1, "on C")
    end },

    { "chord names on the D-pad, bVI and bVII spelled with flats", function()
        local M, L, lane, def = boot()
        L.activeTrack = L.LANE
        custom(lane)
        H.play(0.05)
        H.eq(def.VIEW.dpad.UP, "Ab", "bVI in C is Ab")
        H.eq(def.VIEW.dpad.DOWN_LEFT, "Bb", "bVII is Bb")
        H.eq(def.VIEW.dpad.RIGHT, "G", "V is G")
        M.Theory.rootIndex = 6                 -- F
        H.play(0.05)
        H.eq(def.VIEW.dpad.LEFT, "Bb", "IV in F is Bb")
        H.eq(def.VIEW.dpad.UP, "Db", "bVI in F is Db")
        H.eq(def.VIEW.dpad.RIGHT, "C", "V in F is C")
        M.Theory.rootIndex = 3                 -- D
        H.play(0.05)
        H.eq(def.VIEW.dpad.RIGHT, "A", "V in D is A")
        H.eq(def.VIEW.dpad.DOWN, "Bm", "vi in D is Bm")
        def.DPAD_NAMES = false
        H.play(0.05)
        H.eq(def.VIEW.dpad.UP, "bVI", "CHORDS: D-PAD NUMERALS")
        M.Theory.rootIndex, M.Theory.scaleIndex = 10, 2     -- A minor
        H.play(0.05)
        H.eq(def.VIEW.dpad.NEUTRAL, "i", "Am is i in A minor")
        H.eq(def.VIEW.dpad.DOWN, "VI", "F is VI in A minor")
    end },

    { "every view and switch draws: ORBIT, GRID, CLASSIC; list open; long lanes", function()
        local M, L, lane, def = boot()
        local Chrome = require("src.ui.chrome")
        L.activeTrack = L.LANE
        for _, view in ipairs({ "ORBIT", "GRID", "CLASSIC" }) do
            Chrome:setMockOpt("CHVIEW", view)
            for _, bars in ipairs({ 2, 4, 8, 16 }) do
                lane.events = {}
                lane.state.bars = bars
                L:touch(lane)
                stopped(L)
                H.play(0.05)
                H.tap("X"); H.tap("UP"); H.play(0.05)
                H.tap("B"); H.play(0.05)
                H.hold("A"); H.play(0.05); H.release("A")
                L:setPlaying(true); H.hold("LEFT"); H.play(0.3); H.release("LEFT"); H.play(0.05)
                H.tap("X"); H.tap("R1"); H.tap("RIGHT"); H.play(0.1); H.tap("X")
                L:setPlaying(false)
            end
        end
        H.truthy(true, "drew without errors")
    end },

    { "running: Y clears the box playing, and each box reached while held", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        L.activeTrack = L.LANE
        L.pass = 0; L:seek(0.3)                -- in bar 1
        H.tap("Y")
        H.eq(laneOf(M, L, lane), "2.1:G 3.1:Am 4.1:F", "bar 1 cleared")
        L.pass = 0; L:seek(0.45)               -- near the end of bar 1
        H.hold("Y"); H.play(0.6); H.release("Y"); H.play(0.05)
        H.eq(laneOf(M, L, lane), "3.1:Am 4.1:F", "held into bar 2: cleared too")
    end },

    { "BARS: a longer lane repeats what is there, a shorter one drops the end", function()
        local M, L, lane, def = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        def:setBars(lane.state, lane, 8)
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F 5.1:C 6.1:G 7.1:Am 8.1:F", "repeated")
        def:setBars(lane.state, lane, 2)
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G", "cut")
        L:undo()
        H.eq(#lane.events, 8, "undo")
    end },
    { "FOLLOW stays plain with nothing to follow; recording with FOLLOW OFF over chords warns", function()
        local M, L, lane = boot()
        local Modes = require("src.modes")
        local bassDef, bassState, bass = M.Instruments:getTrackInstrument(3)
        local function followRow()
            for _, r in ipairs(M.Instruments:getSoundRows(bassDef, bassState, bass)) do
                if r.key == "FOLLOW" then return r.value .. (r.note and (" - " .. r.note) or "") end
            end
        end
        bassState.follow = true
        M.Instruments:swapTrackInstrument(2, "drums")          -- no Harp chords either
        H.eq(followRow(), "ON", "nothing set: the row just says ON (no warning on screen)")
        H.eq(M.Harmony:followChip(true), "FOLLOW", "and the chip just says FOLLOW")
        fill(M, L, lane, { "I", "V" })
        H.eq(followRow(), "ON", "chords on track C")
        H.eq(M.Harmony:followChip(true):sub(1, 7), "FOLLOW ", "chip names the chord")
        L.activeTrack = 3
        bassState.follow = false
        H.truthy(Modes:followWarning(), "FOLLOW OFF over chords: a warning")
        bassState.follow = true
        H.falsy(Modes:followWarning(), "FOLLOW ON: none")
    end },

    { "GRID: one box per unit; changing it moves no chords", function()
        local M, L, lane, def = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        lane.state.grid = 0.5
        H.eq(#def:cells(lane.state, lane), 8, "1/2 bar: 8 boxes in 4 bars")
        lane.state.grid = 3
        local cells = def:cells(lane.state, lane)
        H.eq(#cells, 2, "3 bars: 2 boxes (the last is short)")
        H.eq(#cells[1].starts, 3, "the first box holds C G Am")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G 3.1:Am 4.1:F", "nothing moved")
        L.activeTrack = L.LANE
        custom(lane)
        L:setPlaying(false); L:seekLane(0)
        H.tap("R1")
        H.eq(lanePos(L), 4, "R1 steps one 3-bar box")
        H.tap("R1")
        H.eq(lanePos(L), 1, "past the short last box: back to the start")
    end },

    { "holding Y from an empty box: what it clears later is still one undo", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV" })
        lane.events[1] = nil                                 -- box 1 empty: G Am F from bar 2
        table.remove(lane.events, 1)
        L:touch(lane)
        L.bars = 4
        L.undoStack = {}
        L.activeTrack = L.LANE
        L:resetPlayhead(); L.playing = true
        H.play(0.05)
        H.hold("Y")
        H.play(H.loopSeconds(L) * 0.6)                       -- into bar 3
        H.release("Y"); H.play(0.05)
        H.eq(laneOf(M, L, lane), "4.1:F", "G and Am cleared")
        H.eq(#L.undoStack, 1, "one undo entry for the hold")
        L:undo()
        H.eq(laneOf(M, L, lane), "2.1:G 3.1:Am 4.1:F", "undo brings both back")
    end },

    { "changing the loop length keeps the place in the lane", function()
        local M, L, lane = boot()
        fill(M, L, lane, { "I", "V", "vi", "IV", "ii", "V", "I", "iii" })
        L:setPlaying(false)
        L.bars = 2
        L.pass, L.tick = 1, 0.5 * L.BAR_TICKS                 -- lane bar 3.5 on a 2-bar loop
        L:syncPhase()
        L:toggleBars()
        H.near(L:lanePos() / L.BAR_TICKS, 2.5, "2 -> 4 bars: still bar 3.5")
        H.near(L.tick / L.BAR_TICKS, 2.5, "the playhead is in bars 3-4 (the copy)")
        L.pass, L.tick = 1, 2.5 * L.BAR_TICKS                 -- lane bar 7.5 on a 4-bar loop
        L:syncPhase()
        L:toggleBars()
        H.near(L:lanePos() / L.BAR_TICKS, 6.5, "4 -> 2 bars: still bar 7.5")
        L:undo()
        H.eq(L.bars, 4, "undo: 4 bars again")
        H.near(L:lanePos() / L.BAR_TICKS, 6.5, "and still bar 7.5")
    end },

    { "the clock page on track C leaves the hidden grid and swing alone", function()
        local M, L, lane = boot()
        L.activeTrack = L.LANE
        local grid, swing = lane.gridIndex, lane.swing
        H.hold("START")
        H.play(0.4)
        H.tap("A")
        H.hold("Y"); H.tap("UP"); H.release("Y")
        H.release("START"); H.play(0.1)
        H.eq(lane.gridIndex, grid, "grid unchanged")
        H.eq(lane.swing, swing, "swing unchanged")
    end },

    { "the Chord Track is retired: not in the catalogue; an old save's chords go to track C", function()
        local M, L, lane = boot()
        H.falsy(M.Instruments.byId.chords, "no Chord Track")
        local c = chord(M, "V")
        local ok = M.Session.restore({
            format = 1, bars = 4,
            tracks = {
                { instrumentId = "drums" },
                { instrumentId = "chords", events = {
                    { tick = 0, action = "B", chord = chord(M, "I"), takeId = 3 },
                    { tick = 1920, action = "B", chord = c, takeId = 9 } } },
                { instrumentId = "bass" }, { instrumentId = "pad" },
            },
        })
        H.truthy(ok, "restored")
        H.eq(L.tracks[2].instrumentId, "harp", "the slot gets its default")
        H.eq(#L.tracks[2].events, 0, "no notes left there")
        H.eq(lane.state.bars, 4, "track C as long as the loop they were written on")
        H.eq(laneOf(M, L, lane), "1.1:C 2.1:G", "its chords are on track C")
        H.truthy(L.currentTakeId >= 9, "new takes come after them")
        H.eq(M.Theory:chordName((M.Harmony:chordAt(1920, 0))), "G", "and they steer")
    end },

    { "live FX: the face ring shows which button mutes which track", function()
        local M, L = boot()
        local Chrome = require("src.ui.chrome")
        L.tracks[3].muted = true
        H.hold("R2"); H.play(0.1)
        H.eq(H.mode(), "FX", "live FX")
        local dpad, face, _, active = Chrome:getControlLabels(M.Instruments:getDefinition("drums"), {}, "FX")
        local name = function(s) return s .. " " .. L.tracks[s].shortName end
        H.eq(face.B .. " / " .. face.A .. " / " .. face.Y .. " / " .. face.X,
            name(1) .. " / " .. name(2) .. " / " .. name(3) .. " / " .. name(4), "each pad names its track")
        H.truthy(active.Y and not active.B, "activeMap marks the muted one")
        H.eq(dpad.UP .. " " .. dpad.DOWN .. " " .. dpad.LEFT .. " " .. dpad.RIGHT, "STUTTER SLOW FILTER CRUSH", "D-pad: the effects")
        H.tap("A")
        H.truthy(L.tracks[2].muted, "A mutes track 2")
        H.release("R2"); H.play(0.1)
    end },

    { "track C settings page: grouped sections and renders under PLATE and all looks", function()
        local M, L, lane, def = boot()
        local Chrome = require("src.ui.chrome")
        local rows = M.Instruments:getSoundRows(def, lane.state, lane)
        local secs = {}
        for i, r in ipairs(rows) do secs[i] = r.section end
        H.eq(table.concat(secs, " "), "LANE LANE PREVIEW PREVIEW CHORDS CHORDS STAMP STAMP", "grouped into LANE / PREVIEW / CHORDS / STAMP")
        L.activeTrack = L.LANE
        H.hold("SELECT"); H.play(0.3)
        H.eq(H.mode(), "TRACK", "on track C settings page")
        love.draw()
        H.release("SELECT"); H.play(0.1)
    end },
}
