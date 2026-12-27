-- ============================================================================
-- src/ui/chrome.lua — Unified 640x480 Celestial Anime UI Chrome
-- (Crown Top Bar, 3-Zone Celestial Stage, Thematic Constellation Tape Deck)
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
local PanelCache  = require("src.ui.panelcache")

local clamp      = Config.clamp
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_sin   = math.sin
local math_cos   = math.cos
local math_abs   = math.abs
local math_pi    = math.pi

local Chrome = {
    fontTiny  = nil,
    fontSmall = nil,
    fontMed   = nil,
    fontLarge = nil,
    fontHuge  = nil,
}

local Fonts = require("src.ui.fonts")

-- Still panels kept as pictures (src/ui/panelcache.lua)
Chrome.panelCache = PanelCache

Chrome.sizeOf = setmetatable({}, { __mode = "k" })   -- font -> its role's size

function Chrome:init()
    self:installTextWrapper()
    self:makeFonts(1)
    -- With 2x/4x hardware MSAA active, "rough" lines avoid redundant smooth-AA
    -- triangle-strip expansion and batch more cleanly; keep "smooth" when MSAA=0.
    local flags = love.window and love.window.getMode and select(3, love.window.getMode())
    local msaa = (type(flags) == "table" and flags.msaa) or 0
    love.graphics.setLineStyle(msaa >= 2 and "rough" or "smooth")
end

-- (Re)build the fonts with `dpiScale` screen pixels per layout pixel
-- (src/ui/display.lua), in the current font set (src/ui/fonts.lua). Widths
-- and heights still come back in layout pixels.
function Chrome:makeFonts(dpiScale)
    self.fontDpi = dpiScale or 1
    for role, r in pairs(Fonts.ROLES) do
        local f = Fonts:make(role, self.fontDpi)
        Fonts:rememberWidths(f)
        self[role] = f
        self.sizeOf[f] = r.size
    end
end

-- F8 and the menu: the next (dir = 1) or previous (-1) font set; returns a
-- label for a toast
function Chrome:cycleFonts(dir)
    Fonts:cycle(dir)
    self:makeFonts(self.fontDpi or 1)
    if self.noteRecent then self:noteRecent("FONTS") end
    Display:save()
    return "FONTS: " .. Fonts.set
end

-- The line height the layout was drawn for (the built-in font's), so text
-- centred in a box sits the same in every font set
function Chrome:lineHeight(font)
    local size = self.sizeOf[font]
    if size then return Fonts:refHeight(size) end
    return font:getHeight()
end

-- Every print goes through here: the face's nudge so its capitals start
-- where the built-in font's did, then (CRISP, scaled) onto whole screen
-- pixels so the glyphs aren't smeared across two.
function Chrome:installTextWrapper()
    local g = love.graphics
    if rawget(g, "__pgTextWrapped") then return end
    local rawPrint, rawPrintf, rawSetFont, rawPop, getFont = g.print, g.printf, g.setFont, g.pop, g.getFont
    local curFont = nil
    if rawSetFont then
        g.setFont = function(font)
            if font == curFont then return end
            curFont = font
            return rawSetFont(font)
        end
    end
    if rawPop then
        g.pop = function()
            curFont = nil
            return rawPop()
        end
    end
    -- Fixed positional args (no `...` varargs, which are NYI in LuaJIT)
    g.print = function(text, x, y, r, sx, sy, ox, oy, kx, ky)
        local f = curFont or (getFont and getFont())
        x, y = x or 0, (y or 0) + Fonts:offsetOf(f)
        if Display.snap then x, y = Display:snapPoint(x, y) end
        return rawPrint(text, x, y, r, sx, sy, ox, oy, kx, ky)
    end
    g.printf = function(text, x, y, limit, align, r, sx, sy, ox, oy, kx, ky)
        local f = curFont or (getFont and getFont())
        x, y = x or 0, (y or 0) + Fonts:offsetOf(f)
        if Display.snap then x, y = Display:snapPoint(x, y) end
        return rawPrintf(text, x, y, limit, align, r, sx, sy, ox, oy, kx, ky)
    end
    rawset(g, "__pgTextWrapped", true)
end

function Chrome:setColor(c, alphaOverride)
    if alphaOverride then
        love.graphics.setColor(c[1], c[2], c[3], alphaOverride)
    else
        love.graphics.setColor(c[1], c[2], c[3], c[4] or 1.0)
    end
end

-- The parts, each adding its methods to Chrome (src/ui/chrome/*.lua)
for _, part in ipairs({
    "prims",
    "halos",
    "dpad",
    "face",
    "topbar",
    "stage",
    "views",
    "mixer",
    "drums",
    "trackpage",
    "modeplate",
    "moonstage",
    "ornament",
    "motion",
    "boot",
    "picker",
    "starrack",
    "transport",
    "footer",
    "corners",
    "tapedeck",
    "bass",
    "panels",
    "strum",
    "lead",
    "leadsky",
    "lane",
    "laneorbit",
    "pad",
    "electronic",
    "song",
    "menu",
    "menu_bench",
    "menu_export",
    "menu_stats",
    "menu_help",
    "soundcheck",
    "stats",
    "osd",
}) do
    require("src.ui.chrome." .. part)(Chrome)
end

-- True when the full-screen opaque Menu completely covers everything under the top bar
function Chrome:menuCovering()
    local Menu = package.loaded["src.menu"]
    if not (Menu and Menu.open) then return false end
    local slide = self.menuSlide
    if slide == nil then return true end
    if slide <= 0.002 and self.menuState ~= "OPEN" then return true end
    return slide >= 0.999
end

-- True when an opaque Track/Transport shelf completely covers the tape deck
function Chrome:deckCovered()
    local mode = self:stageMode(Modes.current or "NORMAL")
    local Song = package.loaded["src.song"]
    if mode == "TRANSPORT" then
        local p = Modes.transportPicker
        return p ~= nil and (p.timer or 0) >= 0.25
    end
    if mode ~= "TRACK" or (Song and Song.page) then return false end
    local track = Looper.tracks[Looper.activeTrack]
    if not track or track.isLane then return false end
    if Modes.trackPage.pending then return true end
    local p = Modes.trackPage.picker
    if p then return (p.timer or 0) >= 0.25 end
    local def, state = Instruments:getTrackInstrument(Looper.activeTrack)
    local rows = Instruments:getSoundRows(def, state, track)
    local cur = rows[Modes.trackPage.row]
    if not cur then return false end
    local k = cur.kind
    return k == "fx" or k == "fx_type" or k == "custom_param" or k == "custom_base"
end

function Chrome:drawScreen()
    -- while the boot screen hides everything, draw only it (TEST: BOOT SCREEN)
    if self.bootCovering and self:bootCovering() then
        self:drawBoot()
        return self:drawOsd()
    end
    local floor = self:geom().floor
    PanelCache:run("topbar", floor and self.drawCornersTopBar or self.drawTopBar, self)
    if self:menuCovering() then
        self:drawMenu()
        self:drawStats()
        if self.drawBoot then self:drawBoot() end
        return self:drawOsd()
    end
    -- a page that just opened rises and fades in (TEST: MOTION)
    local rise, dark = 0, 0
    if self.transitionState then rise, dark = self:transitionState() end
    if rise ~= 0 then
        love.graphics.push()
        love.graphics.translate(0, rise)
        Display.translateY = rise
    end
    self:drawCenterStage()
    if rise ~= 0 then
        Display.translateY = 0
        love.graphics.pop()
    end
    if dark > 0 then
        self:setColor(Config.COLORS.BG, dark)
        love.graphics.rectangle("fill", 8, 50, 624, self:geom().stageH)
    end
    if self.drawMotionOverlay then self:drawMotionOverlay() end
    if not self:deckCovered() then self:drawTapeDeck() end
    self:drawStarRackShelf()
    self:drawPickerShelf()
    if floor then PanelCache:run("floor", self.drawFloor, self) end
    self:drawMenu()
    self:drawStats()
    if self.drawBoot then self:drawBoot() end
    self:drawOsd()
end

-- Fitted to the window, black bars around it (src/ui/display.lua)
function Chrome:draw()
    if not self.drawScreenFn then
        self.drawScreenFn = function() self:drawScreen() end
    end
    Display:draw(self.drawScreenFn)
end

return Chrome
