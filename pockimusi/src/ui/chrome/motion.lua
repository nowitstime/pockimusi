-- ============================================================================
-- src/ui/chrome/motion.lua — Sky Fades, the Menu Drawer, Press Ripples & Halo Twinkles
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
-- ============================================================================

local Config = require("src.config")
local Input  = require("src.input")
local Looper = require("src.looper")
local Modes  = require("src.modes")

local math_floor = math.floor
local math_sin   = math.sin
local math_cos   = math.cos
local math_pi    = math.pi

return function(Chrome)

local function motionOn(self) return self.mockOpt and self.mockOpt.MOTION == "ON" end

-- ----------------------------------------------------------------------------
-- Motion: the skies' fade, press ripples, a rare twinkle (the rest: moves.lua)
-- ----------------------------------------------------------------------------
Chrome.FADE_TIME = 0.35        -- colour sky <-> moonlit sky, playing <-> settings
Chrome.RIPPLE_TIME = 0.32
Chrome.TIP_TIME = 0.22         -- the star on the compass's tip as the D-pad is pressed
Chrome.MENU_PEEK = 0.28        -- fraction of the menu pulled up while SELECT + START are held
Chrome.MENU_OPEN_TIME = 0.18   -- seconds for the menu to glide the rest of the way up
Chrome.MENU_CLOSE_TIME = 0.18  -- seconds for the menu to slide back down

-- What the page stands on: "sky" (a playing page's colourful sky), "moon"
-- (a settings page's moonlit stage) or nil (no instrument sky: the S page)
local function stageKind(self, mode)
    local Song = package.loaded["src.song"]
    local song = Song and Song.page
    if self:isPlayMode(mode) then return (not song) and "sky" or nil end
    if mode == "TRACK" then return (not song) and "moon" or nil end
    if self.MOCK_PAGES[mode] then return "moon" end
    return nil
end

-- Pull-up / slide-down animation for the menu drawer (0 = off-screen bottom,
-- 1 = fully open at Y=52). Replaces the legacy grey stage during MENU_HOLD
-- and Menu.closing.
local function updateMenuAnim(self, now, mode, Menu)
    if self.bootCovering and self:bootCovering() then
        self.menuSlide, self.menuHoldFrac = 0, 0
        self.menuState, self.menuT0, self.menuWasOpen = "CLOSED", nil, false
        self.menuUnderMode = nil
        return
    end
    local isOpen = Menu and Menu.open and true or false
    local slide = self.menuSlide or 0
    local state = self.menuState or "CLOSED"
    local animated = motionOn(self)

    if isOpen then
        self.menuHoldFrac = 0
        self.menuWasOpen = true
        if not animated then
            self.menuSlide, self.menuState, self.menuT0 = 1, "OPEN", nil
            self.menuUnderMode = nil
            return
        end
        if state ~= "OPEN" then
            self.menuState = "OPEN"
            self.menuFrom, self.menuTo = slide, 1
            self.menuT0 = now
            self.menuDur = self.MENU_OPEN_TIME
        end
    elseif mode == "MENU_HOLD" then
        if state ~= "HOLD" then
            local from = Modes.menuHoldFrom
            if from and from ~= "MENU_HOLD" and from ~= "MENU" then
                self.menuUnderMode = from
            else
                self.menuUnderMode = Input.recLatched and "REC_LATCH" or "NORMAL"
            end
        end
        local hold = (Menu and Menu.HOLD and Menu.HOLD > 0) and Menu.HOLD or 0.3
        local held = Modes.menuHoldTime or 0
        local frac = Config.clamp(held / hold, 0, 1)
        self.menuHoldFrac = frac
        self.menuWasOpen = false
        self.menuState, self.menuT0 = "HOLD", nil
        local k = animated and (1 - (1 - frac) * (1 - frac)) or frac
        local target = k * self.MENU_PEEK
        if animated and slide > target then
            self.menuSlide = slide + (target - slide) * 0.25
        else
            self.menuSlide = target
        end
        return
    else
        self.menuHoldFrac = 0
        if self.menuWasOpen or (Menu and Menu.closing) then
            self.menuUnderMode = nil
        end
        if not animated then
            self.menuSlide, self.menuState, self.menuT0, self.menuWasOpen = 0, "CLOSED", nil, false
            self.menuUnderMode = nil
            return
        end
        if state == "OPEN" or state == "HOLD" then
            self.menuState = "CLOSING"
            self.menuFrom, self.menuTo = slide, 0
            self.menuT0 = now
            self.menuDur = (slide > 0.5) and self.MENU_CLOSE_TIME or math.max(0.09, self.MENU_CLOSE_TIME * 0.65)
        end
    end

    if self.menuT0 then
        local e = (self.menuDur and self.menuDur > 0) and ((now - self.menuT0) / self.menuDur) or 1
        if e >= 1 then
            self.menuSlide = self.menuTo
            self.menuT0 = nil
            if self.menuTo <= 0 then
                self.menuState = "CLOSED"
                self.menuWasOpen = false
                self.menuUnderMode = nil
            elseif self.menuTo >= 1 then
                self.menuUnderMode = nil
            end
        else
            local k = 1 - (1 - e) ^ 3
            self.menuSlide = self.menuFrom + (self.menuTo - self.menuFrom) * k
            if isOpen and self.menuSlide >= 0.99 then
                self.menuUnderMode = nil
            end
        end
    elseif isOpen and self.menuSlide >= 0.99 then
        self.menuUnderMode = nil
    end
end

-- The face buttons are round and send out a ring. The D-pad is a star, so its
-- tip flashes as one: whole on the first frame and gone fast. (An effect that
-- travels from a press looks late.)
local RIPPLE_BTNS = {
    { "X", 538, 134, 24 }, { "Y", 484, 188, 24 }, { "A", 592, 188, 24 }, { "B", 538, 242, 24 },
}
local DPAD_X, DPAD_Y = 102, 188

-- Called once per frame before the stage: notes a page change and new presses
function Chrome:motionUpdate()
    local now = love.timer.getTime()
    local mode = Modes.current or "NORMAL"
    local Menu = package.loaded["src.menu"]
    updateMenuAnim(self, now, mode, Menu)
    self:watchMoves()

    local menuOpen = Menu and Menu.open and true or false
    local effMode = self:stageMode(mode)
    local kind = stageKind(self, effMode)
    if menuOpen then
        -- The menu sheet brings its own pull-up/slide-down animation, so
        -- keep stage transition tracking aligned without flashing the stage
        self.transKey = effMode
        self.stageKindNow = kind
        self.transT0 = nil
    else
        if self.transKey ~= effMode then
            if self.transKey ~= nil then
                self.transT0 = now
                self.transSettings = not self:isPlayMode(effMode)
                -- sky -> moon or moon -> sky: the skies fade into each other
                self.transFade = self.stageKindNow ~= nil and kind ~= nil and self.stageKindNow ~= kind
            end
            self.transKey = effMode
        end
        self.stageKindNow = kind
    end
    if not motionOn(self) then self.ripples, self.tipFlash = nil, nil; return end
    self.ripples = self.ripples or {}
    if menuOpen or mode == "MENU" or mode == "MENU_HOLD" then return end
    -- colour is for playing: a settings page's rings are silver, like the page
    local col = self:isPlayMode(effMode) and self:trackColor(Looper.activeTrack) or Config.COLORS.SILVER
    for i = 1, #RIPPLE_BTNS do
        local b = RIPPLE_BTNS[i]
        if Input.pressed[b[1]] then
            self.ripples[#self.ripples + 1] = { x = b[2], y = b[3], t0 = now, col = col, r = b[4] }
        end
    end
    local p = Input.pressed
    if p.UP or p.DOWN or p.LEFT or p.RIGHT then
        -- one star: a diagonal's second key moves it to the diagonal's tip
        local dir = Input:get8WayDirection()
        if dir and dir ~= "NEUTRAL" then
            local x, y = self:compassPoint(DPAD_X, DPAD_Y, dir)
            self.tipFlash = { x = x, y = y, t0 = now, col = col }
        end
    end
end

-- While a playing page and a settings page swap, how much moonlight is on
-- the stage (0 = the colour sky, 1 = the moon stage); nil when not fading.
-- In COLOUR pages both skies are the same, so there is nothing to fade.
function Chrome:moonFade()
    if not (self.transFade and self.transT0) or not motionOn(self) then return nil end
    if (self.mockOpt.PAGES or "MOON") == "COLOUR" then return nil end
    local e = (love.timer.getTime() - self.transT0) / self.FADE_TIME
    if e >= 1 then return nil end
    local k = e * e * (3 - 2 * e)                 -- ease in and out
    return self.transSettings and k or 1 - k
end

function Chrome:drawMotionOverlay()
    if not motionOn(self) then return end
    local lg = love.graphics
    local now = love.timer.getTime()
    -- ripples (compact in-place to avoid allocating a fresh table every frame)
    local ripples = self.ripples
    if ripples and #ripples > 0 then
        local w = 0
        for i = 1, #ripples do
            local r = ripples[i]
            local e = (now - r.t0) / self.RIPPLE_TIME
            if e < 1 then
                w = w + 1
                ripples[w] = r
                local k = 1 - e
                -- a soft flash inside, then a bright ring running outwards
                self:setColor(r.col, k * k * 0.22)
                lg.circle("fill", r.x, r.y, r.r)
                self:setColor(r.col, k * 0.25)
                lg.setLineWidth(6)
                lg.circle("line", r.x, r.y, r.r + 2 + e * 22)
                self:setColor(r.col, k * 0.95)
                lg.setLineWidth(2)
                lg.circle("line", r.x, r.y, r.r + 2 + e * 22)
                lg.setLineWidth(1)
            end
        end
        for i = #ripples, w + 1, -1 do ripples[i] = nil end
    end
    local tip = self.tipFlash
    if tip then
        local k = 1 - (now - tip.t0) / self.TIP_TIME
        if k <= 0 then
            self.tipFlash = nil
        else
            self:setColor(tip.col, 0.35 * k * k)
            lg.circle("fill", tip.x, tip.y, 9)
            self:drawStarGlint(tip.x, tip.y, 5 + 12 * k * k, Config.COLORS.TEXT, math.min(1, 1.6 * k))
        end
    end
    -- a rare twinkle in the halo, beyond the controls (play pages while active/playing;
    -- suppressed when stopped and idle so idle frame throttling can truly rest)
    local mode = Modes.current or "NORMAL"
    local Menu = package.loaded["src.menu"]
    if Looper.playing and self:isPlayMode(mode) and not (Menu and Menu.open) then
        local period = 2.7
        local slot = math_floor(now / period)
        local f = (now - slot * period) / 0.9
        if f < 1 then
            local hsh = (slot * 2654435761) % 4294967296
            local side = (hsh % 2 == 0) and 102 or 538
            local ang = ((hsh / 7) % 360) * math_pi / 180
            local rr = 80 + (hsh % 17)
            local tx, ty = side + math_cos(ang) * rr, 188 + math_sin(ang) * rr
            if ty > 62 and ty < 312 then
                self:drawStarGlint(tx, ty, 2 + math_sin(f * math_pi) * 4, Config.COLORS.TEXT, math_sin(f * math_pi) * 0.7)
            end
        end
    end
end


end
