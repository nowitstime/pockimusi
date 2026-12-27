-- ============================================================================
-- src/ui/chrome/drums.lua — Drum lanes (the Drums stage view)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Input       = require("src.input")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Harmony     = require("src.harmony")
local Display     = require("src.ui.display")

local clamp      = Config.clamp
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin
local math_cos   = math.cos
local math_abs   = math.abs
local math_pi    = math.pi

return function(Chrome)

-- ============================================================================
-- DRUM LANES: one lane per pad, ordered like the button diamond (X, Y, A, B)
-- ============================================================================
local MINI_DIAMOND_POS = {
    { "X", 0, -4 },
    { "Y", -4, 0 },
    { "A", 4, 0 },
    { "B", 0, 4 },
}
local drumLaneLit   = {}
local drumLaneShort = {}
local drumLaneExtra = {}
local drumLaneInfo  = {}
local drumCapItems  = {}

function Chrome:drawMiniDiamond(x, y, pad, col)
    local C = Config.COLORS
    for i = 1, 4 do
        local p = MINI_DIAMOND_POS[i]
        local match = (p[1] == pad)
        self:setColor(match and col or C.DIM)
        love.graphics.circle("fill", x + p[2], y + p[3], match and 1.9 or 1.4)
    end
end

function Chrome:drawDrumLanes(def, state, track, col)
    local C = Config.COLORS
    local lx, lw = 205, 230
    local totalSteps = Looper:getTotalSixteenths()
    local isRec = Input:isRecording()
    local pads = def.PADS
    local nPads = #pads
    local bw = (totalSteps > 32) and 2.5 or 4

    -- Pass 1: all shapes (highlights, mini diamonds, step strips, grid lines, hits, playhead)
    for i = 1, nPads do
        local pad = pads[i]
        local top = 88 + (i - 1) * 44
        local flash = state.padFlash[pad] or 0.0
        local down = Input.down[pad]
        if def.padDown then down = def:padDown(pad) end
        local lit = flash > 0.05 or (down and Modes.current ~= "FX")
        drumLaneLit[i] = lit

        if lit then
            -- the last of a flash fades out rather than cutting off
            local k = (down or not self:motionOn()) and 1 or math.min(1, (flash - 0.05) / 0.2)
            self:setColor(col, (0.16 + flash * 0.12) * k)
            love.graphics.rectangle("fill", 204, top, 232, 40, 4, 4)
            self:setColor(col, k)
            love.graphics.rectangle("line", 204, top, 232, 40, 4, 4)
        end

        self:drawMiniDiamond(212, top + 8, pad, col)

        -- Step strip
        local sy = top + 16
        self:setColor(C.PANEL_HI)
        love.graphics.rectangle("fill", 204, sy, 232, 22, 2, 2)
        self:setColor(C.GRID)
        love.graphics.rectangle("line", 204, sy, 232, 22, 2, 2)
        for st = 4, totalSteps - 1, 4 do
            local gx = math_floor(lx + (st / totalSteps) * lw) + 0.5
            self:setColor((st % 16 == 0) and C.DIM or C.GRID)
            love.graphics.line(gx, sy + 1, gx, sy + 21)
        end

        -- Hits: height = dynamics, tick before = flam, slivers = ratchet
        local base = sy + 20
        for _, ev in ipairs(track.events) do
            if ev.action == pad then
                local x = lx + Looper:evPhase(ev) * lw + 0.5
                local vel = ev.vel or 0.85
                local h = (vel >= 0.95) and 17 or ((vel <= 0.5) and 6 or 11)
                local a = (vel <= 0.5) and 0.55 or 1.0
                local c = track.muted and C.DIM or col
                if ev.orn == "flam" then
                    self:setColor(c, 0.65)
                    love.graphics.rectangle("fill", x - 2.8, base - h * 0.5, 1.2, h * 0.5)
                end
                self:setColor(c, a)
                if ev.ratchet and ev.ratchet > 1 then
                    for k = 0, 2 do
                        local hh = h * (1.0 - k * 0.2)
                        love.graphics.rectangle("fill", x + k * (bw / 3 + 0.3), base - hh, 1.2, hh)
                    end
                elseif ev.chance and ev.chance < 1.0 then
                    -- a "maybe" hit: hollow
                    love.graphics.rectangle("line", x + 0.5, base - h + 0.5, bw, h - 1)
                else
                    love.graphics.rectangle("fill", x, base - h, bw, h)
                    if vel >= 0.95 then
                        self:setColor(C.TEXT, 0.8)
                        love.graphics.rectangle("fill", x, base - h, bw, 2)
                    end
                end
            end
        end
    end

    -- Shared playhead across the lanes
    local px = math_floor(lx + Looper.phase * lw) + 0.5
    local phCol = isRec and C.RED or C.TEXT
    self:setColor(phCol, 0.9)
    love.graphics.setLineWidth(1.5)
    love.graphics.line(px, 102, px, 266)
    love.graphics.setLineWidth(1)
    love.graphics.polygon("fill", px - 3.5, 97, px + 3.5, 97, px, 102)

    -- Pass 2A: fontSmall sound short names
    love.graphics.setFont(self.fontSmall)
    self:setColor(C.TEXT)
    for i = 1, nPads do
        local pad = pads[i]
        local top = 88 + (i - 1) * 44
        local short = def:getPadSound(state, pad).short
        drumLaneShort[i] = short
        love.graphics.print(short, 232, top)

        local tune, level = state.padTune[pad] or 0, state.padLevel[pad] or 1.0
        local hasTune = (tune ~= 0)
        local hasLvl = (math_abs(level - 1.0) > 0.001)
        if hasTune and hasLvl then
            drumLaneExtra[i] = string.format("%+d %d%%", tune, math_floor(level * 100 + 0.5))
        elseif hasTune then
            drumLaneExtra[i] = string.format("%+d", tune)
        elseif hasLvl then
            drumLaneExtra[i] = math_floor(level * 100 + 0.5) .. "%"
        else
            drumLaneExtra[i] = nil
        end

        local count = Looper:countTrackAction(track.slot, pad)
        local info = (count > 0) and (count .. (count == 1 and " HIT" or " HITS")) or nil
        if drumLaneLit[i] and state.expressionName ~= "NORMAL" then info = state.expressionName end
        drumLaneInfo[i] = info
    end

    -- Pass 2B: fontTiny pad letters, tune/level extras, and hit counts
    love.graphics.setFont(self.fontTiny)
    for i = 1, nPads do
        local pad = pads[i]
        local top = 88 + (i - 1) * 44
        self:setColor(col)
        love.graphics.print(pad, 221, top + 2)
        local extra = drumLaneExtra[i]
        if extra then
            self:setColor(C.MUTED)
            love.graphics.print(extra, 232 + self.fontSmall:getWidth(drumLaneShort[i]) + 6, top + 2)
        end
        local info = drumLaneInfo[i]
        if info then
            self:setColor(drumLaneLit[i] and col or C.MUTED)
            local iw = self.fontTiny:getWidth(info)
            love.graphics.print(info, math_floor(434 - iw), top + 2)
        end
    end

    -- Status capsules (only show active / non-default states)
    local nItems = 0
    if state.expressionName ~= "NORMAL" then
        nItems = nItems + 1
        local it = drumCapItems[nItems] or {}
        it[1], it[2], it[3], it[4] = state.expressionName, col, col, C.BG
        drumCapItems[nItems] = it
    end
    if state.repeatLabel ~= "OFF" then
        nItems = nItems + 1
        local it = drumCapItems[nItems] or {}
        it[1], it[2], it[3], it[4] = "REPEAT " .. state.repeatLabel, col, col, C.BG
        drumCapItems[nItems] = it
    end
    if state.variation ~= "OFF" then
        nItems = nItems + 1
        local it = drumCapItems[nItems] or {}
        it[1], it[2], it[3], it[4] = "VAR " .. state.variation, C.GRID, C.PANEL_HI, col
        drumCapItems[nItems] = it
    end
    if (track.swing or 0.5) > 0.5 then
        nItems = nItems + 1
        local it = drumCapItems[nItems] or {}
        it[1], it[2], it[3], it[4] = string.format("SWING %d%%", math_floor(track.swing * 100 + 0.5)), C.GRID, C.PANEL_HI, C.TEXT
        drumCapItems[nItems] = it
    end
    for i = #drumCapItems, nItems + 1, -1 do drumCapItems[i] = nil end
    if nItems > 0 then
        self:drawCapsuleRow(320, 274, 18, drumCapItems)
    end
end

end
