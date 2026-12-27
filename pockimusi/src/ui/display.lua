-- ============================================================================
-- src/ui/display.lua — Fit the 640x480 picture to any window or screen
--
-- The game is laid out at 640x480. Display scales it as large as fits,
-- keeps the shape (4:3), centres it and paints black bars around it.
--
-- Two looks:
--   CRISP  everything is drawn at the screen's full resolution. Shapes and
--          text stay sharp at any size (fonts are rebuilt at the new size).
--   PIXEL  the picture is drawn at 640x480 and then enlarged with
--          nearest-neighbour, like the handheld's own screen blown up.
--
-- High-DPI screens (a Mac's Retina, Windows display scaling): the window
-- asks for the screen's real pixels (conf.lua), and the fonts are
-- rasterised for scale x the screen's DPI scale, so nothing is drawn small
-- and then stretched by the system.
--
-- Keys (desktop / laptop): F9 switches the look, F11 toggles fullscreen,
-- F8 the font set (src/ui/fonts.lua). 1 / 2 / 3 step the last three display
-- settings changed (Ctrl or Alt steps back; Chrome:cycleRecent). All are
-- remembered in display.txt next to the session saves.
-- ============================================================================

local Config = require("src.config")
local Fonts  = require("src.ui.fonts")
local Prefs  = require("src.prefs")

local math_min, math_floor = math.min, math.floor

local function dpiScale()
    local g = love.graphics
    local s = g and g.getDPIScale and g.getDPIScale()
    return (type(s) == "number" and s > 0) and s or 1
end

local Display = {
    FILE = Prefs.FILE,
    STYLES = { "CRISP", "PIXEL" },

    style = "CRISP",
    fullscreen = false,
    audioEngine = "NATIVE",              -- "NATIVE" (v2, default) | "LOVE" (v1)
    audioShim   = Prefs.defaultAudioShim(), -- "MINIAUDIO" (Linux/Win) | "QUEUEABLE" (Android/macOS)

    scale = 1.0, offsetX = 0, offsetY = 0,  -- where the 640x480 picture lands
    fontScale = nil,                        -- the scale the fonts were last built for
    canvas = nil,                           -- PIXEL: the 640x480 drawing surface
    canvasFailed = false,                   -- PIXEL unavailable: stay CRISP
    oldFrame = nil,                         -- the screen as it was, for a fade (holdOldFrame)
    snap = false,                           -- CRISP and scaled: text onto whole pixels
}

-- ---------------------------------------------------------------------------
-- Remembered settings (delegated to src/prefs.lua)
-- ---------------------------------------------------------------------------
function Display:load()
    local data = Prefs.read(self.STYLES)
    if not data then return end
    if data.style then self.style = data.style end
    self.fullscreen = data.fullscreen
    if data.font then Fonts:setByName(data.font) end
    if data.audioEngine then self.audioEngine = data.audioEngine end
    if data.audioShim then self.audioShim = data.audioShim end
    self.audioBlock = data.audioBlock
    self.mockOpts = data.mockOpts
    self.recent = data.recent
end

function Display:save()
    local ch = self.chrome
    Prefs.write({
        style = self.style,
        fullscreen = self.fullscreen,
        font = Fonts.set,
        audioEngine = self.audioEngine,
        audioShim = self.audioShim,
        mockOpt = ch and ch.mockOpt or nil,
        mockOptOrder = ch and ch.MOCK_OPT_ORDER or nil,
        recent = ch and ch.recent or nil,
        hand = self.hand,
    })
end

function Display:cycleAudioEngine()
    self.audioEngine = (self.audioEngine == "NATIVE") and "LOVE" or "NATIVE"
    -- Pre-extract any embedded native library to the save directory now so
    -- conf.lua can detect it on the next boot when Shim B (MINIAUDIO) is active.
    if self.audioEngine == "NATIVE" then
        pcall(function() require("src.synth.backend_native").isAvailable() end)
    end
    self:save()
    return "AUDIO ENGINE: " .. (self.audioEngine == "NATIVE" and "V2 NATIVE" or "V1 LOVE") .. " (RESTART TO APPLY)"
end

-- TESTING -> SMOOTHING: the window's MSAA on the next boot (conf.lua reads
-- msaa= from display.txt before the window opens). AUTO = 2x on the
-- handheld, 4x elsewhere
local MSAA_STEPS = { false, "0", "2", "4" }
function Display:cycleMSAA(dir)
    local cur = Prefs.readHand("msaa") or false
    local idx = 1
    for i, v in ipairs(MSAA_STEPS) do if v == cur then idx = i end end
    local nextV = MSAA_STEPS[(idx - 1 + (dir or 1)) % #MSAA_STEPS + 1]
    self.hand = { msaa = nextV }
    self:save()
    self.hand = nil
    local w = love and love.window
    local now = w and w.getMode and select(3, w.getMode())
    local nowS = (type(now) == "table" and now.msaa) and (now.msaa .. "X") or "?"
    local label = (nextV == false) and "AUTO" or (nextV == "0" and "OFF" or (nextV .. "X"))
    return "SMOOTHING: " .. label .. " NEXT BOOT (NOW " .. nowS .. ")"
end

function Display:cycleAudioShim()
    self.audioShim = (self.audioShim == "MINIAUDIO") and "QUEUEABLE" or "MINIAUDIO"
    self:save()
    return "AUDIO SHIM: " .. self.audioShim .. " (RESTART TO APPLY)"
end

-- Call once at boot, after Chrome:init()
function Display:init(chrome)
    self.chrome = chrome
    local prevFont = Fonts.set
    self:load()
    -- Chrome:init() already built fonts at 1x for prevFont; only force a
    -- rebuild on first draw if display.txt selected a different font set.
    self.fontScale = (Fonts.set == prevFont) and 1 or nil
    if chrome and chrome.setMockOpt and self.mockOpts then
        for key, v in pairs(self.mockOpts) do chrome:setMockOpt(key, v) end
    end
    if chrome and chrome.setRecent and self.recent then chrome:setRecent(self.recent) end
    if self.fullscreen then self:applyFullscreen() end
end

function Display:applyFullscreen()
    local w = love.window
    if w and w.setFullscreen then pcall(w.setFullscreen, self.fullscreen, "desktop") end
end

-- ---------------------------------------------------------------------------
-- Toggles (return a short label for a toast)
-- ---------------------------------------------------------------------------
function Display:cycleStyle()
    local idx = 1
    for i, s in ipairs(self.STYLES) do
        if s == self.style then idx = i end
    end
    self.style = self.STYLES[idx % #self.STYLES + 1]
    self:save()
    return "DISPLAY: " .. self.style
end

function Display:toggleFullscreen()
    self.fullscreen = not self.fullscreen
    self:applyFullscreen()
    self:save()
    return self.fullscreen and "FULLSCREEN" or "WINDOWED"
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------
function Display:layout()
    local winW, winH = love.graphics.getDimensions()
    local W, H = Config.SCREEN_W, Config.SCREEN_H
    self.scale = math_min(winW / W, winH / H)
    self.offsetX = math_floor((winW - W * self.scale) * 0.5)
    self.offsetY = math_floor((winH - H * self.scale) * 0.5)
end

-- The fonts are rasterised for `s` pixels per layout pixel. Their sizes as
-- the layout measures them don't change, so nothing moves.
function Display:setFontScale(s)
    s = math_floor(s * 100 + 0.5) / 100     -- don't rebuild for tiny wobbles
    if s < 1 then s = 1 end
    if self.fontScale == s then return end
    self.fontScale = s
    if self.chrome and self.chrome.makeFonts then self.chrome:makeFonts(s) end
end

-- A point of the 640x480 picture moved onto the nearest whole screen pixel
-- (in the coordinates of the current transform)
function Display:snapPoint(x, y)
    local g = love.graphics
    if not (g.transformPoint and g.inverseTransformPoint) then return x, y end
    local d = self._dpi or dpiScale()
    local sx, sy = g.transformPoint(x, y)
    if not sy then return x, y end
    sx = math_floor(sx * d + 0.5) / d
    sy = math_floor(sy * d + 0.5) / d
    local lx, ly = g.inverseTransformPoint(sx, sy)
    if not ly then return x, y end
    return lx, ly
end

function Display:getCanvas()
    if self.canvas or self.canvasFailed then return self.canvas end
    local W, H = Config.SCREEN_W, Config.SCREEN_H
    -- Smooth edges at 640x480 like the window's own MSAA; plain canvas if the
    -- GPU can't (some Android GLES 2 devices)
    -- (dpiscale 1: really 640x480 pixels, even on a high-DPI screen)
    local ok, c = pcall(love.graphics.newCanvas, W, H, { msaa = 2, dpiscale = 1 })
    if not ok or not c then ok, c = pcall(love.graphics.newCanvas, W, H, { dpiscale = 1 }) end
    if not ok or not c then ok, c = pcall(love.graphics.newCanvas, W, H) end
    if ok and c then
        c:setFilter("nearest", "nearest")
        self.canvas = c
    else
        self.canvasFailed = true
    end
    return self.canvas
end

-- ---------------------------------------------------------------------------
-- The last frame, for fades between pages (src/ui/chrome/moves.lua)
-- ---------------------------------------------------------------------------
-- A frame that may be faded away is drawn into a canvas the window's size,
-- then pasted. Two are enough: the one being drawn and the one held.
local frames = { cur = nil, last = nil, failed = false, w = 0, h = 0 }

local function frameCanvas(self)
    local g = love.graphics
    if frames.failed or not (g.newCanvas and g.setCanvas) then return nil end
    local w, h = g.getDimensions()
    if frames.w ~= w or frames.h ~= h then
        for _, c in ipairs({ frames.cur or false, frames.last or false, self.oldFrame or false }) do
            if c and c.release then c:release() end
        end
        frames.cur, frames.last, self.oldFrame = nil, nil, nil
        frames.w, frames.h = w, h
    end
    if not frames.cur then
        -- smoothed like the window: the kept panels (panelcache.lua) are
        -- built for its MSAA and would be built again for another
        local win = love.window
        local flags = win and win.getMode and select(3, win.getMode())
        local msaa = type(flags) == "table" and flags.msaa or 0
        local ok, c = pcall(g.newCanvas, w, h, { msaa = msaa })
        if not ok or not c or c:getMSAA() ~= msaa then
            if ok and c then c:release() end
            frames.failed = true
            return nil
        end
        frames.cur = c
    end
    return frames.cur
end

-- Hold the frame just shown as the old picture. False if it wasn't kept.
function Display:holdOldFrame()
    if not frames.last then return false end
    frames.cur, self.oldFrame, frames.last = self.oldFrame, frames.last, nil
    return true
end

-- The old picture over the whole screen, moved by (dx, dy) layout pixels
function Display:drawOldFrame(alpha, dx, dy)
    local g, s = love.graphics, self.scale
    g.setColor(alpha, alpha, alpha, alpha)
    g.setBlendMode("alpha", "premultiplied")
    g.draw(self.oldFrame, (dx or 0) - self.offsetX / s, (dy or 0) - self.offsetY / s, 0, 1 / s, 1 / s)
    g.setBlendMode("alpha")
    g.setColor(1, 1, 1, 1)
end

-- Where a layout point is in the old picture
function Display:oldFrameUV(x, y)
    return (x * self.scale + self.offsetX) / frames.w, (y * self.scale + self.offsetY) / frames.h
end

-- Draw one frame, keeping it if a fade may need it
function Display:draw(drawFn)
    local keep = self.chrome and self.chrome.keepsFrame and self.chrome:keepsFrame()
    local c = keep and frameCanvas(self) or nil
    frames.last = nil
    if not c then return self:drawPicture(drawFn) end
    local g = love.graphics
    self.target = c
    g.setCanvas(c)
    g.clear(0, 0, 0, 1)
    self:drawPicture(drawFn)
    self.target = nil
    g.setCanvas()
    g.setColor(1, 1, 1, 1)
    g.setBlendMode("alpha", "premultiplied")
    g.draw(c, 0, 0)
    g.setBlendMode("alpha")
    frames.last = c
end

-- drawFn draws the 640x480 picture
function Display:drawPicture(drawFn)
    local bg = Config.COLORS.BG
    local W, H = Config.SCREEN_W, Config.SCREEN_H
    self:layout()

    local native1x = (self.offsetX == 0 and self.offsetY == 0 and math.abs(self.scale - 1.0) < 0.001)
    local canvas = (not native1x) and self.style == "PIXEL" and self:getCanvas()
    if canvas then
        self.snap = false
        self:setFontScale(1)
        love.graphics.setCanvas(canvas)
        love.graphics.clear(bg[1], bg[2], bg[3], 1.0)
        self.onCanvas = true
        drawFn()
        self.onCanvas = false
        love.graphics.setCanvas(self.target)

        love.graphics.clear(0, 0, 0, 1)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(canvas, self.offsetX, self.offsetY, 0, self.scale, self.scale)
        return
    end

    local d = dpiScale()
    self._dpi = d
    local px = self.scale * d                -- screen pixels per layout pixel
    self:setFontScale(px)
    -- At exactly 1:1 every layout position is already a whole pixel
    self.snap = math.abs(px - 1) > 0.001
    if native1x then
        -- Native 640x480 (e.g. RG35XX Plus): clear straight to BG, skipping
        -- redundant black clear + 640x480 overdraw rect + full-screen scissor.
        love.graphics.clear(bg[1], bg[2], bg[3], 1.0)
        drawFn()
        return
    end
    love.graphics.clear(0, 0, 0, 1)
    love.graphics.push()
    love.graphics.translate(self.offsetX, self.offsetY)
    love.graphics.scale(self.scale, self.scale)
    love.graphics.setColor(bg[1], bg[2], bg[3], 1.0)
    love.graphics.rectangle("fill", 0, 0, W, H)
    -- Keep anything drawn past the edges out of the bars
    love.graphics.setScissor(self.offsetX, self.offsetY, math_floor(W * self.scale + 0.5), math_floor(H * self.scale + 0.5))
    drawFn()
    love.graphics.setScissor()
    love.graphics.pop()
end

-- Zero-allocation scissor clip stack
local clipStack = {}
local clipTop = 0

-- Clip what is drawn next to a rectangle of the 640x480 picture (inside any
-- clip already set). Returns an integer token to hand back to popClip.
function Display:pushClip(x, y, w, h)
    local px, py, pw, ph = love.graphics.getScissor()
    local cx = x + (self.translateX or 0)
    local cy = y + (self.translateY or 0)
    if self.onCanvas then
        love.graphics.intersectScissor(cx, cy, w, h)
    else
        local s = self.scale or 1
        love.graphics.intersectScissor((self.offsetX or 0) + cx * s, (self.offsetY or 0) + cy * s, w * s, h * s)
    end
    local idx = clipTop * 4
    clipStack[idx + 1] = px
    clipStack[idx + 2] = py
    clipStack[idx + 3] = pw
    clipStack[idx + 4] = ph
    clipTop = clipTop + 1
    return clipTop
end

function Display:popClip(prev)
    if type(prev) == "table" then
        if prev[1] then
            love.graphics.setScissor(prev[1], prev[2], prev[3], prev[4])
        else
            love.graphics.setScissor()
        end
        return
    end
    if clipTop <= 0 then
        love.graphics.setScissor()
        return
    end
    local target = (type(prev) == "number" and prev >= 1 and prev <= clipTop) and prev or clipTop
    clipTop = target - 1
    local idx = clipTop * 4
    local px = clipStack[idx + 1]
    if px then
        love.graphics.setScissor(px, clipStack[idx + 2], clipStack[idx + 3], clipStack[idx + 4])
    else
        love.graphics.setScissor()
    end
end

return Display
