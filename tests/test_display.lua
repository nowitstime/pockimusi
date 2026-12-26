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

-- A love.graphics with transforms and canvases, enough for the settings-page
-- stage picture (src/ui/chrome/moonstage.lua). Counts the shapes drawn and
-- the canvases made and laid down.
local function stageGraphics(opts)
    opts = opts or {}
    local log = { shapes = 0, made = 0, blits = 0, onCanvas = 0, events = {} }
    local tf = { s = 1, x = 0, y = 0 }
    local stack, target, scissor = {}, nil, nil
    local function copyScissor()
        return scissor and { scissor[1], scissor[2], scissor[3], scissor[4] } or nil
    end
    local function canvas(w, h, settings)
        settings = settings or {}
        local dpi = settings.dpiscale or 1
        local msaa = settings.msaa or 0
        if opts.maxMSAA and msaa > opts.maxMSAA then msaa = opts.maxMSAA end
        return { stage = true, w = w, h = h, msaa = msaa, dpi = dpi,
                 getMSAA = function(c) return c.msaa end, getDPIScale = function(c) return c.dpi end,
                 getWidth = function(c) return c.w end, getHeight = function(c) return c.h end,
                 getPixelWidth = function(c) return math.floor(c.w * c.dpi + 0.5) end,
                 getPixelHeight = function(c) return math.floor(c.h * c.dpi + 0.5) end,
                 setFilter = function() end, release = function() end }
    end
    local shape = function() log.shapes = log.shapes + 1; if target then log.onCanvas = log.onCanvas + 1 end end
    local noop = function() end
    local g = setmetatable({
        getDimensions = function() return 1280, 960 end,
        getWidth = function() return 1280 end, getHeight = function() return 960 end,
        getDPIScale = function() return 1 end,
        newFont = function(a, b)
            local size = (type(a) == "string" and b or a) or 12
            return { getHeight = function() return size end,
                     getWidth = function(_, t) return #tostring(t) * math.floor(size * 0.6) end }
        end,
        newCanvas = function(w, h, settings)
            log.made = log.made + 1
            log.msaa = settings and settings.msaa
            return canvas(w, h, settings)
        end,
        getCanvas = function() return target end,
        setCanvas = function(c)
            if opts.traceScissor then
                log.events[#log.events + 1] = { op = "setCanvas", from = target, to = c, scissor = copyScissor() }
            end
            target = c
        end,
        clear = function()
            if opts.traceScissor then
                log.events[#log.events + 1] = { op = "clear", target = target, scissor = copyScissor() }
            end
        end,
        getScissor = function()
            if scissor then return scissor[1], scissor[2], scissor[3], scissor[4] end
        end,
        setScissor = function(x, y, w, h)
            scissor = x and { x, y, w, h } or nil
        end,
        intersectScissor = function(x, y, w, h)
            if not scissor then
                scissor = { x, y, w, h }
            else
                local x0 = math.max(scissor[1], x)
                local y0 = math.max(scissor[2], y)
                local x1 = math.min(scissor[1] + scissor[3], x + w)
                local y1 = math.min(scissor[2] + scissor[4], y + h)
                scissor = { x0, y0, math.max(0, x1 - x0), math.max(0, y1 - y0) }
            end
        end,
        push = function(kind)
            stack[#stack + 1] = { tf.s, tf.x, tf.y, kind == "all" and target or false, kind,
                kind == "all" and copyScissor() or false }
        end,
        pop = function()
            local t = table.remove(stack)
            tf.s, tf.x, tf.y = t[1], t[2], t[3]
            if t[5] == "all" then
                -- Mirror LÖVE 11.5 Graphics::restoreState order: scissor before canvas
                scissor = t[6] or nil
                if opts.traceScissor and target ~= (t[4] or nil) then
                    log.events[#log.events + 1] = { op = "popCanvas", from = target, to = t[4] or nil, scissor = copyScissor() }
                end
                target = t[4] or nil
            end
        end,
        origin = function() tf.s, tf.x, tf.y = 1, 0, 0 end,
        translate = function(x, y) tf.x, tf.y = tf.x + x * tf.s, tf.y + y * tf.s end,
        scale = function(k) tf.s = tf.s * k end,
        transformPoint = function(x, y) return tf.x + x * tf.s, tf.y + y * tf.s end,
        getBlendMode = function() return "alpha", "alphamultiply" end,
        polygon = shape, circle = shape, arc = shape, ellipse = shape, line = shape,
        draw = function(obj) if type(obj) == "table" and obj.stage then log.blits = log.blits + 1 end end,
    }, { __index = function() return noop end })
    return g, log
end

-- The track page (a settings page) of slot 1, its stage drawn on its own
local function stageBoot(opts)
    local g, log = stageGraphics(opts)
    H.graphicsOverride = g
    local M = H.loadMain()
    H.graphicsOverride = nil
    love.window.getMode = function() return 1280, 960, { msaa = (opts and opts.windowMSAA) or 4 } end
    local C = require("src.ui.chrome")
    C:invalidateStageCache()                 -- read the window just given
    local def = M.Instruments:getTrackInstrument(1)
    local col = C:trackColor(1)
    local function draw(c)
        love.graphics.origin(); love.graphics.translate(0, 0); love.graphics.scale(2)
        local s0, b0, m0 = log.shapes, log.blits, log.made
        local drawn = C:drawMoonStage(def, c or col, 102, 188, 538, 188)
        return { shapes = log.shapes - s0, blits = log.blits - b0, made = log.made - m0, drawn = drawn }
    end
    return M, C, log, draw, col
end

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

    { "the boot screen starts off on the handheld, once, and stays on if turned on", function()
        local realGetenv = os.getenv
        local old = "prefs=3\nstyle=CRISP\nfullscreen=0\nfont=NEON\naudio_v2=0\naudio_shim=MINIAUDIO\nboot=ON\nstats=ON\n"
        local ok, err = pcall(function()
            H.keepFiles = true
            H.files["display.txt"] = old
            boot(640, 480)
            H.eq(require("src.ui.chrome").mockOpt.BOOT, "ON", "a computer: as it was")
            os.getenv = function(k) if k == "POCKIMUSI_UP0" then return "0.70" end return realGetenv(k) end
            H.files["display.txt"] = nil
            boot(640, 480)
            H.eq(require("src.ui.chrome").mockOpt.BOOT, "OFF", "the handheld, a new card: off")
            H.files["display.txt"] = old
            boot(640, 480)
            local C = require("src.ui.chrome")
            H.eq(C.mockOpt.BOOT, "OFF", "an older file's boot=ON was the old default")
            H.eq(C.mockOpt.STATS, "ON", "its other settings stay")
            C:setMockOpt("BOOT", "ON")
            require("src.ui.display"):save()
            boot(640, 480)
            H.eq(require("src.ui.chrome").mockOpt.BOOT, "ON", "turned on since: kept")
        end)
        os.getenv = realGetenv
        H.keepFiles = false
        if not ok then error(err, 0) end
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
        H.truthy(H.files["display.txt"]:find("prefs=4\n", 1, true), "the file says which version wrote it")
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

    { "the moonlit stage is drawn once into a picture and laid down after that", function()
        local M, C, log, draw, col = stageBoot()
        C:setMockOpt("PAGES", "MOON")
        C.stageCacheOff = true
        local direct = draw()
        C.stageCacheOff = nil
        H.truthy(direct.shapes > 20 and direct.blits == 0, "drawn shape by shape without the picture")
        local f1 = draw()
        H.truthy(f1.shapes > 20 and f1.blits == 0 and f1.made == 0, "a new stage: drawn directly the first time")
        local f2 = draw()
        H.eq(f2.made, 1, "held still a frame: the picture is made")
        H.eq(f2.blits, 1, "and laid down")
        H.eq(log.msaa, 4, "smoothed like the window (4x MSAA)")
        H.eq(f2.drawn, direct.drawn, "says whether a sky was drawn, as before")
        for _ = 1, 3 do
            local f = draw()
            H.eq(f.shapes .. " " .. f.blits .. " " .. f.made, "0 1 0", "then only laid down")
        end
        -- another colour: drawn directly while it changes, then a new picture
        local other = { 0.2, 0.6, 0.9, 1 }
        local c1, c2 = draw(other), draw(other)
        H.truthy(c1.shapes > 20 and c1.blits == 0, "a changed colour is drawn directly at once")
        H.truthy(c2.blits == 1 and c2.made == 0, "then the picture is redrawn (same size, same canvas)")
        -- the window changed (or the app came back): drawn again
        C:invalidateStageCache()
        local i1, i2 = draw(other), draw(other)
        H.truthy(i1.shapes > 20 and i1.blits == 0 and i2.blits == 1, "redrawn after the window changes")
        -- inside a fade the stage is part of another sheet: drawn directly
        C._inFade = true
        local fd = draw(other)
        C._inFade = false
        H.truthy(fd.shapes > 20 and fd.blits == 0, "not used inside a fade")
        -- TINT and COLOUR are drawn as they were
        C:setMockOpt("PAGES", "TINT")
        local t = draw()
        H.truthy(t.shapes > 0 and t.blits == 0, "TINT drawn directly")
        C:setMockOpt("PAGES", "MOON")
    end },

    { "the moonlit stage stays drawn directly where a canvas can't smooth like the screen", function()
        local M, C, log, draw = stageBoot({ maxMSAA = 0, windowMSAA = 4 })
        C:setMockOpt("PAGES", "MOON")
        draw(); draw()
        local made = log.made
        for _ = 1, 3 do
            local f = draw()
            H.truthy(f.shapes > 20 and f.blits == 0, "drawn directly (" .. f.shapes .. " shapes, " .. f.blits .. " blits)")
        end
        H.eq(log.made, made, "and not asked again every frame")
    end },

    { "stage cache disables letterbox scissor before binding, clearing, and unbinding MSAA canvas", function()
        local M, C, log, _, col = stageBoot({ traceScissor = true })
        local D = require("src.ui.display")
        D.offsetX, D.offsetY, D.scale, D.onCanvas = 106, 0, 1.6667, false
        local def = M.Instruments:getTrackInstrument(1)
        local function frame()
            love.graphics.origin()
            love.graphics.translate(D.offsetX, D.offsetY)
            love.graphics.scale(D.scale)
            love.graphics.setScissor(D.offsetX, D.offsetY, 1067, 800)
            C:drawStageMood(def, col, 102, 188, 538, 188)
            local sx, sy, sw, sh = love.graphics.getScissor()
            love.graphics.setScissor()
            return sx, sy, sw, sh
        end
        frame()                              -- first frame: draws directly
        log.events = {}
        local sx, sy, sw, sh = frame()       -- second frame: builds & blits MSAA stage canvas
        H.eq(sx, 106, "letterbox scissor X restored after buildStage")
        H.eq(sy, 0, "letterbox scissor Y restored")
        H.eq(sw, 1067, "letterbox scissor W restored")
        H.eq(sh, 800, "letterbox scissor H restored")
        local sawBind, sawClear, sawUnbind = false, false, false
        for _, ev in ipairs(log.events) do
            if ev.op == "setCanvas" and ev.to and ev.to.stage then
                sawBind = true
                H.eq(ev.scissor, nil, "scissor cleared before binding MSAA stage canvas")
            elseif ev.op == "clear" and ev.target and ev.target.stage then
                sawClear = true
                H.eq(ev.scissor, nil, "scissor cleared before clearing MSAA stage canvas")
            elseif ev.op == "setCanvas" and ev.from and ev.from.stage and not ev.to then
                sawUnbind = true
                H.eq(ev.scissor, nil, "scissor cleared before unbinding MSAA stage canvas (unclipped resolve)")
            elseif ev.op == "popCanvas" then
                H.truthy(false, "MSAA canvas must be unbound before pop() restores letterbox scissor")
            end
        end
        H.truthy(sawBind and sawClear and sawUnbind, "saw bind, clear, and explicit unbind of stage canvas")
    end },

    { "hand-written msaa= and audio_block= survive a save and audio_block is read", function()
        H.keepFiles = true
        -- audio_v2=0: no real sound device in the tests (see H.loadMain)
        H.files["display.txt"] = "prefs=3\nstyle=CRISP\nfullscreen=0\nfont=NEON\naudio_v2=0\naudio_shim=MINIAUDIO\n"
            .. "msaa=2\naudio_block=512\n"
        boot(640, 480)
        local D = require("src.ui.display")
        H.eq(D.audioBlock, 512, "audio_block read")
        D:save()
        H.truthy(H.files["display.txt"]:find("msaa=2\n", 1, true), "msaa kept: " .. H.files["display.txt"])
        H.truthy(H.files["display.txt"]:find("audio_block=512\n", 1, true), "audio_block kept")
        H.files["display.txt"] = "prefs=3\nstyle=CRISP\naudio_v2=0\naudio_block=300\n"
        boot(640, 480)
        H.eq(require("src.ui.display").audioBlock, nil, "not a power of two: ignored")
        H.keepFiles = false
    end },
}
