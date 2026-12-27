-- ============================================================================
-- src/song/page.lua — S-Page Controls, Strip Layout & Step-Writing Editor
-- (part of src/song: adds methods to the Song table)
-- ============================================================================

local Config   = require("src.config")
local Input    = require("src.input")
local Synth    = require("src.synth")
local Looper   = require("src.looper")
local Session  = require("src.session")
local Patterns = require("src.patterns")

local FACE_TRACK = { B = 1, A = 2, Y = 3, X = 4 }

return function(Song)

local copy = Song._copy

-- ---------------------------------------------------------------------------
-- The song strip (drawn in place of the chord strip in song mode): the
-- patterns before, the one playing (widened: one chord box per bar) and the
-- ones queued, scrolling past a fixed NOW line. Pure layout, so it can be
-- tested; src/ui/chrome/song.lua draws it.
--   returns { now = x of the NOW line, blocks = { { slot, x, w, kind =
--   "past" | "now" | "next" | "later", bars, chords = { { name, x, w, lit } },
--   names } } }
-- ---------------------------------------------------------------------------
Song.STRIP_PPB = 14       -- pixels per bar for the patterns around
Song.STRIP_ZOOM = 3       -- the one playing is this much wider
Song.STRIP_NOW = 100      -- the NOW line, from the strip's left edge

local function laneChordAt(spans, pos)
    local hit = spans[#spans]                -- before the first chord, the last carries over
    for _, sp in ipairs(spans) do
        if pos >= sp.from - 1e-9 then hit = sp else break end
    end
    return hit
end

function Song:stripLayout(lx, lw)
    local Theory = require("src.theory")
    local ppb, zp = self.STRIP_PPB, self.STRIP_PPB * self.STRIP_ZOOM
    local nowX = lx + self.STRIP_NOW
    local BAR = Looper.BAR_TICKS
    local bars = Looper.bars
    local posBars = Looper.tick / BAR
    local baseTick = function(b) return (Looper.pass * Looper:getLoopTicks()) + b * BAR end
    local songStep = self.playing and self.data.steps[self.stepIdx]
    if songStep then
        -- the song: the step playing, from where it began
        bars = math.max(1, math.ceil(math.max(songStep.len, self.stepPos + 1) / BAR))
        posBars = self.stepPos / BAR
        baseTick = function(b) return songStep.start + b * BAR end
    end
    local out = { now = nowX, blocks = {} }

    -- the pattern playing
    local x0 = nowX - posBars * zp
    local cur = { slot = Session.patternSlot or "-", x = x0, w = bars * zp, kind = "now", bars = bars, chords = {} }
    local lane = Looper:getLane()
    if lane then
        local def = require("src.instruments"):getDefinition("lane")
        local spans = def:spans(lane.state, lane)
        if #spans > 0 then
            local laneT = Looper:getLaneTicks()
            local litBar = math.floor(posBars)
            for b = 0, bars - 1 do
                local sp = laneChordAt(spans, (baseTick(b) % laneT) / laneT)
                local name = Theory:chordName(sp.chord)
                local last = cur.chords[#cur.chords]
                if last and last.name == name then
                    last.w = last.w + zp
                    last.lit = last.lit or (b == litBar)
                else
                    cur.chords[#cur.chords + 1] = { name = name, x = x0 + b * zp, w = zp, lit = (b == litBar) }
                end
            end
        end
    end
    out.blocks[#out.blocks + 1] = cur

    -- before it
    local x = x0
    local before = self.history
    if songStep then
        before = {}
        for i = 1, self.stepIdx - 1 do
            local st = self.data.steps[i]
            before[i] = { slot = st.slot, bars = math.max(1, st.len / BAR) }
        end
    end
    for i = #before, 1, -1 do
        local h = before[i]
        local w = (h.bars or 2) * ppb
        x = x - w
        if x + w < lx then break end
        table.insert(out.blocks, 1, { slot = h.slot, x = x, w = w, kind = "past", bars = h.bars, chords = {} })
    end

    -- after it: the cut or the queue
    x = x0 + bars * zp
    local upcoming, lens = {}, {}
    if self.cutTo then upcoming[1] = self.cutTo.slot end
    for _, q in ipairs(self.queue) do upcoming[#upcoming + 1] = q.slot end
    if songStep and #upcoming == 0 then
        for i = self.stepIdx + 1, #self.data.steps do
            local st = self.data.steps[i]
            upcoming[#upcoming + 1] = st.slot
            lens[#upcoming] = math.max(1, st.len / BAR)
        end
    end
    for i, slot in ipairs(upcoming) do
        local sum = self.summaries[slot] or {}
        local b = lens[i] or sum.bars or bars
        local w = b * ppb
        out.blocks[#out.blocks + 1] = { slot = slot, x = x, w = w, kind = (i == 1) and "next" or "later", bars = b,
                                        chords = {}, names = sum.chordNames }
        x = x + w
        if x > lx + lw then break end
    end
    out.endX = x
    return out
end


function Song:updatePage(dt)
    local dir = Input:get8WayDirection()
    if dir == "NEUTRAL" then dir = nil end
    -- D-pad held: L1 / R1 turn the page of slots (instead of fading)
    if dir and (Input.pressed.L1 or Input.pressed.R1) and not (Input.pressed.L1 and Input.pressed.R1) then
        self:stepSlotPage(Input.pressed.L1 and -1 or 1)
    end
    local slot = self:slotAt(dir)
    if slot ~= self.pointing then self.copyConfirm, self.clearHold = nil, 0.0 end
    self.pointing = slot

    local writing = self:writing()
    if dir then
        -- the shoulders belong to the page turn while the D-pad is held
    elseif writing then
        if Input.pressed.L1 then self:moveCursor(-1) end
        if Input.pressed.R1 then self:moveCursor(1) end
    elseif Input.down.L1 and not Input.down.R1 then self.fadeDir = -1
    elseif Input.down.R1 and not Input.down.L1 then self.fadeDir = 1 end

    if dir and not slot then return end       -- an empty point on the last page
    if not slot then
        for btn, t in pairs(FACE_TRACK) do
            if Input.pressed[btn] then return self:leavePage(t) end
        end
        return
    end

    if writing and Input.pressed.B then
        self:writeStep(slot)
    elseif writing and Input.pressed.A then
        Looper:showToast("CLOCK STOPPED", "warn", require("src.toast").HINT_WRITE)
    elseif Input.pressed.B then
        local queued, err = self:enqueue(slot)
        if queued then
            local order = {}
            for _, q in ipairs(self.queue) do order[#order + 1] = q.slot end
            Looper:showToast("QUEUED " .. slot .. " - NEXT: " .. table.concat(order, " "), "blip")
        else
            Looper:showToast(err, "warn")
        end
    elseif Input.pressed.A then
        local ok, err = self:cut(slot)
        Looper:showToast(ok and ("CUT TO " .. slot) or err, ok and "blip" or "warn")
    elseif Input.pressed.Y then
        local sum = self.summaries[slot] or Patterns.summary(slot)
        if slot == Session.patternSlot then
            Looper:showToast("ALREADY PLAYING " .. slot, "warn")
        elseif not sum.empty and self.copyConfirm ~= slot then
            self.copyConfirm = slot
            Looper:showToast("COPY OVER " .. slot .. "?", "warn", require("src.toast").HINT_COPY_Y)
        else
            self.copyConfirm = nil
            local ok, err = Patterns.copyTo(slot)
            self.summaries[slot] = Patterns.summary(slot)
            Looper:showToast(ok and ("COPIED " .. tostring(Session.patternSlot) .. " TO " .. slot) or err, ok and "state" or "warn")
        end
    end

    if Input.down.X then
        local before = self.clearHold
        self.clearHold = self.clearHold + (dt or 0)
        if before < self.CLEAR_HOLD and self.clearHold >= self.CLEAR_HOLD then
            local ok, err = Patterns.clear(slot)
            if ok then self:slotCleared(slot) end
            Looper:showToast(ok and ("CLEARED " .. slot) or err, "warn")
        end
    else
        self.clearHold = 0.0
    end
end


-- ---------------------------------------------------------------------------
-- Writing the song (the clock stopped on S) and the song's rows (hold SELECT
-- on S). `cursor` is the step being written: 1 .. #steps + 1 (a new one).
-- ---------------------------------------------------------------------------
Song.cursor = 1
Song.END_MODES = { "STOP", "LOOP" }
Song.SWITCH_MODES = { "LOOP END", "NEXT BAR" }
Song.FADE_CHOICES = { 1, 2, 4, 8 }

function Song:writing()
    return self.page and not Looper.playing
end

function Song:setting(key, default)
    local v = self.data[key]
    if v == nil then return default end
    return v
end

local function patternLoop(self, slot)
    local sum = self.summaries[slot] or Patterns.summary(slot)
    return (sum and sum.bars or Looper.bars) * 4 * Looper.PPQN
end

function Song:moveCursor(delta)
    self.cursor = Config.clamp(self.cursor + delta, 1, #self.data.steps + 1)
end

-- Write `slot` into the step under the cursor (a new one past the end), step on
function Song:writeStep(slot)
    self.armed = false
    self.undoData = copy(self.data)
    local steps = self.data.steps
    local st = steps[self.cursor]
    if st then
        st.slot = slot
    else
        local sum = self.summaries[slot] or Patterns.summary(slot)
        local mutes = {}
        for i = 1, 4 do mutes[i] = sum.lanes and sum.lanes[i] and sum.lanes[i].muted or false end
        st = { slot = slot, start = 0, len = patternLoop(self, slot), mutes = mutes, moves = {}, takes = {} }
        steps[#steps + 1] = st
    end
    Looper:showToast(string.format("STEP %d: %s", self.cursor, slot), "blip")
    self:moveCursor(1)
    self:save()
end

-- R2 + face while writing: that track in / out on the step under the cursor
function Song:toggleStepMute(slot)
    local st = self.data.steps[self.cursor]
    if not st then
        Looper:showToast("NO STEP HERE", "warn", require("src.toast").HINT_WRITE)
        return
    end
    st.mutes[slot] = not st.mutes[slot]
    Looper:showToast(string.format("STEP %d: TRACK %d %s", self.cursor, slot, st.mutes[slot] and "OUT" or "IN"), "blip")
    self:save()
end

function Song:deleteStep()
    local st = self.data.steps[self.cursor]
    if not st then return false end
    self.undoData = copy(self.data)
    table.remove(self.data.steps, self.cursor)
    -- the song is paused: keep its place, or let go if its step went
    if self.playing then
        if self.cursor == self.stepIdx then
            self:letGo()
        elseif self.cursor < self.stepIdx then
            self.stepIdx = self.stepIdx - 1
        end
    end
    self:moveCursor(0)
    self:save()
    Looper:showToast("STEP DELETED", "warn", require("src.toast").HINT_UNDO)
    return true
end

-- The rows for the Track page on S: { key, label, value, kind, hint }
function Song:rows()
    local rows = {}
    local n = #self.data.steps
    local st = self.data.steps[self.cursor]
    rows[#rows + 1] = { key = "STEP", label = "STEP", value = st and string.format("%d / %d", self.cursor, n) or (n == 0 and "NO SONG YET" or "NEW (" .. (n + 1) .. ")") }
    if st then
        rows[#rows + 1] = { key = "PATTERN", label = "PATTERN", value = st.slot }
        local loopT = patternLoop(self, st.slot)
        local loops = st.len / loopT
        local shown = (math.abs(loops - math.floor(loops + 0.5)) < 0.01) and string.format("x %d", math.floor(loops + 0.5))
                      or string.format("x %.1f", loops)
        rows[#rows + 1] = { key = "LOOPS", label = "LOOPS", value = shown }
        for t = 1, 4 do
            local tr = Looper.tracks[t]
            rows[#rows + 1] = { key = "IN" .. t, label = t .. " " .. (tr and tr.shortName or ""), kind = "setting",
                                value = st.mutes[t] and "OUT" or "IN" }
        end
        rows[#rows + 1] = { key = "DELETE", label = "DELETE", kind = "setting",
                            value = self.confirmRow == "DELETE" and "RIGHT AGAIN" or "RIGHT: THIS STEP" }
    end
    rows[#rows + 1] = { key = "END", label = "AT THE END", kind = "setting", value = self:setting("atEnd", "STOP") }
    rows[#rows + 1] = { key = "SWITCH", label = "SWITCH ON", kind = "setting", value = self:setting("switchOn", "LOOP END") }
    rows[#rows + 1] = { key = "FADE", label = "FADE TIME", kind = "setting", value = self:setting("fadeBars", 2) .. " BAR" }
    rows[#rows + 1] = { key = "CLEAR", label = "CLEAR SONG", kind = "setting",
                        value = self.confirmRow == "CLEAR" and "RIGHT AGAIN" or "RIGHT: EVERY STEP" }
    return rows
end

local function cycle(list, cur, delta)
    local idx = 1
    for i, v in ipairs(list) do if v == cur then idx = i end end
    return list[((idx - 1 + delta) % #list) + 1]
end

function Song:cycleRow(key, delta)
    local st = self.data.steps[self.cursor]
    if key ~= self.confirmRow then self.confirmRow = nil end
    if key == "STEP" then
        self:moveCursor(delta)
        return
    elseif key == "PATTERN" and st then
        self.undoData = copy(self.data)
        local oldLoop = patternLoop(self, st.slot)
        st.slot = cycle(Patterns.SLOTS, st.slot, delta)
        local newLoop = patternLoop(self, st.slot)
        st.len = math.max(1, math.floor(st.len / oldLoop + 0.5)) * newLoop
        st.start = st.start % newLoop
    elseif key == "LOOPS" and st then
        self.undoData = copy(self.data)
        local loopT = patternLoop(self, st.slot)
        local loops = math.max(1, math.floor(st.len / loopT + 0.5) + delta)
        st.len = math.min(64, loops) * loopT
    elseif key and key:match("^IN%d$") and st then
        local t = tonumber(key:sub(3))
        st.mutes[t] = not st.mutes[t]
    elseif key == "DELETE" and st then
        if delta < 0 then return end
        if self.confirmRow ~= "DELETE" then self.confirmRow = "DELETE" return end
        self.confirmRow = nil
        self:deleteStep()
        return
    elseif key == "END" then
        self.data.atEnd = cycle(self.END_MODES, self:setting("atEnd", "STOP"), delta)
    elseif key == "SWITCH" then
        self.data.switchOn = cycle(self.SWITCH_MODES, self:setting("switchOn", "LOOP END"), delta)
    elseif key == "FADE" then
        self.data.fadeBars = cycle(self.FADE_CHOICES, self:setting("fadeBars", 2), delta)
    elseif key == "CLEAR" then
        if delta < 0 then return end
        if self.confirmRow ~= "CLEAR" then self.confirmRow = "CLEAR" return end
        self.confirmRow = nil
        self:clearSong()
        self.cursor = 1
        Looper:showToast("SONG CLEARED", "warn", require("src.toast").HINT_UNDO)
        return
    end
    self:save()
end


end
