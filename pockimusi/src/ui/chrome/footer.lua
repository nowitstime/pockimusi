-- ============================================================================
-- src/ui/chrome/footer.lua — Footer strip under the stage: hints and toasts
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
-- FOOTER STRIP (y: 322..355): toasts and button hints
-- A toast (Looper:showToast) shows as a card: an icon, a bold title, the
-- detail, and a line that drains while it stays. Otherwise the strip shows the
-- page's buttons as keycaps; a key held right now lights up and its word goes
-- bold. On a page held open (Track, Mixer, Transport...) the hints stay put.
-- ============================================================================
local FOOT_Y, FOOT_H = 322, 33
local MID = FOOT_Y + 17          -- the strip's centre line (atHintLine moves it)
local TOAST_TIME = 2.4           -- Looper:showToast's duration
Chrome.TOAST_TIME = TOAST_TIME

-- Move the hint glyph centre line without pcall/closure overhead (LuaJIT-friendly)
function Chrome:setHintLine(y)
    local old = MID
    MID = y
    return old
end

-- Draw fn with the hint glyphs (caps, D-pad, face, words) centred on line y
-- instead of the strip's: the CORNERS layout's top corners and floor use it
function Chrome:atHintLine(y, fn)
    local old = MID
    MID = y
    local res = fn()
    MID = old
    return res
end

-- Hints per page: { kind, keys, word }. kind = "key" (keycaps), "dpad"
-- (arms: U D L R) or "face" (buttons: X Y A B)
Chrome.FOOTER_HINTS = {
    NORMAL    = { { "key", { "L2" }, "RECORD" }, { "key", { "SELECT" }, "TRACK" }, { "key", { "START" }, "CLOCK" },
                  { "key", { "SELECT", "R2" }, "MIX" }, { "key", { "L2", "R2" }, "ERASE" } },
    REC_LATCH = { { "key", { "L2" }, "TAP: STOP" }, { "key", { "L2" }, "HOLD: PUNCH-IN" }, { "key", { "L2", "R2" }, "ERASE" } },
    REC_HOLD  = { { "key", { "L2" }, "LET GO: STOP" }, { "key", { "L2" }, "QUICK TAP: LATCH" } },
    TRACK     = { { "dpad", "UD", "NAVIGATE" }, { "dpad", "LR", "CHANGE" }, { "key", { "L1", "R1" }, "INSTRUMENT" },
                  { "face", "XYAB", "FX ON/OFF" } },
    TRACK_SWAP = { { "key", { "L1", "R1" }, "BROWSE" }, { "key", { "SELECT" }, "LET GO: SWAP" }, { "key", { "R2" }, "MIX" } },
    TRACK_LANE = { { "dpad", "UD", "NAVIGATE" }, { "dpad", "LR", "CHANGE" } },
    MIX       = { { "dpad", "LR", "TRACK" }, { "dpad", "UD", "LEVEL" }, { "face", "XYAB", "MUTE" }, { "key", { "L1", "R1" }, "MASTER" } },
    TRANSPORT = { { "key", { "L1", "R1" }, "BPM" }, { "dpad", "LR", "KEY" }, { "dpad", "UD", "SCALE" },
                  { "face", "A", "GRID" }, { "face", "Y", "SWING" }, { "face", "X", "CLICK" } },
    ERASE     = { { "face", "XYAB", "CLEAR PAD" }, { "dpad", "L", "UNDO" }, { "key", { "START" }, "CLEAR TRACK" },
                  { "key", { "SELECT" }, "FRESH" } },
    NEW       = { { "key", { "SELECT" }, "HOLD 1 S: CLEAR ALL NOTES" }, { "dpad", "L", "WITH L2+R2: UNDO" } },
    SONG      = { { "face", "XYAB", "GO TO TRACK" }, { "dpad", "UDLR", "HOLD: PATTERNS" }, { "key", { "L1", "R1" }, "FADE" },
                  { "key", { "R2" }, "+FACE MUTE" }, { "key", { "SELECT" }, "CHORDS" } },
    SONG_POINT = { { "face", "B", "QUEUE" }, { "face", "A", "CUT" }, { "face", "Y", "COPY HERE" }, { "face", "X", "HOLD: CLEAR" } },
    SONG_WRITE = { { "dpad", "UDLR", "+B WRITE STEP" }, { "key", { "L1", "R1" }, "STEP" }, { "key", { "R2" }, "+FACE IN/OUT" },
                   { "key", { "START" }, "PLAY" } },
    SONG_WRITE_POINT = { { "face", "B", "WRITE INTO STEP" }, { "face", "Y", "COPY HERE" }, { "face", "X", "HOLD: CLEAR" } },
    NORMAL_SONG = { { "key", { "L2" }, "RECORD" }, { "key", { "SELECT" }, "BACK TO SONG" }, { "key", { "START" }, "CLOCK" },
                    { "key", { "SELECT", "R2" }, "MIX" }, { "key", { "L2", "R2" }, "ERASE" } },
    SONG_ERASE = { { "face", "B", "TAKE LAST OUT OF QUEUE" }, { "face", "X", "EMPTY QUEUE" }, { "dpad", "L", "UNDO SONG PASS" } },
    SONG_ROWS  = { { "dpad", "UD", "ROW" }, { "dpad", "LR", "CHANGE" }, { "key", { "L1", "R1" }, "STEP" } },
    FX        = { { "dpad", "U", "STUTTER" }, { "dpad", "D", "SLOW" }, { "dpad", "L", "FILTER" }, { "dpad", "R", "CRUSH" },
                  { "face", "XYAB", "MUTE 1-4" } },
}
Chrome.FOOTER_TAGS = { REC_LATCH = "REC", REC_HOLD = "REC", TRACK = "SOUND", MIX = "MIX", TRANSPORT = "CLOCK",
                       ERASE = "ERASE", NEW = "FRESH", FX = "LIVE FX", SONG = "SONG", SONG_POINT = "SONG",
                       SONG_WRITE = "WRITE", SONG_WRITE_POINT = "WRITE", SONG_ROWS = "SONG", SONG_ERASE = "ERASE" }
-- Pages whose hints stay up even while a toast is showing
local HELD_PAGES = { TRACK = true, MIX = true, TRANSPORT = true, ERASE = true, NEW = true, FX = true }

-- Text drawn twice, a hair apart: a bold weight from the one font
function Chrome:printBold(text, x, y)
    love.graphics.print(text, x, y)
    love.graphics.print(text, x + 0.7, y)
end

local DIR_DOWN = { U = "UP", D = "DOWN", L = "LEFT", R = "RIGHT" }

-- One keycap; returns its width
function Chrome:drawKeycap(x, label, col, lit)
    local C = Config.COLORS
    local f = self.fontTiny
    local w = math_max(18, f:getWidth(label) + 10)
    self:setColor(lit and col or C.BG)
    love.graphics.rectangle("fill", x, MID - 8, w, 16, 8, 8)
    self:setColor(col)
    love.graphics.rectangle("line", x, MID - 8, w, 16, 8, 8)
    love.graphics.setFont(f)
    self:setColor(lit and C.BG or col)
    love.graphics.print(label, math_floor(x + (w - f:getWidth(label)) * 0.5), math_floor(MID - self:lineHeight(f) * 0.5))
    return w
end

-- A small D-pad, its named arms filled (held arms in the light colour)
function Chrome:drawDpadGlyph(cx, arms, col)
    local C = Config.COLORS
    local cy, s = MID, 7
    local a = s * 0.42
    self:setColor(C.BG)
    love.graphics.rectangle("fill", cx - a, cy - s, 2 * a, 2 * s)
    love.graphics.rectangle("fill", cx - s, cy - a, 2 * s, 2 * a)
    self:setColor(col)
    love.graphics.polygon("line", cx - a, cy - s, cx + a, cy - s, cx + a, cy - a, cx + s, cy - a, cx + s, cy + a,
        cx + a, cy + a, cx + a, cy + s, cx - a, cy + s, cx - a, cy + a, cx - s, cy + a, cx - s, cy - a, cx - a, cy - a)
    local box = { U = { cx - a, cy - s, 2 * a, s - a }, D = { cx - a, cy + a, 2 * a, s - a },
                  L = { cx - s, cy - a, s - a, 2 * a }, R = { cx + a, cy - a, s - a, 2 * a } }
    local any = false
    for arm in arms:gmatch(".") do
        local b = box[arm]
        local held = Input.down[DIR_DOWN[arm]]
        any = any or held
        self:setColor(held and C.TEXT or col)
        love.graphics.rectangle("fill", b[1] + 0.8, b[2] + 0.8, b[3] - 1.6, b[4] - 1.6)
    end
    return 2 * s, any
end

-- The four face buttons as dots, the named ones filled (held ones light)
function Chrome:drawFaceGlyph(cx, btns, col)
    local C = Config.COLORS
    local pos = { X = { 0, -1 }, Y = { -1, 0 }, A = { 1, 0 }, B = { 0, 1 } }
    local any = false
    for b, p in pairs(pos) do
        local x, y = cx + p[1] * 6.5, MID + p[2] * 6.5
        local named = btns:find(b, 1, true) ~= nil
        local held = named and Input.down[b]
        any = any or held
        self:setColor(held and C.TEXT or (named and col or C.BG))
        love.graphics.circle("fill", x, y, 2.9)
        self:setColor(col)
        love.graphics.circle("line", x, y, 2.9)
    end
    return 16, any
end

-- A row of hints from x; returns where it ended
function Chrome:drawHintRow(x, hints, col)
    local C = Config.COLORS
    for n, h in ipairs(hints) do
        if n > 1 then
            self:drawStarGlint(x - 8, MID, 3, Config.shade(col, 0.6), 1.0)
        end
        local kind, keys, word = h[1], h[2], h[3]
        local held = false
        if kind == "key" then
            local all = true
            for _, k in ipairs(keys) do
                local down = Input.down[k] and true or false
                all = all and down
                x = x + self:drawKeycap(x, k, col, down) + 3
            end
            held = all
        elseif kind == "dpad" then
            local w, any = self:drawDpadGlyph(x + 7, keys, col)
            held = any
            x = x + w + 3
        else
            local w, any = self:drawFaceGlyph(x + 8, keys, col)
            held = any
            x = x + w + 3
        end
        local f = self.fontSmall
        love.graphics.setFont(f)
        local ty = math_floor(MID - self:lineHeight(f) * 0.5)
        if held then
            self:setColor(C.TEXT)
            self:printBold(word, x + 2, ty)
        else
            self:setColor(col == C.MUTED and C.TEXT or C.MUTED)
            love.graphics.print(word, x + 2, ty)
        end
        x = x + f:getWidth(word) + 20
    end
    return x
end

-- ----------------------------------------------------------------------------
-- HINTS test (Phase O1): new ways to draw the strip, picked in the menu.
--   CLASSIC  today's row (star separators; combos are caps side by side)
--   CAPSULE  a combo is one cap ("SELECT+START"), alternatives one cap
--            ("L1/R1"); a hold has a bar under its cap; plain gaps between
--   TAGGED   as CAPSULE, but a hold says HOLD in small letters before its cap
--   SPLIT    the strip in two zones, TAP and HOLD, each named once
--   UNIFIED  one grammar for every button (FOOTER_HINTS3, below)
--   CALM     SPLIT's zones with the UNIFIED glyphs, fewer hints (below)
-- Every entry may say how it's pressed: how = "tap" | "hold" | "release"
-- (let go of a held key) | "add" (press while the page's key is held).
-- ----------------------------------------------------------------------------
Chrome.FOOTER_HINTS2 = {
    NORMAL    = { { "key", { "L2" }, "RECORD", how = "tap" }, { "key", { "SELECT" }, "NEXT TRACK", how = "tap" },
                  { "key", { "SELECT" }, "SOUND", how = "hold" }, { "key", { "START" }, "CLOCK", how = "hold" },
                  { "key", { "SELECT", "START" }, "MENU", how = "hold" } },
    REC_LATCH = { { "key", { "L2" }, "STOP", how = "tap" }, { "key", { "L2" }, "PUNCH-IN", how = "hold" },
                  { "key", { "L2", "R2" }, "ERASE", how = "hold" } },
    REC_HOLD  = { { "key", { "L2" }, "STOP", how = "release" }, { "key", { "R2" }, "ERASE", how = "add" } },
    TRACK     = { { "dpad", "UD", "NAVIGATE" }, { "dpad", "LR", "CHANGE" }, { "key", { "L1", "R1" }, "INSTRUMENT" },
                  { "face", "XYAB", "FX ON/OFF" }, { "key", { "R2" }, "MIX", how = "add" } },
}
-- Keys that are either / or, never pressed together
local ALT_PAIRS = { ["L1 R1"] = true }

-- One cap holding one or more keys: "SELECT+START" or "L1/R1"
function Chrome:capLabel(h)
    local keys = h[2]
    if #keys == 1 then return keys[1] end
    local joiner = ALT_PAIRS[table.concat(keys, " ")] and "/" or "+"
    return table.concat(keys, joiner)
end

local function allDown(keys)
    for _, k in ipairs(keys) do
        if not Input.down[k] then return false end
    end
    return true
end
local function anyDown(keys)
    for _, k in ipairs(keys) do
        if Input.down[k] then return true end
    end
    return false
end

-- A joined cap; a hold gets a bar under it. Returns its width
function Chrome:drawJoinedCap(x, h, col, lit, holdBar)
    local C = Config.COLORS
    local f = self.fontTiny
    local label = self:capLabel(h)
    if h.how == "add" then label = "+" .. label end
    local w = math_max(18, f:getWidth(label) + 8)
    self:setColor(lit and col or C.BG)
    love.graphics.rectangle("fill", x, MID - 8, w, 16, 8, 8)
    self:setColor(col)
    love.graphics.rectangle("line", x, MID - 8, w, 16, 8, 8)
    love.graphics.setFont(f)
    self:setColor(lit and C.BG or col)
    love.graphics.print(label, math_floor(x + (w - f:getWidth(label)) * 0.5), math_floor(MID - self:lineHeight(f) * 0.5))
    if holdBar then
        -- a held press: a bar under the cap, like a key kept down
        self:setColor(col)
        love.graphics.rectangle("fill", x + 4, MID + 10, w - 8, 2, 1, 1)
    end
    return w
end

-- A small word (TAP, HOLD, LET GO) before a cap; returns its width
function Chrome:drawHowWord(x, word, col)
    local f = self.fontTiny
    love.graphics.setFont(f)
    self:setColor(Config.shade(col, 0.75))
    love.graphics.print(word, x, math_floor(MID - self:lineHeight(f) * 0.5))
    return f:getWidth(word) + 4
end

-- One hint in the new styles; returns where it ended
function Chrome:drawHint2(x, h, col, style)
    local C = Config.COLORS
    local kind, keys, word = h[1], h[2], h[3]
    local held = false
    if kind == "key" then
        if style == "TAGGED" and h.how == "hold" then x = x + self:drawHowWord(x, "HOLD", col) end
        if style ~= "SPLIT" and h.how == "release" then x = x + self:drawHowWord(x, "LET GO", col) end
        held = (h.how == "add") and anyDown(keys) or allDown(keys)
        local lit = (h.how == "add" or ALT_PAIRS[table.concat(keys, " ")]) and anyDown(keys) or allDown(keys)
        x = x + self:drawJoinedCap(x, h, col, lit, style == "CAPSULE" and h.how == "hold") + 3
    elseif kind == "dpad" then
        local w, any = self:drawDpadGlyph(x + 7, keys, col)
        held = any
        x = x + w + 3
    else
        local w, any = self:drawFaceGlyph(x + 8, keys, col)
        held = any
        x = x + w + 3
    end
    local f = self.fontSmall
    love.graphics.setFont(f)
    local ty = math_floor(MID - self:lineHeight(f) * 0.5)
    if held then
        self:setColor(C.TEXT)
        self:printBold(word, x + 2, ty)
    else
        self:setColor(col == C.MUTED and C.TEXT or C.MUTED)
        love.graphics.print(word, x + 2, ty)
    end
    return x + 2 + f:getWidth(word)
end

function Chrome:drawHintRow2(x, hints, col, style)
    local GAP = 13
    if style ~= "SPLIT" then
        for n, h in ipairs(hints) do
            if n > 1 then x = x + GAP end
            x = self:drawHint2(x, h, col, style)
        end
        return x
    end
    -- SPLIT: taps first, then holds (and the rest), each zone named once
    local zones = { { word = "TAP", list = {} }, { word = "HOLD", list = {} }, { word = nil, list = {} } }
    for _, h in ipairs(hints) do
        local z = (h.how == "tap") and 1 or (h.how == "hold") and 2 or 3
        table.insert(zones[z].list, h)
    end
    local first = true
    for _, z in ipairs(zones) do
        if #z.list > 0 then
            if not first then
                x = x + 9
                self:setColor(Config.COLORS.GRID)
                love.graphics.rectangle("fill", x, MID - 9, 1, 18)
                x = x + 10
            end
            first = false
            if z.word then x = x + self:drawHowWord(x, z.word, col) + 2 end
            for n, h in ipairs(z.list) do
                if n > 1 then x = x + 12 end
                x = self:drawHint2(x, h, col, style)
            end
        end
    end
    return x
end

-- ----------------------------------------------------------------------------
-- UNIFIED (Phase O1, from the "Pockimusi Button Hints" mockup): one grammar
-- for every button the app names.
--   glyphs   keycap (shoulders, triggers, SELECT, START) · face diamond (by
--            position, never by letter) · D-pad (lit arms do something, the
--            rest stay dim so up/down and left/right read as shapes)
--   how      tap = the bare glyph · HOLD / LET GO / 2× in small letters before
--            it · together = one cap with + inside (SELECT+START) · either =
--            two glyphs with / between · add = + before a glyph (press it
--            while the page's key is held)
--   layout   space between hints, no separators; the key being pressed lights
-- An entry: { g = { glyph | "/" | "+", ... }, w = word, how = nil | "hold" |
-- "release" | "double", c = nil | the word's colour }, a glyph being
-- { "cap", { keys } } (one key, or keys pressed together), { "dpad", "UDLR" }
-- or { "face", "XYAB" }.
-- On the resting play row, after a few seconds without input the strip turns
-- to a second row (Live FX, Mix, Erase, pause) and back, the same for everyone.
-- ----------------------------------------------------------------------------
local function K(...) return { "cap", { ... } } end
local function DP(arms) return { "dpad", arms } end
local function FC(btns) return { "face", btns } end

Chrome.FOOTER_HINTS3 = {
    NORMAL      = { { g = { K("L2") }, w = "RECORD" }, { g = { K("SELECT") }, w = "NEXT TRACK" },
                    { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("START") }, w = "CLOCK", how = "hold" },
                    { g = { K("SELECT", "START") }, w = "MENU", how = "hold" } },
    NORMAL_IDLE = { { g = { K("R2") }, w = "LIVE FX", how = "hold" }, { g = { K("SELECT", "R2") }, w = "MIX", how = "hold" },
                    { g = { K("L2", "R2") }, w = "ERASE", how = "hold" }, { g = { K("START") }, w = "PAUSE", stopped = "PLAY" },
                    { g = { K("START") }, w = "TO BAR 1", how = "double" } },
    NORMAL_SONG = { { g = { K("L2") }, w = "RECORD" }, { g = { K("SELECT") }, w = "SONG PAGE" },
                    { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("START") }, w = "CLOCK", how = "hold" },
                    { g = { K("SELECT", "START") }, w = "MENU", how = "hold" } },
    REC_LATCH   = { { g = { K("L2") }, w = "STOP" }, { g = { K("L2") }, w = "PUNCH-IN", how = "hold" },
                    { g = { K("L2", "R2") }, w = "ERASE", how = "hold" } },
    REC_HOLD    = { { g = { K("L2") }, w = "STOP", how = "release" }, { g = { "+", K("R2") }, w = "ERASE" } },
    TRACK       = { { g = { DP("UD") }, w = "NAVIGATE" }, { g = { DP("LR") }, w = "CHANGE" },
                    { g = { K("L1"), "/", K("R1") }, w = "INSTRUMENT" }, { g = { FC("XYAB") }, w = "FX ON/OFF" },
                    { g = { "+", K("R2") }, w = "MIX" } },
    TRACK_SWAP  = { { g = { K("L1"), "/", K("R1") }, w = "BROWSE" },
                    { g = { K("SELECT") }, w = "SWAP", how = "release" },
                    { g = { "+", K("R2") }, w = "MIX" } },
    TRACK_LANE  = { { g = { DP("UD") }, w = "NAVIGATE" }, { g = { DP("LR") }, w = "CHANGE" }, { g = { "+", K("R2") }, w = "MIX" } },
    MIX         = { { g = { DP("LR") }, w = "TRACK" }, { g = { DP("UD") }, w = "LEVEL" }, { g = { FC("XYAB") }, w = "MUTE" },
                    { g = { K("L1"), "/", K("R1") }, w = "MASTER" } },
    TRANSPORT   = { { g = { K("L1"), "/", K("R1") }, w = "BPM" }, { g = { DP("LR") }, w = "KEY" }, { g = { DP("UD") }, w = "SCALE" },
                    { g = { FC("A") }, w = "GRID" }, { g = { FC("Y") }, w = "SWING" }, { g = { FC("X") }, w = "CLICK" } },
    ERASE       = { { g = { FC("XYAB") }, w = "CLEAR PAD" }, { g = { DP("L"), "/", K("L1") }, w = "UNDO" },
                    { g = { K("START") }, w = "CLEAR TRACK" }, { g = { "+", K("SELECT") }, w = "FRESH" } },
    NEW         = { { g = { K("SELECT") }, w = "CLEAR ALL NOTES", how = "hold" }, { g = { K("L2", "R2"), "+", DP("L") }, w = "UNDO", how = "hold" } },
    FX          = { { g = { DP("U") }, w = "STUTTER" }, { g = { DP("D") }, w = "SLOW" }, { g = { DP("L") }, w = "FILTER" },
                    { g = { DP("R") }, w = "CRUSH" }, { g = { FC("XYAB") }, w = "MUTE 1-4" } },
    SONG        = { { g = { FC("XYAB") }, w = "GO TO TRACK" }, { g = { DP("UDLR") }, w = "PATTERNS", how = "hold" },
                    { g = { K("L1"), "/", K("R1") }, w = "FADE" }, { g = { K("R2"), "+", FC("XYAB") }, w = "MUTE", how = "hold" },
                    { g = { K("SELECT") }, w = "CHORDS" } },
    SONG_POINT  = { { g = { FC("B") }, w = "QUEUE" }, { g = { FC("A") }, w = "CUT" }, { g = { FC("Y") }, w = "COPY HERE" },
                    { g = { FC("X") }, w = "CLEAR", how = "hold" } },
    SONG_WRITE  = { { g = { DP("UDLR"), "+", FC("B") }, w = "WRITE STEP" }, { g = { K("L1"), "/", K("R1") }, w = "STEP" },
                    { g = { K("R2"), "+", FC("XYAB") }, w = "IN/OUT", how = "hold" }, { g = { K("START") }, w = "PLAY" } },
    SONG_WRITE_POINT = { { g = { FC("B") }, w = "WRITE INTO STEP" }, { g = { FC("Y") }, w = "COPY HERE" },
                         { g = { FC("X") }, w = "CLEAR", how = "hold" } },
    SONG_ERASE  = { { g = { FC("B") }, w = "TAKE LAST OUT" }, { g = { FC("X") }, w = "EMPTY QUEUE" }, { g = { DP("L") }, w = "UNDO SONG PASS" } },
    SONG_ROWS   = { { g = { DP("UD") }, w = "ROW" }, { g = { DP("LR") }, w = "CHANGE" }, { g = { K("L1"), "/", K("R1") }, w = "STEP" } },
}
Chrome.HINT_HOW_TAGS = { hold = "HOLD", release = "LET GO", double = "2×" }
Chrome.HINT_IDLE_AFTER = 4.0     -- seconds without input before the second row
Chrome.HINT_IDLE_SWAP = 4.0      -- then the rows take turns this long each
Chrome.HINT_GAP_MAX, Chrome.HINT_GAP_MIN = 14, 7

-- How far a held key has gone towards what holding it opens (TEST: HOLDS
-- FILL, 2026-12-03): SELECT the Sound page, START the Clock, both the menu.
-- nil when they aren't held (or the test is off); 0, false for SELECT or
-- START alone while both are held (the menu's hold, not theirs)
function Chrome:holdFill(keys)
    if not (self.mockOpt and self.mockOpt.FILL == "ON") then return nil end
    local Menu = package.loaded["src.menu"]
    if Menu and Menu:isActive() then return nil end
    local d = Input.down
    if #keys == 1 and (keys[1] == "SELECT" or keys[1] == "START") and d[keys[1]] then
        if d.SELECT and d.START then return 0, false end
        local k = keys[1]
        if Input.comboUsed[k] and Modes.current ~= (k == "SELECT" and "TRACK" or "TRANSPORT") then
            return nil
        end
        if k == "SELECT" then return Input.selectHoldTime / Modes.TRACK_HOLD, true end
        return Input.startHoldTime / Modes.TRANSPORT_HOLD, true
    elseif #keys == 2 and d.SELECT and d.START and (keys[1] == "SELECT" or keys[1] == "START")
        and (keys[2] == "SELECT" or keys[2] == "START") and keys[1] ~= keys[2] then
        if Modes.current ~= "MENU_HOLD" then return nil end
        return (Modes.menuHoldTime or 0) / (Menu and Menu.HOLD or 0.3), true
    end
    return nil
end

-- One keycap w wide, its keys' words `inner` wide in all
local function paintCap(self, x, keys, col, lit, w, inner, plusW)
    local C = Config.COLORS
    local f = self.fontTiny
    self:setColor(lit and col or C.BG)
    love.graphics.rectangle("fill", x, MID - 8, w, 16, 8, 8)
    self:setColor(col)
    love.graphics.rectangle("line", x, MID - 8, w, 16, 8, 8)
    love.graphics.setFont(f)
    local ty = math_floor(MID - self:lineHeight(f) * 0.5)
    local tx = x + math_floor((w - inner) * 0.5)
    for i = 1, #keys do
        local k = keys[i]
        if i > 1 then
            self:setColor(lit and C.BG or Config.shade(col, 0.7))
            love.graphics.print("+", math_floor(tx + 1), ty)
            tx = tx + plusW
        end
        self:setColor(lit and C.BG or col)
        love.graphics.print(k, math_floor(tx), ty)
        tx = tx + f:getWidth(k)
    end
end

-- Keycap: one key, or keys pressed together with a small + inside. Lit when
-- every key is down; with fill (0..1) only that much of it, from the left.
-- Returns its width
function Chrome:drawUnifiedCap(x, keys, col, dry, fill)
    local f = self.fontTiny
    local plusW, padX = f:getWidth("+") + 2, 5
    local inner = 0
    for i = 1, #keys do
        inner = inner + f:getWidth(keys[i]) + (i > 1 and plusW or 0)
    end
    local w = math_max(16, inner + padX * 2)
    if dry then return w end
    local lit = allDown(keys)
    if lit and fill and fill < 1 then
        paintCap(self, x, keys, col, false, w, inner, plusW)
        local prev = Display:pushClip(x, MID - 9, w * math_max(0, fill), 18)
        paintCap(self, x, keys, col, true, w, inner, plusW)
        Display:popClip(prev)
    else
        paintCap(self, x, keys, col, lit, w, inner, plusW)
    end
    return w
end

-- D-pad: dim outline, the arms that do something filled, a held arm light
function Chrome:drawUnifiedDpad(x, arms, col, dry)
    local s = 7
    if dry then return 2 * s end
    local C = Config.COLORS
    local cx, cy, a = x + s, MID, s * 0.38
    self:setColor(C.DIM)
    love.graphics.polygon("line", cx - a, cy - s, cx + a, cy - s, cx + a, cy - a, cx + s, cy - a, cx + s, cy + a,
        cx + a, cy + a, cx + a, cy + s, cx - a, cy + s, cx - a, cy + a, cx - s, cy + a, cx - s, cy - a, cx - a, cy - a)
    local box = { U = { cx - a, cy - s, 2 * a, s - a }, D = { cx - a, cy + a, 2 * a, s - a },
                  L = { cx - s, cy - a, s - a, 2 * a }, R = { cx + a, cy - a, s - a, 2 * a } }
    for arm in arms:gmatch(".") do
        local b = box[arm]
        self:setColor(Input.down[DIR_DOWN[arm]] and C.TEXT or col)
        love.graphics.rectangle("fill", b[1] + 0.6, b[2] + 0.6, b[3] - 1.2, b[4] - 1.2)
    end
    return 2 * s
end

-- Face diamond by position: the named dots filled, the rest dim rings
function Chrome:drawUnifiedFace(x, btns, col, dry)
    if dry then return 16 end
    local C = Config.COLORS
    local cx = x + 8
    local pos = { X = { 0, -1 }, Y = { -1, 0 }, A = { 1, 0 }, B = { 0, 1 } }
    for b, p in pairs(pos) do
        local px, py = cx + p[1] * 5.6, MID + p[2] * 5.6
        local named = btns:find(b, 1, true) ~= nil
        if named then
            self:setColor(Input.down[b] and C.TEXT or col)
            love.graphics.circle("fill", px, py, 2.6)
        else
            self:setColor(C.DIM)
            love.graphics.circle("line", px, py, 2.3)
        end
    end
    return 16
end

local function glyphDown(g)
    if g[1] == "cap" then return allDown(g[2]) end
    local list = g[2]
    for ch in list:gmatch(".") do
        if (g[1] == "dpad" and Input.down[DIR_DOWN[ch]]) or (g[1] == "face" and Input.down[ch]) then return true end
    end
    return false
end

-- One hint; returns where it ended. dry = measure only. A hold hint's cap
-- fills while it's held (holdFill); h.held is the word while it is (START's
-- PAUSE turns into CLOCK), h.stopped the word while the music is stopped (PLAY)
function Chrome:drawUnifiedHint(x, h, col, dry)
    local C = Config.COLORS
    local held = false
    local word = (h.stopped and not Looper.playing) and h.stopped or h.w
    local tagWord = self.HINT_HOW_TAGS[h.how]
    if tagWord then
        local f = self.fontTiny
        if not dry then
            love.graphics.setFont(f)
            self:setColor(Config.shade(col, 0.75))
            love.graphics.print(tagWord, math_floor(x), math_floor(MID - self:lineHeight(f) * 0.5))
        end
        x = x + f:getWidth(tagWord) + 3
    end
    for _, g in ipairs(h.g) do
        if g == "/" or g == "+" then
            local f = self.fontSmall
            if not dry then
                love.graphics.setFont(f)
                self:setColor(g == "+" and col or C.MUTED)
                love.graphics.print(g, math_floor(x + 1), math_floor(MID - self:lineHeight(f) * 0.5))
            end
            x = x + f:getWidth(g) + 2
        else
            local w
            if g[1] == "cap" then
                local fill, own
                if not dry and (h.how == "hold" or h.held) then fill, own = self:holdFill(g[2]) end
                if own and h.held then word = h.held end
                w = self:drawUnifiedCap(x, g[2], col, dry, fill)
            elseif g[1] == "dpad" then w = self:drawUnifiedDpad(x, g[2], col, dry)
            else w = self:drawUnifiedFace(x, g[2], col, dry) end
            held = held or (not dry and glyphDown(g))
            x = x + w + 2
        end
    end
    local f = self.fontSmall
    if not dry then
        love.graphics.setFont(f)
        local ty = math_floor(MID - self:lineHeight(f) * 0.5)
        if held then
            self:setColor(C.TEXT)
            self:printBold(word, x + 2, ty)
        else
            self:setColor(h.c or (col == C.MUTED and C.TEXT or C.MUTED))
            love.graphics.print(word, x + 2, ty)
        end
    end
    -- the widest of its words, so nothing moves when they swap
    return x + 2 + math_max(f:getWidth(h.w), h.held and f:getWidth(h.held) or 0,
        h.stopped and f:getWidth(h.stopped) or 0)
end

-- How a row fits between x and right: the gap between hints, and how many
-- hints are drawn (trailing ones drop rather than overlap on a wide font)
function Chrome:fitUnifiedRow(x, right, hints, col)
    local widths, total = {}, 0
    for i, h in ipairs(hints) do
        widths[i] = self:drawUnifiedHint(0, h, col, true)
        total = total + widths[i]
    end
    local n = #hints
    while n > 1 do
        local gap = (right - x - total) / (n - 1)
        if gap >= self.HINT_GAP_MIN then return math_min(self.HINT_GAP_MAX, math_floor(gap)), n end
        total = total - widths[n]
        n = n - 1
    end
    return self.HINT_GAP_MAX, n
end

function Chrome:drawHintRow3(x, hints, col, right)
    local gap, n = self:fitUnifiedRow(x, right or 622, hints, col)
    for i = 1, n do
        if i > 1 then x = x + gap end
        x = self:drawUnifiedHint(x, hints[i], col)
    end
    return x
end

-- Seconds since any button was down (the idle reveal reads it)
function Chrome:hintIdleTime()
    local now = love.timer and love.timer.getTime and love.timer.getTime() or 0
    for _, btn in ipairs(Input.BUTTON_LIST or {}) do
        if Input.down[btn] then
            self.hintLastInput = now
            return 0
        end
    end
    if not self.hintLastInput then self.hintLastInput = now end
    return now - self.hintLastInput
end

-- The resting row's turn: the main row, or (idle) the second row in turns
function Chrome:unifiedRestingKey(key)
    local idle = self:hintIdleTime()
    if key ~= "NORMAL" or idle < self.HINT_IDLE_AFTER then return key end
    local turn = math_floor((idle - self.HINT_IDLE_AFTER) / self.HINT_IDLE_SWAP)
    return (turn % 2 == 0) and "NORMAL_IDLE" or "NORMAL"
end

-- ----------------------------------------------------------------------------
-- CALM (Phase O1): SPLIT's two zones drawn with the UNIFIED glyphs, and less
-- in the row. Taps on the left, holds on the right, a thin line between; the
-- zone names are dim and said once (TAP only when there's a HOLD zone too).
-- The resting row keeps four hints and points at the menu for the rest; no
-- idle second row. Other pages use the UNIFIED rows, split the same way.
-- ----------------------------------------------------------------------------
Chrome.FOOTER_HINTS_CALM = {
    NORMAL      = { { g = { K("L2") }, w = "RECORD" }, { g = { K("SELECT") }, w = "NEXT TRACK" },
                    { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("SELECT", "START") }, w = "MENU", how = "hold" } },
    NORMAL_SONG = { { g = { K("L2") }, w = "RECORD" }, { g = { K("SELECT") }, w = "SONG PAGE" },
                    { g = { K("SELECT") }, w = "SOUND", how = "hold" }, { g = { K("SELECT", "START") }, w = "MENU", how = "hold" } },
}
Chrome.CALM_LABEL_SHADE = 0.55
Chrome.CALM_HINT_GAP = 12        -- between hints inside a zone (shrinks to HINT_GAP_MIN)

-- Taps and holds as two zones; the hold zone's hints lose their own HOLD tag
function Chrome:calmZones(hints, n)
    local taps, holds = {}, {}
    for i = 1, n or #hints do
        local h = hints[i]
        if h.how == "hold" then holds[#holds + 1] = { g = h.g, w = h.w } else taps[#taps + 1] = h end
    end
    local zones = {}
    if #taps > 0 then zones[#zones + 1] = { word = (#holds > 0) and "TAP" or nil, list = taps } end
    if #holds > 0 then zones[#zones + 1] = { word = "HOLD", list = holds } end
    return zones
end

-- Draws (or, dry, measures) the zones with a given gap; returns where it ended
function Chrome:drawCalmZones(x, zones, col, gap, dry)
    local f = self.fontTiny
    for zi, z in ipairs(zones) do
        if zi > 1 then
            x = x + gap
            if not dry then
                self:setColor(Config.COLORS.GRID)
                love.graphics.rectangle("fill", x, MID - 9, 1, 18)
            end
            x = x + 1 + gap
        end
        if z.word then
            if not dry then
                love.graphics.setFont(f)
                self:setColor(Config.shade(col, self.CALM_LABEL_SHADE))
                love.graphics.print(z.word, math_floor(x), math_floor(MID - self:lineHeight(f) * 0.5))
            end
            x = x + f:getWidth(z.word) + 6
        end
        for i, h in ipairs(z.list) do
            if i > 1 then x = x + gap end
            x = self:drawUnifiedHint(x, h, col, dry)
        end
    end
    return x
end

-- How a calm row fits: the gap, and how many hints (trailing ones drop)
function Chrome:fitCalmRow(x, right, hints, col)
    for n = #hints, 1, -1 do
        local zones = self:calmZones(hints, n)
        for gap = self.CALM_HINT_GAP, self.HINT_GAP_MIN, -1 do
            if self:drawCalmZones(x, zones, col, gap, true) <= right then return gap, n end
        end
    end
    return self.HINT_GAP_MIN, 1
end

function Chrome:drawCalmRow(x, hints, col, right)
    local gap, n = self:fitCalmRow(x, right or 622, hints, col)
    return self:drawCalmZones(x, self:calmZones(hints, n), col, gap)
end

-- What a toast is: its icon, colour, title and detail, read from its text
function Chrome:readToast(text, instCol)
    local C = Config.COLORS
    local t = text:gsub("^%[REC%]%s*", "")
    local up = t:upper()
    local kind, col = "star", instCol
    local track = up:match("^TRACK (%d): ")
    if text:find("^%[REC%]") or up:find("RECORD") or up:find("PUNCH") or up:find("COUNT%-IN") then
        kind, col = "rec", C.RED
    elseif up:find("^UNDO") or up:find("NOTHING TO UNDO") then
        kind, col = "undo", C.SILVER
    elseif up:find("^ERASED") or up:find("^CLEARED") or up:find("^DELETED") or up:find("^FRESH") then
        kind, col = "cross", C.RED
    elseif up:find("^STAMPED") then
        kind = "stamp"
    elseif track then
        kind, col = "track", self:trackColor(tonumber(track))
    elseif up:find("^TEMPO") or up:find("^KEY") or up:find("^SCALE") or up:find("^CLOCK") or up:find("^CLICK")
        or up:find("^LOOP LENGTH") or up:find("^PLAYHEAD") or up:find("SWING") or up:find("QUANTIZE") then
        kind, col = "clock", C.AMBER
    elseif up:find("^MASTER") or up:find("MUTED") then
        kind, col = "mix", C.SILVER
    end
    local title, detail = t:match("^(.-):%s+(.*)$")
    if track then
        title, detail = t:match("^TRACK %d: (.*)$"), "TRACK " .. track
    elseif not title then
        title, detail = t:match("^(.-)%s+%-%s+(.*)$")
    end
    if not title then title, detail = t, "" end
    return kind, col, title, detail
end

function Chrome:drawToastIcon(kind, x, y, c)
    self:setColor(c)
    if kind == "rec" then
        love.graphics.circle("fill", x, y, 4.5)
    elseif kind == "undo" then
        love.graphics.setLineWidth(2)
        love.graphics.arc("line", "open", x, y, 5, math_pi * 0.9, math_pi * 2.4)
        love.graphics.setLineWidth(1)
        love.graphics.polygon("fill", x - 8, y - 1, x - 5, y + 4, x - 2, y - 1)
    elseif kind == "cross" then
        love.graphics.setLineWidth(2.2)
        love.graphics.line(x - 4.5, y - 4.5, x + 4.5, y + 4.5)
        love.graphics.line(x + 4.5, y - 4.5, x - 4.5, y + 4.5)
        love.graphics.setLineWidth(1)
    elseif kind == "stamp" then
        love.graphics.rectangle("fill", x - 6, y + 1, 12, 4, 1, 1)
        love.graphics.rectangle("fill", x - 2, y - 6, 4, 7, 1, 1)
    elseif kind == "clock" then
        love.graphics.setLineWidth(1.6)
        love.graphics.circle("line", x, y, 5.5)
        love.graphics.line(x, y, x, y - 4)
        love.graphics.line(x, y, x + 3, y + 1)
        love.graphics.setLineWidth(1)
    elseif kind == "mix" then
        love.graphics.rectangle("fill", x - 5, y - 5, 2.5, 10)
        love.graphics.rectangle("fill", x - 1.2, y - 2, 2.5, 7)
        love.graphics.rectangle("fill", x + 2.5, y - 4, 2.5, 9)
    elseif kind == "track" then
        self:drawStarGlint(x, y, 7, c, 1.0)
    else
        self:fillStar(x, y, 6.5, 5, 0.45, -90, c)
    end
end

function Chrome:drawToast(text, timer, instCol)
    local C = Config.COLORS
    local kind, col, title, detail = self:readToast(text, instCol)
    self:setColor(col)
    love.graphics.circle("fill", 28, MID, 11)
    self:drawToastIcon(kind, 28, MID, C.BG)
    local f = self.fontSmall
    love.graphics.setFont(f)
    local ty = math_floor(MID - self:lineHeight(f) * 0.5)
    self:setColor(C.TEXT)
    self:printBold(title, 46, ty)
    if detail ~= "" then
        self:setColor(C.MUTED)
        love.graphics.print(detail, 46 + f:getWidth(title) + 10, ty)
    end
    -- how long it stays
    local Toast = require("src.toast")
    local dur = (Toast.duration and Toast.duration > 0) and Toast.duration or TOAST_TIME
    self:setColor(C.GRID)
    love.graphics.rectangle("fill", 16, FOOT_Y + 29, 608, 2)
    self:setColor(col)
    love.graphics.rectangle("fill", 16, FOOT_Y + 29, 608 * clamp(timer / dur, 0, 1), 2)
end

-- Which hint row a page shows (song mode has rows of its own), and whether
-- it's the S page (drawn in the song's colour)
function Chrome:hintPageKey(mode)
    local Song = package.loaded["src.song"]
    if Song and Song.page and self:isPlayMode(mode) then
        if mode ~= "NORMAL" then return mode, true end
        if Song:writing() then return Song.pointing and "SONG_WRITE_POINT" or "SONG_WRITE", true end
        return Song.pointing and "SONG_POINT" or "SONG", true
    elseif Song and Song:isOn() and mode == "NORMAL" then
        return "NORMAL_SONG", false
    elseif Song and Song.page and mode == "TRACK" then
        return "SONG_ROWS", false
    elseif Song and Song.page and mode == "ERASE" then
        return "SONG_ERASE", false
    end
    return mode, false
end

function Chrome:drawFooterStrip(def)
    if self:geom().floor then return end          -- CORNERS: the floor has the hints
    local C = Config.COLORS
    local Menu = package.loaded["src.menu"]
    local rawMode = Modes.current or "NORMAL"
    local mode = (rawMode == "MENU_HOLD" or (rawMode == "MENU" and not (Menu and Menu.open)))
        and self:stageMode(rawMode) or rawMode
    local instCol = self:trackColor(Looper.activeTrack)

    self:setColor(C.BG)
    if self.hasChamferFrame and self:hasChamferFrame(mode) then
        -- Keep the bottom-left and bottom-right chamfered stage corners intact
        love.graphics.polygon("fill", 12, FOOT_Y + 1, 628, FOOT_Y + 1, 628, 343, 619, 352, 21, 352, 12, 343)
        self:setColor(C.GRID)
        love.graphics.line(12, FOOT_Y, 628, FOOT_Y)
    else
        love.graphics.rectangle("fill", 9, FOOT_Y + 1, 622, FOOT_H - 1, 4, 4)
        self:setColor(C.GRID)
        love.graphics.line(9, FOOT_Y, 631, FOOT_Y)
    end

    local key, songPage = self:hintPageKey(mode)
    if songPage then instCol = Config.COLORS.SONG end

    if Looper.toastTimer > 0 and not HELD_PAGES[mode] then
        self:drawToast(Looper.toastText, Looper.toastTimer, instCol)
        return
    end
    local style = (self.mockOpt and self.mockOpt.HINTS) or "CLASSIC"
    local hints = self.FOOTER_HINTS[key] or self.FOOTER_HINTS.NORMAL
    local glyphs = (style == "UNIFIED" or style == "CALM")
    if glyphs then
        local hintKey = key
        if mode == "TRACK" and key ~= "SONG_ROWS" then
            if Modes.trackPage.pending then hintKey = "TRACK_SWAP"
            elseif def and def.NO_FX then hintKey = "TRACK_LANE" end
        end
        if style == "CALM" then
            hints = self.FOOTER_HINTS_CALM[hintKey] or self.FOOTER_HINTS3[hintKey] or self.FOOTER_HINTS_CALM.NORMAL
        else
            hints = self.FOOTER_HINTS3[self:unifiedRestingKey(hintKey)] or self.FOOTER_HINTS3.NORMAL
        end
    elseif style ~= "CLASSIC" and self.FOOTER_HINTS2[key] then hints = self.FOOTER_HINTS2[key] end
    if not glyphs and mode == "TRACK" and key ~= "SONG_ROWS" then
        if Modes.trackPage.pending then hints = self.FOOTER_HINTS.TRACK_SWAP
        elseif def and def.NO_FX then hints = self.FOOTER_HINTS.TRACK_LANE end
    end
    local col = (mode == "NORMAL") and C.MUTED or (Config.MODE_COLORS[mode] or C.MUTED)
    local x = 18
    local tag = self.FOOTER_TAGS[key]
    if key ~= mode and key ~= "SONG_ROWS" and key ~= "SONG_ERASE" and key ~= "NORMAL_SONG" then col = Config.COLORS.SONG end
    if tag then
        local f = self.fontTiny
        local w = f:getWidth(tag) + 14
        self:setColor(col)
        love.graphics.rectangle("fill", x, MID - 8, w, 16, 3, 3)
        love.graphics.setFont(f)
        self:setColor(C.BG)
        love.graphics.print(tag, math_floor(x + 7), math_floor(MID - self:lineHeight(f) * 0.5))
        x = x + w + 12
    end
    if style == "CLASSIC" then
        self:drawHintRow(x, hints, col)
    elseif style == "UNIFIED" then
        self:drawHintRow3(x, hints, col, 622)
    elseif style == "CALM" then
        self:drawCalmRow(x, hints, col, 622)
    else
        self:drawHintRow2(x, hints, col, style)
    end
end

end
