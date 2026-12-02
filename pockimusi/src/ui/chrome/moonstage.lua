-- ============================================================================
-- src/ui/chrome/moonstage.lua — Settings pages in moonlight (TEST: PAGES)
-- (part of src/ui/chrome.lua: adds Chrome:drawModeStage())
--
-- Colour means playing; a settings page (CLOCK, TRACK, MIX, LIVE FX, ERASE,
-- FRESH, the menu) washes the instrument's world into moonlight, keeping a
-- trace of its colour so you still know whose page it is.
--   MOON    the instrument's sky drawn as faint silver outlines over a ground
--           tinted with a little of its colour (default)
--   TINT    the same sky, filled, nearly grey
--   COLOUR  the sky in full colour (before 2026-12-02)
--
-- MOON draws the sky once, offscreen, in neutral white at twice the size,
-- traces a one-pixel line inside each shape's edge, halves it
-- with smooth filtering and keeps the result; each frame after that is one
-- cached image.
-- No shader (some GLES 2 devices) falls back to TINT.
-- ============================================================================

local Config  = require("src.config")
local Display = require("src.ui.display")

local math_min, math_max, math_floor = math.min, math.max, math.floor

return function(Chrome)

local SX, SY, SW, SH = 9, 51, 622, 304      -- the stage, inside its frame

local EDGE_SRC = [[
extern vec2 texel;
extern vec3 silver;
extern vec3 tint;
extern float base;
float lum(vec2 uv) { return dot(Texel(MainTex, uv).rgb, vec3(0.299, 0.587, 0.114)); }
vec4 effect(vec4 color, Image tex, vec2 uv, vec2 sc) {
    float c = lum(uv);
    float n = lum(uv + vec2(0.0, -texel.y));
    float s = lum(uv + vec2(0.0,  texel.y));
    float w = lum(uv + vec2(-texel.x, 0.0));
    float e = lum(uv + vec2( texel.x, 0.0));
    // a one-pixel line on the bright side of each edge only (thin, no halo)
    float d = max(max(c - n, c - s), max(c - w, c - e));
    float line = smoothstep(0.035, 0.14, d);
    float fill = clamp((c - base) * 1.3, 0.0, 1.0);
    float la = line * 0.70;
    float fa = fill * 0.16;
    vec3 rgb = silver * la + tint * fa * (1.0 - la);
    return vec4(rgb, la + fa * (1.0 - la)) * color.a;
}
]]

local shader, shaderFailed
local cache = { key = nil, img = nil, k = 1 }

local WHITE = { 1, 1, 1, 1 }

-- A colour pulled most of the way to grey (keep = how much hue stays)
function Chrome.moonColor(col, keep)
    local l = 0.299 * col[1] + 0.587 * col[2] + 0.114 * col[3]
    local s = Config.COLORS.SILVER
    local g = { l * s[1] / 0.9, l * s[2] / 0.9, l * s[3] / 0.9 }
    return {
        math_min(1, g[1] + (col[1] - g[1]) * keep),
        math_min(1, g[2] + (col[2] - g[2]) * keep),
        math_min(1, g[3] + (col[3] - g[3]) * keep),
        1.0,
    }
end
local moonColor = Chrome.moonColor

local function getShader()
    if shader or shaderFailed then return shader end
    local ok, s = pcall(love.graphics.newShader, EDGE_SRC)
    if ok and s then shader = s else shaderFailed = true end
    return shader
end

-- Draw drawFn's 640x480 picture into a fresh canvas k times larger
-- (No MSAA canvas: LÖVE 11.5 resolved only a window-sized corner of one
-- larger than the window; drawing at 2x and halving smooths the edges anyway)
local function renderOffscreen(k, drawFn)
    local W, H = Config.SCREEN_W * k, Config.SCREEN_H * k
    local ok, canvas = pcall(love.graphics.newCanvas, W, H, { dpiscale = 1 })
    if not ok or not canvas then return nil end
    canvas:setFilter("linear", "linear")
    local saved = { Display.onCanvas, Display.scale, Display.offsetX, Display.offsetY }
    love.graphics.push("all")
    love.graphics.setCanvas(canvas)
    -- An explicit scissor the canvas's size: with none set, intersectScissor
    -- (Display:pushClip) clips to the window, which is smaller than this canvas
    love.graphics.setScissor(0, 0, W, H)
    love.graphics.origin()
    love.graphics.clear(0, 0, 0, 0)
    love.graphics.setShader()
    love.graphics.setBlendMode("alpha")
    -- Display:pushClip turns 640x480 rectangles into these canvas pixels
    Display.onCanvas, Display.scale, Display.offsetX, Display.offsetY = false, k, 0, 0
    love.graphics.scale(k, k)
    local okDraw = pcall(drawFn)
    Display.onCanvas, Display.scale, Display.offsetX, Display.offsetY = saved[1], saved[2], saved[3], saved[4]
    love.graphics.pop()
    if not okDraw then canvas:release(); return nil end
    return canvas
end

-- The outline picture for one instrument (cached until it, its colour or
-- the screen scale changes)
local function moonImage(self, def, instCol, lx, ly, rx, ry)
    local sh = getShader()
    if not sh then return nil end
    local k = math_min(2, math_max(1, math_floor((Display.scale or 1) * 1.0 + 0.5)))
    if Display.onCanvas then k = 1 end
    local key = string.format("%s|%.3f,%.3f,%.3f|%d|%d,%d,%d,%d", def and def.id or "?",
        instCol[1], instCol[2], instCol[3], k, lx, ly, rx, ry)
    if cache.key == key and cache.img then return cache.img, cache.k end

    if cache.img then cache.img:release(); cache.img = nil end
    -- Drawn at SS x the final size, traced
    -- there, then halved with linear filtering: thin lines without steps
    local SS = 2
    local hi = k * SS
    -- 1. the sky in neutral white: strongest contrast for the edges
    local haloDrawn = false
    local src = renderOffscreen(hi, function()
        haloDrawn = self:drawStageMood(def, WHITE, lx, ly, rx, ry)
    end)
    if not src then return nil end
    -- 2. edges -> silver lines, light areas -> a faint wash of the colour
    local tint = moonColor(instCol, 0.55)
    local base = Chrome.STAGE_SHADE * 0.9
    local traced = renderOffscreen(hi, function()
        love.graphics.origin()
        love.graphics.setShader(sh)
        sh:send("texel", { 1.0 / src:getWidth(), 1.0 / src:getHeight() })
        sh:send("silver", { Config.COLORS.SILVER[1], Config.COLORS.SILVER[2], Config.COLORS.SILVER[3] })
        sh:send("tint", { tint[1], tint[2], tint[3] })
        sh:send("base", base)
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(src, 0, 0)
        love.graphics.setShader()
    end)
    src:release()
    if not traced then return nil end
    -- 3. halve (each final pixel averages a 2x2 block)
    local dst = renderOffscreen(k, function()
        love.graphics.origin()
        love.graphics.setBlendMode("alpha", "premultiplied")
        love.graphics.setColor(1, 1, 1, 1)
        love.graphics.draw(traced, 0, 0, 0, 1 / SS, 1 / SS)
        love.graphics.setBlendMode("alpha")
    end)
    traced:release()
    if not dst then return nil end
    cache.key, cache.img, cache.k, cache.halo = key, dst, k, haloDrawn
    return dst, k
end

-- The stage under a settings page; returns whether an instrument sky was drawn
function Chrome:drawModeStage(def, instCol, lx, ly, rx, ry)
    local style = self.mockOpt.PAGES or "MOON"
    if style == "COLOUR" then
        return self:drawStageMood(def, instCol, lx, ly, rx, ry)
    end
    if style == "MOON" then
        local img, k = moonImage(self, def, instCol, lx, ly, rx, ry)
        if img then
            -- a ground with a trace of the instrument's colour
            self:setColor(Config.shade(moonColor(instCol, 0.4), Chrome.STAGE_SHADE * 0.8))
            love.graphics.rectangle("fill", SX, SY, SW, SH, 6, 6)
            local clip = Display:pushClip(SX, SY, SW, SH - 33)
            love.graphics.setColor(1, 1, 1, 1)
            love.graphics.setBlendMode("alpha", "premultiplied")
            love.graphics.draw(img, 0, 0, 0, 1 / k, 1 / k)
            love.graphics.setBlendMode("alpha")
            Display:popClip(clip)
            return cache.halo
        end
    end
    return self:drawStageMood(def, moonColor(instCol, 0.22), lx, ly, rx, ry)
end

end
