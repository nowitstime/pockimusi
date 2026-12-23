-- Regressions from the code review: long notes, swing and the live press,
-- stutter stranding voices, the START double-tap panic, undoable 4 -> 2 bars,
-- deep copies, the undo cap, Harmony's cache, shared voice pools, and saves
-- that break restore.
local H = require("helpers")

local function startAt(L, phase)
    L:seek(phase)
    L.lastClockTime = H.time
end

local function firstOf(fired, kind)
    for _, f in ipairs(fired) do
        if f.kind == kind then return f end
    end
end

local function unreleased(S)
    local n = 0
    for _, v in ipairs(S.sustainVoices) do
        if v.alive and not v.releasedAt then n = n + 1 end
    end
    return n
end

return {
    -- ------------------------------------------------------------------
    -- Looper playback
    -- ------------------------------------------------------------------
    { "a note one tick shorter than the loop doesn't end the moment it starts", function()
        local M = H.fresh(); local L = M.Looper
        local loop = L:getLoopTicks()
        L.tracks[3].events = { { action = "B", tick = 960, len = loop - 1, vel = 0.8 } }
        startAt(L, 0)
        local fired = H.run(L, L:getLoopDuration() * 1.5)
        local on, off = firstOf(fired, "on"), firstOf(fired, "off")
        H.truthy(on and off, "on and off")
        H.truthy(off.phase > on.phase + 0.9 or off.phase < on.phase, "ends a loop later, not with its start")
    end },

    { "a note shorter than one frame still ends in that frame", function()
        local M = H.fresh(); local L = M.Looper
        L.tracks[3].events = { { action = "B", tick = 960, len = 2, vel = 0.8 } }
        startAt(L, 0)
        local fired = H.run(L, L:getLoopDuration() * 0.5)
        local on, off = firstOf(fired, "on"), firstOf(fired, "off")
        H.truthy(on and off, "on and off")
        H.eq(off.phase, on.phase, "same frame")
        H.eq(next(L.tracks[3].sounding), nil, "nothing left sounding")
    end },

    { "with swing, a press between the grid line and its swung time isn't played twice", function()
        for _, off in ipairs({ 0, 20, 37 }) do
            local M = H.fresh(); local L = M.Looper
            L.tracks[1].gridIndex = 3          -- 1/16
            L.tracks[1].swing = 0.66            -- odd 1/16s 38 ticks late
            startAt(L, (120 + off) / L:getLoopTicks())
            local ev = L:recordEvent(1, { action = "B", vel = 0.8 })
            H.truthy(ev.skipOnce, "counts as played (+" .. off .. ")")
            local fired = H.run(L, 0.3)
            H.eq(#fired, 0, "no second hit (+" .. off .. ")")
        end
    end },

    { "stutter over a held note leaves no voice ringing", function()
        local M = H.loadMain()
        local L, S = M.Looper, M.Synth
        L.tracks[3].events = { { action = "B", tick = 480, len = 1400, vel = 0.8, degree = 1, octave = 0, semis = 0 } }
        startAt(L, 0)
        H.play(0.6)                             -- the bass note starts on beat 2
        H.play(0.5, { "R2", "UP" })             -- beat repeat while it sounds
        H.play(3.0)
        H.eq(unreleased(S), 0, "every voice released")
    end },

    -- ------------------------------------------------------------------
    -- START double-tap: everything stops
    -- ------------------------------------------------------------------
    { "START double-tap silences every voice, sub-hit and held note", function()
        local M = H.loadMain()
        local S, L = M.Synth, M.Looper
        H.play(0.1)
        local v = S:noteOn("pad_warm", 0, 0.9, { track = L.tracks[4] })
        S:schedule(5.0, function() error("a sub-hit survived the panic") end)
        H.truthy(v and v.alive, "a voice is sounding")
        H.tap("START"); H.tap("START")
        H.eq(L.toastText, "PLAYHEAD RESET TO BAR 1.1 - ALL SOUND CLEARED", "reset")
        H.falsy(v.alive, "voice killed")
        H.eq(#S.sustainVoices, 0, "no sustained voices")
        H.eq(#S.scheduled, 0, "no pending sub-hits")
        H.truthy(L.playing, "playing again")
        H.play(6.0)                             -- the cancelled job never runs
    end },

    { "START double-tap while paused goes to bar 1.1 and stays paused", function()
        local M = H.loadMain()
        local L = M.Looper
        H.play(0.1)
        L:setPlaying(true)
        H.play(1.0)                             -- somewhere into the loop
        H.tap("START")                          -- pause
        H.falsy(L.playing, "paused")
        H.play(1.0)
        H.truthy(L.tick > 0, "the playhead is not at the top")
        H.tap("START"); H.tap("START")
        H.falsy(L.playing, "still paused after the double tap")
        H.eq(L.tick, 0, "at bar 1.1")
        H.eq(L.toastText, "PLAYHEAD AT BAR 1.1 - PAUSED", "toast")
        H.play(0.5)
        H.eq(L.tick, 0, "waits there")
        H.tap("START")
        H.truthy(L.playing, "one tap plays from the top")
        H.play(1.0)
        H.tap("START"); H.tap("START")       -- from playing: plays from the top, as before
        H.truthy(L.playing, "playing after a double tap from playing")
    end },

    { "START double-tap while paused in song mode waits at the top of the song", function()
        local M = H.loadMain()
        local L, Song = M.Looper, require("src.song")
        H.play(0.05)
        Song.data = { steps = { { slot = M.Session.patternSlot or "A", start = 0, len = L:getLoopTicks(),
                                  mutes = { false, false, false, false }, moves = {}, takes = {} } } }
        Song:setOn(true)
        H.truthy(Song:hasSong(), "a song")
        L:setPlaying(false)
        H.play(0.5)
        H.tap("START"); H.tap("START")
        H.falsy(L.playing, "still paused")
        H.eq(Song.stepIdx, 1, "at the song's first step")
        H.eq(L.toastText, "AT THE TOP OF THE SONG - PAUSED", "toast")
        H.play(0.5)
        H.tap("START")
        H.truthy(L.playing, "one tap plays the song")
    end },

    -- ------------------------------------------------------------------
    -- Loop length
    -- ------------------------------------------------------------------
    { "4 -> 2 bars can be undone", function()
        local M = H.fresh(); local L = M.Looper
        L:toggleBars()                           -- 4 bars
        L:beginRecordingTake()
        H.record(L, 1, "B", 0.10)                -- bar 1
        local cut = H.record(L, 1, "A", 0.70)    -- bar 3, ...
        cut.len = 0
        local long = H.record(L, 1, "X", 0.45)   -- ... and a note across the bar 2/3 line
        long.len = 960
        L:toggleBars()                           -- 2 bars
        H.eq(#L.tracks[1].events, 2, "bar 3 cut")
        H.eq(long.len, L:getLoopTicks() - long.tick, "the long note cut at the new end")
        L:beginRecordingTake()
        H.record(L, 1, "Y", 0.50)                -- a take since
        L:undo()                                 -- that take
        L:undo()                                 -- the loop length
        H.eq(L.bars, 4, "back to 4 bars")
        H.eq(#L.tracks[1].events, 3, "bar 3 back")
        local x
        for _, ev in ipairs(L.tracks[1].events) do if ev.action == "X" then x = ev end end
        H.eq(x.len, 960, "the long note's full length back")
    end },

    { "undoing 4 -> 2 bars keeps notes newer than the cut", function()
        local M = H.fresh(); local L = M.Looper
        L:toggleBars()
        L.tracks[1].events = { { action = "B", tick = 5000, len = 0, vel = 0.8, takeId = 0 } }
        L:toggleBars()
        -- an event from a later take with no undo entry of its own
        table.insert(L.tracks[1].events, { action = "A", tick = 100, len = 0, vel = 0.8, takeId = L.currentTakeId + 1 })
        L:undo()
        H.eq(#L.tracks[1].events, 2, "the saved note and the newer one")
    end },

    { "2 -> 4 bars gives the copies their own chord and keyframes, and skips held notes", function()
        local M = H.fresh(); local L = M.Looper
        L.tracks[2].events = {
            { action = "B", tick = 0, len = 0, vel = 0.8, chord = { root = 0, third = 4, fifth = 7 },
              bend = { { dt = 10, semis = 2 } } },
            { action = "A", tick = 100, len = 0, vel = 0.8, open = true },
        }
        L:toggleBars()
        local evs = L.tracks[2].events
        H.eq(#evs, 3, "one copy (the held note isn't copied)")
        local copy = evs[3]
        H.truthy(copy.chord ~= evs[1].chord and copy.bend ~= evs[1].bend, "own tables")
        copy.chord.root = 5
        H.eq(evs[1].chord.root, 0, "original untouched")
    end },

    -- ------------------------------------------------------------------
    -- Undo stack
    -- ------------------------------------------------------------------
    { "the undo stack keeps at most UNDO_LIMIT entries, newest kept", function()
        local M = H.fresh(); local L = M.Looper
        for i = 1, L.UNDO_LIMIT + 10 do L:pushUndo({ kind = "take", takeId = i, trackSlot = 1 }) end
        H.eq(#L.undoStack, L.UNDO_LIMIT, "capped")
        H.eq(L.undoStack[#L.undoStack].takeId, L.UNDO_LIMIT + 10, "newest kept")
    end },

    -- ------------------------------------------------------------------
    -- Harmony's cache
    -- ------------------------------------------------------------------
    { "Harmony sees an event change made in place once the track is touched", function()
        local M = H.fresh(); local L = M.Looper
        local Harmony = require("src.harmony")
        local chord = { root = 5, third = 4, fifth = 7 }
        local ev = { action = "B", tick = 0, len = 0, vel = 0.8, chord = chord, open = true }
        local lane = L:getLane()
        lane.events = { ev }
        H.eq(select(2, Harmony:chordAt(0)), "tonic", "a held chord doesn't count yet")
        ev.open = nil
        L:touch(lane)
        H.eq(Harmony:chordAt(0), chord, "counts once released")
    end },

    -- ------------------------------------------------------------------
    -- Voices shared by two tracks
    -- ------------------------------------------------------------------
    { "a track doesn't steal voices from another track on the same patch", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        S:initTrackFx()
        local loop, _, tune = S:createLoop(110, 4, function(a) return math.sin(a) end)
        S:createLoopPool("s_loop", loop, 2)
        S:definePatch("s", { loop = "s_loop", tune = tune, sustain = 0.5, xfade = 0.1, release = 0.2 })
        local a1 = S:noteOn("s", 0, 0.9, { track = L.tracks[1], voices = 2 })
        local a2 = S:noteOn("s", 2, 0.9, { track = L.tracks[1], voices = 2 })
        local b1 = S:noteOn("s", 4, 0.9, { track = L.tracks[2], voices = 2 })
        H.truthy(a1.alive and a2.alive and b1.alive, "track 1 keeps its notes; the pool grew")
        local a3 = S:noteOn("s", 5, 0.9, { track = L.tracks[1], voices = 2 })
        H.falsy(a1.alive, "track 1 over its count steals its own oldest")
        H.truthy(a2.alive and a3.alive and b1.alive, "the rest play on")
    end },

    -- ------------------------------------------------------------------
    -- Saves that break restore
    -- ------------------------------------------------------------------
    { "an error inside restore falls back to the older save instead of crashing", function()
        local M = H.loadMain()
        local Autosave, Session = require("src.autosave"), M.Session
        M.Looper.bpm = 101
        H.files["session_a.txt"] = "{seq=1,session=" .. M.Save.encode(Session.snapshot()) .. "}"
        M.Looper.bpm = 140
        H.files["session_b.txt"] = "{seq=2,session=" .. M.Save.encode(Session.snapshot()) .. "}"
        local restore, calls = Session.restore, 0
        Session.restore = function(data)
            calls = calls + 1
            if calls == 1 then
                restore(data)                    -- applies part of it ...
                error("boom")                    -- ... then breaks
            end
            return restore(data)
        end
        H.truthy(Autosave:load(), "restored")
        Session.restore = restore
        H.eq(M.Looper.bpm, 101, "the older save")
    end },

    { "if every save breaks restore, the session goes back to the clean start", function()
        local M = H.loadMain()
        local Autosave, Session = require("src.autosave"), M.Session
        local before = M.Looper.bpm            -- the boot state
        M.Looper.bpm = 150
        H.files["session_a.txt"] = "{seq=1,session=" .. M.Save.encode(Session.snapshot()) .. "}"
        M.Looper.bpm = before
        local restore = Session.restore
        local first = true
        Session.restore = function(data)
            if first then first = false; restore(data); error("boom") end
            return restore(data)
        end
        H.falsy(Autosave:load(), "nothing restored")
        Session.restore = restore
        H.eq(M.Looper.bpm, before, "boot state back")
        H.eq(M.Looper.toastText, "SAVE COULDN'T BE READ - FRESH SESSION", "message")
    end },

    { "restore drops events whose instrument fields are the wrong type", function()
        local M = H.loadMain()
        local data = M.Session.snapshot()
        data.tracks[2].instrumentId = "harp"
        data.tracks[2].events = {
            { action = "B", tick = 0, vel = 0.8, chord = { root = 0, third = 4, fifth = 7 } },   -- fine
            { action = "B", tick = 480, vel = 0.8, chord = { root = "C" } },                     -- bad chord
            { action = "B", tick = 960, vel = 0.8, degree = "two" },                             -- bad degree
            { action = "B", tick = 1440, vel = 0.8, chord = "Cmaj" },                            -- not a table
        }
        H.truthy(M.Session.restore(data), "restored")
        H.eq(#M.Looper.tracks[2].events, 1, "only the good event")
        H.play(5.0)                                -- and the loop plays without an error
    end },

    -- ------------------------------------------------------------------
    -- Code review pass 2 regressions
    -- ------------------------------------------------------------------
    { "Song:playFromTop fires beat-1 pattern events and at==0 take notes/moves", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        H.play(0.05)
        L.tracks[1].events = { { action = "B", tick = 0, len = 0, vel = 0.9 } }
        Patterns.flush()
        local fired = {}
        local orig = L.noteHandler
        L:setNoteHandler(function(kind, ev, track)
            if kind == "on" then fired[#fired + 1] = { track = track.slot, action = ev.action, at = ev.at, tick = ev.tick } end
            return orig(kind, ev, track)
        end)
        Song.data = {
            steps = {
                {
                    slot = M.Session.patternSlot or "A",
                    start = 0,
                    len = L:getLoopTicks(),
                    mutes = { false, false, false, false },
                    moves = { { at = 0, kind = "fade", gain = 0.5 } },
                    takes = { [3] = { { action = "B", tick = 0, at = 0, len = 240, vel = 0.9, semis = 0, degree = 1, octave = 0 } } },
                },
            },
        }
        H.truthy(Song:playFromTop(), "started")
        H.play(0.1)
        local sawPat, sawTake = false, false
        for _, f in ipairs(fired) do
            if f.track == 1 and f.tick == 0 and f.at == nil then sawPat = true end
            if f.track == 3 and f.at == 0 then sawTake = true end
        end
        H.truthy(sawPat, "beat-1 pattern event fired")
        H.truthy(sawTake, "at==0 song take note fired")
        H.near(M.Synth.fadeGain, 0.5, "at==0 fade move fired")
    end },

    { "pausing or muting silences sounding song take notes", function()
        local M = H.loadMain()
        local L, Song = M.Looper, require("src.song")
        H.play(0.05)
        Song.data = {
            steps = {
                {
                    slot = M.Session.patternSlot or "A",
                    start = 0,
                    len = L:getLoopTicks(),
                    mutes = { false, false, false, false },
                    moves = {},
                    takes = { [3] = { { action = "B", tick = 0, at = 0, len = 1920, vel = 0.9, semis = 0, degree = 1, octave = 0 } } },
                },
            },
        }
        Song:playFromTop()
        H.play(0.1)
        H.eq(#Song.sounding, 1, "take note sounding")
        L:toggleMute(3)
        H.eq(#Song.sounding, 0, "muting track 3 silenced its take note")

        L:toggleMute(3)
        Song:playFromTop()
        H.play(0.1)
        H.eq(#Song.sounding, 1, "take note sounding again")
        L:setPlaying(false)
        H.eq(#Song.sounding, 0, "pausing silenced all take notes")
    end },

    { "Song:startRecording from stopped with fadeGain < 1 preserves existing fade moves", function()
        local M = H.loadMain()
        local L, Song, S = M.Looper, require("src.song"), M.Synth
        H.play(0.05)
        Song.data = {
            steps = {
                {
                    slot = M.Session.patternSlot or "A",
                    start = 0,
                    len = L:getLoopTicks(),
                    mutes = { false, false, false, false },
                    moves = { { at = 240, kind = "fade", gain = 0.4 } },
                    takes = {},
                },
            },
        }
        S.fadeGain = 0.25
        Song:startRecording()
        H.play(0.5)
        H.falsy(Song.touched.fade, "fade was not falsely marked touched")
        H.eq(#Song.data.steps[1].moves, 1, "existing fade move preserved")
        Song:stop()
    end },

    { "Wobble OPEN flag and rate/open bend keyframes survive release and session restore", function()
        local M = H.loadMain()
        local L, Session = M.Looper, M.Session
        H.play(0.05)
        M.Instruments:swapTrackInstrument(3, "wobble")
        H.tap("SELECT"); H.tap("SELECT")
        H.tap("L2")                                -- latch record
        H.hold("L1", "R1", "B"); H.play(0.15)      -- start note with OPEN held
        H.release("L1", "R1"); H.hold("RIGHT"); H.play(0.15) -- bend to 1/16, open=false
        H.release("RIGHT", "B"); H.play(0.05)
        H.tap("L2")
        local ev = L.tracks[3].events[1]
        H.truthy(ev, "recorded wobble note")
        H.truthy(ev.wobbleOpen, "wobbleOpen survived release")
        H.eq(ev.open, nil, "looper runtime open cleared")
        local snap = Session.snapshot()
        H.truthy(Session.restore(snap), "restored")
        local rev = L.tracks[3].events[1]
        H.truthy(rev and rev.wobbleOpen, "wobbleOpen survived restore")
        H.truthy(rev.bend and #rev.bend >= 1, "bend keyframes survived restore")
        H.eq(rev.bend[1].rate, "1/16", "rate keyframe preserved")
        H.eq(rev.bend[1].open, false, "open keyframe preserved")
    end },

    { "Synth:applyFilter multiplies sourceTone with track TONE and noteOn clears stale sourceTone", function()
        local M = H.loadMain()
        local S, L = M.Synth, M.Looper
        S.fxSupported = true
        local lastFilter
        local fakeSrc = { setFilter = function(_, f) lastFilter = f end }
        local track = L.tracks[3]
        track.fx.on.tone = true
        track.fx.tone = 0.5                        -- tone factor = 1 - 0.5*0.97 = 0.515
        S.sourceTone[fakeSrc] = 0.5
        S:applyFilter(fakeSrc, track)
        H.truthy(lastFilter and lastFilter.highgain < 0.3, "sourceTone multiplied with track TONE")

        local v1 = S:noteOn("bass_neuro", 0, 0.9, { track = track })
        H.truthy(v1 and v1.loopSrc, "got loopSrc")
        S.sourceTone[v1.loopSrc] = 0.2
        v1:kill()
        local v2 = S:noteOn("bass_neuro", 0, 0.9, { track = track })
        H.eq(S.sourceTone[v2.loopSrc], nil, "reused loopSrc cleared stale sourceTone")
    end },

    { "Synth:ensureDrum finishes a half-built lazy drum instead of dropping it", function()
        local M = H.fresh()
        local S = M.Synth
        S:init()
        S:startPregen()
        local target = S.lazyOrder[1]
        H.truthy(target, "has a lazy drum")
        -- step once with 0 budget so the coroutine starts building `target` and yields mid-buffer
        S:stepPregen(0)
        H.eq(S.drumBuilding, target, "drum is mid-build")
        local v = S:trigger(target, 0, 0.9, 1.0, nil, 1.0, M.Looper.tracks[1])
        H.truthy(v, "trigger finished the half-built drum instead of dropping it")
        S:stopPregen()
    end },

    { "Lane closes the progression list on track switch and ignores unowned X release", function()
        local M = H.loadMain()
        local L = M.Looper
        H.play(0.05)
        -- Go to Track C (5 = LANE)
        for _ = 1, 4 do H.tap("SELECT") end
        H.eq(L.activeTrack, L.LANE, "on Track C")
        H.play(0.05)                               -- the STAMP page is open
        H.hold("UP"); H.play(0.05)                 -- hover a progression
        local st = L.tracks[L.LANE].state
        H.truthy(st.wheelOpen and st.preview, "wheel open with preview")
        H.tap("SELECT")                            -- leave Track C while X still held
        H.falsy(st.wheelOpen, "wheel closed on track switch")
        H.eq(st.preview, nil, "preview cleared on track switch")
        H.release("UP"); H.play(0.05)
        -- Return to Track C, open Transport page, press X there, release START then X: must not stamp
        for _ = 1, 4 do H.tap("SELECT") end
        local before = #L.tracks[L.LANE].events
        H.hold("START"); H.play(0.3)               -- enter TRANSPORT page
        H.hold("X"); H.play(0.05)                  -- press X while Transport blocks Track C
        H.release("START"); H.play(0.05)
        H.release("X"); H.play(0.05)
        H.eq(#L.tracks[L.LANE].events, before, "unowned X release did not stamp")
    end },

    { "holding L2+R2 combo while record is latched keeps recLatched on", function()
        local M = H.loadMain()
        H.play(0.05)
        H.tap("L2")
        H.truthy(M.Input.recLatched, "record latched")
        H.hold("L2", "R2"); H.play(0.4)
        H.release("R2", "L2"); H.play(0.05)
        H.truthy(M.Input.recLatched, "still latched after L2+R2 combo")
    end },

    { "1/4 grid early press in a 2-bar loop does not double-trigger", function()
        local M = H.fresh(); local L = M.Looper
        L.tracks[1].gridIndex = 1                  -- 1/4 (480 ticks)
        local loop = L:getLoopTicks()              -- 3840 (2 bars)
        startAt(L, (480 - 220) / loop)             -- 220 ticks before beat 2 (> 5% of 3840)
        local ev = L:recordEvent(1, { action = "B", vel = 0.8 })
        H.truthy(ev.skipOnce, "skipOnce set for 220-tick forward snap")
        local fired = H.run(L, 0.5)
        H.eq(#fired, 0, "no immediate double-trigger")
    end },

    { "Patterns.summary handles missing track slots without sparse holes", function()
        local M = H.loadMain()
        local Patterns = require("src.patterns")
        local snap = M.Session.snapshot()
        snap.tracks[2] = nil
        H.files["pattern_b.txt"] = "{seq=1,saved=1,session=" .. M.Save.encode(snap) .. "}"
        local sum = Patterns.summary("B")
        H.truthy(sum and not sum.empty, "summary built")
        local joined = table.concat(sum.instruments, " / ")
        H.truthy(#joined > 0, "dense table.concat succeeded")
    end },

    -- ------------------------------------------------------------------
    -- Deep-dive audit regressions
    -- ------------------------------------------------------------------
    { "Song playback does not bake temporary song mutes into pattern files on disk", function()
        local M = H.loadMain()
        local L, Song, Patterns, Autosave = M.Looper, require("src.song"), require("src.patterns"), require("src.autosave")
        L.tracks[1].muted = false
        Patterns.save("A")
        local beforeA = Patterns.read("A")
        H.falsy(beforeA.session.tracks[1].muted, "pattern A starts unmuted on disk")

        Song.data = {
            steps = {
                { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { true, false, false, false }, moves = {}, takes = {} },
            },
            atEnd = "LOOP",
        }
        H.truthy(Song:playFromTop(), "song playing")
        H.truthy(L.tracks[1].muted, "step 1 muted track 1 in RAM")
        Autosave:saveNow()
        Song:refreshSummaries()
        local afterA = Patterns.read("A")
        H.falsy(afterA.session.tracks[1].muted, "pattern A on disk stays unmuted during song playback")
    end },

    { "an edit made while the song plays is kept in its pattern, without the song's mutes", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        local Autosave = require("src.autosave")
        L.tracks[1].muted, L.tracks[2].muted = false, true
        Patterns.save("A"); Patterns.save("B"); Patterns.goTo("A")
        local function step(slot, mutes)
            return { slot = slot, start = 0, len = L:getLoopTicks(), mutes = mutes, moves = {}, takes = {} }
        end
        Song.data = { atEnd = "STOP", steps = { step("A", { true, false, false, false }),
                                                step("B", { false, false, true, false }) } }
        H.truthy(Song:playFromTop(), "song playing")
        L.tracks[3].events = { { action = "B", tick = 0, len = 120, vel = 0.8 } }
        L:touch(L.tracks[3])
        Autosave:saveNow()
        local a = Patterns.read("A").session.tracks
        H.eq(#a[3].events, 1, "the autosave writes the edit into the slot")
        H.falsy(a[1].muted, "not the song's mute")
        H.truthy(a[2].muted, "the pattern's own mute stays")
        H.truthy(L.tracks[1].muted and not L.tracks[2].muted, "the song's mutes still play")

        L.tracks[4].events = { { action = "B", tick = 240, len = 120, vel = 0.8 } }
        L:touch(L.tracks[4])
        Song:nextStep(L:getLoopTicks())
        a = Patterns.read("A").session.tracks
        H.eq(#a[4].events, 1, "and so does the switch to the next step")
        H.falsy(a[1].muted, "still without the song's mute")
        H.truthy(a[2].muted, "still with its own")
        Song:refreshSummaries()
        local b = Patterns.read("B").session.tracks
        H.falsy(b[3].muted, "B keeps its own mutes too")
        Song:stop()
    end },

    { "Song looped overdub clears m.fresh when leaving a step", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        Patterns.save("A")
        Song.data = {
            steps = {
                { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
            },
            atEnd = "LOOP",
        }
        Song:playFromTop()
        Song:rolling(true)
        Song:recordMove({ kind = "fade", gain = 0.4 })
        H.truthy(Song.data.steps[1].moves[1].fresh, "move starts fresh on pass 1")
        Song:nextStep(L:getLoopTicks())
        H.falsy(Song.data.steps[1].moves[1].fresh, "fresh cleared on loop wrap")
        Song:stop()
    end },

    { "V2Voice one-shot patches expire cleanly and forward opts.voices as voiceBudget", function()
        local M = H.fresh()
        local S = M.Synth
        local BW = require("src.synth.backend_web")
        local emitted = {}
        S:setBackend(BW, BW.name)
        BW:init(S, { emit = function(line) emitted[#emitted + 1] = line end })
        for _ = 1, 20 do
            S:noteOn("harp", 0, 0.8, { track = M.Looper.tracks[4], voices = 6 })
        end
        H.eq(#BW._voices, 20, "20 one-shot voices created")
        BW:_flush()
        H.truthy(emitted[#emitted]:find(",6,4,", 1, true), "opts.voices forwarded as voiceBudget=6")
        for _ = 1, 200 do
            BW:update(S, 0.02)
        end
        H.eq(#BW._voices, 0, "all one-shot voices reaped with zero leak")
    end },

    { "Breaks:updateVisuals handles unknown breakId and noteOn avoids +1 tick drift", function()
        local M = H.fresh()
        local L = M.Looper
        local Breaks = require("src.instruments.breaks")
        local state = Breaks:newState()
        local trk = L.tracks[1]
        state.breakId = "nonexistent_break_id"
        local ev = { action = "B", mode = "play", slice = 1, speed = 1 }
        Breaks:noteOn(ev, state, trk, false)
        state.seg = { ev = ev }
        Breaks:updateVisuals(0.016, state, false, true)
        H.truthy(state.viewPos ~= nil, "viewPos computed without Library.ORDER crash")
        H.eq(state.segs[ev].u, 0.0, "no +1 tick drift baked into entry.u on lead == 0")
    end },

    { "Wobble:applyTone on v2 preserves CLOSED floor and non-mix track FX stay on at 0.0", function()
        local M = H.fresh()
        local S, L = M.Synth, M.Looper
        local BW = require("src.synth.backend_web")
        local Wobble = require("src.instruments.wobble")
        S:setBackend(BW, BW.name)
        BW:init(S, { emit = function() end })
        local v = S:noteOn("bass_saw", 0, 0.8, { track = L.tracks[2], bright = 0.5 })
        Wobble:applyTone(v, L.tracks[2], Wobble.FLOOR)
        H.near(v.bright, Wobble.FLOOR, "v2 CLOSED floor not clobbered by setFilterTone", 1e-5)

        L:setTrackFxSlot(1, "X", "radio")
        L.tracks[1].fx.on.radio = true
        L.tracks[1].fx.radio = 0.05
        L:adjustTrackFx(1, "radio", -0.10)
        H.eq(L.tracks[1].fx.radio, 0.0, "radio tuning clamped to 0.0")
        H.truthy(L.tracks[1].fx.on.radio, "non-mix pedal radio stays ON at 0.0")
    end },

    { "Chrome:fitText trims multi-byte UTF-8 safely without splitting continuation bytes", function()
        local M = H.loadMain()
        local Chrome = require("src.ui.chrome")
        local fakeFont = { getWidth = function(_, s) return #s * 6 end }
        local out = Chrome:fitText("DRUMS · BASS · LEAD · PAD", fakeFont, 54)
        -- Every byte sequence must be valid UTF-8 (no dangling lead byte 0xC2 before "..")
        H.falsy(out:find("\194%.%."), "did not split 2-byte middle-dot UTF-8 glyph")
        H.truthy(out:sub(-2) == "..", "ellipsized cleanly")
        -- Leading multi-byte UTF-8 glyph truncated below its own width must not leave a lone lead byte
        local lead = Chrome:fitText("·AB", fakeFont, 18)
        H.eq(lead, "..", "leading multi-byte glyph truncated cleanly to '..'")
    end },

    { "forward-quantized held note does not wrap to full-loop length on Session.snapshot", function()
        local M = H.loadMain()
        local L = M.Looper
        local loop = L:getLoopTicks()
        L.tick = 400
        L.tracks[2].events = {
            { action = "B", tick = 480, open = true, skipOnce = true, vel = 0.8, semis = 0 },
        }
        local snap = M.Session.snapshot()
        H.eq(snap.tracks[2].events[1].len, 1, "forward-snapped open note clamps to 1 tick instead of loop-80")
    end },

    { "Session.restore deduplicates partial fx.slots and Slide:scaleNotes deduplicates octave roots", function()
        local M = H.loadMain()
        local snap = M.Session.snapshot()
        snap.tracks[1].fx.slots = { X = "drive" }
        H.truthy(M.Session.restore(snap), "restored partial fx.slots")
        local seen = {}
        for _, btn in ipairs(M.Looper.FX_BUTTON_ORDER) do
            local id = M.Looper.tracks[1].fx.slots[btn]
            H.falsy(seen[id], "unique FX slot for " .. btn)
            seen[id] = true
        end

        local Slide = require("src.instruments.slide")
        local notes = Slide:scaleNotes(Slide:newState())
        for i = 2, #notes do
            H.truthy(notes[i] > notes[i - 1], "Slide:scaleNotes strictly increasing (no duplicate octave roots)")
        end
    end },

    { "Lane.chordEvents cache invalidates on touch and Lane:write lights CHORDS FOUND star", function()
        local M = H.loadMain()
        local L, Lane = M.Looper, require("src.instruments.lane")
        local St = require("src.stats")
        local lane = L:getLane()
        H.falsy(St:isFound("CHORDS"), "CHORDS starts unfound")
        local a = Lane.chordEvents(lane)
        H.eq(#a, 0, "empty lane")
        Lane:write(lane, { root = 0, third = 4, fifth = 7, name = "C" }, 0, 480, "B")
        local b = Lane.chordEvents(lane)
        H.eq(#b, 1, "cache invalidated after Lane:write")
        H.truthy(St:isFound("CHORDS"), "Track C write lights CHORDS FOUND star")
        H.truthy((St.data.notesBy.lane or 0) >= 1, "Track C write counts in notesBy.lane")
    end },

    { "Looper:resetPlayhead forces v2 syncState resync while playing", function()
        local M = H.fresh()
        local S, L = M.Synth, M.Looper
        local syncs = 0
        S:setBackend({ name = "stub", syncMix = function() syncs = syncs + 1 end }, "stub")
        L.playing = true
        S:syncState(L)
        local before = syncs
        S:syncState(L)
        H.eq(syncs, before, "unchanged state skips syncMix")
        L:resetPlayhead()
        S:syncState(L)
        H.eq(syncs, before + 1, "resetPlayhead invalidates sync cache while playing")
    end },

    { "Pad:updateVoices skips redundant setTone calls when bright and move are unchanged", function()
        local M = H.fresh()
        local Pad = require("src.instruments.pad")
        local state = Pad:newState()
        state.follow = false
        local calls = 0
        local fakeVoice = {
            setTone = function() calls = calls + 1 end,
            isSounding = function() return true end,
        }
        state.live.B = { ev = { action = "B" }, voices = { fakeVoice }, chord = {} }
        Pad:updateVoices(0.016, state, M.Looper.tracks[4])
        Pad:updateVoices(0.016, state, M.Looper.tracks[4])
        Pad:updateVoices(0.016, state, M.Looper.tracks[4])
        H.eq(calls, 1, "setTone only called once while bright/move stay steady")
        state.bright = 0.9
        Pad:updateVoices(0.016, state, M.Looper.tracks[4])
        H.eq(calls, 2, "setTone called again once bright changes")
    end },

    -- ------------------------------------------------------------------
    -- Comprehensive bug review (C4, C5, H1-H6, H10-H14)
    -- ------------------------------------------------------------------
    { "C4: Song END (AT THE END: STOP) does not fire beat-1 notes after stopping the clock", function()
        local M = H.loadMain()
        local L, S, Song, Patterns = M.Looper, M.Synth, require("src.song"), require("src.patterns")
        H.play(0.05)
        L.tracks[3].events = {
            { action = "B", tick = 0, len = 1440, vel = 0.9, semis = 0, degree = 1, octave = 0 },
        }
        Patterns.save("A")
        Song:setOn(true)
        Song.data = {
            atEnd = "STOP",
            steps = {
                { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
            },
        }
        local postStopOns = 0
        local origHandler = L.noteHandler
        L:setNoteHandler(function(kind, ev, track)
            if kind == "on" and not L.playing then postStopOns = postStopOns + 1 end
            return origHandler(kind, ev, track)
        end)
        H.truthy(Song:playFromTop(), "song started")
        H.play(L:getLoopDuration() + 0.25)
        H.falsy(Song.playing, "song stopped at end")
        H.falsy(L.playing, "looper stopped at song end")
        H.eq(postStopOns, 0, "no beat-1 note fired after clock stopped")
        H.eq(unreleased(S), 0, "no sustained beat-1 voice left droning")
    end },

    { "C5: Strum plucked recordings (len==0) self-release when switched to a sustaining patch", function()
        local M = H.loadMain()
        local L, S = M.Looper, M.Synth
        H.play(0.05)
        M.Instruments:swapTrackInstrument(4, "strum")
        local trk = L.tracks[4]
        trk.state.patch = "pad_strings"
        trk.events = {
            { action = "R1", tick = 480, len = 0, vel = 0.85, strum = 0.03, semis = 0, degree = 1, octave = 0 },
        }
        startAt(L, 0)
        H.play(L:getLoopDuration() * 2.5)
        L:setPlaying(false)
        H.play(3.0)
        H.eq(unreleased(S), 0, "plucked Strum on sustaining patch released every voice")
    end },

    { "H1: Song stop/end restores pattern own mutes and autosave never bakes song mutes into session", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        local Autosave, Save = require("src.autosave"), M.Save
        L.tracks[1].muted, L.tracks[2].muted = false, true
        Patterns.save("A")
        Song:setOn(true)
        Song.data = {
            atEnd = "STOP",
            steps = {
                { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { true, false, false, false }, moves = {}, takes = {} },
            },
        }
        H.truthy(Song:playFromTop(), "song playing")
        H.truthy(L.tracks[1].muted and not L.tracks[2].muted, "song mutes applied live")
        Autosave:saveNow()
        -- Inspect the written session file: must carry pattern's own mutes, not song mutes
        local raw = H.files["session_b.txt"] or H.files["session_a.txt"]
        local dec = Save.decode(raw)
        H.falsy(dec.session.tracks[1].muted, "session file keeps track 1 unmuted")
        H.truthy(dec.session.tracks[2].muted, "session file keeps track 2 muted")
        -- Song:stop() restores own mutes back onto tracks
        Song:stop()
        H.falsy(L.tracks[1].muted, "track 1 mute restored on Song:stop")
        H.truthy(L.tracks[2].muted, "track 2 mute restored on Song:stop")
        Patterns.flush()
        local pat = Patterns.read("A")
        H.falsy(pat.session.tracks[1].muted, "pattern_a.txt still unmuted after stop + flush")
        H.truthy(pat.session.tracks[2].muted, "pattern_a.txt still muted on track 2 after stop + flush")
    end },

    { "H2: Song take preserves loop tick and does not fire immediate off on len==0", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        Patterns.save("A")
        Song:setOn(true)
        Song.data = {
            atEnd = "STOP",
            steps = {
                { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
            },
        }
        H.truthy(Song:playFromTop(), "playing")
        Song:rolling(true)
        L.tick = 480
        Song.stepPos = 480
        local captured = Song:captureNote(1, { action = "B", vel = 0.8 })
        H.eq(captured.tick, 480, "captureNote preserves snapped loop tick instead of 0")
        Song:rolling(false)

        local events = {}
        local orig = L.noteHandler
        L:setNoteHandler(function(kind, ev, track)
            if track.slot == 4 then events[#events + 1] = { kind = kind, tick = ev.tick } end
            return orig(kind, ev, track)
        end)
        Song.data.steps[1].takes = {
            [4] = { { action = "B", at = 480, tick = 0, len = 0, vel = 0.8, degree = 1, octave = 0 } },
        }
        Song:playFromTop()
        H.play(0.05)
        Song:advance(600)
        H.eq(#events, 1, "one-shot take fired 'on' without immediate 'off'")
        H.eq(events[1].kind, "on", "kind is on")
        H.eq(events[1].tick, 480, "playback sets ev.tick from step.start + ev.at")
        Song:stop()
    end },

    { "H3: Corrupt pattern in Song does not blank the loop or overwrite the slot", function()
        local M = H.loadMain()
        local L, Song, Patterns = M.Looper, require("src.song"), require("src.patterns")
        L.tracks[1].events = { { action = "B", tick = 0, len = 0, vel = 0.9 } }
        Patterns.save("A")
        H.files["pattern_b.txt"] = "corrupt{("
        Song:setOn(true)
        Song.data = {
            atEnd = "STOP",
            steps = {
                { slot = "B", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
            },
        }
        H.falsy(Song:playFromTop(), "playFromTop rejects corrupt step 1")
        H.eq(M.Session.patternSlot, "A", "stayed on A")
        H.eq(#L.tracks[1].events, 1, "loop notes preserved")
        H.eq(H.files["pattern_b.txt"], "corrupt{(", "corrupt file not overwritten with blank")

        Song.data.steps = {
            { slot = "A", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
            { slot = "B", start = 0, len = L:getLoopTicks(), mutes = { false, false, false, false }, moves = {}, takes = {} },
        }
        H.truthy(Song:playFromTop(), "started on valid A")
        Song:nextStep(L:getLoopTicks())
        H.falsy(Song.playing, "nextStep stops safely on corrupt B")
        H.eq(M.Session.patternSlot, "A", "did not switch onto corrupt B")
        H.eq(H.files["pattern_b.txt"], "corrupt{(", "corrupt B file left untouched")
    end },

    { "H5: Offline WAV export tail mode never triggers live Looper.silenceHook or leaks _syncCache", function()
        local M = H.loadMain()
        local WavExport = require("src.export.wav")
        if not WavExport.isAvailable() then return end
        local L, S = M.Looper, M.Synth
        local hookCalls = 0
        local origHook = L.silenceHook
        L:setSilenceHook(function() hookCalls = hookCalls + 1 end)
        S._syncCache = nil
        local snap = M.Session.snapshot()
        local job, err = WavExport.startLoopExport(snap, { mode = "tail", tailMaxSec = 0.25, filePath = "exports/h5_test.wav" })
        H.truthy(job, "export started: " .. tostring(err))
        while job:isRunning() do job:step(1.0) end
        H.eq(job.state, "done", "export finished")
        H.eq(hookCalls, 0, "live Looper.silenceHook never invoked during offline WAV tail export")
        H.eq(S._syncCache, nil, "nil-valued live Synth._syncCache stayed nil")
        L:setSilenceHook(origHook)
    end },

    { "H6: FileWriter fallback reports write errors, Patterns clears lastWritten, Autosave retries", function()
        local M = H.loadMain()
        local FW = require("src.filewriter")
        local Patterns = require("src.patterns")
        local Autosave = require("src.autosave")

        -- 1. FileWriter:_fallBack reports real fs.write failure instead of cb(true)
        local origWrite = love.filesystem.write
        love.filesystem.write = function() return false, "disk full" end
        FW.async = true
        FW.pending = { ["fail.txt"] = { id = 1, text = "abc" } }
        local gotOk, gotErr
        FW.callbacks = { [1] = { fn = function(ok, err) gotOk, gotErr = ok, err end, name = "fail.txt" } }
        FW.outstanding = 1
        FW:_fallBack()
        love.filesystem.write = origWrite
        H.falsy(gotOk, "_fallBack passed ok=false on fs.write failure")
        H.eq(gotErr, "disk full", "_fallBack passed real error message")

        -- 2. Patterns.flush clears lastWritten[slot] when async callback reports failure
        local origFwWrite = FW.write
        local capturedCbs = {}
        FW.write = function(_, name, _, cb) capturedCbs[name] = cb; return true end
        Patterns.lastWritten["A"] = nil
        H.truthy(Patterns.flush(), "flush queued")
        H.truthy(Patterns.lastWritten["A"] ~= nil, "lastWritten cached while queued")
        H.truthy(capturedCbs["pattern_a.txt"], "Patterns passed completion callback")
        capturedCbs["pattern_a.txt"](false, "io error")
        H.eq(Patterns.lastWritten["A"], nil, "lastWritten cleared on async write failure")

        -- 3. Autosave sets touched=true on async failure so idle autosave retries
        Autosave.lastText = nil
        Autosave.touched = false
        capturedCbs = {}
        Autosave:saveNow()
        local sessCb = capturedCbs["session_a.txt"] or capturedCbs["session_b.txt"]
        H.truthy(sessCb, "Autosave passed completion callback")
        sessCb(false, "io error")
        H.truthy(Autosave.touched, "Autosave re-armed touched=true for idle retry")
        FW.write = origFwWrite
    end },

    { "H10/H11/H12: Offline backend isolates _customSent, noteOn preserves preset release, V2Voice:damp tightens releasing voice", function()
        local M = H.fresh()
        local S, L = M.Synth, M.Looper
        local BN = require("src.synth.backend_native")
        local BW = require("src.synth.backend_web")

        -- H10: newOfflineBackend does not share live _customSent
        if BN.isAvailable() then
            BN._customSent = { [1] = { 1, 2, 3 } }
            local off = BN.newOfflineBackend(42)
            H.truthy(off, "created offline backend")
            H.truthy(off._customSent ~= BN._customSent, "offline backend has isolated _customSent table")
            BN._customSent = nil
        end

        -- H11 & H12: BackendWeb noteOn sends -1 for release when opts.release omitted,
        -- and V2Voice:damp() tightens an already-releasing long voice
        local emitted = {}
        S:setBackend(BW, BW.name)
        BW:init(S, { emit = function(line) emitted[#emitted + 1] = line end })
        local vCustom = S:noteOn("custom_1", 0, 0.8, { track = L.tracks[1] })
        BW:_flush()
        -- N,<at>,<vid>,<trk>,<patch>,<semis>,<vel>,<atk>,<rel>,... -> atk=-1, rel=-1
        H.truthy(emitted[#emitted]:find(",-1,-1,", 1, true), "custom_1 omits patch.release so C SHAPE release applies")
        vCustom:kill()

        emitted = {}
        local vPad = S:noteOn("pad_warm", 0, 0.8, { track = L.tracks[4] })
        BW:_flush()
        vPad:noteOff()
        BW:_flush()
        H.truthy(vPad.released, "pad_warm released")
        emitted = {}
        vPad:damp(0.04)
        BW:_flush()
        H.eq(#emitted, 1, "damp on already-releasing voice emits shortened noteOff")
        H.near(vPad.releaseTime, 0.04, "visual releaseTime tightened to 0.04s")
    end },

    { "H13/H14: Breaks mid-segment mute fires zero future hits and roll lead==0 does not double-trigger", function()
        local M = H.fresh()
        local L, S = M.Looper, M.Synth
        local Breaks = require("src.instruments.breaks")
        local state = Breaks:newState()
        local trk = L.tracks[1]
        local fired = {}
        local origTrigger = S.trigger
        S.trigger = function(_, sound, ...) fired[#fired + 1] = sound; return true end

        -- H13: mid-segment mute must NOT dump future drum hits up to offT
        L.playing = true
        L.tick = 100
        L.frameTicks = 16
        local ev = { action = "B", tick = 0, len = 1920, mode = "play", slice = 1, speed = 1 }
        Breaks:noteOn(ev, state, trk, true)
        fired = {}
        Breaks:noteOff(ev, state, trk, true) -- silenced at tick 100 while offT is 1920
        H.eq(#fired, 0, "mid-segment Breaks:noteOff fires zero future drum hits")

        -- H14: roll mode with lead == 0 fires initial snare hit once, not twice
        L.tick = 0
        fired = {}
        local rollEv = { action = "Y", tick = 0, len = 480, mode = "roll" }
        Breaks:noteOn(rollEv, state, trk, true)
        H.eq(#fired, 1, "initial snare hit fired once at noteOn")
        L.tick = 16
        Breaks:updateVoices(1 / 60, state, trk)
        H.eq(#fired, 1, "first updateVoices does not double-trigger initial snare hit")
        S.trigger = origTrigger
    end },

    -- ------------------------------------------------------------------
    -- Medium & Low Bug Review regressions
    -- ------------------------------------------------------------------
    { "Patterns.blank resets Track C state and Patterns.summary tolerates string ticks", function()
        local M = H.loadMain()
        local L = M.Looper
        local Patterns = require("src.patterns")
        local lane = L:getLane()
        lane.events = { { tick = 0, chord = { root = 0, third = 4, fifth = 7 } } }
        lane.state.recTake = { pass = 1 }
        lane.state.override = { chord = { root = 5 }, start = 0, len = 1920 }
        lane.state.wheelOpen = true
        lane.state.spice = { [lane.events[1]] = { root = 0, colour = "7TH" } }
        Patterns.blank()
        H.eq(#lane.events, 0, "Track C events cleared")
        H.eq(lane.state.recTake, nil, "Track C recTake cleared")
        H.eq(lane.state.override, nil, "Track C override cleared")
        H.falsy(lane.state.wheelOpen, "Track C wheel closed")
        H.eq(next(lane.state.spice), nil, "Track C spice cleared")

        -- Corrupt save with mixed string/number ticks must not crash table.sort
        local snap = M.Session.snapshot()
        snap.lane.events = {
            { tick = "1920", chord = { root = 7, third = 11, fifth = 14 } },
            { tick = 0, chord = { root = 0, third = 4, fifth = 7 } },
        }
        H.files["pattern_c.txt"] = "{slot=\"C\",saved=1,session=" .. M.Save.encode(snap) .. "}"
        local sum = Patterns.summary("C")
        H.truthy(sum and not sum.empty, "summary built with mixed string/number ticks")
        H.eq(sum.chordNames[1], "C", "first chord sorted properly")
        H.eq(sum.chordNames[2], "G", "second chord sorted properly")
    end },

    { "Session.restore clears stale non-slot track.fx keys, rejects lane in slots 1-4, validates Breaks numbers", function()
        local M = H.loadMain()
        local L, Session = M.Looper, M.Session

        -- Dirty track 1 with a non-slot FX value (flange) and restore a clean default snapshot
        local cleanSnap = Session.snapshot()
        L.tracks[1].fx.flange = 0.88
        L.tracks[1].fx.crush = 0.77
        H.truthy(Session.restore(cleanSnap), "restored clean snapshot")
        H.eq(L.tracks[1].fx.flange, nil, "stale non-slot fx.flange cleared on restore")
        H.eq(L.tracks[1].fx.crush, nil, "stale non-slot fx.crush cleared on restore")

        -- Corrupt save with instrumentId="lane" in slot 1 falls back to default instrument
        local badLane = Session.snapshot()
        badLane.tracks[1].instrumentId = "lane"
        H.truthy(Session.restore(badLane), "restored snapshot with invalid slot 1 lane")
        H.eq(L.tracks[1].instrumentId, Session.DEFAULT_INSTRUMENTS[1], "slot 1 rejected lane and fell back to default")

        -- Corrupt Breaks event with non-numeric speed/chunk/slice/at is rejected
        for _, field in ipairs({ "speed", "chunk", "slice", "at" }) do
            local badEv = { action = "B", tick = 0, len = 480, vel = 0.8 }
            badEv[field] = "corrupt"
            H.eq(Session.restoreEvent(badEv, 3840), nil, "non-numeric Breaks field '" .. field .. "' rejected")
        end
        local goodEv = Session.restoreEvent({ action = "B", tick = 0, len = 480, vel = 0.8, speed = 1, chunk = 2, slice = 3, at = 0.5 }, 3840)
        H.truthy(goodEv and goodEv.speed == 1 and goodEv.at == 0.5, "valid numeric Breaks fields preserved")
    end },

    { "Modes: L2+START on S does not clear hidden track, L2 ignored in TRACK/TRANSPORT/ERASE, TRANSPORT SELECT cycles tracks in Song mode", function()
        local M = H.loadMain()
        local L, Song, I = M.Looper, require("src.song"), M.Input
        H.play(0.05)

        -- L2 + START on Song page must NOT clear hidden activeTrack
        L.activeTrack = 1
        L.tracks[1].events = { { tick = 0, len = 0, action = "B", vel = 0.8 } }
        Song:setOn(true)
        Song:goToPage()
        H.hold("L2"); H.tap("START"); H.release("L2"); H.play(0.05)
        H.eq(#L.tracks[1].events, 1, "L2+START on S preserved hidden track 1 events")

        -- SELECT tap on TRANSPORT in Song mode cycles tracks 1..5 instead of oscillating S <-> C
        H.hold("START"); H.play(0.3)
        H.eq(H.mode(), "TRANSPORT", "entered TRANSPORT")
        H.tap("SELECT")
        H.falsy(Song.page, "left S page on TRANSPORT SELECT tap")
        H.eq(L.activeTrack, 1, "landed on track 1")
        H.tap("SELECT")
        H.eq(L.activeTrack, 2, "cycled to track 2")
        H.tap("SELECT")
        H.eq(L.activeTrack, 3, "cycled to track 3")
        -- Tapping L2 while holding TRANSPORT must not latch recording
        H.tap("L2")
        H.falsy(I.recLatched, "L2 tap ignored in TRANSPORT")
        H.release("START"); H.play(0.05)

        -- Tapping L2 while holding TRACK must not latch recording
        H.hold("SELECT"); H.play(0.3)
        H.eq(H.mode(), "TRACK", "entered TRACK")
        H.tap("L2")
        H.falsy(I.recLatched, "L2 tap ignored in TRACK")
        H.release("SELECT"); H.play(0.05)

        -- Pressing L2 while holding R2 (ERASE) must not advance takeId or latch recording
        local t0 = L.currentTakeId
        H.hold("R2"); H.play(0.05)
        H.hold("L2"); H.play(0.05)
        H.release("L2"); H.release("R2"); H.play(0.05)
        H.eq(L.currentTakeId, t0, "R2+L2 (ERASE) did not start a recording take")
        H.falsy(I.recLatched, "R2+L2 (ERASE) did not latch recording")
    end },

    { "Stutter wrap fires pre-wrap events and toggleBars 4->2 prunes Valves ev.slur", function()
        local M = H.fresh()
        local L, S = M.Looper, M.Synth
        L.playing = true
        L.bpm = 120
        L.bars = 2
        L.stutterAnchorTick = 0
        L.tick = 110
        L.prevTick = 110
        L.resetPending = false
        L.tracks[1].events = {
            { tick = 115, len = 0, action = "B", vel = 0.8 },
        }
        local fired = {}
        S.fxBeatRepeat = true
        L.lastClockTime = H.time
        H.time = H.time + 0.02
        -- At 120 bpm, 1 beat = 480 ticks = 0.5 s => 960 ticks/s; 0.02 s = 19.2 ticks -> crosses 115 and wraps at 120!
        L:update(0.02, function(kind, ev) fired[#fired + 1] = kind .. ":" .. ev.tick end)
        S.fxBeatRepeat = false
        local saw115 = false
        for _, f in ipairs(fired) do if f == "on:115" then saw115 = true end end
        H.truthy(saw115, "pre-wrap event at tick 115 fired before 1/16 stutter wrap")

        -- toggleBars 4 -> 2 prunes ev.slur keyframes past new loop end (3840)
        L.bars = 4
        L.tracks[1].events = {
            { tick = 3600, len = 480, action = "B", vel = 0.8,
              slur = { { dt = 120, tone = 2 }, { dt = 300, tone = 3 } } },
        }
        L:toggleBars()
        H.eq(L.bars, 2, "toggled to 2 bars")
        local ev = L.tracks[1].events[1]
        H.eq(#ev.slur, 1, "slur keyframe at 3600+300=3900 pruned past 3840")
        H.eq(ev.slur[1].dt, 120, "in-bounds slur keyframe kept")
    end },

    { "Song.armed cleared by writeStep/playFromTop/undo and Song.cursor clamped by clearSong/undo", function()
        local M = H.loadMain()
        local Song, Patterns = require("src.song"), require("src.patterns")
        Patterns.save("A")
        Song:setOn(true)
        Song:goToPage()

        -- writeStep clears armed
        Song.armed = true
        Song:writeStep("A")
        H.falsy(Song.armed, "writeStep cleared Song.armed")
        Song:writeStep("A")
        Song:writeStep("A")
        H.eq(Song.cursor, 4, "cursor advanced to 4")

        -- playFromTop clears armed
        Song.armed = true
        H.truthy(Song:playFromTop(), "playFromTop succeeded")
        H.falsy(Song.armed, "playFromTop cleared Song.armed")
        Song:stop()

        -- clearSong resets cursor to 1 and undo clamps cursor and clears armed
        Song:clearSong()
        H.eq(Song.cursor, 1, "clearSong reset Song.cursor to 1")
        Song.cursor = 99
        Song.armed = true
        H.truthy(Song:undo(), "undo restored steps")
        H.falsy(Song.armed, "undo cleared Song.armed")
        H.truthy(Song.cursor >= 1 and Song.cursor <= #Song.data.steps + 1, "undo clamped Song.cursor into bounds")
    end },

    { "Prefs.read parses Windows CRLF display.txt without resetting UI options", function()
        local M = H.loadMain()
        local Prefs = require("src.prefs")
        H.files["display.txt"] = "prefs=3\r\nstyle=CLEAN\r\nfullscreen=1\r\nfont=MONO\r\naudio_v2=1\r\nlayout=CLASSIC\r\nrecent=CLEAN,CRISP"
        local out = Prefs.read({ "CRISP", "CLEAN" })
        H.truthy(out, "Prefs.read succeeded on CRLF")
        H.eq(out.style, "CLEAN", "style parsed")
        H.truthy(out.fullscreen, "fullscreen parsed")
        H.eq(out.mockOpts.LAYOUT, "CLASSIC", "mockOpt LAYOUT parsed despite CRLF")
        H.eq(out.recent and out.recent[1], "CLEAN", "recent parsed without trailing LF")
    end },

    { "Pad follows Theory:cycleRoot, Slide stays in [-24,+24] on chord tones, Lane excludes custom_1, tapedeck seam & clip translate", function()
        local M = H.loadMain()
        local L, Theory = M.Looper, require("src.theory")
        local Pad = require("src.instruments.pad")
        local Slide = require("src.instruments.slide")
        local Lane = require("src.instruments.lane")
        local Patches = require("src.instruments.patches")
        local Display = require("src.ui.display")
        local Chrome = require("src.ui.chrome")

        -- 1. Pad chord-follow updates sustaining voices when root changes via Theory:cycleRoot
        local padState = Pad:newState()
        padState.follow = true
        local note = Pad:startNote({ action = "B", octave = 0, vel = 0.6 }, padState, L.tracks[4],
            Theory:getPadVoicing(require("src.harmony"):current(), "FULL", 0), require("src.harmony"):current(), 0.5, 0.3)
        local p0 = note.voices[1]:getTargetPitch()
        Theory:cycleRoot(1)
        Pad:followChord(note)
        H.truthy(note.voices[1]:getTargetPitch() ~= p0, "Pad sustaining voice updated on Theory:cycleRoot")
        Theory:cycleRoot(-1)

        -- 2. Slide with FOLLOW ON over V (G B D) stays in [-24, +24] and lands on chord tone 23 (B), not off-chord 24 (C)
        local lane = L:getLane()
        lane.events = { { tick = 0, chord = Theory:getChordForDirection("RIGHT", false, false, "TRIAD") } }
        L:touch(lane)
        local slideSt = Slide:newState()
        slideSt.follow = true
        local nearTop = Slide:nearestNote(24, slideSt)
        H.eq(nearTop, 23, "Slide nearestNote at +24 over V lands on in-range chord tone 23 (B)")
        local nextTop = Slide:neighbourNote(23, 1, slideSt)
        H.eq(nextTop, 23, "Slide neighbourNote upward at +23 stays on +23 instead of escaping to +26")
        slideSt.pitch = 24
        slideSt.snap = "OFF"
        Slide:cycleSetting(slideSt, "SNAP", 2) -- OFF -> HARD
        H.eq(slideSt.pitch, 23, "Slide cycleSetting to HARD keeps pitch within [-24, +24]")

        -- 3. Track C (Lane) excludes custom_1
        local lanePatches = Patches.list(Lane)
        for _, id in ipairs(lanePatches) do
            H.truthy(id ~= "custom_1", "Lane patch list excludes custom_1")
        end
        local laneSt = Lane:newState()
        Patches.load(Lane, laneSt, "custom_1")
        H.eq(laneSt.patch, Lane.DEFAULT_PATCH, "Lane load rejects custom_1")

        -- 4. Display:pushClip applies Display.translateY
        local gotClipY
        local origInter = love.graphics.intersectScissor
        love.graphics.intersectScissor = function(x, y, w, h) gotClipY = y end
        Display.onCanvas = true
        Display.translateY = 8
        local tok = Display:pushClip(10, 50, 100, 100)
        Display:popClip(tok)
        Display.translateY = 0
        love.graphics.intersectScissor = origInter
        H.eq(gotClipY, 58, "Display:pushClip applied translateY=8")

        -- 5. tapedeck drawBentRibbon handles seam-edge & dense keyframes without any >200px full-width streak
        local linesDrawn = {}
        local origLine = love.graphics.line
        love.graphics.line = function(...)
            local pts = type((...)) == "table" and (...) or { ... }
            linesDrawn[#linesDrawn + 1] = pts
        end
        local bendEv = {
            semis = 0,
            bend = {
                { dt = 3720, semis = 2 }, -- dense + right on seam x1
                { dt = 3730, semis = 5 },
                { dt = 3840, semis = 7 },
            },
        }
        Chrome:drawBentRibbon(bendEv, 500, 100, 74, 556, 100, { 1, 1, 1 }, true, false, 1, 3840, 482, false, 0, 1)
        love.graphics.line = origLine
        H.truthy(#linesDrawn > 0, "drawBentRibbon emitted segments")
        for _, pts in ipairs(linesDrawn) do
            for k = 3, #pts, 2 do
                H.truthy(math.abs(pts[k] - pts[k - 2]) < 200, "no full-width streak across seam (" .. tostring(pts[k - 2]) .. " -> " .. tostring(pts[k]) .. ")")
            end
        end

        -- 6. BackendWeb:trigger on one-shot harp does NOT emit a 25 ms CMD_NOTE_OFF
        local BW = require("src.synth.backend_web")
        local emitted = {}
        M.Synth:setBackend(BW, BW.name)
        BW:init(M.Synth, { emit = function(line) emitted[#emitted + 1] = line end })
        M.Synth:trigger("harp", 0, 0.8, 1.0, nil, 0.8, L.tracks[2], 0.7)
        BW:_flush()
        local batch = emitted[#emitted] or ""
        H.truthy(batch:find("N,", 1, true) ~= nil, "harp trigger emitted NOTE_ON")
        H.falsy(batch:find(";F,", 1, true), "one-shot harp trigger did not emit premature 25 ms NOTE_OFF")

        -- 7. Bass/Lead idle big-note follows Harmony:current() when FOLLOW ON
        local printed = {}
        local origPrint = love.graphics.print
        love.graphics.print = function(txt, ...) printed[#printed + 1] = tostring(txt) end
        -- lane has V chord (G B D) from step 2 above, key is C major
        local Bass = require("src.instruments.bass")
        local bassSt = Bass:newState()
        bassSt.follow = true
        bassSt.activeDegree = 1
        Chrome:drawBassView(Bass, bassSt, L.tracks[3], { 1, 1, 1 })
        H.eq(printed[1], "G", "idle Bass big-note shows G (root of V chord) when FOLLOW ON")
        printed = {}
        local Lead = require("src.instruments.lead")
        local leadSt = Lead:newState()
        leadSt.follow = true
        leadSt.activeDegree = 1
        Chrome:drawLeadView(Lead, leadSt, L.tracks[2], { 1, 1, 1 })
        love.graphics.print = origPrint
        H.eq(printed[1], "G", "idle Lead big-note shows G (root of V chord) when FOLLOW ON")
    end },

    { "WavExport: builds offline tracks inside offline context and rolls Track C SPICE before tick 0", function()
        local M = H.loadMain()
        local WavExport = require("src.export.wav")
        if not WavExport.isAvailable() then return end
        local L, Session = M.Looper, M.Session
        local Wobble = require("src.instruments.wobble")

        -- Simulate exporting from v1 (love) backend with a v2-only Wobble patch ("bass_sub" lacks hasBright in v1)
        local snap = Session.snapshot()
        snap.tracks[3].instrumentId = "wobble"
        snap.tracks[3].settings = Wobble:saveState(Wobble:newState())
        snap.tracks[3].settings.patch = "bass_sub"
        snap.lane.settings.spice = "WILD"
        snap.lane.events = {
            { tick = 0, chord = { root = 0, third = 4, fifth = 7, colour = "TRIAD", dirKey = "NEUTRAL" } },
            { tick = 1920, chord = { root = 7, third = 11, fifth = 14, colour = "TRIAD", dirKey = "RIGHT" } },
        }
        local prevBackendName = M.Synth.backendName
        M.Synth.backendName = "love"
        local ctx, err = WavExport.createContext(snap, { seed = 1337 })
        M.Synth.backendName = prevBackendName
        H.truthy(ctx, "WavExport.createContext succeeded: " .. tostring(err))
        H.eq(ctx.looper.tracks[3].state.patch, "bass_sub", "offline Wobble kept v2 patch even when live backend was love")

        -- Tail-mode export rolls Track C SPICE BEFORE tick-0 Looper:stepOffline runs
        local spiceKeyBeforeTick0
        local origStep = L.stepOffline
        L.stepOffline = function(self, ...)
            if spiceKeyBeforeTick0 == nil then
                local lane = self.tracks[self.LANE]
                spiceKeyBeforeTick0 = lane and lane.state and lane.state.spiceKey
            end
            return origStep(self, ...)
        end
        local job = WavExport.startLoopExport({
            snapshot = snap, mode = "tail", bitDepth = 16, seed = 42, tailMaxSec = 0.2, writeFile = false,
        })
        while job:isRunning() do job:step(1.0) end
        L.stepOffline = origStep
        H.eq(job.state, "done", "tail export finished cleanly")
        H.eq(spiceKeyBeforeTick0, 0, "Track C SPICE rolled (spiceKey=0) before tick-0 stepOffline")
    end },

    { "Perf PR1: stageCache LRU avoids play/moon ping-pong, Menu skips occluded layers, Theory cache & Web single-poll", function()
        local M = H.loadMain()
        local Chrome = require("src.ui.chrome")
        local Theory = require("src.theory")
        local Menu = require("src.menu")
        local BackendWeb = require("src.synth.backend_web")

        -- 1. Theory:getChordForDirection caches identically and isolates root/scale/oct/colour
        Theory.rootIndex, Theory.scaleIndex = 1, 1
        local c1 = Theory:getChordForDirection("NEUTRAL", false, false, "TRIAD")
        local c2 = Theory:getChordForDirection("NEUTRAL", false, false, "TRIAD")
        H.eq(c1, c2, "identical chord query returns cached table")
        local c3 = Theory:getChordForDirection("NEUTRAL", true, false, "TRIAD")
        H.truthy(c3 ~= c1 and c3.octShift == -12, "octave shift isolated in cache")
        local c4 = Theory:getChordForDirection("NEUTRAL", false, false, "7TH")
        H.truthy(c4 ~= c1 and c4.colour == "7TH", "colour isolated in cache")
        Theory.rootIndex = 8 -- G
        local c5 = Theory:getChordForDirection("NEUTRAL", false, false, "TRIAD")
        H.truthy(c5 ~= c1 and c5.name:sub(1, 1) == "G", "root change isolated in cache")
        Theory.rootIndex = 1

        -- 2. stageCache keeps separate "play" and "moon" slots with 0 ping-pong rebuilds
        local g = love.graphics
        local saved = {
            tp = g.transformPoint, gc = g.getCanvas, sc = g.setCanvas, nc = g.newCanvas,
            dpi = g.getDPIScale, gw = g.getWidth, gh = g.getHeight,
            gbm = g.getBlendMode, sbm = g.setBlendMode, orig = g.origin, clr = g.clear, drw = g.draw,
        }
        local curC = nil
        g.transformPoint = function(x, y) return x, y end
        g.getCanvas = function() return curC end
        g.setCanvas = function(c) curC = c end
        g.getDPIScale = function() return 1 end
        g.getWidth = function() return 640 end
        g.getHeight = function() return 480 end
        g.getBlendMode = function() return "alpha", "alphamultiply" end
        g.setBlendMode = function() end
        g.origin = function() end
        g.clear = function() end
        g.draw = function() end
        g.newCanvas = function(w, h, opts)
            opts = opts or {}
            return {
                getWidth = function() return w end,
                getHeight = function() return h end,
                getMSAA = function() return opts.msaa or 0 end,
                getDPIScale = function() return opts.dpiscale or 1 end,
                setFilter = function() end,
                release = function() end,
            }
        end
        Chrome:invalidateStageCache()
        local playDraws, moonDraws = 0, 0
        local def = { id = "drums" }
        local col = { 1, 0.5, 0.4, 1 }
        local function drawPlay() playDraws = playDraws + 1; return true end
        local function drawMoon() moonDraws = moonDraws + 1; return true end
        for _ = 1, 6 do
            Chrome:drawStageCached("play", drawPlay, def, col, 102, 188, 538, 188)
            Chrome:drawStageCached("moon", drawMoon, def, col, 102, 188, 538, 188)
            H.truthy(Chrome:drawStageCachedAlpha("moon", drawMoon, def, col, 102, 188, 538, 188, 0.5),
                "crossfade alpha blit hits moon slot")
        end
        g.transformPoint, g.getCanvas, g.setCanvas, g.newCanvas = saved.tp, saved.gc, saved.sc, saved.nc
        g.getDPIScale, g.getWidth, g.getHeight = saved.dpi, saved.gw, saved.gh
        g.getBlendMode, g.setBlendMode, g.origin, g.clear, g.draw = saved.gbm, saved.sbm, saved.orig, saved.clr, saved.drw
        Chrome:invalidateStageCache()
        -- Frame 1 draws directly + Frame 2 builds canvas = 2 draws across 6 alternating frames (never 6!)
        H.eq(playDraws, 2, "play stage cached after 1 still frame across 6 alternating play/moon frames")
        H.eq(moonDraws, 2, "moon stage cached once across 6 alternating play/moon + crossfade frames")

        -- 3. Settled Menu reports menuCovering() = true and skips occluded stage/deck draws
        Menu.open = true
        Chrome.menuSlide = 1.0
        Chrome.bootDone = true
        H.truthy(Chrome:menuCovering(), "settled Menu reports menuCovering()")
        local stageCalled, deckCalled = 0, 0
        local origStage, origDeck = Chrome.drawCenterStage, Chrome.drawTapeDeck
        Chrome.drawCenterStage = function() stageCalled = stageCalled + 1 end
        Chrome.drawTapeDeck = function() deckCalled = deckCalled + 1 end
        Chrome:drawScreen()
        Chrome.drawCenterStage, Chrome.drawTapeDeck = origStage, origDeck
        Menu.open = false
        Chrome.menuSlide = 0
        H.eq(stageCalled, 0, "settled Menu skipped occluded drawCenterStage")
        H.eq(deckCalled, 0, "settled Menu skipped occluded drawTapeDeck")

        -- 4. BackendWeb:update() does not double-poll telemetry when already polled this frame
        local polls = 0
        local origPoll, origFlush, origVoices = BackendWeb._pollTelemetry, BackendWeb._flush, BackendWeb._voices
        BackendWeb._pollTelemetry = function() polls = polls + 1 end
        BackendWeb._flush = function() end
        BackendWeb._voices = {}
        local dummyFacade = { runScheduled = function() end }
        BackendWeb._polledThisFrame = true
        BackendWeb:update(dummyFacade, 1/60)
        H.eq(polls, 0, "update skipped redundant _pollTelemetry when _polledThisFrame was true")
        H.falsy(BackendWeb._polledThisFrame, "_polledThisFrame cleared after update")
        BackendWeb:update(dummyFacade, 1/60)
        H.eq(polls, 1, "update polled telemetry once when not already polled")
        BackendWeb._pollTelemetry, BackendWeb._flush, BackendWeb._voices = origPoll, origFlush, origVoices
    end },

    { "Perf PR2: Shapes->Text batching cuts transitions, 4-kite drawStarGlint, 2-slot mockChamfer, adaptive love.run", function()
        local M = H.loadMain()
        local Chrome = require("src.ui.chrome")
        local g = love.graphics

        -- 1. drawStarGlint uses 4 non-overlapping kites (not 8 triangles, and
        --    no overlap that would double-blend translucent glints)
        local polys = 0
        local origPoly = g.polygon
        g.polygon = function(...) polys = polys + 1; return origPoly(...) end
        Chrome:drawStarGlint(100, 100, 6, { 1, 1, 1, 1 }, 1)
        g.polygon = origPoly
        H.eq(polys, 4, "drawStarGlint draws 4 non-overlapping kites")

        -- 2. mockChamfer 2-slot buffer preserves 2 simultaneous polygons (picker.lua pattern)
        local p1 = Chrome.mockChamfer(10, 20, 100, 50, 8)
        local p2 = Chrome.mockChamfer(12.5, 22.5, 95, 45, 6)
        H.truthy(p1 ~= p2, "consecutive mockChamfer calls return distinct buffers")
        H.eq(p1[1], 18, "first polygon preserved after second mockChamfer call")
        H.eq(p2[1], 18.5, "second polygon has its own coordinates")

        -- 3. Count Shapes<->Text batch flushes in batched renderers
        local function countFlushes(fn)
            local mode, flushes = nil, 0
            local function mark(kind)
                if mode and mode ~= kind then flushes = flushes + 1 end
                mode = kind
            end
            local orig = {
                rect = g.rectangle, circ = g.circle, line = g.line, poly = g.polygon,
                arc = g.arc, pr = g.print, prf = g.printf,
            }
            g.rectangle = function(...) mark("S"); return orig.rect(...) end
            g.circle    = function(...) mark("S"); return orig.circ(...) end
            g.line      = function(...) mark("S"); return orig.line(...) end
            g.polygon   = function(...) mark("S"); return orig.poly(...) end
            g.arc       = function(...) mark("S"); return orig.arc(...) end
            g.print     = function(...) mark("T"); return orig.pr(...) end
            g.printf    = function(...) mark("T"); return orig.prf(...) end
            local ok, err = pcall(fn)
            g.rectangle, g.circle, g.line, g.polygon, g.arc, g.print, g.printf =
                orig.rect, orig.circ, orig.line, orig.poly, orig.arc, orig.pr, orig.prf
            if not ok then error(err, 0) end
            return flushes
        end

        -- Tape deck (excluding chord strip) should flush at most twice (Shapes -> Text)
        local deckFlushes = countFlushes(function()
            local origStrip = Chrome.drawLaneStrip
            Chrome.drawLaneStrip = function() end
            local ok, err = pcall(Chrome.drawTapeDeck, Chrome)
            Chrome.drawLaneStrip = origStrip
            if not ok then error(err, 0) end
        end)
        H.truthy(deckFlushes <= 2, "drawTapeDeck Shapes<->Text flushes <= 2 (got " .. deckFlushes .. ")")

        local mixFlushes = countFlushes(function() Chrome:drawMixerView() end)
        H.truthy(mixFlushes <= 2, "drawMixerView Shapes<->Text flushes <= 2 (got " .. mixFlushes .. ")")

        local topFlushes = countFlushes(function() Chrome:drawTopBar() end)
        H.truthy(topFlushes <= 2, "drawTopBar Shapes<->Text flushes <= 2 (got " .. topFlushes .. ")")

        local dpadFlushes = countFlushes(function()
            Chrome:drawStarDpad(102, 188, { UP = "I", RIGHT = "V", DOWN = "IV", LEFT = "VI", NEUTRAL = "C" },
                { 1, 0.5, 0.5, 1 }, "UP")
        end)
        H.truthy(dpadFlushes <= 2, "drawStarDpad Shapes<->Text flushes <= 2 (got " .. dpadFlushes .. ")")

        local faceFlushes = countFlushes(function()
            Chrome:drawCircleFaceButtons(538, 188, { X = "KICK", Y = "SNARE", A = "HAT", B = "CLAP" },
                { 1, 0.5, 0.5, 1 })
        end)
        H.truthy(faceFlushes <= 2, "drawCircleFaceButtons Shapes<->Text flushes <= 2 (got " .. faceFlushes .. ")")

        -- 4. Custom adaptive love.run is installed
        H.eq(type(love.run), "function", "custom love.run installed for idle throttling")
    end },

    { "Perf PR2: idle frame throttle wakes within one 4 ms slice on a button press", function()
        H.loadMain()
        local idleWait = love._pockiIdleWait
        H.eq(type(idleWait), "function", "idleWait exposed")
        local t, sleeps, pressAt = 0, 0, 0.010
        local origT, origE, origH = love.timer, love.event, love.handlers
        local queued = {}
        love.timer = {
            getTime = function() return t end,
            sleep = function(s) sleeps = sleeps + 1; t = t + s
                if t >= pressAt and not queued.done then
                    queued.done = true
                    queued[#queued + 1] = { "gamepadpressed", nil, "a" }
                end
            end,
        }
        love.event = {
            pump = function() end,
            poll = function()
                return function()
                    local ev = table.remove(queued, 1)
                    if ev then return ev[1], ev[2], ev[3] end
                end
            end,
        }
        love.handlers = {}
        local ok, err = pcall(function()
            local quit = idleWait(0.048)
            H.eq(quit, nil, "no quit")
            H.truthy(t < pressAt + 0.0045, "woke within one slice of the press (t=" .. t .. ")")
            H.truthy(t < 0.048, "did not sleep the whole idle frame")
            H.eq(love._pockiLastInput, t, "press recorded as last input")
        end)
        love.timer, love.event, love.handlers = origT, origE, origH
        if not ok then error(err, 0) end
    end },
}
