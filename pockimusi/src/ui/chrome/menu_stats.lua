-- ============================================================================
-- src/ui/chrome/menu_stats.lua — MENU -> MY STATS (src/stats.lua)
-- (part of src/ui/chrome.lua: adds Chrome:drawMenuStats())
--
-- On the silver menu plate, so it reads as a page apart; colour only where
-- it means an instrument (the race bars, the favourite, the busiest track).
--   RACE     instruments by notes played; the bars race on open (each with its
--            own pace, so they overtake) and settle into the real ranking
--   TALLIES  fifteen counters and favourites
-- LEFT / RIGHT (or L1 / R1) switch views, B runs the race again, A goes back.
-- ============================================================================

local Config = require("src.config")
local Menu   = require("src.menu")
local Stats  = require("src.stats")

local clamp      = Config.clamp
local math_floor, math_min, math_max = math.floor, math.min, math.max

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422
local RACE_SEC   = 2.4      -- how long the race runs
local MAX_ROWS   = 8

local function instName(id)
    local Instruments = require("src.instruments")
    local def = Instruments.byId[id] or (id == "lane" and Instruments:getDefinition("lane"))
    return (def and (def.name or def.shortName)) or tostring(id):upper()
end

local function instColor(id)
    return Config.INST_COLORS[id] or Config.COLORS.SILVER
end

local function soundName(id)
    if not id then return "-" end
    local Catalog = require("src.synth.catalog")
    local p = Catalog.PATCH_BY_ID[id]
    if p then return p.full or p.label or id end
    local d = Catalog.DRUM_BY_ID[id]
    if d then return ((d.full or d.short or id):gsub("^%d+%.%s*", "")) end
    local ok, Breaks = pcall(require, "src.breaks")
    local b = ok and type(Breaks) == "table" and Breaks.byId and Breaks.byId[id]
    if b then return (b.name or id):upper() end
    return (tostring(id):upper():gsub("_", " "))
end

local function fxName(id)
    if not id then return "-" end
    local def = require("src.synth.catalog").FX_BY_ID[id]
    return def and def.label or tostring(id):upper()
end

-- A fixed pace for each instrument (1.4 .. 4.6): high = fast start, then caught
local function paceOf(id)
    local h = 0
    for i = 1, #id do h = (h * 31 + id:byte(i)) % 997 end
    return 1.4 + (h % 33) / 10
end

-- View tabs in the title line: RACE · TALLIES, the current one bright
local function drawTabs(self)
    local C = Config.COLORS
    local font = self.fontSmall
    local labels = { "RACE", "TALLIES" }
    local xr = X + W - 48   -- clear of the frame's corner ornament
    for i = #labels, 1, -1 do
        local label = labels[i]
        local on = (Menu.statsView == label)
        local tw = font:getWidth(label)
        if on then
            self:setColor(C.SILVER, 0.16)
            love.graphics.rectangle("fill", xr - tw - 10, Y + 16, tw + 20, 18, 9, 9)
        end
        self:menuText(label, xr - tw, Y + 25, font, on and C.TEXT or C.DIM)
        xr = xr - tw - 26
    end
end

-- ---------------------------------------------------------------------------
-- RACE
-- ---------------------------------------------------------------------------
local raceRankCache = { data = nil, notes = -1, list = nil }
local function drawRace(self)
    local C = Config.COLORS
    local d = Stats.data or {}
    local list
    if raceRankCache.data == d and raceRankCache.notes == (d.notes or 0) and raceRankCache.list then
        list = raceRankCache.list
    else
        list = Stats:ranking()
        raceRankCache.data = d
        raceRankCache.notes = d.notes or 0
        raceRankCache.list = list
    end
    local bx, bw = X + 22, W - 44
    local top = Y + 62

    self:menuText("NOTES PLAYED, BY INSTRUMENT", bx, top, self.fontTiny, C.MUTED)
    self:menuTextRight(string.format("%s NOTES   ·   %s THIS SESSION",
        Stats.formatCount(d.notes or 0), Stats.formatCount(Stats.sessionNotes or 0)),
        bx + bw, top, self.fontSmall, C.SILVER)

    if #list == 0 then
        local cy = Y + H * 0.5 - 6
        self:drawStarGlint(X + W * 0.5, cy - 34, 9, C.SILVER, 0.8)
        local a = "NO NOTES YET"
        self:menuText(a, X + (W - self.fontLarge:getWidth(a)) * 0.5, cy, self.fontLarge, C.TEXT)
        local b = "PLAY A FEW AND THE INSTRUMENTS START RACING"
        self:menuText(b, X + (W - self.fontSmall:getWidth(b)) * 0.5, cy + 26, self.fontSmall, C.MUTED)
        return
    end

    local anim = not (self.mockOpt and self.mockOpt.MOTION == "OFF")
    local p = anim and clamp((Menu.statsAge or 0) / RACE_SEC, 0.0, 1.0) or 1.0
    local dt = (love.timer and love.timer.getDelta and love.timer.getDelta()) or (1 / 60)
    local lerpK = anim and (1 - 0.75 ^ (dt * 60)) or 1.0
    local maxNotes = list[1].notes
    local shown = math_min(#list, MAX_ROWS)

    -- Each bar's value now; the live order follows them (overtakes)
    local live = {}
    for i = 1, shown do
        local e = list[i]
        local v = e.notes * (1 - (1 - p) ^ paceOf(e.id))
        live[i] = { id = e.id, notes = e.notes, v = v }
    end
    table.sort(live, function(a, b)
        if a.v ~= b.v then return a.v > b.v end
        return a.notes > b.notes
    end)

    local rowH = 36
    local y0 = top + 22
    local nameX, barX = bx + 30, bx + 156
    local barW = bx + bw - 64 - barX
    self.statsRowY = self.statsRowY or {}
    local rowY = self.statsRowY
    if (Menu.statsAge or 0) < 0.05 then for k in pairs(rowY) do rowY[k] = nil end end

    for rank, e in ipairs(live) do
        local target = y0 + (rank - 1) * rowH
        local y = rowY[e.id] or target
        y = y + (target - y) * lerpK
        if math.abs(target - y) < 0.5 then y = target end
        rowY[e.id] = y
        local cy = y + rowH * 0.5
        local col = instColor(e.id)

        self:menuText(tostring(rank), bx + 4, cy, self.fontMed, rank == 1 and C.TEXT or C.DIM)
        self:menuText(self:fitText(instName(e.id), self.fontSmall, barX - nameX - 10), nameX, cy, self.fontSmall, col)

        -- the lane, then the bar
        self:setColor(C.GRID, 0.6)
        love.graphics.rectangle("fill", barX, cy - 1, barW, 2)
        local w = math_max(3, barW * (e.v / maxNotes))
        self:setColor(col, 0.22)
        love.graphics.rectangle("fill", barX, cy - 9, w, 18, 4, 4)
        self:setColor(col, 0.9)
        love.graphics.rectangle("fill", barX, cy - 6, w, 12, 3, 3)
        if rank == 1 and p >= 1 then
            self:drawStarGlint(barX + w, cy, 8, C.TEXT, 0.9)
        end
        self:menuText(Stats.formatCount(math_floor(e.v + 0.5)), barX + w + 12, cy, self.fontSmall, C.TEXT)
    end

    if #list > shown then
        local more = string.format("+%d MORE", #list - shown)
        self:menuTextRight(more, bx + bw, y0 + shown * rowH + 4, self.fontTiny, C.DIM)
    end
end

-- ---------------------------------------------------------------------------
-- TALLIES
-- ---------------------------------------------------------------------------
local function tiles(self)
    local d = Stats.data or {}
    local favInst, favInstN = Stats.top(d.notesBy)
    local favSound, favSoundN = Stats.top(d.soundBy)
    local favFx, favFxN = Stats.top(d.fxOn)
    local favKey, favKeySec = Stats.top(d.keySec)
    local busiest, busiestN = 1, 0
    for s = 1, 4 do
        local n = (d.trackNotes or {})[s] or 0
        if n > busiestN then busiest, busiestN = s, n end
    end
    local nb = d.notesBy or {}
    local chords = (nb.harp or 0) + (nb.strum or 0) + (nb.lane or 0)
    local trackNames = { "TRACK 1", "TRACK 2", "TRACK 3", "TRACK 4" }

    return {
        { label = "NOTES PLAYED", value = Stats.formatCount(d.notes or 0),
          sub = Stats.formatCount(Stats.sessionNotes or 0) .. " THIS SESSION" },
        { label = "TIME JAMMING", value = Stats.formatTime(d.jamSec or 0),
          sub = "APP OPEN " .. Stats.formatTime(d.appSec or 0) },
        { label = "LONGEST JAM", value = Stats.formatTime(d.longestJam or 0), sub = "WITHOUT STOPPING" },

        { label = "BENDS", value = Stats.formatCount(d.bends or 0), sub = "D-PAD WHILE HOLDING" },
        { label = "LOOPS RECORDED", value = Stats.formatCount(d.loops or 0), sub = "TAKES THAT KEPT NOTES" },
        { label = "CHORDS PLAYED", value = Stats.formatCount(chords), sub = "HARP, STRUM AND CHORDS" },

        { label = "FAVOURITE INSTRUMENT", value = favInst and instName(favInst) or "-",
          col = favInst and instColor(favInst) or nil,
          sub = favInst and (Stats.formatCount(favInstN) .. " NOTES") or "PLAY SOMETHING" },
        { label = "FAVOURITE SOUND", value = favSound and soundName(favSound) or "-",
          sub = favSound and (Stats.formatCount(favSoundN) .. " NOTES") or "-" },
        { label = "FAVOURITE EFFECT", value = favFx and fxName(favFx) or "-",
          sub = favFx and string.format("SWITCHED ON %d TIME%s", favFxN, favFxN == 1 and "" or "S") or "NONE YET" },

        { label = "BUSIEST TRACK", value = busiestN > 0 and trackNames[busiest] or "-",
          col = busiestN > 0 and self:trackColor(busiest) or nil, tracks = d.trackNotes,
          sub = busiestN > 0 and (Stats.formatCount(busiestN) .. " NOTES") or "-" },
        { label = "HOME KEY", value = favKey or "-",
          sub = favKey and (Stats.formatTime(favKeySec) .. " IN IT") or "PLAY TO FIND OUT" },
        { label = "FASTEST BPM", value = (d.fastestBpm or 0) > 0 and tostring(d.fastestBpm) or "-",
          sub = "WHILE PLAYING" },

        { label = "DAYS PLAYED", value = Stats.formatCount(d.days or 0),
          sub = d.firstDay and ("SINCE " .. d.firstDay) or "-" },
        { label = "PATTERNS SAVED", value = string.format("%d / 26", Menu.statsPatterns or 0), sub = "SLOTS A-Z" },
        { label = "SONGS  ·  WAVS", value = string.format("%d  ·  %d", d.songs or 0, d.exports or 0),
          sub = "RECORDED  ·  EXPORTED" },
    }
end

local function drawTallies(self)
    local C = Config.COLORS
    local list = tiles(self)
    local bx, bw = X + 22, W - 44
    local top = Y + 56
    local cols, rows, gx, gy = 3, 5, 8, 6
    local tw = (bw - (cols - 1) * gx) / cols
    local th = math_floor((Y + H - 40 - top - (rows - 1) * gy) / rows)

    for i, t in ipairs(list) do
        local c = (i - 1) % cols
        local r = math_floor((i - 1) / cols)
        local x = bx + c * (tw + gx)
        local y = top + r * (th + gy)
        -- tiles appear one after another on open (unless MOTION is OFF)
        local anim = not (self.mockOpt and self.mockOpt.MOTION == "OFF")
        local a = anim and clamp(((Menu.statsAge or 0) - (i - 1) * 0.03) / 0.25, 0.0, 1.0) or 1.0
        self:setColor(C.PANEL, 0.85 * a)
        love.graphics.rectangle("fill", x, y, tw, th, 5, 5)
        self:setColor(t.col or C.GRID, (t.col and 0.55 or 1.0) * a)
        love.graphics.rectangle("line", x, y, tw, th, 5, 5)

        self:menuText(t.label, x + 10, y + 11, self.fontTiny, C.MUTED, a)
        local vw = tw - 20
        if t.tracks then vw = tw - 62 end
        self:menuText(self:fitText(t.value, self.fontMed, vw), x + 10, y + th * 0.5 + 2, self.fontMed, t.col or C.TEXT, a)
        self:menuText(self:fitText(t.sub or "", self.fontTiny, tw - 20), x + 10, y + th - 11, self.fontTiny, C.DIM, a)

        -- busiest track: four little bars in the tracks' colours
        if t.tracks then
            local maxN = 1
            for s = 1, 4 do maxN = math_max(maxN, t.tracks[s] or 0) end
            for s = 1, 4 do
                local bh = math_max(2, (th - 22) * ((t.tracks[s] or 0) / maxN))
                local mx = x + tw - 48 + (s - 1) * 10
                self:setColor(self:trackColor(s), 0.85 * a)
                love.graphics.rectangle("fill", mx, y + th - 10 - bh, 6, bh, 2, 2)
            end
        end
    end
end

function Chrome:drawMenuStats()
    self:drawMenuFrame("STATS", nil)
    drawTabs(self)
    if Menu.statsView == "TALLIES" then
        drawTallies(self)
    else
        drawRace(self)
    end
    self:drawMenuFooter("LEFT / RIGHT  RACE · TALLIES     B  RACE AGAIN     A  BACK")
end

end
