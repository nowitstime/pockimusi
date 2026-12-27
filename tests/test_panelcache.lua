-- Still panels kept as pictures (src/ui/panelcache.lua), against a fake
-- love.graphics that logs what really reaches the GPU
local H = require("helpers")

local function freshCache()
    package.loaded["src.ui.panelcache"] = nil
    return require("src.ui.panelcache")
end

-- A fake graphics module: drawing calls go to `log` as "name@canvas" strings
local function fakeGraphics()
    local G = { log = {}, color = { 1, 1, 1, 1 }, canvas = nil, font = { getHeight = function() return 10 end,
        getWidth = function(_, t) return #t * 6 end, getWrap = function() return 0, { "" } end } }
    local function canvasObj(w, h, opts)
        local c = { w = w, h = h, msaa = opts and opts.msaa or 0, released = false }
        function c:getWidth() return self.w end
        function c:getHeight() return self.h end
        function c:getPixelWidth() return self.w end
        function c:getPixelHeight() return self.h end
        function c:getMSAA() return self.msaa end
        function c:getDPIScale() return 1 end
        function c:setFilter() end
        function c:release() self.released = true end
        return c
    end
    local where = function() return G.canvas and "canvas" or "screen" end
    for _, name in ipairs({ "rectangle", "circle", "ellipse", "arc", "polygon", "line", "points", "print", "printf",
                            "stencil", "clear" }) do
        G[name] = function() G.log[#G.log + 1] = name .. "@" .. where() end
    end
    G.draw = function(d) G.log[#G.log + 1] = (d == G.lastCanvas and "paste" or "draw") .. "@" .. where() end
    G.setColor = function(r, g, b, a)
        if type(r) == "table" then r, g, b, a = r[1], r[2], r[3], r[4] end
        G.color = { r, g, b, a or 1 }
    end
    G.getColor = function() return G.color[1], G.color[2], G.color[3], G.color[4] end
    G.setFont = function(f) G.font = f end
    G.getFont = function() return G.font end
    G.lw = 1
    G.setLineWidth = function(w) G.lw = w end
    G.getLineWidth = function() return G.lw end
    G.getLineStyle = function() return "rough" end
    G.setLineStyle = function() end
    G.getLineJoin = function() return "miter" end
    G.setLineJoin = function() end
    G.getBlendMode = function() return "alpha", "alphamultiply" end
    G.setBlendMode = function() end
    G.getScissor = function() return nil end
    G.setScissor = function() end
    G.intersectScissor = function() end
    G.getPointSize = function() return 1 end
    G.setPointSize = function() end
    G.push, G.pop, G.origin, G.translate, G.scale = function() end, function() end, function() end, function() end, function() end
    G.transformPoint = function(x, y) return x, y end
    G.getCanvas = function() return G.canvas end
    G.setCanvas = function(c) G.canvas = c end
    G.newCanvas = function(w, h, opts) local c = canvasObj(w, h, opts); G.lastCanvas = c; return c end
    G.newQuad = function() return { setViewport = function() end } end
    G.getDPIScale = function() return 1 end
    G.getWidth = function() return 640 end
    G.getHeight = function() return 480 end
    return G
end

local function withFake(fn)
    if not love then H.installLove() end
    local savedG, savedW = love.graphics, love.window
    local G = fakeGraphics()
    love.graphics = G
    love.window = { getMode = function() return 640, 480, { msaa = 2 } end }
    local ok, err = pcall(fn, G)
    love.graphics, love.window = savedG, savedW
    if not ok then error(err, 0) end
end

local function count(log, entry)
    local n = 0
    for _, e in ipairs(log) do if e == entry then n = n + 1 end end
    return n
end

-- A panel: a few shapes and a label; `x` moves the first shape
local function panel(x, label)
    local g = love.graphics
    g.setColor(1, 0, 0, 1)
    for i = 1, 6 do g.rectangle("fill", x + i * 10, 10, 8, 8) end
    g.print(label or "HI", 5, 5)
end

return {
    { "a still panel is drawn, then kept, then pasted", function()
        local PC = freshCache()
        withFake(function(G)
            PC:run("p", panel, 0)
            H.eq(count(G.log, "rectangle@screen"), 6, "first frame: drawn as before")
            G.log = {}
            PC:run("p", panel, 0)
            H.eq(count(G.log, "rectangle@canvas"), 6, "second frame: drawn into the picture")
            H.eq(count(G.log, "paste@screen"), 1, "and pasted")
            H.eq(count(G.log, "rectangle@screen"), 0, "not drawn on the screen")
            G.log = {}
            PC:run("p", panel, 0)
            H.eq(#G.log, 1, "third frame: only the paste")
            H.eq(G.log[1], "paste@screen", "the paste")
            H.eq(PC.slots.p.last, "C", "state C")
        end)
    end },

    { "a change is drawn directly that frame, then kept again", function()
        local PC = freshCache()
        withFake(function(G)
            for _ = 1, 3 do PC:run("p", panel, 0) end
            G.log = {}
            PC:run("p", panel, 1)                          -- moved a pixel
            H.eq(count(G.log, "rectangle@screen"), 6, "changed: drawn directly")
            H.eq(count(G.log, "paste@screen"), 0, "the old picture isn't pasted")
            G.log = {}
            PC:run("p", panel, 1, "HO")                    -- text changed
            H.eq(count(G.log, "print@screen"), 1, "text change: drawn directly")
            G.log = {}
            PC:run("p", panel, 1, "HO")
            H.eq(count(G.log, "rectangle@canvas"), 6, "still again: kept")
        end)
    end },

    { "colour picked up from before the panel counts as part of it", function()
        local PC = freshCache()
        local function plain()
            for i = 1, 6 do love.graphics.rectangle("fill", i * 10, 10, 8, 8) end
        end
        withFake(function(G)
            G.setColor(0, 1, 0, 1)
            for _ = 1, 3 do PC:run("p", plain) end
            G.log = {}
            G.setColor(0, 0, 1, 1)                         -- the caller's colour changed
            PC:run("p", plain)
            H.eq(count(G.log, "rectangle@screen"), 6, "redrawn in the new colour")
        end)
    end },

    { "a colour table changed in place is noticed", function()
        local PC = freshCache()
        local col = { 1, 0, 0, 1 }
        local function tinted()
            love.graphics.setColor(col)
            for i = 1, 6 do love.graphics.rectangle("fill", i * 10, 10, 8, 8) end
        end
        withFake(function(G)
            for _ = 1, 3 do PC:run("p", tinted) end
            G.log = {}
            col[2] = 0.5
            PC:run("p", tinted)
            H.eq(count(G.log, "rectangle@screen"), 6, "redrawn")
        end)
    end },

    { "live parts draw on top every frame", function()
        local PC = freshCache()
        local function withLive()
            panel(0)
            PC:live(function(n) love.graphics.circle("fill", n, 0, 3) end, 7)
            love.graphics.rectangle("fill", 0, 0, 1, 1)
        end
        withFake(function(G)
            PC:run("p", withLive)
            -- the circle comes after the panel's last rectangle
            H.eq(G.log[#G.log], "circle@screen", "live part after the panel")
            for _ = 1, 3 do G.log = {}; PC:run("p", withLive) end
            H.eq(G.log[1], "paste@screen", "kept panel pasted")
            H.eq(G.log[2], "circle@screen", "live part on top")
            H.eq(#G.log, 2, "nothing else")
            PC.off = true
            G.log = {}
            PC:run("p", withLive)
            H.eq(G.log[7], "print@screen", "off: drawn as written...")
            H.eq(G.log[8], "circle@screen", "...the live part where it is")
        end)
    end },

    { "a stencil is never kept", function()
        local PC = freshCache()
        local function stenciled()
            panel(0)
            love.graphics.stencil(function() end)
        end
        withFake(function(G)
            for _ = 1, 3 do PC:run("p", stenciled) end
            H.eq(count(G.log, "rectangle@screen"), 18, "drawn directly every frame")
            H.eq(count(G.log, "stencil@screen"), 3, "with its stencil")
            H.eq(count(G.log, "paste@screen"), 0, "never pasted")
        end)
    end },

    { "after invalidate the picture is made again", function()
        local PC = freshCache()
        withFake(function(G)
            for _ = 1, 3 do PC:run("p", panel, 0) end
            PC:invalidate()
            G.log = {}
            PC:run("p", panel, 0)
            H.eq(count(G.log, "rectangle@screen"), 6, "drawn directly")
            G.log = {}
            PC:run("p", panel, 0)
            H.eq(count(G.log, "rectangle@canvas"), 6, "then kept again")
        end)
    end },

    { "no canvases (tests, old GPUs): the panel is just drawn", function()
        local PC = freshCache()
        local called = 0
        if not love then H.installLove() end
        PC:run("p", function() called = called + 1 end)
        H.eq(called, 1, "drawn")
        H.falsy(PC.slots.p, "no slot")
    end },

    { "lastChange names the call that changed", function()
        local PC = freshCache()
        withFake(function()
            for _ = 1, 2 do PC:run("p", panel, 0, "HI") end
            PC:run("p", panel, 0, "HO")
            local what = PC:lastChange("p")
            H.truthy(what and what:find("^print"), "print changed: " .. tostring(what))
        end)
    end },

    { "multi-point line and 5+ vertex polygon preserve every coordinate", function()
        local PC = freshCache()
        withFake(function(G)
            local gotLines, gotPolys = {}, {}
            G.line = function(...)
                gotLines[#gotLines + 1] = { ... }
                G.log[#G.log + 1] = "line@" .. (G.canvas and "canvas" or "screen")
            end
            G.polygon = function(...)
                gotPolys[#gotPolys + 1] = { ... }
                G.log[#G.log + 1] = "polygon@" .. (G.canvas and "canvas" or "screen")
            end
            local function shapes()
                local g = love.graphics
                g.setColor(1, 1, 1, 1)
                g.line(1, 2, 3, 4, 5, 6)                                         -- 6 args (polyline)
                g.line(10, 20, 30, 40, 50, 60, 70, 80)                           -- 8 args
                g.polygon("fill", 1, 2, 3, 4, 5, 6, 7, 8, 9, 10)                 -- 10 coords (pentagon)
                g.polygon("line", 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24)    -- 12 coords (hexagon)
                g.line(0, 0, 10, 10)
                g.polygon("fill", 0, 0, 5, 0, 5, 5)
            end
            -- Frame 1: direct replay; Frame 2: build into canvas
            PC:run("poly", shapes)
            H.eq(#gotLines, 3, "3 lines replayed")
            H.eq(#gotLines[1], 6, "6-arg polyline kept all coords")
            H.eq(gotLines[1][6], 6, "last coord of 6-arg line")
            H.eq(#gotLines[2], 8, "8-arg polyline kept all coords")
            H.eq(gotLines[2][8], 80, "last coord of 8-arg line")
            H.eq(#gotPolys, 3, "3 polygons replayed")
            H.eq(#gotPolys[1], 11, "pentagon kept mode + 10 coords")
            H.eq(gotPolys[1][11], 10, "last coord of pentagon")
            H.eq(#gotPolys[2], 13, "hexagon kept mode + 12 coords")
            H.eq(gotPolys[2][13], 24, "last coord of hexagon")

            gotLines, gotPolys = {}, {}
            PC:run("poly", shapes)
            H.eq(#gotLines[1], 6, "6-arg polyline into canvas")
            H.eq(#gotPolys[1], 11, "pentagon into canvas")
            H.eq(#gotPolys[2], 13, "hexagon into canvas")
            H.eq(PC.slots.poly.last, "B", "cached cleanly")
        end)
    end },

    { "blit clears scissor so a panel's trailing scissor never clips cache hits", function()
        local PC = freshCache()
        withFake(function(G)
            local scissor = nil
            local blitScissor = nil
            G.setScissor = function(x, y, w, h) scissor = x and { x, y, w, h } or nil end
            G.getScissor = function() if scissor then return scissor[1], scissor[2], scissor[3], scissor[4] end end
            local origDraw = G.draw
            G.draw = function(d, ...)
                if d == G.lastCanvas then blitScissor = scissor end
                return origDraw(d, ...)
            end
            local function clipped()
                panel(0)
                love.graphics.setScissor(10, 10, 20, 20)
            end
            for _ = 1, 3 do
                G.setScissor()
                PC:run("clip", clipped)
            end
            H.eq(PC.slots.clip.last, "C", "cache hit")
            H.eq(blitScissor, nil, "scissor cleared while blitting")
            H.truthy(scissor and scissor[1] == 10, "endState scissor restored after blit")
        end)
    end },

    { "colour, font and line width read back as set, and are left as the drawing would leave them", function()
        local PC = freshCache()
        withFake(function(G)
            local small, big = G.font, { getHeight = G.font.getHeight, getWidth = G.font.getWidth }
            local seen
            local function p()
                local g = love.graphics
                panel(0)
                g.push("all")
                g.setColor(0, 1, 0, 0.5); g.setFont(big); g.setLineWidth(4)
                seen = { select(2, g.getColor()), g.getFont(), g.getLineWidth() }
                g.pop()
                seen.after = g.getColor()
                g.setColor(0, 0, 1, 0.25); g.setFont(big); g.setLineWidth(3)
            end
            for frame = 1, 4 do
                G.setColor(1, 1, 1, 1); G.setFont(small); G.setLineWidth(1)
                PC:run("p", p)
                local at = "frame " .. frame .. " (" .. PC.slots.p.last .. ")"
                H.eq(seen[1], 1, at .. ": green inside")
                H.eq(seen[2], big, at .. ": font inside")
                H.eq(seen[3], 4, at .. ": width inside")
                H.eq(seen.after, 1, at .. ": red again after the pop")
                H.eq(G.color[3], 1, at .. ": blue left behind")
                H.eq(G.color[4], 0.25, at .. ": and its alpha")
                H.eq(G.font, big, at .. ": font left behind")
                H.eq(G.lw, 3, at .. ": line width left behind")
            end
            H.eq(PC.slots.p.last, "C", "pasted by then")
        end)
    end },
}
