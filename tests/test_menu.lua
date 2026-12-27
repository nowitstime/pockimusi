-- The menu (hold SELECT + START) and pattern slots A–Z
local H = require("helpers")

local function boot(keep)
    H.keepFiles = keep or false
    local M = H.loadMain()
    H.keepFiles = false
    M.Menu = require("src.menu")
    M.Patterns = require("src.patterns")
    M.Fonts = require("src.ui.fonts")
    H.play(0.1)
    return M
end

local function openMenu()
    H.hold("SELECT", "START"); H.play(1.1)
    H.release("SELECT", "START"); H.play(0.1)
end

local function recordHit(btn)
    H.tap("L2"); H.tap(btn or "B"); H.tap("L2")
end

local function noteCount(L)
    local n = 0
    for i = 1, 4 do n = n + #L.tracks[i].events end
    return n
end

-- Move the root cursor to an item by id
local function goTo(M, id)
    for _ = 1, #M.Menu.ITEMS do
        if M.Menu.ITEMS[M.Menu.row].id == id then return end
        H.tap("DOWN")
    end
    error("no menu item " .. id)
end

local function goToSlot(M, slot)
    for _ = 1, #M.Patterns.SLOTS do
        if M.Patterns.SLOTS[M.Menu.slotRow] == slot then return end
        H.tap("DOWN")
    end
    error("no slot " .. slot)
end

return {
    { "26 pattern slots, A-Z, a page of 8 at a time: L1 / R1 turn it", function()
        local M = boot()
        H.eq(#M.Patterns.SLOTS, 26, "A-Z")
        H.eq(M.Patterns.SLOTS[26], "Z", "ends on Z")
        H.eq(M.Patterns.pageLabel(4), "Y-Z", "the last page")
        openMenu()
        goTo(M, "GOTO"); H.tap("B")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "A", "on A")
        H.tap("DOWN"); H.tap("R1")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "J", "same row, next page")
        H.tap("R1"); H.tap("R1")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "Z", "the last page has two")
        H.tap("R1")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "B", "wraps round")
        H.tap("UP"); H.tap("UP")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "Z", "UP from A wraps to Z")
        H.play(0.1)                                     -- the list draws
        H.tap("B"); H.play(0.1)
        H.eq(M.Session.patternSlot, "Z", "now on Z")
        H.truthy(H.files["pattern_z.txt"], "Z written")
        local snap = M.Session.snapshot()
        M.Session.patternSlot = nil
        M.Session.restore(snap)
        H.eq(M.Session.patternSlot, "Z", "Z survives a save and load")
    end },

    { "holding SELECT + START a moment opens the menu", function()
        local M = boot()
        H.hold("SELECT", "START"); H.play(0.15)
        H.eq(H.mode(), "MENU_HOLD", "counting up")
        H.falsy(M.Menu.open, "not yet")
        H.play(0.2)
        H.truthy(M.Menu.open, "open")
        H.release("SELECT", "START"); H.play(0.1)
        H.eq(H.mode(), "MENU", "menu mode")
    end },

    { "a short SELECT + START does nothing, and neither release is a tap", function()
        local M = boot()
        local playing, track = M.Looper.playing, M.Looper.activeTrack
        H.hold("SELECT", "START"); H.play(0.15)
        H.release("SELECT", "START"); H.play(0.1)
        H.falsy(M.Menu.open, "closed")
        H.eq(M.Looper.playing, playing, "clock unchanged")
        H.eq(M.Looper.activeTrack, track, "track unchanged")
    end },

    { "opening from the Track page or the Clock page works too", function()
        local M = boot()
        H.hold("SELECT"); H.play(0.3)
        H.eq(H.mode(), "TRACK", "track page")
        H.hold("START"); H.play(1.1)
        H.truthy(M.Menu.open, "open from TRACK")
        H.release("SELECT", "START"); H.play(0.1)
        H.tap("START"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "closed")

        H.hold("START"); H.play(0.3)
        H.eq(H.mode(), "TRANSPORT", "clock page")
        H.tap("SELECT")
        H.falsy(M.Menu.open, "a SELECT tap on the clock page isn't the menu")
        H.hold("SELECT"); H.play(1.1)
        H.truthy(M.Menu.open, "open from TRANSPORT")
        H.release("SELECT", "START"); H.play(0.1)
    end },

    { "START closes it, and its release doesn't pause the clock", function()
        local M = boot()
        local playing = M.Looper.playing
        openMenu()
        H.tap("START"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "closed")
        H.eq(M.Looper.playing, playing, "clock unchanged")
        H.eq(H.mode(), "NORMAL", "back to playing")
    end },

    { "after the menu, a SELECT tap still changes track (and L2 still records)", function()
        local M = boot()
        openMenu()
        H.tap("START"); H.play(0.1)
        local t = M.Looper.activeTrack
        H.tap("SELECT")
        H.eq(M.Looper.activeTrack, t % #M.Looper.tracks + 1, "next track")
        H.tap("L2")
        H.truthy(M.Input.recLatched, "record latches")
    end },

    { "the instrument and record are blocked while it's open", function()
        local M = boot()
        openMenu()
        H.tap("L2"); H.tap("X"); H.tap("Y")
        H.falsy(M.Input.recLatched, "L2 didn't latch record")
        H.eq(noteCount(M.Looper), 0, "no notes recorded")
    end },

    { "A backs out of the top list and closes", function()
        local M = boot()
        openMenu()
        goTo(M, "GOTO"); H.tap("B")
        H.eq(M.Menu.page, "GOTO", "slot list")
        H.tap("A")
        H.eq(M.Menu.page, "ROOT", "back")
        H.tap("A"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "closed")
    end },

    { "the loop on screen lives in a slot from the first boot", function()
        local M = boot()
        H.eq(M.Session.patternSlot, "A", "first empty slot")
        H.falsy(H.files["pattern_a.txt"], "no file until something changes")
        recordHit("B")
        require("src.autosave"):saveNow()
        H.truthy(H.files["pattern_a.txt"], "written with the autosave")
    end },

    { "go to another slot: nothing is lost on either side", function()
        local M = boot()
        recordHit("B")
        local n = noteCount(M.Looper)
        H.truthy(n > 0, "a note recorded")
        M.Looper.bpm = 133

        openMenu()
        goTo(M, "GOTO"); H.tap("B")
        H.eq(M.Patterns.SLOTS[M.Menu.slotRow], "A", "cursor starts on the current pattern")
        goToSlot(M, "B"); H.tap("B"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "closes, no confirm")
        H.eq(M.Session.patternSlot, "B", "now on B")
        H.eq(noteCount(M.Looper), 0, "B starts with no notes")
        H.eq(M.Looper.bpm, 133, "same tempo")
        H.truthy(H.files["pattern_b.txt"], "B written")
        recordHit("A"); recordHit("Y")
        local nb = noteCount(M.Looper)

        H.truthy(M.Patterns.goTo("A"), "back to A")
        H.eq(noteCount(M.Looper), n, "A's notes")
        H.truthy(M.Patterns.goTo("B"), "and B again")
        H.eq(noteCount(M.Looper), nb, "B's notes kept")
    end },

    { "copy: into an empty slot at once, over a full one only after asking", function()
        local M = boot()
        recordHit("B")
        openMenu()
        goTo(M, "COPY"); H.tap("B")
        goToSlot(M, "C"); H.tap("B"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "copied and closed")
        H.truthy(H.files["pattern_c.txt"], "C written")
        H.eq(M.Session.patternSlot, "A", "still on A")
        local first = H.files["pattern_c.txt"]
        recordHit("A")
        openMenu()
        goTo(M, "COPY"); H.tap("B")
        goToSlot(M, "C"); H.tap("B")
        H.eq(M.Menu.confirm, "C", "asks")
        H.eq(H.files["pattern_c.txt"], first, "not written yet")
        H.tap("DOWN"); H.tap("UP")
        H.eq(M.Menu.confirm, nil, "moving cancels")
        H.tap("B"); H.tap("B"); H.play(0.1)
        H.truthy(H.files["pattern_c.txt"] ~= first, "overwritten")
    end },

    { "clear: asks first, and never the pattern on screen", function()
        local M = boot()
        M.Patterns.copyTo("D")
        openMenu()
        goTo(M, "CLEAR"); H.tap("B")
        goToSlot(M, "A"); H.tap("B")
        H.truthy(H.files["pattern_a.txt"], "A kept")
        H.truthy(M.Menu.message, "says why")
        goToSlot(M, "D"); H.tap("B")
        H.eq(M.Menu.confirm, "D", "asks")
        H.tap("B")
        H.falsy(H.files["pattern_d.txt"], "D gone")
        H.truthy(M.Menu.open, "stays open")
    end },

    { "autosave keeps the current slot's file up to date", function()
        local M = boot()
        M.Patterns.flush()
        local before = H.files["pattern_a.txt"]
        recordHit("B")
        M.Autosave = require("src.autosave")
        M.Autosave:saveNow()
        H.truthy(H.files["pattern_a.txt"] ~= before, "slot rewritten")
        H.eq(M.Patterns.summary("A").notes, noteCount(M.Looper), "with the new note")
    end },

    { "a broken slot file leaves the loop on screen alone", function()
        local M = boot()
        recordHit("B")
        local n = noteCount(M.Looper)
        H.files["pattern_c.txt"] = "{slot=\"C\",session={format=99}}"
        local ok = M.Patterns.load("C")
        H.falsy(ok, "refused")
        H.eq(noteCount(M.Looper), n, "notes kept")
        H.eq(M.Patterns.summary("D").empty, true, "D empty")
        H.files["pattern_d.txt"] = "garbage("
        H.eq(M.Patterns.summary("D").broken, true, "D broken")
    end },

    { "a slot summary isn't worked out again until the slot's file changes", function()
        local M = H.loadMain()
        H.play(0.1)
        local P, Save = M.Patterns or require("src.patterns"), require("src.save")
        M.Looper.bpm = 100
        P.save("E")
        local real, decodes = Save.decode, 0
        Save.decode = function(...) decodes = decodes + 1; return real(...) end
        local ok, err = pcall(function()
            H.eq(P.summary("E").bpm, 100, "read")
            H.eq(P.summary("E").bpm, 100, "again")
            H.eq(decodes, 1, "decoded once")
            M.Looper.bpm = 120
            P.save("E")
            H.eq(P.summary("E").bpm, 120, "the new file")
            H.eq(decodes, 2, "decoded again")
            P.save("F"); P.clear("E")
            H.eq(P.summary("E").empty, true, "emptied")
        end)
        Save.decode = real
        if not ok then error(err, 0) end
    end },

    { "the slot summary reads tempo, key, instruments and notes", function()
        local M = boot()
        recordHit("B")
        M.Looper.bpm = 101
        M.Patterns.save("H")
        local s = M.Patterns.summary("H")
        H.eq(s.bpm, 101, "bpm")
        H.eq(s.notes, noteCount(M.Looper), "notes")
        H.eq(#s.instruments, 4, "four instruments")
        H.truthy(type(s.key) == "string" and #s.key > 0, "key")
    end },

    { "the slot summary maps each track's notes onto the loop", function()
        local M = boot()
        local L = M.Looper
        local loop = L:getLoopTicks()
        L.tracks[3].events = { { tick = loop / 2, len = loop / 4, action = "B", vel = 0.8, degree = 1, octave = 0 } }
        L.tracks[2].muted = true
        M.Patterns.save("G")
        local s = M.Patterns.summary("G")
        H.eq(s.bars, L.bars, "bars")
        H.eq(#s.lanes, 4, "four lanes")
        H.eq(#s.lanes[3].notes, 1, "one note on track 3")
        H.near(s.lanes[3].notes[1][1], 0.5, "starts halfway")
        H.near(s.lanes[3].notes[1][2], 0.75, "lasts a quarter")
        H.truthy(s.lanes[2].muted, "mute shown")
        H.eq(s.lanes[1].id, L.tracks[1].instrumentId, "instrument id for the colour")
    end },

    { "the current pattern survives a reboot (autosave)", function()
        local M = boot()
        M.Patterns.save("F")
        M.Autosave = require("src.autosave")
        M.Autosave:saveNow()
        local M2 = boot(true)
        H.eq(M2.Session.patternSlot, "F", "still pattern F")
    end },

    { "fonts change from the menu, both ways, and are remembered", function()
        local M = boot()
        local start = M.Fonts.set
        openMenu()
        goTo(M, "FONTS")
        H.tap("RIGHT")
        local nextSet = M.Fonts.set
        H.truthy(nextSet ~= start, "changed")
        H.truthy(H.files["display.txt"]:find("font=" .. nextSet), "remembered")
        H.tap("LEFT")
        H.eq(M.Fonts.set, start, "back")
    end },

    { "song mode turns on from the menu and opens S", function()
        local M = boot()
        local Song = require("src.song")
        openMenu()
        goTo(M, "SONG"); H.tap("B"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "closes")
        H.truthy(Song:isOn(), "on")
        H.truthy(Song.page, "on S")
        openMenu()
        goTo(M, "SONG"); H.tap("LEFT")
        H.falsy(Song:isOn(), "LEFT / RIGHT turns it off")
        H.falsy(Song.page, "S gone")
    end },

    { "quit asks for confirmation and calls love.event.quit on second B", function()
        local M = boot()
        local quitCount = 0
        love.event.quit = function() quitCount = quitCount + 1 end
        openMenu()
        goTo(M, "QUIT")
        H.tap("B")
        H.eq(quitCount, 0, "asks first")
        H.eq(M.Menu.confirm, "QUIT", "waiting for confirm")
        H.tap("DOWN"); H.tap("UP")
        H.eq(M.Menu.confirm, nil, "moving cancels")
        H.tap("B"); H.tap("B")
        H.eq(quitCount, 1, "quits on second B")
    end },

    { "the menu draws in every page without errors", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")
        H.hold("SELECT", "START"); H.play(0.15)
        Chrome:draw()
        H.play(0.3); H.release("SELECT", "START"); H.play(0.1)
        Chrome:draw()
        M.Patterns.copyTo("B")
        goTo(M, "GOTO"); H.tap("B"); Chrome:draw()
        H.tap("A"); goTo(M, "COPY"); H.tap("B"); Chrome:draw()
        H.tap("B"); Chrome:draw()
        openMenu(); goTo(M, "CLEAR"); H.tap("B"); Chrome:draw()
        H.tap("B"); Chrome:draw()
    end },

    { "the Testing submenu and surviving UI options save, restore, and draw every settings page", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")
        H.eq(Chrome.mockOpt.MOTION, "ON", "default MOTION is ON")
        H.eq(Chrome.mockOpt.BOOT, "ON", "default BOOT is ON")
        H.eq(Chrome.mockOpt.STATS, "OFF", "default STATS is OFF")
        H.eq(Chrome.mockOpt.INK, "STAR-RIBBON", "default INK is STAR-RIBBON")
        openMenu()
        goTo(M, "TESTING")
        H.tap("B")
        H.eq(M.Menu.page, "TESTING", "B enters TESTING submenu")
        Chrome:draw()
        -- First item in TEST_ITEMS is ORNAMENT (default FULL -> wraps to OFF on RIGHT)
        H.tap("RIGHT")
        H.eq(Chrome.mockOpt.ORNAMENT, "OFF", "ORNAMENT toggled to OFF")
        H.truthy(H.files["display.txt"]:find("ornament=OFF", 1, true), "option remembered")
        H.tap("A")
        H.eq(M.Menu.page, "ROOT", "A returns to ROOT")
        H.tap("START"); H.play(0.2)
        boot(true)
        H.eq(require("src.ui.chrome").mockOpt.ORNAMENT, "OFF", "option restored after restart")
        -- Draw every settings page: Track, Clock, Mix, Live FX, Erase and Fresh
        local C2 = require("src.ui.chrome")
        for _, o in ipairs(C2.MOCK_OPTS.ORNAMENT) do
            C2:setMockOpt("ORNAMENT", o); C2:setMockOpt("MOTION", "ON")
            H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("RIGHT"); H.release("SELECT"); H.play(0.1)
            H.hold("START"); H.play(0.3); H.tap("A"); H.release("START"); H.play(0.1)
            H.hold("SELECT", "R2"); H.play(0.2); H.release("SELECT", "R2"); H.play(0.1)
            H.hold("R2", "UP"); H.play(0.2); H.release("R2", "UP"); H.play(0.1)
            H.hold("L2", "R2"); H.play(0.1); H.release("L2", "R2"); H.play(0.1)
            H.hold("L2", "R2", "SELECT"); H.play(0.1); H.release("L2", "R2", "SELECT"); H.play(0.1)
        end
        C2:setMockOpt("BOOT", "ON"); C2.bootPreview = true; C2:startBoot()
        H.play(1.2)
        H.falsy(C2.bootDone, "the boot screen is still up")
        H.play(5.6)
        H.truthy(C2.bootDone, "and then gone")
        C2:setMockOpt("MOTION", "OFF"); C2:setMockOpt("ORNAMENT", "OFF"); C2:setMockOpt("BOOT", "OFF")
    end },

    { "boot screen: hides the app while it's up, goes lite on slow frames, then hands over", function()
        H.loadMain(); H.play(0.1)
        local C2 = require("src.ui.chrome")
        local deckDraws = 0
        local orig = C2.drawTapeDeck
        C2.drawTapeDeck = function(self) deckDraws = deckDraws + 1 return orig(self) end
        C2:setMockOpt("BOOT", "ON"); C2.bootPreview = true; C2:startBoot()
        C2:showBootFrame()                              -- no present() here: does nothing
        local slow = C2.BOOT_SLOW_FRAME
        C2.BOOT_SLOW_FRAME = 0                          -- every frame counts as slow
        H.play(1.0)
        H.eq(deckDraws, 0, "the app isn't drawn under the boot screen")
        H.truthy(C2.bootStats and C2.bootStats.lite, "slow frames: lite")
        H.play(5.8)
        H.truthy(C2.bootDone, "done")
        H.truthy(deckDraws > 0, "the app draws again")
        C2.BOOT_SLOW_FRAME = slow
        C2.drawTapeDeck = orig
        C2:setMockOpt("BOOT", "OFF")
    end },

    { "tape deck tests draw in every combination, recording, pending mutes, and on a page", function()
        H.loadMain(); H.play(0.1)
        local C2 = require("src.ui.chrome")
        local L = require("src.looper")
        local Song = require("src.song")
        for t = 1, 4 do
            L.tracks[t].events = {
                { tick = 0, len = 0, action = "B", vel = 0.95, degree = 1, octave = 0 },
                { tick = 480, len = 0, action = "X", vel = 0.5, chance = 0.5, degree = 1, octave = 0 },
                { tick = 960, len = 3000, action = "A", vel = 0.8, degree = 1, octave = 0,
                  bend = { { dt = 100, semis = 2 }, { dt = 200, semis = 0 } } },
            }
        end
        L.tracks[2].muted = true
        Song.pendingMutes[3] = true
        local keys = { "LANES", "ROWS", "INK", "BEND", "LIFE" }
        H.eq(#C2.MOCK_OPTS.INK, 2, "INK trimmed to STAR-RIBBON and STAR-THREAD")
        for n = 0, 119 do
            for i, k in ipairs(keys) do
                local list = C2.MOCK_OPTS[k]
                C2:setMockOpt(k, list[((n * (i + 2) + i) % #list) + 1])
            end
            L.activeTrack = (n % 5) + 1
            love.draw()
        end
        H.tap("L2"); H.hold("B"); H.play(0.3); love.draw(); H.release("B"); H.tap("L2")
        H.hold("SELECT"); H.play(0.3); love.draw(); H.release("SELECT"); H.play(0.1)
        Song.pendingMutes[3] = nil
    end },

    { "UNIFIED hints: every page draws, every row fits the strip, idle row takes turns, a held key lights", function()
        local M = H.loadMain()
        local C2 = require("src.ui.chrome")
        local Song = require("src.song")
        C2:setMockOpt("HINTS", "UNIFIED")
        -- every hint row fits between the widest page chip and the strip's right edge
        for key, hints in pairs(C2.FOOTER_HINTS3) do
            local x = 18 + C2.fontTiny:getWidth("LIVE FX") + 26
            local _, n = C2:fitUnifiedRow(x, 622, hints, { 1, 1, 1, 1 })
            H.eq(n, #hints, key .. ": every hint fits")
        end
        -- the keys a hint names are real buttons, its how is known
        local VALID = { L1 = true, R1 = true, L2 = true, R2 = true, SELECT = true, START = true }
        for key, hints in pairs(C2.FOOTER_HINTS3) do
            for _, h in ipairs(hints) do
                H.truthy(type(h.w) == "string" and h.w ~= "", key .. ": a word")
                H.truthy(h.how == nil or C2.HINT_HOW_TAGS[h.how], key .. ": how " .. tostring(h.how))
                for _, g in ipairs(h.g) do
                    if type(g) == "table" and g[1] == "cap" then
                        for _, k in ipairs(g[2]) do H.truthy(VALID[k], key .. ": key " .. k) end
                    end
                end
            end
        end
        -- draw every page and state with the new look
        love.draw()
        H.tap("L2"); H.play(0.2); love.draw(); H.hold("L2"); H.play(0.6); love.draw(); H.release("L2"); H.tap("L2"); H.play(0.2)
        H.hold("SELECT"); H.play(0.3); love.draw(); H.hold("R2"); H.play(0.2); love.draw(); H.release("SELECT", "R2"); H.play(0.1)
        H.hold("START"); H.play(0.3); love.draw(); H.release("START"); H.play(0.1)
        H.hold("R2", "UP"); H.play(0.3); love.draw(); H.release("R2", "UP"); H.play(0.1)
        H.hold("L2", "R2"); H.play(0.3); love.draw(); H.release("L2", "R2"); H.play(0.1)
        Song:setOn(true); Song:goToPage(); H.play(0.2); love.draw(); H.hold("UP"); H.play(0.3); love.draw(); H.release("UP")
        Song:setOn(false); H.play(0.5)
        -- idle reveal: the second row after a few quiet seconds, then the rows take turns
        H.play(0.1)
        H.eq(C2:unifiedRestingKey("NORMAL"), "NORMAL", "busy: the main row")
        H.play(C2.HINT_IDLE_AFTER + 0.5)
        H.eq(C2:unifiedRestingKey("NORMAL"), "NORMAL_IDLE", "idle: the second row")
        H.eq(C2:unifiedRestingKey("TRANSPORT"), "TRANSPORT", "only the resting row turns")
        H.play(C2.HINT_IDLE_SWAP)
        H.eq(C2:unifiedRestingKey("NORMAL"), "NORMAL", "then back to the main row")
        love.draw()
        H.hold("B"); H.play(0.05)
        H.eq(C2:unifiedRestingKey("NORMAL"), "NORMAL", "a press brings the main row back")
        H.release("B"); H.play(0.05)
        -- a held key lights its glyph and its word goes bold (drawn twice)
        local prints = {}
        local orig = love.graphics.print
        love.graphics.print = function(t, ...) prints[#prints + 1] = tostring(t); return orig(t, ...) end
        local grid = C2.FOOTER_HINTS3.TRANSPORT[4]
        C2:drawUnifiedHint(0, grid, { 1, 1, 1, 1 })
        local function count() local c = 0; for _, t in ipairs(prints) do if t == "GRID" then c = c + 1 end end; return c end
        H.eq(count(), 1, "GRID plain while A is up")
        H.hold("A"); H.play(0.05)
        prints = {}
        C2:drawUnifiedHint(0, grid, { 1, 1, 1, 1 })
        love.graphics.print = orig
        H.release("A"); H.play(0.05)
        H.eq(count(), 2, "GRID bold while A is held")
        C2:setMockOpt("HINTS", "CLASSIC")
    end },

    { "CALM hints: taps and holds in two zones, every row fits, resting row points at the menu", function()
        local M = H.loadMain()
        local C2 = require("src.ui.chrome")
        local Song = require("src.song")
        C2:setMockOpt("HINTS", "CALM")
        local white = { 1, 1, 1, 1 }
        local x0 = 18 + C2.fontTiny:getWidth("LIVE FX") + 26
        for _, set in ipairs({ C2.FOOTER_HINTS_CALM, C2.FOOTER_HINTS3 }) do
            for key, hints in pairs(set) do
                local _, n = C2:fitCalmRow(x0, 622, hints, white)
                H.eq(n, #hints, key .. ": every hint fits")
            end
        end
        -- zones: TAP is named only beside a HOLD zone; held hints lose their own tag
        local z = C2:calmZones(C2.FOOTER_HINTS_CALM.NORMAL)
        H.eq(#z, 2, "resting row: two zones")
        H.eq(z[1].word, "TAP", "tap zone named")
        H.eq(z[2].word, "HOLD", "hold zone named")
        H.eq(z[2].list[#z[2].list].w, "MENU", "the menu is on the resting row")
        H.eq(z[2].list[1].how, nil, "no HOLD tag inside the hold zone")
        local t = C2:calmZones(C2.FOOTER_HINTS3.TRANSPORT)
        H.eq(#t, 1, "a taps-only page has one zone")
        H.eq(t[1].word, nil, "and doesn't say TAP")
        -- no idle second row in this look
        love.draw(); H.play(C2.HINT_IDLE_AFTER + 1); love.draw()
        -- draw every page and state
        H.tap("L2"); H.play(0.2); love.draw(); H.hold("L2"); H.play(0.6); love.draw(); H.release("L2"); H.tap("L2"); H.play(0.2)
        H.hold("SELECT"); H.play(0.3); love.draw(); H.hold("R2"); H.play(0.2); love.draw(); H.release("SELECT", "R2"); H.play(0.1)
        H.hold("START"); H.play(0.3); love.draw(); H.release("START"); H.play(0.1)
        H.hold("R2", "UP"); H.play(0.3); love.draw(); H.release("R2", "UP"); H.play(0.1)
        H.hold("L2", "R2"); H.play(0.3); love.draw(); H.release("L2", "R2"); H.play(0.1)
        Song:setOn(true); H.play(0.2); love.draw(); Song:goToPage(); H.play(0.2); love.draw()
        H.hold("UP"); H.play(0.3); love.draw(); H.release("UP")
        Song:setOn(false); H.play(0.5)
        C2:setMockOpt("HINTS", "CLASSIC")
    end },

    { "CORNERS layout: shoulders up top, tracks and hints on the floor, every page draws and fits", function()
        local M = H.loadMain()
        local C2 = require("src.ui.chrome")
        local Song = require("src.song")
        local L = require("src.looper")
        local Inst = require("src.instruments")
        local Modes = require("src.modes")
        H.eq(C2.mockOpt.LAYOUT, "CORNERS", "the default")
        C2:setMockOpt("LAYOUT", "CLASSIC")
        H.eq(C2:geom().floor, nil, "CLASSIC: no floor")
        local classicDeck = C2:deckGeom().top
        C2:setMockOpt("LAYOUT", "CORNERS")
        local G = C2:geom()
        H.truthy(G.floor, "CORNERS: a floor")
        -- the bands stack top to bottom without overlapping, inside the screen
        H.truthy(50 + G.stageH < G.laneY, "stage above the chord strip")
        local dg = C2:deckGeom()
        H.eq(dg.top, classicDeck + G.deckDy, "the deck moves up")
        H.truthy(G.laneY + G.laneH < dg.top - 4, "chord strip above the deck")
        H.truthy(dg.bot + 5 < G.floor.y, "deck above the floor")
        H.truthy(G.floor.y + G.floor.h <= 480, "floor on screen")
        local _, sy, _, sh = C2:shelfBox()
        H.truthy(sy > 50 + G.stageH and sy + sh < G.floor.y, "a shelf leaves the stage and the floor showing")

        -- the corners: L2 and L1 on the left, R1 and R2 on the right
        local left, right = C2:cornerItems("NORMAL")
        H.eq(left[1].w, "RECORD", "left: L2 RECORD")
        H.eq(left[1].g[1][2][1], "L2", "left: the L2 cap")
        H.eq(left[2].g[1][2][1], "L1", "left: then L1")
        H.eq(right[1].g[1][2][1], "R1", "right: R1")
        H.eq(right[#right].w, "LIVE FX", "right: then HOLD R2 LIVE FX")
        local rl, _, _, rec = C2:cornerItems("REC_LATCH")
        H.truthy(rec, "recording turns the left cell red")
        H.eq(rl[1].tag, "REC", "REC tag first")
        H.eq(rl[2].w, "STOP", "then L2 STOP")
        local ml, mr = C2:cornerItems("MENU")
        H.eq(#ml + #mr, 0, "the menu leaves the corners empty")
        local el, er = C2:cornerItems("ERASE")
        H.eq(#el, 1, "a settings page: its L1")
        H.eq(#er, 0, "a shoulder that does nothing is left out")

        -- the Sound page: L1 / R1 change the instrument, except on track C
        local tl, tr = C2:cornerItems("TRACK")
        H.eq(tl[1].w, "< INSTRUMENT", "Sound page left: L1")
        H.eq(tr[1].w, "INSTRUMENT >", "Sound page right: R1")
        local was = L.activeTrack
        L.activeTrack = L.LANE
        local cl, cr = C2:cornerItems("TRACK")
        H.eq(#cl + #cr, 0, "track C is always chords: no shoulders")
        L.activeTrack = was

        -- every instrument's corners and the middle fit the top bar together
        local white = { 1, 1, 1, 1 }
        local orig = L.tracks[1].instrumentId
        for _, inst in ipairs(Inst.catalog) do
            Inst:swapTrackInstrument(1, inst.id)
            L.activeTrack = 1
            for _, mode in ipairs({ "NORMAL", "REC_LATCH", "REC_HOLD", "FX" }) do
                local l, r, tint, rc = C2:cornerItems(mode)
                local lw = C2:cornerCellWidth(l)
                local rw = C2:cornerCellWidth(r)
                -- the tempo always fits; the chord pill too, resting or recording
                -- (holding L2 on the widest labels it steps aside)
                local tempo = C2:drawTopMiddle(0, false, true)
                local full = C2:drawTopMiddle(0, true, true)
                H.truthy(13 + lw + 16 + tempo + 16 + rw <= 627, inst.id .. " " .. mode .. ": corners and tempo fit")
                if mode == "NORMAL" or mode == "REC_LATCH" then
                    H.truthy(13 + lw + 16 + full + 16 + rw <= 627, inst.id .. " " .. mode .. ": and the chord")
                end
            end
        end
        Inst:swapTrackInstrument(1, orig)

        -- the floor's rows fit beside the tracks, with the menu on the right
        local x0 = C2:drawFloorTracks(12, 463, true) + 21
        local menuW = C2:drawUnifiedHint(0, C2.FLOOR_MENU, white, true)
        for key, hints in pairs(C2.FLOOR_HINTS) do
            local _, n = C2:fitUnifiedRow(x0, 625 - menuW - 14, hints, white)
            H.eq(n, #hints, key .. ": every floor hint fits")
        end
        -- the floor doesn't repeat the corners: no L1/R1 hint, no SELECT tap beside the tracks
        for _, key in ipairs({ "MIX", "TRANSPORT", "SONG" }) do
            for _, h in ipairs(C2:floorHints(key, key == "SONG" and "NORMAL" or key)) do
                local g = h.g[1]
                H.truthy(not (type(g) == "table" and g[2][1] == "L1" and h.g[2] == "/"), key .. ": no L1/R1 hint")
            end
        end
        for _, h in ipairs(C2:floorHints("SONG", "NORMAL")) do
            H.truthy(h.w ~= "CHORDS", "S page: SELECT is in the track list")
        end
        -- the stops SELECT steps through
        local stops = C2:floorStops()
        H.eq(#stops, 5, "1 2 3 4 C")
        Song:setOn(true)
        stops = C2:floorStops()
        H.eq(stops[2], "S", "song mode: the track, then S")
        Song:setOn(false)
        -- a track-switch toast only repeats the floor: the hints stay
        L:showToast("TRACK 2: HARP")
        H.truthy(C2:floorSkipsToast(), "track toast skipped")
        L:showToast("UNDONE: THE LAST TAKE")
        H.truthy(not C2:floorSkipsToast(), "other toasts show")

        -- draw every page and state in the new layout
        love.draw()
        H.tap("L2"); H.play(0.2); love.draw(); H.hold("L2"); H.play(0.6); love.draw(); H.release("L2"); H.tap("L2"); H.play(0.2)
        H.hold("SELECT"); H.play(0.6); love.draw()
        for _ = 1, 4 do H.tap("DOWN") end; H.play(0.1); love.draw()
        H.tap("RIGHT"); H.play(0.1); love.draw()
        H.hold("R2"); H.play(0.2); love.draw(); H.release("SELECT", "R2"); H.play(0.3)
        H.hold("START"); H.play(0.6); love.draw(); H.tap("RIGHT"); love.draw(); H.release("START"); H.play(0.3)
        H.hold("R2", "UP"); H.play(0.3); love.draw(); H.release("R2", "UP"); H.play(0.1)
        H.hold("L2", "R2"); H.play(0.3); love.draw(); H.release("L2", "R2"); H.play(0.1)
        H.hold("L1"); H.play(0.1); love.draw(); H.release("L1")
        for _ = 1, 5 do H.tap("SELECT"); H.play(0.1); love.draw() end
        L.countIn = true; H.tap("L2"); H.play(0.1); love.draw(); H.tap("L2"); L.countIn = false; H.play(0.1)
        Song:setOn(true); H.play(0.2); love.draw(); Song:goToPage(); H.play(0.2); love.draw()
        H.tap("L2"); H.play(0.2); love.draw(); H.tap("L2"); H.play(0.2)
        Song:setOn(false); H.play(0.5)
        H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.2); love.draw()
        H.tap("A"); H.play(0.3)
        H.truthy(not Modes.arm, "count-in cancelled")
        C2:setMockOpt("LAYOUT", "CLASSIC")
        H.eq(C2:geom().floor, nil, "back to CLASSIC")
    end },

    { "menu pull-up and slide-down animation replaces legacy gray screen on hold and close", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")
        local playStageCalls, motifCalls = 0, 0
        local origPlay, origMotifs = Chrome.drawPlayStage, Chrome.drawZoneMotifs
        Chrome.drawPlayStage = function(self, ...) playStageCalls = playStageCalls + 1; return origPlay(self, ...) end
        Chrome.drawZoneMotifs = function(self, ...) motifCalls = motifCalls + 1; return origMotifs(self, ...) end

        -- Holding SELECT + START keeps the real play stage underneath (never legacy gray)
        -- and smoothly pulls up the menu preview
        H.hold("SELECT", "START"); H.play(0.15)
        H.eq(H.mode(), "MENU_HOLD", "in MENU_HOLD")
        H.eq(Chrome:stageMode("MENU_HOLD"), "NORMAL", "stage keeps underlying NORMAL mode")
        H.eq(Chrome.menuState, "HOLD", "menu anim in HOLD")
        H.truthy(Chrome.menuSlide > 0 and Chrome.menuSlide <= Chrome.MENU_PEEK, "menu peeking up during hold")
        H.truthy(Chrome.menuHoldFrac > 0.3 and Chrome.menuHoldFrac < 0.8, "hold progress advancing")
        local hl, hr = Chrome:cornerItems("MENU_HOLD")
        H.truthy(#hl > 0 and #hr > 0, "top corners stay intact during MENU_HOLD")
        playStageCalls, motifCalls = 0, 0
        Chrome:draw()
        H.truthy(playStageCalls > 0, "play stage draws underneath MENU_HOLD")
        H.eq(motifCalls, 0, "legacy gray zone motifs do not draw during MENU_HOLD")

        -- Releasing early smoothly retracts the peek without opening
        H.release("SELECT", "START"); H.play(0.05)
        H.eq(Chrome.menuState, "CLOSING", "early release starts retract")
        H.play(0.25)
        H.eq(Chrome.menuState, "CLOSED", "retract finishes")
        H.near(Chrome.menuSlide, 0, "menu back off-screen")

        -- Full hold opens the menu and glides it all the way up
        H.hold("SELECT", "START"); H.play(0.35)
        H.truthy(M.Menu.open, "menu opened")
        H.eq(Chrome.menuState, "OPEN", "animating open")
        H.release("SELECT", "START"); H.play(0.25)
        H.near(Chrome.menuSlide, 1, "menu fully open")

        -- Pressing and holding SELECT + START to close slides the menu down while
        -- keeping the real play stage underneath (never the gray screen while held!)
        local playingBefore = M.Looper.playing
        H.hold("SELECT", "START"); H.play(0.05)
        H.falsy(M.Menu.open, "menu closed on press")
        H.truthy(M.Menu.closing, "still closing while SELECT + START held")
        H.eq(H.mode(), "MENU", "mode blocks inputs until buttons released")
        H.eq(Chrome:stageMode("MENU"), "NORMAL", "stage renders NORMAL while Menu.closing")
        H.eq(Chrome.menuState, "CLOSING", "menu sliding down")
        H.truthy(Chrome.menuSlide > 0 and Chrome.menuSlide < 1, "mid-slide while closing")
        playStageCalls, motifCalls = 0, 0
        Chrome:draw()
        H.truthy(playStageCalls > 0, "real play stage renders underneath while holding SELECT+START to close")
        H.eq(motifCalls, 0, "no legacy gray screen while holding SELECT+START to close")

        -- Continue holding past the slide-down duration: menu cleanly gone, stage stays normal
        H.play(0.30)
        H.truthy(M.Menu.closing, "still held")
        H.near(Chrome.menuSlide, 0, "menu slid completely away")
        H.eq(Chrome.menuState, "CLOSED", "closed state reached while still held")
        H.release("SELECT", "START"); H.play(0.1)
        H.falsy(M.Menu:isActive(), "menu inactive after release")
        H.eq(M.Looper.playing, playingBefore, "releasing SELECT+START did not toggle clock")

        -- Opening from TRACK keeps TRACK underneath during MENU_HOLD
        H.hold("SELECT"); H.play(0.25)
        H.eq(H.mode(), "TRACK", "on TRACK")
        H.hold("START"); H.play(0.10)
        H.eq(H.mode(), "MENU_HOLD", "MENU_HOLD from TRACK")
        H.eq(Chrome:stageMode("MENU_HOLD"), "TRACK", "TRACK stays underneath during MENU_HOLD")
        Chrome:draw()
        H.release("SELECT", "START"); H.play(0.25)

        -- MOTION OFF snaps cleanly without errors
        Chrome:setMockOpt("MOTION", "OFF")
        H.hold("SELECT", "START"); H.play(0.15); Chrome:draw()
        H.play(0.25)
        H.near(Chrome.menuSlide, 1, "MOTION OFF snaps open")
        H.release("SELECT", "START"); H.play(0.1)
        H.tap("START"); H.play(0.05)
        H.near(Chrome.menuSlide, 0, "MOTION OFF snaps closed")
        Chrome:setMockOpt("MOTION", "ON")

        Chrome.drawPlayStage = origPlay
        Chrome.drawZoneMotifs = origMotifs
    end },

    { "staggered SELECT + START press or release never pops up Clock or Track mid-animation", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")

        -- START lands 0.05s before SELECT: crossing TRANSPORT_HOLD (0.22s) must NOT
        -- yank MENU_HOLD into TRANSPORT (Clock) or retract the pull-up animation
        H.hold("START"); H.play(0.05)
        H.eq(H.mode(), "NORMAL", "START alone < TRANSPORT_HOLD stays NORMAL")
        H.hold("SELECT")
        local prevSlide = 0
        for _ = 1, 16 do
            H.play(1 / 60)
            H.eq(H.mode(), "MENU_HOLD", "stays MENU_HOLD across START >= 0.22s (never pops Clock)")
            H.truthy(Chrome.menuSlide >= prevSlide - 1e-6, "menu pull-up advances monotonically")
            prevSlide = Chrome.menuSlide
        end
        H.play(0.15)
        H.truthy(M.Menu.open, "menu opens cleanly after staggered press")
        H.release("SELECT", "START"); H.play(0.25)

        -- Closing with START held must not light up START holdFill / Clock hint
        H.hold("START"); H.play(0.05)
        H.truthy(M.Menu.closing, "closing while START still held")
        H.eq(Chrome:holdFill({ "START" }), nil, "START holdFill suppressed while menu closes")
        H.release("START"); H.play(0.25)
        H.falsy(M.Menu:isActive(), "closed cleanly")

        -- Releasing SELECT slightly before START after holding > TRANSPORT_HOLD (0.24s)
        -- must NOT flash TRANSPORT (Clock)
        H.hold("SELECT", "START"); H.play(0.24)
        H.eq(H.mode(), "MENU_HOLD", "still MENU_HOLD before 0.30s")
        H.release("SELECT"); H.play(0.08)
        H.eq(H.mode(), "NORMAL", "releasing SELECT first never pops up Clock")
        H.eq(Chrome:holdFill({ "START" }), nil, "consumed START does not fill Clock cap")
        H.release("START"); H.play(0.25)

        -- Releasing START slightly before SELECT after holding > TRACK_HOLD (0.24s)
        -- must NOT flash TRACK (Sound)
        H.hold("SELECT", "START"); H.play(0.24)
        H.release("START"); H.play(0.08)
        H.eq(H.mode(), "NORMAL", "releasing START first never pops up Track")
        H.eq(Chrome:holdFill({ "SELECT" }), nil, "consumed SELECT does not fill Sound cap")
        H.release("SELECT"); H.play(0.25)

        -- Opening from Clock (TRANSPORT) starts menu pull-up from 0 (no 83% jump)
        -- and keeps TRANSPORT steady underneath until the menu covers the stage
        H.hold("START"); H.play(0.30)
        H.eq(H.mode(), "TRANSPORT", "on Clock")
        H.hold("SELECT"); H.play(0.28)
        H.eq(H.mode(), "MENU_HOLD", "entered MENU_HOLD past SELECT tap threshold")
        H.truthy(Chrome.menuSlide < Chrome.MENU_PEEK * 0.4, "pull-up starts smoothly from near 0, not 83%")
        H.eq(Chrome:stageMode("MENU_HOLD"), "TRANSPORT", "Clock stays steady underneath while rising")
        H.play(0.35)
        H.truthy(M.Menu.open, "menu opened from Clock")
        H.release("SELECT", "START"); H.play(0.25)
        H.near(Chrome.menuSlide, 1, "fully open")
        H.eq(Chrome:stageMode("MENU"), "NORMAL", "once covered, underlying mode resets to NORMAL for clean close")
        H.tap("START"); H.play(0.25)
        H.falsy(M.Menu:isActive(), "closed cleanly")
    end },

    { "leaving TRACK for MENU_HOLD or MIX cancels a previewed instrument swap", function()
        local M = boot()
        local L = M.Looper
        local Modes = require("src.modes")
        local origInst = L.tracks[1].instrumentId

        -- Preview a swap on TRACK, press START (MENU_HOLD), release SELECT early: must NOT swap
        H.hold("SELECT"); H.play(0.25)
        H.eq(H.mode(), "TRACK", "on TRACK")
        H.tap("R1"); H.play(0.05)
        H.truthy(Modes.trackPage.pending and Modes.trackPage.pending ~= origInst, "swap previewed")
        H.hold("START"); H.play(0.05)
        H.eq(H.mode(), "MENU_HOLD", "entered MENU_HOLD")
        H.eq(Modes.trackPage.pending, nil, "pending cleared upon leaving TRACK")
        H.release("SELECT"); H.play(0.05)
        H.release("START"); H.play(0.1)
        H.eq(L.tracks[1].instrumentId, origInst, "releasing SELECT from MENU_HOLD did not swap instrument")

        -- Preview a swap, enter MENU_HOLD, release START early, then release SELECT: must NOT swap
        H.hold("SELECT"); H.play(0.25)
        H.tap("R1"); H.play(0.05)
        H.truthy(Modes.trackPage.pending, "swap previewed again")
        H.hold("START"); H.play(0.05)
        H.release("START"); H.play(0.05)
        H.release("SELECT"); H.play(0.1)
        H.eq(L.tracks[1].instrumentId, origInst, "aborting MENU_HOLD before SELECT release did not swap")

        -- Preview a swap, press R2 while releasing SELECT on the same frame: must NOT swap
        H.hold("SELECT"); H.play(0.25)
        H.tap("R1"); H.play(0.05)
        H.truthy(Modes.trackPage.pending, "swap previewed a third time")
        H.hold("R2"); H.release("SELECT"); H.play(0.05)
        H.release("R2"); H.play(0.1)
        H.eq(L.tracks[1].instrumentId, origInst, "simultaneous R2 + SELECT release did not swap")

        -- Clean SELECT release on TRACK still commits the swap
        H.hold("SELECT"); H.play(0.25)
        H.tap("R1"); H.play(0.05)
        local target = Modes.trackPage.pending
        H.truthy(target and target ~= origInst, "swap previewed for clean commit")
        H.release("SELECT"); H.play(0.05)
        H.eq(L.tracks[1].instrumentId, target, "clean SELECT release commits the swap")
    end },

    { "MENU_HOLD keeps stageMode consistent, holdFill starts at 0, and closing SOUND_CHECK stays on SOUND_CHECK", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")
        local L = M.Looper

        -- Swap track 1's X FX slot from default "tone" to "radio"
        L:setTrackFxSlot(1, "X", "radio")
        H.hold("SELECT"); H.play(0.25)
        H.eq(H.mode(), "TRACK", "on TRACK")
        H.hold("START"); H.play(0.05)
        H.eq(H.mode(), "MENU_HOLD", "in MENU_HOLD from TRACK")
        local prints = {}
        local origPrint = love.graphics.print
        love.graphics.print = function(t, ...) prints[#prints + 1] = tostring(t); return origPrint(t, ...) end
        Chrome:draw()
        love.graphics.print = origPrint
        local sawRadio, sawTone = false, false
        for _, s in ipairs(prints) do
            if s == "RADIO" then sawRadio = true end
            if s == "TONE" then sawTone = true end
        end
        H.truthy(sawRadio, "custom FX slot RADIO stays drawn during MENU_HOLD from TRACK")
        H.falsy(sawTone, "default FX label TONE does not flash during MENU_HOLD")
        H.release("SELECT", "START"); H.play(0.25)

        -- holdFill({ "SELECT", "START" }) on frame 1 of MENU_HOLD from TRANSPORT starts near 0 (not 83%)
        H.hold("START"); H.play(0.30)
        H.eq(H.mode(), "TRANSPORT", "on TRANSPORT")
        H.hold("SELECT")
        for _ = 1, 25 do
            H.play(1 / 60)
            if H.mode() == "MENU_HOLD" then break end
        end
        H.eq(H.mode(), "MENU_HOLD", "entered MENU_HOLD from TRANSPORT")
        local fill = Chrome:holdFill({ "SELECT", "START" })
        H.truthy(fill == nil or fill < 0.15, "MENU_HOLD cap fill starts near 0 on frame 1, not jumping to 83%")
        H.release("SELECT", "START"); H.play(0.25)

        -- Closing SOUND_CHECK continues drawing drawSoundCheck while sliding down
        local scDraws, rootDraws = 0, 0
        local origSC, origRoot = Chrome.drawSoundCheck, Chrome.drawMenuRoot
        Chrome.drawSoundCheck = function(self, ...) scDraws = scDraws + 1; return origSC(self, ...) end
        Chrome.drawMenuRoot = function(self, ...) rootDraws = rootDraws + 1; return origRoot(self, ...) end
        openMenu()
        M.Menu:openSoundCheck()
        H.play(0.05)
        M.Menu:close()
        H.play(0.05)
        H.falsy(M.Menu.open, "menu closed")
        H.eq(Chrome.menuState, "CLOSING", "sliding down")
        scDraws, rootDraws = 0, 0
        Chrome:draw()
        Chrome.drawSoundCheck = origSC
        Chrome.drawMenuRoot = origRoot
        H.truthy(scDraws > 0, "Sound Check keeps drawing while sliding down")
        H.eq(rootDraws, 0, "Root menu does not flash during Sound Check slide-down")
        H.play(0.25)
    end },

    { "the pattern rows and lists say changes are autosaved; other rows, and a failing save, don't", function()
        local M = boot()
        local Autosave = require("src.autosave")
        local function noteShown()
            local shown = false
            local orig = love.graphics.print
            love.graphics.print = function(t, ...)
                if tostring(t):find("AUTOSAVED - EVERY CHANGE IS KEPT", 1, true) then shown = true end
                return orig(t, ...)
            end
            love.draw()
            love.graphics.print = orig
            return shown
        end
        H.falsy(noteShown(), "not on the play screen")
        openMenu()
        H.truthy(noteShown(), "there as the menu opens, on GO TO PATTERN")
        goTo(M, "FONTS")
        H.falsy(noteShown(), "not on a display row")
        for _, id in ipairs({ "GOTO", "COPY", "CLEAR" }) do
            goTo(M, id)
            H.truthy(noteShown(), id .. " row")
            H.tap("B")
            H.eq(M.Menu.page, id, id .. " list open")
            H.truthy(noteShown(), id .. " list")
            Autosave.failed = true
            H.falsy(noteShown(), id .. " list while saves fail")
            Autosave.failed = false
            H.tap("A")
        end
    end },
}
