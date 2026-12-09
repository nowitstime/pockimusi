-- ============================================================================
-- src/ui/chrome/motion.lua — Page Transitions, Press Ripples & Halo Twinkles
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
-- Motion: page transitions, press ripples, a rare twinkle
-- ----------------------------------------------------------------------------
Chrome.TRANS_TIME = 0.18
Chrome.FADE_TIME = 0.35        -- colour sky <-> moonlit sky, playing <-> settings
Chrome.RIPPLE_TIME = 0.32

-- What the page stands on: "sky" (a playing page's colourful sky), "moon"
-- (a settings page's moonlit stage) or nil (no instrument sky: the S page)
local function stageKind(self, mode, Menu)
    local Song = package.loaded["src.song"]
    local song = Song and Song.page
    if Menu and Menu.open then return "moon" end
    if self:isPlayMode(mode) then return (not song) and "sky" or nil end
    if mode == "TRACK" then return (not song) and "moon" or nil end
    if self.MOCK_PAGES[mode] then return "moon" end
    return nil
end

-- Called once per frame before the stage: notes a page change and new presses
function Chrome:motionUpdate()
    local now = love.timer.getTime()
    local mode = Modes.current or "NORMAL"
    local Menu = package.loaded["src.menu"]
    local key = mode .. ((Menu and Menu.open) and ":MENU" or "")
    local kind = stageKind(self, mode, Menu)
    if self.transKey ~= key then
        if self.transKey ~= nil then
            self.transT0 = now
            self.transSettings = not self:isPlayMode(mode) or (Menu and Menu.open)
            -- sky -> moon or moon -> sky: the skies fade into each other
            self.transFade = self.stageKindNow ~= nil and kind ~= nil and self.stageKindNow ~= kind
        end
        self.transKey = key
    end
    self.stageKindNow = kind
    if not motionOn(self) then self.ripples = nil; return end
    self.ripples = self.ripples or {}
    if Menu and Menu.open then return end
    local face = { X = { 538, 134 }, Y = { 484, 188 }, A = { 592, 188 }, B = { 538, 242 } }
    local dirs = { UP = { 102, 133 }, DOWN = { 102, 243 }, LEFT = { 47, 188 }, RIGHT = { 157, 188 } }
    local col = self:trackColor(Looper.activeTrack)
    for btn, p in pairs(face) do
        if Input.pressed[btn] then self.ripples[#self.ripples + 1] = { x = p[1], y = p[2], t0 = now, col = col, r = 24 } end
    end
    for btn, p in pairs(dirs) do
        if Input.pressed[btn] then self.ripples[#self.ripples + 1] = { x = p[1], y = p[2], t0 = now, col = col, r = 8 } end
    end
end

-- The rise-and-fade of a page that just opened: returns the y offset to draw
-- the stage at, and how much dark is still over it
function Chrome:transitionState()
    if not motionOn(self) or not self.transT0 then return 0, 0 end
    if self:moonFade() then return 0, 0 end      -- the skies' fade is the transition
    local e = (love.timer.getTime() - self.transT0) / self.TRANS_TIME
    if e >= 1 then return 0, 0 end
    local k = 1 - (1 - e) ^ 3                     -- ease out
    return (self.transSettings and (1 - k) * 8 or 0), (1 - k) * 0.8
end

-- While a playing page and a settings page swap, how much moonlight is on
-- the stage (0 = the colour sky, 1 = the moon stage); nil when not fading.
-- In COLOUR pages both skies are the same, so the old rise plays instead.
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
    -- ripples
    local keep = {}
    for _, r in ipairs(self.ripples or {}) do
        local e = (now - r.t0) / self.RIPPLE_TIME
        if e < 1 then
            keep[#keep + 1] = r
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
    self.ripples = keep
    -- a rare twinkle in the halo, beyond the controls (play pages only)
    local mode = Modes.current or "NORMAL"
    local Menu = package.loaded["src.menu"]
    if self:isPlayMode(mode) and not (Menu and Menu.open) then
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
