-- ============================================================================
-- src/ui/chrome/soundcheck.lua — Phase N2b: Sound Check Menu Page Renderer
-- (part of src/ui/chrome.lua: adds Chrome:drawSoundCheck() in the PLATE look)
-- ============================================================================

local Config = require("src.config")
local SoundCheck -- lazy-loaded when the Sound Check page is actually opened

local clamp      = Config.clamp
local math_floor = math.floor

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422

local STATUS_COLORS = {
    done        = function(C) return C.MINT end,
    slice       = function(C) return C.CYAN end,
    placeholder = function(C) return C.MUTED end,
}

local VERDICT_COLORS = {
    OK    = function(C) return C.MINT end,
    OFF   = function(C) return C.RED end,
    GREAT = function(C) return C.GOLD or C.AMBER end,
}

function Chrome:drawSoundCheck()
    SoundCheck = SoundCheck or require("src.soundcheck")
    local C = Config.COLORS
    local g = SoundCheck:currentGroup()
    local item, idx, count = SoundCheck:currentItem()
    local phraseId, phrases = SoundCheck:currentPhraseId()
    local ok, off, great, total = SoundCheck:groupStats(g)
    local instCol = (g and g.instColor and Config.INST_COLORS[g.instColor]) or C.CYAN

    -- Header right summary: e.g. "PAD 3/7 OK - 1 OFF"
    local rightLabel = string.format("%s %d/%d OK | %d OFF", g.label, ok + great, total, off)
    if great > 0 then
        rightLabel = string.format("%s %d/%d OK | %d GREAT | %d OFF", g.label, ok, total, great, off)
    end
    self:drawMenuFrame("SOUND CHECK", rightLabel)

    local bx, bw = X + 18, W - 36

    -- -----------------------------------------------------------------------
    -- 1. Group tabs strip (y = Y + 58 .. Y + 82)
    -- -----------------------------------------------------------------------
    local gy, gh = Y + 58, 22
    local ng = #SoundCheck.groups
    local gap = 4
    local tabW = math_floor((bw - gap * (ng - 1)) / ng)
    for i, grp in ipairs(SoundCheck.groups) do
        local tx = bx + (i - 1) * (tabW + gap)
        local active = (i == SoundCheck.groupIdx)
        local col = (grp.instColor and Config.INST_COLORS[grp.instColor]) or C.SILVER
        if active then
            self:setColor(col, 0.22)
            love.graphics.rectangle("fill", tx, gy, tabW, gh, 4, 4)
            self:setColor(col, 0.90)
            love.graphics.rectangle("line", tx + 0.5, gy + 0.5, tabW - 1, gh - 1, 4, 4)
            self:menuText(grp.label, tx + (tabW - self.fontTiny:getWidth(grp.label)) * 0.5,
                gy + gh * 0.5, self.fontTiny, C.TEXT)
        else
            self:setColor(C.PANEL, 0.55)
            love.graphics.rectangle("fill", tx, gy, tabW, gh, 4, 4)
            self:setColor(C.GRID, 0.65)
            love.graphics.rectangle("line", tx + 0.5, gy + 0.5, tabW - 1, gh - 1, 4, 4)
            self:menuText(grp.label, tx + (tabW - self.fontTiny:getWidth(grp.label)) * 0.5,
                gy + gh * 0.5, self.fontTiny, C.MUTED)
        end
    end

    -- -----------------------------------------------------------------------
    -- 2. Main Sound & A/B Audition Card (y = Y + 88 .. Y + 236)
    -- -----------------------------------------------------------------------
    local cy, ch = Y + 88, 148
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, cy, bw, ch, 6, 6)
    self:setColor(instCol, 0.55)
    love.graphics.rectangle("line", bx + 0.5, cy + 0.5, bw - 1, ch - 1, 6, 6)

    if item then
        local v2Status = item.v2 or "placeholder"
        local stColFn = STATUS_COLORS[v2Status]
        local stCol = stColFn and stColFn(C) or C.MUTED

        -- Row 1: sound id + full name + v2 status pill + index
        local idStr = item.id
        self:menuText(idStr, bx + 14, cy + 20, self.fontLarge, C.TEXT)
        local fullX = bx + 24 + self.fontLarge:getWidth(idStr)
        local idxText = string.format("%d / %d", idx, count)
        local badgeText = v2Status:upper()
        local badgeW = self.fontTiny:getWidth(badgeText) + 14
        local idxW = self.fontSmall:getWidth(idxText)
        local badgeX = bx + bw - 14 - idxW - 10 - badgeW
        local maxFullW = math.max(40, badgeX - fullX - 10)
        self:menuText(self:fitText(item.full or "", self.fontSmall, maxFullW),
            fullX, cy + 20, self.fontSmall, C.SILVER)

        self:setColor(stCol, 0.20)
        love.graphics.rectangle("fill", badgeX, cy + 10, badgeW, 20, 4, 4)
        self:setColor(stCol, 0.85)
        love.graphics.rectangle("line", badgeX + 0.5, cy + 10.5, badgeW - 1, 19, 4, 4)
        self:menuText(badgeText, badgeX + 7, cy + 20, self.fontTiny, stCol)
        self:menuTextRight(idxText, bx + bw - 14, cy + 20, self.fontSmall, C.MUTED)

        -- Row 2: active side pill + loudness / audio error readout
        local revealed = SoundCheck:isRevealed(item)
        local sideText = SoundCheck:shownSideLabel(item)
        local actual = SoundCheck:actualSideFor(item, SoundCheck.side)
        local sideCol = SoundCheck.blind and not revealed and C.AMBER
            or (actual == "V2" and C.MINT or C.CYAN)
        local sideW = math.max(122, self.fontMed:getWidth(sideText) + 22)
        self:setColor(sideCol, 0.22)
        love.graphics.rectangle("fill", bx + 14, cy + 38, sideW, 26, 5, 5)
        self:setColor(sideCol, 0.92)
        love.graphics.rectangle("line", bx + 14.5, cy + 38.5, sideW - 1, 25, 5, 5)
        self:menuText(sideText, bx + 14 + (sideW - self.fontMed:getWidth(sideText)) * 0.5,
            cy + 51, self.fontMed, sideCol)

        -- Right of side badge: audio error OR v2 status OR loudness diff + MATCH
        if SoundCheck.audioError then
            self:menuTextRight(self:fitText(SoundCheck.audioError, self.fontTiny, bw - sideW - 36),
                bx + bw - 14, cy + 51, self.fontTiny, C.RED)
        elseif not SoundCheck.v2Available then
            self:menuTextRight("V2: LIB NOT FOUND  (V1 ONLY)", bx + bw - 14, cy + 51, self.fontSmall, C.RED)
        else
            local matchLabel = "MATCH: " .. (SoundCheck.matchOn and "ON" or "OFF")
            local matchCol = SoundCheck.matchOn and C.MINT or C.AMBER
            local rawStr
            if SoundCheck.blind and not revealed then
                rawStr = "RAW DIFF HIDDEN (BLIND)"
            elseif SoundCheck.lastRawDb then
                rawStr = string.format("V2 %+.1f dB RAW", SoundCheck.lastRawDb)
            else
                rawStr = "V2 RAW: N/A"
            end
            self:menuTextRight(matchLabel, bx + bw - 14, cy + 51, self.fontSmall, matchCol)
            local rawXr = bx + bw - 14 - self.fontSmall:getWidth(matchLabel) - 14
            self:menuTextRight(rawStr, rawXr, cy + 51, self.fontSmall, C.SILVER)
        end

        -- Row 3: playback progress bar
        local barX, barY, barW, barH = bx + 14, cy + 72, bw - 28, 8
        self:setColor(C.BG, 0.95)
        love.graphics.rectangle("fill", barX, barY, barW, barH, 3, 3)
        if SoundCheck.playingSide and SoundCheck.playDuration > 0 then
            local prog = clamp(SoundCheck.playTime / SoundCheck.playDuration, 0.0, 1.0)
            self:setColor(sideCol, 0.88)
            love.graphics.rectangle("fill", barX, barY, barW * prog, barH, 3, 3)
        end

        -- Row 4: phrase strip
        self:menuText("PHRASE (Y)", bx + 14, cy + 100, self.fontTiny, C.MUTED)
        local px = bx + 92
        for i, pid in ipairs(phrases) do
            local lbl = (item.kind == "break") and (pid .. " BPM") or pid
            local pw = self.fontSmall:getWidth(lbl) + 16
            local cur = (i == SoundCheck.phraseIdx)
            if cur then
                self:setColor(instCol, 0.22)
                love.graphics.rectangle("fill", px, cy + 89, pw, 22, 4, 4)
                self:setColor(instCol, 0.90)
                love.graphics.rectangle("line", px + 0.5, cy + 89.5, pw - 1, 21, 4, 4)
                self:menuText(lbl, px + 8, cy + 100, self.fontSmall, C.TEXT)
            else
                self:setColor(C.BG, 0.55)
                love.graphics.rectangle("fill", px, cy + 89, pw, 22, 4, 4)
                self:setColor(C.GRID, 0.65)
                love.graphics.rectangle("line", px + 0.5, cy + 89.5, pw - 1, 21, 4, 4)
                self:menuText(lbl, px + 8, cy + 100, self.fontSmall, C.MUTED)
            end
            px = px + pw + 6
        end

        -- Row 5: inline audio notice or quick action cue
        if SoundCheck.v1NeedsLove and not SoundCheck.audioError then
            self:menuText("V1 NEEDS AUDIO ENGINE: V1 LOVE (RESTART) - V2 OFFLINE READY",
                bx + 14, cy + 130, self.fontTiny, C.AMBER)
        else
            self:menuText("B PLAY  |  X SWITCH SIDE & REPLAY  |  R1 LOUDNESS MATCH  |  START BLIND",
                bx + 14, cy + 130, self.fontTiny, C.MUTED)
        end
    end

    -- -----------------------------------------------------------------------
    -- 3. Verdict & Multi-Select Tags Card (y = Y + 244 .. Y + 378)
    -- -----------------------------------------------------------------------
    local vy, vh = Y + 244, 134
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, vy, bw, vh, 6, 6)
    self:setColor(C.GRID, 0.85)
    love.graphics.rectangle("line", bx + 0.5, vy + 0.5, bw - 1, vh - 1, 6, 6)

    local rec = item and SoundCheck.records[item.id] or nil
    local verdict = rec and rec.verdict or nil

    -- Row 1: Verdict pills + PREV tag + BLIND badge
    self:menuText("VERDICT (L1)", bx + 14, vy + 22, self.fontTiny, C.MUTED)
    local vx = bx + 106
    for _, v in ipairs(SoundCheck.VERDICTS) do
        local lbl = v or "-"
        local vw = math.max(46, self.fontSmall:getWidth(lbl) + 18)
        local active = ((v or nil) == verdict)
        local colFn = v and VERDICT_COLORS[v]
        local col = colFn and colFn(C) or C.SILVER
        if active then
            self:setColor(col, 0.24)
            love.graphics.rectangle("fill", vx, vy + 11, vw, 22, 4, 4)
            self:setColor(col, 0.92)
            love.graphics.rectangle("line", vx + 0.5, vy + 11.5, vw - 1, 21, 4, 4)
            self:menuText(lbl, vx + (vw - self.fontSmall:getWidth(lbl)) * 0.5, vy + 22, self.fontSmall, col)
        else
            self:setColor(C.BG, 0.55)
            love.graphics.rectangle("fill", vx, vy + 11, vw, 22, 4, 4)
            self:setColor(C.GRID, 0.55)
            love.graphics.rectangle("line", vx + 0.5, vy + 11.5, vw - 1, 21, 4, 4)
            self:menuText(lbl, vx + (vw - self.fontSmall:getWidth(lbl)) * 0.5, vy + 22, self.fontSmall, C.MUTED)
        end
        vx = vx + vw + 6
    end

    local blindTxt = SoundCheck.blind and "BLIND: ON" or "BLIND: OFF"
    local blindCol = SoundCheck.blind and C.AMBER or C.MUTED
    self:menuTextRight(blindTxt, bx + bw - 14, vy + 22, self.fontSmall, blindCol)
    if rec and rec.prev then
        local prevXr = bx + bw - 14 - self.fontSmall:getWidth(blindTxt) - 14
        self:menuTextRight("PREV: " .. rec.prev .. " (RE-LISTEN)", prevXr, vy + 22, self.fontTiny, C.AMBER)
    end

    -- Row 2–4: Multi-select 11 tags (2 rows: 6 + 5)
    self:menuText("TAGS (L2 CURSOR / R2 TOGGLE)", bx + 14, vy + 49, self.fontTiny, C.MUTED)
    local tagRows = { { 1, 6 }, { 7, #SoundCheck.TAGS } }
    for rIdx, span in ipairs(tagRows) do
        local ty = vy + 64 + (rIdx - 1) * 32
        local countInRow = span[2] - span[1] + 1
        local tw = math_floor((bw - 28 - 5 * (countInRow - 1)) / countInRow)
        for k = span[1], span[2] do
            local tag = SoundCheck.TAGS[k]
            local tx = bx + 14 + (k - span[1]) * (tw + 5)
            local selected = rec and rec.tags and rec.tags[tag] or false
            local focused  = (k == SoundCheck.tagCursor)
            if selected then
                self:setColor(C.AMBER, 0.24)
                love.graphics.rectangle("fill", tx, ty, tw, 24, 4, 4)
            else
                self:setColor(C.BG, 0.65)
                love.graphics.rectangle("fill", tx, ty, tw, 24, 4, 4)
            end
            if focused then
                self:setColor(C.TEXT, 0.95)
                love.graphics.setLineWidth(1.5)
                love.graphics.rectangle("line", tx + 0.5, ty + 0.5, tw - 1, 23, 4, 4)
                love.graphics.setLineWidth(1)
            elseif selected then
                self:setColor(C.AMBER, 0.85)
                love.graphics.rectangle("line", tx + 0.5, ty + 0.5, tw - 1, 23, 4, 4)
            else
                self:setColor(C.GRID, 0.55)
                love.graphics.rectangle("line", tx + 0.5, ty + 0.5, tw - 1, 23, 4, 4)
            end
            local txt = self:fitText(tag, self.fontTiny, tw - 6)
            local tcol = selected and C.AMBER or (focused and C.TEXT or C.MUTED)
            self:menuText(txt, tx + (tw - self.fontTiny:getWidth(txt)) * 0.5, ty + 12, self.fontTiny, tcol)
        end
    end

    self:drawMenuFooter("L/R GROUP   U/D SOUND   B PLAY   X A/B   Y PHRASE   SELECT COPY   A BACK",
        SoundCheck.statusMsg, SoundCheck.statusTimer)
end

end
