-- MENU -> MY STATS (src/stats.lua, src/ui/chrome/menu_stats.lua)
local H = require("helpers")

local function boot()
    H.files["stats.txt"] = nil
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

    { "formatting", function()
        local St = require("src.stats")
        H.eq(St.formatCount(1234567), "1,234,567", "thousands")
        H.eq(St.formatCount(999), "999", "small")
        H.eq(St.formatTime(3725), "1H 02M", "hours")
        H.eq(St.formatTime(125), "2M 05S", "minutes")
        H.eq(St.formatTime(9), "9S", "seconds")
    end },
}
