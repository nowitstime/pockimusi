-- ============================================================================
-- src/ui/chrome/menu.lua — The menu (hold SELECT + START), drawn over the stage
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- Everything under the top bar is covered by the top list, or by the
-- slot list A–Z (a page of 8 at a time) when saving or loading a pattern.
-- ============================================================================

local Config   = require("src.config")
local Menu     = require("src.menu")
local Session  = require("src.session")
local Patterns = require("src.patterns")
local Fonts    = require("src.ui.fonts")
local Song     = require("src.song")

local clamp      = Config.clamp
local math_floor = math.floor

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422          -- the area under the top bar

local function accent()
    return Config.MODE_COLORS.MENU or Config.COLORS.CYAN
end

-- Text centred vertically on `cy`
function Chrome:menuText(text, x, cy, font, col, alpha)
    love.graphics.setFont(font)
    self:setColor(col, alpha)
    love.graphics.print(text, math_floor(x), math_floor(cy - self:lineHeight(font) * 0.5))
end

function Chrome:menuTextRight(text, xr, cy, font, col, alpha)
    self:menuText(text, xr - font:getWidth(text), cy, font, col, alpha)
end

local function plate(self)
    return self.MOCK == "D"
end

-- PLATE look: the current track's scenery dimmed behind a moonlit,
-- cut-corner panel, the title in spaced lettering
local function plateFrame(self, title, right)
    local C = Config.COLORS
    local Looper = require("src.looper")
    local Instruments = require("src.instruments")
    local def = Instruments:getTrackInstrument(Looper.activeTrack)
    local instCol = self:trackColor(Looper.activeTrack)
    self:setColor(C.BG)
    love.graphics.rectangle("fill", X - 2, Y - 2, W + 4, H + 8)
    self:drawStageMood(def, instCol, 102, 188, 538, 188)
    self:setColor(C.BG, 0.55)
    love.graphics.rectangle("fill", X, Y, W, H)
    local edge = self:mockEdge("MENU")
    local panel = self.mockChamfer(X + 6, Y + 50, W - 12, H - 56, 10)
    self:setColor(C.BG, 0.97)
    love.graphics.polygon("fill", panel)
    self:mockEmblem("MENU", "plate", edge)
    self:mockGlowPoly(panel, edge, 0.75)
    -- clear the cut corners, then the outer frame
    local CH = 12
    self:setColor(C.BG)
    love.graphics.polygon("fill", X - 1, Y - 1, X + CH, Y - 1, X - 1, Y + CH)
    love.graphics.polygon("fill", X + W + 1, Y - 1, X + W - CH, Y - 1, X + W + 1, Y + CH)
    love.graphics.polygon("fill", X - 1, Y + H + 1, X + CH, Y + H + 1, X - 1, Y + H - CH)
    love.graphics.polygon("fill", X + W + 1, Y + H + 1, X + W - CH, Y + H + 1, X + W + 1, Y + H - CH)
    self:mockGlowPoly(self.mockChamfer(X, Y, W, H, CH), edge, 0.8)
    local o = self.mockOpt.ORNAMENT
    if o == "CORNERS" or o == "FULL" then self:drawFrameCorners(X, Y, W, H, C.SILVER, 0.55) end
    -- title
    self:mockGlyph("MENU", X + 26, Y + 25, C.SILVER)
    -- spaced lettering reads well on a short title only
    local spaced = (#title <= 8) and title:gsub(".", "%0 "):sub(1, -2) or title
    self:menuText(spaced, X + 42, Y + 25, self.fontLarge, C.TEXT)
    if right then self:menuTextRight(right, X + W - 20, Y + 25, self.fontSmall, C.MUTED) end
end

local function frame(self, title, right)
    if plate(self) then return plateFrame(self, title, right) end
    local C, col = Config.COLORS, accent()
    self:setColor(C.BG, 0.94)
    love.graphics.rectangle("fill", X - 2, Y - 2, W + 4, H + 8)
    self:setColor(C.PANEL)
    love.graphics.rectangle("fill", X, Y, W, H, 6, 6)
    self:setColor(col)
    love.graphics.setLineWidth(1.6)
    love.graphics.rectangle("line", X, Y, W, H, 6, 6)
    love.graphics.setLineWidth(1)

    self:drawStarGlint(X + 22, Y + 22, 6, col, 1.0)
    self:menuText(title, X + 36, Y + 22, self.fontLarge, C.TEXT)
    if right then self:menuTextRight(right, X + W - 18, Y + 22, self.fontSmall, C.MUTED) end
    self:setColor(C.GRID)
    love.graphics.line(X + 12, Y + 42, X + W - 12, Y + 42)
end

-- The bottom line: the latest message, or what the buttons do
local function footer(self, hints, msg, timer)
    local C, col = Config.COLORS, accent()
    local cy = Y + H - 18
    local showMsg = (msg ~= nil) and msg or Menu.message
    local showTimer = (msg ~= nil) and (timer or 1.0) or Menu.messageTimer
    if plate(self) then
        cy = Y + H - 20
        self:setColor(C.SILVER, 0.18)
        love.graphics.line(X + 20, cy - 13, X + W - 20, cy - 13)
        if showMsg then
            local a = clamp((showTimer or 1.0) / 0.3, 0.0, 1.0)
            self:menuText(showMsg, X + 22, cy, self.fontSmall, C.TEXT, a)
        else
            self:menuText(hints, X + 22, cy, self.fontTiny, C.MUTED)
        end
        return
    end
    self:setColor(C.GRID)
    love.graphics.line(X + 12, cy - 16, X + W - 12, cy - 16)
    if showMsg then
        local a = clamp((showTimer or 1.0) / 0.3, 0.0, 1.0)
        self:menuText(showMsg, X + 18, cy, self.fontSmall, col, a)
    else
        self:menuText(hints, X + 18, cy, self.fontTiny, C.MUTED)
    end
end

function Chrome:drawMenuFrame(title, right)
    return frame(self, title, right)
end

function Chrome:drawMenuFooter(hints, msg, timer)
    return footer(self, hints, msg, timer)
end

local function currentLabel()
    return Session.patternSlot and ("NOW: PATTERN " .. Session.patternSlot) or "NOW: NO SLOT - GO TO ONE"
end

-- Which heading each root row sits under on the PLATE look
local SECTIONS = { GOTO = "PATTERNS", COPY = "PATTERNS", CLEAR = "PATTERNS", EXPORT_WAV = "PATTERNS", SONG = "PERFORM",
                   FONTS = "DISPLAY", LOOK = "DISPLAY", QUIT = "APP", OPT = "TEST: PLATE LOOK",
                   ORNAMENT = "TEST: STYLE", TICKS = "TEST: STYLE", MOTION = "TEST: STYLE", BOOT = "TEST: STYLE",
                   LANES = "TEST: TAPE DECK", ROWS = "TEST: TAPE DECK", INK = "TEST: TAPE DECK",
                   HEADER = "TEST: TAPE DECK", RIM = "TEST: TAPE DECK", PLAYHEAD = "TEST: TAPE DECK",
                   LIFE = "TEST: TAPE DECK", BEND = "TEST: TAPE DECK", FRAME = "TEST: TAPE DECK",
                   HINTS = "TEST: ONBOARDING",
                   AUDIO_BENCH = "TEST: AUDIO V2", SOUND_CHECK = "TEST: AUDIO V2",
                   AUDIO_ENGINE = "TEST: AUDIO V2", AUDIO_SHIM = "TEST: AUDIO V2",
                   STATS = "TEST: TOOLS" }

local function rootValue(self, item)
    if item.id == "SONG" then return Song:isOn() and "ON" or "OFF", Song:isOn() end
    if item.id == "FONTS" then return Fonts.set end
    if item.id == "LOOK" then return self.look or "CLASSIC" end
    if item.id == "OPT" then return self.mockOpt[item.key] or "?" end
    if item.id == "AUDIO_ENGINE" then
        if require("src.synth").backendName == "web" then return "V2 WASM", true end
        local eng = require("src.ui.display").audioEngine
        return eng == "NATIVE" and "V2 NATIVE" or "V1 LOVE", eng == "NATIVE"
    end
    if item.id == "AUDIO_SHIM" then
        if require("src.synth").backendName == "web" then return "WORKLET" end
        return require("src.ui.display").audioShim or "QUEUEABLE"
    end
end

function Chrome:drawMenuRootPlate()
    local C = Config.COLORS
    local Looper = require("src.looper")
    local instCol = self:trackColor(Looper.activeTrack)
    local moon = self.MOCK_MOON
    frame(self, "MENU", currentLabel())
    local rh, gap = 25, 4
    -- measure first, so the list can scroll to keep the cursor in view
    local viewTop, viewBot = Y + 58, Y + H - 36
    local my, curY, lastS = 0, 0, nil
    for i, item in ipairs(Menu.ITEMS) do
        local sec = SECTIONS[item.key or ""] or SECTIONS[item.id] or ""
        if sec ~= lastS then my = my + 15; lastS = sec end
        if i == Menu.row then curY = my end
        my = my + rh + gap
    end
    local viewH = viewBot - viewTop
    local scroll = clamp(curY + rh * 0.5 - viewH * 0.5, 0, math.max(0, my - viewH))
    local Display = require("src.ui.display")
    local clip = Display:pushClip(X, viewTop - 2, W, viewH + 4)
    local y = viewTop + 2 - math_floor(scroll)
    local lastSec
    for i, item in ipairs(Menu.ITEMS) do
        local sec = SECTIONS[item.key or ""] or SECTIONS[item.id] or ""
        if sec ~= lastSec then
            love.graphics.setFont(self.fontTiny)
            local sw = self.fontTiny:getWidth(sec)
            self:setColor(C.SILVER, 0.7)
            love.graphics.print(sec, X + 30, y)
            self:setColor(C.SILVER, 0.16)
            love.graphics.line(X + 36 + sw, y + 6, X + W - 30, y + 6)
            y = y + 15
            lastSec = sec
        end
        local cur = (i == Menu.row)
        local rx, rw = X + 22, W - 44
        local pts = self.mockChamfer(rx + 0.5, y + 0.5, rw, rh, 5)
        if cur then
            self:setColor(instCol, 0.16)
            love.graphics.polygon("fill", pts)
            self:mockGlowPoly(pts, moon, 0.9)
            self:setColor(instCol)
            love.graphics.rectangle("fill", rx + 6, y + 6, 3, rh - 12, 1, 1)
        else
            self:setColor(C.SILVER, 0.14)
            love.graphics.polygon("line", pts)
        end
        local cy = y + rh * 0.5
        local label = item.label:gsub("^PLATE: ", "")
        self:menuText(label, rx + 20, cy, self.fontMed, cur and C.TEXT or C.MUTED)
        local val, lit = rootValue(self, item)
        local xr = rx + rw - 14
        if val then
            local f = self.fontMed
            local vw = f:getWidth(val)
            local vcol = lit and C.SONG or (cur and C.TEXT or C.TEXT)
            self:menuTextRight(val, xr - 12, cy, f, vcol, cur and 1 or 0.85)
            -- chevrons either side of the value
            local cl, cr = xr - 12 - vw - 10, xr - 2
            self:mockChevron(cl, cy, "LEFT", 3.2, cur and instCol or C.SILVER, cur and 1 or 0.45)
            self:mockChevron(cr, cy, "RIGHT", 3.2, cur and instCol or C.SILVER, cur and 1 or 0.45)
        elseif cur then
            self:menuTextRight("B", xr - 12, cy, self.fontSmall, C.TEXT)
            self:mockChevron(xr - 2, cy, "RIGHT", 3.2, instCol, 1)
        end
        y = y + rh + gap
    end
    Display:popClip(clip)
    -- a small mark when there is more above or below
    if scroll > 0 then self:mockChevron(X + W - 18, viewTop + 4, "UP", 3, C.SILVER, 0.7) end
    if scroll < my - viewH - 1 then self:mockChevron(X + W - 18, viewBot - 4, "DOWN", 3, C.SILVER, 0.7) end
    local item = Menu.ITEMS[Menu.row]
    footer(self, (item and item.hint or "") .. "     -     UP / DOWN  MOVE   B  CHOOSE   A  BACK")
end

function Chrome:drawMenuRoot()
    if plate(self) then return self:drawMenuRootPlate() end
    local C, col = Config.COLORS, accent()
    frame(self, "MENU", currentLabel())
    local n = #Menu.ITEMS
    local compact = n > 6                    -- one line per row; the hint goes to the footer
    local gap = compact and 4 or 6
    local rh = compact and 32 or ((n > 5) and 50 or 62)
    local top = Y + 58
    -- scroll when the rows don't fit, keeping the cursor in view
    local viewH = (Y + H - 36) - top
    local total = n * (rh + gap)
    local scroll = clamp((Menu.row - 1) * (rh + gap) + rh * 0.5 - viewH * 0.5, 0, math.max(0, total - viewH))
    top = top - math_floor(scroll)
    local Display = require("src.ui.display")
    local clip = Display:pushClip(X, Y + 56, W, viewH + 4)
    for i, item in ipairs(Menu.ITEMS) do
        local y = top + (i - 1) * (rh + gap)
        local cur = (i == Menu.row)
        local soon = false
        if cur then
            self:setColor(col, 0.16)
            love.graphics.rectangle("fill", X + 16, y, W - 32, rh, 8, 8)
            self:setColor(col)
            love.graphics.rectangle("line", X + 16, y, W - 32, rh, 8, 8)
            self:drawDiamond(X + 34, y + rh * 0.5, 5, col)
        else
            self:setColor(C.GRID)
            love.graphics.rectangle("line", X + 16, y, W - 32, rh, 8, 8)
        end
        local textCol = soon and C.MUTED or (cur and C.TEXT or C.MUTED)
        if compact then
            self:menuText(item.label, X + 52, y + rh * 0.5, self.fontMed, textCol)
        else
            self:menuText(item.label, X + 52, y + rh * 0.5 - 8, self.fontMed, textCol)
            self:menuText(item.hint, X + 52, y + rh * 0.5 + 12, self.fontTiny, soon and C.DIM or C.MUTED)
        end

        local xr = X + W - 34
        if item.id == "SONG" then
            local on = Song:isOn()
            self:menuTextRight(on and "<  ON  >" or "<  OFF  >", xr, y + rh * 0.5, self.fontMed,
                on and Config.COLORS.SONG or (cur and col or C.TEXT))
        elseif item.id == "OPT" then
            self:menuTextRight("<  " .. (self.mockOpt[item.key] or "?") .. "  >", xr, y + rh * 0.5, self.fontMed, cur and col or C.TEXT)
        elseif item.id == "LOOK" then
            self:menuTextRight("<  " .. (self.look or "CLASSIC") .. "  >", xr, y + rh * 0.5, self.fontMed, cur and col or C.TEXT)
        elseif item.id == "FONTS" then
            local name = Fonts.set
            local f = self.fontMed
            self:menuTextRight("<  " .. name .. "  >", xr, y + rh * 0.5, f, cur and col or C.TEXT)
        elseif item.id == "AUDIO_ENGINE" then
            local isWeb = (require("src.synth").backendName == "web")
            local eng = require("src.ui.display").audioEngine
            local txt = isWeb and "V2 WASM" or (eng == "NATIVE" and "V2 NATIVE" or "V1 LOVE")
            self:menuTextRight("<  " .. txt .. "  >", xr, y + rh * 0.5, self.fontMed,
                (isWeb or eng == "NATIVE") and C.MINT or (cur and col or C.TEXT))
        elseif item.id == "AUDIO_SHIM" then
            local isWeb = (require("src.synth").backendName == "web")
            local sh = isWeb and "WORKLET" or (require("src.ui.display").audioShim or "QUEUEABLE")
            self:menuTextRight("<  " .. sh .. "  >", xr, y + rh * 0.5, self.fontMed, cur and col or C.TEXT)
        elseif soon then
            local tag = "SOON"
            local tw = self.fontTiny:getWidth(tag) + 14
            self:setColor(C.DIM)
            love.graphics.rectangle("fill", xr - tw, y + rh * 0.5 - 8, tw, 16, 3, 3)
            self:menuText(tag, xr - tw + 7, y + rh * 0.5, self.fontTiny, C.TEXT)
        elseif cur then
            self:menuTextRight("B  >", xr, y + rh * 0.5, self.fontSmall, col)
        end
    end
    Display:popClip(clip)
    if compact then
        local item = Menu.ITEMS[Menu.row]
        footer(self, (item and item.hint or "") .. "     -     UP / DOWN  MOVE   B  CHOOSE   A  BACK")
    else
        footer(self, "UP / DOWN  MOVE     B  CHOOSE     A  BACK     START  CLOSE")
    end
end

local function savedLabel(t)
    if not t or t <= 0 or not (os and os.date) then return "" end
    local ok, s = pcall(os.date, "%b %d  %H:%M", t)
    return ok and s and s:upper() or ""
end

-- `text` cut to fit `w` pixels in `font`, with ".." when it was cut
function Chrome:fitText(text, font, w)
    if font:getWidth(text) <= w then return text end
    while #text > 1 and font:getWidth(text .. "..") > w do text = text:sub(1, -2) end
    return text .. ".."
end

-- The little tape deck, the big one (tapedeck.lua) pared down, in a small
-- inset frame: a faint thread per track in its instrument's colour and a
-- rounded mark for every note. Hits and held notes are the same shape and
-- height (a hit is a held note of minimum length), so they read as one set.
-- A faint line at each bar; a 2-bar loop fills the same width as a 4-bar
-- one. Bright on the row under the cursor (its frame takes the row colour),
-- dim on the others; a muted track goes grey.
Chrome.MINI_NOTE_H = 3          -- note height (px)
Chrome.MINI_HIT_W  = 4          -- a hit's width (px)
Chrome.MINI_PAD    = { 7, 4 }   -- inside the frame: left/right, top/bottom

function Chrome:drawMiniDeck(x, y, w, h, sum, active, frameCol)
    local C = Config.COLORS
    local lanes = sum.lanes or {}
    local dim = active and 1.0 or 0.5
    local px, py = self.MINI_PAD[1], self.MINI_PAD[2]

    -- the frame: a darker inset with a hairline border
    self:setColor(C.BG, active and 0.75 or 0.45)
    love.graphics.rectangle("fill", x, y, w, h, 4, 4)
    self:setColor(active and Config.shade(frameCol or C.GRID, 0.55) or C.GRID)
    love.graphics.rectangle("line", x + 0.5, y + 0.5, w - 1, h - 1, 4, 4)

    local ix, iw = x + px, w - px * 2
    local iy, ih = y + py, h - py * 2

    -- bar lines
    for b = 1, sum.bars - 1 do
        local bx = math_floor(ix + iw * b / sum.bars) + 0.5
        self:setColor(C.GRID, dim)
        love.graphics.line(bx, y + 2, bx, y + h - 2)
    end

    local nh, hw = self.MINI_NOTE_H, self.MINI_HIT_W
    local r = nh * 0.5
    local pitch = ih / 4
    for i = 1, 4 do
        local lane = lanes[i] or { notes = {} }
        local cy = math_floor(iy + (i - 0.5) * pitch + 0.5)
        local col = (lane.id and Config.INST_COLORS[lane.id]) or Config.TRACK_COLORS[i] or C.MUTED
        if lane.muted then col = C.DIM end

        self:setColor(col, 0.16 * dim)
        love.graphics.rectangle("fill", ix, cy - 0.5, iw, 1)

        self:setColor(col, dim)
        for _, n in ipairs(lane.notes) do
            local nx = ix + n[1] * iw
            local nw = math.max(hw, (n[2] - n[1]) * iw)
            nw = math.min(nw, ix + iw - nx)
            if nw > 0 then
                love.graphics.rectangle("fill", nx, cy - r, math.max(nw, nh), nh, r, r)
            end
        end
    end
end

function Chrome:drawMenuSlots()
    local C, col = Config.COLORS, accent()
    local TITLES = { GOTO = "GO TO PATTERN", COPY = "COPY PATTERN", CLEAR = "CLEAR PATTERN" }
    local HINTS = { GOTO = "B  GO THERE", COPY = "B  COPY HERE", CLEAR = "B  CLEAR" }
    frame(self, TITLES[Menu.page] or "PATTERNS", currentLabel())
    local rh, gap, top = 36, 4, Y + 52
    if plate(self) then rh, gap, top = 34, 4, Y + 58 end
    -- one page of slots at a time: the page the cursor is on
    local size = Patterns.PAGE_SIZE
    local page = math.floor((Menu.slotRow - 1) / size) + 1
    local first = (page - 1) * size
    for i = first + 1, math.min(#Patterns.SLOTS, first + size) do
        local slot = Patterns.SLOTS[i]
        local y = top + (i - first - 1) * (rh + gap)
        local cur = (i == Menu.slotRow)
        local sum = Menu.slots[slot] or { empty = true }
        local isNow = (Session.patternSlot == slot)
        local confirming = (Menu.confirm == slot)
        local rowCol = confirming and C.AMBER or col

        if plate(self) then
            local pts = self.mockChamfer(X + 22.5, y + 0.5, W - 44, rh, 5)
            if cur then
                local ic = confirming and C.AMBER or self:trackColor(require("src.looper").activeTrack)
                self:setColor(ic, 0.16)
                love.graphics.polygon("fill", pts)
                self:mockGlowPoly(pts, self.MOCK_MOON, 0.9)
            else
                self:setColor(C.SILVER, 0.12)
                love.graphics.polygon("line", pts)
            end
        elseif cur then
            self:setColor(rowCol, 0.16)
            love.graphics.rectangle("fill", X + 16, y, W - 32, rh, 6, 6)
            self:setColor(rowCol)
            love.graphics.rectangle("line", X + 16, y, W - 32, rh, 6, 6)
        end

        -- the slot's letter as a badge
        local bx, bw = X + 24, 26
        if sum.empty then
            self:setColor(C.DIM)
            love.graphics.rectangle("line", bx, y + 6, bw, rh - 12, 4, 4)
            self:menuText(slot, bx + (bw - self.fontMed:getWidth(slot)) * 0.5, y + rh * 0.5, self.fontMed, C.MUTED)
        else
            self:setColor(cur and rowCol or C.MUTED)
            love.graphics.rectangle("fill", bx, y + 6, bw, rh - 12, 4, 4)
            self:menuText(slot, bx + (bw - self.fontMed:getWidth(slot)) * 0.5, y + rh * 0.5, self.fontMed, C.BG)
        end

        local tx, cy = bx + bw + 14, y + rh * 0.5
        local mapX, mapW = X + 300, 236
        if sum.empty then
            self:menuText("EMPTY", tx, cy, self.fontSmall, C.DIM)
        elseif sum.broken then
            self:menuText("COULDN'T BE READ", tx, cy, self.fontSmall, C.RED)
        else
            local head = string.format("%d BPM  %s", sum.bpm, sum.key)
            self:menuText(head, tx, cy - 7, self.fontSmall, cur and C.TEXT or C.MUTED)
            self:menuText(savedLabel(sum.saved), tx + self.fontSmall:getWidth(head) + 14, cy - 7, self.fontTiny, C.DIM)
            -- the instruments, cut off before the little deck
            local names = self:fitText(table.concat(sum.instruments, " / "), self.fontTiny, mapX - 14 - tx)
            self:menuText(names, tx, cy + 8, self.fontTiny, C.MUTED)
            self:drawMiniDeck(mapX, y + 4, mapW, rh - 8, sum, cur, rowCol)
        end

        if isNow then
            local tag = "NOW"
            local xr = X + W - 28
            local tw = self.fontTiny:getWidth(tag) + 12
            self:setColor(col)
            love.graphics.rectangle("fill", xr - tw, cy - 8, tw, 16, 3, 3)
            self:menuText(tag, xr - tw + 6, cy, self.fontTiny, C.BG)
        end
    end
    footer(self, "UP / DOWN  SLOT   L1 / R1  " .. Patterns.pageLabel(page) .. "   "
        .. (HINTS[Menu.page] or "B  CHOOSE") .. "   A  BACK")
end

function Chrome:drawMenuBench()
    local C, col = Config.COLORS, accent()
    local Display = require("src.ui.display")
    local Synth   = require("src.synth")
    local diag    = Menu.benchDiag or Synth:getAudioDiagnostics()
    local res     = Menu.benchResult

    frame(self, "AUDIO BENCH", "PHASE N1 SPIKE")

    local bx, bw = X + 22, W - 44

    -- Top card: runtime engine & shim status
    local y1, h1 = Y + 60, 118
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y1, bw, h1, 6, 6)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", bx, y1, bw, h1, 6, 6)

    local engNow = (diag.engine == "native") and "V2 NATIVE"
                or (diag.engine == "silent" and "SILENT (ERR)" or "V1 LOVE")
    local engBoot = (Display.audioEngine == "NATIVE") and "V2 NATIVE" or "V1 LOVE"
    local colNow = (diag.engine == "native") and C.MINT
                or (diag.engine == "silent" and C.RED or C.TEXT)

    self:menuText("ACTIVE ENGINE", bx + 14, y1 + 20, self.fontTiny, C.MUTED)
    self:menuText(engNow, bx + 128, y1 + 20, self.fontMed, colNow)
    self:menuText("NEXT BOOT", bx + 310, y1 + 20, self.fontTiny, C.MUTED)
    self:menuText(engBoot, bx + 402, y1 + 20, self.fontMed,
        engBoot == "V2 NATIVE" and C.MINT or C.MUTED)

    self:menuText("OUTPUT SHIM", bx + 14, y1 + 48, self.fontTiny, C.MUTED)
    self:menuText((diag.shim or "none"):upper(), bx + 128, y1 + 48, self.fontSmall, C.TEXT)
    self:menuText("HOST AUDIO", bx + 310, y1 + 48, self.fontTiny, C.MUTED)
    self:menuText(self:fitText(tostring(diag.hostBackend or "n/a"), self.fontSmall, 165),
        bx + 402, y1 + 48, self.fontSmall, C.TEXT)

    self:menuText("NATIVE CORE", bx + 14, y1 + 76, self.fontTiny, C.MUTED)
    if diag.available then
        local mb = (diag.memBytes or 0) / (1024 * 1024)
        local initMs = (res and res.initMs) or diag.initMs or 0
        self:menuText(string.format("READY (%.2f MB  INIT %.0f ms)", mb, initMs), bx + 128, y1 + 76, self.fontSmall, C.MINT)
    else
        self:menuText("NOT FOUND  (libpockidsp)", bx + 128, y1 + 76, self.fontSmall, C.RED)
    end

    self:menuText("LIVE STATUS", bx + 14, y1 + 100, self.fontTiny, C.MUTED)
    local xruns = diag.xruns or 0
    local drops = diag.cmdDrops or 0
    local nans  = diag.nanResets or 0
    self:menuText(string.format("V:%d  XR:%d  DRP:%d  NAN:%d",
        diag.activeVoices or 0, xruns, drops, nans), bx + 128, y1 + 100, self.fontSmall,
        (xruns > 0 or drops > 0 or nans > 0) and C.RED or C.MINT)
    self:menuTextRight(string.format("JIT: %s  (%s)", diag.jitStatus or "?", diag.platform or "?"),
        bx + bw - 14, y1 + 100, self.fontTiny, C.MUTED)

    -- Bottom card: worst-case 24-voice + 4x FX benchmark result
    local y2, h2 = y1 + h1 + 12, 186
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y2, bw, h2, 6, 6)
    self:setColor(res and res.ok and (res.pass and C.MINT or C.RED) or C.GRID)
    love.graphics.rectangle("line", bx, y2, bw, h2, 6, 6)

    local isHeavy = (res and res.scene == "heavy") or (Menu.benchScene == "heavy")
    local sceneTitle = isHeavy
        and "HEAVY BENCH: 24v (JUST/NEURO/GONG/SHEPARD) + PUNCH/CHORUS/FLANGE/SPACE"
        or  "TYPICAL BENCH: 24 UNISON VOICES + ALL 10 FX + PUMP + LIMITER"
    self:menuText(sceneTitle, bx + 14, y2 + 20, self.fontTiny, isHeavy and C.AMBER or C.SILVER)

    if res and res.ok then
        local gatePct = res.gatePct or (isHeavy and 50.0 or 35.0)
        local passCol = res.pass and C.MINT or C.RED
        self:menuText(string.format("CPU: %.1f%% OF 1 CORE", res.cpuPct), bx + 14, y2 + 54, self.fontLarge, passCol)
        local tag = res.pass and string.format("PASS  (< %.0f%% GATE)", gatePct)
                              or string.format("FAIL  (>= %.0f%% GATE)", gatePct)
        self:menuTextRight(tag, bx + bw - 14, y2 + 54, self.fontMed, passCol)

        -- CPU load bar with gate marker (35% typical / 50% heavy)
        local barX, barY, barW, barH = bx + 14, y2 + 80, bw - 28, 14
        self:setColor(C.BG)
        love.graphics.rectangle("fill", barX, barY, barW, barH, 3, 3)
        local fillW = clamp(res.cpuPct / 100.0, 0.0, 1.0) * barW
        self:setColor(passCol, 0.85)
        love.graphics.rectangle("fill", barX, barY, fillW, barH, 3, 3)
        local gateX = math_floor(barX + barW * (gatePct / 100.0)) + 0.5
        self:setColor(C.AMBER)
        love.graphics.line(gateX, barY - 3, gateX, barY + barH + 3)
        self:menuText(string.format("%.0f%%", gatePct), gateX + 4, barY + barH + 10, self.fontTiny, C.AMBER)

        local blockMs = (res.blockFrames or 256) * 1000.0 / (Config.SAMPLE_RATE or 44100)
        self:menuText(string.format("RENDER: %.1f ms/s (%.1fx RT)   IDLE: %.2f ms/s",
            res.renderMs, res.xRealtime or 0, res.idleMs or 0), bx + 14, y2 + 124, self.fontSmall, C.TEXT)
        self:menuText(string.format("BLOCK: %df (%.2f ms)   VOICES: %d   NAN RST: %d",
            res.blockFrames or 256, blockMs, res.activeVoices or 0, res.nanResets or 0), bx + 14, y2 + 148, self.fontSmall, C.MUTED)
        self:menuText(string.format("PEAKS: L %.2f  R %.2f   SILENT TAIL: %.2f ms/s (%s)",
            res.peakL or 0, res.peakR or 0, res.silentMs or 0,
            res.denormalOk ~= false and "OK" or "SLOW"),
            bx + 14, y2 + 168, self.fontTiny, res.denormalOk ~= false and C.MUTED or C.RED)
    else
        self:menuText("NATIVE DSP LIBRARY NOT LOADED", bx + 14, y2 + 64, self.fontMed, C.RED)
        self:menuText("COPY libpockidsp.so INTO libs/ NEXT TO Pockimusi.love",
            bx + 14, y2 + 96, self.fontSmall, C.MUTED)
        if diag.lastError then
            self:menuText("ERR: " .. self:fitText(tostring(diag.lastError), self.fontTiny, bw - 48),
                bx + 14, y2 + 124, self.fontTiny, C.AMBER)
        end
    end

    footer(self, "B  TYPICAL     Y  HEAVY     L1/R1  BLOCK     X  TAP     A  BACK")
end

function Chrome:drawMenuExport()
    local C, col = Config.COLORS, accent()
    local WavExport = require("src.synth.wav_export")
    local info = Menu.exportInfo or WavExport.describeSnapshot()
    local job  = Menu.exportJob
    local running = job and job:isRunning()
    local modeDef = WavExport.MODES[Menu.exportModeIdx] or WavExport.MODES[1]
    local bitDepth = WavExport.BIT_DEPTHS[Menu.exportBitIdx] or 16
    local instCol = plate(self) and self:trackColor(require("src.looper").activeTrack) or col

    frame(self, "EXPORT LOOP WAV", currentLabel())

    local bx, bw = X + 22, W - 44

    -- Top card: pattern / loop summary
    local y1, h1 = Y + 60, 74
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y1, bw, h1, 6, 6)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", bx, y1, bw, h1, 6, 6)

    local slotName = info.slot and ("PATTERN " .. info.slot) or "CURRENT LOOP"
    local barsTag = info.laneDriven
        and string.format("%d BARS (CHORD LANE)", info.exportBars)
        or string.format("%d BARS", info.exportBars)
    self:menuText(slotName, bx + 14, y1 + 22, self.fontMed, C.TEXT)
    self:menuTextRight(string.format("%d BPM   %s   %.2fs", info.bpm, barsTag, info.durationSec),
        bx + bw - 14, y1 + 22, self.fontSmall, C.SILVER)

    local Synth = require("src.synth")
    local liveIsV1 = (Synth.backendName == "love")
    if info.totalNotes > 0 then
        self:menuText(string.format("%d ACTIVE TRACK%s   %d NOTE%s",
            info.activeTracks, info.activeTracks == 1 and "" or "S",
            info.totalNotes, info.totalNotes == 1 and "" or "S"),
            bx + 14, y1 + 50, self.fontSmall, C.MINT)
    else
        self:menuText("NO NOTES RECORDED YET (WILL EXPORT SILENCE)",
            bx + 14, y1 + 50, self.fontSmall, C.AMBER)
    end
    self:menuTextRight("RENDERED WITH AUDIO ENGINE V2",
        bx + bw - 14, y1 + 50, self.fontTiny, liveIsV1 and C.AMBER or C.MINT)

    -- Middle option rows: MODE and BIT DEPTH
    local rows = {
        { label = "EXPORT MODE", value = modeDef.label, hint = modeDef.desc },
        { label = "BIT DEPTH",   value = bitDepth .. "-BIT PCM",
          hint = (bitDepth == 24) and "STUDIO 24-BIT INTEGER PCM (LARGER FILE)" or "STANDARD 16-BIT CD-QUALITY PCM" },
    }
    local oy, oh, ogap = y1 + h1 + 12, 34, 6
    for i, r in ipairs(rows) do
        local ry = oy + (i - 1) * (oh + ogap)
        local cur = (not running) and (Menu.exportRow == i)
        if plate(self) then
            local pts = self.mockChamfer(bx + 0.5, ry + 0.5, bw, oh, 5)
            if cur then
                self:setColor(instCol, 0.16)
                love.graphics.polygon("fill", pts)
                self:mockGlowPoly(pts, self.MOCK_MOON, 0.9)
                self:setColor(instCol)
                love.graphics.rectangle("fill", bx + 6, ry + 7, 3, oh - 14, 1, 1)
            else
                self:setColor(C.SILVER, 0.14)
                love.graphics.polygon("line", pts)
            end
        else
            if cur then
                self:setColor(col, 0.16)
                love.graphics.rectangle("fill", bx, ry, bw, oh, 6, 6)
                self:setColor(col)
                love.graphics.rectangle("line", bx, ry, bw, oh, 6, 6)
            else
                self:setColor(C.GRID)
                love.graphics.rectangle("line", bx, ry, bw, oh, 6, 6)
            end
        end
        local cy = ry + oh * 0.5
        self:menuText(r.label, bx + 18, cy, self.fontMed, cur and C.TEXT or C.MUTED)
        local valTxt = "<  " .. r.value .. "  >"
        self:menuTextRight(valTxt, bx + bw - 16, cy, self.fontMed,
            cur and instCol or (running and C.DIM or C.TEXT))
    end
    local activeRow = rows[Menu.exportRow] or rows[1]
    self:menuText(activeRow.hint, bx + 6, oy + 2 * (oh + ogap) + 8, self.fontTiny, C.MUTED)

    -- Bottom status / progress / result card
    local y3, h3 = oy + 2 * (oh + ogap) + 24, 126
    local borderCol = C.GRID
    if not Menu.exportAvail or (job and job.state == "error") then
        borderCol = C.RED
    elseif running then
        borderCol = instCol
    elseif job and job.state == "done" then
        borderCol = C.MINT
    end
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y3, bw, h3, 6, 6)
    self:setColor(borderCol)
    love.graphics.rectangle("line", bx, y3, bw, h3, 6, 6)

    if not Menu.exportAvail then
        if Synth.backendName == "web" then
            self:menuText("OFFLINE WAV EXPORT - DESKTOP / MOBILE APP", bx + 14, y3 + 34, self.fontMed, C.AMBER)
            self:menuText("DOWNLOAD THE NATIVE APP FOR 16/24-BIT OFFLINE .WAV EXPORT",
                bx + 14, y3 + 64, self.fontSmall, C.MUTED)
        else
            self:menuText("NATIVE DSP LIBRARY NOT FOUND", bx + 14, y3 + 34, self.fontMed, C.RED)
            self:menuText("OFFLINE WAV EXPORT USES THE V2 NATIVE CORE (libpockidsp)",
                bx + 14, y3 + 64, self.fontSmall, C.MUTED)
            if Menu.exportAvailErr then
                self:menuText("ERR: " .. self:fitText(tostring(Menu.exportAvailErr), self.fontTiny, bw - 48),
                    bx + 14, y3 + 94, self.fontTiny, C.AMBER)
            end
        end
    elseif running then
        local pct = math_floor(clamp(job.progress or 0, 0, 1) * 100 + 0.5)
        self:menuText(string.format("EXPORTING %d%%...", pct), bx + 14, y3 + 28, self.fontLarge, instCol)
        self:menuTextRight(job.phase or "RENDERING", bx + bw - 14, y3 + 28, self.fontSmall, C.SILVER)

        local barX, barY, barW, barH = bx + 14, y3 + 58, bw - 28, 18
        self:setColor(C.BG)
        love.graphics.rectangle("fill", barX, barY, barW, barH, 4, 4)
        local fillW = clamp(job.progress or 0, 0, 1) * barW
        if fillW > 0 then
            self:setColor(instCol, 0.9)
            love.graphics.rectangle("fill", barX, barY, fillW, barH, 4, 4)
        end
        self:setColor(C.GRID)
        love.graphics.rectangle("line", barX, barY, barW, barH, 4, 4)

        self:menuText("RENDERING IN ISOLATED ENGINE - LIVE AUDIO UNINTERRUPTED",
            bx + 14, y3 + 98, self.fontTiny, C.MUTED)
    elseif job and job.state == "done" then
        local kb = (job.bytes or 0) / 1024
        self:menuText("EXPORTED!", bx + 14, y3 + 22, self.fontLarge, C.MINT)
        self:menuTextRight(string.format("%.1f KB   %.2fs   (%.2fs RENDER)",
            kb, job.durationSec or 0, job.elapsedSec or 0),
            bx + bw - 14, y3 + 22, self.fontSmall, C.SILVER)

        self:menuText("FILE: " .. self:fitText(tostring(job.relPath or ""), self.fontSmall, bw - 82),
            bx + 14, y3 + 54, self.fontSmall, C.TEXT)
        local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
            and love.filesystem.getSaveDirectory() or ""
        if #saveDir > 0 then
            self:menuText("DIR:  " .. self:fitText(saveDir .. "/" .. WavExport.EXPORT_DIR, self.fontTiny, bw - 82),
                bx + 14, y3 + 78, self.fontTiny, C.MUTED)
        end
        local pkText = (job.peak and job.peak > 1e-6)
            and string.format("PEAK %.1f dBFS", job.peakDb or -120)
            or "SILENT"
        self:menuText(string.format("%s   %d FRAMES   44.1 KHZ  %d-BIT",
            pkText, job.frames or 0, job.bitDepth or 16),
            bx + 14, y3 + 104, self.fontTiny, C.MINT)
        if job.pathCopied then
            self:menuTextRight("PATH COPIED", bx + bw - 14, y3 + 104, self.fontTiny, C.MINT)
        end
    elseif job and job.state == "error" then
        self:menuText("EXPORT FAILED", bx + 14, y3 + 34, self.fontMed, C.RED)
        self:menuText(self:fitText(tostring(job.err or "UNKNOWN ERROR"), self.fontSmall, bw - 28),
            bx + 14, y3 + 68, self.fontSmall, C.AMBER)
    else
        self:menuText("READY TO EXPORT", bx + 14, y3 + 22, self.fontMed, C.TEXT)
        self:menuTextRight(string.format("44.1 KHZ  %d-BIT  STEREO", bitDepth),
            bx + bw - 14, y3 + 22, self.fontTiny, C.MUTED)
        self:menuText("PRESS B TO RENDER A 44.1 KHZ STEREO .WAV OF THIS LOOP",
            bx + 14, y3 + 50, self.fontSmall, C.SILVER)
        if liveIsV1 then
            self:menuText("LIVE ENGINE IS V1 LOVE - FILE IS RENDERED WITH AUDIO ENGINE V2",
                bx + 14, y3 + 74, self.fontTiny, C.AMBER)
        end
        local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
            and love.filesystem.getSaveDirectory() or ""
        local dest = (#saveDir > 0) and (saveDir .. "/" .. WavExport.EXPORT_DIR) or WavExport.EXPORT_DIR
        self:menuText("SAVES TO: " .. self:fitText(dest, self.fontTiny, bw - 100),
            bx + 14, y3 + 100, self.fontTiny, C.MUTED)
    end

    if running then
        footer(self, "A  CANCEL EXPORT     START  CANCEL & CLOSE")
    else
        footer(self, "UP / DOWN  OPTION     LEFT / RIGHT  CHANGE     B  EXPORT WAV     A  BACK")
    end
end

function Chrome:drawMenu()
    if not Menu.open then return end
    if Menu.page == "ROOT" then
        self:drawMenuRoot()
    elseif Menu.page == "BENCH" then
        self:drawMenuBench()
    elseif Menu.page == "EXPORT" then
        self:drawMenuExport()
    elseif Menu.page == "SOUND_CHECK" then
        self:drawSoundCheck()
    else
        self:drawMenuSlots()
    end
end

end
