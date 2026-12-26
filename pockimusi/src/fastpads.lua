-- ============================================================================
-- src/fastpads.lua — Drum pads that sound without waiting for the next frame
--
-- The app looks at the buttons once per screen frame. On the handheld image
-- (POCKIDSP_FAST_KEYS names its built-in buttons) a thread in the native
-- library (native/src/fast_keys.c) reads them as they are pressed and starts
-- the drum hit itself. This module is Lua's side of it:
--   * each frame the instrument with the controls says what its pads play
--     (arm) for the buttons held right now; Instruments:update ends the frame
--     (commit), and a frame in which nobody armed leaves every press to Lua
--   * when Lua sees a press, take(pad) says whether the thread already
--     played it. The hit is still built, shown and recorded as always; only
--     its sound is skipped
-- Anywhere else nothing starts, and every call here does nothing.
-- ============================================================================

local Input   = require("src.input")
local Synth   = require("src.synth")
local Catalog = require("src.synth.catalog")

local FastPads = {
    PADS = { "B", "A", "Y", "X" },    -- the library's order (as in Input.BUTTON_LIST)
    lib = nil,                        -- the library while its thread runs
    _eng = nil,                       -- the engine it was started (or tried) for
    _armed = false,
    _polled = false,
}

local PAD_INDEX = {}
for i, pad in ipairs(FastPads.PADS) do PAD_INDEX[pad] = i - 1 end

-- Each button's number in SDL's joystick, from LÖVE's own mapping, so the
-- thread and the app always agree on which button is which. nil if one isn't
-- a plain button there.
local TRIGGERS = { L2 = "triggerleft", R2 = "triggerright" }
local function buttonIndexes(js)
    if not (js and js.getGamepadMapping) then return nil end
    local out = {}
    for i, btn in ipairs(Input.BUTTON_LIST) do
        local kind, n = js:getGamepadMapping(TRIGGERS[btn] or Input.GAMEPAD_MAP[btn][1])
        if kind ~= "button" or type(n) ~= "number" then return nil end
        out[i] = n - 1
    end
    return out
end

-- Start the thread once per engine, when its sound device is open and the
-- buttons are there
function FastPads:_start()
    local b = Synth.backend
    if not (b and b._eng and b._shimActive == "miniaudio" and not b._opening) then return end
    if self._eng == b._eng then return end
    local device = os and os.getenv and os.getenv("POCKIDSP_FAST_KEYS") or ""
    if device == "" then return end
    local pads = Input._gamepads
    if not pads then return end
    self._eng = b._eng
    local idx = #pads == 1 and buttonIndexes(pads[1].js)
    local ok, res = pcall(function()      -- an older library has no such thread
        local ffi = require("src.synth.native_loader").ffi
        return idx and b._lib.pocki_keys_start(b._eng, device, ffi.new("int16_t[14]", idx))
    end)
    if ok and res == 1 then self:attach(b._lib) end
    if print then print("[Pockimusi] fast pads: " .. (self.lib and "on" or "off (buttons not found)")) end
end

function FastPads:attach(lib)
    local ffi = require("src.synth.native_loader").ffi
    self.lib = lib
    self._hits = ffi.new("PockiPadHit[4]")
    self._armed, self._polled = false, false
end

-- The buttons held now, as the thread counts them
local function heldMask()
    local mask, bit = 0, 1
    for _, btn in ipairs(Input.BUTTON_LIST) do
        if Input.down[btn] then mask = mask + bit end
        bit = bit * 2
    end
    return mask
end

-- This frame's pads: hitOf(pad) returns drum id, semis, vel, decay, tone
function FastPads:arm(track, hitOf)
    if not self.lib then return end
    for i, pad in ipairs(self.PADS) do
        local id, semis, vel, decay, tone = hitOf(pad)
        local drum = Catalog.DRUM_BY_ID[id]
        if not drum then return end
        local h = self._hits[i - 1]
        h.track, h.drum = track.slot, drum.index
        h.semis, h.vel, h.decay, h.tone = semis, vel, decay, tone
    end
    self.lib.pocki_keys_arm(heldMask(), self._hits)
    self._armed = true
end

-- Lua saw this pad go down: has it already sounded?
function FastPads:take(pad)
    return self.lib ~= nil and self.lib.pocki_keys_take(PAD_INDEX[pad]) == 1
end

-- The thread played a tap so short that no frame saw the button down
function FastPads:takeTap(pad)
    self._polled = true
    return self.lib ~= nil and self.lib.pocki_keys_take_tap(PAD_INDEX[pad]) == 1
end

-- The end of the frame's input
function FastPads:commit()
    if self.lib and (Synth.backend._eng ~= self._eng or self.lib.pocki_keys_running() == 0) then
        self.lib = nil                    -- the engine was restarted, or the buttons went away
    end
    if not self.lib then self:_start() end
    if self.lib then
        if not self._armed then self.lib.pocki_keys_arm(0, nil) end
        if not self._polled then self.lib.pocki_keys_forget() end
    end
    self._armed, self._polled = false, false
end

return FastPads
