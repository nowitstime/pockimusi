-- ============================================================================
-- src/ui/chrome/mixer.lua — Mix page faders, live meters & mute capsules
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config = require("src.config")
local Synth  = require("src.synth")
local Looper = require("src.looper")
local Modes  = require("src.modes")

local clamp      = Config.clamp
local math_floor = math.floor

return function(Chrome)

local mixCx, mixLvl, mixMuted, mixCol, mixLabel, mixSmall = {}, {}, {}, {}, {}, {}

function Chrome:drawMixerView()
    local C = Config.COLORS
    local SongM = package.loaded["src.song"]
    local moon = self.MOCK_MOON
    local top, bot = 122, 258
    local travel = bot - top
    local fs, ft = self.fontSmall, self.fontTiny

    -- Pass 1: all shapes (selection glow, ticks, faders, knobs, meters, capsule boxes, divider)
    for i = 1, 5 do
        local cx = 222 + (i - 1) * 49
        if i == 5 then cx = cx + 4 end
        local isMaster = (i == 5)
        local trk = not isMaster and Looper.tracks[i] or nil
        local lvl = isMaster and Synth.masterVolume or trk.volume
        local sel = (Modes.mixTrack == i)
        local muted = not isMaster and trk.muted or false
        if not isMaster and SongM and SongM.pendingMutes[i] ~= nil then muted = SongM.pendingMutes[i] end
        local col = isMaster and C.SILVER or self:trackColor(i)
        local label = isMaster and "MST" or (trk.shortName or trk.name)

        mixCx[i], mixLvl[i], mixMuted[i], mixCol[i], mixLabel[i] = cx, lvl, muted, col, label
        mixSmall[i] = (fs:getWidth(label) <= 40)

        if sel then
            local gx = self:glide("mixTrack", cx)
            self:setColor(col, 0.08)
            love.graphics.rectangle("fill", gx - 22, 94, 44, 220, 5, 5)
            self:mockGlowRect(gx - 22, 94, 44, 220, 5, moon, 0.8)
        end

        for k = 0, 10 do
            local y = bot - k * travel / 10
            local major = (k % 5 == 0)
            self:setColor(C.SILVER, major and 0.45 or 0.18)
            love.graphics.line(cx - 12 - (major and 4 or 2), y, cx - 12, y)
        end
        self:setColor(C.GRID)
        love.graphics.rectangle("fill", cx - 5, top - 4, 4, travel + 8, 2, 2)

        local ly = bot - travel * clamp(lvl, 0, 1)
        if not muted then
            self:setColor(col, 0.18)
            love.graphics.rectangle("fill", cx - 7, ly, 8, bot - ly + 2, 3, 3)
            self:setColor(col)
            love.graphics.rectangle("fill", cx - 5, ly, 4, bot - ly + 2, 2, 2)
        end

        local kc = muted and C.DIM or (sel and C.TEXT or col)
        self:setColor(C.BG)
        love.graphics.rectangle("fill", cx - 12, ly - 4, 18, 8, 2, 2)
        self:setColor(kc)
        love.graphics.rectangle("line", cx - 12, ly - 4, 18, 8, 2, 2)
        love.graphics.line(cx - 8, ly, cx + 2, ly)

        local m = isMaster and Synth.meters.master or Synth.meters[i]
        local hot = isMaster and m.peak > Synth.METER_HOT
        self:setColor(C.PANEL_HI)
        love.graphics.rectangle("fill", cx + 9, top - 4, 3, travel + 8, 1, 1)
        local mh = math_floor((travel + 8) * math.min(1, m.level))
        if mh > 0 then
            self:setColor(hot and C.RED or C.TEXT, 0.85)
            love.graphics.rectangle("fill", cx + 9, bot + 4 - mh, 3, mh, 1, 1)
        end
        local ph = math_floor((travel + 8) * math.min(1, m.peak))
        if ph > 1 then
            self:setColor(hot and C.RED or col)
            love.graphics.rectangle("fill", cx + 8, bot + 4 - ph - 1, 5, 2)
        end

        -- Mute / OUT capsule shape
        local capFill = (not isMaster and muted) and C.RED or C.PANEL_HI
        local capStroke = (not isMaster and muted) and C.RED or C.GRID
        self:setColor(capFill)
        love.graphics.rectangle("fill", cx - 14, 286, 28, 16, 8, 8)
        self:setColor(capStroke)
        love.graphics.rectangle("line", cx - 14, 286, 28, 16, 8, 8)
    end
    self:setColor(C.SILVER, 0.18)
    love.graphics.line(398, 104, 398, 300)

    -- Pass 2A: fontSmall channel labels
    love.graphics.setFont(fs)
    for i = 1, 5 do
        if mixSmall[i] then
            local label = mixLabel[i]
            self:setColor(mixMuted[i] and C.DIM or mixCol[i])
            love.graphics.print(label, math_floor(mixCx[i] - fs:getWidth(label) * 0.5), 100)
        end
    end

    -- Pass 2B: fontTiny (wide channel labels, volume percentages, capsule labels)
    love.graphics.setFont(ft)
    local capTy = math_floor(286 + (16 - self:lineHeight(ft)) * 0.5)
    for i = 1, 5 do
        local cx = mixCx[i]
        if not mixSmall[i] then
            local label = mixLabel[i]
            self:setColor(mixMuted[i] and C.DIM or mixCol[i])
            love.graphics.print(label, math_floor(cx - ft:getWidth(label) * 0.5), 100)
        end
        local v = tostring(math_floor(mixLvl[i] * 100 + 0.5))
        self:setColor((Modes.mixTrack == i) and C.TEXT or C.MUTED)
        love.graphics.print(v, math_floor(cx - ft:getWidth(v) * 0.5), 268)

        local isMaster = (i == 5)
        local capTxt = isMaster and "OUT" or (mixMuted[i] and "M" or "ON")
        local capCol = isMaster and C.SILVER or (mixMuted[i] and C.BG or C.MUTED)
        self:setColor(capCol)
        love.graphics.print(capTxt, math_floor(cx - ft:getWidth(capTxt) * 0.5), capTy)
    end
end

end
