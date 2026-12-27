-- ============================================================================
-- src/ui/chrome/corners.lua — The CORNERS layout (Phase O1, TEST: SCREEN LAYOUT)
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- "D with the gaps closed" from the 2026-12-03 layout mockups:
--   top bar  the four shoulder buttons in its corners, the way they sit on the
--            device (L2 · L1 left, R1 · R2 right), in cells tinted with the
--            page's colour; tempo, key, beat dots, loop length and the chord
--            in the middle
--   stage    shorter: no hint strip inside it, no shoulder chips on it
--   chords   track C's strip, as thin as CLASSIC's, on its own under the stage
--   deck     the four lanes, as before
--   floor    the hands' bar at the bottom: SELECT stepping through the
--            tracks, then the page's hints, the menu on the right; a toast
--            takes the hints' place beside the tracks
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Input       = require("src.input")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Harmony     = require("src.harmony")
local Display     = require("src.ui.display")

local math_floor = math.floor
local math_max   = math.max
local clamp      = Config.clamp

return function(Chrome)

-- Where things sit in each layout (CLASSIC is today's screen)
Chrome.LAYOUTS = {
    CLASSIC = { stageH = 306, laneY = 359, laneH = 14, deckDy = 0, shelfY = 362 },
    -- the chord strip as thin as CLASSIC's (2026-12-03); the stage keeps the room
    CORNERS = { stageH = 281, laneY = 334, laneH = 14, deckDy = -25, shelfY = 335,
                floor = { y = 452, h = 23 } },
}

function Chrome:geom()
    local name = self.mockOpt and self.mockOpt.LAYOUT
    return self.LAYOUTS[name or "CLASSIC"] or self.LAYOUTS.CLASSIC
end

-- The shelf a settings page lays over the deck (Track page sounds, pickers)
function Chrome:shelfBox()
    return 8, self:geom().shelfY, 624, 112
end

-- Fill (in the colour already set) everything a shelf hides: the chord strip
-- and the deck, and the playhead's star that pokes out above them
function Chrome:coverDeck()
    local G = self:geom()
    if G.floor then
        local top = 50 + G.stageH + 1          -- just under the stage's frame
        love.graphics.rectangle("fill", 7, top, 626, G.floor.y - top)
    else
        love.graphics.rectangle("fill", 7, 357, 626, 119)
    end
end

local function K(...) return { "cap", { ... } } end

-- "L1+R1" -> the cap for both keys pressed together
local function capOf(keyStr)
    local keys = {}
    for k in keyStr:gmatch("[^+]+") do keys[#keys + 1] = k end
    return { "cap", keys }
end

-- A shoulder label ("L1: 1/4") as a hint, or nil when it does nothing here
local function shoulderHint(label, col)
    local key, text = label:match("^(%S+):%s*(.*)$")
    if not key or text == "-" or text == "" then return nil end
    return { g = { capOf(key) }, w = text, c = col }
end

-- TEST: TOASTS = QUIET. Toasts that only say what the corners or the floor
-- show already stay off the floor; the corners answer in their place (the L2
-- cell flashes on a latch and shows what a take kept; SELECT pulses at boot)
Chrome.QUIET_TOASTS = { "[REC] RECORD LATCHED", "COUNT-IN:", "RECORD STOPPED", "READY - TAP [SELECT]" }
Chrome.QUIET_FLASH = 0.5        -- seconds the L2 cell flashes after a latch
Chrome.QUIET_RESULT = 1.5       -- seconds it shows what the take kept
function Chrome:quietToasts()
    return self.mockOpt and self.mockOpt.TOASTS == "QUIET"
end

-- The showing toast's age in seconds if its text matches pattern (nil if not)
function Chrome:toastAge(pattern)
    if (Looper.toastTimer or 0) <= 0 then return nil end
    local text = Looper.toastText or ""
    if pattern and not text:find(pattern) then return nil end
    local Toast = require("src.toast")
    local dur = (Toast.duration and Toast.duration > 0) and Toast.duration or self.TOAST_TIME
    return math_max(0, dur - Looper.toastTimer), text
end

-- TEST: TRACK C MARK = TRIAD. Three small diamonds, the chord's three notes,
-- in the room of a digit, where the letter C would be
Chrome.TRIAD_W = 9
function Chrome:triadMark()
    return self.mockOpt and self.mockOpt.TRACKC == "TRIAD" and self.mockOpt.LAYOUT == "CORNERS"
end
function Chrome:drawTriadMark(cx, cy, col, s)
    s = s or 1
    local r = 1.9 * s
    self:drawDiamond(cx, cy - 2.4 * s, r, col)
    self:drawDiamond(cx - 2.7 * s, cy + 2.2 * s, r, col)
    self:drawDiamond(cx + 2.7 * s, cy + 2.2 * s, r, col)
end

-- ============================================================================
-- TOP BAR (y 6..44): shoulder corners, the music in the middle
-- ============================================================================
Chrome.CORNER_MID = 25          -- the top bar's centre line
Chrome.CORNER_PAD = 7           -- inside a corner cell
Chrome.CORNER_GAP = 6           -- between a cell's items, each side of a divider
local CELL_Y, CELL_H = 11, 28

-- Constant cap specs for cornerItems / drawTempoDoor / drawFloorTracks (avoid per-frame allocs)
local CAP_L2_G      = { K("L2") }
local CAP_R2_G      = { K("R2") }
local CAP_PLUS_R2_G = { "+", K("R2") }
local CAP_START_K   = { "START" }
local CAP_SELECT_K  = { "SELECT" }
local CORNER_R2_FX    = { g = CAP_R2_G, w = "LIVE FX", how = "hold", c = Config.COLORS.TEXT }
local CORNER_R2_ERASE = { g = CAP_PLUS_R2_G, w = "ERASE", c = Config.COLORS.TEXT }
local CORNER_TAG_REC  = { tag = "REC" }
local CORNER_TAG_SREC = { tag = "SONG REC" }
local CORNER_TAG_SARM = { tag = "ARMED" }
local CORNER_L2_REC   = { g = CAP_L2_G, w = "RECORD", c = Config.COLORS.TEXT }
local CORNER_L2_SREC  = { g = CAP_L2_G, w = "RECORD SONG", c = Config.COLORS.TEXT }
local CORNER_L2_STOP  = { g = CAP_L2_G, w = "STOP", c = Config.COLORS.TEXT }
local CORNER_L2_STOP_RED = { g = CAP_L2_G, w = "STOP", c = Config.COLORS.TEXT, cap = Config.COLORS.RED }
local CORNER_L2_STOP_REL = { g = CAP_L2_G, w = "STOP", how = "release", c = Config.COLORS.TEXT, cap = Config.COLORS.RED }
local CORNER_L2_CANCEL   = { g = CAP_L2_G, w = "CANCEL", c = Config.COLORS.TEXT }
local CORNER_L2_NO_NOTES = { g = CAP_L2_G, w = "NO NOTES", c = Config.COLORS.MUTED }
local CORNER_EMPTY = {}
local cornerLeftBuf, cornerRightBuf = {}, {}
local cornerTagCount = { tag = "" }
local cornerTakeItem = { g = CAP_L2_G, w = "", c = nil }

-- What the corners show on this page: left items, right items, the tint, and
-- whether the left cell turns red (recording). An item is a hint (as in the
-- footer's UNIFIED rows, c = the word's colour, cap = the cap's colour) or
-- { tag = "REC" }, a red dot and word that sits right up to the next item.
function Chrome:cornerItems(mode)
    if mode == "MENU_HOLD" then mode = self:stageMode(mode) end
    local C = Config.COLORS
    local Song = package.loaded["src.song"]
    local sl = Looper.activeTrack
    local track = Looper.tracks[sl]
    local def, state = Instruments:getTrackInstrument(sl)
    local playMode = self:isPlayMode(mode)
    local songPage = Song and Song.page and playMode
    local instCol = songPage and C.SONG or self:trackColor(sl)
    local tint = self:getAccent(mode, instCol)
    -- the menu has its own keys; the Track page's pill has L1 / R1 on it
    if mode == "MENU" or (mode == "TRACK" and not (Song and Song.page)) then
        return CORNER_EMPTY, CORNER_EMPTY, tint, false
    end
    local l1, r1 = self:shoulderLabels(def, state, track, mode)
    local L1, R1 = shoulderHint(l1, tint), shoulderHint(r1, tint)
    local left, right = cornerLeftBuf, cornerRightBuf
    local nl, nr, rec = 0, 0, false
    if playMode or mode == "FX" then
        local count = Modes:countInBeats()
        if Song and Song.recording then
            rec = true
            nl = nl + 1; left[nl] = CORNER_TAG_SREC
            nl = nl + 1; left[nl] = CORNER_L2_STOP_RED
        elseif Song and Song.armed then
            nl = nl + 1; left[nl] = CORNER_TAG_SARM
            nl = nl + 1; left[nl] = CORNER_L2_STOP
        elseif count and mode == "NORMAL" then
            cornerTagCount.tag = "COUNT-IN " .. count
            nl = nl + 1; left[nl] = cornerTagCount
            nl = nl + 1; left[nl] = CORNER_L2_CANCEL
        elseif mode == "REC_LATCH" then
            rec = true
            nl = nl + 1; left[nl] = CORNER_TAG_REC
            nl = nl + 1; left[nl] = CORNER_L2_STOP_RED
        elseif mode == "REC_HOLD" then
            rec = true
            nl = nl + 1; left[nl] = CORNER_TAG_REC
            nl = nl + 1; left[nl] = CORNER_L2_STOP_REL
        elseif songPage then
            nl = nl + 1; left[nl] = CORNER_L2_SREC
        else
            nl = nl + 1; left[nl] = CORNER_L2_REC
        end
        -- quiet toasts: just after RECORD STOPPED, the cell says what the take kept
        local age, text = self:toastAge("^RECORD STOPPED")
        if age and age < self.QUIET_RESULT and self:quietToasts() and nl == 1 then
            local n = tonumber(text:match("(%d+) NOTE"))
            if n then
                cornerTakeItem.w = "+" .. n .. (n == 1 and " NOTE" or " NOTES")
                cornerTakeItem.c = instCol
                left[1] = cornerTakeItem
            elseif text:find("NO NOTES") then
                left[1] = CORNER_L2_NO_NOTES
            end
        end
        if L1 then nl = nl + 1; left[nl] = L1 end
        if R1 then nr = nr + 1; right[nr] = R1 end
        nr = nr + 1; right[nr] = (mode == "REC_HOLD") and CORNER_R2_ERASE or CORNER_R2_FX
    else
        if L1 then nl = nl + 1; left[nl] = L1 end
        if R1 then nr = nr + 1; right[nr] = R1 end
    end
    for i = #left, nl + 1, -1 do left[i] = nil end
    for i = #right, nr + 1, -1 do right[i] = nil end
    return left, right, tint, rec
end

-- One corner cell from x; returns its width. dry = measure only
function Chrome:drawCornerCell(x, items, tint, rec, dry)
    local C = Config.COLORS
    local pad, gap = self.CORNER_PAD, self.CORNER_GAP
    local w = pad
    local function each(fn)
        local cx = x + pad
        for i, it in ipairs(items) do
            if i > 1 then
                if items[i - 1].tag then
                    cx = cx + 4
                else
                    cx = cx + gap
                    fn("sep", cx)
                    cx = cx + 1 + gap
                end
            end
            cx = fn(it, cx)
        end
        return cx
    end
    if dry then
        local f = self.fontTiny
        return each(function(it, cx)
            if it == "sep" then return cx end
            if it.tag then return cx + 10 + f:getWidth(it.tag) + 1 end
            return self:drawUnifiedHint(cx, it, it.cap or C.MUTED, true)
        end) + pad - x
    end
    w = self:drawCornerCell(x, items, tint, rec, true)
    local bg = rec and Config.shade(C.RED, 0.16) or Config.shade(tint, 0.13)
    local line = rec and C.RED or Config.shade(tint, 0.47)
    self:setColor(bg)
    love.graphics.rectangle("fill", x, CELL_Y, w, CELL_H, 4, 4)
    self:setColor(line)
    love.graphics.rectangle("line", x + 0.5, CELL_Y + 0.5, w - 1, CELL_H - 1, 4, 4)
    local mid = self.CORNER_MID
    self:atHintLine(mid, function()
        each(function(it, cx)
            if it == "sep" then
                self:setColor(rec and Config.shade(C.RED, 0.45) or Config.shade(tint, 0.47))
                love.graphics.rectangle("fill", cx, mid - 7, 1, 15)
                return cx
            end
            if it.tag then
                local f = self.fontTiny
                self:setColor(C.RED)
                love.graphics.circle("fill", cx + 3, mid, 3)
                love.graphics.setFont(f)
                self:printBold(it.tag, cx + 10, math_floor(mid - self:lineHeight(f) * 0.5))
                return cx + 10 + f:getWidth(it.tag) + 1
            end
            return self:drawUnifiedHint(cx, it, it.cap or C.MUTED)
        end)
    end)
    return w
end

-- TEST: TOP BAR MIDDLE (2026-12-03). FULL is the middle below. NO-CHORD drops
-- the chord pill (the chord strip shows the chord). PULSE is one line, tempo
-- and key, with one star that pulses in place of the beat dots and loop
-- length (the deck's playhead shows where you are). BARE: tempo and key alone.
-- PULSE is the default since 2026-12-04.
function Chrome:topMiddleStyle()
    return (self.mockOpt and self.mockOpt.TOPBAR) or "PULSE"
end

-- TEST: TOP BAR LINE. Under PULSE and BARE's one line, a faint line with a
-- diamond at each end: the Clock's door, which START's hold fills
function Chrome:topLineOn()
    local style = self:topMiddleStyle()
    return (style == "PULSE" or style == "BARE") and (self.mockOpt and self.mockOpt.LINE or "ON") == "ON"
end

-- PULSE's star, a dim diamond while stopped and red while recording.
-- TEST: TOP BAR STAR. ONE: only the bar's first beat swells, in the track's
-- colour; the other beats are a faint, steady glint. BEAT: a swell on every
-- beat, bigger and in the track's colour on the first
function Chrome:drawBeatPulse(cx, cy, instCol, rec)
    local C = Config.COLORS
    if not Looper.playing then
        self:drawDiamond(cx, cy, 2.2, C.DIM)
        return
    end
    local env = self:beatEnv()
    local isBar = ((Looper.currentBeat - 1) % 4 == 0)
    if (self.mockOpt and self.mockOpt.STAR or "ONE") == "ONE" then
        if isBar then
            self:drawStarGlint(cx, cy, 3 + 5 * env, rec and C.RED or instCol, 0.6 + 0.4 * env)
        else
            self:drawStarGlint(cx, cy, 2.6 + 0.6 * env, rec and C.RED or C.TEXT, 0.35 + 0.15 * env)
        end
        return
    end
    local col = rec and C.RED or (isBar and instCol or C.TEXT)
    local r = isBar and (4 + 4 * env) or (3 + 2.5 * env)
    self:drawStarGlint(cx, cy, r, col, 0.55 + 0.45 * env)
end

-- PULSE and BARE: one line. The tempo as the Clock page's dial shows it (the
-- number large, BPM small), the key in silver (colour is the tracks'), the
-- song's pattern, then PULSE's star at the right end
function Chrome:drawTopLine(x, pulse, dry)
    local C = Config.COLORS
    local Song = package.loaded["src.song"]
    local fs, ft, fm = self.fontSmall, self.fontTiny, self.fontMed
    local num, key = tostring(Looper.bpm), Theory:getKeyLabel()
    local slot
    if Song and Song:isOn() then slot = require("src.session").patternSlot or "-" end
    local numW, unitW = fm:getWidth(num), ft:getWidth("BPM")
    local textW = numW + 4 + unitW + 12 + fs:getWidth(key) + (slot and (9 + fs:getWidth(slot)) or 0)
    local w = textW + (pulse and 24 or 0)
    if dry then return w end
    local mid = self.CORNER_MID
    love.graphics.setFont(fm)
    self:setColor(C.TEXT)
    love.graphics.print(num, x, math_floor(mid - self:lineHeight(fm) * 0.5))
    local tx = x + numW + 4
    love.graphics.setFont(ft)
    self:setColor(C.MUTED)
    love.graphics.print("BPM", tx, math_floor(mid - self:lineHeight(ft) * 0.5) + 1)
    tx = tx + unitW + 12
    love.graphics.setFont(fs)
    local ty = math_floor(mid - self:lineHeight(fs) * 0.5)
    self:setColor(Config.shade(C.SILVER, 0.72))
    love.graphics.print(key, tx, ty)
    if slot then
        tx = tx + fs:getWidth(key) + 9
        self:setColor(C.SONG)
        self:printBold(slot, tx, ty)
    end
    if pulse then
        -- the star moves every frame while playing: drawn on top of the kept
        -- top bar (src/ui/panelcache.lua)
        local mode = self:stageMode(Modes.current or "NORMAL")
        self.panelCache:live(self.drawBeatPulse, self, x + textW + 16, mid, self:trackColor(Looper.activeTrack),
            mode == "REC_LATCH" or mode == "REC_HOLD")
    end
    return w
end

-- The middle: tempo and key over the beat dots and loop length; the chord
-- in a pill beside them. Returns the width (dry = measure only)
function Chrome:drawTopMiddle(x, withChord, dry)
    local style = self:topMiddleStyle()
    if style == "PULSE" or style == "BARE" then return self:drawTopLine(x, style == "PULSE", dry) end
    if style ~= "FULL" then withChord = false end
    local C = Config.COLORS
    local Song = package.loaded["src.song"]
    local fs, ft = self.fontSmall, self.fontTiny
    local mode = self:stageMode(Modes.current or "NORMAL")
    local sl = Looper.activeTrack
    local instCol = self:trackColor(sl)
    local bpm, key = string.format("%d BPM", Looper.bpm), Theory:getKeyLabel()
    local line1 = fs:getWidth(bpm) + 8 + fs:getWidth(key)
    local beats = Looper:getTotalBeats()
    local sp = (beats <= 8) and 8.5 or 5
    local songOn = Song and Song:isOn()
    local loop = (Looper.bars == 1) and "1 BAR" or (Looper.bars .. " BARS")
    if songOn then
        local Session = require("src.session")
        loop = (Session.patternSlot or "-") .. "  " .. loop
    end
    local dotsW = (beats - 1) * sp + 6
    local line2 = dotsW + 8 + ft:getWidth(loop)
    local tempoW = math_max(line1, line2)
    local laneCol = self:trackColor(Looper.LANE)
    local chord, chordFrom = Harmony:current()
    local name = Theory:chordName(chord)
    local chipW = 7 + ft:getWidth("CHORD") + 5 + fs:getWidth(name) + 1 + 7
    local w = tempoW + (withChord and (12 + chipW) or 0)
    if dry then return w end

    -- Pass 1: shapes (beat dots + chord pill box)
    local rec = mode == "REC_LATCH" or mode == "REC_HOLD"
    for b = 1, beats do
        local bx, by = x + 3 + (b - 1) * sp, 33
        local isBar = ((b - 1) % 4 == 0)
        if Looper.playing and Looper.currentBeat == b then
            self:drawStarGlint(bx, by, 7, rec and C.RED or C.TEXT, 1.0)
            self:drawDiamond(bx, by, 2, C.BG)
        else
            self:drawDiamond(bx, by, isBar and 3 or 1.8, isBar and instCol or C.DIM)
        end
    end
    local cx, cy
    if withChord then
        local h = 17
        cx, cy = x + tempoW + 12, self.CORNER_MID
        local y = math_floor(cy - h * 0.5)
        self:setColor(Config.shade(laneCol, 0.09))
        love.graphics.rectangle("fill", cx, y, chipW, h, h * 0.5, h * 0.5)
        self:setColor(Config.shade(laneCol, 0.42))
        love.graphics.rectangle("line", cx + 0.5, y + 0.5, chipW - 1, h - 1, h * 0.5, h * 0.5)
    end

    -- Pass 2A: fontSmall (bpm, key, chord name)
    love.graphics.setFont(fs)
    self:setColor(C.TEXT)
    love.graphics.print(bpm, x, 12)
    self:setColor(C.CYAN)
    love.graphics.print(key, x + fs:getWidth(bpm) + 8, 12)
    if withChord then
        self:setColor(chordFrom == "tonic" and Config.shade(laneCol, 0.6) or laneCol)
        self:printBold(name, cx + 7 + ft:getWidth("CHORD") + 5, math_floor(cy - self:lineHeight(fs) * 0.5))
    end

    -- Pass 2B: fontTiny (loop length, CHORD label)
    love.graphics.setFont(ft)
    self:setColor(songOn and C.SONG or C.MUTED)
    love.graphics.print(loop, math_floor(x + dotsW + 8), math_floor(33 - self:lineHeight(ft) * 0.5))
    if withChord then
        self:setColor(Config.shade(laneCol, 0.72))
        self:printBold("CHORD", cx + 7, math_floor(cy - self:lineHeight(ft) * 0.5))
    end
    return w
end

-- TEST: TEMPO DOOR. The tempo block is what the Clock page edits, so it shows
-- the way in: while START is held it's outlined and a line fills under it
-- (full once the page is open), along TOP BAR LINE's line when that's on. ON
-- also keeps a START cap beside it. x = the tempo block's left, capW = the
-- room left of it for the cap
local DOOR_LINE_Y = 37
function Chrome:drawTempoDoor(x, capW, door, mode)
    local C = Config.COLORS
    local col = Config.MODE_COLORS.TRANSPORT or C.SILVER
    local Menu = package.loaded["src.menu"]
    local frac
    if door == "OFF" then
        frac = nil
    elseif mode == "TRANSPORT" then
        frac = 1
    elseif Input.down.START and not Input.down.SELECT and not Input.comboUsed.START
            and not (Menu and Menu:isActive()) then
        local grace = 0.055
        if Input.startHoldTime >= grace then
            frac = clamp((Input.startHoldTime - grace) / (Modes.TRANSPORT_HOLD - grace), 0, 1)
        end
    end
    -- let go early, the line drains back
    local now = love.timer.getTime()
    local drain
    if frac then
        self.doorFrac, self.doorT = frac, now
    elseif self.doorFrac and self:motionOn() then
        drain = self.doorFrac * (1 - self.easeOut((now - self.doorT) / self.MOVE_TIME))
        if drain <= 0 then self.doorFrac, drain = nil, nil end
    end
    local tempoW = self:drawTopMiddle(0, false, true)
    local x0, x1 = x - capW - 5, x + tempoW + 6
    if self:topLineOn() then
        self:setColor(C.SILVER, 0.16)
        love.graphics.rectangle("fill", x0 + 4, DOOR_LINE_Y, x1 - x0 - 8, 1.5)
        if not frac then
            local dc = Config.shade(C.SILVER, 0.35)
            self:drawDiamond(x0 + 1, DOOR_LINE_Y + 0.75, 1.6, dc)
            self:drawDiamond(x1 - 1, DOOR_LINE_Y + 0.75, 1.6, dc)
        end
    end
    if door == "OFF" then return end
    if drain then
        self:setColor(col)
        love.graphics.rectangle("fill", x0 + 4, DOOR_LINE_Y, (x1 - x0 - 8) * drain, 1.5)
    end
    if frac then
        self:setColor(col, 0.08)
        love.graphics.rectangle("fill", x0, 9, x1 - x0, 32, 6, 6)
        self:setColor(col, 0.85)
        love.graphics.rectangle("line", x0 + 0.5, 9.5, x1 - x0 - 1, 31, 6, 6)
        self:setColor(col)
        love.graphics.rectangle("fill", x0 + 4, DOOR_LINE_Y, (x1 - x0 - 8) * frac, 1.5)
    end
    if door == "ON" then
        self:atHintLine(self.CORNER_MID, function()
            self:drawUnifiedCap(x - capW, CAP_START_K, frac and col or Config.shade(col, 0.6), false, frac)
        end)
    end
end

-- The L2 cell flashes red just after record latches (quiet toasts)
function Chrome:drawLatchFlash(w)
    local C = Config.COLORS
    local age = self:quietToasts() and self:toastAge("^%[REC%] RECORD LATCHED")
    if not age or age >= self.QUIET_FLASH then return end
    local a = 1 - age / self.QUIET_FLASH
    self:setColor(C.RED, 0.9 * a)
    love.graphics.setLineWidth(2)
    love.graphics.rectangle("line", 11, 9, w + 4, 32, 6, 6)
    self:setColor(C.RED, 0.3 * a)
    love.graphics.setLineWidth(4)
    love.graphics.rectangle("line", 8.5, 6.5, w + 9, 37, 8, 8)
    love.graphics.setLineWidth(1)
end

-- Where the top bar's middle starts: centred on the screen, under the stage's
-- title, wherever the corner cells end; nudged aside only when a cell would
-- touch it (a long one, as while recording). lx, rx = the cells' inner edges
function Chrome:topMiddleLeft(lx, rx, w)
    if rx - lx - 16 < w then
        return math_floor((lx + rx - w) * 0.5)
    end
    local x = math_floor(320 - w * 0.5)
    return math_max(lx + 8, math.min(x, rx - 8 - w))
end

function Chrome:drawCornersTopBar()
    local C = Config.COLORS
    local Menu = package.loaded["src.menu"]
    local rawMode = Modes.current or "NORMAL"
    local mode = (rawMode == "MENU" and Menu and Menu.open) and "MENU" or self:stageMode(rawMode)
    self:drawFrame(8, 6, 624, 38, C.GRID, 1)
    local left, right, tint, rec = self:cornerItems(mode)
    local lx, rx = 14, 626
    if #left > 0 then
        local w = self:drawCornerCell(13, left, tint, rec)
        self:drawLatchFlash(w)
        lx = 13 + w
    end
    if #right > 0 then
        local w = self:drawCornerCell(0, right, tint, false, true)
        rx = 627 - w
        self:drawCornerCell(rx, right, tint, false)
    end
    -- the middle, centred on the screen (the chord pill goes first when it
    -- doesn't fit), with room for the door's START cap
    local door = self.mockOpt and self.mockOpt.DOOR or "OFF"
    local capW = (door == "ON") and (self:drawUnifiedCap(0, CAP_START_K, C.MUTED, true) + 9) or 0
    local room = rx - lx - 16 - capW
    local wChord = self:drawTopMiddle(0, true, true)
    local withChord = wChord <= room
    local w = (withChord and wChord or self:drawTopMiddle(0, false, true)) + capW
    local x = self:topMiddleLeft(lx, rx, w) + capW
    self:drawTempoDoor(x, capW, door, mode)
    self:drawTopMiddle(x, withChord)
end

-- ============================================================================
-- FLOOR (y 452..475): tracks, the page's hints, the menu; toasts beside the
-- tracks
-- ============================================================================
Chrome.FLOOR_HINTS = {
    NORMAL      = { { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("START") }, w = "PAUSE", stopped = "PLAY", held = "CLOCK" } },
    NORMAL_SONG = { { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("START") }, w = "PAUSE", stopped = "PLAY", held = "CLOCK" } },
    MENU_HOLD   = { { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("START") }, w = "PAUSE", stopped = "PLAY", held = "CLOCK" } },
    REC_LATCH   = { { g = { K("L2") }, w = "PUNCH-IN", how = "hold", cap = "rec", c = Config.COLORS.TEXT },
                    { g = { K("L2", "R2") }, w = "ERASE", how = "hold", cap = "rec", c = Config.COLORS.TEXT } },
    REC_HOLD    = {},           -- +R2 ERASE is in the right corner, with R2
}
Chrome.FLOOR_MENU = { g = { K("SELECT", "START") }, w = "MENU", how = "hold" }
-- Rows that start with the tracks (SELECT steps through them), and those that
-- end with the menu
local TRACK_ROWS = { NORMAL = true, NORMAL_SONG = true, MENU_HOLD = true, REC_LATCH = true, REC_HOLD = true,
                     SONG = true, SONG_POINT = true, SONG_WRITE = true, SONG_WRITE_POINT = true }
local MENU_ROWS = { NORMAL = true, NORMAL_SONG = true, MENU_HOLD = true, REC_LATCH = true,
                    SONG = true, SONG_POINT = true, SONG_WRITE = true }
-- Pages whose hints stay up even while a toast is showing (as the footer's)
local HELD_PAGES = { TRACK = true, MIX = true, TRANSPORT = true, ERASE = true, NEW = true, FX = true }

local function isEither(h)
    local g = h.g
    return #g == 3 and type(g[1]) == "table" and g[1][1] == "cap" and g[1][2][1] == "L1" and g[2] == "/"
end
local function isSelectTap(h)
    local g = h.g
    return #g == 1 and type(g[1]) == "table" and g[1][1] == "cap" and #g[1][2] == 1 and g[1][2][1] == "SELECT"
        and h.how == nil
end

-- TEST: CLOCK HINT. With nothing pressed for a while, the floor's hold hint
-- takes turns between HOLD SELECT SOUND and HOLD START CLOCK (as the footer's
-- idle row does; both don't fit beside START PAUSE), so the Clock is on
-- screen without a START cap in the top bar
local IDLE_CLOCK = { g = { K("START") }, w = "CLOCK", how = "hold" }
function Chrome:idleClockTurn()
    if (self.mockOpt and self.mockOpt.CLOCKHINT or "IDLE") ~= "IDLE" then return false end
    local idle = self:hintIdleTime()
    if idle < self.HINT_IDLE_AFTER then return false end
    return math_floor((idle - self.HINT_IDLE_AFTER) / self.HINT_IDLE_SWAP) % 2 == 0
end

-- TEST: UNDO HINT = TAKE. For a few seconds after a take that kept notes, the
-- floor's hold hint says how to undo it (src/modes.lua: Modes.undoHint)
local UNDO_TAKE = { g = { K("L2", "R2"), "+", { "dpad", "L" } }, w = "UNDO", how = "hold" }
function Chrome:undoTakeHint()
    return (self.mockOpt and self.mockOpt.UNDOHINT or "TAKE") == "TAKE" and (Modes.undoHint or 0) > 0
end

-- The hints for the floor on this page: the floor's own rows, or the footer's
-- UNIFIED row without what the corners or the track list already say
function Chrome:floorHints(key, mode, def)
    local own = self.FLOOR_HINTS[key]
    if own then
        if (key == "NORMAL" or key == "NORMAL_SONG") and self:undoTakeHint() then
            return { UNDO_TAKE, own[2] }
        end
        if (key == "NORMAL" or key == "NORMAL_SONG") and self:idleClockTurn() then
            return { IDLE_CLOCK, own[2] }
        end
        return own
    end
    local hintKey = key
    if mode == "TRACK" and key ~= "SONG_ROWS" then
        if Modes.trackPage.pending then hintKey = "TRACK_SWAP"
        elseif def and def.NO_FX then hintKey = "TRACK_LANE" end
    end
    local src = self.FOOTER_HINTS3[hintKey] or self.FOOTER_HINTS3.NORMAL
    local out = {}
    for _, h in ipairs(src) do
        local skip = (mode ~= "TRACK" and isEither(h)) or (TRACK_ROWS[key] and isSelectTap(h))
        if not skip then out[#out + 1] = h end
    end
    return out
end

local floorStopsBuf = {}
local floorSongStopsBuf = { 0, "S" }
local floorSongPageStops = { "S", 0 }

-- The stops SELECT steps through: 1 2 3 4 C, or in song mode the track and S
-- (from S, track C)
function Chrome:floorStops()
    local Song = package.loaded["src.song"]
    if Song and Song:isOn() then
        if Song.page then
            floorSongPageStops[2] = Looper.LANE
            return floorSongPageStops, "S"
        end
        floorSongStopsBuf[1] = Looper.activeTrack
        return floorSongStopsBuf, Looper.activeTrack
    end
    local n = #Looper.tracks
    for i = 1, n do floorStopsBuf[i] = i end
    for i = #floorStopsBuf, n + 1, -1 do floorStopsBuf[i] = nil end
    return floorStopsBuf, Looper.activeTrack
end

-- SELECT, then the stops: the one you're on as a chip with its name, the rest
-- as their number in their colour. Returns where it ended (dry = measure)
function Chrome:drawFloorTracks(x, mid, dry)
    local C = Config.COLORS
    local fs = self.fontSmall
    local x0 = x
    -- quiet toasts: at boot SELECT and the stops pulse in place of READY - TAP [SELECT]
    local bootAge = not dry and self:quietToasts() and self:toastAge("^READY %- TAP %[SELECT%]")
    local pulse = bootAge and (0.5 - 0.5 * math.cos(bootAge * 2 * math.pi / 1.2)) * clamp(Looper.toastTimer / 0.3, 0, 1)
    if dry then
        x = x + self:drawUnifiedCap(x, CAP_SELECT_K, C.MUTED, true) + 7
    else
        x = x + self:drawUnifiedCap(x, CAP_SELECT_K, (pulse and pulse > 0.5) and C.TEXT or C.MUTED) + 7
    end
    local triad = self:triadMark()
    local stops, active = self:floorStops()
    for i, s in ipairs(stops) do
        if i > 1 then x = x + 7 end
        local col, num, name
        if s == "S" then
            col, num, name = C.SONG, "S", "SONG"
        else
            local t = Looper.tracks[s]
            col, num = self:trackColor(s), Looper:slotLabel(s)
            -- track C as its strip names it
            name = (t and t.isLane) and "CHORDS" or (t and (t.shortName or t.name) or "TRK")
        end
        local mark = triad and s == Looper.LANE
        if s == active then
            local text = mark and name or (num .. " " .. name)
            local w = 6 + 8 + 5 + fs:getWidth(text) + 6
            if not dry then
                self.floorChipX = x + 10       -- the star's stop, for the next track's move
                local h = 17
                local y = math_floor(mid - h * 0.5)
                self:setColor(Config.shade(col, 0.24))
                love.graphics.rectangle("fill", x, y, w, h, 3, 3)
                self:setColor(col)
                love.graphics.rectangle("fill", x, y + 2, 2, h - 4, 1, 1)
                if mark then
                    self:drawTriadMark(x + 10, mid, col)
                else
                    self:drawStarGlint(x + 10, mid, 4.5, col, 1.0)
                end
                love.graphics.setFont(fs)
                self:setColor(C.TEXT)
                love.graphics.print(text, x + 19, math_floor(mid - self:lineHeight(fs) * 0.5))
            end
            x = x + w
        elseif mark then
            -- the mark alone, as wide as a diamond and a digit
            if not dry then self:drawTriadMark(x + 5, mid, col) end
            x = x + self.TRIAD_W + 2
        else
            if not dry then
                self:drawDiamond(x + 2.5, mid, 2.2, col)
                love.graphics.setFont(fs)
                self:setColor((s == "S" or s == Looper.LANE) and col or C.MUTED)
                self:printBold(num, x + 8, math_floor(mid - self:lineHeight(fs) * 0.5))
            end
            x = x + 8 + fs:getWidth(num) + 1
        end
    end
    if pulse and pulse > 0 then
        self:setColor(C.TEXT, 0.5 * pulse)
        love.graphics.setLineWidth(1.5)
        love.graphics.rectangle("line", x0 - 3, mid - 10, x - x0 + 6, 20, 5, 5)
        self:setColor(C.TEXT, 0.15 * pulse)
        love.graphics.setLineWidth(4)
        love.graphics.rectangle("line", x0 - 4, mid - 11, x - x0 + 8, 22, 6, 6)
        love.graphics.setLineWidth(1)
    end
    return x
end

-- The line under a floor toast that drains while it stays
local function drawToastDrain(self, x, y, w, col)
    local Toast = require("src.toast")
    local dur = (Toast.duration and Toast.duration > 0) and Toast.duration or self.TOAST_TIME
    local frac = clamp(Looper.toastTimer / dur, 0, 1)
    self:setColor(col)
    love.graphics.rectangle("fill", x, y, w * frac, 1.5)
end

-- A toast beside the tracks: its icon, bold title, optional detail and cap
-- glyph hint, and a line under it that drains while it stays
-- With MOTION it comes up out of the floor and sinks back.
function Chrome:drawFloorToast(x, right, mid, y, h, instCol)
    local Toast = require("src.toast")
    local left = Looper.toastTimer
    local age = (Toast.duration or left) - left
    local up = self:motionOn() and (age < self.MOVE_TIME or left < 0.15)
    if not up then return self:drawFloorToastAt(x, right, mid, y, h, instCol) end
    local sink = clamp(1 - left / 0.15, 0, 1)
    local dy = math_floor((1 - self.easeOut(age / self.MOVE_TIME) + sink * sink) * h * 0.9 + 0.5)
    local clip = Display:pushClip(x - 2, y + 1, right - x + 4, h - 2)
    love.graphics.push()
    love.graphics.translate(0, dy)
    self:drawFloorToastAt(x, right, mid, y, h, instCol)
    love.graphics.pop()
    Display:popClip(clip)
end

function Chrome:drawFloorToastAt(x, right, mid, y, h, instCol)
    local C = Config.COLORS
    local Toast = require("src.toast")
    local kind, col, title, detail = self:readToast(Looper.toastText, instCol)
    self:drawToastIcon(kind, x + 7, mid, col)
    local fs = self.fontSmall
    local tx = x + 19
    local textRight = right
    local hint = Toast.hint
    if hint then
        local hw = 0
        self:atHintLine(mid, function() hw = self:drawUnifiedHint(0, hint, C.MUTED, true) end)
        if right - tx > hw + 72 then
            local hx = math_floor(right - hw)
            self:atHintLine(mid, function() self:drawUnifiedHint(hx, hint, C.MUTED) end)
            textRight = hx - 10
        end
    end
    love.graphics.setFont(fs)
    local ty = math_floor(mid - self:lineHeight(fs) * 0.5)
    title = self:fitText(title, fs, textRight - tx)
    self:setColor(C.TEXT)
    self:printBold(title, tx, ty)
    tx = tx + fs:getWidth(title) + 1
    if detail ~= "" and textRight - tx > 30 then
        self:drawDiamond(tx + 7, mid, 1.4, C.DIM)
        detail = self:fitText(detail, fs, textRight - tx - 14)
        self:setColor(C.MUTED)
        love.graphics.print(detail, tx + 14, ty)
    end
    self:setColor(C.GRID)
    love.graphics.rectangle("fill", x, y + h - 4, right - x, 1.5)
    -- the drain moves every frame: on top of the kept floor
    self.panelCache:live(drawToastDrain, self, x, y + h - 4, right - x, col)
end

-- Does this toast only repeat what the floor shows (the track you just
-- stepped to), or with quiet toasts what the corners do? Then the hints stay.
function Chrome:floorSkipsToast()
    local text = Looper.toastText or ""
    if self:readToast(text, Config.COLORS.TEXT) == "track" then return true end
    if self:quietToasts() then
        local prefixes = self.QUIET_TOASTS
        for i = 1, #prefixes do
            local p = prefixes[i]
            if text:sub(1, #p) == p then return true end
        end
    end
    return false
end

function Chrome:drawFloor()
    local G = self:geom().floor
    if not G then return end
    self:hintIdleTime()             -- notes a press on any page, for CLOCK HINT
    local C = Config.COLORS
    local Song = package.loaded["src.song"]
    local Menu = package.loaded["src.menu"]
    local rawMode = Modes.current or "NORMAL"
    local mode = (rawMode == "MENU_HOLD" or (rawMode == "MENU" and not (Menu and Menu.open)))
        and self:stageMode(rawMode) or rawMode
    local sl = Looper.activeTrack
    local def = Instruments:getTrackInstrument(sl)
    local key, songPage = self:hintPageKey(mode)
    local instCol = songPage and C.SONG or self:trackColor(sl)
    local rec = mode == "REC_LATCH" or mode == "REC_HOLD" or (Song and Song.recording)
    local y, h = G.y, G.h
    local mid = y + math_floor(h * 0.5)
    local right = 625

    self:setColor(C.PANEL)
    love.graphics.rectangle("fill", 8, y, 624, h, 4, 4)
    self:setColor(rec and Config.shade(C.RED, 0.35) or C.GRID)
    love.graphics.rectangle("line", 8.5, y + 0.5, 623, h - 1, 4, 4)

    -- the hints' colour: plain while playing (recording's own keys go red),
    -- the page's colour on a settings page, the song's on S
    local col = (self:isPlayMode(mode) or mode == "MENU_HOLD") and C.MUTED or (Config.MODE_COLORS[mode] or C.MUTED)
    if songPage and mode == "NORMAL" then col = C.SONG end
    local prevMid = self:setHintLine(mid)
    local x = 12
    if TRACK_ROWS[key] then
        x = self:drawFloorTracks(x, mid)
        x = x + 10
        self:setColor(C.GRID)
        love.graphics.rectangle("fill", x, mid - 6, 1, 12)
        x = x + 11
    else
        local tag = self.FOOTER_TAGS[key]
        if tag then
            local f = self.fontTiny
            local w = f:getWidth(tag) + 14
            self:setColor(col)
            love.graphics.rectangle("fill", x, mid - 8, w, 16, 3, 3)
            love.graphics.setFont(f)
            self:setColor(C.BG)
            love.graphics.print(tag, math_floor(x + 7), math_floor(mid - self:lineHeight(f) * 0.5))
            x = x + w + 12
        end
    end
    if Looper.toastTimer > 0 and not HELD_PAGES[mode] and not self:floorSkipsToast() then
        self:drawFloorToast(x, right, mid, y, h, instCol)
        self:setHintLine(prevMid)
        return
    end
    local hints = self:floorHints(key, mode, def)
    local hintRight = right
    if MENU_ROWS[key] then
        local w = self:drawUnifiedHint(0, self.FLOOR_MENU, col, true)
        hintRight = right - w - 14
        self:drawUnifiedHint(right - w, self.FLOOR_MENU, col)
    end
    local gap, n = self:fitUnifiedRow(x, hintRight, hints, col)
    for i = 1, n do
        if i > 1 then x = x + gap end
        local hint = hints[i]
        x = self:drawUnifiedHint(x, hint, hint.cap == "rec" and C.RED or col)
    end
    self:setHintLine(prevMid)
end

end
