-- MENU -> MY STATS (src/stats.lua, src/ui/chrome/menu_stats.lua)
local H = require("helpers")

local function boot()
    if H.files then H.files["stats.txt"] = nil end
    local M = H.loadMain()
    return M, require("src.stats")
end

return {
    { "played notes count by instrument, sound and track; playback does not", function()
        local _, St = boot()
        local L = require("src.looper")
        H.eq(St.data.notes, 0, "fresh stats")
        H.tap("B"); H.tap("A"); H.tap("B")
        H.eq(St.data.notes, 3, "three notes played on drums")
        H.eq(St.sessionNotes, 3, "this session")
        H.eq(St.data.notesBy.drums, 3, "by instrument")
        H.eq(St.data.trackNotes[1], 3, "by track")
        local soundTotal = 0
        for _, n in pairs(St.data.soundBy) do soundTotal = soundTotal + n end
        H.eq(soundTotal, 3, "by sound")

        -- record a take, then let it play back: playback adds nothing
        H.tap("L2"); H.tap("B"); H.tap("L2"); H.play(0.1)
        H.eq(St.data.loops, 1, "a take that kept a note counts as a loop")
        local before = St.data.notes
        L:setPlaying(true); H.play(L:getLoopDuration() + 0.2)
        H.eq(St.data.notes, before, "looper playback is not counted as played notes")
        H.truthy(St.data.jamSec > 0, "jam time while the transport runs")
        H.truthy(St.data.fastestBpm >= 60, "fastest BPM seen")
        H.truthy(next(St.data.keySec) ~= nil, "time credited to the key")
    end },

    { "bends: a D-pad press while a note is held", function()
        local _, St = boot()
        H.tap("SELECT"); H.tap("SELECT")            -- track 3: bass
        H.hold("B"); H.play(0.2)
        H.tap("UP"); H.tap("RIGHT")
        H.release("B"); H.play(0.1)
        H.eq(St.data.bends, 2, "two bends")
        H.tap("UP")
        H.eq(St.data.bends, 2, "D-pad with nothing held is not a bend")
    end },

    { "saved to stats.txt and read back; a damaged file starts clean", function()
        local _, St = boot()
        H.tap("B"); H.tap("B")
        H.truthy(St:save(), "saved")
        H.truthy(H.files["stats.txt"] ~= nil, "file written")
        package.loaded["src.stats"] = nil
        local St2 = require("src.stats")
        St2:load()
        H.eq(St2.data.notes, 2, "notes read back")
        H.eq(St2.data.boots, 2, "a second boot counted")
        H.eq(St2.data.days, 1, "same day is still one day")

        H.files["stats.txt"] = "{ notes = -5, notesBy = { drums = \"lots\" }, trackNotes = { 1, 2 }"
        package.loaded["src.stats"] = nil
        local St3 = require("src.stats")
        St3:load()
        H.eq(St3.data.notes, 0, "damaged file: counters start from zero")

        -- Non-finite (inf) values are rejected by sanitize
        H.files["stats.txt"] = "return { notes = 1/0, jamSec = 1/0, notesBy = { drums = 1/0 } }"
        package.loaded["src.stats"] = nil
        local St4 = require("src.stats")
        St4:load()
        H.eq(St4.data.notes, 0, "inf notes rejected")
        H.eq(St4.data.jamSec, 0, "inf jamSec rejected")
        H.eq(St4.data.notesBy.drums, nil, "inf notesBy rejected")
    end },

    { "same-frame L2 + note press counts RECORD without falsely lighting LAYER", function()
        local _, St = boot()
        -- Hold L2 and B on the very same frame (punch-in on an empty track)
        H.hold("L2", "B"); H.play(0.1); H.release("B"); H.play(0.25); H.release("L2"); H.play(0.1)
        H.eq(St.data.loops, 1, "same-frame punch-in still counts as a loop")
        H.truthy(St:isFound("RECORD"), "RECORD lit on same-frame punch-in")
        H.falsy(St:isFound("LAYER"), "empty track does not falsely light LAYER")
        -- Second same-frame punch-in on the now-populated track SHOULD light LAYER
        H.hold("L2", "A"); H.play(0.1); H.release("A"); H.play(0.25); H.release("L2"); H.play(0.1)
        H.eq(St.data.loops, 2, "second punch-in counts")
        H.truthy(St:isFound("LAYER"), "second take lights LAYER")
    end },

    { "the page opens, races, switches to tallies and goes back", function()
        local _, St = boot()
        local Menu = require("src.menu")
        St.data.notesBy = { drums = 50, bass = 80, pad = 10 }
        St.data.notes = 140
        H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1)
        Menu:openStats()
        H.eq(Menu.page, "MY_STATS", "on the stats page")
        H.play(3.0)
        local r = St:ranking()
        H.eq(r[1].id, "bass", "bass leads")
        H.eq(r[3].id, "pad", "pad last")
        H.tap("RIGHT")
        H.eq(Menu.statsView, "TALLIES", "tallies view")
        H.play(0.5)
        H.tap("A")
        H.eq(Menu.page, "ROOT", "A goes back to the menu")
    end },

    { "FOUND lights a star the first time each thing is done, keeps it, and HELP draws", function()
        local _, St = boot()
        local Menu = require("src.menu")
        local Chrome = require("src.ui.chrome")
        H.falsy(St:isFound("PLAY"), "nothing found on a fresh device")
        H.tap("B"); H.play(0.05)
        H.truthy(St:isFound("PLAY"), "a note: PLAY")
        H.tap("L2"); H.tap("B"); H.tap("L2"); H.play(0.1)
        H.truthy(St:isFound("RECORD"), "a take that kept a note: RECORD")
        H.falsy(St:isFound("LAYER"), "the first take on a track isn't a layer")
        H.tap("L2"); H.tap("A"); H.tap("L2"); H.play(0.1)
        H.truthy(St:isFound("LAYER"), "another take on the same track: LAYER")
        H.hold("R2"); H.play(0.1); H.release("R2"); H.play(0.1)
        H.truthy(St:isFound("FX"), "holding R2: LIVE FX")
        H.hold("L2", "R2"); H.play(0.1); H.tap("LEFT"); H.release("L2", "R2"); H.play(0.1)
        H.truthy(St:isFound("UNDO"), "undo")
        H.falsy(St:isFound("TRACKS"), "still on track 1")
        H.tap("SELECT"); H.play(0.1)
        H.truthy(St:isFound("TRACKS"), "a SELECT tap to track 2: NEXT TRACK")
        H.falsy(St:isFound("CLOCK") or St:isFound("SONG") or St:isFound("CHORDS"), "not the rest")
        H.truthy(St:save(), "saved")
        local St2 = require("src.stats")
        St2:load()
        H.truthy(St2:isFound("LAYER") and not St2:isFound("CLOCK"), "read back from stats.txt")

        H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1)
        Menu:openHelp()
        H.eq(Menu.page, "HELP", "the Help list")
        Chrome:draw()
        H.tap("B")
        H.eq(Menu.page, "CONTROLS", "B opens CONTROLS")
        Chrome:draw()
        H.tap("A")
        H.eq(Menu.page, "HELP", "A goes back to the list")
        H.tap("DOWN"); H.tap("B")
        H.eq(Menu.page, "FOUND", "then FOUND")
        H.eq(Menu.foundRow, 1, "the cursor starts on PLAY")
        Chrome:draw()
        H.tap("RIGHT")
        H.truthy(Menu.foundRow ~= 1, "the D-pad moves between stars")
        Chrome:draw()
        H.tap("A"); H.tap("A")
        H.eq(Menu.page, "ROOT", "back to the menu")
    end },

    { "formatting", function()
        local St = require("src.stats")
        H.eq(St.formatCount(1234567), "1,234,567", "thousands")
        H.eq(St.formatCount(999), "999", "small")
        H.eq(St.formatTime(3725), "1H 02M", "hours")
        H.eq(St.formatTime(125), "2M 05S", "minutes")
        H.eq(St.formatTime(9), "9S", "seconds")
    end },
}
