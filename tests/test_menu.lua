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

    { "the look changes from the menu, is remembered, and every look draws the settings pages", function()
        local M = boot()
        local Chrome = require("src.ui.chrome")
        local Config = require("src.config")
        H.eq(Chrome.look, "PLATE", "starts on PLATE")
        H.eq(Chrome.mockOpt.DPAD, "STAR", "default D-pad is STAR")
        H.eq(Chrome.mockOpt.LABELS, "REVEAL", "default labels is REVEAL")
        H.eq(Chrome.mockOpt.EMBLEM, "CLEAN", "default emblem is CLEAN")
        openMenu()
        goTo(M, "LOOK")
        H.tap("RIGHT")
        H.eq(Chrome.look, "CLASSIC", "RIGHT wraps to CLASSIC")
        H.eq(Config.MODE_COLORS.TRACK, Config.COLORS.PINK, "classic colours back")
        H.tap("LEFT")
        H.eq(Chrome.look, "PLATE", "LEFT wraps back to PLATE")
        goTo(M, "OPT")
        H.tap("RIGHT")
        H.eq(Chrome.mockOpt.DPAD, "DIAL", "D-pad option toggles to DIAL")
        H.truthy(H.files["display.txt"]:find("dpad=DIAL", 1, true), "option remembered")
        H.eq(Chrome.MOCK, "D", "plate is style D")
        H.truthy(H.files["display.txt"]:find("look=PLATE\n", 1, true), "remembered")
        H.tap("START"); H.play(0.2)
        boot(true)
        H.eq(require("src.ui.chrome").look, "PLATE", "restored after a restart")
        H.eq(require("src.ui.chrome").mockOpt.DPAD, "DIAL", "option restored")
        -- every look draws Track, Clock, Mix, Live FX, Erase and Fresh
        local C2 = require("src.ui.chrome")
        local combos = {}
        for _, l in ipairs(C2.LOOKS) do combos[#combos + 1] = { l.name } end
        local embs = C2.MOCK_OPTS.EMBLEM
        for _, d in ipairs(C2.MOCK_OPTS.DPAD) do
            for _, lb in ipairs(C2.MOCK_OPTS.LABELS) do
                combos[#combos + 1] = { "PLATE", d, lb, embs[(#combos % #embs) + 1] }
            end
        end
        for _, c in ipairs(combos) do
            C2:setLook(c[1])
            if c[2] then C2:setMockOpt("DPAD", c[2]); C2:setMockOpt("LABELS", c[3]); C2:setMockOpt("EMBLEM", c[4]) end
            H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("RIGHT"); H.release("SELECT"); H.play(0.1)
            H.hold("START"); H.play(0.3); H.tap("A"); H.release("START"); H.play(0.1)
            H.hold("SELECT", "R2"); H.play(0.2); H.release("SELECT", "R2"); H.play(0.1)
            H.hold("R2", "UP"); H.play(0.2); H.release("R2", "UP"); H.play(0.1)
            H.hold("L2", "R2"); H.play(0.1); H.release("L2", "R2"); H.play(0.1)
            H.hold("L2", "R2", "SELECT"); H.play(0.1); H.release("L2", "R2", "SELECT"); H.play(0.1)
        end
        -- the style tests draw too: ornament, loop ticks, motion, the boot screen
        C2:setLook("PLATE")
        for _, o in ipairs(C2.MOCK_OPTS.ORNAMENT) do
            C2:setMockOpt("ORNAMENT", o); C2:setMockOpt("TICKS", "LOOP"); C2:setMockOpt("MOTION", "ON")
            H.play(0.1)
            H.hold("SELECT"); H.play(0.3); H.tap("B"); H.release("SELECT"); H.play(0.3)
            H.hold("START"); H.play(0.3); H.release("START"); H.play(0.1)
        end
        C2:setMockOpt("BOOT", "ON"); C2.bootPreview = true; C2:startBoot()
        H.play(1.2)
        H.falsy(C2.bootDone, "the boot screen is still up")
        H.play(5.6)
        H.truthy(C2.bootDone, "and then gone")
        C2:setMockOpt("MOTION", "OFF"); C2:setMockOpt("ORNAMENT", "OFF"); C2:setMockOpt("TICKS", "OFF"); C2:setMockOpt("BOOT", "OFF")
        C2:setLook("CLASSIC")
        local Cf2 = require("src.config")
        H.eq(Cf2.MODE_COLORS.TRACK, Cf2.COLORS.PINK, "classic again")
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

    { "tape deck tests draw in every combination, recording and on a page", function()
        H.loadMain(); H.play(0.1)
        local C2 = require("src.ui.chrome")
        local L = require("src.looper")
        for t = 1, 4 do
            L.tracks[t].events = {
                { tick = 0, len = 0, action = "B", vel = 0.95, degree = 1, octave = 0 },
                { tick = 480, len = 0, action = "X", vel = 0.5, chance = 0.5, degree = 1, octave = 0 },
                { tick = 960, len = 3000, action = "A", vel = 0.8, degree = 1, octave = 0,
                  bend = { { dt = 100, semis = 2 }, { dt = 200, semis = 0 } } },
            }
        end
        L.tracks[2].muted = true
        local keys = { "LANES", "ROWS", "INK", "BEND", "HEADER", "FRAME", "RIM", "PLAYHEAD", "LIFE" }
        for n = 0, 199 do
            for i, k in ipairs(keys) do
                local list = C2.MOCK_OPTS[k]
                C2:setMockOpt(k, list[((n * (i + 2) + i) % #list) + 1])
            end
            L.activeTrack = (n % 5) + 1
            love.draw()
        end
        H.truthy(C2:deckMockOn(), "a test deck is on")
        H.tap("L2"); H.hold("B"); H.play(0.3); love.draw(); H.release("B"); H.tap("L2")
        H.hold("SELECT"); H.play(0.3); love.draw(); H.release("SELECT"); H.play(0.1)
        for _, k in ipairs(keys) do C2:setMockOpt(k, C2.MOCK_OPTS[k][1]) end
        H.falsy(C2:deckMockOn(), "all off: the original deck")
    end },
}
