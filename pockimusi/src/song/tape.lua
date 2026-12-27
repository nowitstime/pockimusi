-- ============================================================================
-- src/song/tape.lua — Linear Song Tape Recorder, Playback & Persistence
-- (part of src/song: adds methods to the Song table)
-- ============================================================================

local Config   = require("src.config")
local Input    = require("src.input")
local Synth    = require("src.synth")
local Looper   = require("src.looper")
local Session  = require("src.session")
local Patterns = require("src.patterns")
local FileWriter = require("src.filewriter")

return function(Song)

-- ---------------------------------------------------------------------------
-- The song: recording and playing back
-- ---------------------------------------------------------------------------
local function copy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do out[k] = copy(x) end
    return out
end
Song._copy = copy

local function muteState()
    local m = {}
    for i = 1, 4 do m[i] = Looper.tracks[i].muted and true or false end
    return m
end

local function liveFx()
    return { s = Synth.fxBeatRepeat and true or false, h = Synth.fxHalfSpeed and true or false,
             d = Synth.fxLowPass and true or false, c = Synth.fxBitcrush and true or false }
end

local function sameFx(a, b)
    return a and b and a.s == b.s and a.h == b.h and a.d == b.d and a.c == b.c
end

local function moveKey(m)
    if m.kind == "mute" then return "mute" .. tostring(m.slot) end
    return m.kind
end

local function newStep(slot, start)
    return { slot = slot, start = start or 0, len = 0, mutes = muteState(), moves = {}, takes = {} }
end

-- A step's mutes onto the tracks. A track going out is silenced, as
-- Looper:toggleMute does: the looper skips a muted track's events, the ends
-- of notes still sounding included, so they would ring on through the step.
local function setMutes(mutes)
    for i = 1, 4 do
        local muted = mutes[i] and true or false
        Looper.tracks[i].muted = muted
        if muted then Looper:silenceTrack(i) end
    end
end

function Song:hasSong()
    return #self.data.steps > 0
end

-- The FX the song plays back (Modes uses these when R2 isn't held)
function Song:playbackFx()
    local f = self.playFx
    return f.s, f.h, f.d, f.c
end

function Song:takesOff(trackIdx)
    local handler = Looper.noteHandler
    for i = #self.sounding, 1, -1 do
        local snd = self.sounding[i]
        if not trackIdx or (snd.track and snd.track.slot == trackIdx) then
            if handler then handler("off", snd.ev, snd.track) end
            table.remove(self.sounding, i)
        end
    end
end

-- Move the song position on by `d` ticks of the pattern playing, playing
-- (or, for kinds touched while recording, wiping) what lies in between
function Song:advance(d)
    local step = self.data.steps[self.stepIdx]
    if not (self.playing and step) or d <= 0 then return end
    local prev, cur = self.stepPos, self.stepPos + d
    if self.stepFresh then
        prev = -1e-6
        self.stepFresh = false
    end
    self.stepPos = cur
    if self.recording and self.stepIdx == #self.data.steps and cur > step.len then step.len = cur end

    -- moves
    local i = 1
    while i <= #step.moves do
        local m = step.moves[i]
        if m.at > prev and m.at <= cur and not m.fresh then
            if self.recording and self.touched[moveKey(m)] then
                table.remove(step.moves, i)
                i = i - 1
            elseif m.kind == "mute" then
                local t = Looper.tracks[m.slot]
                if t and t.muted ~= m.muted then Looper:toggleMute(m.slot) end
            elseif m.kind == "fx" then
                self.playFx = { s = m.s, h = m.h, d = m.d, c = m.c }
            elseif m.kind == "fade" then
                Synth:setFadeGain(m.gain or 1)
                self.lastRecFade = Synth.fadeGain
            end
        end
        i = i + 1
    end

    -- take notes
    local handler = Looper.noteHandler
    for j = #self.sounding, 1, -1 do
        local snd = self.sounding[j]
        if snd.off <= cur then
            if handler then handler("off", snd.ev, snd.track) end
            table.remove(self.sounding, j)
        end
    end
    local loop = Looper:getLoopTicks()
    for t, list in pairs(step.takes) do
        local track = Looper.tracks[t]
        if track and not track.muted then
            for _, ev in ipairs(list) do
                if ev.at > prev and ev.at <= cur and not ev.open then
                    if ev.skipOnce then
                        ev.skipOnce = nil
                    elseif handler then
                        ev.tick = ((step.start or 0) + ev.at) % loop
                        handler("on", ev, track)
                        if (ev.len or 0) > 0 then
                            self.sounding[#self.sounding + 1] = { ev = ev, track = track, off = ev.at + ev.len }
                        end
                    end
                end
            end
        end
    end
end

-- Inside a switch hook: count the ticks up to the switch point first
function Song:catchUp(at)
    if not self.playing then return end
    local loop = Looper:getLoopTicks()
    local d = (at - self.lastTick) % loop
    if d > loop * 0.5 then d = 0 end
    self:advance(d)
    self.lastTick = at % loop
end

-- Every frame, after the looper: the song position follows the playhead
function Song:afterLooper()
    if not self.playing then
        self.lastTick = Looper.tick
        return
    end
    local loop = Looper:getLoopTicks()
    local d = (Looper.tick - self.lastTick) % loop
    if d > loop * 0.5 then d = 0 end              -- a stutter jumping back
    self.lastTick = Looper.tick
    if Looper.playing then self:advance(d) end

    if self.recording then
        local step = self.data.steps[self.stepIdx]
        if not step then return end
        -- live FX: a change is a move (R2 + D-pad)
        local fx = liveFx()
        if not sameFx(fx, self.lastRecFx) then
            self:recordMove({ kind = "fx", s = fx.s, h = fx.h, d = fx.d, c = fx.c })
            self.lastRecFx = fx
        end
        -- fades
        local g = Synth.fadeGain or 1
        if not self.lastRecFade or math.abs(g - self.lastRecFade) > 0.01 or (g ~= self.lastRecFade and (g == 0 or g == 1)) then
            if self.lastRecFade then self:recordMove({ kind = "fade", gain = g }) end
            self.lastRecFade = g
        end
    end
end

-- Write a move at the song position (recording); its kind is touched from now
function Song:recordMove(m)
    local step = self.data.steps[self.stepIdx]
    if not (self.recording and step) then return end
    m.at = self.stepPos
    -- written this pass: neither played nor wiped by Song:advance until the
    -- recording stops (a move at 0 on a fresh step is crossed straight away)
    m.fresh = true
    self.touched[moveKey(m)] = true
    -- the same kind already at this spot: replaced
    for i = #step.moves, 1, -1 do
        local o = step.moves[i]
        if moveKey(o) == moveKey(m) and math.abs(o.at - m.at) < 1 then table.remove(step.moves, i) end
    end
    local at = #step.moves + 1
    for i, o in ipairs(step.moves) do
        if o.at > m.at then at = i break end
    end
    table.insert(step.moves, at, m)
end

-- A note played while the tape rolls (Looper:recordEvent hands it here)
function Song:captureNote(trackIdx, ev)
    local step = self.data.steps[self.stepIdx]
    if not (self.recording and step) then return nil end
    local loop = Looper:getLoopTicks()
    local grid
    if ev.overrideGridSteps then
        grid = loop / ev.overrideGridSteps
    else
        grid = Looper:getTrackGrid(trackIdx).stepTicks
    end
    ev.overrideGridSteps = nil
    local now = Looper.tick
    local snapped = grid and (math.floor(now / grid + 0.5) * grid) or math.floor(now + 0.5)
    ev.at = math.max(0, self.stepPos + (snapped - now))
    ev.tick = snapped % loop
    ev.len = ev.len or 0
    ev.grid = grid
    ev.takeId = Looper.currentTakeId
    ev.skipOnce = (ev.at > self.stepPos) or nil   -- the live press played it (only one still ahead gets crossed)
    step.takes[trackIdx] = step.takes[trackIdx] or {}
    table.insert(step.takes[trackIdx], ev)
    return ev
end

-- The song's next step (or its end)
function Song:nextStep(at)
    local curStep = self.data.steps[self.stepIdx]
    if curStep then
        for _, m in ipairs(curStep.moves) do m.fresh = nil end
    end
    local nextIdx = self.stepIdx + 1
    local step = self.data.steps[nextIdx]
    local looped = false
    if not step and self:setting("atEnd", "STOP") == "LOOP" and #self.data.steps > 0 then
        nextIdx, step, looped = 1, self.data.steps[1], true
    end
    if not step then
        -- the end: stop
        self:takesOff()
        self.playing = false
        self:restoreOwnMutes()
        self.playFx = { s = false, h = false, d = false, c = false }
        Looper:setPlaying(false)
        Looper:showToast("SONG END", "state", require("src.toast").HINT_PLAY_S)
        return at
    end
    if looped then self.touched = {} end
    local data = self.nextData
    if not data or data.slot ~= step.slot then
        local prepared = Song._prepare(step.slot)
        data = { data = prepared, writes = Patterns.writes[step.slot] or 0 }
    end
    if not self:switchTo(step.slot, data.data, data.writes) then
        self:takesOff()
        self.playing = false
        self:restoreOwnMutes()
        self.playFx = { s = false, h = false, d = false, c = false }
        Looper:setPlaying(false)
        return at
    end
    setMutes(step.mutes)
    self.stepIdx, self.stepPos, self.stepFresh = nextIdx, 0, true
    self.cursor = nextIdx
    self.lastTick = step.start % Looper:getLoopTicks()
    Looper.pass = 0
    self:readAhead()
    return step.start
end

function Song:readAhead()
    local n = self.data.steps[self.stepIdx + 1]
    if not n then
        self.nextData = nil
        return
    end
    local prepared = Song._prepare(n.slot)
    self.nextData = { slot = n.slot, data = prepared, writes = Patterns.writes[n.slot] or 0 }
end

-- A switch you made (queue or cut) while the song plays
function Song:userSwitched(slot, pos)
    if self.recording then
        local step = self.data.steps[self.stepIdx]
        if step then step.len = self.stepPos end
        for i = #self.data.steps, self.stepIdx + 1, -1 do table.remove(self.data.steps, i) end
        self.data.steps[#self.data.steps + 1] = newStep(slot, pos)
        self.stepIdx, self.stepPos, self.stepFresh = #self.data.steps, 0, true
        self.lastTick = pos
        self.nextData = nil
    elseif self.playing then
        self.playing = false
        self:restoreOwnMutes()
        self:takesOff()
        self.playFx = { s = false, h = false, d = false, c = false }
        Looper:showToast("SONG STOPPED - YOU TOOK OVER", "state")
    end
end

-- START on S: play the song from the top
function Song:playFromTop()
    if not self:hasSong() then
        Looper:showToast("NO SONG YET", "warn", require("src.toast").HINT_REC_S)
        return false
    end
    self.armed = false
    self:clearQueue()
    local step = self.data.steps[1]
    local data = Song._prepare(step.slot)
    if data == false then
        Looper:showToast("PATTERN " .. tostring(step.slot) .. " COULDN'T BE READ", "warn")
        return false
    end
    for _, st in ipairs(self.data.steps) do
        for _, m in ipairs(st.moves) do m.fresh = nil end
        for _, list in pairs(st.takes) do
            for _, ev in ipairs(list) do ev.skipOnce = nil end
        end
    end
    if not self:switchTo(step.slot, data) then return false end
    setMutes(step.mutes)
    Synth:setFadeGain(1.0)
    self.playFx = { s = false, h = false, d = false, c = false }
    Looper.tick = step.start % Looper:getLoopTicks()
    Looper.prevTick = Looper.tick - 1e-6
    Looper.resetPending = true
    Looper.pass = 0
    Looper.playing = true
    Looper:syncPhase()
    self.stepIdx, self.stepPos, self.stepFresh, self.lastTick = 1, 0, true, Looper.tick
    self.playing = true
    self:readAhead()
    Looper:showToast("PLAYING SONG", "state")
    return true
end

-- The song lets go of the loop, which carries on (or stays paused) by itself
function Song:letGo()
    self.playing = false
    self:restoreOwnMutes()
    self:takesOff()
    self.playFx = { s = false, h = false, d = false, c = false }
end

function Song:stop()
    if self.recording or self.armed then self:stopRecording() end
    self.playing = false
    self:restoreOwnMutes()
    self:takesOff()
    self.playFx = { s = false, h = false, d = false, c = false }
    Looper:setPlaying(false)
    Looper:showToast("SONG STOPPED", "state")
end

-- L2 on S
function Song:startRecording()
    if self.recording or self.armed then return end
    self.undoData = copy(self.data)
    self.touched = {}
    if self.playing then
        self.lastRecFx, self.lastRecFade = liveFx(), Synth.fadeGain or 1
        self:rolling(true)
        Looper:showToast("SONG REC - OVERDUB", "state")
    elseif self:hasSong() then
        if not self:playFromTop() then return end
        self.lastRecFx, self.lastRecFade = liveFx(), Synth.fadeGain or 1
        self:rolling(true)
        Looper:showToast("SONG REC FROM TOP - OVERDUB", "state")
    else
        self.lastRecFx, self.lastRecFade = liveFx(), Synth.fadeGain or 1
        self.armed = true
        Looper.playing = true
        Looper:showToast("SONG REC ON NEXT LOOP", "state")
    end
end

function Song:rolling(on)
    self.recording = on
    Input.songRolling = on or nil
    Looper.recordRedirect = on and function(t, ev) return self:captureNote(t, ev) end or nil
    if on then Looper:beginRecordingTake() end
end

-- The armed recording begins (at a loop start)
function Song:beginRecording()
    self.armed = false
    self.data.steps = { newStep(Session.patternSlot or "A", 0) }   -- the song's settings stay
    self.stepIdx, self.stepPos, self.stepFresh, self.lastTick = 1, 0, true, 0
    self:keepOwnMutes()
    self.playing = true
    self:rolling(true)
    Looper:showToast("SONG REC", "state")
end

function Song:stopRecording()
    if self.armed then
        self.armed = false
        Looper:showToast("SONG REC CANCELLED", "blip")
        return
    end
    if not self.recording then return end
    -- stopped on the song's last step (the one being written): the song lets
    -- go and the loop carries on, instead of ending at once mid-bar
    if self.playing and self.stepIdx == #self.data.steps then
        self.playing = false
        self:restoreOwnMutes()
        self:takesOff()
        self.playFx = { s = false, h = false, d = false, c = false }
    end
    self:rolling(false)
    self.touched = {}
    for _, st in ipairs(self.data.steps) do
        for _, m in ipairs(st.moves) do m.fresh = nil end
    end
    self:save()
    Looper:showToast(string.format("SONG RECORDED - %d STEP%s", #self.data.steps, #self.data.steps == 1 and "" or "S"), "state")
end

-- L2 + R2 + LEFT on S: the song before the last pass
function Song:undo()
    if not self.undoData then
        Looper:showToast("NOTHING TO UNDO IN SONG", "warn")
        return false
    end
    if self.recording then self:rolling(false) end
    self.data, self.undoData = self.undoData, nil
    self.playing, self.armed = false, false
    self.cursor = Config.clamp(self.cursor, 1, #self.data.steps + 1)
    self:restoreOwnMutes()
    self:takesOff()
    self.playFx = { s = false, h = false, d = false, c = false }
    self:save()
    Looper:showToast("UNDO: SONG PASS", "state")
    return true
end

function Song:clearSong()
    if self.recording then self:rolling(false) end
    self.undoData = copy(self.data)
    self.data.steps = {}           -- AT THE END, SWITCH ON and FADE TIME stay
    self.playing, self.armed = false, false
    self.cursor = 1
    self:restoreOwnMutes()
    self:takesOff()
    self.playFx = { s = false, h = false, d = false, c = false }
    self:save()
end


-- ---------------------------------------------------------------------------
-- song.txt
-- ---------------------------------------------------------------------------
function Song:save()
    local Save = require("src.save")
    local steps = {}
    for i, st in ipairs(self.data.steps) do
        local takes = {}
        for t, list in pairs(st.takes) do
            local out = {}
            for j, ev in ipairs(list) do
                local e = Session.plainEvent(ev)
                e.at = math.floor(ev.at + 0.5)
                out[j] = e
            end
            takes[t] = out
        end
        local moves = {}
        for j, m in ipairs(st.moves) do
            local c = copy(m)
            c.fresh = nil
            moves[j] = c
        end
        steps[i] = { slot = st.slot, start = math.floor(st.start + 0.5), len = math.floor(st.len + 0.5),
                     mutes = copy(st.mutes), moves = moves, takes = takes }
    end
    local ok, text = pcall(Save.encode, { format = 1, steps = steps, atEnd = self.data.atEnd,
                                          switchOn = self.data.switchOn, fadeBars = self.data.fadeBars })
    if not ok then
        Song._log("song save failed: " .. tostring(text))
        return false
    end
    -- on the file writer's thread: a card write here held up the frame
    return FileWriter:write(self.FILE, text) and true or false
end

local KINDS = { mute = true, fx = true, fade = true }

function Song:load()
    self.data = { steps = {} }
    local fs = love.filesystem
    if not (fs.getInfo and fs.getInfo(self.FILE)) then return false end
    local text = fs.read(self.FILE)
    local data = text and require("src.save").decode(text)
    if type(data) ~= "table" or data.format ~= 1 or type(data.steps) ~= "table" then
        Song._log(self.FILE .. ": couldn't be read")
        return false
    end
    local num = function(v) return type(v) == "number" and v == v and v >= 0 and v < 1e9 end
    for _, raw in ipairs(data.steps) do
        if type(raw) == "table" and Patterns.isSlot(raw.slot) and num(raw.start) and num(raw.len) then
            local st = { slot = raw.slot, start = raw.start, len = raw.len, mutes = {}, moves = {}, takes = {} }
            for i = 1, 4 do st.mutes[i] = type(raw.mutes) == "table" and raw.mutes[i] == true end
            if type(raw.moves) == "table" then
                for _, m in ipairs(raw.moves) do
                    if type(m) == "table" and KINDS[m.kind] and num(m.at) then
                        local c = { at = m.at, kind = m.kind }
                        if m.kind == "mute" then
                            c.slot, c.muted = tonumber(m.slot), m.muted == true
                            if c.slot and c.slot >= 1 and c.slot <= 4 then st.moves[#st.moves + 1] = c end
                        elseif m.kind == "fx" then
                            c.s, c.h, c.d, c.c = m.s == true, m.h == true, m.d == true, m.c == true
                            st.moves[#st.moves + 1] = c
                        else
                            c.gain = Config.clamp(tonumber(m.gain) or 1, 0, 1)
                            st.moves[#st.moves + 1] = c
                        end
                    end
                end
            end
            if type(raw.takes) == "table" then
                for t = 1, 4 do
                    local list = raw.takes[t]
                    if type(list) == "table" then
                        local out = {}
                        for _, e in ipairs(list) do
                            local ev = type(e) == "table" and num(e.at) and Session.restoreEvent(e, 1e9)
                            if ev then ev.at = e.at out[#out + 1] = ev end
                        end
                        if #out > 0 then st.takes[t] = out end
                    end
                end
            end
            self.data.steps[#self.data.steps + 1] = st
        end
    end
    for _, v in ipairs(self.END_MODES) do if data.atEnd == v then self.data.atEnd = v end end
    for _, v in ipairs(self.SWITCH_MODES) do if data.switchOn == v then self.data.switchOn = v end end
    for _, v in ipairs(self.FADE_CHOICES) do if data.fadeBars == v then self.data.fadeBars = v end end
    return true
end

end
