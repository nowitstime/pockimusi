-- ============================================================================
-- src/song.lua — Song mode (PHASE_M): switching patterns while playing
--
-- The patterns are the living slots A–Z (src/patterns.lua). This module
-- switches between them without stopping the clock:
--
--   queue   one or more slots, played in order, each switching in at the end
--           of the loop. Any order, repeats too (A, A, B, B, A); on S,
--           L2 + R2 + B takes the last one back out, L2 + R2 + X empties it.
--   cut     switch on the next beat, keeping the place in the bar where the
--           new loop allows.
--
-- The S page (reached with SELECT taps after track C, or a quick SELECT +
-- START tap from anywhere) is where you perform it:
--   D-pad held + B / A / Y / X   queue / cut / copy here / hold: clear
--   D-pad held + L1 / R1         the page of slots: A-H, I-P, Q-X, Y-Z
--   face alone                   go to that track (B 1, A 2, Y 3, X 4)
--   L1 / R1                      fade out / in (R2 + L1 / R1 on any page)
-- In song mode a mute (R2 + face) lands on the next bar.
--
-- Recording the song (L2 on S; L2 anywhere stops it) works like a tape: while
-- it rolls, everything is written into the song as moves: pattern switches,
-- mutes, live FX, fades, and the notes played on any track as one-off takes.
-- START on S plays the song from the top. Rolling again over a song keeps
-- what you don't touch: a kind of move you touch is replaced from then on,
-- notes are added. The song lives in song.txt.
--
-- A switch keeps the loop on screen in its own slot first (nothing is lost),
-- then restores the next pattern live (Session.restore with live = true):
-- its tracks, chords, tempo, key, scale and loop length. Track C starts from
-- its first bar. The data of a queued slot is read when it is queued, so the
-- switch itself only restores.
-- ============================================================================

local Config   = require("src.config")
local Input    = require("src.input")
local Synth    = require("src.synth")
local Looper   = require("src.looper")
local Session  = require("src.session")
local Patterns = require("src.patterns")

local Song = {
    queue = {},       -- { { slot, data } ... } in play order (data nil = an empty slot)
    cutTo = nil,      -- { slot, data } waiting for the next beat
    switches = 0,     -- how many switches have happened (tests, the strip)

    page = false,     -- the S page is showing
    pointing = nil,   -- the slot the held D-pad points at (S page)
    pendingMutes = {},-- track slot -> muted (true / false) at the next bar
    fadeDir = 0,      -- -1 fading out, +1 fading in (set each frame by Modes)
    FADE_BARS = 2,    -- a full fade takes this many bars
    copyConfirm = nil,-- a full slot waiting for a second Y
    clearHold = 0.0,  -- seconds X has been held (D-pad held: clear)
    CLEAR_HOLD = 0.8,
    summaries = {},   -- slot -> Patterns.summary (refreshed when slots change)
    history = {},     -- { { slot, bars } ... } the patterns played before this one (newest last)

    -- The song: steps = { { slot, start (tick in its loop), len (ticks),
    -- mutes = { 4 booleans at the start }, moves = { { at, kind, ... } },
    -- takes = { [track] = { events with `at` } } } }; `at` = ticks into the step
    data = { steps = {} },
    playing = false,  -- the song drives the switches
    recording = false,-- the tape is rolling
    armed = false,    -- recording starts at the next loop start
    stepIdx = 0,
    stepPos = 0.0,    -- ticks into the current step
    lastTick = 0.0,
    touched = {},     -- kinds of move touched in this pass (replaced from then on)
    sounding = {},    -- take notes on: { ev, track, off = at }
    lastRecFx = nil,  -- the live FX as last written
    lastRecFade = nil,
    playFx = { s = false, h = false, d = false, c = false },   -- FX the song is playing
    undoData = nil,   -- the song before the last pass
    nextData = nil,   -- the next step's slot, read ahead
    FILE = "song.txt",
}

-- The D-pad directions, clockwise from UP: each points at one slot of the
-- page showing (page 1: UP = A ... UP_LEFT = H; page 2: UP = I ...)
Song.DIRS = { "UP", "UP_RIGHT", "RIGHT", "DOWN_RIGHT", "DOWN", "DOWN_LEFT", "LEFT", "UP_LEFT" }
Song.DIR_INDEX = {}
for i, d in ipairs(Song.DIRS) do Song.DIR_INDEX[d] = i end
Song.slotPage = 1     -- the page of slots the compass shows

-- The slot a direction points at on the page showing (nil: none, as on the
-- last page's empty points)
function Song:slotAt(dir)
    local i = dir and self.DIR_INDEX[dir]
    return i and Patterns.pageSlot(self.slotPage, i) or nil
end

-- The direction that points at `slot`, if it is on the page showing
function Song:dirOf(slot)
    local i = Patterns.indexOf(slot)
    if not i or Patterns.pageOf(slot) ~= self.slotPage then return nil end
    return self.DIRS[(i - 1) % Patterns.PAGE_SIZE + 1]
end

-- Show another page of slots (wraps round)
function Song:stepSlotPage(delta)
    self.slotPage = ((self.slotPage - 1 + delta) % Patterns.PAGES) + 1
    Looper:showToast("PATTERNS " .. Patterns.pageLabel(self.slotPage)
        .. string.format(" (%d/%d)", self.slotPage, Patterns.PAGES), "blip")
end
local FACE_TRACK = { B = 1, A = 2, Y = 3, X = 4 }

local function log(msg)
    print("[Pockimusi] " .. msg)
end

-- Read a slot now, for a switch later. Returns data (nil for an empty slot)
-- or false, message for one that can't be read.
local function prepare(slot)
    if not Patterns.isSlot(slot) then return false, "NO SLOT " .. tostring(slot) end
    if not require("src.filewriter"):exists(Patterns.fileName(slot)) then return nil end
    local data = Patterns.read(slot)
    if not data then return false, "PATTERN " .. slot .. " COULDN'T BE READ" end
    -- make sure its sounds are built before the switch
    local Synth = require("src.synth")
    if type(data.session.tracks) == "table" then
        for _, t in pairs(data.session.tracks) do
            local set = type(t) == "table" and t.settings
            if type(set) == "table" and type(set.patch) == "string" and Synth.patches[set.patch] then
                Synth:preparePatch(set.patch)
            end
        end
    end
    return data
end

function Song:isQueued(slot)
    for i, q in ipairs(self.queue) do
        if q.slot == slot then return i end
    end
    return nil
end

function Song:clearQueue()
    self.queue, self.cutTo = {}, nil
    Looper.boundaryTick, Looper.boundaryHook = nil, nil
end

-- The slot that plays next (or nil)
function Song:nextSlot()
    if self.cutTo then return self.cutTo.slot end
    return self.queue[1] and self.queue[1].slot or nil
end

-- Add a slot to the end of the queue (any slot, as often as you like: the
-- one playing again means one more loop of it). Returns true, or nil, message.
function Song:enqueue(slot)
    local data, err = prepare(slot)
    if data == false then return nil, err end
    self.queue[#self.queue + 1] = { slot = slot, data = data, writes = Patterns.writes[slot] or 0 }
    return true
end
Song.toggleQueue = Song.enqueue

-- Take the last queued pattern back out. Returns its slot, or nil.
function Song:popQueue()
    local q = table.remove(self.queue)
    return q and q.slot or nil
end

-- A slot was emptied: it leaves the queue and a waiting cut (its data was read earlier)
function Song:slotCleared(slot)
    for i = #self.queue, 1, -1 do
        if self.queue[i].slot == slot then table.remove(self.queue, i) end
    end
    if self.cutTo and self.cutTo.slot == slot then self.cutTo = nil end
    self.summaries[slot] = { empty = true }
end

-- Switch on the next beat
function Song:cut(slot)
    if slot == Session.patternSlot then return nil, "ALREADY PLAYING " .. slot end
    local data, err = prepare(slot)
    if data == false then return nil, err end
    self.cutTo = { slot = slot, data = data, writes = Patterns.writes[slot] or 0 }
    return true
end

-- The mutes of the pattern on screen as they are now: while the song plays it
-- sets its own over them, and these are what the slot's file gets
function Song:keepOwnMutes()
    local own = { slot = Session.patternSlot }
    for i = 1, 4 do own[i] = Looper.tracks[i].muted and true or false end
    self.ownMutes = own
end

-- The mutes to write into `slot` instead of the ones sounding, or nil
function Song:mutesToSave(slot)
    local own = self.playing and self.ownMutes
    return own and own.slot == slot and own or nil
end

-- Put the pattern's own mutes back onto the tracks once song playback ends so
-- temporary song-step mutes never leak into pattern_*.txt or session_*.txt
function Song:restoreOwnMutes()
    local own = self.ownMutes
    self.ownMutes = nil
    if not own or own.slot ~= Session.patternSlot then return end
    for i = 1, 4 do
        local t = Looper.tracks[i]
        if t then
            local muted = own[i] and true or false
            t.muted = muted
            if muted then Looper:silenceTrack(i) end
        end
    end
end

-- The switch itself (also used directly, e.g. by the writing grid later)
function Song:switchTo(slot, data, writes)
    if data == false then
        log("switch to " .. tostring(slot) .. " failed: pattern couldn't be read")
        Looper:showToast("PATTERN " .. tostring(slot) .. " COULDN'T BE READ", "warn")
        return false
    end
    self:takesOff()
    if not self.playing then self:keepOwnMutes() end
    Patterns.flush()
    -- the slot was written since it was read (it was on screen and changed): read it again
    if writes and (Patterns.writes[slot] or 0) ~= writes then
        local FileWriter = require("src.filewriter")
        if FileWriter:exists(Patterns.fileName(slot)) then
            data = Patterns.read(slot)
            if not data then
                log("switch to " .. tostring(slot) .. " failed: pattern couldn't be read")
                Looper:showToast("PATTERN " .. tostring(slot) .. " COULDN'T BE READ", "warn")
                return false
            end
        else
            data = nil
        end
    end
    if Session.patternSlot then
        self.history[#self.history + 1] = { slot = Session.patternSlot, bars = Looper.bars }
        if #self.history > 4 then table.remove(self.history, 1) end
    end
    local changed = slot ~= Session.patternSlot
    if not changed then
        -- the one playing again: it carries on as it is
        data = nil
    elseif data then
        local called, ok, err = pcall(Session.restore, data.session, { live = true })
        if not called then ok, err = false, ok end
        if not ok then
            log("switch to " .. slot .. " failed: " .. tostring(err))
            Looper:showToast("PATTERN " .. slot .. " COULDN'T BE LOADED", "warn")
            return false
        end
    else
        Patterns.blank()
    end
    Session.patternSlot = slot
    if changed then self:keepOwnMutes() end
    self.switches = self.switches + 1
    self.summaries[slot] = Patterns.summary(slot)
    Looper:showToast("PATTERN " .. slot, "blip")
    return true
end

-- ---------------------------------------------------------------------------
-- Song mode on / off, and the S page
-- ---------------------------------------------------------------------------
function Song:isOn()
    return Session.songMode == true
end

function Song:refreshSummaries()
    self.summaries = {}
    for _, s in ipairs(Patterns.SLOTS) do self.summaries[s] = Patterns.summary(s) end
    if Session.patternSlot then
        Patterns.flush()
        self.summaries[Session.patternSlot] = Patterns.summary(Session.patternSlot)
    end
end

function Song:setOn(on)
    Session.songMode = on and true or false
    if on then
        -- every slot's sounds ready before the first switch
        for _, s in ipairs(Patterns.SLOTS) do prepare(s) end
        self:refreshSummaries()
        Looper:showToast("SONG MODE ON", "state")
    else
        if self.playing or self.recording or self.armed then self:stop() end
        self.page, self.pointing = false, nil
        self:clearQueue()
        self.pendingMutes = {}
        self.playFx = { s = false, h = false, d = false, c = false }
        Synth:setFadeGain(1.0)
        Looper:showToast("SONG MODE OFF", "state")
    end
end

function Song:goToPage()
    if not self:isOn() then return false end
    if not self.page then
        require("src.instruments"):releaseAll()
        self:refreshSummaries()
        -- the compass opens on the page of the pattern playing
        if Session.patternSlot then self.slotPage = Patterns.pageOf(Session.patternSlot) end
    end
    self.page = true
    return true
end

function Song:leavePage(trackSlot)
    self.page, self.pointing = false, nil
    if trackSlot then
        Looper.activeTrack = trackSlot
    end
end

-- A mute pressed in song mode: lands on the next bar. Pressing it again
-- before then takes it back.
function Song:queueMute(slot)
    if self:writing() and self:hasSong() then return self:toggleStepMute(slot) end
    if self.pendingMutes[slot] ~= nil then
        self.pendingMutes[slot] = nil
        return
    end
    local t = Looper.tracks[slot]
    if t then self.pendingMutes[slot] = not t.muted end
end

function Song:applyMutes()
    for slot, muted in pairs(self.pendingMutes) do
        local t = Looper.tracks[slot]
        if t and t.muted ~= muted then Looper:toggleMute(slot) end
        if self.recording then self:recordMove({ kind = "mute", slot = slot, muted = muted }) end
    end
    self.pendingMutes = {}
end


-- Beats until the next switch (nil if none is waiting)
function Song:beatsToSwitch()
    local beat = Looper.PPQN
    if self.cutTo then return 1 end
    if self.queue[1] then
        return math.max(1, math.ceil((Looper:getLoopTicks() - Looper.tick) / beat))
    end
    return nil
end

-- The S page's buttons (called by Modes while the page owns the controls)

-- ---------------------------------------------------------------------------
-- Every frame: fades, and the next switch point on the looper
-- ---------------------------------------------------------------------------
function Song:update(dt)
    dt = dt or 0
    if self.fadeDir ~= 0 then
        local secs = self:setting("fadeBars", self.FADE_BARS) * 4 * 60 / Looper.bpm
        Synth:setFadeGain((Synth.fadeGain or 1.0) + self.fadeDir * dt / secs)
    end
    self.fadeDir = 0

    local beat, bar = Looper.PPQN, Looper.BAR_TICKS
    local loop = Looper:getLoopTicks()
    local switchAt, switchFn
    if self.cutTo then
        local target = self.cutTo
        switchAt = (math.floor(Looper.tick / beat) + 1) * beat
        switchFn = function(at)
            self.cutTo = nil
            self:catchUp(at)
            if not self:switchTo(target.slot, target.data, target.writes) then return at end
            Looper.pass = 0
            local pos = at % Looper:getLoopTicks()
            self:userSwitched(target.slot, pos)
            return pos
        end
    elseif self.queue[1] then
        local target = self.queue[1]
        switchAt = loop
        if self:setting("switchOn", "LOOP END") == "NEXT BAR" then
            switchAt = math.min(loop, (math.floor(Looper.tick / bar) + 1) * bar)
        end
        switchFn = function(at0)
            for i, q in ipairs(self.queue) do
                if q == target then table.remove(self.queue, i) break end
            end
            self:catchUp(at0)
            if not self:switchTo(target.slot, target.data, target.writes) then return at0 end
            Looper.pass = 0
            self:userSwitched(target.slot, 0)
            return 0
        end
    end
    -- the song's own next step (playing back, and not writing a new one at its end)
    local step = self.playing and self.data.steps[self.stepIdx]
    if not switchAt and step and not (self.recording and self.stepIdx == #self.data.steps) then
        local left = step.len - self.stepPos
        -- past its end (a missed switch point: a hitch, stutter): on the next bar, not mid-bar
        local endAt = (left > 0) and (Looper.tick + left)
                      or math.min(loop, (math.floor(Looper.tick / bar) + 1) * bar)
        if endAt <= loop + 1e-4 then
            switchAt = math.min(endAt, loop)
            switchFn = function(at)
                self:catchUp(at)
                return self:nextStep(at)
            end
        end
    end
    -- recording armed: it starts at the loop start
    if not switchAt and self.armed then
        switchAt = loop
        switchFn = function(at)
            self:beginRecording()
            return at
        end
    end
    local pm = self.pendingMutes
    local hasPending = pm[1] ~= nil or pm[2] ~= nil or pm[3] ~= nil or pm[4] ~= nil
    local muteAt = hasPending and math.min(loop, (math.floor(Looper.tick / bar) + 1) * bar) or nil

    local b = switchAt
    if muteAt and (not b or muteAt < b) then b = muteAt end
    if not b then
        Looper.boundaryTick, Looper.boundaryHook = nil, nil
        return
    end
    Looper.boundaryTick = b
    Looper.boundaryHook = function(at)
        local pos = at
        if switchAt and at >= switchAt then
            pos = switchFn(at)
        else
            self:catchUp(at)
        end
        if muteAt and at >= muteAt then self:applyMutes() end
        return pos
    end
end


-- Share internal helpers with submodules
Song._log     = log
Song._prepare = prepare

require("src.song.tape")(Song)
require("src.song.page")(Song)

-- Register silence hook so Looper:silenceTrack releases song takes without package.loaded
Looper:setSilenceHook(function(trackIdx)
    Song:takesOff(trackIdx)
end)

return Song
