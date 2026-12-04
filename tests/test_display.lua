-- Display (src/ui/display.lua): the 640x480 picture fitted to any window,
-- CRISP vs PIXEL looks, fullscreen, and remembering both across boots.
local H = require("helpers")

-- A love.graphics that records the calls Display makes, for a window w x h
local function recorder(w, h, opts)
    opts = opts or {}
    local log = { fonts = {}, canvases = 0 }
    local noop = function() end
    local g = setmetatable({
        getDimensions = function() return w, h end,
        newFont = function(a, b, c, d)
            local size, dpi = a, c                         -- newFont(size, hinting, dpi)
            if type(a) == "string" then size, dpi = b, d end -- newFont(path, size, hinting, dpi)
            log.fonts[#log.fonts + 1] = { size = size, dpi = dpi or 1 }
            size = size or 12
            return { getHeight = function() return size end,
                     getWidth = function(_, t) return #tostring(t) * math.floor(size * 0.6) end }
        end,
        newCanvas = function()
            if opts.noCanvas then error("canvases not supported") end
            log.canvases = log.canvases + 1
            return { setFilter = function(self, a, b) log.filter = a .. "/" .. b end }
        end,
        setCanvas = function(c) log.canvas = c end,
        setScissor = function(x, y, sw, sh) log.scissor = x and { x, y, sw, sh } or nil end,
        draw = function(obj, x, y, r, sx) if type(obj) == "table" and obj.setFilter then log.blit = { x, y, sx } end end,
    }, { __index = function() return noop end })
    return g, log
end

local function boot(w, h, opts)
    local g, log = recorder(w, h, opts)
    H.graphicsOverride = g
    local M = H.loadMain()
    H.graphicsOverride = nil
    M.Display = require("src.ui.display")
    return M, log
end

local function lastFontDpi(log) return log.fonts[#log.fonts].dpi end

return {
    { "fits 640x480 into a Steam Deck screen with bars left and right", function()
        local M, log = boot(1280, 800)
        H.play(1 / 30)
        local D = M.Display
        H.near(D.scale, 800 / 480, "scale by height")
        H.eq(D.offsetY, 0, "no bars top/bottom")
        H.eq(D.offsetX, math.floor((1280 - 640 * D.scale) * 0.5), "centred")
        H.truthy(log.scissor == nil, "scissor cleared after the frame")
    end },

    { "CRISP rebuilds the fonts for the screen's scale, once", function()
        local M, log = boot(1280, 800)
        H.play(1 / 30)
        H.eq(M.Display.style, "CRISP", "CRISP by default")
        H.near(lastFontDpi(log), 1.67, "fonts rasterised at the screen scale", 0.001)
        local n = #log.fonts
        H.play(0.5)
        H.eq(#log.fonts, n, "no rebuild while the window size holds")
        H.eq(log.canvases, 0, "no canvas in CRISP")
    end },

    { "at 640x480 the fonts stay as built", function()
        local M, log = boot(640, 480)
        H.play(1 / 30)
        H.near(M.Display.scale, 1.0, "1:1")
        H.eq(lastFontDpi(log), 1, "plain fonts")
    end },

    { "PIXEL draws at 640x480 and enlarges it nearest-neighbour", function()
        local M, log = boot(1280, 800)
        love.keypressed("f9")
        H.eq(M.Display.style, "PIXEL", "F9 switches the look")
        H.play(1 / 30)
        H.eq(log.canvases, 1, "one canvas")
        H.eq(log.filter, "nearest/nearest", "nearest-neighbour")
        H.eq(lastFontDpi(log), 1, "fonts at 640x480 size")
        H.truthy(log.canvas == nil, "drawing back on the screen after the frame")
        H.eq(log.blit[1], M.Display.offsetX, "blitted at the offset")
        H.near(log.blit[3], 800 / 480, "and scaled to fit")
        love.keypressed("f9")
        H.eq(M.Display.style, "CRISP", "and back")
    end },

    { "PIXEL without canvas support stays CRISP", function()
        local M, log = boot(1280, 800, { noCanvas = true })
        M.Display.style = "PIXEL"
        H.play(1 / 30)
        H.truthy(M.Display.canvasFailed, "noticed")
        H.near(lastFontDpi(log), 1.67, "drawn CRISP instead", 0.001)
    end },

    { "look and fullscreen are remembered across boots", function()
        boot(1280, 800)
        local calls = {}
        love.window.setFullscreen = function(on, kind) calls[#calls + 1] = { on, kind } end
        love.keypressed("f9")
        love.keypressed("f11")
        H.eq(#calls, 1, "F11 sets fullscreen")
        H.eq(calls[1][1], true, "on")
        H.eq(calls[1][2], "desktop", "at the desktop resolution")
        H.truthy(H.files["display.txt"], "settings written")

        H.keepFiles = true
        local M2 = boot(1280, 800)
        H.eq(M2.Display.style, "PIXEL", "look restored")
        H.eq(M2.Display.fullscreen, true, "fullscreen restored")
        H.keepFiles = false
    end },

    { "F8 cycles the font sets, remembered across boots; the layout's line height holds", function()
        local M = boot(640, 480)
        local Chrome = require("src.ui.chrome")
        local Fonts = require("src.ui.fonts")
        local h = Chrome:lineHeight(Chrome.fontSmall)
        H.eq(Fonts.set, Fonts.SETS[1].name, "starts on the first set")
        love.keypressed("f8")
        H.eq(Fonts.set, Fonts.SETS[2].name, "F8: the next set")
        H.eq(Chrome:lineHeight(Chrome.fontSmall), h, "same line height for the layout")
        H.truthy(H.files["display.txt"]:find("font=" .. Fonts.SETS[2].name), "written to display.txt")

        H.keepFiles = true
        boot(640, 480)
        H.eq(require("src.ui.fonts").set, Fonts.SETS[2].name, "set restored")
        H.keepFiles = false
    end },

    { "keys 1 / 2 / 3 step the last three display settings changed, with a toast", function()
        boot(640, 480)
        local Chrome = require("src.ui.chrome")
        local Looper = require("src.looper")
        H.eq(Chrome.recent[1], "INK", "before any change: the deck tests")
        Chrome:setMockOpt("BEND", "TICKS"); Chrome:setMockOpt("LIFE", "OFF")
        Chrome:cycleMockOpt("BEND", 1)               -- BEND: CARET
        Chrome:cycleMockOpt("LIFE", 1)               -- LIFE: ON
        love.keypressed("f8")                        -- FONTS
        H.eq(table.concat(Chrome.recent, ","), "FONTS,LIFE,BEND", "newest first, three kept")
        love.keypressed("3")
        H.eq(Chrome.mockOpt.BEND, "DOT", "3 steps the oldest: BEND")
        H.truthy(Looper.toastText:find("DECK BENDS: DOT"), "toast says what changed")
        love.keypressed("2")
        H.eq(Chrome.mockOpt.LIFE, "RING", "2 steps LIFE")
        H.eq(table.concat(Chrome.recent, ","), "FONTS,LIFE,BEND", "the keys keep the order")
        H.keys["lctrl"] = true
        love.keypressed("2")
        H.keys["lctrl"] = nil
        H.eq(Chrome.mockOpt.LIFE, "ON", "Ctrl steps back")
        H.falsy(require("src.modes").current == "REC_LATCH", "no recording")
        love.keypressed("kp3")
        H.eq(Chrome.mockOpt.BEND, "LINE", "keypad works too")
        love.keypressed("3")
        H.eq(Chrome.mockOpt.BEND, "TICKS", "and wraps round")
        H.truthy(H.files["display.txt"]:find("recent=FONTS,LIFE,BEND"), "written to display.txt")

        H.keepFiles = true
        boot(640, 480)
        H.eq(table.concat(require("src.ui.chrome").recent, ","), "FONTS,LIFE,BEND", "order restored")
        H.keepFiles = false
        local C2 = require("src.ui.chrome")
        C2:setMockOpt("BEND", "LINE"); C2:setMockOpt("LIFE", "ON")
    end },

    { "CORNERS is the default layout; an older display.txt's layout gives way to it once", function()
        boot(640, 480)
        H.eq(require("src.ui.chrome").mockOpt.LAYOUT, "CORNERS", "a new install: CORNERS")
        -- A file from before 2026-12-03 saved every option, so its layout=CLASSIC
        -- was the old default, not a choice
        H.keepFiles = true
        H.files["display.txt"] = "style=CRISP\nfullscreen=0\nfont=NEON\naudio_v2=0\naudio_shim=MINIAUDIO\n"
            .. "layout=CLASSIC\nhints=TAGGED\n"
        boot(640, 480)
        local C2 = require("src.ui.chrome")
        H.eq(C2.mockOpt.LAYOUT, "CORNERS", "an older file: the new default")
        H.eq(C2.mockOpt.HINTS, "TAGGED", "its other settings stay")
        -- Saved since (versioned), a CLASSIC choice sticks
        C2:setMockOpt("LAYOUT", "CLASSIC")
        require("src.ui.display"):save()
        H.truthy(H.files["display.txt"]:find("prefs=3\n", 1, true), "the file says which version wrote it")
        boot(640, 480)
        H.eq(require("src.ui.chrome").mockOpt.LAYOUT, "CLASSIC", "a choice made since is kept")
        H.keepFiles = false
    end },

    { "the one-line top bar is the default; an older display.txt's topbar and door give way to it once", function()
        H.keepFiles = true
        H.files["display.txt"] = "prefs=2\nstyle=CRISP\nfullscreen=0\nfont=NEON\naudio_v2=0\naudio_shim=MINIAUDIO\n"
            .. "layout=CORNERS\nhints=TAGGED\ndoor=OFF\ntopbar=FULL\n"
        boot(640, 480)
        local C2 = require("src.ui.chrome")
        H.eq(C2.mockOpt.TOPBAR, "PULSE", "an older file: the new top bar")
        H.eq(C2.mockOpt.DOOR, "HOLD", "and the new door")
        H.eq(C2.mockOpt.HINTS, "TAGGED", "its other settings stay")
        C2:setMockOpt("TOPBAR", "FULL")
        require("src.ui.display"):save()
        boot(640, 480)
        H.eq(require("src.ui.chrome").mockOpt.TOPBAR, "FULL", "a choice made since is kept")
        H.keepFiles = false
        require("src.ui.chrome"):setMockOpt("TOPBAR", "PULSE")
    end },
}
