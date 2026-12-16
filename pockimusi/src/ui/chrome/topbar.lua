-- ============================================================================
-- src/ui/chrome/topbar.lua — Region 1: the top status bar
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
-- REGION 1: TOP STATUS BAR (CROWN) (y: 6..44)
-- ============================================================================
local TOPBAR_C = Config.COLORS
local TOPBAR_MODE_CONFIGS = {
    NORMAL    = { label = "PLAY",      icon = "GLINT",  stroke = TOPBAR_C.GRID,   fill = TOPBAR_C.PANEL_HI, txt = TOPBAR_C.TEXT,   iconCol = TOPBAR_C.AMBER },
    REC_LATCH = { label = "REC LATCH", icon = "DOT",    stroke = TOPBAR_C.RED,    fill = TOPBAR_C.RED,      txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    REC_HOLD  = { label = "REC HOLD",  icon = "DOT",    stroke = TOPBAR_C.RED,    fill = TOPBAR_C.RED,      txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    TRACK     = { label = "SOUND",     icon = "GLINT",  stroke = TOPBAR_C.PINK,   fill = TOPBAR_C.PINK,     txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    MIX       = { label = "MIX",       icon = "FADERS", stroke = TOPBAR_C.SILVER, fill = TOPBAR_C.SILVER,   txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    TRANSPORT = { label = "CLOCK",     icon = "GLINT",  stroke = TOPBAR_C.AMBER,  fill = TOPBAR_C.AMBER,    txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    ERASE     = { label = "ERASE",     icon = "CROSS",  stroke = TOPBAR_C.RED,    fill = TOPBAR_C.RED,      txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    NEW       = { label = "FRESH",     icon = "CROSS",  stroke = TOPBAR_C.RED,    fill = TOPBAR_C.RED,      txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    FX        = { label = "LIVE FX",   icon = "GLINT",  stroke = TOPBAR_C.SILVER, fill = TOPBAR_C.SILVER,   txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
    MENU_HOLD = { label = "MENU",      icon = "GLINT",  stroke = TOPBAR_C.CYAN,   fill = TOPBAR_C.PANEL_HI, txt = TOPBAR_C.CYAN,   iconCol = TOPBAR_C.CYAN },
    MENU      = { label = "MENU",      icon = "GLINT",  stroke = TOPBAR_C.CYAN,   fill = TOPBAR_C.CYAN,     txt = TOPBAR_C.BG,     iconCol = TOPBAR_C.BG },
}
local TOPBAR_SONG_REC   = { label = "SONG REC",   icon = "DOT",  stroke = TOPBAR_C.RED,  fill = TOPBAR_C.RED,      txt = TOPBAR_C.BG,   iconCol = TOPBAR_C.BG }
local TOPBAR_SONG_ARMED = { label = "SONG ARMED", icon = "DOT",  stroke = TOPBAR_C.RED,  fill = TOPBAR_C.PANEL_HI, txt = TOPBAR_C.RED,  iconCol = TOPBAR_C.RED }
local TOPBAR_SONG_PLAY  = { label = "SONG",       icon = "PLAY", stroke = TOPBAR_C.SONG, fill = TOPBAR_C.PANEL_HI, txt = TOPBAR_C.SONG, iconCol = TOPBAR_C.SONG }
local TOPBAR_MOON_GLOW  = { 0.86, 0.92, 1.0, 1.0 }

function Chrome:drawTopBar()
    local C = Config.COLORS
    local sl = Looper.activeTrack
    local track = Looper.tracks[sl]
    local instCol = self:trackColor(sl)
    local grid = Looper:getTrackGrid(sl)
    local Menu = package.loaded["src.menu"]
    local rawMode = Modes.current or "NORMAL"
    local mode = (rawMode == "MENU" and not (Menu and Menu.open)) and self:stageMode(rawMode) or rawMode
    local Song = package.loaded["src.song"]
    local songOn = Song and Song:isOn()
    local songPage = songOn and Song.page and (self:isPlayMode(mode) or mode == "TRACK")
    if songPage then instCol = Config.COLORS.SONG end

    local mc = TOPBAR_MODE_CONFIGS[mode] or TOPBAR_MODE_CONFIGS.NORMAL
    local badgeLabel = mc.label
    local badgeIcon = mc.icon
    local badgeStroke, badgeFill, badgeTxt, badgeIconCol = mc.stroke, mc.fill, mc.txt, mc.iconCol
    if Song and Song.recording then
        mc = TOPBAR_SONG_REC
        badgeLabel, badgeIcon, badgeStroke, badgeFill, badgeTxt, badgeIconCol = mc.label, mc.icon, mc.stroke, mc.fill, mc.txt, mc.iconCol
    elseif Song and Song.armed then
        mc = TOPBAR_SONG_ARMED
        badgeLabel, badgeIcon, badgeStroke, badgeFill, badgeTxt, badgeIconCol = mc.label, mc.icon, mc.stroke, mc.fill, mc.txt, mc.iconCol
    elseif Song and Song.playing and mode == "NORMAL" then
        mc = TOPBAR_SONG_PLAY
        badgeLabel, badgeIcon, badgeStroke, badgeFill, badgeTxt, badgeIconCol = mc.label, mc.icon, mc.stroke, mc.fill, mc.txt, mc.iconCol
    end
    local countBeats = Modes:countInBeats()
    if countBeats and mode == "NORMAL" then
        badgeLabel = "COUNT-IN  " .. countBeats
        badgeIcon, badgeStroke, badgeFill, badgeTxt, badgeIconCol = "DOT", C.RED, C.PANEL_HI, C.RED, C.RED
    end
    local mockGear = false
    if mode == "TRACK" or self.MOCK_BADGES[mode] then
        badgeIcon, badgeStroke, badgeFill, badgeTxt, badgeIconCol = "NONE", C.SILVER, C.PANEL_HI, C.SILVER, C.SILVER
        mockGear = true
    end

    -- Pass 1: all shapes (frame, accent block, dividers, beat diamonds, right badge & icon)
    self:drawFrame(8, 6, 624, 38, C.GRID, 1, instCol)

    self:setColor(Config.shade(instCol, 0.22))
    love.graphics.rectangle("fill", 12, 10, 126, 30, 4, 4)
    self:setColor(instCol)
    love.graphics.rectangle("fill", 12, 10, 3.5, 30, 1.5, 1.5)
    self:drawStarGlint(26, 25, 5.5, instCol, 1.0)

    self:setColor(C.GRID)
    love.graphics.line(146, 13, 146, 37)
    love.graphics.line(200, 13, 200, 37)
    love.graphics.line(256, 13, 256, 37)
    love.graphics.line(398, 13, 398, 37)

    local totalBeats = Looper:getTotalBeats()
    local sp = (totalBeats == 8) and 16 or 8.5
    local isRec = (mode == "REC_LATCH" or mode == "REC_HOLD")
    for b = 1, totalBeats do
        local bx = 271 + (b - 1) * sp
        local by = 33
        local isBar = ((b - 1) % 4 == 0)
        if Looper.playing and Looper.currentBeat == b then
            self:drawStarGlint(bx, by, 7, isRec and C.RED or C.TEXT, 1.0)
            self:drawDiamond(bx, by, 2, C.BG)
        else
            self:drawDiamond(bx, by, isBar and 3 or 1.8, isBar and instCol or C.DIM)
        end
    end

    local bx, by, bw, bh = 488, 11, 138, 28
    self:setColor(badgeFill, (mode == "NORMAL") and 1.0 or 0.92)
    love.graphics.rectangle("fill", bx, by, bw, bh, 4, 4)
    self:setColor(badgeStroke)
    love.graphics.rectangle("line", bx, by, bw, bh, 4, 4)

    local icx, icy = bx + 18, by + 14
    if badgeIcon == "STAR" then
        self:drawStarGlint(icx, icy, 4.2, badgeIconCol, 0.9)
    elseif badgeIcon == "DOT" then
        self:setColor(badgeIconCol)
        love.graphics.circle("fill", icx, icy, 3.8)
    elseif badgeIcon == "DIAMOND" then
        self:drawDiamond(icx, icy, 3.5, badgeIconCol)
    elseif badgeIcon == "FADERS" then
        self:setColor(badgeIconCol)
        love.graphics.rectangle("fill", icx - 4, icy - 4.5, 2.5, 9, 1, 1)
        love.graphics.rectangle("fill", icx + 1, icy - 4.5, 2.5, 9, 1, 1)
    elseif badgeIcon == "PLAY" then
        self:setColor(badgeIconCol)
        love.graphics.polygon("fill", icx - 3, icy - 4.5, icx + 4, icy, icx - 3, icy + 4.5)
    elseif badgeIcon == "CROSS" then
        self:setColor(badgeIconCol)
        love.graphics.setLineWidth(1.8)
        love.graphics.line(icx - 3.5, icy - 3.5, icx + 3.5, icy + 3.5)
        love.graphics.line(icx - 3.5, icy + 3.5, icx + 3.5, icy - 3.5)
        love.graphics.setLineWidth(1)
    elseif mockGear then
        self:mockGlyph(mode, icx, icy, C.SILVER)
    elseif badgeIcon == "GLINT" then
        self:drawStarGlint(icx, icy, 5.0, badgeIconCol, 1.0)
    end
    if mockGear then self:mockGlowRect(bx, by, bw, bh, 4, TOPBAR_MOON_GLOW, 0.7) end

    -- Pass 2A: fontTiny headers
    local chord, chordFrom = Harmony:current()
    local lane = Looper:getLane()
    love.graphics.setFont(self.fontTiny)
    self:setColor(C.MUTED)
    love.graphics.print((track and track.isLane) and "LANE" or "GRID", 156, 11)
    love.graphics.print(songOn and "SONG" or "LOOP", 210, 11)
    love.graphics.print("CHORD", 408, 11)
    if lane and Harmony:source() == lane then
        local laneBar = math_floor(Looper:lanePos() / Looper.BAR_TICKS) + 1
        love.graphics.print(laneBar .. "/" .. Looper:getLaneBars(), 408 + self.fontTiny:getWidth("CHORD") + 6, 11)
    end

    -- Pass 2B: fontSmall values & mode badge label
    love.graphics.setFont(self.fontSmall)
    self:setColor(C.TEXT)
    love.graphics.print(songPage and "S - SONG" or (Looper:slotLabel(sl) .. " - " .. (track and track.name or "TRK")), 36, 17)
    if track and track.isLane then
        self:setColor(instCol)
        love.graphics.print(Looper:getLaneBars() .. "B", 156, 21)
    else
        self:setColor((grid.id ~= "FREE") and instCol or C.MUTED)
        love.graphics.print(grid.label, 156, 21)
    end
    if songOn then
        local Session = require("src.session")
        self:setColor(Config.COLORS.SONG)
        love.graphics.print((Session.patternSlot or "-") .. " " .. Looper.bars .. "B", 210, 21)
    else
        self:setColor(C.TEXT)
        love.graphics.print(Looper.bars .. " BAR", 210, 21)
    end
    self:setColor(C.TEXT)
    love.graphics.print(Looper.bpm .. " BPM", 268, 12)
    self:setColor(C.CYAN)
    love.graphics.print(Theory:getKeyLabel(), 332, 12)
    self:setColor(chordFrom == "tonic" and C.MUTED or C.CYAN)
    love.graphics.print(Theory:chordName(chord), 408, 21)
    self:setColor(badgeTxt)
    love.graphics.print(badgeLabel, bx + 32, by + 6)
end

end
