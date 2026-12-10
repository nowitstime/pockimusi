-- ============================================================================
-- src/boottime.lua — Where the start-up time goes, as one line in the log
--
-- On the handheld that line lands in log.txt. It splits the wait from the
-- PortMaster launcher starting (Pockimusi.sh exports POCKIMUSI_UP0, the
-- device's uptime then) to the moment the app takes input:
--   launcher -> LÖVE running main.lua -> code loaded -> love.load done
--   (audio engine part of it) -> first frame -> boot screen over
-- /proc/uptime only exists on Linux; elsewhere those parts are left out.
-- ============================================================================

local M = {}

local function now()
    local t = love and love.timer and love.timer.getTime
    return t and t() or os.clock()
end

-- Seconds since the device powered on (Linux), or nil
function M.readUptime(path)
    if not (io and io.open) then return nil end
    local ok, f = pcall(io.open, path or "/proc/uptime", "rb")
    if not ok or not f then return nil end
    local line = f:read("*l")
    f:close()
    return tonumber(line and line:match("^%s*(%S+)"))
end

-- Set when this module is first required: the top of main.lua
M.tMain = now()
M.upMain = M.readUptime()
M.t = {}
M.reported = false

function M.mark(name) M.t[name] = now() end

-- Pure: the timeline line from times in seconds (nil parts are left out)
--   launchUp: device uptime when the launcher started (POCKIMUSI_UP0)
--   confUp, confDoneUp: device uptime at the top of conf.lua and at the end
--             of love.conf (conf.lua leaves them in love._pockiBoot)
--   mainUp:   device uptime at the top of main.lua
--   code, load, audio, frame, bootScreen: durations of each step
--   precompiled: how many modules came from bc/ (src/bytecode.lua)
--   toPlayable: main.lua -> playable
function M.format(p)
    local parts = {}
    local function add(fmt, ...) parts[#parts + 1] = string.format(fmt, ...) end
    local launchToMain = (p.launchUp and p.mainUp) and (p.mainUp - p.launchUp) or nil
    if p.launchUp then add("device on %.1fs at launch", p.launchUp) end
    if launchToMain then
        -- conf.lua's uptime marks split it: the runtime starting (libraries,
        -- the .love opening) up to conf.lua, then the window and GPU set up
        local start = (p.confUp and p.launchUp) and (p.confUp - p.launchUp) or nil
        local window = (p.confDoneUp and p.mainUp) and (p.mainUp - p.confDoneUp) or nil
        if start and window then
            add("launcher to LÖVE %.2fs (runtime start %.2fs, window %.2fs)", launchToMain, start, window)
        else
            add("launcher to LÖVE %.2fs", launchToMain)
        end
    end
    if p.code then
        if p.precompiled and p.precompiled > 0 then add("code %.2fs (%d precompiled)", p.code, p.precompiled)
        else add("code %.2fs", p.code) end
    end
    if p.load then
        if p.audio then add("load %.2fs (audio %.2fs)", p.load, p.audio)
        else add("load %.2fs", p.load) end
    end
    if p.frame then add("first frame %.2fs", p.frame) end
    if p.bootScreen then add("boot screen %.2fs", p.bootScreen) end
    local tail
    if launchToMain then
        local fromLaunch = launchToMain + p.toPlayable
        tail = string.format("playable %.2fs after launch (%.1fs after power-on)",
            fromLaunch, p.launchUp + fromLaunch)
    elseif p.mainUp then
        tail = string.format("playable %.2fs after main.lua (%.1fs after power-on)",
            p.toPlayable, p.mainUp + p.toPlayable)
    else
        tail = string.format("playable %.2fs after main.lua", p.toPlayable)
    end
    parts[#parts + 1] = tail
    return "[Pockimusi] boot timeline: " .. table.concat(parts, ", ")
end

local function span(a, b)
    if a and b then return b - a end
    return nil
end

-- Once, when the app first takes input (after the boot screen, if any)
function M.report()
    if M.reported then return nil end
    M.reported = true
    local t, tPlay = M.t, now()
    local env = os and os.getenv and os.getenv("POCKIMUSI_UP0")
    local marks = love and love._pockiBoot or {}
    local line = M.format({
        launchUp   = tonumber(env or ""),
        confUp     = marks.confUp,
        confDoneUp = marks.confDoneUp,
        mainUp     = M.upMain,
        code       = span(M.tMain, t.load),
        load       = span(t.load, t.loaded),
        audio      = span(t.audio0, t.audio1),
        frame      = span(t.loaded, t.frame),
        bootScreen = t.frame and (tPlay - t.frame > 0.05) and (tPlay - t.frame) or nil,
        precompiled = package.loaded["src.bytecode"] and package.loaded["src.bytecode"].used or nil,
        toPlayable = tPlay - M.tMain,
    })
    if print then print(line) end
    return line
end

return M
