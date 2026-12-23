-- ============================================================================
-- src/ui/chrome/picker.lua — List picker shelf over the tape deck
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
local Song        = require("src.song")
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
-- LIST PICKER: a shelf over the tape deck while a list row is being changed.
-- Group tabs (when the list has groups), the current group's items as chips,
-- then the full name, a map of the whole list and the position.
-- ============================================================================
Chrome.SHELF_CHIPS = 5          -- chips shown for a list without groups

local function transportPickerRow(key)
    if key == "SCALE" then
        local root = Theory.rootIndex - 1
        local items = {}
        for i, sc in ipairs(Theory.SCALES) do
            local notes = {}
            for d = 1, 7 do
                notes[d] = Theory.NOTE_NAMES[((root + sc.intervals[d]) % 12) + 1]
            end
            items[i] = { label = sc.fullName:upper(), full = sc.fullName:upper() .. "  ·  " .. table.concat(notes, "  ") }
        end
        return { key = "TRANSPORT_SCALE", label = "SCALE", items = items, index = Theory.scaleIndex }
    elseif key == "KEY" then
        local scale = Theory.SCALES[Theory.scaleIndex]
        local items = {}
        for i, name in ipairs(Theory.NOTE_NAMES) do
            items[i] = { label = name, full = name .. " " .. scale.fullName:upper() }
        end
        return { key = "TRANSPORT_KEY", label = "KEY", items = items, index = Theory.rootIndex }
    end
end

-- Concise 2-3 word card subtitles for the instrument browser shelf (falls back
-- to the instrument's desc for synthetic / lab instruments).
local INST_TAGS = {
    drums  = "4-PAD DRUM KIT",
    hands  = "TWO-THUMB PERC",
    breaks = "BREAKBEAT SLICER",
    bass   = "RIBBON GLIDE BASS",
    roller = "NOTE-REPEAT BASS",
    wobble = "TALKING FILTER BASS",
    harp   = "OMNICHORD HARP",
    strum  = "SHOULDER STRUM",
    pad    = "CHORD WASH PAD",
    lead   = "GLIDE LEAD & ARP",
    dial   = "THUMB-ROLL SYNTH",
    slide  = "FRETLESS SLIDER",
    valves = "BRASS VALVE HORN",
}

-- Instrument browser shelf over the tape deck while L1 / R1 preview a swap:
-- chamfered chassis matching the swap card, sleek group tabs with colour pips,
-- recessed cards with left colour bars, and a full colour-coded map along the bottom.
function Chrome:drawInstrumentShelf(track)
    local C = Config.COLORS
    local catalog = Instruments.catalog
    if not catalog or #catalog == 0 then return end
    local idx = self:selectedTab(track)
    local cur = catalog[idx] or catalog[1]
    local curGroup = Instruments:groupOf(cur).id
    local pc = self:instrumentColor(cur)
    local X, Y, W, H = self:shelfBox()

    self:setColor(C.BG, 1.0)
    self:coverDeck()
    if self.mockChamfer then
        local pts = self.mockChamfer(X, Y, W, H, 8)
        self:setColor(C.PANEL, 1.0)
        love.graphics.polygon("fill", pts)
        self:setColor(Config.shade(pc, 0.24), 0.75)
        love.graphics.polygon("line", self.mockChamfer(X + 2.5, Y + 2.5, W - 5, H - 5, 6))
        self:mockGlowPoly(pts, pc, 0.65)
    else
        self:setColor(C.PANEL, 1.0)
        love.graphics.rectangle("fill", X, Y, W, H, 6, 6)
        self:setColor(pc, 0.92)
        love.graphics.setLineWidth(1.5)
        love.graphics.rectangle("line", X, Y, W, H, 6, 6)
        love.graphics.setLineWidth(1)
    end

    -- Group tabs in catalog order: sleek active pill + per-instrument colour pips
    local groups, groupInsts, seen = {}, {}, {}
    for _, inst in ipairs(catalog) do
        local gid = Instruments:groupOf(inst).id
        if not seen[gid] then
            seen[gid] = true
            groups[#groups + 1] = gid
            groupInsts[gid] = {}
        end
        groupInsts[gid][#groupInsts[gid] + 1] = inst
    end
    local ft = self.fontTiny
    local fhTiny = self:lineHeight(ft)
    if #groups > 0 then
        local gw = (W - 28) / #groups
        love.graphics.setFont(ft)
        for g, name in ipairs(groups) do
            local gx = X + 14 + (g - 1) * gw
            local gcx = gx + gw * 0.5
            local tw = ft:getWidth(name)
            local list = groupInsts[name]
            local pipsW = (#list > 0) and (#list * 5 - 1) or 0
            local active = (name == curGroup)
            if active then
                local pw = math_min(gw - 6, tw + 24)
                local px = math_floor(gcx - pw * 0.5)
                self:setColor(Config.shade(pc, 0.22), 1.0)
                love.graphics.rectangle("fill", px, Y + 6, pw, 15, 7.5, 7.5)
                self:setColor(pc, 0.9)
                love.graphics.rectangle("line", px + 0.5, Y + 6.5, pw - 1, 14, 7, 7)
                self:setColor(C.TEXT, 1.0)
                self:printBold(name, math_floor(gcx - tw * 0.5), math_floor(Y + 13.5 - fhTiny * 0.5))
            else
                local totalW = tw + 8 + pipsW
                local tx = math_floor(gcx - totalW * 0.5)
                self:setColor(C.MUTED, 0.85)
                love.graphics.print(name, tx, math_floor(Y + 13.5 - fhTiny * 0.5))
                local dx = tx + tw + 8
                for _, item in ipairs(list) do
                    local dc = self:instrumentColor(item)
                    self:setColor(dc, 0.82)
                    love.graphics.circle("fill", dx + 1.5, Y + 13.5, 1.6)
                    dx = dx + 5
                end
            end
        end
    end

    -- Instrument cards for the active group: dark recessed tiles with left colour stripe
    local shown = {}
    for i, inst in ipairs(catalog) do
        if Instruments:groupOf(inst).id == curGroup then shown[#shown + 1] = i end
    end
    local curPos = 1
    for k, i in ipairs(shown) do if i == idx then curPos = k end end
    local count = math.max(1, #shown)
    local gap, cy, ch = 8, Y + 27, 56
    local cw = math_min(182, (W - 28 - (count - 1) * gap) / count)
    local cx0 = X + (W - (count * cw + (count - 1) * gap)) * 0.5
    local targetX = cx0 + (curPos - 1) * (cw + gap)

    local animKey = "INST:" .. curGroup .. ":" .. count
    local anim = self.shelfAnim
    if not anim or anim.key ~= animKey then
        anim = { key = animKey, x = targetX }
        self.shelfAnim = anim
    end
    anim.x = anim.x + (targetX - anim.x) * 0.4
    if math.abs(targetX - anim.x) < 0.5 then anim.x = targetX end

    for k, i in ipairs(shown) do
        local inst = catalog[i]
        local ic = self:instrumentColor(inst)
        local x = math_floor(cx0 + (k - 1) * (cw + gap))
        local w = math_floor(cw)
        local isCur = (i == idx)
        local isHome = (inst.id == track.instrumentId)

        -- Card body
        local fillCol = isCur and Config.shade(ic, 0.16) or C.BG
        if self.mockChamfer then
            local cpts = self.mockChamfer(x, cy, w, ch, 5)
            self:setColor(fillCol, 1.0)
            love.graphics.polygon("fill", cpts)
            if isCur then
                self:mockGlowPoly(cpts, ic, 0.85)
            else
                self:setColor(Config.shade(ic, 0.36), 1.0)
                love.graphics.polygon("line", cpts)
            end
        else
            self:setColor(fillCol, 1.0)
            love.graphics.rectangle("fill", x, cy, w, ch, 6, 6)
            self:setColor(ic, isCur and 1.0 or 0.42)
            love.graphics.setLineWidth(isCur and 1.5 or 1.0)
            love.graphics.rectangle("line", x, cy, w, ch, 6, 6)
            love.graphics.setLineWidth(1)
        end

        -- Left vertical instrument-colour accent bar (matches Tape Deck active bar)
        self:setColor(isCur and ic or Config.shade(ic, 0.72), 1.0)
        love.graphics.rectangle("fill", x + 5, cy + 7, 3, ch - 14, 1.5, 1.5)

        -- Top-right badge: NOW pill on track's home instrument, or subtle index
        local rightPad = 8
        local badgeW = 0
        local rowMidY = cy + 16
        if isHome then
            local tag = "NOW"
            local bw = ft:getWidth(tag) + 10
            local bx = x + w - rightPad - bw
            self:setColor(Config.shade(ic, 0.16), 1.0)
            love.graphics.rectangle("fill", bx, rowMidY - 6.5, bw, 13, 6.5, 6.5)
            self:setColor(ic, 0.85)
            love.graphics.rectangle("line", bx + 0.5, rowMidY - 6, bw - 1, 12, 6, 6)
            love.graphics.setFont(ft)
            self:setColor(ic, 1.0)
            love.graphics.print(tag, bx + 5, math_floor(rowMidY - fhTiny * 0.5))
            badgeW = bw + 6
        else
            local num = string.format("%02d", i)
            local nw = ft:getWidth(num)
            love.graphics.setFont(ft)
            self:setColor(isCur and Config.shade(ic, 0.75) or C.DIM, 0.9)
            love.graphics.print(num, x + w - rightPad - nw, math_floor(rowMidY - fhTiny * 0.5))
            badgeW = nw + 6
        end

        -- Instrument name (left-aligned cleanly beside the accent bar)
        local textX = x + 14
        local nameAvail = w - 14 - rightPad - badgeW
        local font = (isCur and self.fontMed:getWidth(inst.name) <= nameAvail) and self.fontMed or self.fontSmall
        if font:getWidth(inst.name) > nameAvail then font = ft end
        local label = self:fitText(inst.name, font, nameAvail)
        love.graphics.setFont(font)
        self:setColor(isCur and C.TEXT or C.SILVER, isCur and 1.0 or 0.9)
        local ny = math_floor(rowMidY - self:lineHeight(font) * 0.5)
        if isCur then
            self:printBold(label, textX, ny)
        else
            love.graphics.print(label, textX, ny)
        end

        -- Thin inner divider + concise subtitle
        self:setColor(ic, isCur and 0.24 or 0.12)
        love.graphics.line(textX, cy + 31, x + w - rightPad, cy + 31)

        local subRaw = INST_TAGS[inst.id] or inst.desc or curGroup
        local subAvail = w - 14 - rightPad
        local sub = self:fitText(subRaw, ft, subAvail)
        love.graphics.setFont(ft)
        self:setColor(isCur and Config.shade(ic, 0.92) or C.MUTED, isCur and 1.0 or 0.85)
        love.graphics.print(sub, textX, math_floor(cy + 43 - fhTiny * 0.5))
    end

    -- Soft sliding accent underline beneath the active card
    self:setColor(pc, 0.95)
    love.graphics.rectangle("fill", math_floor(anim.x + 14), cy + ch + 2, math_floor(cw - 28), 2, 1, 1)

    -- Bottom strip: L1/R1 browse hint, full colour-coded catalog map, position
    local by = Y + H - 17
    love.graphics.setFont(ft)
    self:setColor(pc, 0.95)
    love.graphics.print("L1 / R1", X + 14, by)
    self:setColor(C.MUTED, 0.9)
    love.graphics.print("BROWSE", X + 14 + ft:getWidth("L1 / R1") + 6, by)

    local posCur = tostring(idx)
    local posRest = " / " .. tostring(#catalog)
    local posW = ft:getWidth(posCur) + ft:getWidth(posRest)
    local posX = math_floor(X + W - 14 - posW)
    self:setColor(pc, 1.0)
    love.graphics.print(posCur, posX, by)
    self:setColor(C.MUTED, 1.0)
    love.graphics.print(posRest, posX + ft:getWidth(posCur), by)

    if #catalog > 1 and #catalog <= 40 then
        local tw, tg, gg = 7, 2, 8
        local total = #catalog * tw + (#catalog - 1) * tg
        for i = 2, #catalog do
            if Instruments:groupOf(catalog[i]).id ~= Instruments:groupOf(catalog[i - 1]).id then
                total = total + gg - tg
            end
        end
        local tx = math_floor(X + (W - total) * 0.5)
        for i, inst in ipairs(catalog) do
            local gid = Instruments:groupOf(inst).id
            if i > 1 then
                tx = tx + ((gid ~= Instruments:groupOf(catalog[i - 1]).id) and gg or tg)
            end
            local ic = self:instrumentColor(inst)
            if i == idx then
                self:setColor(ic, 1.0)
                love.graphics.rectangle("fill", tx, by + 1, tw, 8, 1.5, 1.5)
            elseif gid == curGroup then
                self:setColor(ic, 0.72)
                love.graphics.rectangle("fill", tx, by + 4, tw, 5, 1, 1)
            else
                self:setColor(ic, 0.36)
                love.graphics.rectangle("fill", tx, by + 6, tw, 3, 1, 1)
            end
            if inst.id == track.instrumentId and i ~= idx then
                self:setColor(ic, 0.95)
                love.graphics.rectangle("fill", tx + 1, by + 10, tw - 2, 1.5)
            end
            tx = tx + tw
        end
    end
end

function Chrome:drawPickerShelf()
    local picker, row, col
    local mode = self:stageMode(Modes.current or "NORMAL")
    if mode == "TRANSPORT" and Modes.transportPicker then
        picker = Modes.transportPicker
        row = transportPickerRow(picker.key)
        col = Config.MODE_COLORS.TRANSPORT
    elseif mode == "TRACK" and not Song.page and Modes.trackPage.pending then
        local track = Looper.tracks[Looper.activeTrack]
        if track and not track.isLane then
            return self:drawInstrumentShelf(track)
        end
        self.shelfAnim = nil
        return
    elseif mode == "TRACK" and not Song.page and not Modes.trackPage.pending and Modes.trackPage.picker then
        picker = Modes.trackPage.picker
        local track = Looper.tracks[Looper.activeTrack]
        local def, state = Instruments:getTrackInstrument(Looper.activeTrack)
        for _, r in ipairs(Instruments:getSoundRows(def, state, track)) do
            if r.key == picker.key then row = r break end
        end
        col = Config.MODE_COLORS.TRACK
    else
        self.shelfAnim = nil
        return
    end
    if not row or not row.items then return end

    local C = Config.COLORS
    local items, idx = row.items, clamp(row.index or 1, 1, #row.items)
    local cur = items[idx]
    local a = clamp(picker.timer / 0.25, 0.0, 1.0)             -- fades out at the end
    local X, Y, W, H = self:shelfBox()

    -- cover the deck, with the playhead's star that pokes out above it
    self:setColor(C.BG, a)
    self:coverDeck()
    self:setColor(C.PANEL, a)
    love.graphics.rectangle("fill", X, Y, W, H, 6, 6)
    self:setColor(col, a)
    love.graphics.setLineWidth(1.6)
    love.graphics.rectangle("line", X, Y, W, H, 6, 6)
    love.graphics.setLineWidth(1)

    -- Groups, each once, in the order they first appear (a list can come back
    -- to a group: the second wave of effects adds more GRIT, MOD and SPACE)
    local groups, seen = {}, {}
    if cur.group then
        for _, it in ipairs(items) do
            if it.group and not seen[it.group] then
                seen[it.group] = true
                groups[#groups + 1] = it.group
            end
        end
    end
    local cy = Y + 12
    if #groups > 0 then
        local gw = (W - 24) / #groups
        love.graphics.setFont(self.fontTiny)
        for g, name in ipairs(groups) do
            local gx = X + 12 + (g - 1) * gw
            local gLbl = self:fitText(name, self.fontTiny, math_max(12, gw - 6))
            local tw = self.fontTiny:getWidth(gLbl)
            if name == cur.group then
                self:setColor(col, a)
                love.graphics.rectangle("fill", gx + 2, Y + 7, gw - 4, 15, 7, 7)
                self:setColor(C.BG, a)
            else
                self:setColor(C.MUTED, a)
            end
            love.graphics.print(gLbl, math_floor(gx + (gw - tw) * 0.5), Y + 9)
        end
        cy = Y + 28
    end

    -- Chips: every item of the current group, or a window of the list around
    -- the current item
    local shown = {}
    if cur.group then
        for i, it in ipairs(items) do
            if it.group == cur.group then shown[#shown + 1] = i end
        end
    else
        local from, to = 1, #items
        if #items > self.SHELF_CHIPS then
            from = clamp(idx - math_floor(self.SHELF_CHIPS / 2), 1, #items - self.SHELF_CHIPS + 1)
            to = from + self.SHELF_CHIPS - 1
        end
        for i = from, to do shown[#shown + 1] = i end
    end
    local curPos = 1
    for k, i in ipairs(shown) do if i == idx then curPos = k end end
    local count = #shown
    local gap, ch = 6, (#groups > 0) and 44 or 52
    local cw = math_min(150, (W - 24 - (count - 1) * gap) / count)
    local cx0 = X + (W - (count * cw + (count - 1) * gap)) * 0.5
    local targetX = cx0 + (curPos - 1) * (cw + gap)

    -- The highlight slides to the current chip (and jumps when the chips change)
    local animKey = row.key .. ":" .. (shown[1] or 0) .. ":" .. count
    local anim = self.shelfAnim
    if not anim or anim.key ~= animKey then
        anim = { key = animKey, x = targetX }
        self.shelfAnim = anim
    end
    anim.x = anim.x + (targetX - anim.x) * 0.4
    if math.abs(targetX - anim.x) < 0.5 then anim.x = targetX end

    self:setColor(col, 0.18 * a)
    love.graphics.rectangle("fill", anim.x, cy, cw, ch, 8, 8)
    for k, i in ipairs(shown) do
        local it = items[i]
        local x = cx0 + (k - 1) * (cw + gap)
        local isCur = (i == idx)
        local dis = it.disabled and not isCur
        self:setColor(isCur and col or C.DIM, dis and (0.35 * a) or a)
        love.graphics.rectangle("line", x, cy, cw, ch, 8, 8)
        local font = isCur and self.fontMed or self.fontSmall
        local maxW = math_max(12, cw - 6)
        local lbl = self:fitText(it.label, font, maxW)
        if font == self.fontMed and lbl ~= it.label then
            font = self.fontSmall
            lbl = self:fitText(it.label, font, maxW)
        end
        if font == self.fontSmall and lbl ~= it.label then
            font = self.fontTiny
            lbl = self:fitText(it.label, font, maxW)
        end
        love.graphics.setFont(font)
        self:setColor(isCur and C.TEXT or (dis and C.DIM or C.MUTED), dis and (0.45 * a) or a)
        local ty = math_floor(cy + ch * 0.5 - self:lineHeight(font) * 0.5 - 5)
        love.graphics.print(lbl, math_floor(x + (cw - font:getWidth(lbl)) * 0.5), ty)
        local num = string.format("%02d", i)
        love.graphics.setFont(self.fontTiny)
        self:setColor(dis and C.DIM or C.MUTED, dis and (0.45 * a) or a)
        love.graphics.print(num, math_floor(x + (cw - self.fontTiny:getWidth(num)) * 0.5), cy + ch * 0.5 + 5)
    end

    -- Bottom line: which row, the full name, a map of the list, the position
    local by = Y + H - 17
    love.graphics.setFont(self.fontTiny)
    self:setColor(col, a)
    love.graphics.print(row.label .. "   " .. (cur.full or cur.label), X + 14, by)
    local pos = string.format("%d / %d", idx, #items)
    self:setColor(C.MUTED, a)
    love.graphics.print(pos, math_floor(X + W - 14 - self.fontTiny:getWidth(pos)), by)
    if #items > 1 and #items <= 40 then
        local tw, tg, gg = 5, 2, 6
        local total = #items * tw + (#items - 1) * tg
        for i = 2, #items do
            if items[i].group ~= items[i - 1].group then total = total + gg - tg end
        end
        local tx = math_floor(X + (W - total) * 0.5)
        for i, it in ipairs(items) do
            if i > 1 then tx = tx + ((it.group ~= items[i - 1].group) and gg or tg) end
            if i == idx then
                self:setColor(col, a)
                love.graphics.rectangle("fill", tx, by + 1, tw, 8, 1, 1)
            else
                self:setColor((cur.group and it.group == cur.group) and C.MUTED or C.DIM, a)
                love.graphics.rectangle("fill", tx, by + 6, tw, 3, 1, 1)
            end
            tx = tx + tw
        end
    end
end

end
