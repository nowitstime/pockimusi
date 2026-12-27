-- ============================================================================
-- src/ui/chrome/trackpage.lua — Track page: instrument tabs, swap card, rows and effects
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
-- TRACK PAGE: constellation of sound rows + moon-phase effect gauges
-- ============================================================================
Chrome.ROWS_SHOWN = 8

-- Catalogue position of the selected/previewed instrument
function Chrome:selectedTab(track)
    local id = Modes.trackPage.pending or track.instrumentId
    for i, inst in ipairs(Instruments.catalog) do
        if inst.id == id then return i end
    end
    return 1
end

function Chrome:drawInstrumentTabs(track, col)
    local C = Config.COLORS
    if track.isLane then
        love.graphics.setFont(self.fontMed)
        self:setColor(col)
        local t = "TRACK C - CHORDS"
        love.graphics.print(t, math_floor(320 - self.fontMed:getWidth(t) * 0.5), 60)
        return
    end
    local pending = Modes.trackPage.pending
    local selectedId = pending or track.instrumentId
    local inst = Instruments:getDefinition(selectedId)
    local group = Instruments:groupOf(inst)
    local idx = self:selectedTab(track)
    local n = #Instruments.catalog
    local ic = self:instrumentColor(inst, col)

    -- Pass 1: L1 / R1 caps + center pill shapes
    local lOn, rOn = Input.down.L1, Input.down.R1
    local lFill = lOn and col or Config.shade(col, 0.14)
    local rFill = rOn and col or Config.shade(col, 0.14)
    self:setColor(lFill); love.graphics.rectangle("fill", 194, 57, 28, 20, 10, 10)
    self:setColor(col);   love.graphics.rectangle("line", 194, 57, 28, 20, 10, 10)
    self:setColor(rFill); love.graphics.rectangle("fill", 418, 57, 28, 20, 10, 10)
    self:setColor(col);   love.graphics.rectangle("line", 418, 57, 28, 20, 10, 10)

    local px, py, pw, ph = 228, 57, 184, 20
    self:setColor(ic, pending and 0.9 or 0.18)
    love.graphics.rectangle("fill", px, py, pw, ph, ph * 0.5, ph * 0.5)
    self:setColor(ic, 0.85)
    love.graphics.rectangle("line", px, py, pw, ph, ph * 0.5, ph * 0.5)

    local ft, fs = self.fontTiny, self.fontSmall
    local fhTiny = self:lineHeight(ft)
    local fhSmall = self:lineHeight(fs)
    local tyTiny = math_floor(py + (ph - fhTiny) * 0.5)
    local tySmall = math_floor(py + (ph - fhSmall) * 0.5)

    -- Pass 2A: fontTiny (L1, R1, group, dash, idx/N)
    love.graphics.setFont(ft)
    self:setColor(lOn and C.BG or col)
    love.graphics.print("L1", math_floor(194 + (28 - ft:getWidth("L1")) * 0.5), tyTiny)
    self:setColor(rOn and C.BG or col)
    love.graphics.print("R1", math_floor(418 + (28 - ft:getWidth("R1")) * 0.5), tyTiny)
    local gLabel = group.id
    self:setColor(pending and C.BG or ic)
    love.graphics.print(gLabel, px + 10, tyTiny)
    local gx = px + 10 + ft:getWidth(gLabel) + 6
    self:setColor(pending and C.BG or C.DIM, 0.8)
    love.graphics.print("-", gx, tyTiny)
    local countStr = idx .. "/" .. n
    self:setColor(pending and C.BG or C.MUTED)
    love.graphics.print(countStr, math_floor(px + pw - 10 - ft:getWidth(countStr)), tyTiny)

    -- Pass 2B: fontSmall instrument name
    love.graphics.setFont(fs)
    self:setColor(pending and C.BG or C.TEXT)
    love.graphics.print(inst.name, gx + 10, tySmall)
end

-- Word-wrap `text` into lines that fit within `maxW` pixels in `font`.
-- When `text` needs 2 lines, pick the split point that balances line widths
-- instead of leaving an orphan word on the second line.
local function wrapLines(text, font, maxW)
    local words = {}
    for word in tostring(text or ""):gmatch("%S+") do
        words[#words + 1] = word
    end
    if #words == 0 then return {} end
    local full = table.concat(words, " ")
    if font:getWidth(full) <= maxW or #words == 1 then return { full } end

    -- Try balanced 2-line split first
    local bestDiff, bestA, bestB
    for i = 1, #words - 1 do
        local a = table.concat(words, " ", 1, i)
        local b = table.concat(words, " ", i + 1, #words)
        local wa, wb = font:getWidth(a), font:getWidth(b)
        if wa <= maxW and wb <= maxW then
            local diff = math_abs(wa - wb)
            if not bestDiff or diff < bestDiff then
                bestDiff, bestA, bestB = diff, a, b
            end
        end
    end
    if bestA then return { bestA, bestB } end

    -- Fall back to greedy multi-line wrap
    local lines, cur = {}, words[1]
    for i = 2, #words do
        local cand = cur .. " " .. words[i]
        if font:getWidth(cand) <= maxW then
            cur = cand
        else
            lines[#lines + 1] = cur
            cur = words[i]
        end
    end
    lines[#lines + 1] = cur
    return lines
end

-- A previewed instrument swap fills the centre chamfered plate directly
-- (mockModeBackdrop lights the outer plate in the previewed instrument's colour)
function Chrome:drawSwapCard(track, col)
    local C = Config.COLORS
    local pDef = Instruments:getDefinition(Modes.trackPage.pending)
    local curDef = Instruments:getDefinition(track.instrumentId)
    local group = Instruments:groupOf(pDef)
    local ic = self:instrumentColor(pDef, col)
    local function centred(text, y, font, c, alpha)
        love.graphics.setFont(font)
        self:setColor(c, alpha)
        love.graphics.print(text, math_floor(320 - font:getWidth(text) * 0.5), y)
    end

    local cx, cy, cw, ch = 184, 88, 272, 228
    if not self.mockChamfer then
        self:setColor(C.BG, 1.0)
        love.graphics.rectangle("fill", cx, cy, cw, ch, 8, 8)
        self:setColor(ic, 0.9)
        love.graphics.setLineWidth(1.5)
        love.graphics.rectangle("line", cx, cy, cw, ch, 8, 8)
        love.graphics.setLineWidth(1)
    end

    -- Subtle coloured obsidian header wash fitting flush inside the top chamfers
    local hdrBot = 156
    self:setColor(Config.shade(ic, 0.15), 1.0)
    love.graphics.polygon("fill",
        cx + 10, cy + 1,  cx + cw - 10, cy + 1,
        cx + cw - 1, cy + 10,  cx + cw - 1, hdrBot,
        cx + 1, hdrBot,  cx + 1, cy + 10)

    -- Divider hairline + centre star glint along header base
    self:setColor(ic, 0.34)
    love.graphics.line(cx + 10, hdrBot, 307, hdrBot)
    love.graphics.line(333, hdrBot, cx + cw - 10, hdrBot)
    self:drawStarGlint(320, hdrBot, 5.2, ic, 1.0)

    -- Eyebrow: TRACK N · GROUP (group.id printed on its own call for capture tests)
    local ft = self.fontTiny
    local trackTxt = string.format("TRACK %d", track.slot)
    local groupTxt = group.id
    local wTrack = ft:getWidth(trackTxt)
    local wGroup = ft:getWidth(groupTxt)
    local eyeGap = 14
    local eyeTotal = wTrack + eyeGap + wGroup
    local eyeL = math_floor(320 - eyeTotal * 0.5)
    local eyeY = 97
    local eyeMidY = eyeY + self:lineHeight(ft) * 0.5
    love.graphics.setFont(ft)
    self:setColor(C.MUTED, 0.95)
    love.graphics.print(trackTxt, eyeL, eyeY)
    self:drawDiamond(eyeL + wTrack + eyeGap * 0.5, eyeMidY, 1.8, ic)
    self:setColor(ic, 1.0)
    love.graphics.print(groupTxt, eyeL + wTrack + eyeGap, eyeY)
    if eyeL > cx + 24 then
        self:setColor(ic, 0.28)
        love.graphics.line(cx + 18, eyeMidY, eyeL - 8, eyeMidY)
        love.graphics.line(eyeL + eyeTotal + 8, eyeMidY, cx + cw - 18, eyeMidY)
    end

    -- Hero instrument title
    local nameFont = (self.fontLarge:getWidth(pDef.name) <= cw - 28) and self.fontLarge or self.fontMed
    centred(pDef.name, 113, nameFont, C.TEXT)

    -- Replaces subtitle
    local fromName = (curDef and curDef.name) or track.name or ""
    if fromName ~= "" then
        centred("REPLACES " .. fromName, 138, ft, C.SILVER, 0.72)
    end

    -- Recessed OLED readout panel for description + play cue
    local bx, by, bw, bh = 198, 166, 244, 68
    self:setColor(C.PANEL, 1.0)
    love.graphics.rectangle("fill", bx, by, bw, bh, 6, 6)
    self:setColor(Config.shade(ic, 0.36), 1.0)
    love.graphics.rectangle("line", bx + 0.5, by + 0.5, bw - 1, bh - 1, 6, 6)

    local desc = pDef.desc
    local innerW = bw - 26
    if desc and desc ~= "" then
        local df = self.fontSmall
        local lines = wrapLines(desc, df, innerW)
        if #lines > 2 then
            df = self.fontTiny
            lines = wrapLines(desc, df, innerW)
        end
        local lh = self:lineHeight(df) + 2
        local nLines = math_min(#lines, 2)
        local y0 = (nLines == 1) and (by + 15) or (by + 8)
        for i = 1, nLines do
            local txt = (i == 2 and #lines > 2) and self:fitText(lines[i] .. " " .. lines[3], df, innerW) or lines[i]
            centred(txt, y0 + (i - 1) * lh, df, C.TEXT, 0.94)
        end
    end

    -- Engraved play cue inside the bottom of the readout panel
    self:setColor(ic, 0.18)
    love.graphics.line(bx + 14, by + 43, bx + bw - 14, by + 43)
    if pDef.cue and pDef.cue ~= "" then
        local cue = self:fitText(pDef.cue, ft, innerW)
        centred(cue, math_floor(by + 55.5 - self:lineHeight(ft) * 0.5), ft, Config.shade(ic, 0.90), 1.0)
    end

    -- Note compatibility / undo status
    local nEv = track.events and #track.events or 0
    local keeps = curDef and curDef.eventClass ~= nil and curDef.eventClass == pDef.eventClass
    if nEv > 0 and keeps then
        local kTxt = string.format("KEEPS %d %s", nEv, nEv == 1 and "NOTE" or "NOTES")
        local kw = math_max(94, ft:getWidth(kTxt) + 20)
        self:drawCapsule(math_floor(320 - kw * 0.5), 240, kw, 16, kTxt, Config.shade(ic, 0.65), Config.shade(ic, 0.16), ic, ft)
    elseif nEv > 0 then
        centred("STARTS FRESH  ·  UNDO: L2+R2+LEFT", 243, ft, C.SILVER, 0.82)
    else
        centred("UNDO ANYTIME: L2 + R2 + LEFT", 243, ft, C.MUTED)
    end

    -- Glowing action capsule + quiet cancel note
    local ax, ay, aw, ah = 212, 263, 216, 22
    self:setColor(Config.shade(ic, 0.24), 1.0)
    love.graphics.rectangle("fill", ax, ay, aw, ah, ah * 0.5, ah * 0.5)
    if self.mockGlowRect then
        self:mockGlowRect(ax, ay, aw, ah, ah * 0.5, ic, 0.85)
    else
        self:setColor(ic, 0.95)
        love.graphics.rectangle("line", ax, ay, aw, ah, ah * 0.5, ah * 0.5)
    end
    love.graphics.setFont(ft)
    local cta = "RELEASE SELECT TO SWAP"
    self:setColor(C.TEXT, 1.0)
    self:printBold(cta, math_floor(ax + (aw - ft:getWidth(cta)) * 0.5), math_floor(ay + (ah - self:lineHeight(ft)) * 0.5))

    centred("BACK TO " .. (track.shortName or track.name) .. " CANCELS", 293, ft, C.MUTED)
end

local tpSecText, tpSecY = {}, {}
local tpRowY, tpRowVal = {}, {}
local TP_MOON_GLOW = { 0.86, 0.92, 1.0, 1.0 }

function Chrome:drawTrackPageView(def, state, track, col)
    local C = Config.COLORS
    if Modes.trackPage.pending then
        return self:drawSwapCard(track, col)
    end
    local rows = Instruments:getSoundRows(def, state, track)
    local sel = Modes.trackPage.row
    local n = #rows
    local shown = math_min(n, self.ROWS_SHOWN)
    local first = clamp(sel - math_floor(shown * 0.5), 1, n - shown + 1)
    local last = first + shown - 1
    local ft, fs = self.fontTiny, self.fontSmall

    -- Value column starts after the widest label
    local labelW = 0
    for i = first, last do
        labelW = math.max(labelW, ft:getWidth(rows[i].label))
    end
    local valueX = math.max(274, 204 + labelW + 10)

    -- Pass 1: all shapes (scroll arrows, section hairlines, selected row highlight, amount bars)
    self:setColor(col, 0.85)
    if first > 1 then
        love.graphics.polygon("fill", 442, 88, 448, 88, 445, 83)
    end
    if last < n then
        love.graphics.polygon("fill", 442, 308, 448, 308, 445, 313)
    end

    local y = 94
    local lastSec = nil
    local nSec = 0
    for i = first, last do
        local row = rows[i]
        local sec = row.section
        if sec and sec ~= lastSec then
            if lastSec ~= nil then y = y + 3 end
            nSec = nSec + 1
            tpSecText[nSec] = sec
            tpSecY[nSec] = y
            self:setColor(col, 0.20)
            love.graphics.line(194 + ft:getWidth(sec) + 6, y, 446, y)
            y = y + 13
            lastSec = sec
        end
        tpRowY[i] = y

        local isSel = (i == sel)
        local off = (row.kind == "fx") and not row.on

        if isSel and self.mockRowGlow then
            local gy = self:glide("trackRow", y)
            self:setColor(col, 0.16)
            love.graphics.rectangle("fill", 192, gy - 9, 256, 18, 5, 5)
            self:mockGlowRect(192, gy - 9, 256, 18, 5, TP_MOON_GLOW, 0.8)
            self:setColor(col)
            love.graphics.rectangle("fill", 192, gy - 6, 3, 12, 1, 1)
        elseif isSel then
            self:setColor(col, 0.18)
            love.graphics.rectangle("fill", 192, y - 9, 256, 18, 5, 5)
            self:setColor(col)
            love.graphics.rectangle("fill", 192, y - 6, 3, 12, 1, 1)
        end

        if row.amount and not row.isWave then
            local bx, bw = 382, 60
            self:setColor(C.DIM, isSel and 0.8 or 0.45)
            love.graphics.rectangle("fill", bx, y - 2, bw, 4, 2, 2)
            if not off then
                self:setColor(col, isSel and 1.0 or 0.6)
                love.graphics.rectangle("fill", bx, y - 2, math.max(3, bw * clamp(self:glide(row.key or row.label, row.amount), 0, 1)), 4, 2, 2)
            end
        end
        y = y + 19
    end

    -- Pass 2A: fontTiny (section headers, row labels, selected row hint)
    love.graphics.setFont(ft)
    self:setColor(col, 0.62)
    for k = 1, nSec do
        love.graphics.print(tpSecText[k], 194, tpSecY[k] - 5)
    end
    local la = self.mockBright and 1.0 or (self.mockRowGlow and 0.85 or 0.58)
    for i = first, last do
        local row = rows[i]
        local ry = tpRowY[i]
        local isSel = (i == sel)
        local off = (row.kind == "fx") and not row.on
        self:setColor(isSel and col or C.MUTED, isSel and 1.0 or (off and 0.42 or la))
        love.graphics.print(row.label, 202, ry - 5)

        local shownValue = row.note and (row.value .. " - " .. row.note) or row.value
        local value = isSel and ("< " .. shownValue .. " >") or shownValue
        tpRowVal[i] = value

        if isSel and not (row.amount and not row.isWave) then
            self:setColor(col)
            local hint = row.items and (#row.items > 1) and ((row.index or 1) .. "/" .. #row.items) or (row.hint or "")
            local hx = math_floor(442 - ft:getWidth(hint))
            if valueX + fs:getWidth(value) + 6 <= hx then
                love.graphics.print(hint, hx, ry - 5)
            end
        end
    end

    -- Pass 2B: fontSmall row values
    love.graphics.setFont(fs)
    local va = self.mockBright and 0.95 or 0.68
    for i = first, last do
        local row = rows[i]
        local isSel = (i == sel)
        local off = (row.kind == "fx") and not row.on
        self:setColor((isSel and not off) and C.TEXT or (self.mockBright and not off and C.TEXT or C.MUTED),
            isSel and 1.0 or (off and (self.mockBright and 0.55 or 0.42) or va))
        love.graphics.print(tpRowVal[i], valueX, tpRowY[i] - 7)
    end
end

end
