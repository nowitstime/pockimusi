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
local Display  = require("src.ui.display")
local Song     = require("src.song")

local clamp      = Config.clamp
local math_floor = math.floor

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422          -- the area under the top bar
local SLIDE_DIST = 432                       -- distance from Y=52 to just off the bottom (484)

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

local function plateFrame(self, title, right)
    local C = Config.COLORS
    local Looper = require("src.looper")
    local Instruments = require("src.instruments")
    local def = Instruments:getTrackInstrument(Looper.activeTrack)
    local instCol = self:trackColor(Looper.activeTrack)
    local sliding = (self._menuDy or 0) > 0
    local holdFrac = self._menuHoldFrac or 0
    self:setColor(C.BG)
    love.graphics.rectangle("fill", X - 2, Y - 2, W + 4, H + 8)
    if sliding then
        -- While sliding up/down, keep the header crisp and zero-alloc (skip
        -- uncached per-frame moon line-art rebuilds) and match settled header tone
        self:setColor(Config.shade(instCol, 0.06))
        love.graphics.rectangle("fill", X, Y, W, 52)
    else
        self:drawModeStage(def, instCol, 102, 188, 538, 188)
        self:setColor(C.BG, 0.55)
        love.graphics.rectangle("fill", X, Y, W, H)
    end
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
    if holdFrac > 0 then
        self:fillStar(X + 26, Y + 25, 5.5 + holdFrac * 2.5, 8, 0.32, 0, C.SILVER)
        self:setColor(Config.COLORS.PANEL_HI)
        love.graphics.circle("fill", X + 26, Y + 25, 1.6)
    else
        self:mockGlyph("MENU", X + 26, Y + 25, C.SILVER)
    end
    -- spaced lettering reads well on a short title only
    local spaced = (#title <= 8) and title:gsub(".", "%0 "):sub(1, -2) or title
    self:menuText(spaced, X + 42, Y + 25, self.fontLarge, C.TEXT)
    if holdFrac > 0 then
        self:menuTextRight("HOLD TO OPEN", X + W - 20, Y + 25, self.fontSmall, C.SILVER, 0.65 + 0.35 * holdFrac)
        -- Moonlight pull-up progress bar sweeping outward from the center along the header seam
        local bx0, bw = X + 18, W - 36
        local by = Y + 48
        self:setColor(C.SILVER, 0.18)
        love.graphics.rectangle("fill", bx0, by, bw, 2, 1, 1)
        local half = (bw * 0.5) * holdFrac
        local cx = X + W * 0.5
        if half > 1 then
            self:setColor(instCol, 0.35)
            love.graphics.rectangle("fill", cx - half, by - 1, half * 2, 4, 2, 2)
            self:setColor(self.MOCK_MOON, 0.95)
            love.graphics.rectangle("fill", cx - half, by, half * 2, 2, 1, 1)
            self:drawDiamond(cx - half, by + 1, 2.2, self.MOCK_MOON)
            self:drawDiamond(cx + half, by + 1, 2.2, self.MOCK_MOON)
        end
        self:drawStarGlint(cx, by + 1, 3 + holdFrac * 4.5, self.MOCK_MOON, 0.6 + 0.4 * holdFrac)
    elseif right then
        self:menuTextRight(right, X + W - 20, Y + 25, self.fontSmall, C.MUTED)
    end
end

local frame = plateFrame

-- The bottom line: the latest message, or what the buttons do
local function footer(self, hints, msg, timer)
    local C = Config.COLORS
    local cy = Y + H - 20
    local showMsg = (msg ~= nil) and msg or Menu.message
    local showTimer = (msg ~= nil) and (timer or 1.0) or Menu.messageTimer
    self:setColor(C.SILVER, 0.18)
    love.graphics.line(X + 20, cy - 13, X + W - 20, cy - 13)
    if showMsg then
        local a = clamp((showTimer or 1.0) / 0.3, 0.0, 1.0)
        local rise = 0
        if msg == nil and self:motionOn() then       -- a new message comes up into its line
            local e = self.easeOut((Menu.MESSAGE_TIME - Menu.messageTimer) / self.MOVE_TIME)
            a, rise = a * (0.2 + 0.8 * e), math_floor((1 - e) * 8 + 0.5)
        end
        self:menuText(showMsg, X + 22, cy + rise, self.fontSmall, C.TEXT, a)
    else
        self:menuText(hints, X + 22, cy, self.fontTiny, C.MUTED)
    end
end

-- The pattern rows and lists have no save button, so their bottom line opens by
-- saying that nothing needs one. Left out while saves are failing.
local AUTOSAVE_NOTE = "AUTOSAVED - EVERY CHANGE IS KEPT     "
local AUTOSAVE_ROWS = { GOTO = true, COPY = true, CLEAR = true }

local function withAutosaveNote(hints)
    if require("src.autosave").failed then return hints end
    return AUTOSAVE_NOTE .. hints
end

function Chrome:drawMenuFrame(title, right)
    return frame(self, title, right)
end

function Chrome:drawMenuFooter(hints, msg, timer)
    return footer(self, hints, msg, timer)
end

function Chrome:menuCurrentLabel()
    return Session.patternSlot and ("NOW: PATTERN " .. Session.patternSlot) or "NOW: NO SLOT - GO TO ONE"
end

-- Section headings for the root menu and Testing submenu
local ROOT_SECTIONS = {
    GOTO = "PATTERNS", COPY = "PATTERNS", CLEAR = "PATTERNS", EXPORT_WAV = "PATTERNS",
    SONG = "PERFORM",
    FONTS = "DISPLAY", MOTION = "DISPLAY", BOOT = "DISPLAY", STATS = "DISPLAY",
    HELP = "APP", MY_STATS = "APP", TESTING = "APP", QUIT = "APP",
}

local TEST_SECTIONS = {
    ORNAMENT = "STYLE", PAGES = "STYLE", DRUMS = "STYLE", TRACKMOVE = "STYLE", BOOT_PREVIEW = "STYLE",
    LANES = "TAPE DECK", ROWS = "TAPE DECK", INK = "TAPE DECK", BEND = "TAPE DECK", LIFE = "TAPE DECK",
    HINTS = "ONBOARDING", LAYOUT = "ONBOARDING", FILL = "ONBOARDING", DOOR = "ONBOARDING",
    TOASTS = "ONBOARDING", TRACKC = "ONBOARDING", TOPBAR = "ONBOARDING",
    STAR = "ONBOARDING", LINE = "ONBOARDING", CLOCKHINT = "ONBOARDING", UNDOHINT = "ONBOARDING",
    CHVIEW = "TRACK C", CHX = "TRACK C", CHSTARS = "TRACK C", CHFIT = "TRACK C", CHDPAD = "TRACK C",
    CACHE = "PERFORMANCE", PERF_BENCH = "PERFORMANCE", MSAA = "PERFORMANCE",
    AUDIO_BENCH = "AUDIO", SOUND_CHECK = "AUDIO", AUDIO_ENGINE = "AUDIO", AUDIO_SHIM = "AUDIO",
}

local function rootValue(self, item)
    if item.id == "SONG" then return Song:isOn() and "ON" or "OFF", Song:isOn() end
    if item.id == "FONTS" then return Fonts.set end
    if item.id == "OPT" then return self.mockOpt[item.key] or "?" end
    if item.id == "MSAA" then
        local v = require("src.prefs").readHand("msaa")
        if not v then return "AUTO" end
        return v == "0" and "OFF" or (v .. "X")
    end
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

local function drawMenuList(self, title, right, items, activeRow, sections)
    local C = Config.COLORS
    local Looper = require("src.looper")
    local instCol = self:trackColor(Looper.activeTrack)
    local moon = self.MOCK_MOON
    frame(self, title, right)
    local rh, gap = 25, 4
    -- measure first, so the list can scroll to keep the cursor in view
    local viewTop, viewBot = Y + 58, Y + H - 36
    local my, curY, lastS = 0, 0, nil
    for i, item in ipairs(items) do
        local sec = sections[item.key or ""] or sections[item.id] or ""
        if sec ~= lastS then my = my + (sec ~= "" and 15 or 0); lastS = sec end
        if i == activeRow then curY = my end
        my = my + rh + gap
    end
    local viewH = viewBot - viewTop
    local scroll = clamp(curY + rh * 0.5 - viewH * 0.5, 0, math.max(0, my - viewH))
    local clip = Display:pushClip(X, viewTop - 2 + (self._menuDy or 0), W, viewH + 4)
    scroll = self:glide("menuScroll" .. title, scroll)
    local y = viewTop + 2 - math_floor(scroll)
    local lastSec
    for i, item in ipairs(items) do
        local sec = sections[item.key or ""] or sections[item.id] or ""
        if sec ~= lastSec and sec ~= "" then
            love.graphics.setFont(self.fontTiny)
            local sw = self.fontTiny:getWidth(sec)
            self:setColor(C.SILVER, 0.7)
            love.graphics.print(sec, X + 30, y)
            self:setColor(C.SILVER, 0.16)
            love.graphics.line(X + 36 + sw, y + 6, X + W - 30, y + 6)
            y = y + 15
        end
        lastSec = sec
        local cur = (i == activeRow)
        local rx, rw = X + 22, W - 44
        local pts = self.mockChamfer(rx + 0.5, y + 0.5, rw, rh, 5)
        if cur then
            -- the highlight glides over the list, which may be scrolling too
            local gy = self:glide("menuRow" .. title, y + scroll) - scroll
            pts = self.mockChamfer(rx + 0.5, gy + 0.5, rw, rh, 5)
            self:setColor(instCol, 0.16)
            love.graphics.polygon("fill", pts)
            self:mockGlowPoly(pts, moon, 0.9)
            self:setColor(instCol)
            love.graphics.rectangle("fill", rx + 6, gy + 6, 3, rh - 12, 1, 1)
        else
            self:setColor(C.SILVER, 0.14)
            love.graphics.polygon("line", pts)
        end
        local cy = y + rh * 0.5
        self:menuText(item.label, rx + 20, cy, self.fontMed, cur and C.TEXT or C.MUTED)
        local val, lit = rootValue(self, item)
        local xr = rx + rw - 14
        if val then
            local f = self.fontMed
            local vw = f:getWidth(val)
            local vcol = lit and C.SONG or C.TEXT
            self:menuTextRight(val, xr - 12, cy, f, vcol, cur and 1 or 0.85)
            local cl, cr = xr - 12 - vw - 10, xr - 2
            self:mockChevron(cl, cy, "LEFT", 3.2, cur and instCol or C.SILVER, cur and 1 or 0.45)
            self:mockChevron(cr, cy, "RIGHT", 3.2, cur and instCol or C.SILVER, cur and 1 or 0.45)
        elseif cur then
            -- what B does here (was a bare "B")
            local verb = (item.id == "QUIT" and "EXIT") or (item.id == "BOOT_PREVIEW" and "PLAY") or "OPEN"
            self:menuTextRight(verb, xr - 12, cy, self.fontSmall, C.TEXT)
            self:mockChevron(xr - 2, cy, "RIGHT", 3.2, instCol, 1)
        end
        y = y + rh + gap
    end
    Display:popClip(clip)
    if scroll > 0 then self:mockChevron(X + W - 18, viewTop + 4, "UP", 3, C.SILVER, 0.7) end
    if scroll < my - viewH - 1 then self:mockChevron(X + W - 18, viewBot - 4, "DOWN", 3, C.SILVER, 0.7) end
    local item = items[activeRow]
    local hints = (item and item.hint or "") .. "     -     UP / DOWN  MOVE   B  CHOOSE   A  BACK"
    if item and AUTOSAVE_ROWS[item.id] then hints = withAutosaveNote(hints) end
    footer(self, hints)
end

-- A list page of its own (MENU -> HELP)
function Chrome:drawMenuListPage(title, right, items, activeRow, sections)
    return drawMenuList(self, title, right, items, activeRow, sections or {})
end

function Chrome:drawMenuRoot(preview)
    drawMenuList(self, "MENU", self:menuCurrentLabel(), Menu.ITEMS, preview and 1 or Menu.row, ROOT_SECTIONS)
end

function Chrome:drawMenuTesting()
    drawMenuList(self, "TESTING", "DEV & STYLE TESTS", Menu.TEST_ITEMS, Menu.testRow, TEST_SECTIONS)
end

local function savedLabel(t)
    if not t or t <= 0 or not (os and os.date) then return "" end
    local ok, s = pcall(os.date, "%b %d  %H:%M", t)
    return ok and s and s:upper() or ""
end

-- `text` cut to fit `w` pixels in `font`, with ".." when it was cut.
-- Steps back over UTF-8 continuation bytes (0x80..0xBF) so multi-byte glyphs
-- like middle-dot `·` are never split mid-character.
function Chrome:fitText(text, font, w)
    if font:getWidth(text) <= w then return text end
    local i = #text
    while i > 0 do
        while i > 0 do
            local b = text:byte(i + 1)
            if b and b >= 0x80 and b <= 0xBF then
                i = i - 1
            else
                break
            end
        end
        if i == 0 or font:getWidth(text:sub(1, i) .. "..") <= w then break end
        i = i - 1
    end
    return (i > 0 and text:sub(1, i) or "") .. ".."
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
    frame(self, TITLES[Menu.page] or "PATTERNS", self:menuCurrentLabel())
    local rh, gap, top = 34, 4, Y + 58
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

        local pts = self.mockChamfer(X + 22.5, y + 0.5, W - 44, rh, 5)
        if cur then
            pts = self.mockChamfer(X + 22.5, self:glide("slotRow", y) + 0.5, W - 44, rh, 5)
            local ic = confirming and C.AMBER or self:trackColor(require("src.looper").activeTrack)
            self:setColor(ic, 0.16)
            love.graphics.polygon("fill", pts)
            self:mockGlowPoly(pts, self.MOCK_MOON, 0.9)
        else
            self:setColor(C.SILVER, 0.12)
            love.graphics.polygon("line", pts)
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
            local sl = sum.savedLabel or savedLabel(sum.saved)
            self:menuText(sl, tx + self.fontSmall:getWidth(head) + 14, cy - 7, self.fontTiny, C.DIM)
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
    footer(self, withAutosaveNote("UP / DOWN  SLOT   L1 / R1  " .. Patterns.pageLabel(page) .. "   "
        .. (HINTS[Menu.page] or "B  CHOOSE") .. "   A  BACK"))
end

function Chrome:drawMenu()
    local slide = self.menuSlide
    if slide == nil then slide = Menu.open and 1 or 0 end
    if Menu.open and slide <= 0.002 and self.menuState ~= "OPEN" then slide = 1 end
    if slide <= 0.002 and not Menu.open then return end

    local dy = math_floor((1 - slide) * SLIDE_DIST + 0.5)
    if dy < 1 then dy = 0 end

    -- Dim the stage smoothly underneath as the menu rises or tucks away
    if slide < 0.999 then
        self:setColor(Config.COLORS.BG, clamp(slide, 0, 1) * 0.68)
        love.graphics.rectangle("fill", 0, 50, 640, 430)
    end

    local outerClip
    if dy > 0 then
        outerClip = Display:pushClip(0, 50, 640, 430)
        love.graphics.push()
        love.graphics.translate(0, dy)
    end
    self._menuDy = dy
    self._menuHoldFrac = (not Menu.open and self.menuState == "HOLD") and (self.menuHoldFrac or 0) or 0

    self:drawMenuPage()
    -- a page of the menu that just opened: it slides in over the old one,
    -- inside the frame
    local e, f = self:fxAge("menuPage")
    if e and dy == 0 then
        local k = self.easeOut(e)
        local x, y, w, h = X + 19, Y + 46, W - 38, H - 82
        local dx = math_floor(f.dir * 28 * (1 - k) + 0.5)
        local clip = Display:pushClip(x, y, w, h)
        self:setColor(Config.COLORS.PANEL)
        love.graphics.rectangle("fill", x, y, w, h)
        love.graphics.push()
        love.graphics.translate(dx, 0)
        Display.translateX = dx
        self:drawMenuPage()
        Display.translateX = 0
        love.graphics.pop()
        self:drawOld(x, y, w, h, 1 - self.easeInOut(e * 1.6), -f.dir * 28 * k, 0)
        Display:popClip(clip)
    end

    self._menuDy = 0
    self._menuHoldFrac = 0
    if dy > 0 then
        love.graphics.pop()
        Display:popClip(outerClip)
    end
end

function Chrome:drawMenuPage()
    local showPage = (Menu.open or self.menuWasOpen) and Menu.page or "ROOT"
    if not Menu.open and not self.menuWasOpen then
        self:drawMenuRoot(true)
    elseif showPage == "ROOT" then
        self:drawMenuRoot()
    elseif showPage == "TESTING" then
        self:drawMenuTesting()
    elseif showPage == "BENCH" then
        self:drawMenuBench()
    elseif showPage == "EXPORT" then
        self:drawMenuExport()
    elseif showPage == "SOUND_CHECK" then
        local SC = package.loaded["src.soundcheck"]
        if SC and (SC.active or (not Menu.open and self.menuWasOpen and SC.groups and #SC.groups > 0)) then
            self:drawSoundCheck()
        else
            self:drawMenuRoot()
        end
    elseif showPage == "MY_STATS" then
        self:drawMenuStats()
    elseif showPage == "HELP" then
        self:drawMenuHelp()
    elseif showPage == "CONTROLS" then
        self:drawHelpControls()
    elseif showPage == "FOUND" then
        self:drawHelpFound()
    else
        self:drawMenuSlots()
    end
end

end
