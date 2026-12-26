-- ============================================================================
-- src/ui/chrome/modeplate.lua — Settings-page ("PLATE") chrome & UI options
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- Renders the chamfered, moonlit settings plates (Track, Transport, Mix,
-- Live FX, Erase, New, Menu) with STAR D-pad, REVEAL labels, and CLEAN plate
-- emblems, and owns the active UI/testing option registry + 1/2/3 quick-cycle.
-- ============================================================================

local Config      = require("src.config")
local Input       = require("src.input")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Display     = require("src.ui.display")
local Prefs       = require("src.prefs")

local math_floor = math.floor
local math_sin   = math.sin
local math_cos   = math.cos
local math_pi    = math.pi
local clamp      = Config.clamp

return function(Chrome)

-- Surviving user preferences & testing switches (saved in display.txt)
Chrome.MOCK_OPTS = {
    -- User preferences (Main Menu -> DISPLAY)
    MOTION   = { "OFF", "ON" },
    BOOT     = { "OFF", "ON" },
    STATS    = { "OFF", "ON", "FULL" },
    -- Testing: keep still panels as pictures (src/ui/panelcache.lua); OFF to compare
    CACHE    = { "ON", "OFF" },
    -- Testing submenu -> STYLE
    ORNAMENT = { "OFF", "CORNERS", "CARTOUCHE", "FULL" },
    PAGES    = { "MOON", "TINT", "COLOUR" },
    DRUMS    = { "RED", "CORAL", "EMBER", "LIME" },
    -- Testing submenu -> TAPE DECK
    LANES    = { "EVEN", "SOFT", "FOCUS" },
    ROWS     = { "CENTRE", "BUTTON" },
    INK      = { "STAR-RIBBON", "STAR-THREAD" },
    BEND     = { "TICKS", "CARET", "DOT", "LINE" },
    LIFE     = { "OFF", "ON", "RING", "GLOW" },
    -- Testing submenu -> ONBOARDING
    HINTS    = { "CLASSIC", "CAPSULE", "TAGGED", "SPLIT", "UNIFIED", "CALM" },
    LAYOUT   = { "CLASSIC", "CORNERS" },
    -- CORNERS tests (2026-12-03): a held key's cap fills; the tempo block as
    -- the Clock's door; the corners show what toasts repeated; track C's mark
    FILL     = { "OFF", "ON" },
    DOOR     = { "OFF", "HOLD", "ON" },
    TOASTS   = { "ALL", "QUIET" },
    TRACKC   = { "LETTER", "TRIAD" },
    -- the top bar's middle, less and less of it (2026-12-03); PULSE's star,
    -- the line under it, and the floor's idle Clock hint (2026-12-04)
    TOPBAR   = { "FULL", "NO-CHORD", "PULSE", "BARE" },
    STAR     = { "ONE", "BEAT" },
    LINE     = { "ON", "OFF" },
    CLOCKHINT = { "IDLE", "OFF" },
    -- the floor says how to undo a take for a few seconds after it (2026-12-04)
    UNDOHINT = { "TAKE", "OFF" },
    -- track C's page, round 9 (2026-12-06): the lane as a ring or a grid,
    -- LIST: the STAMP page first (X: CUSTOM); the lane's path and fit glow on the compass
    CHVIEW   = { "ORBIT", "GRID", "CLASSIC" },
    CHX      = { "LIST", "WHEEL" },
    CHSTARS  = { "ON", "OFF" },
    CHFIT    = { "ON", "OFF" },
    CHDPAD   = { "NAMES", "NUMERALS" },
}

Chrome.MOCK_OPT_ORDER = {
    "MOTION", "BOOT", "STATS", "CACHE",
    "ORNAMENT", "PAGES", "DRUMS",
    "LANES", "ROWS", "INK", "BEND", "LIFE",
    "HINTS", "LAYOUT", "FILL", "DOOR", "TOASTS", "TRACKC", "TOPBAR",
    "STAR", "LINE", "CLOCKHINT", "UNDOHINT",
    "CHVIEW", "CHX", "CHSTARS", "CHFIT", "CHDPAD",
}

Chrome.mockOpt = {
    MOTION = "ON", BOOT = "ON", STATS = "OFF", CACHE = "ON",
    ORNAMENT = "FULL", PAGES = "MOON", DRUMS = "CORAL",
    LANES = "EVEN", ROWS = "BUTTON", INK = "STAR-RIBBON", BEND = "LINE", LIFE = "ON",
    -- CORNERS since 2026-12-03 (a display.txt from before then keeps no
    -- layout: src/prefs.lua)
    HINTS = "CLASSIC", LAYOUT = "CORNERS",
    FILL = "ON", DOOR = "HOLD", TOASTS = "QUIET", TRACKC = "LETTER",
    -- the one-line top bar since 2026-12-04 (src/prefs.lua drops an older
    -- file's topbar= and door= once)
    TOPBAR = "PULSE", STAR = "ONE", LINE = "ON", CLOCKHINT = "IDLE",
    UNDOHINT = "TAKE",
    CHVIEW = "ORBIT", CHX = "LIST", CHSTARS = "ON", CHFIT = "ON", CHDPAD = "NAMES",
}

-- On the handheld (its launcher exports POCKIMUSI_UP0) the boot screen starts
-- off: 6.4 s of animation is longer than the whole boot before it. MENU ->
-- BOOT SCREEN turns it on.
if Prefs.isHandheld() then Chrome.mockOpt.BOOT = "OFF" end

-- The defaults, kept for the perf log's session line (src/perflog.lua), which
-- names the settings that differ from them
Chrome.MOCK_OPT_DEFAULTS = {}
for k, v in pairs(Chrome.mockOpt) do Chrome.MOCK_OPT_DEFAULTS[k] = v end

Chrome.MOCK_WING_QUIET = { 0.54, 0.58, 0.66, 1.0 }
Chrome.MOCK_PAGES  = { TRANSPORT = true, MIX = true, FX = true, ERASE = true, NEW = true }
Chrome.MOCK_BADGES = { TRANSPORT = true, MIX = true, FX = true, ERASE = true, NEW = true, MENU = true, MENU_HOLD = true }

-- Cool white "moonlight" used for mode-page edge light
local MOON = { 0.86, 0.92, 1.0, 1.0 }
Chrome.MOCK_MOON = MOON

-- True when the current page draws a chamfered outer stage frame
function Chrome:hasChamferFrame(mode)
    return mode == "TRACK" or self.MOCK_PAGES[mode] == true
end

-- Drum colours on test (TEST: DRUMS COLOUR): red is also record and erase
Chrome.DRUM_COLORS = {
    RED   = { 0xFF / 255, 0x5D / 255, 0x5D / 255, 1.0 },  -- #FF5D5D (before 2026-12-02)
    CORAL = { 0xFF / 255, 0x8C / 255, 0x6B / 255, 1.0 },  -- #FF8C6B warm salmon
    EMBER = { 0xFF / 255, 0x70 / 255, 0x33 / 255, 1.0 },  -- #FF7033 deep orange
    LIME  = { 0xB8 / 255, 0xE4 / 255, 0x6A / 255, 1.0 },  -- #B8E46A off the warm side entirely
}

local function applyMockOpt(key, v)
    if key == "CACHE" then
        require("src.ui.panelcache"):setOff(v == "OFF")
    elseif key == "DRUMS" and Chrome.DRUM_COLORS[v] then
        Config.INST_COLORS.drums = Chrome.DRUM_COLORS[v]
    elseif key == "CHX" then
        local Lane = require("src.instruments.lane")
        Lane.X_MODE = v
        local lane = Looper.getLane and Looper:getLane()
        if lane and lane.state and lane.state.wheelOpen then Lane:closeWheel(lane.state) end
    elseif key == "CHDPAD" then
        require("src.instruments.lane").DPAD_NAMES = (v == "NAMES")
    end
end

function Chrome:setMockOpt(key, value)
    local list = self.MOCK_OPTS[key]
    if not list then return end
    for _, v in ipairs(list) do
        if v == value then
            self.mockOpt[key] = v
            applyMockOpt(key, v)
        end
    end
end
applyMockOpt("DRUMS", Chrome.mockOpt.DRUMS)
applyMockOpt("CHX", Chrome.mockOpt.CHX)
applyMockOpt("CHDPAD", Chrome.mockOpt.CHDPAD)

function Chrome:cycleMockOpt(key, dir)
    local list = self.MOCK_OPTS[key]
    if not list then return key end
    local idx = 1
    for i, v in ipairs(list) do
        if v == self.mockOpt[key] then idx = i end
    end
    self:setMockOpt(key, list[((idx - 1 + dir) % #list) + 1])
    self:noteRecent(key)
    Display:save()
    return key .. ": " .. self.mockOpt[key]
end

-- ----------------------------------------------------------------------------
-- Desktop keys 1 / 2 / 3: step the last three display settings changed
-- (surviving UI/test switches, FONTS), newest on 1. Ctrl or Alt steps back.
-- ----------------------------------------------------------------------------
Chrome.RECENT_MAX = 3
Chrome.recent = { "INK", "BEND", "LIFE" }

function Chrome:noteRecent(key)
    if self.keepRecent then return end
    for i = #self.recent, 1, -1 do
        if self.recent[i] == key then table.remove(self.recent, i) end
    end
    table.insert(self.recent, 1, key)
    while #self.recent > self.RECENT_MAX do table.remove(self.recent) end
end

function Chrome:setRecent(keys)
    local out = {}
    for _, k in ipairs(keys) do
        if (self.MOCK_OPTS[k] or k == "FONTS") and #out < self.RECENT_MAX then out[#out + 1] = k end
    end
    if #out > 0 then self.recent = out end
end

local function recentName(key)
    if key == "FONTS" then return key end
    local Menu = require("src.menu")
    for _, list in ipairs({ Menu.ITEMS, Menu.TEST_ITEMS }) do
        for _, item in ipairs(list) do
            if item.key == key then return (item.label:gsub(":%s*", " ")) end
        end
    end
    return key
end

function Chrome:cycleRecent(n, dir)
    local key = self.recent[n]
    if not key then return nil end
    self.keepRecent = true
    local value, pos, count
    if key == "FONTS" then
        self:cycleFonts(dir)
        local Fonts = require("src.ui.fonts")
        value, count = Fonts.set, #Fonts.SETS
        for i, s in ipairs(Fonts.SETS) do if s.name == value then pos = i end end
    else
        self:cycleMockOpt(key, dir)
        local list = self.MOCK_OPTS[key]
        value, count = self.mockOpt[key], #list
        for i, v in ipairs(list) do if v == value then pos = i end end
    end
    self.keepRecent = false
    return string.format("[%d] %s: %s  %d/%d", n, recentName(key), value, pos or 1, count)
end

-- ----------------------------------------------------------------------------
-- Vector helpers (zero per-call allocation)
-- ----------------------------------------------------------------------------
local chamferBufs = { {}, {} }
local chamferSlot = 1
local function chamferPts(x, y, w, h, c)
    chamferSlot = 3 - chamferSlot
    local p = chamferBufs[chamferSlot]
    p[1],  p[2]  = x + c,     y
    p[3],  p[4]  = x + w - c, y
    p[5],  p[6]  = x + w,     y + c
    p[7],  p[8]  = x + w,     y + h - c
    p[9],  p[10] = x + w - c, y + h
    p[11], p[12] = x + c,     y + h
    p[13], p[14] = x,         y + h - c
    p[15], p[16] = x,         y + c
    return p
end

Chrome.mockChamfer = chamferPts

local GLOW_POLY_STEPS = { { 7, 0.05 }, { 4.5, 0.08 }, { 2.5, 0.16 }, { 1.2, 0.75 } }
local GLOW_RECT_STEPS = { { 6, 0.05 }, { 3.5, 0.10 }, { 1.2, 0.8 } }
local gearPtsBuf = {}

function Chrome:mockGlowPoly(pts, col, strength)
    strength = strength or 1.0
    love.graphics.setLineJoin("bevel")
    for i = 1, #GLOW_POLY_STEPS do
        local s = GLOW_POLY_STEPS[i]
        self:setColor(col, s[2] * strength)
        love.graphics.setLineWidth(s[1])
        love.graphics.polygon("line", pts)
    end
    love.graphics.setLineWidth(1)
    love.graphics.setLineJoin("miter")
end

function Chrome:mockGlowRect(x, y, w, h, r, col, strength)
    strength = strength or 1.0
    for i = 1, #GLOW_RECT_STEPS do
        local s = GLOW_RECT_STEPS[i]
        self:setColor(col, s[2] * strength)
        love.graphics.setLineWidth(s[1])
        love.graphics.rectangle("line", x, y, w, h, r, r)
    end
    love.graphics.setLineWidth(1)
end

function Chrome:mockGear(cx, cy, r, col, alpha, fill)
    local teeth = 12
    local pts = gearPtsBuf
    local k = 0
    for i = 0, teeth * 4 - 1 do
        local a = (i / (teeth * 4)) * 2 * math_pi
        local outer = (i % 4 == 1 or i % 4 == 2)
        local rr = outer and r or r * 0.8
        k = k + 1; pts[k] = cx + math_cos(a) * rr
        k = k + 1; pts[k] = cy + math_sin(a) * rr
    end
    for i = #pts, k + 1, -1 do pts[i] = nil end
    self:setColor(col, alpha)
    if fill then
        love.graphics.setLineWidth(math.max(1, r * 0.28))
        love.graphics.polygon("line", pts)
        love.graphics.setLineWidth(1)
        love.graphics.circle("fill", cx, cy, r * 0.22)
    else
        love.graphics.polygon("line", pts)
        love.graphics.circle("line", cx, cy, r * 0.55)
        love.graphics.circle("line", cx, cy, r * 0.18)
        for i = 0, 5 do
            local a = i * math_pi / 3
            love.graphics.line(cx + math_cos(a) * r * 0.18, cy + math_sin(a) * r * 0.18,
                               cx + math_cos(a) * r * 0.55, cy + math_sin(a) * r * 0.55)
        end
    end
end

function Chrome:mockSpacedTitle(cx, y, text, col, alpha, font)
    font = font or self.fontTiny
    local spaced = text:gsub(".", "%0 "):sub(1, -2)
    love.graphics.setFont(font)
    local tw = font:getWidth(spaced)
    local ly = y + math_floor(self:lineHeight(font) * 0.5)
    self:setColor(col, (alpha or 1) * 0.45)
    love.graphics.line(cx - tw * 0.5 - 30, ly, cx - tw * 0.5 - 8, ly)
    love.graphics.line(cx + tw * 0.5 + 8, ly, cx + tw * 0.5 + 30, ly)
    self:drawDiamond(cx - tw * 0.5 - 32, ly, 2, col)
    self:drawDiamond(cx + tw * 0.5 + 32, ly, 2, col)
    self:setColor(col, alpha or 1)
    love.graphics.print(spaced, math_floor(cx - tw * 0.5), y)
end

function Chrome:mockChevron(x, y, k, r, col, alpha)
    self:setColor(col, alpha or 1)
    if k == "UP" then love.graphics.polygon("fill", x - r, y + r * 0.6, x + r, y + r * 0.6, x, y - r * 0.7)
    elseif k == "DOWN" then love.graphics.polygon("fill", x - r, y - r * 0.6, x + r, y - r * 0.6, x, y + r * 0.7)
    elseif k == "LEFT" then love.graphics.polygon("fill", x + r * 0.6, y - r, x + r * 0.6, y + r, x - r * 0.7, y)
    else love.graphics.polygon("fill", x - r * 0.6, y - r, x - r * 0.6, y + r, x + r * 0.7, y) end
end

-- ----------------------------------------------------------------------------
-- Edge light, page glyphs, backdrops & emblems (PLATE + CLEAN)
-- ----------------------------------------------------------------------------
local EDGE_TINT = {
    MENU      = { 0.86, 0.92, 1.00, 1.0 },
    TRACK     = { 0.90, 0.92, 0.98, 1.0 },
    TRANSPORT = { 1.00, 0.90, 0.74, 1.0 },   -- sun: warm
    MIX       = { 0.80, 0.88, 1.00, 1.0 },   -- moon: cool
    FX        = { 0.92, 0.84, 1.00, 1.0 },   -- comet: violet-white
    ERASE     = { 1.00, 0.44, 0.48, 1.0 },   -- eclipse: coral-red caution
    NEW       = { 1.00, 0.44, 0.48, 1.0 },   -- eclipse: coral-red caution
}

function Chrome:mockEdge(mode)
    return EDGE_TINT[mode] or MOON
end

function Chrome:mockGlyph(mode, cx, cy, col)
    self:setColor(col)
    if mode == "TRACK" then
        self:mockGear(cx, cy, 6.5, col, 1.0, true)
    elseif mode == "TRANSPORT" then
        love.graphics.setLineWidth(1.4)
        love.graphics.line(cx - 4.5, cy - 6, cx + 4.5, cy - 6)
        love.graphics.line(cx - 4.5, cy + 6, cx + 4.5, cy + 6)
        love.graphics.polygon("line", cx - 3.5, cy - 5, cx + 3.5, cy - 5, cx, cy, cx + 3.5, cy + 5, cx - 3.5, cy + 5, cx, cy)
        love.graphics.polygon("fill", cx - 2.5, cy + 4.5, cx + 2.5, cy + 4.5, cx, cy + 1.5)
        love.graphics.setLineWidth(1)
    elseif mode == "MIX" then
        for i, h in ipairs({ -2, 2, -1 }) do
            local x = cx - 5 + (i - 1) * 5
            love.graphics.line(x, cy - 6, x, cy + 6)
            love.graphics.rectangle("fill", x - 2, cy + h * 2 - 1.5, 4, 3)
        end
    elseif mode == "MENU" or mode == "MENU_HOLD" then
        self:fillStar(cx, cy, 7, 8, 0.32, 0, col)
        self:setColor(Config.COLORS.PANEL_HI)
        love.graphics.circle("fill", cx, cy, 1.6)
    elseif mode == "FX" then
        love.graphics.polygon("fill", cx + 1.5, cy - 7, cx - 4, cy + 1, cx - 0.5, cy + 1, cx - 1.5, cy + 7, cx + 4, cy - 1, cx + 0.5, cy - 1)
    elseif mode == "ERASE" then
        love.graphics.setLineWidth(1.8)
        love.graphics.line(cx - 5, cy - 5, cx + 5, cy + 5)
        love.graphics.line(cx + 5, cy - 5, cx - 5, cy + 5)
        love.graphics.setLineWidth(1)
    elseif mode == "NEW" then
        love.graphics.setLineWidth(1.5)
        love.graphics.circle("line", cx, cy, 5.5)
        love.graphics.circle("fill", cx + 2, cy - 1, 3.8)
        love.graphics.setLineWidth(1)
    end
end

-- Plate watermarks (CLEAN emblem style)
function Chrome:mockEmblem(mode, layer, col)
    if layer ~= "plate" then return end
    local cx, cy = 320, 200
    local lg = love.graphics
    if mode == "TRACK" then
        self:mockGear(cx, cy + 4, 88, col, 0.055)
        self:setColor(col, 0.05)
        lg.circle("line", cx, cy + 4, 104)
    elseif mode == "TRANSPORT" then
        for i = 0, 47 do
            local a = i / 48 * 2 * math_pi
            local r1 = 102
            local r2 = (i % 2 == 0) and 112 or 107
            local w = 0.022
            self:setColor(col, 0.045)
            lg.polygon("fill", cx + math_cos(a - w) * r1, cy - 10 + math_sin(a - w) * r1,
                cx + math_cos(a + w) * r1, cy - 10 + math_sin(a + w) * r1,
                cx + math_cos(a) * r2, cy - 10 + math_sin(a) * r2)
        end
    elseif mode == "MIX" then
        self:setColor(col, 0.05)
        lg.circle("fill", cx, cy, 92)
        self:setColor(Config.COLORS.BG)
        lg.circle("fill", cx + 34, cy - 14, 84)
    elseif mode == "MENU" then
        self:fillStar(512, 270, 150, 8, 0.22, 0, { col[1], col[2], col[3], 0.05 })
        self:fillStar(512, 270, 110, 8, 0.22, 22.5, { col[1], col[2], col[3], 0.035 })
        self:setColor(col, 0.07)
        lg.circle("line", 512, 270, 120)
        lg.circle("line", 512, 270, 160)
    elseif mode == "FX" then
        for k = 0, 24 do
            local f = k / 24
            self:setColor(col, 0.06 * (1 - f))
            lg.circle("fill", 420 - f * 200, 112 + f * 160, 22 * (1 - f * 0.8))
        end
        self:drawStarGlint(420, 112, 14, col, 0.18)
    elseif mode == "ERASE" or mode == "NEW" then
        self:setColor(col, 0.065)
        lg.setLineWidth(2.5)
        lg.circle("line", cx, cy, 78)
        lg.setLineWidth(1)
        self:setColor(col, 0.04)
        lg.circle("fill", cx, cy, 78)
        self:setColor(Config.COLORS.BG, 0.92)
        lg.circle("fill", cx + 10, cy - 6, 70)
    end
end

function Chrome:mockModeBackdrop(def, instCol, mode, plateCol)
    local C = Config.COLORS
    local X, Y, W, Hh, CH = 8, 50, 624, self:geom().stageH, 12
    local edge = self:mockEdge(mode)
    local pEdge = plateCol or edge
    local py = plateCol and 88 or 86
    local ph = plateCol and 228 or 230
    self.haloDrawn = self:drawModeStage(def, instCol, 102, 188, 538, 188)
    if (self.mockOpt.PAGES or "MOON") ~= "MOON" then
        self:setColor(C.BG, 0.36)
        love.graphics.rectangle("fill", 9, 51, 622, Hh - 2)
    end
    local plate = chamferPts(184, py, 272, ph, 10)
    self:setColor(C.BG, 0.72)
    love.graphics.polygon("fill", chamferPts(180, py - 4, 280, ph + 8, 12))
    self:setColor(C.BG, 1.0)
    love.graphics.polygon("fill", plate)
    if not plateCol then
        self:mockEmblem(mode, "plate", edge)
    end
    self:mockGlowPoly(plate, pEdge, 0.92)
    self:setColor(C.BG)
    love.graphics.polygon("fill", X - 1, Y - 1, X + CH, Y - 1, X - 1, Y + CH)
    love.graphics.polygon("fill", X + W + 1, Y - 1, X + W - CH, Y - 1, X + W + 1, Y + CH)
    love.graphics.polygon("fill", X - 1, Y + Hh + 1, X + CH, Y + Hh + 1, X - 1, Y + Hh - CH)
    love.graphics.polygon("fill", X + W + 1, Y + Hh + 1, X + W - CH, Y + Hh + 1, X + W + 1, Y + Hh - CH)
    self:setColor(Config.shade(instCol, 0.65), 0.45)
    love.graphics.polygon("line", chamferPts(X + 3, Y + 3, W - 6, Hh - 6, CH - 2))
    self:mockGlowPoly(chamferPts(X, Y, W, Hh, CH), edge, 0.45)
    if self.drawStageOrnament then self:drawStageOrnament(X, Y, W, Hh, C.SILVER, true) end
end

-- ----------------------------------------------------------------------------
-- Clock readout & change glow (Transport page)
-- ----------------------------------------------------------------------------
Chrome.MOCK_FLASH_TIME = 1.4
function Chrome:mockClockFlash(track)
    local now = love.timer.getTime()
    local grid = not track.isLane and Looper:getTrackGrid(track.slot) or nil
    local swingPct = math_floor((track.swing or 0.5) * 100 + 0.5)
    local sig = {
        grid = grid and ("GRID " .. grid.label) or nil,
        swing = string.format("SWING %d%%", swingPct),
        bars = string.format("LOOP %d BAR%s", Looper.bars, Looper.bars > 1 and "S" or ""),
        click = "CLICK " .. tostring(Looper:getClickMode()),
    }
    local last = self.mockClockSig
    if last and last.slot == track.slot then
        for _, key in ipairs({ "grid", "swing", "bars", "click" }) do
            if sig[key] ~= last[key] then
                self.mockFlash = { text = sig[key], time = now, key = key }
            end
        end
    end
    sig.slot = track.slot
    self.mockClockSig = sig
end

function Chrome:mockClockReadout(track)
    local C = Config.COLORS
    local now = love.timer.getTime()
    local grid = not track.isLane and Looper:getTrackGrid(track.slot) or nil
    local cells
    if track.isLane then
        local _, unit = Instruments:getDefinition("lane"):unit(track.state)
        cells = { { "TRACK", track.shortName or track.name, self:trackColor(track.slot) }, { "BOX", unit } }
    else
        cells = {
            { "TRACK", track.shortName or track.name, self:trackColor(track.slot) },
            { "GRID", grid.label, nil, "grid" },
            { "SWING", string.format("%d%%", math_floor((track.swing or 0.5) * 100 + 0.5)), nil, "swing" },
        }
    end
    local cw, h = 76, 28
    local w = cw * #cells
    local x0, y = math_floor(320 - w * 0.5) + 0.5, 283.5
    local pts = chamferPts(x0, y, w, h, 6)
    self:setColor(C.BG)
    love.graphics.polygon("fill", pts)
    self:setColor(C.SILVER, 0.35)
    love.graphics.polygon("line", pts)
    local f = self.mockFlash
    local fresh = f and (now - f.time < self.MOCK_FLASH_TIME) and f.key or nil
    if Input.down.Y then fresh = "swing" end
    for i, c in ipairs(cells) do
        local cx = x0 + (i - 0.5) * cw
        if i > 1 then
            self:setColor(C.SILVER, 0.2)
            love.graphics.line(x0 + (i - 1) * cw, y + 6, x0 + (i - 1) * cw, y + h - 6)
        end
        local lit = (c[4] and c[4] == fresh)
        if lit then
            local cp = chamferPts(x0 + (i - 1) * cw + 3, y + 3, cw - 6, h - 6, 4)
            self:setColor(self:trackColor(track.slot), 0.18)
            love.graphics.polygon("fill", cp)
            self:mockGlowPoly(cp, MOON, 0.9)
        end
        love.graphics.setFont(self.fontTiny)
        self:setColor(C.MUTED, 0.9)
        local lw = self.fontTiny:getWidth(c[1])
        love.graphics.print(c[1], math_floor(cx - lw * 0.5), y + 3)
        love.graphics.setFont(self.fontSmall)
        self:setColor(c[3] or C.TEXT)
        local vw = self.fontSmall:getWidth(c[2])
        if lit then self:printBold(c[2], math_floor(cx - vw * 0.5), y + 13)
        else love.graphics.print(c[2], math_floor(cx - vw * 0.5), y + 14) end
    end
end

-- ----------------------------------------------------------------------------
-- Track-page stage (PLATE)
-- ----------------------------------------------------------------------------
function Chrome:drawMockTrackStage(def, state, track, instCol)
    local C = Config.COLORS
    local pending = Modes.trackPage.pending
    local showDef = pending and Instruments:getDefinition(pending) or def
    local showCol = pending and self:instrumentColor(showDef, instCol) or instCol
    self:mockModeBackdrop(showDef, showCol, "TRACK", pending and showCol or nil)
    self:mockInstrumentPill(track, instCol)
    if not pending then
        self:mockDpad(102, 188, nil, instCol, true)
        if not def.NO_FX then
            local _, faceLabels, flashMap, activeMap = self:getControlLabels(def, state, "TRACK")
            self:drawCircleFaceButtons(538, 188, faceLabels, C.SILVER, flashMap, activeMap)
        end
        self:mockSpacedTitle(102, 297, "NAVIGATE", C.SILVER, 0.75)
        if not def.NO_FX then
            self:mockSpacedTitle(538, 297, "EFFECTS", C.SILVER, 0.75)
        end
    end
    self.mockRowGlow = true
    self.mockBright = true
    self:drawTrackPageView(def, state, track, instCol)
    self.mockRowGlow = false
    self.mockBright = false
    self:drawFooterStrip(def)
end

function Chrome:mockInstrumentPill(track, col)
    local C = Config.COLORS
    local pending = Modes.trackPage.pending
    local inst = Instruments:getDefinition(pending or track.instrumentId)
    local pc = self:instrumentColor(inst, col)
    if not track.isLane then
        local lOn, rOn = Input.down.L1, Input.down.R1
        local capCol = pending and pc or C.SILVER
        self:drawCapsule(206, 57, 28, 20, "L1", capCol, lOn and capCol or C.PANEL_HI, lOn and C.BG or capCol, self.fontTiny)
        self:drawCapsule(406, 57, 28, 20, "R1", capCol, rOn and capCol or C.PANEL_HI, rOn and C.BG or capCol, self.fontTiny)
    end
    local px, py, pw, ph = 240, 56, 160, 22
    self:setColor(pending and Config.shade(pc, 0.24) or pc, pending and 1.0 or 0.2)
    love.graphics.rectangle("fill", px, py, pw, ph, ph * 0.5, ph * 0.5)
    self:mockGlowRect(px, py, pw, ph, ph * 0.5, pc, pending and 0.95 or 0.85)
    love.graphics.setFont(self.fontMed)
    local name = inst.name
    local f = (self.fontMed:getWidth(name) <= pw - 36) and self.fontMed or self.fontSmall
    love.graphics.setFont(f)
    self:setColor(C.TEXT)
    love.graphics.print(name, math_floor(px + (pw - f:getWidth(name)) * 0.5), math_floor(py + (ph - self:lineHeight(f)) * 0.5))
    if not track.isLane then
        local catalog = Instruments.catalog
        local n = #catalog
        local idx = self:selectedTab(track)
        local step, ggap = 6, 3
        local total = (n - 1) * step
        for i = 2, n do
            if Instruments:groupOf(catalog[i]).id ~= Instruments:groupOf(catalog[i - 1]).id then
                total = total + ggap
            end
        end
        local x = 320 - total * 0.5
        local dy = py + ph + 4
        for i = 1, n do
            if i > 1 and Instruments:groupOf(catalog[i]).id ~= Instruments:groupOf(catalog[i - 1]).id then
                x = x + ggap
            end
            local item = catalog[i]
            local dc = self:instrumentColor(item, C.DIM)
            if i == idx then
                self:drawDiamond(x, dy, 2.4, pc)
            elseif pending and item.id == track.instrumentId then
                self:setColor(dc, 0.9)
                love.graphics.circle("line", x, dy, 2.0)
                love.graphics.circle("fill", x, dy, 0.9)
            else
                self:setColor(dc, 0.55)
                love.graphics.circle("fill", x, dy, 1.2)
            end
            x = x + step
        end
    end
end

-- ----------------------------------------------------------------------------
-- Live FX centre view
-- ----------------------------------------------------------------------------
local FX_TILES = {
    { k = "UP",    name = "STUTTER", flag = "fxBeatRepeat", x = 320, y = 128 },
    { k = "LEFT",  name = "FILTER",  flag = "fxLowPass",    x = 250, y = 194 },
    { k = "RIGHT", name = "CRUSH",   flag = "fxBitcrush",   x = 390, y = 194 },
    { k = "DOWN",  name = "SLOW",    flag = "fxHalfSpeed",  x = 320, y = 260 },
}

function Chrome:mockFxGlyph(name, x, y, w, h, col, alpha, on, t)
    self:setColor(col, alpha)
    love.graphics.setLineWidth(1.4)
    if name == "STUTTER" then
        local step = on and (math_floor(t * 16) % 4) or -1
        for i = 0, 3 do
            local bx = x + i * (w / 4) + 2
            self:setColor(col, (i == step) and 1.0 or alpha)
            love.graphics.rectangle(i == step and "fill" or "line", bx, y + 2, w / 4 - 5, h - 4, 1, 1)
        end
    elseif name == "SLOW" then
        local pts = {}
        local ph = on and t * 3 or 0
        for i = 0, 24 do
            local f = i / 24
            pts[#pts + 1] = x + f * w
            pts[#pts + 1] = y + h * 0.5 + math_sin(f * 9 * (1 - f * 0.6) + ph) * h * 0.4 * (1 - f * 0.5)
        end
        love.graphics.line(pts)
    elseif name == "FILTER" then
        local cut = on and (0.45 + 0.15 * math_sin(t * 4)) or 0.6
        local pts = {}
        for i = 0, 24 do
            local f = i / 24
            local v = (f < cut) and 0 or ((f - cut) / (1 - cut)) ^ 1.6
            pts[#pts + 1] = x + f * w
            pts[#pts + 1] = y + 2 + v * (h - 4)
        end
        love.graphics.line(pts)
    else -- CRUSH
        local pts = {}
        local ph = on and t * 6 or 0
        local steps = 10
        for i = 0, steps - 1 do
            local f1, f2 = i / steps, (i + 1) / steps
            local v = math_sin(f1 * 2 * math_pi + ph)
            local yy = y + h * 0.5 - math_floor(v * 2 + 0.5) / 2 * h * 0.4
            pts[#pts + 1] = x + f1 * w; pts[#pts + 1] = yy
            pts[#pts + 1] = x + f2 * w; pts[#pts + 1] = yy
        end
        love.graphics.line(pts)
    end
    love.graphics.setLineWidth(1)
end

function Chrome:drawLiveFxViewD(def, state, track, instCol, t)
    local C = Config.COLORS
    local Synth = require("src.synth")
    local w, h = 104, 46
    for _, tile in ipairs(FX_TILES) do
        self:setColor(C.SILVER, 0.14)
        love.graphics.line(320, 194, tile.x, tile.y)
    end
    for _, tile in ipairs(FX_TILES) do
        local on = Synth[tile.flag] and true or false
        local x, y = tile.x - w * 0.5, tile.y - h * 0.5
        local pts = chamferPts(x, y, w, h, 7)
        self:setColor(on and instCol or C.PANEL, on and 0.16 or 1.0)
        love.graphics.polygon("fill", pts)
        if on then
            self:mockGlowPoly(pts, MOON, 1.0)
        else
            self:setColor(C.SILVER, 0.3)
            love.graphics.polygon("line", pts)
        end
        love.graphics.setFont(self.fontSmall)
        self:setColor(on and C.TEXT or C.MUTED)
        if on then self:printBold(tile.name, math_floor(tile.x - self.fontSmall:getWidth(tile.name) * 0.5), y + 6)
        else love.graphics.print(tile.name, math_floor(tile.x - self.fontSmall:getWidth(tile.name) * 0.5), y + 6) end
        self:mockFxGlyph(tile.name, tile.x - 30, y + 24, 60, 16, on and instCol or C.SILVER, on and 0.9 or 0.35, on, t)
    end
    local beatFrac = 0
    if Looper.playing then
        local ppq = Looper.PPQN or 480
        beatFrac = (Looper.tick % ppq) / ppq
    end
    self:setColor(C.BG)
    love.graphics.circle("fill", 320, 194, 14)
    self:setColor(C.SILVER, 0.5)
    love.graphics.circle("line", 320, 194, 14)
    self:drawStarGlint(320, 194, 6 + (1 - beatFrac) * 4, instCol, Looper.playing and (1 - beatFrac * 0.7) or 0.5)
    love.graphics.setFont(self.fontTiny)
    local note = "ALL TRACKS  -  HOLD TO PUNCH IN"
    self:setColor(C.MUTED)
    love.graphics.print(note, math_floor(320 - self.fontTiny:getWidth(note) * 0.5), 300)
end

-- ----------------------------------------------------------------------------
-- STAR D-pad + REVEAL label (settings pages)
-- ----------------------------------------------------------------------------
local function cleanLabel(text)
    text = tostring(text or "")
    text = text:gsub("%s*[<>]%s*", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return text
end

function Chrome:mockDpad(cx, cy, labels, accent, bare)
    local C = Config.COLORS
    local dir = Input:get8WayDirection()
    if dir == "NEUTRAL" then dir = nil end
    self:drawStarDpad(cx, cy, {}, self.MOCK_WING_QUIET, dir, nil)
    if bare or not labels then return end
    local text = dir and cleanLabel(labels[dir]) or ""
    if text ~= "" then
        local tw = self.fontSmall:getWidth(text)
        local w, h = tw + 24, 18
        local x, y = math_floor(cx - w * 0.5) + 0.5, 259.5
        local pts = chamferPts(x, y, w, h, 4)
        self:setColor(C.BG)
        love.graphics.polygon("fill", pts)
        self:setColor(accent, 0.25)
        love.graphics.polygon("fill", pts)
        self:mockGlowPoly(pts, MOON, 0.9)
        love.graphics.setFont(self.fontSmall)
        self:setColor(C.TEXT)
        self:printBold(text, math_floor(cx - tw * 0.5), math_floor(y + (h - self:lineHeight(self.fontSmall)) * 0.5))
    end
end

end
