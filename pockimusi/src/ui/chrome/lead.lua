-- ============================================================================
-- src/ui/chrome/lead.lua — Lead stage view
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
-- LEAD VIEW: sounding note, the arp's ladder (one dot per step of a pass,
-- showing rests, accents, octave jumps, and slides), pitch trace of the last 1.2 s
-- ============================================================================
function Chrome:drawLeadView(def, state, track, col)
    local C = Config.COLORS
    local voice = def:getDisplayVoice(state)

    local semis = voice and math_floor(voice:getPitch() + 0.5) or Theory:getScaleDegreeSemis(state.activeDegree or 1)
    local noteName = Theory.NOTE_NAMES[(semis % 12) + 1]
    self:setColor(voice and C.TEXT or col)
    love.graphics.setFont(self.fontHuge)
    love.graphics.print(noteName, math_floor(320 - self.fontHuge:getWidth(noteName) * 0.5), 112)

    love.graphics.setFont(self.fontSmall)
    self:setColor(C.MUTED)
    local both = Input.down.L1 and Input.down.R1
    local oct = both and 0 or ((Input.down.L1 and -1 or 0) + (Input.down.R1 and 1 or 0))
    local sub = string.format("DEG %s  -  OCT %s%d  -  %s", def:degreeLabel(state.activeDegree or 1), (oct > 0 and "+" or ""), oct,
        (voice or state.arpBtn) and (state.lastArticulation or "NOTE") or "READY")
    love.graphics.print(sub, math_floor(320 - self.fontSmall:getWidth(sub) * 0.5), 148)

    local patch = def:getPatch(state)
    local rate = state.rate .. (state.arpDouble and " x2" or "")
    local caps = {
        { patch and patch.label or "?", C.GRID, C.PANEL_HI, col },
    }
    if state.register and state.register ~= "MID" then
        caps[#caps + 1] = { state.register, C.GRID, C.PANEL_HI, C.TEXT }
    end
    caps[#caps + 1] = { "ARP " .. rate, state.arpBtn and col or C.GRID, state.arpBtn and col or C.PANEL_HI, state.arpBtn and C.BG or C.MUTED }
    caps[#caps + 1] = { Harmony:followChip(state.follow), C.GRID, C.PANEL_HI, state.follow and C.MUTED or C.DIM }
    self:drawCapsuleRow(320, 166, 16, caps)

    -- Arp ladder: one pass of the sequence a press would play (or is playing)
    local ox, oy, ow, oh = 212, 188, 216, 50
    self:setColor(C.BG)
    love.graphics.rectangle("fill", ox, oy, ow, oh, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", ox, oy, ow, oh, 4, 4)

    local steps = def:arpPreviewSteps(state, state.arpBtn or "A", state.activeDegree or 1)
    local degCount = #(def:getPattern(state).degrees)
    local lo, hi
    local vals = {}
    for i, s in ipairs(steps) do
        if not s.rest then
            local v = s.rung + (s.oct or 0) * degCount
            vals[i] = v
            lo = lo and math_min(lo, v) or v
            hi = hi and math_max(hi, v) or v
        end
    end
    lo, hi = lo or 0, hi or 0

    local n = #steps
    local px, py = {}, {}
    local baseY = oy + oh - 9
    for i, s in ipairs(steps) do
        px[i] = ox + 12 + (i - 0.5) / n * (ow - 24)
        if s.rest then
            py[i] = baseY
        else
            local norm = (hi > lo) and ((vals[i] - lo) / (hi - lo)) or 0.5
            py[i] = baseY - norm * (oh - 20)
        end
    end

    -- Connecting lines between consecutive active steps (slide segments drawn bold)
    for i = 2, n do
        if not steps[i - 1].rest and not steps[i].rest then
            if steps[i - 1].slide then
                love.graphics.setLineWidth(2.0)
                self:setColor(col, state.arpBtn and 0.9 or 0.55)
            else
                love.graphics.setLineWidth(1.0)
                self:setColor(col, state.arpBtn and 0.45 or 0.22)
            end
            love.graphics.line(px[i - 1], py[i - 1], px[i], py[i])
        end
    end
    love.graphics.setLineWidth(1.0)

    -- Step markers: rests = faint hollow rings, accents = brighter/larger dots
    for i, s in ipairs(steps) do
        local lit = state.arpBtn and state.arpPos == i - 1
        if s.rest then
            self:setColor(col, lit and 0.55 or 0.22)
            love.graphics.circle("line", px[i], py[i], 1.8)
        elseif lit then
            self:drawStarGlint(px[i], py[i], s.accent and 7.5 or 6.5, C.TEXT, 1.0)
        elseif s.ghost then
            self:setColor(col, state.arpBtn and 0.5 or 0.25)
            love.graphics.circle("fill", px[i], py[i], 1.3)
        elseif s.accent then
            self:setColor(col, state.arpBtn and 1.0 or 0.65)
            love.graphics.circle("fill", px[i], py[i], 3.0)
        else
            self:setColor(col, state.arpBtn and 0.85 or 0.42)
            love.graphics.circle("fill", px[i], py[i], 2.1)
        end
    end

    love.graphics.setFont(self.fontTiny)
    self:setColor(C.DIM)
    local style = state.style or "CLASSIC"
    local header = style .. " - " .. state.pattern
    love.graphics.print(header, ox + 5, oy + 3)
    -- which button is being previewed (A until one is held)
    local bd = def:getButtonDef(state, state.arpBtn or "A")
    if bd then
        local tag = (state.arpBtn or "A") .. " " .. bd.face
        self:setColor(state.arpBtn and col or C.DIM)
        love.graphics.print(tag, math_floor(ox + ow - 5 - self.fontTiny:getWidth(tag)), oy + 3)
    end

    -- the lower box: the note sky (testing: LEAD: NOTE SKY) or the pitch trace
    if self:leadSkyLook() then
        self:drawLeadSky(def, state, track, col, 244)
    else
        self:drawPitchTrace(def, state, col, 244, 34)
    end
end

end
