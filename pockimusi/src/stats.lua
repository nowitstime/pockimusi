-- ============================================================================
-- src/stats.lua — Fun stats: what you've played, kept in stats.txt
--
-- Counters for the MY STATS menu page (src/ui/chrome/menu_stats.lua). Three
-- one-line hooks feed it (a note played, a bend, an effect switched on); the
-- rest it works out each frame from what is already there: the transport,
-- the record button, song recording, the key, the tempo, a finished export.
--
-- Cheap while playing: a note is a few table increments with strings that
-- already exist; the key is looked up once a second; the file is written at
-- most every SAVE_EVERY seconds, only when something changed, and on quit.
-- The same for whoever holds the device: these are the device's stats.
-- ============================================================================

local Save = require("src.save")

local math_floor, math_max = math.floor, math.max

local Stats = {
    FILE = "stats.txt",
    SAVE_EVERY = 30.0,

    data = nil,            -- the saved counters (see fresh())
    sessionNotes = 0,      -- notes since this boot
    dirty = false,
    sinceSave = 0.0,
    jamRun = 0.0,          -- seconds the transport has been running without a stop
    keyAcc = 0.0,          -- playing seconds not yet credited to a key
    wasRecording = false,
    recordedNotes = false, -- a note went in while the record button was held
    wasSongRecording = false,
    lastExportJob = nil,
}

local function fresh()
    return {
        version = 1,
        notes = 0,             -- notes you played (live, not playback)
        notesBy = {},          -- instrument id -> notes
        soundBy = {},          -- patch / drum / break id -> notes
        trackNotes = { 0, 0, 0, 0 },
        bends = 0,             -- D-pad bends while a note was held
        loops = 0,             -- record takes that kept at least one note
        songs = 0,             -- song recordings finished
        exports = 0,           -- loops exported to .wav
        fxOn = {},             -- effect id -> times switched on
        keySec = {},           -- "C MAJ" -> seconds played in it
        appSec = 0.0,          -- seconds with the app open
        jamSec = 0.0,          -- seconds with the transport running
        longestJam = 0.0,
        fastestBpm = 0,
        boots = 0,
        days = 0,
        firstDay = nil,        -- "2026-12-02"
        lastDay = nil,
        found = {},            -- FOUND star id -> 1 once this device has done it
        foundSeen = {},        -- FOUND star id -> 1 once its star has been watched lighting
    }
end

local function today()
    return (os and os.date) and os.date("%Y-%m-%d") or nil
end

-- Bring a decoded table up to the current shape (missing or damaged fields
-- start from zero rather than breaking the page)
local function sanitize(raw)
    local d = fresh()
    if type(raw) ~= "table" then return d end
    for k, v in pairs(d) do
        local r = raw[k]
        if type(v) == "number" and type(r) == "number" and r == r and r >= 0 and r < math.huge then
            d[k] = r
        elseif type(v) == "table" and type(r) == "table" then
            for kk, vv in pairs(r) do
                if type(vv) == "number" and vv == vv and vv >= 0 and vv < math.huge then
                    if type(v[1]) == "number" then
                        if type(kk) == "number" and kk >= 1 and kk <= #v then v[kk] = vv end
                    elseif type(kk) == "string" then
                        v[kk] = vv
                    end
                end
            end
        elseif v == nil and type(r) == "string" then
            d[k] = r
        end
    end
    if type(raw.firstDay) == "string" then d.firstDay = raw.firstDay end
    if type(raw.lastDay) == "string" then d.lastDay = raw.lastDay end
    return d
end

-- ---------------------------------------------------------------------------
-- Boot and saving
-- ---------------------------------------------------------------------------
function Stats:load()
    local fs = love and love.filesystem
    local raw
    if fs and fs.getInfo and fs.getInfo(self.FILE) then
        local ok, text = pcall(fs.read, self.FILE)
        if ok and type(text) == "string" then raw = Save.decode(text) end
    end
    self.data = sanitize(raw)
    self.sessionNotes = 0
    self.jamRun, self.keyAcc, self.sinceSave = 0.0, 0.0, 0.0
    self.wasRecording, self.recordedNotes, self.wasSongRecording = false, false, false
    self.layering, self.lastTrack = false, nil
    self.lastExportJob = nil

    local d = self.data
    d.boots = d.boots + 1
    local day = today()
    if day and d.lastDay ~= day then
        d.days = d.days + 1
        d.lastDay = day
        d.firstDay = d.firstDay or day
    end
    -- Written with the next real change, or on quit: an untouched session
    -- writes nothing while it runs (the same rule as the autosave)
    self.dirty = false
    self.bootPending = true
end

-- Write stats.txt if anything changed (or this boot isn't counted on disk yet)
function Stats:save()
    if not (self.data and (self.dirty or self.bootPending)) then return false end
    local fs = love and love.filesystem
    if not (fs and fs.write) then return false end
    local okEnc, text = pcall(Save.encode, self.data)
    if not okEnc or type(text) ~= "string" then return false end
    -- on the file writer's thread (src/filewriter.lua); if the card refuses
    -- it, the stats count as changed again and the next save retries
    local written = require("src.filewriter"):write(self.FILE, text, function(ok)
        if not ok then self.dirty = true end
    end)
    if written then
        self.dirty, self.bootPending, self.sinceSave = false, false, 0.0
        return true
    end
    return false
end

local function ensure(self)
    if not self.data then self.data = fresh() end
    return self.data
end

-- ---------------------------------------------------------------------------
-- Hooks
-- ---------------------------------------------------------------------------

-- The sound a note used: the patch, the drum pad's sound, or the break
local function soundOf(def, track, ev)
    local st = track and track.state
    if not st then return nil end
    if st.patch then return st.patch end
    if def and def.getPadSound and ev and ev.action then
        local snd = def:getPadSound(st, ev.action)
        return snd and snd.id
    end
    return st.breakId
end

-- FOUND (MENU -> HELP -> FOUND, src/ui/chrome/menu_help.lua): the first time
-- this device does each of these, its star lights. Nothing is locked by them.
Stats.FOUND_IDS = { "PLAY", "RECORD", "TRACKS", "LAYER", "SOUND", "CHORDS", "FX",
                    "CLOCK", "UNDO", "MIX", "BEND", "SONG" }
local FOUND_PAGES = { TRACK = "SOUND", TRANSPORT = "CLOCK", FX = "FX", MIX = "MIX" }

function Stats:find(id)
    local d = ensure(self)
    if d.found[id] then return false end
    d.found[id] = 1
    self.dirty = true
    return true
end

function Stats:isFound(id)
    return ensure(self).found[id] ~= nil
end

-- The stars found since the FOUND page was last open, now counted as seen:
-- a set of ids, or nil when there are none
function Stats:takeNewFound()
    local d, new = ensure(self), nil
    for _, id in ipairs(self.FOUND_IDS) do
        if d.found[id] and not d.foundSeen[id] then
            new = new or {}
            new[id], d.foundSeen[id] = true, 1
            self.dirty = true
        end
    end
    return new
end

-- A note you played (from Instruments:playNote / holdNote)
function Stats:note(track, ev, def)
    local d = ensure(self)
    if not d.found.PLAY or not d.found.CHORDS then
        self:find((track and track.isLane) and "CHORDS" or "PLAY")
    end
    d.notes = d.notes + 1
    self.sessionNotes = self.sessionNotes + 1
    local id = track and track.instrumentId
    if id then d.notesBy[id] = (d.notesBy[id] or 0) + 1 end
    local slot = track and track.slot
    if slot and d.trackNotes[slot] then d.trackNotes[slot] = d.trackNotes[slot] + 1 end
    local snd = soundOf(def, track, ev)
    if snd then d.soundBy[snd] = (d.soundBy[snd] or 0) + 1 end
    local Input = package.loaded["src.input"]
    if Input and Input.isRecording and Input:isRecording() then
        -- First note on the same frame recording started (before Stats:update
        -- sees the transition and before Looper:recordEvent appends this note)
        if not self.wasRecording and not self.recordedNotes then
            self.layering = track and track.events and #track.events > 0 or false
        end
        self.recordedNotes = true
    end
    self.dirty = true
end

-- A bend while a note sounds (from the held-note handle)
function Stats:bend()
    local d = ensure(self)
    d.bends = d.bends + 1
    if not d.found.BEND then self:find("BEND") end
    self.dirty = true
end

-- An effect switched on (from the track FX toggles)
function Stats:fxOn(fxId)
    if not fxId then return end
    local d = ensure(self)
    d.fxOn[fxId] = (d.fxOn[fxId] or 0) + 1
    self.dirty = true
end

-- ---------------------------------------------------------------------------
-- Per frame
-- ---------------------------------------------------------------------------
function Stats:update(dt)
    local d = ensure(self)
    dt = dt or 0
    d.appSec = d.appSec + dt

    -- Jamming: the transport runs over a loop with notes in it (an empty
    -- loop ticking along on boot is not a jam)
    local Looper = package.loaded["src.looper"]
    local jamming = false
    if Looper and Looper.playing then
        for _, t in ipairs(Looper.tracks or {}) do
            if t.events and #t.events > 0 then jamming = true; break end
        end
    end
    if jamming then
        d.jamSec = d.jamSec + dt
        self.jamRun = self.jamRun + dt
        if self.jamRun > d.longestJam then d.longestJam = self.jamRun end
        local bpm = math_floor((Looper.bpm or 0) + 0.5)
        if bpm > d.fastestBpm then d.fastestBpm = bpm end
        self.keyAcc = self.keyAcc + dt
        if self.keyAcc >= 1.0 then
            local Theory = package.loaded["src.theory"]
            local key = Theory and Theory.getKeyLabel and Theory:getKeyLabel()
            if key then d.keySec[key] = (d.keySec[key] or 0) + self.keyAcc end
            self.keyAcc = 0.0
        end
        self.dirty = true
    else
        self.jamRun = 0.0
    end

    -- Bends: a D-pad press while a note of yours is held on a bending instrument
    local Instruments = package.loaded["src.instruments"]
    local Input0 = package.loaded["src.input"]
    if Instruments and Instruments.held and Input0 and Input0.pressed and Looper then
        local held = Instruments.held[Looper.activeTrack]
        if held and #held > 0 then
            local def = Instruments.getTrackInstrument and Instruments:getTrackInstrument(Looper.activeTrack)
            if def and (def.bendTo or def.id == "slide") then
                local p = Input0.pressed
                if p.UP or p.DOWN or p.LEFT or p.RIGHT then self:bend() end
            end
        end
    end

    -- A record take ends: count it if a note went in (FOUND: RECORD; LAYER
    -- when the track already had notes before the take)
    local Input = package.loaded["src.input"]
    local rec = Input and Input.isRecording and Input:isRecording() or false
    if self.wasRecording and not rec then
        if self.recordedNotes then
            d.loops = d.loops + 1; self.dirty = true
            if not d.found.RECORD then self:find("RECORD") end
            if self.layering and not d.found.LAYER then self:find("LAYER") end
        end
        self.recordedNotes = false
    elseif rec and not self.wasRecording then
        -- If a note already arrived on this same frame, Stats:note() captured
        -- layering before the event was appended and marked recordedNotes.
        if not self.recordedNotes then
            local t = Looper and Looper.tracks and Looper.tracks[Looper.activeTrack]
            self.layering = t and t.events and #t.events > 0 or false
        end
    end
    self.wasRecording = rec

    -- FOUND: the pages, a second track, song mode
    local Modes = package.loaded["src.modes"]
    local page = Modes and FOUND_PAGES[Modes.current]
    if page and not d.found[page] then self:find(page) end
    if Looper then
        if self.lastTrack and Looper.activeTrack ~= self.lastTrack and not d.found.TRACKS then
            self:find("TRACKS")
        end
        self.lastTrack = Looper.activeTrack
    end

    local Song = package.loaded["src.song"]
    if Song and Song.isOn and Song:isOn() and not d.found.SONG then self:find("SONG") end
    local songRec = Song and Song.recording and true or false
    if self.wasSongRecording and not songRec then d.songs = d.songs + 1; self.dirty = true end
    self.wasSongRecording = songRec

    local Menu = package.loaded["src.menu"]
    local job = Menu and Menu.exportJob
    if job and job.state == "done" and job ~= self.lastExportJob then
        self.lastExportJob = job
        d.exports = d.exports + 1
        self.dirty = true
    end

    self.sinceSave = self.sinceSave + dt
    if self.dirty and self.sinceSave >= self.SAVE_EVERY then self:save() end   -- boot count rides along
end

-- ---------------------------------------------------------------------------
-- Reading (for the page)
-- ---------------------------------------------------------------------------

-- The biggest entry of a { key -> number } table: key, value
local function top(t)
    local bestK, bestV = nil, 0
    for k, v in pairs(t or {}) do
        if v > bestV or (v == bestV and bestK and tostring(k) < tostring(bestK)) then
            bestK, bestV = k, v
        end
    end
    return bestK, bestV
end
Stats.top = top

-- Instruments by notes, most first: { { id, notes } ... }
function Stats:ranking()
    local d = ensure(self)
    local list = {}
    for id, n in pairs(d.notesBy) do
        if n > 0 then list[#list + 1] = { id = id, notes = n } end
    end
    table.sort(list, function(a, b)
        if a.notes ~= b.notes then return a.notes > b.notes end
        return a.id < b.id
    end)
    return list
end

-- Pattern slots with something saved in them
function Stats:patternsSaved()
    local Patterns = package.loaded["src.patterns"] or require("src.patterns")
    local fs = love and love.filesystem
    if not (fs and fs.getInfo) then return 0 end
    local FileWriter = require("src.filewriter")
    local n = 0
    for _, slot in ipairs(Patterns.SLOTS) do
        if FileWriter:exists(Patterns.fileName(slot)) then n = n + 1 end
    end
    return n
end

-- "1H 05M", "12M 30S", "45S"
function Stats.formatTime(sec)
    sec = math_max(0, math_floor(sec or 0))
    local h, m, s = math_floor(sec / 3600), math_floor(sec / 60) % 60, sec % 60
    if h > 0 then return string.format("%dH %02dM", h, m) end
    if m > 0 then return string.format("%dM %02dS", m, s) end
    return string.format("%dS", s)
end

-- 1234 -> "1,234"
function Stats.formatCount(n)
    local s = tostring(math_floor(n or 0))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

return Stats
