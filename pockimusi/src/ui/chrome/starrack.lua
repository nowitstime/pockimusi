-- ============================================================================
-- src/ui/chrome/starrack.lua — Planetarium Studio 1U Star-Rack (Moon-Phase Dials)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- Renders in the exact 624x112 bottom shelf (X=8, Y=362) while tuning per-track
-- FX or CUSTOM synth parameters on the Track page. Yields cleanly to picker.lua
-- whenever the List Picker is actively open.
--
-- Layout (Planetarium Studio):
--   • Chamfered octagonal silver chassis with top graduated tick ruler & cartouche
--   • Centered wide live OLED scope (168x76) flanked by Twin Stereo VU bars
--   • Symmetrical Moon-Phase Dials (left & right wings) with 4-point star &
--     diamond constellation pips around the circle, glowing 270° value arc,
--     bright pointer needle + tip beacon, and recessed LCD readout boxes
-- ============================================================================

local Config      = require("src.config")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Song        = require("src.song")

local clamp      = Config.clamp
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin
local math_cos   = math.cos
local math_abs   = math.abs
local math_pi    = math.pi
local math_exp   = math.exp

local SILVER      = { 0.86, 0.89, 0.96, 1.0 }
local SILVER_GLOW = { 0.86, 0.92, 1.00, 1.0 }
local CHASSIS_BG  = { 0.047, 0.051, 0.075, 1.0 }
local DIAL_BG     = { 0.051, 0.055, 0.078, 1.0 }
local LCD_BG      = { 0.027, 0.031, 0.051, 1.0 }
local SCOPE_BG    = { 0.018, 0.022, 0.038, 1.0 }

-- Mirror of GATE_MASKS in native/src/fx_track.c (bit 0 = step 0)
local GATE_MASKS = { 0x5555, 0xAAAA, 0xDB6D, 0x95D5, 0xEEEB }

return function(Chrome)

local function chamferPts(x, y, w, h, c)
    return {
        x + c, y,
        x + w - c, y,
        x + w, y + c,
        x + w, y + h - c,
        x + w - c, y + h,
        x + c, y + h,
        x, y + h - c,
        x, y + c,
    }
end

local function drawDiamondPip(self, cx, cy, r, col, alpha)
    self:setColor(col, alpha)
    love.graphics.polygon("fill",
        cx, cy - r,
        cx + r, cy,
        cx, cy + r,
        cx - r, cy
    )
end

local function drawArcPolyline(self, cx, cy, r, a0, a1, segs, col, alpha, width)
    if a1 <= a0 + 0.001 then return end
    local pts = {}
    for i = 0, segs do
        local a = a0 + (i / segs) * (a1 - a0)
        pts[#pts + 1] = cx + math_cos(a) * r
        pts[#pts + 1] = cy + math_sin(a) * r
    end
    self:setColor(col, alpha)
    love.graphics.setLineWidth(width)
    love.graphics.line(pts)
    love.graphics.setLineWidth(1)
end

-- Moon-Phase Dial with constellation stars around the circle, glowing 270°
-- value arc, unmistakable bright pointer needle + arc beacon, and LCD readout.
local function drawMoonPhaseDial(self, cx, cy, r, norm, label, readout, col, isSel, isOn)
    local C = Config.COLORS
    norm = clamp(norm or 0, 0, 1)
    local startA = math_pi * 0.75         -- 135 deg (7:30 o'clock)
    local sweepA = math_pi * 1.50         -- 270 deg clockwise to 4:30 o'clock
    local curA   = startA + norm * sweepA
    local arcCol = isOn and (isSel and col or SILVER) or C.DIM

    -- Soft selection aura behind active dial
    if isSel and isOn then
        self:setColor(col, 0.13)
        love.graphics.circle("fill", cx, cy, r + 9)
    end

    -- 1. Constellation stars & diamonds around the 270-degree circle
    for i = 0, 8 do
        local frac = i / 8
        local a = startA + frac * sweepA
        local px = cx + math_cos(a) * (r + 6.5)
        local py = cy + math_sin(a) * (r + 6.5)
        local lit = isOn and (frac <= norm + 0.01)
        local pipCol = lit and (isSel and col or SILVER) or C.DIM
        local pipAlpha = lit and (isSel and 0.98 or 0.80) or 0.36
        if i % 2 == 0 then
            -- Cardinal positions: crisp 4-point star glints around the circle
            self:drawStarGlint(px, py, lit and (isSel and 4.2 or 3.4) or 2.6, pipCol, pipAlpha)
        else
            -- Intermediate positions: crisp celestial diamonds
            drawDiamondPip(self, px, py, lit and 1.7 or 1.2, pipCol, pipAlpha)
        end
    end

    -- 2. Full 270-degree background arc track + bright glowing value arc
    drawArcPolyline(self, cx, cy, r + 0.8, startA, startA + sweepA, 28, C.GRID, 0.85, 2.2)
    if norm > 0.005 then
        local segs = math_max(6, math_floor(norm * 28 + 0.5))
        if isSel and isOn then
            drawArcPolyline(self, cx, cy, r + 0.8, startA, curA, segs, col, 0.30, 5.2)
        end
        drawArcPolyline(self, cx, cy, r + 0.8, startA, curA, segs, arcCol, isOn and 1.0 or 0.45, isSel and 2.6 or 2.0)
    end

    -- 3. Moon-Phase lunar dial face
    local faceR = r - 2.8
    self:setColor(DIAL_BG, 1.0)
    love.graphics.circle("fill", cx, cy, faceR)

    -- Waxing / waning moon-phase lens rendered with convex horizontal quad strips
    if isOn and norm > 0.01 then
        local mr = faceR - 0.8
        self:setColor(isSel and col or SILVER, isSel and 0.44 or 0.24)
        if norm >= 0.99 then
            love.graphics.circle("fill", cx, cy, mr)
        else
            local rx, strips = (norm * 2.0 - 1.0) * mr, 12
            for i = 0, strips - 1 do
                local a0 = -math_pi * 0.5 - (i / strips) * math_pi
                local a1 = -math_pi * 0.5 - ((i + 1) / strips) * math_pi
                local c0, s0 = math_cos(a0), math_sin(a0)
                local c1, s1 = math_cos(a1), math_sin(a1)
                local xl0, xl1 = cx + c0 * mr, cx + c1 * mr
                local xr0, xr1 = cx - c0 * rx, cx - c1 * rx
                love.graphics.polygon("fill",
                    xl0, cy + s0 * mr, xl1, cy + s1 * mr,
                    xr1, cy + s1 * mr, xr0, cy + s0 * mr)
            end
        end
    end

    -- Lunar bezel ring
    self:setColor(isSel and SILVER_GLOW or (isOn and SILVER or C.DIM), isSel and 0.95 or (isOn and 0.55 or 0.35))
    love.graphics.setLineWidth(isSel and 1.5 or 1.0)
    love.graphics.circle("line", cx, cy, faceR)
    love.graphics.setLineWidth(1)

    -- 4. Center star + unmistakable bright pointer needle + outer arc beacon
    local nx0 = cx + math_cos(curA) * 3.2
    local ny0 = cy + math_sin(curA) * 3.2
    local nx1 = cx + math_cos(curA) * (faceR - 0.8)
    local ny1 = cy + math_sin(curA) * (faceR - 0.8)

    -- Dark contrast shadow under needle so it reads over bright moon fills
    self:setColor(C.BG, 0.85)
    love.graphics.setLineWidth(3.6)
    love.graphics.line(nx0, ny0, nx1, ny1)
    -- Crisp bright pointer needle
    self:setColor(isOn and C.TEXT or C.MUTED, isSel and 1.0 or (isOn and 0.90 or 0.45))
    love.graphics.setLineWidth(isSel and 2.1 or 1.7)
    love.graphics.line(nx0, ny0, nx1, ny1)
    love.graphics.setLineWidth(1)

    -- Bright tip beacon on the outer value arc (instantly marks exact setting)
    local bx = cx + math_cos(curA) * (r + 0.8)
    local by = cy + math_sin(curA) * (r + 0.8)
    if isSel and isOn then
        self:setColor(col, 0.45)
        love.graphics.circle("fill", bx, by, 4.4)
    end
    self:setColor(isOn and C.TEXT or C.MUTED, isOn and 1.0 or 0.55)
    love.graphics.circle("fill", bx, by, isSel and 2.5 or 1.9)

    -- Center hub star glint
    self:drawStarGlint(cx, cy, isSel and 4.0 or 3.0, isOn and (isSel and col or SILVER) or C.DIM, isSel and 0.98 or 0.65)

    -- 5. Parameter label + recessed LCD readout box directly underneath
    love.graphics.setFont(self.fontTiny)
    self:setColor(isSel and SILVER_GLOW or C.MUTED, isSel and 1.0 or (isOn and 0.85 or 0.50))
    love.graphics.print(label, math_floor(cx - self.fontTiny:getWidth(label) * 0.5), cy + r + 5)

    local lw, lh = 74, 15
    local lx, ly = math_floor(cx - lw * 0.5), math_floor(cy + r + 16)
    self:setColor(LCD_BG, 1.0)
    love.graphics.rectangle("fill", lx, ly, lw, lh, 3, 3)
    self:setColor((isSel and isOn) and col or C.GRID, (isSel and isOn) and 0.88 or 0.70)
    love.graphics.setLineWidth(isSel and 1.2 or 0.9)
    love.graphics.rectangle("line", lx, ly, lw, lh, 3, 3)
    love.graphics.setLineWidth(1)

    local rw = self.fontTiny:getWidth(readout)
    self:setColor(isOn and (isSel and C.TEXT or SILVER) or C.DIM, isSel and 1.0 or (isOn and 0.90 or 0.55))
    love.graphics.print(readout, math_floor(cx - rw * 0.5), ly + 3)
end

-- Twin Stereo LED VU meter column hugging the centered OLED scope
local function drawStereoVU(self, x, y, h, lvlA, lvlB, col, isOn)
    local C = Config.COLORS
    local segs = 10
    local gap = 2
    local sh = (h - (segs - 1) * gap) / segs
    local bw = 6
    local levels = { clamp(lvlA or 0, 0, 1), clamp(lvlB or 0, 0, 1) }
    for ch = 1, 2 do
        local bx = x + (ch - 1) * (bw + 3)
        local lv = isOn and levels[ch] or 0
        for s = 0, segs - 1 do
            local frac = (s + 0.5) / segs
            local sy = y + h - (s + 1) * sh - s * gap
            local lit = lv >= frac * 0.92 and lv > 0.01
            local sc = (s >= segs - 2) and C.RED or ((s >= segs - 4) and (C.AMBER or col) or col)
            if lit then
                self:setColor(sc, 0.92)
            else
                self:setColor(C.GRID, 0.42)
            end
            love.graphics.rectangle("fill", bx, sy, bw, sh, 1, 1)
        end
    end
end

local function drawScopeCurve(self, pts, col, isOn)
    if #pts < 4 then return end
    if isOn then
        self:setColor(col, 0.22)
        love.graphics.setLineWidth(4.5)
        love.graphics.line(pts)
    end
    self:setColor(isOn and col or Config.COLORS.MUTED, isOn and 0.96 or 0.42)
    love.graphics.setLineWidth(isOn and 1.8 or 1.1)
    love.graphics.line(pts)
    love.graphics.setLineWidth(1)
end

local function drawScope(self, sx, sy, sw, sh, mode, id, p0, p1, p2, customC, customParamId, scopeTag, col, isOn, t)
    local C = Config.COLORS
    -- Recessed OLED screen + celestial reticle
    self:setColor(SCOPE_BG, 1.0)
    love.graphics.rectangle("fill", sx, sy, sw, sh, 5, 5)
    self:setColor(isOn and SILVER or C.GRID, isOn and 0.34 or 0.35)
    love.graphics.rectangle("line", sx, sy, sw, sh, 5, 5)

    local midY = sy + sh * 0.54
    self:setColor(SILVER, 0.08)
    love.graphics.line(sx + 6, midY, sx + sw - 6, midY)
    for g = 1, 3 do
        local gx = sx + sw * (g / 4)
        love.graphics.line(gx, sy + 14, gx, sy + sh - 5)
    end

    local padX, padTop, padBot = 8, 16, 7
    local x0, w = sx + padX, sw - padX * 2
    local yTop, yBot = sy + padTop, sy + sh - padBot
    local h = yBot - yTop
    local pts = {}
    local tag = scopeTag or "SCOPE"

    if mode == "custom" then
        local c = customC or {}
        if id == "TONE" then
            tag = "WAVEFORM"
            local wi = math_floor((c[0] or 0) + 0.5)
            local sub = c[1] or 0
            local det = c[2] or 0
            local N = 48
            for i = 0, N do
                local u = i / N
                local ph = (u * 2.0 + t * 0.55) % 1.0
                local s = 0
                if wi == 0 then s = 2 * ph - 1
                elseif wi == 1 then s = (ph < 0.5) and 0.85 or -0.85
                elseif wi == 2 then s = 1 - 4 * math_abs(ph - 0.5)
                elseif wi == 3 then s = math_sin(ph * math_pi * 2)
                elseif wi == 4 then
                    local ph2 = (u * 2.04 + t * 0.72) % 1.0
                    s = ((2 * ph - 1) + (2 * ph2 - 1) * (0.4 + det * 0.6)) * 0.6
                else s = (ph < 0.24) and 0.88 or -0.88 end
                if sub > 0.05 then
                    s = s * (1 - sub * 0.35) + math_sin((u + t * 0.275) * math_pi * 2) * sub * 0.55
                end
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = midY - clamp(s, -1.1, 1.1) * (h * 0.40)
            end
            drawScopeCurve(self, pts, col, true)
        elseif id == "FILTER" then
            tag = "FILTER"
            local cut = c[3] or 0.65
            local res = c[4] or 0.25
            local N = 46
            for i = 0, N do
                local u = i / N
                local d = u - cut
                local lp = 1.0 / (1.0 + math_exp(d * 14.0))
                local peak = math_exp(-(d * d) / 0.008) * res * 0.72
                local y = clamp(lp * 0.72 + peak, 0.04, 1.0)
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = yBot - y * h
            end
            drawScopeCurve(self, pts, col, true)
        elseif customParamId == "motion" then
            tag = "LFO MOTION"
            local rate = 1.0 + (c[10] or 0.35) * 5.0
            local dep = c[11] or 0
            local drv = c[12] or 0.15
            local N = 46
            for i = 0, N do
                local u = i / N
                local s = math_sin((u * rate + t * (0.4 + rate * 0.18)) * math_pi * 2) * (0.18 + dep * 0.78)
                s = math_sin(clamp(s * (1.0 + drv * 1.4), -1.4, 1.4))
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = midY - s * (h * 0.42)
            end
            drawScopeCurve(self, pts, col, true)
        else
            tag = "ENVELOPE"
            local a = 0.06 + (c[6] or 0.05) * 0.28
            local d = 0.08 + (c[7] or 0.35) * 0.28
            local s = clamp(c[8] or 0.65, 0.05, 1.0)
            local r = 0.08 + (c[9] or 0.30) * 0.26
            local ax = x0 + a * w
            local dx = math_min(x0 + w * 0.70, ax + d * w)
            local rx = math_min(x0 + w - 4, dx + w * 0.16)
            local ex = math_min(x0 + w, rx + r * w)
            local sy_s = yBot - s * (h * 0.85)
            pts = { x0, yBot, ax, yTop + 3, dx, sy_s, rx, sy_s, ex, yBot }
            drawScopeCurve(self, pts, col, true)
            self:drawStarGlint(ax, yTop + 3, 3.5, SILVER_GLOW, 0.9)
            self:drawStarGlint(dx, sy_s, 3.0, col, 0.9)
        end
    else
        -- Per-track FX visualizations across all 16 pedals
        if id == "tone" or id == "hpf" or id == "radio" then
            local N = 46
            for i = 0, N do
                local u = i / N
                local y
                if id == "tone" then
                    local cut = 0.92 - p0 * 0.80
                    local d = u - cut
                    y = (1.0 / (1.0 + math_exp(d * 14.0))) * 0.68 + math_exp(-(d * d) / 0.008) * p1 * 0.65
                elseif id == "hpf" then
                    local cut = 0.08 + p0 * 0.78
                    local d = cut - u
                    y = (1.0 / (1.0 + math_exp(d * 14.0))) * 0.68 + math_exp(-(d * d) / 0.008) * p1 * 0.60
                else
                    local center = 0.22 + p0 * 0.56
                    local bw = 0.010 + p2 * 0.055
                    local d = u - center
                    y = 0.10 + math_exp(-(d * d) / bw) * (0.68 + p1 * 0.22)
                end
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = yBot - clamp(y, 0.04, 0.98) * h
            end
            drawScopeCurve(self, pts, col, isOn)
        elseif id == "drive" or id == "tape" then
            local gain = 1.2 + p0 * 4.5
            local flut = (id == "tape") and (p1 * 0.16) or 0
            local N = 44
            for i = 0, N do
                local u = i / N
                local x = math_sin((u * 2.0 + t * 0.45 + math_sin(t * 3.1 + u * 4) * flut) * math_pi * 2)
                local d = x * gain
                local y = d / (1.0 + math_abs(d) * 0.85)
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = midY - clamp(y, -1.0, 1.0) * (h * 0.42)
            end
            drawScopeCurve(self, pts, col, isOn)
        elseif id == "crush" then
            local steps = math_max(2, math_floor(16 - p0 * 13))
            local hold = math_max(1, math_floor(1 + p1 * 7))
            local N = 44
            local held = 0
            for i = 0, N do
                local u = i / N
                if i % hold == 0 then
                    local raw = math_sin((u * 2.0 + t * 0.4) * math_pi * 2)
                    held = math_floor(raw * steps + 0.5) / steps
                end
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = midY - held * (h * 0.42)
            end
            drawScopeCurve(self, pts, col, isOn)
        elseif id == "punch" then
            local thr = 0.72 - p0 * 0.48
            local slope = 1.0 / (2.5 + p0 * 5.5)
            local N = 32
            for i = 0, N do
                local u = i / N
                local y = (u <= thr) and u or (thr + (u - thr) * slope)
                y = clamp(y * (1.0 + p0 * 0.35), 0, 1)
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = yBot - y * h
            end
            drawScopeCurve(self, pts, col, isOn)
        elseif id == "gate" then
            local pi = clamp(math_floor(p1 * 4.99) + 1, 1, 5)
            local mask = GATE_MASKS[pi]
            local bw = (w - 15) / 16
            local curStep = ((Looper.currentStep or 1) - 1) % 16
            for s = 0, 15 do
                local open = (math_floor(mask / (2 ^ s)) % 2) == 1
                local bh = open and (h * 0.82) or (h * (1.0 - p0 * 0.85) * 0.82)
                local bx = x0 + s * (bw + 1)
                local isPlay = (s == curStep) and isOn
                self:setColor(isPlay and SILVER_GLOW or (isOn and col or C.MUTED),
                    isPlay and 0.95 or (open and (isOn and 0.75 or 0.28) or 0.22))
                love.graphics.rectangle("fill", bx, yBot - bh, math_max(2, bw), bh, 1, 1)
            end
        elseif id == "echo" or id == "space" or id == "shimmer" then
            local taps = (id == "echo") and 7 or 14
            local decay = (id == "echo") and (0.28 + p2 * 0.62) or (0.45 + p2 * 0.48)
            local bw = (w - (taps - 1) * 2) / taps
            for i = 0, taps - 1 do
                local frac = i / math_max(1, taps - 1)
                local env = (decay ^ (i * 0.65)) * (0.35 + p0 * 0.65)
                local shim = (id == "shimmer") and (0.12 * p1 * (0.5 + 0.5 * math_sin(t * 5.0 + i * 1.3))) or 0
                local bh = clamp(env + shim, 0.05, 0.96) * h
                local bx = x0 + i * (bw + 2)
                self:setColor(isOn and col or C.MUTED, isOn and (0.85 - frac * 0.45) or 0.28)
                love.graphics.rectangle("fill", bx, yBot - bh, math_max(2, bw), bh, 1, 1)
                if id == "shimmer" and isOn and i % 3 == 1 then
                    self:drawStarGlint(bx + bw * 0.5, yBot - bh - 4, 2.8, SILVER_GLOW, 0.8)
                end
            end
        else
            -- MOD pedals: chorus, flange, phaser, ring, trem
            local N = 46
            local freq = 1.5 + ((id == "phaser" or id == "ring") and p0 or p1) * 4.5
            local dep = (id == "phaser") and p1 or ((id == "ring") and p2 or p0)
            for i = 0, N do
                local u = i / N
                local s
                if id == "ring" then
                    s = math_sin(u * math_pi * 4) * math_sin((u * freq * 3.0 + t * 2.0) * math_pi * 2) * (0.3 + dep * 0.7)
                elseif id == "trem" then
                    local env = 1.0 - dep * (0.5 - 0.5 * math_sin((u * freq + t * 1.4) * math_pi * 2))
                    s = math_sin(u * math_pi * 12) * env
                else
                    local mod = math_sin((u * freq + t * 1.1) * math_pi * 2)
                    s = mod * (0.35 + dep * 0.58)
                end
                pts[#pts + 1] = x0 + u * w
                pts[#pts + 1] = midY - clamp(s, -1, 1) * (h * 0.42)
            end
            drawScopeCurve(self, pts, col, isOn)
        end
    end

    -- Top-left scope tag + top-right star glint
    love.graphics.setFont(self.fontTiny)
    self:setColor(isOn and col or C.MUTED, 0.85)
    love.graphics.print(tag, sx + 7, sy + 3)
    if isOn then
        self:drawStarGlint(sx + sw - 9, sy + 8, 3.0, col, 0.75)
    end
end

function Chrome:drawStarRackShelf()
    local mode = self:stageMode(Modes.current or "NORMAL")
    if mode ~= "TRACK" or Song.page or Modes:browsingInstruments() then return end
    -- Yield cleanly to the silver List Picker whenever a list item is actively cycling
    if Modes.trackPage.picker then return end

    local track = Looper.tracks[Looper.activeTrack]
    if not track or track.isLane then return end
    local def, state = Instruments:getTrackInstrument(Looper.activeTrack)
    local rows = Instruments:getSoundRows(def, state, track)
    local cur = rows[Modes.trackPage.row]
    if not cur then return end

    local isFxRow = (cur.kind == "fx" or cur.kind == "fx_type")
    local isCustomRow = (cur.kind == "custom_param" or cur.kind == "custom_base")
    if not isFxRow and not isCustomRow then return end

    local C = Config.COLORS
    local Catalog = Synth.Catalog
    local col = self:trackColor(track.slot) or Config.MODE_COLORS.TRACK
    local t = love.timer and love.timer.getTime and love.timer.getTime() or 0
    local X, Y, W, H = self:shelfBox()

    -- Clear tape deck & playhead star behind shelf
    self:setColor(C.BG, 1.0)
    self:coverDeck()

    -- Collect symmetrical 2-dial + plain-English header state
    local dials = {}
    local headerText, isOn
    local scopeMode, scopeId, sp0, sp1, sp2, customC, customParamId, scopeTag

    if isFxRow then
        local btn = cur.button or "X"
        local fxId = Looper:getTrackFxId(track.slot, btn)
        local fxDef = Synth.FX_BY_ID[fxId] or Synth.FX_CATALOG[1]
        isOn = (track.fx.on[fxId] == true)
        local p1 = Looper:getTrackFxParam(track.slot, fxId, 1)
        local p2 = Looper:getTrackFxParam(track.slot, fxId, 2)
        local c0, c1, c2 = Catalog.resolveFxCParams(fxId, p1, p2)
        local pSpecs = fxDef.params or {}
        local selIdx = (cur.kind == "fx") and (cur.paramIdx or 1) or 0

        headerText = string.format("%s - %s  ·  %s  ·  %s",
            btn, fxDef.label, fxDef.full or fxDef.label, isOn and "ON" or "OFF")
        scopeMode, scopeId, sp0, sp1, sp2, scopeTag = "fx", fxId, c0, c1, c2, fxDef.scope or fxDef.label

        local vals = { p1, p2 }
        for i = 1, 2 do
            local ps = pSpecs[i]
            dials[i] = {
                norm = vals[i],
                label = ps and ps.label or ("P" .. i),
                readout = Catalog.formatFxParam(fxId, i, vals[i]),
                sel = (selIdx == i),
            }
        end
    else
        local custom = Looper:ensureTrackCustom(track.slot)
        local secId = cur.customSec or "TONE"
        local secObj = Catalog.CUSTOM_SECTIONS[1]
        for _, s in ipairs(Catalog.CUSTOM_SECTIONS) do
            if s.id == secId then secObj = s; break end
        end
        local tpl = Catalog.CUSTOM_TEMPLATES[custom.template or 1] or Catalog.CUSTOM_TEMPLATES[1]

        isOn = true
        headerText = string.format("CUSTOM - %s  ·  %s  ·  %s", secObj.label, secObj.full, tpl.label)
        scopeMode, scopeId = "custom", secId
        customC = Catalog.resolveCustomCParams(custom)
        customParamId = cur.paramId

        for i, pid in ipairs(secObj.params) do
            local cp = Catalog.CUSTOM_PARAM_BY_ID[pid]
            local val = custom[pid]
            if val == nil then val = cp.default end
            local norm = cp.isWave and (val / (#Catalog.CUSTOM_WAVES - 1)) or val
            dials[i] = {
                norm = norm,
                label = cp.label,
                readout = Catalog.formatCustomParam(pid, val),
                sel = (cur.paramId == pid),
            }
        end
    end

    -- 1. Chamfered Octagonal Planetarium Studio Chassis
    local poly = chamferPts(X, Y, W, H, 10)
    self:setColor(CHASSIS_BG, 1.0)
    love.graphics.polygon("fill", poly)
    self:setColor(SILVER_GLOW, isOn and 0.16 or 0.08)
    love.graphics.setLineWidth(4.5)
    love.graphics.polygon("line", poly)
    self:setColor(SILVER, isOn and 0.86 or 0.45)
    love.graphics.setLineWidth(1.4)
    love.graphics.polygon("line", poly)
    love.graphics.setLineWidth(1)

    -- Centered engraved cartouche with flanking diamonds & dynamic planetarium tick ruler
    love.graphics.setFont(self.fontTiny)
    local tw = self.fontTiny:getWidth(headerText)
    local hcx = X + W * 0.5
    local dOff = tw * 0.5 + 11
    local tickClear = dOff + 10

    self:setColor(SILVER, 0.24)
    for tx = X + 20, X + W - 20, 12 do
        if tx <= hcx - tickClear or tx >= hcx + tickClear then
            local major = ((tx - X) % 24 == 0)
            love.graphics.line(tx, Y + 5, tx, Y + (major and 10.5 or 7.5))
        end
    end

    self:setColor(isOn and SILVER or C.MUTED, isOn and 0.95 or 0.65)
    love.graphics.print(headerText, math_floor(hcx - tw * 0.5), Y + 5)

    drawDiamondPip(self, hcx - dOff, Y + 10, 2.8, isOn and col or C.DIM, isOn and 0.95 or 0.55)
    drawDiamondPip(self, hcx + dOff, Y + 10, 2.8, isOn and col or C.DIM, isOn and 0.95 or 0.55)

    -- 2. Wide Centered Live OLED Scope hugged by Twin Stereo VU Meters
    -- When paused and silent, hold VU at 0 and freeze scope phase so idle
    -- frame throttling doesn't keep redrawing decorative fake meter motion.
    local mtr = Synth.meters and Synth.meters[track.slot]
    local liveLvl = mtr and clamp((mtr.level or 0) * 1.45, 0, 1) or 0
    local activeAudio = Looper.playing or liveLvl > 0.02
    local vuL = (liveLvl > 0.02) and liveLvl or ((isOn and Looper.playing) and (0.28 + 0.18 * (0.5 + 0.5 * math_sin(t * 3.1))) or 0)
    local vuR = (liveLvl > 0.02) and clamp(liveLvl * 0.94, 0, 1) or ((isOn and Looper.playing) and (0.24 + 0.18 * (0.5 + 0.5 * math_cos(t * 2.7))) or 0)
    local scopeT = activeAudio and t or 0

    drawStereoVU(self, X + 204, Y + 28, 66, vuL, vuR, col, isOn)
    drawScope(self, X + 228, Y + 24, 168, 76, scopeMode, scopeId, sp0, sp1, sp2, customC, customParamId, scopeTag, col, isOn, scopeT)
    drawStereoVU(self, X + 404, Y + 28, 66, vuR, vuL, col, isOn)

    -- 3. Symmetrical Left & Right Moon-Phase Dials (1 majestic dial per wing)
    local dialY = Y + 48
    local dialR = 20
    if dials[1] then
        drawMoonPhaseDial(self, X + 102, dialY, dialR, dials[1].norm, dials[1].label, dials[1].readout, col, dials[1].sel, isOn)
    end
    if dials[2] then
        drawMoonPhaseDial(self, X + W - 102, dialY, dialR, dials[2].norm, dials[2].label, dials[2].readout, col, dials[2].sel, isOn)
    end
end

end
