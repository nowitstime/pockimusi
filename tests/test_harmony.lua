-- Harmony and chord-follow (Phase D): the current chord, and the bass
-- playing its degrees over it.
local H = require("helpers")

local function boot()
    local M = H.loadMain()
    M.Harmony = require("src.harmony")
    H.play(0.1)
    return M, M.Looper
end

local function chordEv(M, dir, tick, colour)
    local Harp = M.Instruments:getDefinition("harp")
    local c = M.Theory:getChordForDirection(dir, false, false, colour)
    return { tick = tick, len = 0, action = "B", semis = c.notes[1], vel = 0.8, chord = Harp:chordData(c) }
end

-- C - Am - F - G on track C, one chord per half bar (2 bars = 3840 ticks)
local function chordList(M)
    return { chordEv(M, "NEUTRAL", 0), chordEv(M, "DOWN", 960), chordEv(M, "LEFT", 1920), chordEv(M, "RIGHT", 2880) }
end
local function chordLoop(M, L)
    H.laneChords(chordList(M))
end

local function bassNote(tick, degree, extra)
    local ev = { tick = tick, len = 240, action = "B", degree = degree, octave = 0, semis = 0, vel = 0.85 }
    for k, v in pairs(extra or {}) do ev[k] = v end
    return ev
end

-- Pitches of the sustained voices started during one loop of playback, in order
local function playLoop(M, L)
    local started = {}
    local orig = M.Synth.noteOn
    M.Synth.noteOn = function(self, patch, semis, ...)
        if patch:find("^bass") then started[#started + 1] = semis end
        return orig(self, patch, semis, ...)
    end
    L:seek(0.999); L.lastClockTime = H.time
    H.play(L:getLoopDuration())
    M.Synth.noteOn = orig
    return table.concat(started, " ")
end

local function name(M, chord) return M.Theory:chordName(chord) end

return {
    -- ------------------------------------------------------------------
    -- D3: the current chord
    -- ------------------------------------------------------------------
    { "no chords anywhere: the tonic", function()
        local M, L = boot()
        local chord, from = M.Harmony:chordAt(500)
        H.eq(name(M, chord), "C", "I")
        H.eq(from, "tonic", "source")
        M.Theory.rootIndex, M.Theory.scaleIndex = 10, 2
        H.eq(name(M, M.Harmony:chordAt(0)), "Am", "follows the key")
    end },

    { "recorded chords: the latest at each position, wrapping before the first", function()
        local M, L = boot()
        chordLoop(M, L)
        local function at(tick) local c, from = M.Harmony:chordAt(tick); return name(M, c), from end
        H.eq(at(0), "C", "start")
        H.eq(at(700), "C", "between")
        H.eq(at(960), "Am", "on the change")
        H.eq(at(2500), "F", "third chord")
        H.eq(at(3700), "G", "last chord")
        H.eq(select(2, at(0)), "recorded", "source")
        H.laneChords({ chordEv(M, "DOWN", 960), chordEv(M, "RIGHT", 2880) })
        H.eq(at(100), "G", "before the first chord: the last one carries over")
    end },

    { "a chord played a touch late still counts on the beat", function()
        local M, L = boot()
        H.laneChords({ chordEv(M, "NEUTRAL", 30), chordEv(M, "DOWN", 1000) })
        H.eq(name(M, M.Harmony:chordAt(960)), "Am", "40 ticks late: new chord on the beat")
        H.eq(name(M, M.Harmony:chordAt(800)), "C", "but not a whole 1/8 early")
        H.eq(name(M, M.Harmony:chordAt(0)), "C", "same at the loop start")
    end },

    { "track C is the only source: a harp's recorded chords don't steer; muting doesn't matter", function()
        local M, L = boot()
        L.tracks[2].events = { chordEv(M, "LEFT", 0) }             -- the harp on track 2
        H.eq(M.Harmony:source(), nil, "a harp is never the source")
        H.eq(select(2, M.Harmony:chordAt(0)), "tonic", "so: the tonic")
        H.laneChords({ chordEv(M, "RIGHT", 0) })
        H.eq(M.Harmony:source(), L:getLane(), "track C is")
        L.tracks[2].muted = true
        H.eq(name(M, M.Harmony:chordAt(0)), "G", "track C's chord")
    end },

    { "a chord played live on the harp doesn't steer the others", function()
        local M, L = boot()
        H.tap("SELECT")                                 -- harp
        H.hold("LEFT"); H.tap("B"); H.release("LEFT")   -- play IV, not recording
        local chord, from = M.Harmony:chordAt(0)
        H.eq(name(M, chord), "C", "still the tonic")
        H.eq(from, "tonic", "source")
        chordLoop(M, L)
        H.eq(select(2, M.Harmony:chordAt(0)), "recorded", "track C's chords")
    end },

    { "clearing track C falls back; undo of a fresh session brings it back", function()
        local M, L = boot()
        chordLoop(M, L)
        H.eq(name(M, M.Harmony:chordAt(960)), "Am", "following")
        L:clearTrack(L.LANE)
        H.eq(select(2, M.Harmony:chordAt(960)), "tonic", "cleared")
        chordLoop(M, L)
        L:freshSession()
        H.eq(select(2, M.Harmony:chordAt(960)), "tonic", "fresh session")
        L:undo()
        H.eq(name(M, M.Harmony:chordAt(960)), "Am", "undo brings the chords back")
    end },

    { "a key change moves recorded chords, and the harp plays them in the new key", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[2].events = chordList(M)                          -- the harp's own recording
        M.Theory.rootIndex = 3                          -- D
        H.eq(name(M, M.Harmony:chordAt(960)), "Bm", "vi in D")
        local heard = {}
        local orig = M.Synth.trigger
        M.Synth.trigger = function(self, snd, semis, ...)
            if snd == "harp" then heard[#heard + 1] = semis end
            return orig(self, snd, semis, ...)
        end
        L:seek(0.999); L.lastClockTime = H.time
        H.play(L:getLoopDuration())
        H.eq(table.concat(heard, " "), "2 11 7 9", "roots D B G A (recorded as C A F G)")
    end },

    { "harp notes record their chord relative to the key", function()
        local M, L = boot()
        H.tap("SELECT"); H.tap("L2")
        H.hold("RIGHT"); H.tap("A"); H.release("RIGHT")
        H.tap("L2")
        local c = L.tracks[2].events[1].chord
        H.eq(c.root, 7, "root offset")
        H.eq(c.third .. " " .. c.fifth .. " " .. c.seventh, "4 7 10", "intervals")
        H.eq(c.key, 0, "recorded in C")
        H.eq(c.roman, "V", "numeral")
    end },

    -- ------------------------------------------------------------------
    -- D4: the bass follows
    -- ------------------------------------------------------------------
    { "a root-note bass line follows C - Am - F - G", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[3].events = { bassNote(0, 1), bassNote(960, 1), bassNote(1920, 1), bassNote(2880, 1) }
        H.eq(playLoop(M, L), "0 -3 5 -5", "C, A below, F, G below")
    end },

    { "thirds, fifths and the low fifth follow each chord too", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[3].events = { bassNote(0, 3), bassNote(960, 3), bassNote(1920, 5), bassNote(2880, -2) }
        H.eq(playLoop(M, L), "4 0 12 -10", "E, C, C, D")
    end },

    { "borrowed chords give their own root and third", function()
        local M, L = boot()
        H.laneChords({ chordEv(M, "DOWN_LEFT", 0), chordEv(M, "UP", 1920) })
        L.tracks[3].events = { bassNote(0, 1), bassNote(480, 3), bassNote(1920, 1), bassNote(2400, 3) }
        H.eq(playLoop(M, L), "-2 2 -4 0", "Bb, D, Ab, C")
    end },

    { "recording chords after the bass re-harmonises it; FOLLOW OFF plays what was recorded", function()
        local M, L = boot()
        L.tracks[3].events = { bassNote(0, 1), bassNote(960, 1, { semis = 0 }) }
        H.eq(playLoop(M, L), "0 0", "no chords: both on C")
        chordLoop(M, L)
        H.eq(playLoop(M, L), "0 -3", "chords added: the second note moves to A")
        L.tracks[3].state.follow = false
        H.eq(playLoop(M, L), "0 0", "follow off: as recorded")
    end },

    { "octave and the 7th colour carry through", function()
        local M, L = boot()
        H.laneChords({ chordEv(M, "RIGHT", 0, "7TH") })
        L.tracks[3].events = { bassNote(0, 7), bassNote(960, 1, { octave = 1 }) }
        H.eq(playLoop(M, L), "5 7", "F (b7 of G7), G an octave up from G below")
    end },

    { "live playing follows the chord at the playhead", function()
        local M, L = boot()
        chordLoop(M, L)
        H.tap("SELECT"); H.tap("SELECT")                -- bass
        L:setPlaying(false)
        local function press(phase)
            L:seek(phase)
            H.hold("B"); H.play(0.05)
            local v = M.Synth.sustainVoices[#M.Synth.sustainVoices]
            local semis = v.targetSemis
            H.release("B"); H.play(0.4)
            return semis
        end
        H.eq(press(0.30), -3, "over Am: A")
        H.eq(press(0.55), 5, "over F: F")
        H.eq(press(0.80), -5, "over G: G")
    end },

    { "a live note records the pitch heard, and its bends stay over its chord", function()
        local M, L = boot()
        chordLoop(M, L)
        H.tap("SELECT"); H.tap("SELECT")
        L:setPlaying(false); L:seek(0.30)               -- Am
        H.tap("L2")
        H.hold("B"); H.play(0.1)
        H.hold("UP"); H.play(0.2)                       -- degree 5 of Am = E
        local v = M.Synth.sustainVoices[#M.Synth.sustainVoices]
        H.eq(v.targetSemis, 4, "bend to E (fifth of Am)")
        H.release("UP", "B"); H.play(0.1); H.tap("L2")
        local ev = L.tracks[3].events[1]
        H.eq(ev.degree, 1, "degree stored")
        H.eq(ev.semis, -3, "heard pitch stored")
        H.eq(ev.bend[1].degree, 5, "bend degree")
        H.eq(ev.bend[1].semis, 4, "bend pitch")
    end },

    { "a held note keeps its pitch when the chord changes under it", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[3].events = { bassNote(0, 1, { len = 1800 }) }      -- held across C -> Am
        L:seek(0.999); L.lastClockTime = H.time
        H.play(L:getLoopDuration() * 0.4)                             -- now over Am
        local v = M.Synth.sustainVoices[1]
        H.truthy(v and not v.releasedAt, "still held")
        H.eq(v.targetSemis, 0, "still C")
    end },

    { "recorded bends replay over the note's chord", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[3].events = { bassNote(960, 1, { len = 600, bend = { { dt = 200, degree = 3, octave = 0, semis = 99 } } }) }
        L:seek(0.24); L.lastClockTime = H.time
        H.play(L:getLoopDuration() * 0.12)
        local v
        for _, voice in ipairs(M.Synth.sustainVoices) do       -- (the harp's plucks are voices too)
            if voice.track == L.tracks[3] then v = voice end
        end
        H.eq(v.targetSemis, 0, "third of Am = C (not the stored 99)")
    end },

    { "FOLLOW row toggles, saves and loads", function()
        local M, L = boot()
        local Bass = M.Instruments:getDefinition("bass")
        local st = L.tracks[3].state
        H.truthy(st.follow, "on by default")
        Bass:cycleSetting(st, "FOLLOW", 1)
        H.falsy(st.follow, "off")
        local data = M.Save.decode(M.Save.encode(M.Session.snapshot()))
        local M2, L2 = boot()
        M2.Session.restore(data)
        H.falsy(L2.tracks[3].state.follow, "restored off")
    end },

    { "with no harp at all the bass plays in the key, as before", function()
        local M, L = boot()
        M.Instruments:swapTrackInstrument(2, "drums")
        M.Theory.scaleIndex = 2
        L.tracks[3].events = { bassNote(0, 3), bassNote(960, 6), bassNote(1920, -2) }
        H.eq(playLoop(M, L), "3 8 -5", "C minor degrees")
    end },

    -- ------------------------------------------------------------------
    -- Bass upgrade: approach notes (L1 + R1) and live = playback timing
    -- ------------------------------------------------------------------
    { "nextChordAt: the change after a position, wrapping; the tonic with no chords", function()
        local M, L = boot()
        H.eq(name(M, M.Harmony:nextChordAt(500)), "C", "no chords: the tonic")
        chordLoop(M, L)
        H.eq(name(M, M.Harmony:nextChordAt(700)), "Am", "before Am")
        H.eq(name(M, M.Harmony:nextChordAt(960)), "F", "on the Am change: the one after")
        H.eq(name(M, M.Harmony:nextChordAt(3000)), "C", "after the last: wraps to the first")
    end },

    { "recorded approach notes lead into the next chord's root", function()
        local M, L = boot()
        chordLoop(M, L)
        L.tracks[3].events = {
            bassNote(840, 1, { len = 100, approach = "BELOW" }),     -- into Am: G#
            bassNote(1800, 1, { len = 100, approach = "ABOVE" }),    -- into F: F#
            bassNote(3720, 1, { len = 100, approach = "PUSH" }),     -- into C: C, early
        }
        H.eq(playLoop(M, L), "-4 6 0", "G# into A, F# into F, C pushed")
        L.tracks[3].state.follow = false
        H.eq(playLoop(M, L), "-1 1 0", "follow off: they lead home to the key's root")
    end },

    { "live: L1 + R1 plays an approach note, the D-pad picks from below, above or early", function()
        local M, L = boot()
        chordLoop(M, L)
        H.tap("SELECT"); H.tap("SELECT")                -- bass
        L:setPlaying(false)
        local Bass = M.Instruments:getDefinition("bass")
        local function press(phase, dir)
            L:seek(phase)
            H.hold("L1", "R1"); if dir then H.hold(dir) end
            H.play(0.05)
            H.hold("B"); H.play(0.05)
            local v = M.Synth.sustainVoices[#M.Synth.sustainVoices]
            local semis, armed = v.targetSemis, L.tracks[3].state.approach
            H.release("B", "L1", "R1"); if dir then H.release(dir) end
            H.play(0.4)
            return semis, armed
        end
        local s, armed = press(0.20)
        H.eq(s, -4, "before Am: G# (a half step below A)")
        H.eq(armed, "BELOW", "armed while both shoulders are down")
        H.eq((press(0.45, "UP")), 6, "before F, up: F# (a half step above F)")
        H.eq((press(0.70, "DOWN")), -5, "before G, down: G itself, early")
        H.eq(L.tracks[3].state.approach, nil, "shoulders up: back to degrees")
        H.eq(Bass.APPROACH_FOR.UP_LEFT, "ABOVE", "any up direction is from above")
    end },

    { "a live note just before a chord change sounds as it will on playback", function()
        local M, L = boot()
        chordLoop(M, L)
        H.tap("SELECT"); H.tap("SELECT")                -- bass
        L:setPlaying(false)
        -- tick ~831 snaps to the 1/16 at 840, where the Am at 960 already counts
        L:seek(831.4 / L:getLoopTicks())
        H.tap("L2")                                     -- record
        H.hold("B"); H.play(0.05)
        local live = M.Synth.sustainVoices[#M.Synth.sustainVoices].targetSemis
        H.release("B"); H.play(0.1); H.tap("L2")
        H.eq(live, -3, "live: A, the chord the note is recorded under")
        local ev = L.tracks[3].events[1]
        H.eq(ev.tick, 840, "recorded on the 1/16")
        H.eq(M.Instruments:getDefinition("bass"):pitchFor(L.tracks[3].state, ev.degree, ev.octave,
            (M.Harmony:chordAt(ev.tick))), live, "playback reads the same chord")
    end },
}
