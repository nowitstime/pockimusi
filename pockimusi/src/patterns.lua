-- ============================================================================
-- src/patterns.lua — Pattern slots A–Z: save the loop you have, try another
--
-- A pattern is the whole session as it is now (Session.snapshot): the four
-- tracks with their instruments, sounds, effects and notes, track C's chords,
-- tempo, key and scale. That is also what a scene in song mode will be
-- (FUTURE_PLANS §8.1), so these slots become the song's building blocks.
--
-- Each slot is its own file, pattern_a.txt .. pattern_z.txt, next to the
-- autosave files:  {slot="A",saved=<os.time>,session={...}}
-- Writing one slot can never spoil another. The autosave keeps working as
-- before: it is always the loop on screen, whichever slot it came from.
-- ============================================================================

local Save    = require("src.save")
local Session = require("src.session")
local Looper  = require("src.looper")
local FileWriter = require("src.filewriter")

local Patterns = {
    SLOTS = {},        -- "A" .. "Z"
    PAGE_SIZE = 8,     -- slots per page: one per D-pad direction (A-H, I-P, Q-X, Y-Z)
    writes = {},       -- slot -> how many times its file was written this run
}
for i = 1, 26 do Patterns.SLOTS[i] = string.char(64 + i) end
Patterns.PAGES = math.ceil(#Patterns.SLOTS / Patterns.PAGE_SIZE)

-- Pages of slots: page p holds slots (p - 1) * 8 + 1 .. p * 8 (the last one
-- fewer). pageOf("J") = 2; pageSlot(2, 1) = "I"; pageLabel(2) = "I-P"
function Patterns.indexOf(slot)
    for i, s in ipairs(Patterns.SLOTS) do
        if s == slot then return i end
    end
    return nil
end

function Patterns.pageOf(slot)
    local i = Patterns.indexOf(slot)
    return i and math.floor((i - 1) / Patterns.PAGE_SIZE) + 1 or 1
end

function Patterns.pageSlot(page, n)
    if n < 1 or n > Patterns.PAGE_SIZE then return nil end
    return Patterns.SLOTS[(page - 1) * Patterns.PAGE_SIZE + n]
end

function Patterns.pageLabel(page)
    local first = Patterns.pageSlot(page, 1)
    local last = Patterns.SLOTS[math.min(#Patterns.SLOTS, page * Patterns.PAGE_SIZE)]
    return first == last and first or (first .. "-" .. last)
end

local function log(msg)
    print("[Pockimusi] " .. msg)
end

function Patterns.fileName(slot)
    return "pattern_" .. slot:lower() .. ".txt"
end

function Patterns.isSlot(slot)
    for _, s in ipairs(Patterns.SLOTS) do
        if s == slot then return true end
    end
    return false
end

-- A slot's file as text, or nil, reason
function Patterns.readText(slot)
    local name = Patterns.fileName(slot)
    if not FileWriter:exists(name) then return nil, "empty" end
    local text = FileWriter:read(name)
    if not text then return nil, "unreadable" end
    return text
end

-- Read a slot's file: the decoded { slot, saved, session } table, or nil
-- (nil, reason) when it is missing or unreadable
function Patterns.read(slot)
    local text, reason = Patterns.readText(slot)
    if not text then return nil, reason end
    local data, err = Save.decode(text)
    if type(data) ~= "table" or type(data.session) ~= "table" then
        return nil, err or "not a pattern file"
    end
    return data
end

-- What the slot list shows for one slot:
--   { empty = true }  or  { broken = true }  or
--   { bpm, key, notes, instruments = { "DRUMS", ... }, saved, bars,
--     lanes = { { id, muted, notes = { { from, to }, ... } } x4 } }
-- lanes: where each track's notes sit, as fractions of the loop (0..1), for
-- the little tape deck in the slot list
-- Decoding a file is the slow part, and song mode asks for a summary at every
-- pattern switch and for all 26 on opening its page, while the music plays: a
-- summary is kept for as long as the file's text is the same.
local summaries = {}        -- slot -> { text = the file it was made from, out = summary }
function Patterns.summary(slot)
    local text = Patterns.readText(slot)
    local kept = summaries[slot]
    if kept and text and kept.text == text then return kept.out end
    summaries[slot] = nil
    local data, reason = Patterns.read(slot)
    if not data then
        return (reason == "empty") and { empty = true } or { broken = true }
    end
    local s = data.session
    local Theory = require("src.theory")
    local Instruments = require("src.instruments")
    local root = Theory.NOTE_NAMES[tonumber(s.rootIndex) or 1] or "?"
    local scale = Theory.SCALES[tonumber(s.scaleIndex) or 1]
    local saved = tonumber(data.saved)
    local savedLabel = ""
    if saved and saved > 0 and os and os.date then
        local okD, ds = pcall(os.date, "%b %d  %H:%M", saved)
        if okD and ds then savedLabel = ds:upper() end
    end
    local out = {
        bpm = tonumber(s.bpm) or 0,
        key = root .. " " .. (scale and scale.name or "?"),
        notes = 0,
        instruments = {},
        saved = saved,
        savedLabel = savedLabel,
        bars = (s.bars == 4) and 4 or 2,
        lanes = {},
    }
    local loop = Looper.PPQN * 4 * out.bars
    for i = 1, 4 do
        local t = type(s.tracks) == "table" and s.tracks[i]
        local lane = { notes = {} }
        out.lanes[i] = lane
        if type(t) == "table" then
            local def = type(t.instrumentId) == "string" and Instruments.byId[t.instrumentId]
            out.instruments[#out.instruments + 1] = def and def.name or "?"
            lane.id, lane.muted = def and def.id or nil, (t.muted == true)
            if type(t.events) == "table" then
                out.notes = out.notes + #t.events
                for _, ev in ipairs(t.events) do
                    local tick, len = tonumber(type(ev) == "table" and ev.tick), tonumber(type(ev) == "table" and ev.len) or 0
                    if tick and tick >= 0 and tick < loop then
                        lane.notes[#lane.notes + 1] = { tick / loop, math.min(1, (tick + math.max(0, len)) / loop) }
                    end
                end
            end
        end
    end
    if type(s.lane) == "table" and type(s.lane.events) == "table" then
        out.chords = #s.lane.events
        -- the chord names in order (a run of one chord counts once), for the song strip
        local evs = {}
        for _, ev in ipairs(s.lane.events) do
            local tick = type(ev) == "table" and tonumber(ev.tick)
            if type(ev) == "table" and type(ev.chord) == "table" and tick and tick == tick then
                evs[#evs + 1] = { tick = tick, chord = ev.chord }
            end
        end
        table.sort(evs, function(a, b) return a.tick < b.tick end)
        out.chordNames = {}
        local patRoot = tonumber(s.rootIndex) or Theory.rootIndex
        local patScale = tonumber(s.scaleIndex) or Theory.scaleIndex
        local prevRoot, prevScale = Theory.rootIndex, Theory.scaleIndex
        Theory.rootIndex, Theory.scaleIndex = patRoot, patScale
        for _, ev in ipairs(evs) do
            local ok, name = pcall(Theory.chordName, Theory, ev.chord)
            if ok and out.chordNames[#out.chordNames] ~= name then out.chordNames[#out.chordNames + 1] = name end
        end
        Theory.rootIndex, Theory.scaleIndex = prevRoot, prevScale
    end
    summaries[slot] = { text = text, out = out }
    return out
end

-- Write already-encoded session text into `slot`'s file. Returns true, or
-- false + message.
function Patterns.writeText(slot, text)
    if not Patterns.isSlot(slot) then return false, "no slot " .. tostring(slot) end
    if Patterns.lastWritten then Patterns.lastWritten[slot] = nil end
    Patterns.writes[slot] = (Patterns.writes[slot] or 0) + 1   -- song mode: is a slot read earlier still current?
    local saved = (os and os.time) and os.time() or 0
    local fileText = string.format('{slot="%s",saved=%d,session=%s}', slot, saved, text)
    local name = Patterns.fileName(slot)
    -- written on the file writer's thread; Patterns.read sees it at once.
    -- If the async write fails later on disk, drop lastWritten[slot] so the
    -- next flush retries instead of assuming the pattern is safely saved.
    local written, err = FileWriter:write(name, fileText, function(ok, werr)
        if ok then return end
        log("couldn't write " .. name .. ": " .. tostring(werr))
        if Patterns.lastWritten and Patterns.lastWritten[slot] == text then
            Patterns.lastWritten[slot] = nil
        end
    end)
    if not written then
        log("couldn't write " .. name .. ": " .. tostring(err))
        return false, "SAVE FAILED - SEE LOG"
    end
    return true, #fileText
end

-- The loop on screen as session text, as if it lived in `slot`
local function encodeAs(slot)
    local prev = Session.patternSlot
    -- while a song plays, its mutes are on the tracks: write the pattern's own
    local Song = package.loaded["src.song"]
    local own = Song and Song.mutesToSave and Song:mutesToSave(prev)
    Session.patternSlot = slot
    local ok, text = pcall(function()
        local snap = Session.snapshot()
        if own then
            for i = 1, 4 do snap.tracks[i].muted = own[i] end
        end
        return Save.encode(snap)
    end)
    Session.patternSlot = prev
    if not ok then log("pattern encode failed: " .. tostring(text)) end
    return ok and text or nil
end

-- Save the loop on screen into `slot` and make it the current pattern.
-- Returns true, or false + message.
function Patterns.save(slot)
    if not Patterns.isSlot(slot) then return false, "no slot " .. tostring(slot) end
    local text = encodeAs(slot)
    if not text then return false, "SAVE FAILED - SEE LOG" end
    local ok, err = Patterns.writeText(slot, text)
    if not ok then return false, err end
    Session.patternSlot = slot
    log(string.format("saved %s (%.1f KB)", Patterns.fileName(slot), err / 1024))
    return true
end

-- Copy the loop on screen into another slot; the current pattern stays
function Patterns.copyTo(slot)
    if not Patterns.isSlot(slot) then return false, "no slot " .. tostring(slot) end
    local text = encodeAs(slot)
    if not text then return false, "COPY FAILED - SEE LOG" end
    local ok, err = Patterns.writeText(slot, text)
    if not ok then return false, err end
    return true
end

-- Empty a slot (not the one on screen: it would be written straight back)
function Patterns.clear(slot)
    if not Patterns.isSlot(slot) then return false, "no slot " .. tostring(slot) end
    if slot == Session.patternSlot then return false, "THAT'S THE PATTERN ON SCREEN" end
    if FileWriter:exists(Patterns.fileName(slot)) then FileWriter:remove(Patterns.fileName(slot)) end
    Patterns.writes[slot] = (Patterns.writes[slot] or 0) + 1
    Patterns.lastWritten[slot] = nil
    return true
end

-- Write the loop on screen into its own slot now (before leaving it).
-- Skipped when the slot already holds exactly this.
Patterns.lastWritten = {}
function Patterns.flush()
    local slot = Session.patternSlot
    if not slot then return true end
    local text = encodeAs(slot)
    if not text then return false end
    if Patterns.lastWritten[slot] == text then return true end
    local ok = Patterns.writeText(slot, text)
    if ok then Patterns.lastWritten[slot] = text end
    return ok
end

-- Clear the loop on screen down to its setup: same instruments, sounds,
-- tempo and key; no notes, no chords, no mutes (a new pattern)
function Patterns.blank()
    local Instruments = package.loaded["src.instruments"]
    if Instruments and Instruments.releaseAll then Instruments:releaseAll() end
    Looper:silenceAll()
    for i = 1, #Looper.tracks do
        local t = Looper.tracks[i]
        t.events = {}
        t.muted = false
        Looper:touch(t)
    end
    local lane = Looper:getLane()
    if lane then
        lane.events = {}
        lane.muted = false
        if lane.state then
            lane.state.recTake = nil
            lane.state.holding = nil
            lane.state.gridChord = nil
            lane.state.override = nil
            lane.state.preview = nil
            lane.state.queued = nil
            lane.state.wheelOpen = false
            lane.state.hover = nil
            lane.state.spice = {}
            lane.state.spiceKey = nil
            lane.state.spiceEvents = nil
        end
        Looper:touch(lane)
    end
    Looper.undoStack = {}
end

-- The first slot with no file, or nil
function Patterns.firstEmpty()
    for _, s in ipairs(Patterns.SLOTS) do
        if not FileWriter:exists(Patterns.fileName(s)) then return s end
    end
    return nil
end

-- Living slots: the loop on screen always belongs to a slot. A session from
-- before (no slot) takes the first empty one; with every slot full it stays
-- without one until you go to a slot.
function Patterns.ensureSlot()
    if Session.patternSlot then return Session.patternSlot end
    local s = Patterns.firstEmpty()
    if s then Session.patternSlot = s end      -- its file comes with the next save
    return s
end

-- Go to another slot: the loop on screen is written into its own slot
-- first, so nothing is lost. An empty slot starts a fresh pattern with the
-- same instruments, sounds, tempo and key, and no notes.
function Patterns.goTo(slot)
    if not Patterns.isSlot(slot) then return false, "no slot " .. tostring(slot) end
    if slot == Session.patternSlot then return true end
    local exists = FileWriter:exists(Patterns.fileName(slot))
    if exists then
        local data, reason = Patterns.read(slot)
        if not data then return false, "PATTERN " .. slot .. " COULDN'T BE READ" end
    end
    -- the loop on screen couldn't be kept: don't replace it
    if not Patterns.flush() then return false, "SAVE FAILED - SEE LOG" end
    if exists then
        local ok, err = Patterns.load(slot)
        if not ok then return false, err end
        Looper:showToast("PATTERN " .. slot, "blip")
        return true
    end
    -- empty: same setup, no notes, no chords
    Patterns.blank()
    Session.patternSlot = slot
    Patterns.flush()
    Looper:showToast("NEW PATTERN " .. slot, "blip")
    return true
end

-- Replace the loop on screen with `slot`. Returns true, or false + message.
-- If the file won't restore, the loop on screen is put back as it was.
function Patterns.load(slot)
    local data, reason = Patterns.read(slot)
    if not data then
        return false, (reason == "empty") and ("PATTERN " .. slot .. " IS EMPTY") or ("PATTERN " .. slot .. " COULDN'T BE READ")
    end
    local before = Session.snapshot()
    local called, ok, err = pcall(Session.restore, data.session)
    if not called then ok, err = false, ok end
    if not ok then
        log(Patterns.fileName(slot) .. ": " .. tostring(err))
        pcall(Session.restore, before)
        return false, "PATTERN " .. slot .. " COULDN'T BE LOADED"
    end
    Session.patternSlot = slot
    Looper:showToast("LOADED PATTERN " .. slot, "blip")
    return true
end

return Patterns
