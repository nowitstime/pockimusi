-- ============================================================================
-- src/ui/chrome/menu_help.lua — MENU -> HELP: CONTROLS and FOUND
-- (part of src/ui/chrome.lua: adds Chrome:drawMenuHelp(), drawHelpControls(),
-- drawHelpFound() and foundMove())
--
--   CONTROLS  every control on one page, grouped the way the grammar works
--             (play, record, perform, erase, pages), each line drawn as a
--             floor hint: the same caps, HOLD and 2x tags, and words. If a new
--             combo doesn't fit on this page, the grammar is getting too big.
--   FOUND     a star map of what this device has done (src/stats.lua keeps
--             which stars are lit). A dim star still says what it is and how
--             to get there; nothing is locked. The D-pad moves between stars.
-- ============================================================================

local Config = require("src.config")
local Menu   = require("src.menu")
local Stats  = require("src.stats")

local clamp = Config.clamp
local math_floor = math.floor

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422

local function K(...) return { "cap", { ... } } end
local function DP(arms) return { "dpad", arms } end
local function FC(btns) return { "face", btns } end

-- ---------------------------------------------------------------------------
-- CONTROLS
-- ---------------------------------------------------------------------------
Chrome.HELP_CONTROLS = {
    {   -- left column
        { "PLAY", {
            { g = { FC("XYAB") }, w = "PLAY THIS TRACK" },
            { g = { DP("UDLR") }, w = "WHERE: PITCH, CHORD, FEEL" },
            { g = { K("L1"), "/", K("R1") }, w = "LOWER / HIGHER" },
            { g = { K("SELECT") }, w = "NEXT TRACK" },
        } },
        { "RECORD", {
            { g = { K("L2") }, w = "RECORD ON / OFF" },
            { g = { K("L2") }, w = "RECORD WHILE HELD", how = "hold" },
            { g = { K("START") }, w = "PLAY / PAUSE" },
            { g = { K("START") }, w = "BACK TO BAR 1", how = "double" },
        } },
        { "PERFORM", {
            { g = { K("R2"), "+", FC("XYAB") }, w = "MUTE TRACKS 1-4", how = "hold" },
            { g = { K("R2"), "+", DP("UDLR") }, w = "PUNCH-IN FX", how = "hold" },
        } },
    },
    {   -- right column
        { "ERASE", {
            { g = { K("L2", "R2"), "+", FC("XYAB") }, w = "CLEAR A PAD", how = "hold" },
            { g = { K("L2", "R2"), "+", DP("L") }, w = "UNDO", how = "hold" },
            { g = { K("L2", "R2"), "+", K("START") }, w = "CLEAR TRACK", how = "hold" },
            { g = { K("L2", "R2"), "+", K("SELECT") }, w = "FRESH SESSION", how = "hold" },
        } },
        { "PAGES", {
            { g = { K("SELECT") }, w = "SOUND", how = "hold" },
            { g = { K("START") }, w = "CLOCK", how = "hold" },
            { g = { K("SELECT", "R2") }, w = "MIX", how = "hold" },
            { g = { K("SELECT", "START") }, w = "MENU", how = "hold" },
        } },
    },
}

local function drawColumn(self, x, y, groups, w)
    local C = Config.COLORS
    for _, grp in ipairs(groups) do
        love.graphics.setFont(self.fontTiny)
        local sw = self.fontTiny:getWidth(grp[1])
        self:setColor(C.SILVER, 0.75)
        love.graphics.print(grp[1], x, y)
        self:setColor(C.SILVER, 0.16)
        love.graphics.line(x + sw + 6, y + 6, x + w, y + 6)
        y = y + 18
        for _, h in ipairs(grp[2]) do
            local hh = { g = h.g, w = h.w, how = h.how, c = C.TEXT }
            self:atHintLine(y + 10, function() self:drawUnifiedHint(x + 4, hh, C.MUTED) end)
            y = y + 25
        end
        y = y + 8
    end
    return y
end

function Chrome:drawHelpControls()
    self:drawMenuFrame("CONTROLS", "HELP")
    local top = Y + 62
    drawColumn(self, X + 26, top, self.HELP_CONTROLS[1], 270)
    drawColumn(self, X + 320, top, self.HELP_CONTROLS[2], 270)
    self:drawMenuFooter("EVERY CONTROL, IN THE FLOOR'S OWN GLYPHS     -     A  BACK")
end

-- ---------------------------------------------------------------------------
-- FOUND
-- ---------------------------------------------------------------------------
-- Stars in screen coordinates, roughly in the order people find things:
-- the first ones on the left, the deeper ones out to the right. `id` is the
-- key src/stats.lua lights (Stats.FOUND_IDS).
Chrome.FOUND_STARS = {
    { id = "PLAY",   n = "PLAY",       x = 70,  y = 300, what = "THE FACE BUTTONS PLAY THE TRACK",
      how = { g = { FC("XYAB") }, w = "PLAY" } },
    { id = "RECORD", n = "RECORD",     x = 140, y = 230, what = "CATCH WHAT YOU PLAY",
      how = { g = { K("L2") }, w = "RECORD" } },
    { id = "TRACKS", n = "NEXT TRACK", x = 120, y = 360, what = "FOUR TRACKS AND THE CHORDS",
      how = { g = { K("SELECT") }, w = "NEXT TRACK" } },
    { id = "LAYER",  n = "LAYER",      x = 230, y = 270, what = "STACK TAKES ON ONE TRACK",
      how = { g = { K("L2") }, w = "RECORD AGAIN ON TOP" } },
    { id = "SOUND",  n = "SOUND",      x = 250, y = 170, what = "PICK AND SHAPE THE INSTRUMENT",
      how = { g = { K("SELECT") }, w = "SOUND", how = "hold" } },
    { id = "CHORDS", n = "CHORDS",     x = 330, y = 330, what = "TRACK C STEERS THE HARMONY",
      how = { g = { DP("UDLR") }, w = "ON TRACK C" } },
    { id = "FX",     n = "LIVE FX",    x = 345, y = 215, what = "STUTTER, FILTER, CRUSH, SLOW",
      how = { g = { K("R2") }, w = "LIVE FX", how = "hold" } },
    { id = "CLOCK",  n = "CLOCK",      x = 430, y = 150, what = "TEMPO, KEY, SCALE AND GRID",
      how = { g = { K("START") }, w = "CLOCK", how = "hold" } },
    { id = "UNDO",   n = "UNDO",       x = 440, y = 290, what = "TAKE BACK THE LAST TAKE",
      how = { g = { K("L2", "R2"), "+", DP("L") }, w = "UNDO", how = "hold" } },
    { id = "MIX",    n = "MIX",        x = 520, y = 230, what = "LEVELS AND MUTES",
      how = { g = { K("SELECT", "R2") }, w = "MIX", how = "hold" } },
    { id = "BEND",   n = "BEND",       x = 520, y = 350, what = "MOVE THE D-PAD WHILE A NOTE RINGS",
      how = { g = { DP("UDLR") }, w = "WHILE A NOTE IS HELD" } },
    { id = "SONG",   n = "SONG",       x = 585, y = 160, what = "CHAIN PATTERNS INTO A SONG",
      how = { g = { K("SELECT", "START") }, w = "MENU: SONG MODE", how = "hold" } },
}
Chrome.FOUND_LINKS = { { 1, 2 }, { 1, 3 }, { 2, 4 }, { 2, 5 }, { 4, 6 }, { 4, 7 }, { 5, 7 }, { 7, 8 },
    { 7, 9 }, { 6, 9 }, { 9, 10 }, { 8, 10 }, { 9, 11 }, { 10, 12 } }

-- The star the D-pad moves to from star `i`: the nearest one that way
-- (distance along the way counts once, across it twice). `i` if none.
function Chrome:foundMove(i, dir)
    local stars = self.FOUND_STARS
    local from = stars[i] or stars[1]
    local ax = (dir == "LEFT" and -1) or (dir == "RIGHT" and 1) or 0
    local ay = (dir == "UP" and -1) or (dir == "DOWN" and 1) or 0
    local best, bestD = i, math.huge
    for j, s in ipairs(stars) do
        local dx, dy = s.x - from.x, s.y - from.y
        local along = dx * ax + dy * ay
        if j ~= i and along > 0 then
            local across = math.abs(dx * ay - dy * ax)
            local d = along + 2 * across
            if d < bestD then best, bestD = j, d end
        end
    end
    return best
end

-- Stars found since the page was last open light up once: their lines draw to
-- them from the stars already lit, then the star catches. How far each part
-- is (0 = not begun, 1 = done and at rest); `new` is false for the rest.
Chrome.FOUND_DRAW, Chrome.FOUND_LIGHT = 0.45, 0.8

function Chrome:drawHelpFound()
    local C = Config.COLORS
    local lg = love.graphics
    local Looper = require("src.looper")
    local stars, lit = self.FOUND_STARS, 0
    for _, s in ipairs(stars) do
        if Stats:isFound(s.id) then lit = lit + 1 end
    end
    self:drawMenuFrame("FOUND", lit .. " OF " .. #stars .. " ON THIS DEVICE")
    local instCol = self:trackColor(Looper.activeTrack)
    local env = self:beatEnv()
    -- (asked for once per opening: the page wasn't drawn last frame)
    local now = love.timer.getTime()
    if now - (self.foundDrawnAt or -9) > 0.25 then
        local new = Stats:takeNewFound()
        self.fx.found = nil
        if new and self:motionOn() then
            self:startFx("found", 0.35 + self.FOUND_DRAW + self.FOUND_LIGHT, { new = new })
        end
    end
    self.foundDrawnAt = now
    local e, fx = self:fxAge("found")
    local new = e and fx.new or nil
    local t = e and (e * fx.dur - 0.35) or 0
    local lineK = self.easeOut(t / self.FOUND_DRAW)
    local lightK = clamp((t - self.FOUND_DRAW + 0.05) / self.FOUND_LIGHT, 0, 1)
    for _, l in ipairs(self.FOUND_LINKS) do
        local a, b = stars[l[1]], stars[l[2]]
        local both = Stats:isFound(a.id) and Stats:isFound(b.id)
        local fresh = both and new and (new[a.id] or new[b.id])
        self:setColor(C.SILVER, (both and not fresh) and 0.42 or 0.12)
        lg.setLineWidth((both and not fresh) and 1.2 or 1)
        lg.line(a.x, a.y, b.x, b.y)
        if fresh and lineK > 0 then
            if new[a.id] and not new[b.id] then a, b = b, a end       -- from the star already lit
            local x, y = a.x + (b.x - a.x) * lineK, a.y + (b.y - a.y) * lineK
            self:setColor(C.TEXT, 1 - 0.55 * lightK)
            lg.setLineWidth(1.6)
            lg.line(a.x, a.y, x, y)
            if lineK < 1 then self:drawStarGlint(x, y, 6, C.TEXT, 1) end
        end
    end
    lg.setLineWidth(1)
    for _, s in ipairs(stars) do
        local on = Stats:isFound(s.id)
        local lighting = on and new and new[s.id]
        if lighting and lightK <= 0 then on = false end
        if on then
            if lighting and lightK < 1 then
                self:setColor(C.TEXT, 0.3 * (1 - lightK))
                lg.circle("fill", s.x, s.y, 9 + 14 * self.easeOut(lightK))
                self:setColor(C.TEXT, 0.8 * (1 - lightK))
                lg.circle("line", s.x, s.y, 9 + 26 * self.easeOut(lightK))
                self:drawStarGlint(s.x, s.y, 7 + 16 * (1 - lightK), C.TEXT, 1)
            end
            self:setColor(C.TEXT, 0.10)
            lg.circle("fill", s.x, s.y, 9)
            self:drawStarGlint(s.x, s.y, 7, C.TEXT, 1)
        else
            self:setColor(C.DIM)
            lg.circle("line", s.x, s.y, 3.5)
        end
        lg.setFont(self.fontTiny)
        local w = self.fontTiny:getWidth(s.n)
        self:setColor(on and C.TEXT or C.MUTED, on and 1 or 0.8)
        lg.print(s.n, math_floor(s.x - w * 0.5), s.y + 11)
    end
    local cur = stars[Menu.foundRow] or stars[1]
    local on = Stats:isFound(cur.id)
    self:setColor(instCol, 0.5 + 0.4 * env)
    lg.setLineWidth(1.6)
    lg.circle("line", cur.x, cur.y, 13 + 1.5 * env)
    lg.setLineWidth(1)
    -- what the cursor's star is, and how to get there
    local by = Y + H - 62
    self:setColor(C.SILVER, 0.16)
    lg.line(X + 20, by - 16, X + W - 20, by - 16)
    lg.setFont(self.fontMed)
    self:setColor(on and C.TEXT or C.MUTED)
    lg.print(cur.n, X + 26, by - 9)
    local nx = X + 26 + self.fontMed:getWidth(cur.n) + 14
    local hh = { g = cur.how.g, w = cur.how.w, how = cur.how.how, c = C.TEXT }
    local hw = self:drawUnifiedHint(0, hh, C.MUTED, true)
    local hx = X + W - 26 - hw
    local maxWhatW = math.max(0, hx - 12 - nx)
    lg.setFont(self.fontSmall)
    self:setColor(C.MUTED)
    lg.print(self:fitText(cur.what, self.fontSmall, maxWhatW), nx, by - 6)
    self:atHintLine(by + 1, function() self:drawUnifiedHint(hx, hh, C.MUTED) end)
    self:drawMenuFooter("NOT FOUND YET: DIM     -     D-PAD  MOVE   A  BACK")
end

-- ---------------------------------------------------------------------------
-- The HELP list
-- ---------------------------------------------------------------------------
function Chrome:drawMenuHelp()
    self:drawMenuListPage("HELP", nil, Menu.HELP_ITEMS, Menu.helpRow, {})
end

end
