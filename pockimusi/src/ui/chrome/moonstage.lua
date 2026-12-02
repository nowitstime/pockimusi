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
-- MOON draws the sky once, offscreen, in neutral white, runs an edge shader
-- over it and keeps the result; each frame after that is one cached image.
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
    float l00 = lum(uv + texel * vec2(-1.0, -1.0));
    float l10 = lum(uv + texel * vec2( 0.0, -1.0));
    float l20 = lum(uv + texel * vec2( 1.0, -1.0));
    float l01 = lum(uv + texel * vec2(-1.0,  0.0));
    float l11 = lum(uv);
    float l21 = lum(uv + texel * vec2( 1.0,  0.0));
    float l02 = lum(uv + texel * vec2(-1.0,  1.0));
    float l12 = lum(uv + texel * vec2( 0.0,  1.0));
    float l22 = lum(uv + texel * vec2( 1.0,  1.0));
    float gx = (l20 + 2.0 * l21 + l22) - (l00 + 2.0 * l01 + l02);
    float gy = (l02 + 2.0 * l12 + l22) - (l00 + 2.0 * l10 + l20);
    float e = smoothstep(0.05, 0.22, length(vec2(gx, gy)));
    float f = clamp((l11 - base) * 1.3, 0.0, 1.0);
    float ea = e * 0.50;
    float fa = f * 0.20;
    vec3 rgb = silver * ea + tint * fa * (1.0 - ea);
    return vec4(rgb, ea + fa * (1.0 - ea)) * color.a;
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
local function renderOffscreen(k, drawFn)
    local W, H = Config.SCREEN_W * k, Config.SCREEN_H * k
    local ok, canvas = pcall(love.graphics.newCanvas, W, H, { dpiscale = 1 })
    if not ok or not canvas then return nil end
    local saved = { Display.onCanvas, Display.scale, Display.offsetX, Display.offsetY }
    love.graphics.push("all")
    love.graphics.setCanvas(canvas)
    love.graphics.setScissor()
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
    -- 1. the sky in neutral white: strongest contrast for the edges
    local haloDrawn = false
    local src = renderOffscreen(k, function()
        haloDrawn = self:drawStageMood(def, WHITE, lx, ly, rx, ry)
    end)
    if not src then return nil end
    -- 2. edges -> silver lines, light areas -> a faint wash of the colour
    local tint = moonColor(instCol, 0.55)
    local base = Chrome.STAGE_SHADE * 0.9
    local dst = renderOffscreen(k, function()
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
