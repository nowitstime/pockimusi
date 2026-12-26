-- host.lua <game folder>: run Pockimusi without LÖVE (a test; see README.md).
--
-- The game's Lua runs unmodified. This gives it the love.* calls it uses, on
-- top of libpockiscreen.so (draw.c, screen.c, system.c). Sound needs nothing
-- here: the v2 engine (libpockidsp) already plays without LÖVE.
--
-- Exit codes: what the game quits with, 1 after an error (in the log), 75
-- when this can't run here, so pocki-init starts LÖVE instead.

local CANT_RUN = 75
local here = arg[0]:match("^(.*)/[^/]*$") or "."
local dir = (arg[1] or "."):gsub("/+$", "")
local W, H = 640, 480
local headless = os.getenv("POCKISCREEN_HEADLESS")   -- tests: no display needed

if io.stdout.setvbuf then io.stdout:setvbuf("line") end

local ffi = require("ffi")
ffi.cdef [[
int pg_init(int w, int h);
int pg_font(const char *path, int size);
int pg_width(int font, const char *s, int n);
int pg_metric(int font, int which);
void pg_print(int font, const char *s, int n, float x, float y);
void pg_rect(int line, float x, float y, float w, float h, float rx, float ry);
void pg_ellipse(int line, float x, float y, float a, float b, int segments);
void pg_arc(int line, int mode, float x, float y, float r, float a1, float a2, int segments);
float *pg_buf(void);
void pg_poly(int line, int n);
void pg_line(int n);
void pg_seg(float x1, float y1, float x2, float y2);
void pg_quad(int line, int n, float, float, float, float, float, float, float, float);
void pg_color(float r, float g, float b, float a);
void pg_xf(float ox, float oy, float sx, float sy);
void pg_lw(float w);
void pg_join(int bevel);
void pg_clip(int on, int x, int y, int w, int h);
int pg_surf(int w, int h);
void pg_free(int surface);
void pg_target(int surface);
void pg_clear(float r, float g, float b, float a);
void pg_draw(int surface, float x, float y);
int pg_present(void);
const uint32_t *pg_pixels(int surface);
int ps_open(void);
void ps_init(void);
int ps_quit_asked(void);
int ps_pad_present(void);
int ps_pad_event(int *code, int *down);
double ps_time(void);
void ps_sleep(double s);
int ps_stat(const char *path, double *size, double *modtime);
int ps_mkdir(const char *path);
void *ps_dir_open(const char *path);
const char *ps_dir_next(void *d);
int ps_write(const char *path, const char *data, size_t len, int append);
const char *ps_strerror(int err);
int ps_writer_start(void);
int ps_job(int id, const char *path, const char *data, size_t len);
int ps_job_done(int ms, int *err);
]]
local okLib, C = pcall(ffi.load, os.getenv("POCKISCREEN_LIB") or (here .. "/libpockiscreen.so"))
if not okLib then
    print("[screen] " .. tostring(C))
    os.exit(CANT_RUN)
end
C.ps_init()

-- LÖVE runs the handheld's Lua without the compiler; do the same, so that
-- lua_jit=1 in display.txt (conf.lua) means the same thing here
if jit.arch == "arm64" then jit.off() end

local floor, max, min, sqrt = math.floor, math.max, math.min, math.sqrt
local function noop() end

-- ---------------------------------------------------------------------------
-- love.graphics
-- ---------------------------------------------------------------------------
local g = {}

local ox, oy, sx, sy = 0, 0, 1, 1               -- translate and scale only
local cr, cg, cb, ca = 1, 1, 1, 1
local lineWidth, lineStyle, lineJoin = 1, "smooth", "miter"
local blend, blendAlpha = "alpha", "alphamultiply"
local clipX, clipY, clipW, clipH
local font, canvas
local stack, depth = {}, 0

function g.setColor(r, gg, b, a)
    if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
    a = a or 1
    cr, cg, cb, ca = r, gg, b, a
    C.pg_color(r, gg, b, a)
end
function g.getColor() return cr, cg, cb, ca end
function g.setLineWidth(w) lineWidth = w; C.pg_lw(w) end
function g.getLineWidth() return lineWidth end
function g.setLineStyle(s) lineStyle = s end
function g.getLineStyle() return lineStyle end
function g.setLineJoin(j) lineJoin = j; C.pg_join(j == "bevel" and 1 or 0) end
function g.getLineJoin() return lineJoin end
function g.setBlendMode(m, a) blend, blendAlpha = m, a or "alphamultiply" end
function g.getBlendMode() return blend, blendAlpha end
g.setPointSize = noop
function g.getPointSize() return 1 end

local function applyTransform() C.pg_xf(ox, oy, sx, sy) end
function g.origin() ox, oy, sx, sy = 0, 0, 1, 1; applyTransform() end
function g.translate(x, y) ox, oy = ox + x * sx, oy + y * sy; applyTransform() end
function g.scale(x, y) sx, sy = sx * x, sy * (y or x); applyTransform() end
function g.transformPoint(x, y) return ox + x * sx, oy + y * sy end
function g.inverseTransformPoint(x, y) return (x - ox) / sx, (y - oy) / sy end

function g.setScissor(x, y, w, h)
    clipX, clipY, clipW, clipH = x, y, w, h
    if x then
        C.pg_clip(1, floor(x), floor(y), floor(w), floor(h))
    else
        C.pg_clip(0, 0, 0, 0, 0)
    end
end
function g.getScissor() return clipX, clipY, clipW, clipH end
function g.intersectScissor(x, y, w, h)
    if clipX then
        local x0, y0 = max(x, clipX), max(y, clipY)
        w = max(0, min(x + w, clipX + clipW) - x0)
        h = max(0, min(y + h, clipY + clipH) - y0)
        x, y = x0, y0
    end
    g.setScissor(x, y, w, h)
end

function g.push(what)
    depth = depth + 1
    local s = stack[depth]
    if not s then s = {}; stack[depth] = s end
    s.ox, s.oy, s.sx, s.sy = ox, oy, sx, sy
    s.all = what == "all"
    if s.all then
        s.cr, s.cg, s.cb, s.ca = cr, cg, cb, ca
        s.lineWidth, s.lineStyle, s.lineJoin = lineWidth, lineStyle, lineJoin
        s.blend, s.blendAlpha, s.font, s.canvas = blend, blendAlpha, font, canvas
        s.clipX, s.clipY, s.clipW, s.clipH = clipX, clipY, clipW, clipH
    end
end
function g.pop()
    local s = stack[depth]
    if not s or depth < 1 then error("Minimum stack depth reached (more pops than pushes?)", 2) end
    depth = depth - 1
    ox, oy, sx, sy = s.ox, s.oy, s.sx, s.sy
    applyTransform()
    if s.all then
        g.setColor(s.cr, s.cg, s.cb, s.ca)
        g.setLineWidth(s.lineWidth)
        lineStyle = s.lineStyle
        g.setLineJoin(s.lineJoin)
        blend, blendAlpha, font = s.blend, s.blendAlpha, s.font
        if canvas ~= s.canvas then g.setCanvas(s.canvas) end
        g.setScissor(s.clipX, s.clipY, s.clipW, s.clipH)
    end
end

local function isLine(mode) return mode == "line" and 1 or 0 end
function g.rectangle(mode, x, y, w, h, rx, ry)
    C.pg_rect(isLine(mode), x, y, w, h, rx or 0, ry or rx or 0)
end
function g.circle(mode, x, y, r, segments)
    C.pg_ellipse(isLine(mode), x, y, r, r, segments or 0)
end
function g.ellipse(mode, x, y, a, b, segments)
    C.pg_ellipse(isLine(mode), x, y, a, b or a, segments or 0)
end
local ARC = { pie = 0, closed = 1, open = 2 }
function g.arc(mode, a, b, c, d, e, f, h)
    local kind = 0
    if type(a) == "string" then
        kind = ARC[a] or 0
        a, b, c, d, e, f = b, c, d, e, f, h
    end
    C.pg_arc(isLine(mode), kind, a, b, c, d, e, f or 0)
end

-- Points into pg_buf, from a table or an argument list; how many there are
local MAX_POINTS = 1024
local buf = C.pg_buf()
local function points(a, ...)
    local n
    if type(a) == "table" then
        n = min(#a, MAX_POINTS * 2)
        for i = 1, n do buf[i - 1] = a[i] end
    else
        n = min(select("#", ...) + 1, MAX_POINTS * 2)
        buf[0] = a
        for i = 1, n - 1 do buf[i] = (select(i, ...)) end
    end
    return floor(n / 2)
end
function g.polygon(mode, a, b, c, d, e, f, h, i, j, ...)
    if type(a) == "table" then
        C.pg_poly(isLine(mode), points(a))
    elseif j then
        C.pg_poly(isLine(mode), points(a, b, c, d, e, f, h, i, j, ...))
    else
        C.pg_quad(isLine(mode), h and 4 or 3, a, b, c, d, e, f, h or 0, i or 0)
    end
end
function g.line(a, b, c, d, e, ...)
    if type(a) == "table" then
        C.pg_line(points(a))
    elseif e then
        C.pg_line(points(a, b, c, d, e, ...))
    else
        C.pg_seg(a, b, c, d)
    end
end
function g.points(a, ...)
    local t = type(a) == "table" and a or { a, ... }
    if type(t[1]) == "table" then
        local r, gg, b, al = cr, cg, cb, ca
        for i = 1, #t do
            local p = t[i]
            C.pg_color(r * (p[3] or 1), gg * (p[4] or 1), b * (p[5] or 1), al * (p[6] or 1))
            C.pg_rect(0, floor(p[1]), floor(p[2]), 1, 1, 0, 0)
        end
        C.pg_color(r, gg, b, al)
    else
        for i = 1, #t, 2 do C.pg_rect(0, floor(t[i]), floor(t[i + 1]), 1, 1, 0, 0) end
    end
end

-- Fonts. LÖVE's own font is Bitstream Vera Sans (Vera.ttf here).
local Font = {}
Font.__index = Font
local fontIds = {}
local function loadFont(a, b)
    local path, size = here .. "/Vera.ttf", a
    if type(a) == "string" then path, size = dir .. "/" .. a, b end
    size = floor((size or 12) + 0.5)
    local key = path .. ":" .. size
    local id = fontIds[key]
    if not id then
        id = C.pg_font(path, size)
        if id < 0 then error("Could not open font " .. path, 3) end
        fontIds[key] = id
    end
    return id
end
function g.newFont(a, b) return setmetatable({ id = loadFont(a, b), widths = {}, count = 0 }, Font) end
function Font:getWidth(text)
    text = tostring(text)
    local w = self.widths[text]
    if not w then
        if self.count >= 2000 then self.widths, self.count = {}, 0 end
        w = C.pg_width(self.id, text, #text)
        self.widths[text] = w
        self.count = self.count + 1
    end
    return w
end
function Font:getHeight() return C.pg_metric(self.id, 0) end
function Font:getAscent() return C.pg_metric(self.id, 1) end
function Font:getDescent() return C.pg_metric(self.id, 2) end
function Font:getBaseline() return C.pg_metric(self.id, 1) end
function Font:getLineHeight() return 1 end
function Font:getDPIScale() return 1 end
Font.setFilter, Font.setLineHeight, Font.setFallbacks, Font.release = noop, noop, noop, noop
function Font:getWrap(text, limit)
    local lines, widest = {}, 0
    for para in (tostring(text) .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for word, space in para:gmatch("(%S+)(%s*)") do
            if line ~= "" and self:getWidth(line .. word) > limit then
                lines[#lines + 1] = line
                line = ""
            end
            line = line .. word .. space
        end
        lines[#lines + 1] = line
    end
    for i = 1, #lines do widest = max(widest, self:getWidth(lines[i])) end
    return widest, lines
end
function g.setFont(f) font = f end
function g.getFont() return font end
function g.print(text, x, y)
    text = type(text) == "string" and text or tostring(text)
    C.pg_print(font.id, text, #text, x or 0, y or 0)
end
function g.printf(text, x, y, limit, align)
    local _, lines = font:getWrap(text, limit)
    for i = 1, #lines do
        local s = lines[i]:gsub("%s+$", "")
        local w = font:getWidth(s)
        local dx = align == "center" and floor((limit - w) / 2) or align == "right" and limit - w or 0
        C.pg_print(font.id, s, #s, x + dx, y)
        y = y + font:getHeight()
    end
end

-- Canvases. Every edge is smooth already, whatever MSAA is asked for.
local Canvas = {}
Canvas.__index = Canvas
function g.newCanvas(w, h)
    w, h = floor(w or W), floor(h or H)
    local id = C.pg_surf(w, h)
    if id < 0 then error("Cannot create canvas", 2) end
    local c = setmetatable({ id = id, w = w, h = h }, Canvas)
    c.gc = ffi.gc(ffi.new("char[1]"), function() if c.id then C.pg_free(c.id) end end)
    return c
end
function Canvas:getWidth() return self.w end
function Canvas:getHeight() return self.h end
function Canvas:getDimensions() return self.w, self.h end
Canvas.getPixelWidth, Canvas.getPixelHeight = Canvas.getWidth, Canvas.getHeight
function Canvas:getMSAA() return 2 end
function Canvas:getDPIScale() return 1 end
Canvas.setFilter, Canvas.setWrap = noop, noop
function Canvas:release()
    if not self.id then return false end
    C.pg_free(self.id)
    self.id = nil
    return true
end
function g.setCanvas(c) canvas = c; C.pg_target(c and c.id or 0) end
function g.getCanvas() return canvas end
function g.draw(c, x, y) C.pg_draw(c.id, x or 0, y or 0) end

function g.clear(r, gg, b, a) C.pg_clear(r or 0, gg or 0, b or 0, a or 1) end
function g.getBackgroundColor() return 0, 0, 0, 1 end
function g.getDimensions() return W, H end
function g.getWidth() return W end
function g.getHeight() return H end
function g.getDPIScale() return 1 end
function g.isActive() return true end
function g.getRendererInfo() return "pockiscreen", "1", "CPU", "none" end
function g.getStats(t)
    t = t or {}
    t.drawcalls, t.drawcallsbatched, t.canvasswitches, t.shaderswitches = 0, 0, 0, 0
    t.canvases, t.images, t.fonts, t.texturememory = 0, 0, 0, 0
    return t
end

local fps, fpsFrames, fpsSince = 0, 0, C.ps_time()
function g.present()
    if C.pg_present() == 0 then error("the display went away") end
    fpsFrames = fpsFrames + 1
    local now = C.ps_time()
    if now - fpsSince >= 1 then
        fps = floor(fpsFrames / (now - fpsSince) + 0.5)
        fpsFrames, fpsSince = 0, now
    end
end

-- ---------------------------------------------------------------------------
-- love.filesystem: the game's folder first, then the save folder (as LÖVE
-- does with appendidentity)
-- ---------------------------------------------------------------------------
local xdg = os.getenv("XDG_DATA_HOME")
if not xdg or xdg == "" then xdg = (os.getenv("HOME") or "/tmp") .. "/.local/share" end
local saveDir = xdg .. "/love/pockimusi"
C.ps_mkdir(saveDir)

local fs = {}
local sizeOut, timeOut = ffi.new("double[1]"), ffi.new("double[1]")
local KINDS = { "file", "directory", "other" }
local function stat(path)
    local k = C.ps_stat(path, sizeOut, timeOut)
    if k == 0 then return nil end
    return KINDS[k], tonumber(sizeOut[0]), tonumber(timeOut[0])
end
local function find(name)
    local kind, size, time = stat(dir .. "/" .. name)
    if kind then return dir, kind, size, time end
    kind, size, time = stat(saveDir .. "/" .. name)
    if kind then return saveDir, kind, size, time end
end
function fs.getInfo(name, filter)
    local _, kind, size, time = find(name)
    if not kind or (type(filter) == "string" and filter ~= kind) then return nil end
    return { type = kind, size = size, modtime = time }
end
function fs.read(name, bytes)
    local root, kind = find(name)
    local f = root and kind == "file" and io.open(root .. "/" .. name, "rb")
    if not f then return nil, "Could not open file " .. name .. ". Does not exist." end
    local text = f:read(bytes or "*a") or ""
    f:close()
    return text, #text
end
local function put(name, text, append)
    text = type(text) == "string" and text or tostring(text)
    local err = C.ps_write(saveDir .. "/" .. name, text, #text, append)
    if err ~= 0 then
        return false, "Could not write " .. name .. ": " .. ffi.string(C.ps_strerror(err))
    end
    return true
end
function fs.write(name, text) return put(name, text, 0) end
function fs.append(name, text) return put(name, text, 1) end
function fs.remove(name) return os.remove(saveDir .. "/" .. name) and true or false end
function fs.createDirectory(name) return C.ps_mkdir(saveDir .. "/" .. name) ~= 0 end
function fs.getDirectoryItems(name)
    local out, seen = {}, {}
    for _, root in ipairs({ dir, saveDir }) do
        local d = C.ps_dir_open(root .. "/" .. name)
        while d ~= nil do
            local item = C.ps_dir_next(d)
            if item == nil then break end
            item = ffi.string(item)
            if not seen[item] then
                seen[item] = true
                out[#out + 1] = item
            end
        end
    end
    return out
end
function fs.getRealDirectory(name) return (find(name)) end
function fs.getSaveDirectory() return saveDir end
function fs.getSource() return dir end
function fs.getSourceBaseDirectory() return dir:match("^(.*)/[^/]*$") or "." end
function fs.getIdentity() return "pockimusi" end

-- ---------------------------------------------------------------------------
-- love.thread, as far as src/filewriter.lua goes: its worker is a thread in
-- system.c, and its two channels are the way in and out
-- ---------------------------------------------------------------------------
local thread = {}
local errOut = ffi.new("int[1]")
local names = {}                                -- job id -> file name
local Channel = {}
Channel.__index = Channel
function thread.newChannel() return setmetatable({}, Channel) end
function Channel:push(job)
    names[job.id] = job.name
    local path = saveDir .. "/" .. job.name
    local text = not job.remove and tostring(job.text) or nil
    if C.ps_job(job.id, path, text, text and #text or 0) == 0 then error("out of memory") end
end
function Channel:demand(timeout)
    local id = C.ps_job_done(floor((timeout or 0) * 1000), errOut)
    if id == 0 then return nil end
    local name, err = names[id], errOut[0]
    names[id] = nil
    return { id = id, name = name, ok = err == 0, err = err ~= 0 and ffi.string(C.ps_strerror(err)) or nil }
end
function Channel:pop() return self:demand(0) end
function thread.newThread(file)
    if file ~= "src/filewriter_thread.lua" then error("no threads here for " .. tostring(file)) end
    return {
        start = function() if C.ps_writer_start() == 0 then error("no thread") end end,
        isRunning = function() return true end,
        getError = noop,
    }
end

-- ---------------------------------------------------------------------------
-- Buttons and events. The codes are Linux's, the names LÖVE's, matched the way
-- pocki-init's SDL_GAMECONTROLLERCONFIG does.
-- ---------------------------------------------------------------------------
local BUTTONS = {
    [304] = "a", [305] = "b", [307] = "x", [308] = "y",
    [310] = "leftshoulder", [311] = "rightshoulder",
    [314] = "back", [315] = "start", [316] = "guide",
    [544] = "dpup", [545] = "dpdown", [546] = "dpleft", [547] = "dpright",
}
local TRIGGERS = { [312] = "triggerleft", [313] = "triggerright" }
local held = {}
local pad = {}
function pad:isGamepad() return true end
function pad:isConnected() return true end
function pad:isGamepadDown(name) return held[name] == true end
function pad:getGamepadAxis(name) return held[name] and 1 or 0 end
function pad:getAxisCount() return 0 end
function pad:getName() return "RG35XX Plus" end
function pad:getID() return 1 end
local pads, padSeen = { pad }, C.ps_pad_present() ~= 0

local queue, first, last = {}, 1, 0
local function push(name, a, b, c)
    last = last + 1
    local e = queue[last]
    if not e then e = {}; queue[last] = e end
    e[1], e[2], e[3], e[4] = name, a, b, c
end
local event = {}
local codeOut, downOut = ffi.new("int[1]"), ffi.new("int[1]")
function event.pump()
    if C.ps_quit_asked() ~= 0 then push("quit") end
    while C.ps_pad_event(codeOut, downOut) ~= 0 do
        local code, down = codeOut[0], downOut[0] ~= 0
        local button, trigger = BUTTONS[code], TRIGGERS[code]
        if button then
            held[button] = down
            push(down and "gamepadpressed" or "gamepadreleased", pad, button)
        elseif trigger then
            held[trigger] = down
            push("gamepadaxis", pad, trigger, down and 1 or 0)
        end
    end
    local seen = C.ps_pad_present() ~= 0
    if seen ~= padSeen then
        padSeen = seen
        push(seen and "joystickadded" or "joystickremoved", pad)
    end
end
local function nextEvent()
    if first > last then
        first, last = 1, 0
        return nil
    end
    local e = queue[first]
    first = first + 1
    return e[1], e[2], e[3], e[4]
end
function event.poll() return nextEvent end
function event.quit(code) push("quit", type(code) == "number" and code or 0) end

-- ---------------------------------------------------------------------------
-- The rest of love
-- ---------------------------------------------------------------------------
local lastStep, delta = C.ps_time(), 0
local timer = {
    getTime = function() return C.ps_time() end,
    sleep = function(s) C.ps_sleep(s) end,
    step = function()
        local now = C.ps_time()
        delta, lastStep = now - lastStep, now
        return delta
    end,
    getDelta = function() return delta end,
    getAverageDelta = function() return delta end,
    getFPS = function() return fps end,
}

-- Seeded sequences don't match LÖVE's; the v1 sounds that need that aren't used
local function random(a, b)
    if not a then return math.random() end
    return math.random(a, b)
end
math.randomseed(os.time())

love = {
    _version = "11.5", _version_major = 11, _version_minor = 5, _version_revision = 0,
    getVersion = function() return 11, 5, 0, "Mysterious Mysteries" end,
    _os = "Linux",
    arg = { parseGameArguments = function() return {} end },
    event = event,
    filesystem = fs,
    font = {
        newRasterizer = function(a, b)
            local id = loadFont(a, b)
            return {
                getAscent = function() return C.pg_metric(id, 1) end,
                getGlyphData = function()   -- the game measures "H"
                    return { getBearing = function() return 0, C.pg_metric(id, 3) end }
                end,
            }
        end,
    },
    graphics = g,
    handlers = setmetatable({}, {
        __index = function(_, name)
            return function(...) if love[name] then return love[name](...) end end
        end,
    }),
    joystick = {
        getJoysticks = function() return padSeen and pads or {} end,
        getJoystickCount = function() return padSeen and 1 or 0 end,
    },
    keyboard = { isDown = function() return false end },
    math = { random = random, setRandomSeed = function(s) math.randomseed(s) end },
    system = {   -- no getPowerInfo: the game reads the kernel's battery files instead
        getOS = function() return "Linux" end,
        setClipboardText = noop, getClipboardText = function() return "" end,
    },
    thread = thread,
    timer = timer,
    window = {
        setTitle = noop, setFullscreen = noop, setVSync = noop,
        getVSync = function() return 1 end,
        getMode = function() return W, H, { msaa = 2, vsync = 1, fullscreen = true } end,
        getDPIScale = function() return 1 end,
        hasFocus = function() return true end, isVisible = function() return true end,
        isOpen = function() return true end,
    },
}

-- ---------------------------------------------------------------------------
-- Start the game
-- ---------------------------------------------------------------------------
local function run()
    package.path = dir .. "/?.lua;" .. dir .. "/?/init.lua"
    local t = { audio = {}, window = {}, modules = {}, screen = {} }
    if fs.getInfo("conf.lua", "file") then
        require("conf")
        if love.conf then love.conf(t) end
    end
    if t.modules.audio ~= false then
        -- display.txt asks for the old engine or LÖVE's output, or the sound
        -- library is missing: all need LÖVE
        print("[screen] these sound settings need LÖVE")
        return CANT_RUN
    end
    if not headless and C.ps_open() == 0 then return CANT_RUN end
    if C.pg_init(W, H) == 0 then return CANT_RUN end
    g.setFont(g.newFont(12))
    print("[screen] drawing straight to the screen, without LÖVE or the GPU")

    arg = { [0] = "main" }
    require("main")
    -- Its pictures of still panels do what the tile hashes do here, only slower
    local PanelCache = require("src.ui.panelcache")
    PanelCache.off, PanelCache.setOff = true, noop

    local frame = love.run()
    while true do
        local code = frame()
        if code then return type(code) == "number" and code or 0 end
    end
end

local ok, result = xpcall(run, debug.traceback)
if not ok then
    print("Error: " .. tostring(result))
    result = 1
end
local shot = os.getenv("POCKISCREEN_SHOT")      -- tests: the last picture, raw BGRA
if shot and ok and C.pg_pixels(0) ~= nil then
    local f = assert(io.open(shot, "wb"))
    f:write(ffi.string(C.pg_pixels(0), W * H * 4))
    f:close()
end
io.stdout:flush()
os.exit(result)
