-- ============================================================================
-- src/input.lua — Hardware Input Abstraction (Gamepad + Keyboard + Hold Timers)
-- ============================================================================

local Input = {
    BUTTON_LIST = {
        "UP", "DOWN", "LEFT", "RIGHT",
        "B", "A", "Y", "X",
        "L1", "R1", "L2", "R2",
        "SELECT", "START"
    },
    down = {},
    pressed = {},
    released = {},
    selectHoldTime = 0.0,
    l2HoldTime = 0.0,
    recLatched = false,
    lastStartTapTime = -10.0,
    startTapWasPlaying = true,  -- the clock before the last single START tap
    startHoldTime = 0.0,
    -- A modifier used in a combo or page this press: its release is not a tap.
    -- Cleared when the modifier is pressed again and at the end of its release frame.
    comboUsed = { L2 = false, R2 = false, SELECT = false, START = false },
    repeated = {},            -- pressed, then auto-repeats while held (see REPEAT_*)
    repeatTimer = {},
    -- Presses and releases since the last update, from LÖVE's events: a tap
    -- that starts and ends inside one long frame is never seen by polling
    tapDown = {},
    tapUp = {},
    axisHigh = {},            -- trigger axis -> past the threshold
}

-- The right thumb's fingering (lab/README.md): which face buttons are down
-- together. Two buttons pressed together arrive a frame apart, so a
-- fingering counts once it has stood still for FINGER_SETTLE seconds.
Input.FINGER_SETTLE = 0.035
Input.fingering = { id = "NONE", prev = "NONE", settled = true, changed = false, time = 0.0 }

-- Bit per button, going round the diamond: B (bottom), A (right), X (top), Y (left)
local FINGER_BITS = { B = 1, A = 2, X = 4, Y = 8 }
local FINGER_IDS = {
    [0] = "NONE",
    [1] = "B", [2] = "A", [4] = "X", [8] = "Y",
    [3] = "BA", [6] = "AX", [12] = "XY", [9] = "YB",       -- neighbouring pairs
    [15] = "ALL",
}                                                          -- anything else: "OTHER"

Input.REPEAT_DELAY = 0.35     -- seconds held before auto-repeat starts
Input.REPEAT_RATE  = 0.08     -- seconds between auto-repeats

for _, btn in ipairs(Input.BUTTON_LIST) do
    Input.down[btn] = false
    Input.pressed[btn] = false
    Input.released[btn] = false
    Input.repeated[btn] = false
    Input.repeatTimer[btn] = 0.0
end

Input.KEY_MAP = {
    UP     = { "w" },
    DOWN   = { "s" },
    LEFT   = { "a" },
    RIGHT  = { "d" },
    B      = { "j", "down" },
    A      = { "k", "right" },
    Y      = { "u", "left" },
    X      = { "i", "up" },
    L1     = { "q" },
    R1     = { "e" },
    L2     = { "lshift", "rshift" },
    R2     = { "space" },
    SELECT = { "tab" },
    START  = { "return", "kpenter" },
}

Input.GAMEPAD_MAP = {
    UP     = { "dpup" },
    DOWN   = { "dpdown" },
    LEFT   = { "dpleft" },
    RIGHT  = { "dpright" },
    B      = { "a" },
    A      = { "b" },
    Y      = { "x" },
    X      = { "y" },
    L1     = { "leftshoulder" },
    R1     = { "rightshoulder" },
    L2     = { "leftstick" },
    R2     = { "rightstick" },
    SELECT = { "back" },
    START  = { "start" },
}

-- KEY_MAP / GAMEPAD_MAP the other way round: key or pad button -> our button
local KEY_BTN, PAD_BTN = {}, {}
for btn, keys in pairs(Input.KEY_MAP) do for _, k in ipairs(keys) do KEY_BTN[k] = btn end end
for btn, names in pairs(Input.GAMEPAD_MAP) do for _, n in ipairs(names) do PAD_BTN[n] = btn end end
local AXIS_BTN = { triggerleft = "L2", triggerright = "R2" }

function Input:noteEvent(btn, isDown)
    if not btn then return end
    if isDown then
        self.tapDown[btn] = true
    elseif not self.tapDown[btn] then
        self.tapUp[btn] = true      -- let go first: with a press after it, a new tap
    end
end

function Input:keyEvent(key, isDown) self:noteEvent(KEY_BTN[key], isDown) end
function Input:padEvent(button, isDown) self:noteEvent(PAD_BTN[button], isDown) end

-- The handheld's L2 / R2 arrive as trigger axes
function Input:axisEvent(axis, value)
    local btn = AXIS_BTN[axis]
    if not btn then return end
    local high = value > 0.45
    if high ~= (self.axisHigh[axis] or false) then
        self.axisHigh[axis] = high
        self:noteEvent(btn, high)
    end
end

function Input:pollRawButton(btn, joysticks)
    local keys = self.KEY_MAP[btn]
    if keys then
        for i = 1, #keys do
            if love.keyboard.isDown(keys[i]) then
                return true
            end
        end
    end

    if joysticks then
        for _, js in ipairs(joysticks) do
            if js:isGamepad() then
                local gpButtons = self.GAMEPAD_MAP[btn]
                if gpButtons then
                    for i = 1, #gpButtons do
                        if js:isGamepadDown(gpButtons[i]) then
                            return true
                        end
                    end
                end
                if btn == "LEFT" and js:getGamepadAxis("leftx") < -0.45 then return true end
                if btn == "RIGHT" and js:getGamepadAxis("leftx") > 0.45 then return true end
                if btn == "UP" and js:getGamepadAxis("lefty") < -0.45 then return true end
                if btn == "DOWN" and js:getGamepadAxis("lefty") > 0.45 then return true end
                if btn == "L2" and js:getGamepadAxis("triggerleft") > 0.45 then return true end
                if btn == "R2" and js:getGamepadAxis("triggerright") > 0.45 then return true end
            end
        end
    end

    return false
end

local COMBO_MODS = { "L2", "R2", "SELECT", "START" }

function Input:refreshJoysticks()
    local all = love.joystick and love.joystick.getJoysticks and love.joystick.getJoysticks() or nil
    self._joysticks = all
    local pads = nil
    if all and #all > 0 then
        for i = 1, #all do
            local js = all[i]
            if js and js.isGamepad and js:isGamepad() then
                if not pads then pads = {} end
                local hasAxes = (not js.getAxisCount) or (js:getAxisCount() > 0)
                pads[#pads + 1] = { js = js, hasAxes = hasAxes }
            end
        end
    end
    self._gamepads = pads
end

function Input:update(dt)
    if self._joysticks == nil and love.joystick and love.joystick.getJoysticks then
        self:refreshJoysticks()
    end
    local pads = self._gamepads
    local kbIsDown = love.keyboard and love.keyboard.isDown
    local keyMap = self.KEY_MAP
    local gpMap = self.GAMEPAD_MAP
    local list = self.BUTTON_LIST
    local dtEff = dt or 0.016

    -- Sample analog sticks only on gamepads with axes, but always poll triggers:
    -- digital-only handhelds (like RG35XX Plus, axisCount == 0) map L2/R2 to
    -- SDL GameController lefttrigger/righttrigger buttons read via getGamepadAxis.
    local axLeft, axRight, axUp, axDown, axL2, axR2 = false, false, false, false, false, false
    if pads then
        for p = 1, #pads do
            local entry = pads[p]
            local js = entry.js
            if entry.hasAxes then
                local lx = js:getGamepadAxis("leftx")
                if lx < -0.45 then axLeft = true elseif lx > 0.45 then axRight = true end
                local ly = js:getGamepadAxis("lefty")
                if ly < -0.45 then axUp = true elseif ly > 0.45 then axDown = true end
            end
            if js:getGamepadAxis("triggerleft") > 0.45 then axL2 = true end
            if js:getGamepadAxis("triggerright") > 0.45 then axR2 = true end
        end
    end

    for i = 1, #list do
        local btn = list[i]
        local isNowDown = false
        if kbIsDown then
            local keys = keyMap[btn]
            if keys then
                for k = 1, #keys do
                    if kbIsDown(keys[k]) then isNowDown = true; break end
                end
            end
        end
        if not isNowDown and pads then
            if (btn == "LEFT" and axLeft) or (btn == "RIGHT" and axRight)
                or (btn == "UP" and axUp) or (btn == "DOWN" and axDown)
                or (btn == "L2" and axL2) or (btn == "R2" and axR2) then
                isNowDown = true
            else
                local gpButtons = gpMap[btn]
                if gpButtons then
                    for p = 1, #pads do
                        local js = pads[p].js
                        for k = 1, #gpButtons do
                            if js:isGamepadDown(gpButtons[k]) then isNowDown = true; break end
                        end
                        if isNowDown then break end
                    end
                end
            end
        end
        local wasDown = self.down[btn]
        local tapDown, tapUp = self.tapDown[btn], self.tapUp[btn]
        self.tapDown[btn], self.tapUp[btn] = nil, nil
        if tapDown and not wasDown then
            isNowDown = true                -- down now, or tapped since the last frame
        elseif tapDown and tapUp then
            isNowDown = false               -- let go and pressed again: released this
            self.tapDown[btn] = true        -- frame, pressed on the next
        end
        self.pressed[btn]  = (isNowDown and not wasDown)
        self.released[btn] = (not isNowDown and wasDown)
        self.down[btn]     = isNowDown

        -- Key repeat: fire on press, then every REPEAT_RATE after REPEAT_DELAY
        if self.pressed[btn] then
            self.repeated[btn] = true
            self.repeatTimer[btn] = self.REPEAT_DELAY
        elseif isNowDown then
            self.repeatTimer[btn] = self.repeatTimer[btn] - dtEff
            self.repeated[btn] = self.repeatTimer[btn] <= 0.0
            if self.repeated[btn] then
                self.repeatTimer[btn] = self.repeatTimer[btn] + self.REPEAT_RATE
            end
        else
            self.repeated[btn] = false
        end
    end

    self:updateFingering(dtEff)

    if self.pressed.SELECT then
        self.selectHoldTime = 0.0
    elseif self.down.SELECT then
        self.selectHoldTime = self.selectHoldTime + dtEff
    end

    if self.pressed.L2 then
        self.l2HoldTime = 0.0
    elseif self.down.L2 then
        self.l2HoldTime = self.l2HoldTime + dtEff
    end

    for i = 1, 4 do
        local mod = COMBO_MODS[i]
        if self.pressed[mod] then self.comboUsed[mod] = false end
    end

    if self.pressed.START then
        self.startHoldTime = 0.0
    elseif self.down.START then
        self.startHoldTime = self.startHoldTime + dtEff
    end
end

-- Call once per frame after all combo handling has read the flags
function Input:clearReleasedCombos()
    for i = 1, 4 do
        local mod = COMBO_MODS[i]
        if self.released[mod] then self.comboUsed[mod] = false end
    end
end

function Input:updateFingering(dt)
    local d = self.down
    local bits = (d.B and 1 or 0) + (d.A and 2 or 0) + (d.X and 4 or 0) + (d.Y and 8 or 0)
    local id = FINGER_IDS[bits] or "OTHER"
    local f = self.fingering
    if id ~= f.id then
        f.prev, f.id = f.id, id
        f.changed, f.time = true, 0.0
    else
        f.changed = false
        f.time = f.time + dt
    end
    -- a hair of slack, so a window that is a whole number of frames isn't
    -- missed by rounding
    f.settled = f.time >= self.FINGER_SETTLE - 1e-6
end

-- The right thumb's fingering this frame:
--   id       "NONE", one button "B" "A" "X" "Y", a neighbouring pair "BA" "AX"
--            "XY" "YB", "ALL", or "OTHER" (three buttons, or an opposite pair)
--   settled  it has been the same for FINGER_SETTLE seconds
--   changed  it changed this frame
--   prev     the fingering before this one
-- (The same table every frame: read it, don't keep it.)
function Input:getFingering()
    return self.fingering
end

function Input:isRecording()
    if self.recLatched or self.songRolling then return true end
    if self.down.L2 and not self.down.R2 and not self.comboUsed.L2 then return true end
    return false
end

function Input:get8WayDirection()
    local u = self.down.UP
    local d = self.down.DOWN
    local l = self.down.LEFT
    local r = self.down.RIGHT

    if u and l then return "UP_LEFT" end
    if u and r then return "UP_RIGHT" end
    if d and l then return "DOWN_LEFT" end
    if d and r then return "DOWN_RIGHT" end
    if u then return "UP" end
    if d then return "DOWN" end
    if l then return "LEFT" end
    if r then return "RIGHT" end
    return "NEUTRAL"
end

return Input
