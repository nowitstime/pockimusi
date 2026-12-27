-- ============================================================================
-- src/menu.lua — The menu: hold SELECT + START for about a second
--
-- The music keeps playing underneath; the instrument is blocked while the
-- menu is up.
--
--   UP / DOWN     move
--   B             choose (on a full slot: press again to confirm)
--   LEFT / RIGHT  change a value (fonts)
--   A             back (closes from the top list)
--   START         close
--
-- Items:
--   GO TO PATTERN switch to slot A–Z (a page of 8 at a time, L1 / R1 turn it); the loop on screen is kept in its own
--                 slot first (living slots, src/patterns.lua). An empty slot
--                 starts a new pattern with the same setup
--   COPY PATTERN  the loop on screen into another slot (asks if it's full)
--   CLEAR PATTERN empty a slot (asks first; not the one on screen)
--   SONG MODE     on / off (PHASE_M)
--   FONTS         the font set (src/ui/fonts.lua), changed live
--   LOOK          the settings pages' style, to compare on the device
--                 (src/ui/chrome/modeplate.lua), changed live
--   PLATE: ...    test settings for the PLATE look: D-pad, labels, emblem
--
-- Opening waits until every button is let go, so the hold that opened it
-- does nothing inside; closing waits too, so the button that closed it does
-- nothing outside (a START release is not a play / pause tap).
-- ============================================================================

local Input    = require("src.input")
local Looper   = require("src.looper")
local Session  = require("src.session")
local Patterns = require("src.patterns")
local Song     = require("src.song")

local Menu = {
    HOLD = 0.3,              -- seconds SELECT + START are held to open (just past a tap)
    MESSAGE_TIME = 2.4,

    ITEMS = {
        { id = "GOTO",       label = "GO TO PATTERN",   hint = "SWITCH - NOTHING IS LOST" },
        { id = "COPY",       label = "COPY PATTERN",    hint = "THIS LOOP INTO ANOTHER SLOT" },
        { id = "CLEAR",      label = "CLEAR PATTERN",   hint = "EMPTY A SLOT" },
        { id = "EXPORT_WAV", label = "EXPORT LOOP WAV", hint = "RENDER THIS LOOP TO A 44.1 KHZ STEREO .WAV" },
        { id = "SONG",       label = "SONG MODE",       hint = "THE S PAGE: PERFORM A SONG FROM YOUR PATTERNS" },
        { id = "FONTS",      label = "FONTS",           hint = "LEFT / RIGHT TO CHANGE" },
        { id = "OPT", key = "MOTION", label = "MOTION",      hint = "PAGE TRANSITIONS, RIPPLES AND BEAT PULSE" },
        { id = "OPT", key = "BOOT",   label = "BOOT SCREEN", hint = "SHOW CONSTELLATION INTRO ON LAUNCH" },
        { id = "OPT", key = "STATS",  label = "PERF METER",  hint = "ON: FPS, CPU AND BATTERY IN THE CORNER; FULL: FRAME COST, CACHE, CLOCKS AND POWER" },
        { id = "HELP",       label = "HELP",            hint = "EVERY CONTROL, AND WHAT THIS DEVICE HAS FOUND" },
        { id = "MY_STATS",   label = "MY STATS",        hint = "NOTES, JAMS AND FAVOURITES SO FAR" },
        { id = "TESTING",    label = "TESTING",         hint = "VISUAL & AUDIO TEST OPTIONS" },
        { id = "QUIT",       label = "QUIT",            hint = "SAVE AND EXIT POCKIMUSI" },
    },

    HELP_ITEMS = {
        { id = "CONTROLS",   label = "CONTROLS",        hint = "EVERY CONTROL ON ONE PAGE" },
        { id = "FOUND",      label = "FOUND",           hint = "A STAR MAP OF WHAT THIS DEVICE HAS DONE" },
    },

    TEST_ITEMS = {
        { id = "OPT", key = "ORNAMENT", label = "ORNAMENT",       hint = "ENGRAVED CORNERS AND TITLE PLAQUE" },
        { id = "OPT", key = "PAGES",    label = "PAGES: STAGE",   hint = "SETTINGS PAGES: SILVER OUTLINES, GREYED, OR FULL COLOUR" },
        { id = "OPT", key = "DRUMS",    label = "DRUMS: COLOUR",  hint = "TRY A COLOUR FOR DRUMS SO RED MEANS RECORD" },
        { id = "OPT", key = "TRACKMOVE", label = "TRACK MOVE",    hint = "SELECT: NEXT TRACK FROM BELOW (LIST), ABOVE (DROP), SIDEWAYS (SCROLL, SLIDE) OR FADED" },
        { id = "BOOT_PREVIEW",          label = "BOOT PREVIEW",   hint = "PLAY THE BOOT SCREEN ANIMATION NOW" },
        { id = "OPT", key = "LANES",    label = "DECK: LANES",    hint = "EVEN LANES, OR THE SELECTED ONE OPENS UP" },
        { id = "OPT", key = "ROWS",     label = "DECK: ROWS",     hint = "HITS ON THE CENTRE LINE OR ON THEIR BUTTON'S ROW" },
        { id = "OPT", key = "INK",      label = "DECK: NOTES",    hint = "STAR-RIBBON OR STAR-THREAD HELD NOTES" },
        { id = "OPT", key = "BEND",     label = "DECK: BENDS",    hint = "HOW BENDS DRAW ON HELD NOTES" },
        { id = "OPT", key = "LIFE",     label = "DECK: LIFE",     hint = "NOTES FLARE, RING OR GLOW AS THEY PLAY" },
        { id = "OPT", key = "HINTS",    label = "FOOTER: HINTS",  hint = "FOOTER HINT STRIP STYLE" },
        { id = "OPT", key = "LAYOUT",   label = "SCREEN: LAYOUT", hint = "SHOULDERS IN THE TOP CORNERS, HINTS ON THE FLOOR" },
        { id = "OPT", key = "FILL",     label = "HOLDS: FILL",    hint = "A HELD KEY'S CAP FILLS; START PAUSE SAYS CLOCK WHILE HELD" },
        { id = "OPT", key = "DOOR",     label = "TEMPO: DOOR",    hint = "CORNERS: THE TEMPO LIGHTS WHILE START IS HELD; ON ALSO SHOWS A START CAP" },
        { id = "OPT", key = "TOASTS",   label = "TOASTS",         hint = "CORNERS: QUIET LETS THE CORNERS SAY WHAT TOASTS REPEATED" },
        { id = "OPT", key = "TRACKC",   label = "TRACK C: MARK",  hint = "CORNERS: TRACK C AS ITS LETTER OR THREE STARS" },
        { id = "OPT", key = "TOPBAR",   label = "TOP BAR: MIDDLE", hint = "CORNERS: NO CHORD PILL; PULSE = ONE LINE AND A BEAT STAR; BARE = TEMPO AND KEY" },
        { id = "OPT", key = "STAR",     label = "TOP BAR: STAR",  hint = "PULSE: ONE SWELLS ON THE BAR'S FIRST BEAT; BEAT ON EVERY BEAT" },
        { id = "OPT", key = "LINE",     label = "TOP BAR: LINE",  hint = "PULSE AND BARE: A FAINT LINE UNDER THE TEMPO THAT START'S HOLD FILLS" },
        { id = "OPT", key = "CLOCKHINT", label = "CLOCK HINT",    hint = "CORNERS: WHEN NOTHING IS PRESSED, HOLD SELECT SOUND TAKES TURNS WITH HOLD START CLOCK" },
        { id = "OPT", key = "UNDOHINT", label = "UNDO HINT",      hint = "CORNERS: FOR A FEW SECONDS AFTER A TAKE, THE FLOOR SAYS HOW TO UNDO IT" },
        { id = "OPT", key = "CHVIEW",   label = "CHORDS: VIEW",   hint = "TRACK C: THE LANE AS A RING, A GRID OF BARS, OR THE CLASSIC CHART" },
        { id = "OPT", key = "CHX",      label = "CHORDS: X",      hint = "TRACK C: LIST = TAP X FOR PROGRESSIONS; WHEEL = HOLD X, TAP STAMPS" },
        { id = "OPT", key = "CHSTARS",  label = "CHORDS: STARS",  hint = "TRACK C: THE LANE'S CHORDS DRAWN AS A CONSTELLATION ON THE D-PAD" },
        { id = "OPT", key = "CHFIT",    label = "CHORDS: FIT",    hint = "TRACK C: THE D-PAD LIGHTS THE CHORDS THAT FIT WHERE B WRITES" },
        { id = "OPT", key = "CHDPAD",   label = "CHORDS: D-PAD",  hint = "TRACK C: THE D-PAD SHOWS CHORD NAMES OR NUMERALS" },
        { id = "OPT", key = "CACHE",    label = "PANEL CACHE",    hint = "KEEP STILL PARTS OF THE SCREEN AS PICTURES; OFF DRAWS EVERYTHING EVERY FRAME" },
        { id = "PERF_BENCH",            label = "PERF BENCH",     hint = "MEASURE FRAME COST AND POWER, PANEL CACHE ON VS OFF (~45 S)" },
        { id = "MSAA",                  label = "SMOOTHING",      hint = "EDGE SMOOTHING (MSAA): AUTO, OFF, 2X OR 4X ON NEXT BOOT" },
        { id = "AUDIO_BENCH",           label = "AUDIO BENCH",    hint = "V2 C99 DSP BENCHMARK & DIAGNOSTICS" },
        { id = "SOUND_CHECK",           label = "SOUND CHECK",    hint = "A/B EVERY SOUND, V1 VS V2" },
        { id = "AUDIO_ENGINE",          label = "AUDIO ENGINE",   hint = "V2 (DEFAULT) OR V1 ON NEXT BOOT" },
        { id = "AUDIO_SHIM",            label = "AUDIO SHIM",     hint = "V2 OUTPUT: QUEUEABLE (A) OR MINIAUDIO (B)" },
    },

    open = false,
    closing = false,         -- closed; waiting for every button to be let go
    waitRelease = false,     -- just opened; waiting for every button to be let go
    page = "ROOT",           -- ROOT, TESTING, GOTO, COPY, CLEAR, BENCH, EXPORT, SOUND_CHECK, MY_STATS,
                             -- HELP, CONTROLS, FOUND
    row = 1,                 -- cursor on the top list
    testRow = 1,             -- cursor on the Testing submenu
    helpRow = 1,             -- cursor on the Help list
    foundRow = 1,            -- the star under the cursor on FOUND (Chrome.FOUND_STARS)
    statsView = "RACE",      -- MY STATS: RACE (instruments by notes) or TALLIES
    statsAge = 0.0,          -- seconds since the race (re)started
    slotRow = 1,             -- cursor on the slot list
    confirm = nil,           -- the slot waiting for a second B
    slots = {},              -- slot -> Patterns.summary, read when a slot list opens
    benchResult = nil,       -- last result from Synth:runAudioBench()
    benchDiag = nil,         -- last snapshot from Synth:getAudioDiagnostics()
    benchBlock = 256,        -- last benchmarked block size in frames
    benchScene = "typical",  -- "typical" or "heavy"
    exportRow = 1,           -- EXPORT page cursor: 1 = MODE, 2 = BIT DEPTH
    exportModeIdx = 1,       -- 1 = SEAMLESS LOOP, 2 = LOOP + TAIL
    exportBitIdx = 1,        -- 1 = 16-BIT, 2 = 24-BIT
    exportJob = nil,         -- active or last WavExport job
    exportInfo = nil,        -- snapshot summary for EXPORT page
    exportAvail = true,      -- whether libpockidsp is available for offline export
    exportAvailErr = nil,
    message = nil,           -- a line under the list, and how long it stays
    messageTimer = 0.0,
}

local function anyDown()
    for _, btn in ipairs(Input.BUTTON_LIST) do
        if Input.down[btn] then return true end
    end
    return false
end

local function wrap(i, n)
    return ((i - 1) % n) + 1
end

function Menu:isActive()
    return self.open or self.closing
end

function Menu:say(text)
    self.message, self.messageTimer = text, self.MESSAGE_TIME
end

function Menu:openMenu()
    self.open, self.closing, self.waitRelease = true, false, true
    self.page, self.row, self.confirm = "ROOT", 1, nil
    self.message, self.messageTimer = nil, 0.0
end

-- Close; `toast` shows in the footer once the menu is gone
function Menu:close(toast)
    if self.page == "SOUND_CHECK" then
        local SC = package.loaded["src.soundcheck"]
        if SC and SC.active then SC:close() end
    elseif self.page == "EXPORT" then
        if self.exportJob and self.exportJob:isRunning() then
            self.exportJob:cancel()
        elseif not toast and self.exportJob and self.exportJob.state == "done" and self.exportJob.relPath then
            toast = "SAVED " .. self.exportJob.relPath
        end
    end
    self.open, self.closing, self.confirm = false, true, nil
    if toast then Looper:showToast(toast) end
end

function Menu:refreshSlots()
    self.slots = {}
    for _, s in ipairs(Patterns.SLOTS) do
        self.slots[s] = Patterns.summary(s)
    end
end

-- The slot the cursor starts on: going to, the current pattern; copying,
-- the first empty slot; clearing, the first full one that isn't on screen
local function startRow(menu, page)
    if page == "GOTO" then
        for i, s in ipairs(Patterns.SLOTS) do
            if s == Session.patternSlot then return i end
        end
    end
    for i, s in ipairs(Patterns.SLOTS) do
        local sum = menu.slots[s]
        if sum and s ~= Session.patternSlot and (sum.empty == true) == (page == "COPY") then return i end
    end
    return 1
end

function Menu:openSlots(page)
    Patterns.flush()             -- so the list shows the pattern on screen as it is
    self:refreshSlots()
    self.page, self.confirm = page, nil
    self.slotRow = startRow(self, page)
end

function Menu:openStats()
    self.page, self.confirm = "MY_STATS", nil
    self.statsView, self.statsAge = "RACE", 0.0
    self.statsPatterns = require("src.stats"):patternsSaved()
end

function Menu:openTesting()
    self.page, self.confirm = "TESTING", nil
end

function Menu:openHelp()
    self.page, self.confirm = "HELP", nil
end

function Menu:changeFonts(dir)
    local label = require("src.ui.chrome"):cycleFonts(dir)
    self:say(label)
end

function Menu:runBench(blockFrames, scene)
    local Synth = require("src.synth")
    self.benchBlock  = blockFrames or self.benchBlock or 256
    self.benchScene  = scene or self.benchScene or "typical"
    local clock = love and love.timer and love.timer.getTime
    local t0 = clock and clock() or 0
    self.benchResult = Synth:runAudioBench(1.0, self.benchBlock, self.benchScene)
    local tookMs = clock and (clock() - t0) * 1000.0 or 0
    self.benchDiag   = Synth:getAudioDiagnostics()
    local r = self.benchResult
    if r and r.ok then
        self:say(string.format("%s %df: %.1f%% CPU - %s",
            self.benchScene:upper(), self.benchBlock, r.cpuPct,
            r.pass and "PASS" or "FAIL"))
        -- The app stands still while the bench runs (on purpose): the log
        -- says so, next to the result, so the pause isn't taken for lag
        if print then
            print(string.format("[Pockimusi] audio bench %s %d frames: %.1f%% CPU (limit %.0f%%) %s, "
                .. "silent %.1f%%, idle %.2f ms/s, took %.0f ms (the app waits while it runs)",
                tostring(r.scene or self.benchScene), self.benchBlock, r.cpuPct or 0, r.gatePct or 0,
                r.pass and "PASS" or "FAIL", r.silentCpuPct or 0, r.idleMs or 0, tookMs))
        end
    else
        self:say("NATIVE LIB NOT FOUND IN libs/")
    end
end

function Menu:openBench(blockFrames, scene)
    self.page, self.confirm = "BENCH", nil
    self:runBench(blockFrames or 256, scene or "typical")
end

function Menu:openSoundCheck()
    self.page, self.confirm = "SOUND_CHECK", nil
    require("src.soundcheck"):open()
end

function Menu:openExport()
    local WavExport = require("src.export.wav")
    self.page, self.confirm = "EXPORT", nil
    self.exportRow = 1
    self.exportJob = nil
    self.exportInfo = WavExport.describeSnapshot()
    self.exportAvail, self.exportAvailErr = WavExport.isAvailable()
end

function Menu:startExport()
    local WavExport = require("src.export.wav")
    self.exportInfo = WavExport.describeSnapshot()
    self.exportAvail, self.exportAvailErr = WavExport.isAvailable()
    if not self.exportAvail then
        self:say("NATIVE DSP LIBRARY NOT FOUND")
        return
    end
    local mode = (WavExport.MODES[self.exportModeIdx] or WavExport.MODES[1]).id
    local bitDepth = WavExport.BIT_DEPTHS[self.exportBitIdx] or 16
    self.exportJob = WavExport.startLoopExport({
        mode = mode,
        bitDepth = bitDepth,
    })
    if self.exportJob.state == "error" then
        self:say("EXPORT FAILED: " .. tostring(self.exportJob.err))
    end
end

-- ---------------------------------------------------------------------------
-- Pages
-- ---------------------------------------------------------------------------
local function updateRoot(menu)
    local n = #menu.ITEMS
    if Input.repeated.UP then menu.row = wrap(menu.row - 1, n); menu.confirm = nil end
    if Input.repeated.DOWN then menu.row = wrap(menu.row + 1, n); menu.confirm = nil end
    local item = menu.ITEMS[menu.row]

    if item.id == "FONTS" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:changeFonts(Input.pressed.LEFT and -1 or 1)
    end
    if item.id == "OPT" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:say(require("src.ui.chrome"):cycleMockOpt(item.key, Input.pressed.LEFT and -1 or 1))
    end
    if item.id == "SONG" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        Song:setOn(not Song:isOn())
        menu:say(Song:isOn() and "SONG MODE ON - SELECT TAPS REACH S" or "SONG MODE OFF")
    end

    if Input.pressed.A then return menu:close() end
    if not Input.pressed.B then return end
    if item.id == "GOTO" or item.id == "COPY" or item.id == "CLEAR" then
        menu:openSlots(item.id)
    elseif item.id == "EXPORT_WAV" then
        menu:openExport()
    elseif item.id == "TESTING" then
        menu:openTesting()
    elseif item.id == "MY_STATS" then
        menu:openStats()
    elseif item.id == "HELP" then
        menu:openHelp()
    elseif item.id == "FONTS" then
        menu:changeFonts(1)
    elseif item.id == "OPT" then
        menu:say(require("src.ui.chrome"):cycleMockOpt(item.key, 1))
    elseif item.id == "SONG" then
        Song:setOn(not Song:isOn())
        if Song:isOn() then
            Song:goToPage()
            return menu:close("SONG MODE ON - THIS IS S")
        end
        return menu:close("SONG MODE OFF")
    elseif item.id == "QUIT" then
        if menu.confirm ~= "QUIT" then
            menu.confirm = "QUIT"
            return menu:say("B AGAIN TO QUIT")
        end
        menu.confirm = nil
        if love and love.event and love.event.quit then love.event.quit() end
    end
end

local function updateTesting(menu)
    local n = #menu.TEST_ITEMS
    if Input.repeated.UP then menu.testRow = wrap(menu.testRow - 1, n); menu.confirm = nil end
    if Input.repeated.DOWN then menu.testRow = wrap(menu.testRow + 1, n); menu.confirm = nil end
    local item = menu.TEST_ITEMS[menu.testRow]

    if item.id == "OPT" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:say(require("src.ui.chrome"):cycleMockOpt(item.key, Input.pressed.LEFT and -1 or 1))
    end
    if item.id == "AUDIO_ENGINE" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:say(require("src.ui.display"):cycleAudioEngine())
    end
    if item.id == "AUDIO_SHIM" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:say(require("src.ui.display"):cycleAudioShim())
    end
    if item.id == "MSAA" and (Input.pressed.LEFT or Input.pressed.RIGHT) then
        menu:say(require("src.ui.display"):cycleMSAA(Input.pressed.LEFT and -1 or 1))
    end

    if Input.pressed.A then
        menu.page, menu.confirm = "ROOT", nil
        return
    end
    if not Input.pressed.B then return end
    if item.id == "AUDIO_BENCH" then
        menu:openBench(256)
    elseif item.id == "SOUND_CHECK" then
        menu:openSoundCheck()
    elseif item.id == "AUDIO_ENGINE" then
        menu:say(require("src.ui.display"):cycleAudioEngine())
    elseif item.id == "AUDIO_SHIM" then
        menu:say(require("src.ui.display"):cycleAudioShim())
    elseif item.id == "MSAA" then
        menu:say(require("src.ui.display"):cycleMSAA(1))
    elseif item.id == "PERF_BENCH" then
        require("src.perfbench"):start()
        return menu:close()
    elseif item.id == "BOOT_PREVIEW" then
        local Chrome = require("src.ui.chrome")
        Chrome.bootPreview = true
        Chrome:startBoot()
        return menu:close()
    elseif item.id == "OPT" then
        menu:say(require("src.ui.chrome"):cycleMockOpt(item.key, 1))
    end
end

local function updateHelp(menu)
    local n = #menu.HELP_ITEMS
    if Input.repeated.UP then menu.helpRow = wrap(menu.helpRow - 1, n) end
    if Input.repeated.DOWN then menu.helpRow = wrap(menu.helpRow + 1, n) end
    if Input.pressed.A then
        menu.page = "ROOT"
        return
    end
    if Input.pressed.B then
        local item = menu.HELP_ITEMS[menu.helpRow]
        menu.page = item.id
        if item.id == "FOUND" then menu.foundRow = 1 end
    end
end

-- CONTROLS and FOUND: A goes back to the Help list; on FOUND the D-pad moves
-- between stars
local function updateHelpPage(menu)
    if Input.pressed.A then
        menu.page = "HELP"
        return
    end
    if menu.page == "FOUND" then
        for _, dir in ipairs({ "UP", "DOWN", "LEFT", "RIGHT" }) do
            if Input.repeated[dir] then
                menu.foundRow = require("src.ui.chrome"):foundMove(menu.foundRow, dir)
            end
        end
    end
end

local function updateStats(menu, dt)
    menu.statsAge = menu.statsAge + (dt or 0)
    if Input.pressed.A then
        menu.page, menu.confirm = "ROOT", nil
        return
    end
    if Input.pressed.LEFT or Input.pressed.RIGHT or Input.pressed.L1 or Input.pressed.R1 then
        menu.statsView = (menu.statsView == "RACE") and "TALLIES" or "RACE"
        menu.statsAge = 0.0
    end
    if Input.pressed.B then menu.statsAge = 0.0 end   -- run the race again
end

local function updateSlots(menu)
    local n = #Patterns.SLOTS
    if Input.repeated.UP or Input.repeated.DOWN then
        menu.slotRow = wrap(menu.slotRow + (Input.repeated.UP and -1 or 1), n)
        menu.confirm = nil
    end
    -- L1 / R1: the page before / after, on the same row of it
    if (Input.pressed.L1 or Input.pressed.R1) and not (Input.pressed.L1 and Input.pressed.R1) then
        local size = Patterns.PAGE_SIZE
        local page = math.floor((menu.slotRow - 1) / size)
        local pages = Patterns.PAGES
        page = (page + (Input.pressed.L1 and -1 or 1)) % pages
        menu.slotRow = math.min(n, page * size + (menu.slotRow - 1) % size + 1)
        menu.confirm = nil
    end
    if Input.pressed.A then
        menu.page, menu.confirm = "ROOT", nil
        return
    end
    if not Input.pressed.B then return end

    local slot = Patterns.SLOTS[menu.slotRow]
    local sum = menu.slots[slot] or {}
    local isNow = (slot == Session.patternSlot)
    if menu.page == "GOTO" then
        if isNow then return menu:close("ALREADY ON PATTERN " .. slot) end
        if sum.broken then return menu:say("PATTERN " .. slot .. " COULDN'T BE READ") end
        -- song mode stays as it is (the slot's file carries its own flag)
        local wasSong = Session.songMode
        if Song.playing or Song.recording or Song.armed then Song:stop() end
        local ok, err = Patterns.goTo(slot)
        Session.songMode = wasSong
        if ok then return menu:close(sum.empty and ("NEW PATTERN " .. slot) or ("PATTERN " .. slot)) end
        menu:say(err)
    elseif menu.page == "COPY" then
        if isNow then return menu:say("THAT'S THE PATTERN ON SCREEN") end
        if not sum.empty and menu.confirm ~= slot then
            menu.confirm = slot
            return menu:say("B AGAIN TO COPY OVER PATTERN " .. slot)
        end
        local ok, err = Patterns.copyTo(slot)
        if ok then
            Song.summaries[slot] = Patterns.summary(slot)
            return menu:close("COPIED " .. (Session.patternSlot or "LOOP") .. " TO " .. slot)
        end
        menu.confirm = nil
        menu:say(err)
    else
        if isNow then return menu:say("CAN'T CLEAR THE PATTERN ON SCREEN") end
        if sum.empty then return menu:say("PATTERN " .. slot .. " IS ALREADY EMPTY") end
        if menu.confirm ~= slot then
            menu.confirm = slot
            return menu:say("B AGAIN TO CLEAR PATTERN " .. slot)
        end
        if Patterns.clear(slot) then Song:slotCleared(slot) end
        menu.confirm = nil
        menu:refreshSlots()
        menu:say("CLEARED PATTERN " .. slot)
    end
end

local function updateBench(menu)
    if Input.pressed.A then
        menu.page, menu.confirm = "TESTING", nil
        return
    end
    if Input.pressed.B then
        menu:runBench(menu.benchBlock or 256, "typical")
    elseif Input.pressed.Y then
        menu:runBench(menu.benchBlock or 256, "heavy")
    elseif Input.pressed.L1 or Input.pressed.R1 then
        local nextBlock = (menu.benchBlock == 128) and 256 or 128
        menu:runBench(nextBlock, menu.benchScene or "typical")
    elseif Input.pressed.X then
        local Synth = require("src.synth")
        Synth:trigger("perc_wood", 5, 0.85, 0.6)
        menu.benchDiag = Synth:getAudioDiagnostics()
        menu:say("TAP TEST FIRED (" .. (Synth.backendName or "love"):upper() .. ")")
    end
end

local function updateExport(menu)
    local job = menu.exportJob
    if job and job:isRunning() then
        if Input.pressed.A then
            job:cancel()
            menu:say("EXPORT CANCELLED")
            return
        end
        local state = job:step()
        if state == "done" then
            local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
                and love.filesystem.getSaveDirectory() or ""
            local fullPath = (#saveDir > 0 and job.relPath)
                and (saveDir:gsub("/+$", "") .. "/" .. job.relPath)
                or (job.relPath or "")
            job.fullPath = fullPath
            if #fullPath > 0 and love and love.system and love.system.setClipboardText then
                local okClip = pcall(love.system.setClipboardText, fullPath)
                job.pathCopied = okClip and true or false
            end
            menu:say("EXPORTED " .. (job.relPath or "WAV") .. (job.pathCopied and " (PATH COPIED)" or ""))
        elseif state == "error" then
            menu:say("EXPORT FAILED: " .. tostring(job.err))
        end
        return
    end

    local WavExport = require("src.export.wav")
    if Input.repeated.UP or Input.repeated.DOWN then
        menu.exportRow = wrap(menu.exportRow + (Input.repeated.UP and -1 or 1), 2)
    end
    if Input.pressed.LEFT or Input.pressed.RIGHT then
        local dir = Input.pressed.LEFT and -1 or 1
        if menu.exportRow == 1 then
            menu.exportModeIdx = wrap(menu.exportModeIdx + dir, #WavExport.MODES)
        else
            menu.exportBitIdx = wrap(menu.exportBitIdx + dir, #WavExport.BIT_DEPTHS)
        end
    end
    if Input.pressed.A then
        menu.page, menu.confirm = "ROOT", nil
        return
    end
    if Input.pressed.B then
        menu:startExport()
    end
end

-- Every frame while the menu is active (Modes owns the frame)
function Menu:update(dt)
    if self.messageTimer > 0 then
        self.messageTimer = self.messageTimer - (dt or 0)
        if self.messageTimer <= 0 then self.message = nil end
    end
    if self.closing then
        if not anyDown() then self.closing = false end
        return
    end
    if self.waitRelease then
        if not anyDown() then self.waitRelease = false end
        return
    end
    if self.page ~= "SOUND_CHECK" and Input.pressed.START then return self:close() end
    if self.page == "ROOT" then
        updateRoot(self)
    elseif self.page == "TESTING" then
        updateTesting(self)
    elseif self.page == "MY_STATS" then
        updateStats(self, dt)
    elseif self.page == "HELP" then
        updateHelp(self)
    elseif self.page == "CONTROLS" or self.page == "FOUND" then
        updateHelpPage(self)
    elseif self.page == "BENCH" then
        updateBench(self)
    elseif self.page == "EXPORT" then
        updateExport(self)
    elseif self.page == "SOUND_CHECK" then
        if require("src.soundcheck"):update(dt) then
            self.page, self.confirm = "TESTING", nil
        end
    else
        updateSlots(self)
    end
end

return Menu
