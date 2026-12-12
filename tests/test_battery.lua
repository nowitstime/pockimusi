-- The floor's battery (src/ui/chrome/battery.lua, Perf:pollBattery)
local H = require("helpers")

local function setup(level, charging)
    H.loadMain()
    local C = require("src.ui.chrome")
    local P = require("src.perf")
    P.readBattery = function(self) self.battery, self.charging = level, charging end
    P._capTimer = nil
    return C, P
end

return {
    { "the BATTERY setting: AUTO, LOW-ONLY, OFF", function()
        local C, P = setup(64, false)
        H.eq(C.mockOpt.BATTERY, "AUTO", "AUTO by default")
        H.truthy(C:batteryWanted(0), "AUTO: shown with a battery")
        C:setMockOpt("BATTERY", "LOW-ONLY")
        H.falsy(C:batteryWanted(0), "LOW-ONLY: hidden at 64%")
        P.battery = 12
        H.truthy(C:batteryWanted(0), "LOW-ONLY: shown at 12%")
        P.charging = true
        H.falsy(C:batteryWanted(0), "LOW-ONLY: hidden while charging")
        C:setMockOpt("BATTERY", "OFF")
        P.charging = false
        H.falsy(C:batteryWanted(0), "OFF: never")
        C:setMockOpt("BATTERY", "AUTO")
    end },

    { "no battery, no battery shown", function()
        local C, P = setup(nil, false)
        H.falsy(C:batteryWanted(0), "a desktop without a battery")
    end },

    { "the battery is read every few seconds, overlay or not", function()
        local _, P = setup(50, false)
        local reads = 0
        P.readBattery = function(self) reads = reads + 1; self.battery = 50 end
        P._capTimer = nil
        P:pollBattery(0)
        H.eq(reads, 1, "read on the first frame")
        P:pollBattery(1.0)
        H.eq(reads, 1, "not again a second later")
        P:pollBattery(P.BATTERY_EVERY)
        H.eq(reads, 2, "again after BATTERY_EVERY")
    end },

    { "it takes the floor's end only when every hint still fits", function()
        local C = setup(64, false)
        local white = { 1, 1, 1, 1 }
        require("src.looper").toastTimer = 0   -- no toast: the hints decide
        -- fixed widths, so this doesn't hang on the font: the menu 120, the
        -- hints after x 245
        local saved, savedLeft = C.drawUnifiedHint, C.floorHintsLeft
        local hintW = 100
        C.drawUnifiedHint = function(self, x, h, col, dry) return (h == self.FLOOR_MENU) and 120 or hintW end
        C.floorHintsLeft = function() return 245 end
        local room = C.BAT_EDGE - C.BAT_CAP_W - 120 - 10 - 245    -- 217 for two hints and a gap
        hintW = math.floor((room - C.HINT_GAP_MIN) / 2)
        H.truthy(C:floorFitsBattery("NORMAL", "NORMAL", nil, white, 463), "fits when the hints leave the gap")
        hintW = hintW + 1
        H.falsy(C:floorFitsBattery("NORMAL", "NORMAL", nil, white, 463), "steps aside a pixel past that")
        require("src.looper").toastTimer = 1
        H.truthy(C:floorFitsBattery("NORMAL", "NORMAL", nil, white, 463), "a toast makes room for it")
        require("src.looper").toastTimer = 0
        C.drawUnifiedHint, C.floorHintsLeft = saved, savedLeft
        for _, style in ipairs(C.MOCK_OPTS.BATCAP) do
            C:setMockOpt("BATCAP", style)
            H.eq(C:batteryStyle(), style, style .. ": the test switch")
        end
        C:setMockOpt("BATCAP", "SPLIT")
    end },
}
