-- CORNERS tests from 2026-12-03 (TEST settings HOLDS: FILL, TEMPO: DOOR,
-- TOASTS, TRACK C: MARK) and RECORD STOPPED's note count.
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

    { "the tempo door: a START cap by the tempo when ON, an outline while held", function()
        local _, frame, Chrome = bootCapturing()
        H.eq(Chrome.mockOpt.DOOR, "OFF", "OFF by default")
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
        local bpm = string.format("%d BPM", L.bpm)
        local loop = (L.bars == 1) and "1 BAR" or (L.bars .. " BARS")
        H.eq(Chrome.mockOpt.TOPBAR, "FULL", "FULL by default")
        local seen = frame()
        H.truthy(seen["CHORD"] and seen[loop] and seen[bpm], "FULL: the chord pill, the loop length, the tempo")
        Chrome.mockOpt.TOPBAR = "NO-CHORD"
        seen = frame()
        H.falsy(seen["CHORD"], "NO-CHORD: no pill")
        H.truthy(seen[loop], "the beat dots and loop length stay")
        for _, style in ipairs({ "PULSE", "BARE" }) do
            Chrome.mockOpt.TOPBAR = style
            seen = frame()
            H.falsy(seen["CHORD"] or seen[loop], style .. ": no pill, no loop length")
            H.truthy(seen[bpm], style .. ": the tempo")
        end
        -- PULSE's star while stopped and recording, and the door's cell
        Chrome.mockOpt.TOPBAR = "PULSE"
        L:setPlaying(false); frame()
        L:setPlaying(true); H.tap("L2"); frame()
        Chrome.mockOpt.DOOR = "CELL"
        frame()
        H.hold("START"); frame()
        H.release("START"); H.play(0.1)
    end },
}
