-- CORNERS tests from 2026-12-03 (TEST settings HOLDS: FILL, TEMPO: DOOR,
-- TOASTS, TRACK C: MARK, TOP BAR) and RECORD STOPPED's note count; the top
-- bar's star and line and the floor's CLOCK HINT from 2026-12-04.
local H = require("helpers")

local function boot()
    local M = H.loadMain()
    H.play(0.1)
    return M, M.Looper, M.Input
end

-- Boot the real game with a love.graphics that keeps every printed text.
-- frame() plays one frame and returns how many times each text was printed
local function bootCapturing()
    local texts = {}
    local noop = function() end
    H.graphicsOverride = setmetatable({
        newFont = function(a, b)
            local size = (type(a) == "string" and b or a) or 12
            return { size = size, getHeight = function() return size end,
                     getWidth = function(_, t) return #tostring(t) * math.floor(size * 0.6) end }
        end,
        getDimensions = function() return 640, 480 end,
        print = function(text) texts[#texts + 1] = tostring(text) end,
    }, { __index = function() return noop end })
    local M = H.loadMain()
    H.graphicsOverride = nil
    H.play(0.1)
    local function frame()
        for i = #texts, 1, -1 do texts[i] = nil end
        H.play(1 / 60)
        local seen = {}
        for _, t in ipairs(texts) do seen[t] = (seen[t] or 0) + 1 end
        return seen
    end
    return M, frame, require("src.ui.chrome")
end

return {
    { "RECORD STOPPED says how many notes the recording kept", function()
        local _, L = boot()
        H.tap("L2"); H.tap("B"); H.tap("Y"); H.tap("L2")
        H.eq(L.toastText, "RECORD STOPPED - 2 NOTES", "two hits")
        H.tap("L2"); H.tap("B"); H.tap("L2")
        H.eq(L.toastText, "RECORD STOPPED - 1 NOTE", "one, and only this recording's")
        H.tap("L2"); H.play(0.5); H.tap("L2")
        H.eq(L.toastText, "RECORD STOPPED - NO NOTES", "nothing played")
    end },

    { "RECORD STOPPED counts every pass since L2 started it", function()
        local _, L = boot()
        L:setPlaying(true)
        H.tap("L2"); H.tap("B")
        H.play(H.loopSeconds(L) + 0.1)            -- a new take each loop
        H.tap("Y"); H.tap("L2")
        H.eq(L.toastText, "RECORD STOPPED - 2 NOTES", "both passes")
    end },

    { "quiet toasts: the floor keeps its hints and the L2 cell answers", function()
        local _, frame, Chrome = bootCapturing()
        H.eq(Chrome.mockOpt.TOASTS, "QUIET", "QUIET by default")
        H.tap("L2")
        local seen = frame()
        H.truthy(seen["MENU"], "latched: the floor's hints stay up")
        H.tap("B"); H.tap("Y"); H.tap("L2")
        seen = frame()
        H.truthy(seen["+2 NOTES"], "the L2 cell says what the take kept")
        H.truthy(seen["MENU"], "stopped: the hints stay up")
        H.play(Chrome.QUIET_RESULT)
        seen = frame()
        H.falsy(seen["+2 NOTES"], "then it goes")
        H.truthy(seen["RECORD"], "back to RECORD")
        -- ALL: the toasts take the floor as before
        Chrome.mockOpt.TOASTS = "ALL"
        H.tap("L2")
        seen = frame()
        H.falsy(seen["MENU"], "ALL: the toast covers the hints")
        H.tap("L2")
        seen = frame()
        H.truthy(seen["RECORD"], "ALL: the L2 cell stays as it was")
    end },

    { "quiet toasts: the boot toast leaves the floor to the tracks", function()
        local _, frame, Chrome = bootCapturing()
        local L = require("src.looper")
        L:showToast("READY - TAP [SELECT] TO SWITCH TRACKS")
        local seen = frame()
        H.falsy(seen["READY"], "QUIET: no toast")
        H.truthy(seen["PAUSE"], "the hints stay")
        Chrome.mockOpt.TOASTS = "ALL"
        seen = frame()
        H.truthy(seen["READY"], "ALL: the toast")
    end },

    { "holding START fills its cap and says what the hold opens", function()
        local _, frame, Chrome = bootCapturing()
        local Input, Modes = require("src.input"), require("src.modes")
        H.eq(Chrome.mockOpt.FILL, "ON", "ON by default")
        H.hold("START")
        local seen = frame()
        H.truthy(seen["CLOCK"], "PAUSE turns into CLOCK while START is held")
        H.falsy(seen["PAUSE"], "and PAUSE goes")
        local fill, own = Chrome:holdFill({ "START" })
        H.near(fill, Input.startHoldTime / Modes.TRANSPORT_HOLD, "filled as far as the hold has gone", 1e-6)
        H.truthy(own, "it's START's own hold")
        H.hold("SELECT")
        H.play(0.05)
        H.eq(Chrome:holdFill({ "START" }), 0, "with SELECT too, it's the menu's hold, not START's")
        local both, bothOwn = Chrome:holdFill({ "SELECT", "START" })
        H.truthy(bothOwn and both > 0, "the menu's cap fills")
        H.release("SELECT", "START"); H.play(0.1)
        Chrome.mockOpt.FILL = "OFF"
        H.hold("START")
        seen = frame()
        H.truthy(seen["PAUSE"], "OFF: PAUSE stays")
        H.eq(Chrome:holdFill({ "START" }), nil, "OFF: nothing fills")
        H.release("START"); H.play(0.1)
    end },

    { "START's hint says PLAY while the music is stopped, PAUSE while it plays", function()
        local _, frame, Chrome = bootCapturing()
        local L = require("src.looper")
        L:setPlaying(true)
        local seen = frame()
        H.truthy(seen["PAUSE"] and not seen["PLAY"], "playing: PAUSE")
        local hint = Chrome.FLOOR_HINTS.NORMAL[2]
        local width = Chrome:drawUnifiedHint(0, hint, { 1, 1, 1, 1 }, true)
        H.tap("START")
        H.falsy(L.playing, "a tap pauses")
        seen = frame()
        H.truthy(seen["PLAY"] and not seen["PAUSE"], "paused: PLAY")
        H.eq(Chrome:drawUnifiedHint(0, hint, { 1, 1, 1, 1 }, true), width, "nothing beside it moves")
        H.play(0.5)                               -- past the double tap
        H.hold("START")
        seen = frame()
        H.truthy(seen["CLOCK"] and not seen["PLAY"], "still CLOCK while START is held")
        H.release("START"); H.play(0.1)
        H.truthy(L.playing, "let go early it's a tap: it plays")
        seen = frame()
        H.truthy(seen["PAUSE"] and not seen["PLAY"], "playing again: PAUSE")
    end },

    { "the tempo door: a START cap by the tempo when ON, an outline while held", function()
        local _, frame, Chrome = bootCapturing()
        H.eq(Chrome.mockOpt.DOOR, "HOLD", "HOLD by default")
        Chrome.mockOpt.DOOR = "OFF"
        local off = frame()["START"] or 0
        Chrome.mockOpt.DOOR = "ON"
        H.eq(frame()["START"] or 0, off + 1, "ON: one more START, in the top bar")
        Chrome.mockOpt.DOOR = "HOLD"
        H.eq(frame()["START"] or 0, off, "HOLD: nothing at rest")
        H.hold("START")
        frame()                                   -- draws the outline without errors
        H.play(0.4)
        H.eq(require("src.modes").current, "TRANSPORT", "the Clock page opens")
        frame()
        H.release("START"); H.play(0.1)
    end },

    { "track C's mark: the letter, or three stars under CORNERS", function()
        local _, frame, Chrome = bootCapturing()
        local L = require("src.looper")
        H.eq(Chrome.mockOpt.TRACKC, "LETTER", "LETTER by default")
        H.truthy(frame()["C CHORDS"], "LETTER: the strip says C CHORDS")
        Chrome.mockOpt.TRACKC = "TRIAD"
        local seen = frame()
        H.falsy(seen["C CHORDS"], "TRIAD: no letter on the strip")
        H.truthy(seen["CHORDS"], "just CHORDS")
        L.activeTrack = L.LANE
        seen = frame()
        H.falsy(seen["C CHORDS"], "nor on the floor's chip")
        Chrome.mockOpt.LAYOUT = "CLASSIC"
        H.truthy(frame()["C CHORDS"], "CLASSIC keeps its letter")
    end },

    { "the top bar's middle: less of it for each step of TOP BAR", function()
        local _, frame, Chrome = bootCapturing()
        local L = require("src.looper")
        local num = tostring(L.bpm)
        local loop = (L.bars == 1) and "1 BAR" or (L.bars .. " BARS")
        H.eq(Chrome.mockOpt.TOPBAR, "PULSE", "PULSE by default")
        Chrome.mockOpt.TOPBAR = "FULL"
        local seen = frame()
        H.truthy(seen["CHORD"] and seen[loop] and seen[num .. " BPM"], "FULL: the chord pill, the loop length, the tempo")
        Chrome.mockOpt.TOPBAR = "NO-CHORD"
        seen = frame()
        H.falsy(seen["CHORD"], "NO-CHORD: no pill")
        H.truthy(seen[loop], "the beat dots and loop length stay")
        for _, style in ipairs({ "PULSE", "BARE" }) do
            Chrome.mockOpt.TOPBAR = style
            seen = frame()
            H.falsy(seen["CHORD"] or seen[loop], style .. ": no pill, no loop length")
            H.truthy(seen[num] and seen["BPM"], style .. ": the tempo, its number on its own")
        end
        -- the line under it, and the door along it, stopped, playing and recording
        Chrome.mockOpt.TOPBAR = "PULSE"
        for _, line in ipairs({ "ON", "OFF" }) do
            Chrome.mockOpt.LINE = line
            for _, door in ipairs({ "OFF", "HOLD", "ON" }) do
                Chrome.mockOpt.DOOR = door
                L:setPlaying(false); frame()
                L:setPlaying(true); frame()
                H.hold("START"); frame()
                H.release("START"); H.play(0.1)
            end
        end
        H.tap("L2"); frame()
        H.tap("L2"); H.play(0.1)
    end },

    { "the top bar's middle sits in the middle of the screen, whatever the corners hold", function()
        local _, _, Chrome = bootCapturing()
        H.eq(Chrome:topMiddleLeft(160, 480, 100), 270, "centred on the screen")
        H.eq(Chrome:topMiddleLeft(120, 480, 100), 270, "a shorter left cell doesn't pull it")
        H.eq(Chrome:topMiddleLeft(160, 520, 100), 270, "nor a shorter right one")
        H.eq(Chrome:topMiddleLeft(270, 480, 100), 278, "a long left cell nudges it right, clear of the cell")
        H.eq(Chrome:topMiddleLeft(160, 360, 100), 252, "a long right cell nudges it left")
        H.eq(Chrome:topMiddleLeft(260, 360, 120), 250, "tight room centres symmetrically between corners")
    end },

    { "the top bar's star: ONE swells on the bar's first beat, BEAT on every beat", function()
        local _, _, Chrome = bootCapturing()
        local L = require("src.looper")
        local C = require("src.config").COLORS
        local inst = { 0.5, 0.6, 0.7, 1 }
        local real, got = Chrome.drawStarGlint, nil
        Chrome.drawStarGlint = function(_, _, _, r, col) got = { r = r, col = col } end
        local function at(beat, rec, stopped)
            got = nil
            L.playing, L.currentBeat, L.tick = not stopped, beat, (beat - 1) * L.PPQN
            Chrome:drawBeatPulse(0, 0, inst, rec)
            return got
        end
        H.eq(Chrome.mockOpt.STAR, "ONE", "ONE by default")
        local one, two = at(1), at(2)
        H.eq(one.col, inst, "ONE: the 1 in the track's colour")
        H.eq(two.col, C.TEXT, "the other beats white")
        H.truthy(one.r >= 7 and two.r < 4, "and only the 1 swells")
        H.eq(at(1, true).col, C.RED, "red while recording")
        Chrome.mockOpt.STAR = "BEAT"
        two = at(2)
        H.truthy(two.r >= 5, "BEAT: every beat swells")
        H.eq(at(1).col, inst, "the 1 still in the track's colour")
        H.falsy(at(1, false, true), "stopped: no star, a dim diamond")
        Chrome.drawStarGlint = real
    end },

    { "the floor's hold hint takes turns between SOUND and CLOCK when nothing is pressed", function()
        local _, frame, Chrome = bootCapturing()
        H.eq(Chrome.mockOpt.CLOCKHINT, "IDLE", "IDLE by default")
        H.tap("B")
        local seen = frame()
        local holds = seen["HOLD"] or 0
        H.truthy(seen["SOUND"] and seen["PAUSE"] and not seen["CLOCK"], "just played: HOLD SELECT SOUND, START PAUSE")
        H.play(Chrome.HINT_IDLE_AFTER + 0.1)
        seen = frame()
        H.truthy(seen["CLOCK"] and not seen["SOUND"], "idle: CLOCK in SOUND's place")
        H.truthy(seen["PAUSE"], "START PAUSE stays")
        H.eq(seen["HOLD"] or 0, holds, "as HOLD START CLOCK")
        H.play(Chrome.HINT_IDLE_SWAP)
        H.truthy(frame()["SOUND"], "then they take turns")
        H.play(Chrome.HINT_IDLE_SWAP)
        H.truthy(frame()["CLOCK"], "and again")
        H.tap("B")
        H.truthy(frame()["SOUND"], "a press brings SOUND back")
        Chrome.mockOpt.CLOCKHINT = "OFF"
        H.play(Chrome.HINT_IDLE_AFTER + 0.1)
        seen = frame()
        H.truthy(seen["SOUND"] and not seen["CLOCK"], "OFF: SOUND stays")
    end },

    { "after a take that kept notes, the floor says how to undo it for a while", function()
        local M, frame, Chrome = bootCapturing()
        local Modes = require("src.modes")
        Chrome.mockOpt.CLOCKHINT = "OFF"
        H.eq(Chrome.mockOpt.UNDOHINT, "TAKE", "TAKE by default")
        H.falsy(frame()["UNDO"], "nothing to undo yet")
        H.tap("L2"); H.play(0.1); H.tap("B"); H.play(0.2); H.tap("L2")
        local seen = frame()
        H.truthy(seen["UNDO"] and not seen["SOUND"], "after the take: UNDO in SOUND's place")
        H.truthy(seen["PAUSE"], "START PAUSE stays")
        H.play(Modes.UNDO_HINT_TIME + 0.1)
        seen = frame()
        H.truthy(seen["SOUND"] and not seen["UNDO"], "then SOUND comes back")

        H.tap("L2"); H.play(0.3); H.tap("L2")
        H.falsy(frame()["UNDO"], "a take with no notes offers nothing")

        H.tap("L2"); H.play(0.1); H.tap("Y"); H.play(0.2); H.tap("L2")
        H.truthy(frame()["UNDO"], "the next take with notes offers it again")
        H.tap("L2")
        H.falsy(frame()["UNDO"], "a new take starts: it goes")
        H.tap("A"); H.play(0.2); H.tap("L2")
        H.truthy(frame()["UNDO"], "back once that take ends")
        H.hold("L2", "R2"); H.play(0.1); H.tap("LEFT"); H.release("L2", "R2"); H.play(0.1)
        H.falsy(frame()["UNDO"], "used: it goes")

        M.Looper.toastTimer = 0                     -- UNDO's toast has the floor for now
        H.hold("L2"); H.play(0.1); H.tap("B"); H.play(0.6); H.release("L2"); H.play(0.05)
        H.truthy(frame()["UNDO"], "a held take offers it too")
        Chrome.mockOpt.UNDOHINT = "OFF"
        H.falsy(frame()["UNDO"], "OFF: never")
        Chrome.mockOpt.UNDOHINT = "TAKE"
    end },

    { "O3 toast audit: kinds, durations, drops, and cap-glyph hints", function()
        local M, frame = bootCapturing()
        local L = M.Looper
        local Toast = require("src.toast")
        H.eq(L.toastTimer, 0, "boot starts without a boot toast")

        -- Dropped toasts stay silent: track switch, clock pause, Sound-page setting rows
        H.tap("SELECT"); H.play(0.05)
        H.eq(L.toastTimer, 0, "track switch drops its toast")
        H.tap("START"); H.play(0.05)
        H.eq(L.toastTimer, 0, "clock pause/play drops its toast")

        -- Named durations: blip (1.2 s), state (2.0 s), warn (3.0 s)
        L:showToast("PATTERN B", "blip")
        H.eq(Toast.duration, 1.2, "blip lasts 1.2 s")
        L:showToast("SESSION RESTORED", "state")
        H.eq(Toast.duration, 2.0, "state lasts 2.0 s")
        L:showToast("NOTHING TO UNDO", "warn")
        H.eq(Toast.duration, 3.0, "warn lasts 3.0 s")

        -- Cap-glyph hint renders alongside toast text (FRESH -> L2+R2 + <- UNDO)
        L:freshSession()
        H.eq(Toast.kind, "warn", "fresh session is a warn toast")
        H.truthy(Toast.hint == Toast.HINT_UNDO, "attaches unified undo cap hint")
        local seen = frame()
        H.truthy(seen["FRESH"], "renders title")
        H.truthy(seen["L2"] and seen["R2"] and seen["UNDO"], "renders keycap hint beside toast")
        H.play(3.1)
        H.eq(Toast.hint, nil, "hint clears when toast expires")
    end },
}
