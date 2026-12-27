-- Input: press/release edges, key repeat, START combo flag
local H = require("helpers")

local function frames(Input, n)
    for _ = 1, n do
        H.time = H.time + 1 / 60
        Input:update(1 / 60)
    end
end

return {
    { "pressed and released fire for exactly one frame", function()
        local I = H.fresh().Input
        H.keys["j"] = true            -- B
        frames(I, 1)
        H.truthy(I.pressed.B, "pressed on first frame")
        frames(I, 1)
        H.falsy(I.pressed.B, "not pressed on second frame")
        H.truthy(I.down.B, "still down")
        H.keys["j"] = false
        frames(I, 1)
        H.truthy(I.released.B, "released")
        frames(I, 1)
        H.falsy(I.released.B, "released only once")
    end },

    { "key repeat: once on press, then every 0.08 s after 0.35 s", function()
        local I = H.fresh().Input
        H.keys["w"] = true
        local fires, firstRepeatAt = 0, nil
        for f = 1, 60 do
            frames(I, 1)
            if I.repeated.UP then
                fires = fires + 1
                if fires == 2 and not firstRepeatAt then firstRepeatAt = f end
            end
        end
        H.eq(fires, 9, "repeats in 1 s")
        H.truthy(firstRepeatAt >= 21 and firstRepeatAt <= 23, "first auto-repeat near 0.35 s (frame " .. firstRepeatAt .. ")")
        H.keys["w"] = false
        frames(I, 1)
        H.falsy(I.repeated.UP, "no repeat after release")
    end },

    { "combo flags clear when the modifier is pressed again", function()
        local I = H.fresh().Input
        for mod, key in pairs({ L2 = "lshift", R2 = "space", SELECT = "tab", START = "return" }) do
            I.comboUsed[mod] = true
            H.keys[key] = true
            frames(I, 1)
            H.falsy(I.comboUsed[mod], mod .. " cleared on press")
            H.keys[key] = false
            frames(I, 1)
        end
    end },

    { "combo flags survive the release frame until cleared", function()
        local I = H.fresh().Input
        H.keys["tab"] = true
        frames(I, 1)
        I.comboUsed.SELECT = true
        H.keys["tab"] = false
        frames(I, 1)
        H.truthy(I.released.SELECT, "release frame")
        H.truthy(I.comboUsed.SELECT, "still set so the tap check can see it")
        I:clearReleasedCombos()
        H.falsy(I.comboUsed.SELECT, "cleared after the frame")
    end },

    { "8-way direction from the D-pad", function()
        local I = H.fresh().Input
        H.keys["w"], H.keys["a"] = true, true
        frames(I, 1)
        H.eq(I:get8WayDirection(), "UP_LEFT", "up + left")
        H.keys["w"], H.keys["a"] = false, false
        frames(I, 1)
        H.eq(I:get8WayDirection(), "NEUTRAL", "nothing held")
    end },

    { "recording: latched, held, and blocked by R2", function()
        local I = H.fresh().Input
        H.falsy(I:isRecording(), "idle")
        I.recLatched = true
        H.truthy(I:isRecording(), "latched")
        I.recLatched = false
        H.keys["lshift"] = true       -- L2
        frames(I, 1)
        H.truthy(I:isRecording(), "L2 held")
        H.keys["space"] = true        -- R2
        frames(I, 1)
        H.falsy(I:isRecording(), "L2 + R2 = erase, not record")
    end },

    { "digital-only gamepad (axisCount == 0) still reads L2/R2 triggers", function()
        local I = H.fresh().Input
        local axes = { triggerleft = 0, triggerright = 0, leftx = 0, lefty = 0 }
        local pad = {
            isGamepad = function() return true end,
            getAxisCount = function() return 0 end,
            isGamepadDown = function() return false end,
            getGamepadAxis = function(_, name) return axes[name] or 0 end,
        }
        love.joystick = { getJoysticks = function() return { pad } end }
        I:refreshJoysticks()

        axes.triggerleft = 1.0
        frames(I, 1)
        H.truthy(I.pressed.L2, "L2 pressed on digital-only gamepad")
        H.truthy(I.down.L2, "L2 down on digital-only gamepad")
        H.truthy(I:isRecording(), "L2 triggers recording on digital-only gamepad")

        axes.triggerright = 1.0
        frames(I, 1)
        H.truthy(I.pressed.R2, "R2 pressed on digital-only gamepad")
        H.truthy(I.down.R2, "R2 down on digital-only gamepad")

        axes.triggerleft = 0
        axes.triggerright = 0
        frames(I, 1)
        H.truthy(I.released.L2, "L2 released")
        H.truthy(I.released.R2, "R2 released")
    end },

    { "a tap shorter than a frame still counts, through the app's events", function()
        local I = H.loadMain().Input
        love.gamepadpressed(nil, "a"); love.gamepadreleased(nil, "a")
        frames(I, 1)
        H.truthy(I.pressed.B, "B pressed")
        frames(I, 1)
        H.truthy(I.released.B, "and released on the next frame")
        frames(I, 1)
        H.falsy(I.down.B or I.pressed.B or I.released.B, "once only")

        love.keypressed("j", "j", false); love.keyreleased("j")
        frames(I, 1)
        H.truthy(I.pressed.B, "a keyboard tap too")
        frames(I, 2)

        love.gamepadaxis(nil, "triggerleft", 1); love.gamepadaxis(nil, "triggerleft", 0)
        frames(I, 1)
        H.truthy(I.pressed.L2, "and the handheld's L2 (a trigger axis)")
        frames(I, 2)
        H.falsy(I.down.L2, "L2 is up")
    end },

    { "let go and pressed again within one frame: a new press, not a hold", function()
        local I = H.loadMain().Input
        H.keys["j"] = true
        love.keypressed("j", "j", false)
        frames(I, 1)
        H.truthy(I.pressed.B, "first press")
        love.keypressed("j", "j", true)                 -- the system's key repeat
        frames(I, 1)
        H.truthy(I.down.B and not I.released.B and not I.pressed.B, "a repeat is still the same hold")
        love.keyreleased("j"); love.keypressed("j", "j", false)
        frames(I, 1)
        H.truthy(I.released.B, "released")
        frames(I, 1)
        H.truthy(I.pressed.B, "pressed again")
        frames(I, 1)
        H.truthy(I.down.B and not I.pressed.B, "then held")
        H.keys["j"] = false
        love.keyreleased("j")
        frames(I, 1)
        H.truthy(I.released.B, "a normal release")
        frames(I, 2)
        H.falsy(I.down.B or I.pressed.B, "and nothing after it")
    end },
}
