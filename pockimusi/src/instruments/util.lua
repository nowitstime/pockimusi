-- ============================================================================
-- src/instruments/util.lua — Shared Instrument Helpers (Leaf Module)
--
-- Sits below src/instruments/init.lua so individual instruments can share
-- bend keyframe lookup, loop-safe elapsed-tick tracking, mono cut-and-stitch
-- length calculation, and Track-page list-row helpers without circular requires.
-- ============================================================================

local Input  = require("src.input")
local Looper = require("src.looper")

local Util = {}

Util.ON_OFF = { { label = "OFF" }, { label = "ON" } }

-- The bend keyframe in effect `elapsed` ticks after a note's start, or nil
function Util.bendAt(ev, elapsed)
    local bend = ev and ev.bend
    if not bend then return nil end
    local found
    for i = 1, #bend do
        if bend[i].dt <= elapsed then found = bend[i] else break end
    end
    return found
end

-- Advance loop-wrap-safe elapsed tick counter on `entry` (`{ elapsed, lastTick }`)
function Util.advanceElapsed(entry)
    local loop = Looper:getLoopTicks()
    local d = (Looper.tick - entry.lastTick) % loop
    if d < loop * 0.5 then entry.elapsed = entry.elapsed + d end
    entry.lastTick = Looper.tick
    return entry.elapsed
end

-- True while a live held-note handle's triggering button is still physically down
function Util.physicallyHeld(h)
    return h ~= nil and h:isHeld() and Input.down[h.ev.action] == true
end

-- When a new mono note cuts a previous recorded note, stitch prev's recorded length
function Util.stitchMonoCut(prev, nextHandle)
    if prev and prev.rec and nextHandle and nextHandle.rec then
        local len = (nextHandle.rec.tick - prev.rec.tick) % Looper:getLoopTicks()
        if len > 0 then prev.rec.len = len end
    end
end

-- Track-page list-row helpers
function Util.indexOf(list, value)
    for i, v in ipairs(list) do
        if v == value then return i end
    end
    return 1
end

function Util.itemsOf(list, fmt)
    local out = {}
    for i, v in ipairs(list) do
        out[i] = { label = fmt and fmt(v) or tostring(v) }
    end
    return out
end

function Util.stepIndex(list, cur, delta)
    local n = #list
    local i = Util.indexOf(list, cur)
    return list[((i - 1 + delta) % n) + 1]
end

return Util
