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

    { "Lane closes X wheel on track switch and ignores unowned X release", function()
        local M = H.loadMain()
        local L = M.Looper
        H.play(0.05)
        -- Go to Track C (5 = LANE)
        for _ = 1, 4 do H.tap("SELECT") end
        H.eq(L.activeTrack, L.LANE, "on Track C")
        H.hold("X"); H.play(0.4)                   -- open wheel
        H.hold("UP"); H.play(0.05)                 -- hover a progression
        local st = L.tracks[L.LANE].state
        H.truthy(st.wheelOpen and st.preview, "wheel open with preview")
        H.tap("SELECT")                            -- leave Track C while X still held
        H.falsy(st.wheelOpen, "wheel closed on track switch")
        H.eq(st.preview, nil, "preview cleared on track switch")
        H.release("UP", "X"); H.play(0.05)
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
}
