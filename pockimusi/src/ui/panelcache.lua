-- ============================================================================
-- src/ui/panelcache.lua — Keep still parts of the screen as pictures
--
-- Most of the screen looks the same from one frame to the next: the tape
-- deck's grid and notes, the top bar, the floor, the D-pad and the face
-- ring. Drawing them costs the CPU (LÖVE turns every rounded rectangle,
-- circle and star into triangles) and the GPU (every edge is smoothed by
-- MSAA). A panel run through here is drawn once into a canvas, and while it
-- stays the same each frame just pastes that picture.
--
-- How it knows a panel is still the same: every frame the panel's drawing
-- code runs as usual, but with love.graphics' drawing calls swapped for a
-- recorder that writes down each call and its arguments (colours, fonts,
-- text, coordinates...) instead of drawing. That list is compared with the
-- one from the frame before:
--   * the same, and a picture of it exists: the picture is pasted
--   * the same, but no picture yet: the list is played into a canvas, which
--     is pasted (a panel has to hold still for one frame before it's kept)
--   * different: the list is played straight to the screen, as before
-- The picture can't go stale, because it is only ever pasted when the
-- calls that would draw it are exactly the ones it was made from.
--
-- Parts that change every frame (the playhead, meters, the beat star) are
-- handed to PanelCache:live(), which draws them on top after the picture,
-- so the rest of the panel can stay kept while they move.
--
-- A panel is drawn the old way when canvases or transforms aren't there
-- (tests, some old GPUs), when the screen is turned or skewed, when a canvas
-- can't be smoothed like the screen, or when its calls include something a
-- list can't safely stand for (stencils, shaders, meshes, text objects).
-- Menu TESTING -> PANEL CACHE: OFF draws every panel the old way, for
-- comparing (the STATS overlay and PERF BENCH show the difference).
-- ============================================================================

local unpack = unpack or table.unpack
local math_floor, math_ceil, math_min, math_max = math.floor, math.ceil, math.min, math.max
local huge = math.huge

-- the tape starts with where the panel lands (10 values): not calls, and a
-- replay starts after them
local HEADER = 10

local PanelCache = {
    off = false,          -- TESTING -> PANEL CACHE OFF: draw everything the old way
    gen = 0,              -- bumped when the GPU may have dropped the pictures
    MIN_CALLS = 6,        -- a panel this small isn't worth a canvas
    PAD = 3,              -- layout pixels kept around what a panel draws (smoothed edges)
    slots = {},           -- name -> slot
    names = {},           -- names in the order first seen
    recording = false,
    noMSAA = {},          -- [samples] = true: this GPU can't smooth a canvas like that
}

-- ---------------------------------------------------------------------------
-- The recorder
-- ---------------------------------------------------------------------------
-- What gets swapped out while a panel records. Drawing calls are only
-- written down, and so are the colour, font and line width (hundreds a frame;
-- READERS below answer for them). The other state calls are also made for
-- real, because code after them reads the state back (getScissor,
-- transformPoint...).
local DRAW = { "rectangle", "circle", "ellipse", "arc", "polygon", "line", "points", "print", "printf", "draw" }
local STATE = { "setColor", "setFont", "setLineWidth", "setLineStyle", "setLineJoin", "setPointSize",
                "setBlendMode", "setColorMask", "setScissor", "intersectScissor",
                "push", "pop", "translate", "scale" }
-- Calls a list can't safely stand for: written down and replayed, but the
-- panel is never kept while it makes them. (State calls among them are
-- also made for real.)
local UNSAFE_DRAW = { "stencil", "clear", "discard", "drawInstanced", "drawLayer", "flushBatch", "captureScreenshot" }
local UNSAFE_STATE = { "setShader", "setStencilTest", "setCanvas", "rotate", "shear", "origin",
                       "applyTransform", "replaceTransform", "setDepthMode", "setWireframe" }

local NAMES, ID = {}, {}
for _, list in ipairs({ DRAW, STATE, UNSAFE_DRAW, UNSAFE_STATE }) do
    for _, name in ipairs(list) do
        NAMES[#NAMES + 1] = name
        ID[name] = #NAMES
    end
end
local ID_SCISSOR, ID_ISCISSOR = ID.setScissor, ID.intersectScissor
-- Not a call: the state a panel picked up from before it (a colour, font,
-- line width... it drew with before setting its own). Written where it was
-- first used, so a change there counts as a change of the panel; a replay
-- skips it (there is no love.graphics.__inherit)
NAMES[#NAMES + 1] = "__inherit"
local ID_INHERIT = #NAMES

local REAL = {}            -- name -> the function the recorder stood in for
local RECORDERS = {}       -- name -> recorder

-- The tape being written: tape[1..tn], tdiff = it differs from last frame's,
-- tsafe = nothing unsafe in it
local tape, tn, tdiff, tsafe = nil, 0, false, true
-- What it draws, in layout pixels: a box, and the record-time translate and
-- scale relative to where the panel started (push / translate / scale)
local bx0, by0, bx1, by1 = huge, huge, -huge, -huge
local mtx, mty, msx, msy = 0, 0, 1, 1
local mstack, msp = {}, 0
local lineW, rfont = 1, nil
local rcR, rcG, rcB, rcA = 1, 1, 1, 1
-- a state call was made for real (or push("all") / pop could have): the state
-- after the panel has to be read back
local touched = false
local nCalls = 0

local firstDiff = nil       -- where this frame's tape first differed

local function put(v)
    local i = tn + 1
    tn = i
    if tape[i] ~= v then
        tape[i] = v
        if not tdiff then firstDiff = i end
        tdiff = true
    end
end

local function grow(x0, y0, x1, y1)
    -- into the panel's frame, then into the box
    local ax, ay = mtx + x0 * msx, mty + y0 * msy
    local bx, by = mtx + x1 * msx, mty + y1 * msy
    if ax > bx then ax, bx = bx, ax end
    if ay > by then ay, by = by, ay end
    if ax < bx0 then bx0 = ax end
    if ay < by0 then by0 = ay end
    if bx > bx1 then bx1 = bx end
    if by > by1 then by1 = by end
end

local function growPoint(x, y, r)
    if type(x) == "number" and type(y) == "number" then grow(x - r, y - r, x + r, y + r) end
end

local function begin(id, n)
    put(id)
    put(n)
    nCalls = nCalls + 1
end

-- Picked-up state: st = the state when the panel started; a flag is true
-- once the panel set that part itself or its picked-up value is written down
local st = nil
local fC, fF, fW, fS, fJ, fB, fX, fP = false, false, false, false, false, false, false, false
local fStack, fsp = {}, 0

local function inherit(tag, a, b, c, d)
    put(ID_INHERIT); put(5); put(tag); put(a); put(b); put(c); put(d)
end

-- A drawing call is about to use the state: write down what it picked up.
-- lineish: drawn with lines (line width, style, join); text: with a font
local function uses(lineish, text, points)
    if not fC then fC = true; inherit("color", st[1], st[2], st[3], st[4]) end
    if not fB then fB = true; inherit("blend", st[9], st[10]) end
    if not fX then fX = true; inherit("scissor", st[11], st[12], st[13], st[14]) end
    if lineish then
        if not fW then fW = true; inherit("width", st[6]) end
        if not fS then fS = true; inherit("style", st[7]) end
        if not fJ then fJ = true; inherit("join", st[8]) end
    end
    if text and not fF then fF = true; inherit("font", st[5]) end
    if points and not fP then fP = true; inherit("point", st[15]) end
end

-- line / polygon / points: numbers, or one table of them
local function recPoints(id, mode, a1, ...)
    uses(mode ~= "fill", false, id == ID.points)
    local half = lineW * 0.5 + 1
    if type(a1) == "table" then
        local n = #a1
        if type(a1[1]) == "table" then        -- points with colours: can't be flattened safely
            tsafe = false
            begin(id, mode and 2 or 1)
            if mode then put(mode) end
            put(a1)
            return
        end
        begin(id, n + (mode and 1 or 0))
        if mode then put(mode) end
        for i = 1, n do put(a1[i]) end
        for i = 1, n - 1, 2 do growPoint(a1[i], a1[i + 1], half) end
        return
    end
    local n = select("#", ...) + 1
    begin(id, n + (mode and 1 or 0))
    if mode then put(mode) end
    put(a1)
    local prevX = a1
    for i = 1, n - 1 do
        local v = select(i, ...)
        put(v)
        if i % 2 == 1 then growPoint(prevX, v, half) else prevX = v end
    end
end

-- The common line: one segment (grid lines, guides), fast path without vararg
-- packing; multi-segment polylines and table args go through recPoints.
local ID_LINE = ID.line
RECORDERS.line = function(a1, a2, a3, a4, a5, ...)
    if a5 ~= nil then
        return recPoints(ID_LINE, nil, a1, a2, a3, a4, a5, ...)
    elseif type(a1) ~= "number" or a4 == nil then
        return recPoints(ID_LINE, nil, a1)
    end
    uses(true, false, false)
    begin(ID_LINE, 4)
    put(a1); put(a2); put(a3); put(a4)
    local p = lineW * 0.5 + 1
    grow(math_min(a1, a3) - p, math_min(a2, a4) - p, math_max(a1, a3) + p, math_max(a2, a4) + p)
end
RECORDERS.points = function(a1, ...) recPoints(ID.points, nil, a1, ...) end

-- The common polygon: 3 or 4 points (glints, diamonds, kites); 5+ points and
-- table args go through recPoints without dropping trailing coordinates.
local ID_POLYGON = ID.polygon
RECORDERS.polygon = function(mode, a1, a2, a3, a4, a5, a6, a7, a8, a9, ...)
    if a9 ~= nil then
        return recPoints(ID_POLYGON, mode, a1, a2, a3, a4, a5, a6, a7, a8, a9, ...)
    elseif type(a1) ~= "number" or a6 == nil then
        return recPoints(ID_POLYGON, mode, a1)
    end
    local lineish = mode ~= "fill"
    uses(lineish, false, false)
    local n = (a7 == nil) and 6 or 8
    begin(ID_POLYGON, n + 1)
    put(mode); put(a1); put(a2); put(a3); put(a4); put(a5); put(a6)
    if n == 8 then put(a7); put(a8) end
    -- the box: min/max of the points
    local x0, x1 = a1, a1
    local y0, y1 = a2, a2
    if a3 < x0 then x0 = a3 elseif a3 > x1 then x1 = a3 end
    if a5 < x0 then x0 = a5 elseif a5 > x1 then x1 = a5 end
    if a4 < y0 then y0 = a4 elseif a4 > y1 then y1 = a4 end
    if a6 < y0 then y0 = a6 elseif a6 > y1 then y1 = a6 end
    if n == 8 then
        if a7 < x0 then x0 = a7 elseif a7 > x1 then x1 = a7 end
        if a8 < y0 then y0 = a8 elseif a8 > y1 then y1 = a8 end
    end
    local p = lineish and (lineW * 0.5 + 1) or 1
    grow(x0 - p, y0 - p, x1 + p, y1 + p)
end

RECORDERS.rectangle = function(mode, x, y, w, h, rx, ry, segs)
    uses(mode == "line")
    begin(ID.rectangle, 8)
    put(mode); put(x); put(y); put(w); put(h); put(rx); put(ry); put(segs)
    if type(x) == "number" and type(w) == "number" then
        local p = (mode == "line") and (lineW * 0.5 + 1) or 1
        grow(x - p, y - p, x + w + p, y + h + p)
    end
end

RECORDERS.circle = function(mode, x, y, r, segs)
    uses(mode == "line")
    begin(ID.circle, 5)
    put(mode); put(x); put(y); put(r); put(segs)
    if type(r) == "number" then growPoint(x, y, r + lineW * 0.5 + 1) end
end

RECORDERS.ellipse = function(mode, x, y, rx, ry, segs)
    uses(mode == "line")
    begin(ID.ellipse, 6)
    put(mode); put(x); put(y); put(rx); put(ry); put(segs)
    if type(rx) == "number" and type(ry) == "number" then
        local p = lineW * 0.5 + 1
        grow(x - rx - p, y - ry - p, x + rx + p, y + ry + p)
    end
end

-- arc(mode, x, y, r, a1, a2, segs) or arc(mode, arctype, x, y, r, a1, a2, segs)
RECORDERS.arc = function(mode, a, b, c, d, e, f, gg)
    uses(mode == "line")
    begin(ID.arc, 8)
    put(mode); put(a); put(b); put(c); put(d); put(e); put(f); put(gg)
    if type(a) == "string" then growPoint(b, c, (d or 0) + lineW * 0.5 + 1)
    else growPoint(a, b, (c or 0) + lineW * 0.5 + 1) end
end

-- Text: a string at a place, no turn or stretch (those aren't boxed here)
local function textBox(text, x, y, w, nLines, r, sx, sy, ox, oy)
    if (r and r ~= 0) or (sx and sx ~= 1) or (sy and sy ~= 1) or (ox and ox ~= 0) or (oy and oy ~= 0) then
        tsafe = false
        return
    end
    if not (rfont and type(x) == "number" and type(y) == "number") then
        tsafe = false
        return
    end
    local h = rfont:getHeight() * nLines
    -- glyphs reach past their box a little, and the font's nudge moves them
    grow(x - 3, y - h * 0.5 - 2, x + w + 3, y + h * 1.5 + 2)
end

RECORDERS.print = function(text, x, y, r, sx, sy, ox, oy, kx, ky)
    uses(false, true)
    begin(ID.print, 10)
    put(text); put(x); put(y); put(r); put(sx); put(sy); put(ox); put(oy); put(kx); put(ky)
    if (kx and kx ~= 0) or (ky and ky ~= 0) then tsafe = false return end
    local tt = type(text)
    if tt == "number" then text = tostring(text) elseif tt ~= "string" then tsafe = false return end
    if not rfont then tsafe = false return end
    local lines = 1
    if text:find("\n", 1, true) then
        local _, nl = text:gsub("\n", "")
        lines = nl + 1
    end
    textBox(text, x, y, rfont:getWidth(text), lines, r, sx, sy, ox, oy)
end

RECORDERS.printf = function(text, x, y, limit, align, r, sx, sy, ox, oy, kx, ky)
    uses(false, true)
    begin(ID.printf, 12)
    put(text); put(x); put(y); put(limit); put(align); put(r)
    put(sx); put(sy); put(ox); put(oy); put(kx); put(ky)
    if (kx and kx ~= 0) or (ky and ky ~= 0) then tsafe = false return end
    local tt = type(text)
    if tt == "number" then text = tostring(text) elseif tt ~= "string" then tsafe = false return end
    if not (rfont and type(limit) == "number") then tsafe = false return end
    local _, lines = rfont:getWrap(text, limit)
    textBox(text, x, y, limit, math_max(1, type(lines) == "table" and #lines or 1), r, sx, sy, ox, oy)
end

-- draw(image, x, y, r, sx, sy, ox, oy): only an Image (pictures that can't
-- change behind the list's back); canvases, meshes, text objects can
RECORDERS.draw = function(d, a, b, c, dd, e, f, gg, h, i, j)
    uses(false)
    begin(ID.draw, 11)
    put(d); put(a); put(b); put(c); put(dd); put(e); put(f); put(gg); put(h); put(i); put(j)
    local isImage = type(d) == "userdata" and d.typeOf and d:typeOf("Image")
    if not isImage or type(a) ~= "number" or (c and c ~= 0) or (h and h ~= 0) or (i and i ~= 0) then
        tsafe = false
        return
    end
    local w, hh = d:getDimensions()
    local sx, sy = dd or 1, e or dd or 1
    local ox, oy = f or 0, gg or 0
    grow(a - ox * sx - 1, b - oy * sy - 1, a + (w - ox) * sx + 1, b + (hh - oy) * sy + 1)
end

-- setColor(r, g, b, a) or setColor({ r, g, b, a }): always written as numbers,
-- because colour tables get reused and changed in place
RECORDERS.setColor = function(r, gg, b, a)
    if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
    fC = true
    begin(ID.setColor, 4)
    put(r); put(gg); put(b); put(a)
    rcR, rcG, rcB, rcA = r, gg, b, a or 1
end

RECORDERS.setFont = function(font)
    fF = true
    begin(ID.setFont, 1)
    put(font)
    rfont = font
end

RECORDERS.setLineWidth = function(w)
    fW = true
    begin(ID.setLineWidth, 1)
    put(w)
    lineW = w or 1
end

-- the setters that settle a part of the state (intersectScissor builds on
-- the scissor it found, so it uses it first)
local SETTLES = {
    setLineStyle = function() fS = true end,
    setLineJoin = function() fJ = true end,
    setPointSize = function() fP = true end,
    setBlendMode = function() fB = true end,
    setColorMask = function() end,
    setScissor = function() fX = true end,
    intersectScissor = function() if not fX then fX = true; inherit("scissor", st[11], st[12], st[13], st[14]) end end,
}

local function simpleState(name, nargs)
    local id = ID[name]
    local settle = SETTLES[name]
    if nargs == 1 then
        RECORDERS[name] = function(a)
            settle(); touched = true
            begin(id, 1); put(a)
            REAL[name](a)
        end
    elseif nargs == 2 then
        RECORDERS[name] = function(a, b)
            settle(); touched = true
            begin(id, 2); put(a); put(b)
            REAL[name](a, b)
        end
    else
        RECORDERS[name] = function(a, b, c, d)
            settle(); touched = true
            begin(id, 4); put(a); put(b); put(c); put(d)
            REAL[name](a, b, c, d)
        end
    end
end
simpleState("setLineStyle", 1)
simpleState("setLineJoin", 1)
simpleState("setPointSize", 1)
simpleState("setBlendMode", 2)
simpleState("setColorMask", 4)
simpleState("setScissor", 4)
simpleState("intersectScissor", 4)

RECORDERS.push = function(stack)
    begin(ID.push, 1)
    put(stack)
    local k = msp * 4
    mstack[k + 1], mstack[k + 2], mstack[k + 3], mstack[k + 4] = mtx, mty, msx, msy
    msp = msp + 1
    -- push("all"): a pop brings back state that may be the picked-up one
    local j = fsp * 15
    fStack[j + 1] = (stack == "all")
    fStack[j + 2], fStack[j + 3], fStack[j + 4], fStack[j + 5] = fC, fF, fW, fS
    fStack[j + 6], fStack[j + 7], fStack[j + 8], fStack[j + 9] = fJ, fB, fX, fP
    fStack[j + 10], fStack[j + 11] = rfont, lineW
    fStack[j + 12], fStack[j + 13], fStack[j + 14], fStack[j + 15] = rcR, rcG, rcB, rcA
    fsp = fsp + 1
    REAL.push(stack)
end

RECORDERS.pop = function()
    begin(ID.pop, 0)
    if msp > 0 then
        msp = msp - 1
        local k = msp * 4
        mtx, mty, msx, msy = mstack[k + 1], mstack[k + 2], mstack[k + 3], mstack[k + 4]
        fsp = fsp - 1
        local j = fsp * 15
        if fStack[j + 1] then
            -- what was picked up before the push is written down already;
            -- what the panel set inside it is gone again
            fC, fF, fW, fS = fC and fStack[j + 2], fF and fStack[j + 3], fW and fStack[j + 4], fS and fStack[j + 5]
            fJ, fB, fX, fP = fJ and fStack[j + 6], fB and fStack[j + 7], fX and fStack[j + 8], fP and fStack[j + 9]
            rfont, lineW = fStack[j + 10], fStack[j + 11]
            rcR, rcG, rcB, rcA = fStack[j + 12], fStack[j + 13], fStack[j + 14], fStack[j + 15]
        end
    else
        tsafe = false
    end
    REAL.pop()
end

RECORDERS.translate = function(x, y)
    begin(ID.translate, 2)
    put(x); put(y)
    mtx, mty = mtx + (x or 0) * msx, mty + (y or 0) * msy
    REAL.translate(x, y)
end

RECORDERS.scale = function(sx, sy)
    begin(ID.scale, 2)
    put(sx); put(sy)
    sy = sy or sx
    msx, msy = msx * (sx or 1), msy * (sy or 1)
    REAL.scale(sx, sy)
end

-- Anything else: written down whole (varargs), and the panel not kept
local function unsafe(name, alsoReal)
    local id = ID[name]
    RECORDERS[name] = function(...)
        local n = select("#", ...)
        begin(id, n)
        for i = 1, n do put((select(i, ...))) end
        tsafe = false
        touched = true
        if alsoReal then return REAL[name](...) end
    end
end
for _, name in ipairs(UNSAFE_DRAW) do unsafe(name, false) end
for _, name in ipairs(UNSAFE_STATE) do unsafe(name, true) end

-- What a panel reads back of the state that is only written down
local READERS = {
    getColor = function() return rcR, rcG, rcB, rcA end,
    getFont = function() return rfont end,
    getLineWidth = function() return lineW end,
}
for name, f in pairs(READERS) do
    NAMES[#NAMES + 1] = name
    RECORDERS[name] = f
end

local function install(g)
    for i = 1, #NAMES do
        local name = NAMES[i]
        local f = g[name]
        REAL[name] = f
        if f then g[name] = RECORDERS[name] end
    end
end

local function uninstall(g)
    for i = 1, #NAMES do
        local name = NAMES[i]
        local f = REAL[name]
        if f then g[name] = f end
        REAL[name] = nil
    end
end

-- Play a tape (from index i0) with the real calls. dx, dy shift scissor
-- rectangles (they are in the target's units, not the transform's), and
-- flipH (a canvas' height) turns them upside down
local function replay(g, t, i0, n, dx, dy, flipH)
    local i = i0
    while i <= n do
        local id, k = t[i], t[i + 1]
        local f = g[NAMES[id]]
        if f then
            if (id == ID_SCISSOR or id == ID_ISCISSOR) and k == 4 and t[i + 2] ~= nil and (flipH or dx ~= 0 or dy ~= 0) then
                if flipH then
                    f(t[i + 2] + dx, flipH - (t[i + 3] + dy) - t[i + 5], t[i + 4], t[i + 5])
                else
                    f(t[i + 2] + dx, t[i + 3] + dy, t[i + 4], t[i + 5])
                end
            else
                -- spelled out up to 12 arguments (unpack would stop LuaJIT
                -- compiling the loop)
                local a = i + 2
                if k == 0 then f()
                elseif k == 1 then f(t[a])
                elseif k == 2 then f(t[a], t[a + 1])
                elseif k == 3 then f(t[a], t[a + 1], t[a + 2])
                elseif k == 4 then f(t[a], t[a + 1], t[a + 2], t[a + 3])
                elseif k == 5 then f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4])
                elseif k == 6 then f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5])
                elseif k == 7 then f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6])
                elseif k == 8 then f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6], t[a + 7])
                elseif k == 9 then
                    f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6], t[a + 7], t[a + 8])
                elseif k == 10 then
                    f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6], t[a + 7], t[a + 8],
                      t[a + 9])
                elseif k == 11 then
                    f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6], t[a + 7], t[a + 8],
                      t[a + 9], t[a + 10])
                elseif k == 12 then
                    f(t[a], t[a + 1], t[a + 2], t[a + 3], t[a + 4], t[a + 5], t[a + 6], t[a + 7], t[a + 8],
                      t[a + 9], t[a + 10], t[a + 11])
                else
                    f(unpack(t, a, a + k - 1))
                end
            end
        end
        i = i + 2 + k
    end
end

-- ---------------------------------------------------------------------------
-- Graphics state around a panel (so a pasted picture leaves things as the
-- drawing would have, and a replay starts where the drawing did)
-- ---------------------------------------------------------------------------
local function saveState(g, s)
    s[1], s[2], s[3], s[4] = g.getColor()
    s[5] = g.getFont()
    s[6] = g.getLineWidth()
    s[7] = g.getLineStyle and g.getLineStyle() or nil
    s[8] = g.getLineJoin and g.getLineJoin() or nil
    s[9], s[10] = g.getBlendMode()
    s[11], s[12], s[13], s[14] = g.getScissor()
    s[15] = g.getPointSize and g.getPointSize() or nil
end

local function loadState(g, s)
    g.setColor(s[1], s[2], s[3], s[4])
    if s[5] then g.setFont(s[5]) end
    if s[6] then g.setLineWidth(s[6]) end
    if s[7] then g.setLineStyle(s[7]) end
    if s[8] then g.setLineJoin(s[8]) end
    if s[9] then g.setBlendMode(s[9], s[10]) end
    if s[11] then g.setScissor(s[11], s[12], s[13], s[14]) else g.setScissor() end
    if s[15] then g.setPointSize(s[15]) end
end

-- ---------------------------------------------------------------------------
-- Live parts: drawn on top, after the panel
-- ---------------------------------------------------------------------------
local liveQ, liveN = {}, 0
local LIVE_W = 10

-- Draw fn(a1..a8) now, or, while a panel records, after it (on top)
function PanelCache:live(fn, a1, a2, a3, a4, a5, a6, a7, a8)
    if not self.recording then return fn(a1, a2, a3, a4, a5, a6, a7, a8) end
    local k = liveN * LIVE_W
    liveQ[k + 1], liveQ[k + 2], liveQ[k + 3], liveQ[k + 4], liveQ[k + 5] = fn, a1, a2, a3, a4
    liveQ[k + 6], liveQ[k + 7], liveQ[k + 8], liveQ[k + 9] = a5, a6, a7, a8
    liveN = liveN + 1
end

local function runLive()
    local n = liveN
    liveN = 0
    for j = 0, n - 1 do
        local k = j * LIVE_W
        local fn = liveQ[k + 1]
        fn(liveQ[k + 2], liveQ[k + 3], liveQ[k + 4], liveQ[k + 5], liveQ[k + 6],
           liveQ[k + 7], liveQ[k + 8], liveQ[k + 9])
        for m = k + 1, k + LIVE_W do liveQ[m] = nil end
    end
end

-- ---------------------------------------------------------------------------
-- Slots, counters
-- ---------------------------------------------------------------------------
local function getSlot(self, name)
    local s = self.slots[name]
    if not s then
        s = { name = name, tape = {}, n = 0, valid = false, canvas = nil, quad = nil,
              cx = 0, cy = 0, cw = 0, ch = 0,
              hits = 0, builds = 0, direct = 0, calls = 0, last = "-",
              startState = {}, endState = {} }
        self.slots[name] = s
        self.names[#self.names + 1] = name
    end
    return s
end

-- Throw the pictures away (window changed; the app came back and the GPU
-- may have dropped them)
function PanelCache:invalidate()
    self.gen = self.gen + 1
end

function PanelCache:setOff(off)
    self.off = off and true or false
    if self.off then
        for _, s in pairs(self.slots) do
            if s.canvas then s.canvas:release() end
            s.canvas, s.valid = nil, false
        end
    end
end

-- Counters since the last call: hits, builds, direct (frames summed over
-- the panels), and per panel { name, last, hits, builds, direct, calls }
local statsOut = { panels = {} }
function PanelCache:takeStats()
    local out = statsOut
    out.hits, out.builds, out.direct, out.calls = 0, 0, 0, 0
    local panels = out.panels
    for i, name in ipairs(self.names) do
        local s = self.slots[name]
        local p = panels[i]
        if not p then p = {}; panels[i] = p end
        p.name, p.last, p.hits, p.builds, p.direct, p.calls = name, s.last, s.hits, s.builds, s.direct, s.calls
        p.kb = s.canvas and math_floor(s.canvas:getPixelWidth() * s.canvas:getPixelHeight() * 4
            * math_max(1, s.canvas:getMSAA() + 1) / 1024) or 0
        out.hits, out.builds, out.direct = out.hits + s.hits, out.builds + s.builds, out.direct + s.direct
        out.calls = out.calls + s.calls
        s.hits, s.builds, s.direct = 0, 0, 0
    end
    for i = #self.names + 1, #panels do panels[i] = nil end
    return out
end

-- What changed the last time a panel had to be redrawn: the call and the
-- argument that differed (for the STATS overlay), e.g. "print #34 arg 1"
function PanelCache:lastChange(name)
    local s = self.slots[name]
    local at = s and s.diffAt
    if not at then return nil end
    if at <= HEADER then return "PLACE" end
    local t, i, k = s.tape, HEADER + 1, 0
    while i <= s.n do
        local n = t[i + 1] or 0
        k = k + 1
        if at < i + 2 + n then
            local arg = at - i - 1
            return string.format("%s #%d%s", NAMES[t[i]] or "?", k, arg > 0 and (" ARG " .. arg) or "")
        end
        i = i + 2 + n
    end
    return "LENGTH"
end

-- ---------------------------------------------------------------------------
-- Where the panel is drawn to, or nil when it can't be kept
-- ---------------------------------------------------------------------------
local winMSAA, winGen = 0, -1
local function targetInfo(self, g)
    if not (g.transformPoint and g.getCanvas and g.setCanvas and g.newCanvas and g.newQuad) then return nil end
    local ox, oy = g.transformPoint(0, 0)
    if type(oy) ~= "number" then return nil end
    local ax, ay = g.transformPoint(1, 0)
    local bx, by = g.transformPoint(0, 1)
    if not (ay and by) or ay ~= oy or bx ~= ox then return nil end   -- turned or skewed
    local scx, scy = ax - ox, by - oy
    if scx <= 0 or scy <= 0 then return nil end
    local target = g.getCanvas()
    local msaa, dpi, tw, th
    if target then
        msaa = target.getMSAA and target:getMSAA() or 0
        dpi = target.getDPIScale and target:getDPIScale() or 1
        tw, th = target:getWidth(), target:getHeight()
    else
        if winGen ~= self.gen then
            local win, flags = love.window, nil
            if win and win.getMode then flags = select(3, win.getMode()) end
            winMSAA, winGen = (type(flags) == "table" and flags.msaa) or 0, self.gen
        end
        msaa = winMSAA
        dpi = g.getDPIScale and g.getDPIScale() or 1
        tw, th = g.getWidth and g.getWidth(), g.getHeight and g.getHeight()
    end
    if not (tw and th) or self.noMSAA[msaa] then return nil end
    return ox, oy, scx, scy, target, msaa, dpi, tw, th
end


-- Play the slot's tape into its canvas; false when that can't be done
local function build(self, g, slot, ox, oy, scx, scy, target, msaa, dpi, tw, th)
    if bx1 <= bx0 or by1 <= by0 then return false end
    local pad = self.PAD
    -- the box in the target's units, onto whole pixels, inside the target
    local x0 = math_max(0, ox + (bx0 - pad) * scx)
    local y0 = math_max(0, oy + (by0 - pad) * scy)
    local x1 = math_min(tw, ox + (bx1 + pad) * scx)
    local y1 = math_min(th, oy + (by1 + pad) * scy)
    local px0, py0 = math_floor(x0 * dpi), math_floor(y0 * dpi)
    local pw, ph = math_ceil(x1 * dpi) - px0, math_ceil(y1 * dpi) - py0
    if pw <= 0 or ph <= 0 then return false end
    local cw, ch = math_ceil(pw / dpi), math_ceil(ph / dpi)
    local c = slot.canvas
    if not (c and c:getWidth() >= cw and c:getHeight() >= ch
            and c:getMSAA() == msaa and c:getDPIScale() == dpi) then
        if c then c:release() end
        slot.canvas, slot.quad = nil, nil
        -- a little room to grow, so a panel that widens doesn't make a new one
        local aw = math_min(math_ceil(tw), math_ceil((cw + 16) / 32) * 32)
        local ah = math_min(math_ceil(th), math_ceil((ch + 8) / 16) * 16)
        aw, ah = math_max(aw, cw), math_max(ah, ch)
        local ok
        ok, c = pcall(g.newCanvas, aw, ah, { dpiscale = dpi, msaa = msaa })
        if not ok or not c or c:getMSAA() ~= msaa then
            if ok and c then c:release() end
            self.noMSAA[msaa] = true           -- this GPU can't: draw panels directly
            return false
        end
        c:setFilter("nearest", "nearest")
        slot.canvas = c
    end
    local cx, cy = px0 / dpi, py0 / dpi
    slot.cx, slot.cy, slot.cw, slot.ch = cx, cy, cw, ch
    -- (onto the screen, the picture sits at the canvas' bottom, upside
    -- down: see below)
    local flip = (target == nil)
    slot.flip = flip
    local vy = flip and (c:getHeight() - ch) or 0
    if slot.quad then
        slot.quad:setViewport(0, vy, cw, ch, c:getWidth(), c:getHeight())
    else
        slot.quad = g.newQuad(0, vy, cw, ch, c:getWidth(), c:getHeight())
    end

    g.setScissor()
    g.setCanvas(c)
    g.clear(0, 0, 0, 0)
    g.push("all")
    g.origin()
    -- Onto the screen: drawn upside down into the canvas, and turned back
    -- when pasted. A canvas stands upside down to the GPU compared with the
    -- screen, so this way the GPU rasterises the panel the same way up as on
    -- the screen: edges on a pixel centre fall the same way, and the
    -- smoothing samples sit in the same places, so the picture matches pixel
    -- for pixel. (Onto a canvas, as in PIXEL, both stand the same way.)
    local hc = flip and c:getHeight() or nil
    if flip then
        g.translate(0, hc)
        g.scale(1, -1)
    end
    g.translate(ox - cx, oy - cy)
    g.scale(scx, scy)
    loadState(g, slot.startState)
    local s = slot.startState
    if not s[11] then
        g.setScissor()
    elseif flip then
        g.setScissor(s[11] - cx, hc - (s[12] - cy) - s[14], s[13], s[14])
    else
        g.setScissor(s[11] - cx, s[12] - cy, s[13], s[14])
    end
    local ok, err = pcall(replay, g, slot.tape, HEADER + 1, slot.n, -cx, -cy, hc)
    g.pop()
    g.setScissor()
    if target then g.setCanvas(target) else g.setCanvas() end
    if not ok then error(err, 0) end
    return true
end

local function blit(g, slot)
    local mode, alphaMode = slot.endState[9], slot.endState[10]
    g.push()
    g.origin()
    g.setScissor()
    g.setColor(1, 1, 1, 1)
    g.setBlendMode("alpha", "premultiplied")
    if slot.flip then
        g.draw(slot.canvas, slot.quad, slot.cx, slot.cy + slot.ch, 0, 1, -1)
    else
        g.draw(slot.canvas, slot.quad, slot.cx, slot.cy)
    end
    g.setBlendMode(mode, alphaMode)
    g.pop()
end

-- ---------------------------------------------------------------------------
-- Draw a panel: fn(a1..a8) draws it. Returns what fn returned (the first
-- value), also when the picture was pasted
-- ---------------------------------------------------------------------------
function PanelCache:run(name, fn, a1, a2, a3, a4, a5, a6, a7, a8)
    local g = love and love.graphics
    if self.off or self.recording or not g then
        return fn(a1, a2, a3, a4, a5, a6, a7, a8)
    end
    local ox, oy, scx, scy, target, msaa, dpi, tw, th = targetInfo(self, g)
    if not ox then return fn(a1, a2, a3, a4, a5, a6, a7, a8) end
    local slot = getSlot(self, name)

    saveState(g, slot.startState)
    tape, tn, tdiff, tsafe, firstDiff = slot.tape, 0, false, true, nil
    bx0, by0, bx1, by1 = huge, huge, -huge, -huge
    mtx, mty, msx, msy, msp = 0, 0, 1, 1, 0
    lineW, rfont, nCalls = slot.startState[6] or 1, slot.startState[5], 0
    rcR, rcG, rcB, rcA = slot.startState[1], slot.startState[2], slot.startState[3], slot.startState[4]
    touched = false
    -- what the picture also depends on: where it lands, and on what
    put(ox); put(oy); put(scx); put(scy); put(target or false)
    put(msaa); put(dpi); put(tw); put(th); put(self.gen)
    st = slot.startState
    fC, fF, fW, fS, fJ, fB, fX, fP, fsp = false, false, false, false, false, false, false, false, 0
    local i0 = HEADER + 1

    self.recording = true
    install(g)
    local ok, res = pcall(fn, a1, a2, a3, a4, a5, a6, a7, a8)
    uninstall(g)
    self.recording = false
    if not ok then
        liveN = 0
        loadState(g, slot.startState)
        error(res, 0)
    end
    if tn ~= slot.n then
        for i = tn + 1, slot.n do tape[i] = nil end
        tdiff = true
    end
    slot.n = tn
    slot.calls = nCalls
    if tdiff then
        slot.valid = false
        slot.diffAt = firstDiff or (tn + 1)
    end
    -- the state the drawing would have left
    local s0, s1 = slot.startState, slot.endState
    if touched then
        saveState(g, s1)
    else
        for i = 7, 15 do s1[i] = s0[i] end
    end
    s1[1], s1[2], s1[3], s1[4], s1[5], s1[6] = rcR, rcG, rcB, rcA, rfont, lineW

    local keep = tsafe and nCalls >= self.MIN_CALLS and msp == 0
    if keep and not tdiff and slot.valid and slot.canvas then
        blit(g, slot)
        slot.hits, slot.last = slot.hits + 1, "C"
    elseif keep and not tdiff and build(self, g, slot, ox, oy, scx, scy, target, msaa, dpi, tw, th) then
        slot.valid = true
        blit(g, slot)
        slot.builds, slot.last = slot.builds + 1, "B"
    else
        -- changed (or can't be kept): draw it now, as it always was
        slot.valid = slot.valid and not tdiff
        if touched then loadState(g, s0) end
        replay(g, tape, i0, tn, 0, 0, nil)
        slot.direct, slot.last = slot.direct + 1, tdiff and "D" or "X"
    end
    if touched then
        loadState(g, s1)
    else
        -- only what the panel or the paste changed
        g.setColor(rcR, rcG, rcB, rcA)
        if rfont then g.setFont(rfont) end
        if lineW ~= s0[6] then g.setLineWidth(lineW) end
        if s0[11] then g.setScissor(s0[11], s0[12], s0[13], s0[14]) end
    end
    tape = nil
    runLive()
    return res
end

return PanelCache
