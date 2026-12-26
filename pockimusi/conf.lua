-- Pockimusi — LÖVE (Love2D 11.x) Configuration
-- Target: Anbernic RG35XX Plus (640x480 4:3 IPS) & Desktop PC

-- Log lines reach logs/pockimusi.txt as they're printed, so the updater page
-- can copy the log while the game runs. C only honours setvbuf before the
-- first output, and the first print happens below, so this must stay first.
if io and io.stdout and io.stdout.setvbuf then io.stdout:setvbuf("line") end

-- Boot timeline (src/boottime.lua): the device's uptime when LÖVE first runs
-- Lua, and again when love.conf is done (the window opens after that)
local function uptimeNow()
    local f = io and io.open and io.open("/proc/uptime", "rb")
    if not f then return nil end
    local line = f:read("*l")
    f:close()
    return tonumber(line and line:match("^%s*(%S+)"))
end
if love then love._pockiBoot = { confUp = uptimeNow() } end

-- Precompiled Lua (build.py --bytecode) for main.lua and everything after
pcall(function() require("src.bytecode").install() end)

-- Windows with display scaling (125%, 150%...) stretches an app that doesn't
-- say it handles DPI itself, which blurs and jags everything. This one scales
-- its own picture (src/ui/display.lua), so say so before the window opens.
if jit and jit.os == "Windows" then
    pcall(function()
        local ffi = require("ffi")
        ffi.cdef("int SetProcessDPIAware(void);")
        ffi.load("user32").SetProcessDPIAware()
    end)
end

-- Audio Engine v2 is the default (cutover 2026-11-30). On ALSA handhelds
-- (RG35XX Plus) OpenAL and miniaudio (Shim B) cannot both hold the playback
-- device, so before LÖVE starts OpenAL, decide from display.txt whether v2 +
-- MINIAUDIO will run, and only then switch t.modules.audio off.
--   * Linux only: Windows shares the device (WASAPI), so OpenAL stays on there
--     and a failed v2 load still falls back to v1 with sound
--   * v2 unless display.txt says audio_v2=0; MINIAUDIO unless audio_shim=QUEUEABLE
--   * only when libpockidsp is actually on disk
local function fileExists(path)
    if not (io and io.open and path and path ~= "") then return false end
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

local cachedDisplayTxt, cachedDisplayDir, displayTxtRead = nil, nil, false
local function readDisplayTxt()
    if displayTxtRead then return cachedDisplayTxt, cachedDisplayDir end
    displayTxtRead = true
    local getenv = os and os.getenv
    if not (getenv and io and io.open) then return nil, nil end
    local xdg, home, appdata = getenv("XDG_DATA_HOME"), getenv("HOME"), getenv("APPDATA")
    local dirs = {}
    if xdg and xdg ~= "" then
        dirs[#dirs + 1] = xdg .. "/love/pockimusi"
        dirs[#dirs + 1] = xdg .. "/pockimusi"
    end
    if home and home ~= "" then
        dirs[#dirs + 1] = home .. "/.local/share/love/pockimusi"
        dirs[#dirs + 1] = home .. "/.local/share/pockimusi"
        dirs[#dirs + 1] = home .. "/Library/Application Support/LOVE/pockimusi"
    end
    if appdata and appdata ~= "" then
        dirs[#dirs + 1] = appdata .. "/LOVE/pockimusi"
    end
    for _, dir in ipairs(dirs) do
        local f = io.open(dir .. "/display.txt", "rb")
        if f then
            cachedDisplayTxt = f:read("*a")
            f:close()
            cachedDisplayDir = dir
            break
        end
    end
    return cachedDisplayTxt, cachedDisplayDir
end

-- LÖVE turns LuaJIT's compiler off on 64-bit ARM, so on the handheld every
-- line of Lua is interpreted. "lua_jit=1" in display.txt turns it on (a test:
-- about a quarter less Lua work in simulation, not yet proven on the device);
-- "lua_jit=0" turns it off anywhere. Without the line, LÖVE's choice stands.
local function applyLuaJit()
    local want = ("\n" .. (readDisplayTxt() or "")):match("\n%s*lua_jit=([01])")
    if not (want and jit and jit.on and jit.off) then return end
    if want == "1" then jit.on() else jit.off() end
    if print then print("[Pockimusi] lua_jit=" .. want .. " (display.txt): compiler " .. (jit.status() and "on" or "off")) end
end
pcall(applyLuaJit)

local function wantsNativeMiniaudio()
    if not (os and os.getenv and io and io.open) then return false end
    if not (jit and jit.os == "Linux") then return false end
    -- Android reports Linux to LuaJIT; it uses Shim A (QueueableSource)
    if os.getenv("ANDROID_ROOT") or os.getenv("ANDROID_DATA") then return false end

    local xdg  = os.getenv("XDG_DATA_HOME")
    local home = os.getenv("HOME")
    local saveDirs = {}
    if xdg and xdg ~= "" then
        saveDirs[#saveDirs + 1] = xdg .. "/love/pockimusi"
        saveDirs[#saveDirs + 1] = xdg .. "/pockimusi"
    end
    if home and home ~= "" then
        saveDirs[#saveDirs + 1] = home .. "/.local/share/love/pockimusi"
        saveDirs[#saveDirs + 1] = home .. "/.local/share/pockimusi"
    end

    local text, foundSaveDir = readDisplayTxt()
    text = text or ""
    if text:match("audio_v2=0") then return false end            -- the player chose v1
    if text:match("audio_shim=QUEUEABLE") then return false end  -- v2 through OpenAL

    -- Confirm the native library actually exists before disabling love.audio
    if fileExists(os.getenv("POCKIDSP_LIB")) then return true end
    local arch = jit.arch or "x64"
    local target = (arch == "arm64") and "linux-aarch64" or "linux-x86_64"
    local libName = "libpockidsp.so"
    local libCandidates = {
        "libs/" .. target .. "/" .. libName,
        "libs/" .. libName,
        "pockimusi/libs/" .. target .. "/" .. libName,
        "pockimusi/libs/" .. libName,
        "./" .. libName,
    }
    local dirs = foundSaveDir and { foundSaveDir } or saveDirs
    for _, dir in ipairs(dirs) do
        table.insert(libCandidates, 1, dir .. "/native_libs/" .. target .. "/" .. libName)
    end
    for _, p in ipairs(libCandidates) do
        if fileExists(p) then return true end
    end
    -- First launch from a fresh Pockimusi.love: the library is still only
    -- inside the archive (native_loader extracts it after love.load starts).
    -- LÖVE has mounted the source by the time conf.lua runs, so look there,
    -- or OpenAL takes the ALSA device and miniaudio gets none (silent until
    -- the second launch, when the extracted copy is on disk).
    local lfs = love and love.filesystem
    if lfs and lfs.getInfo then
        local ok, info = pcall(lfs.getInfo, "libs/" .. target .. "/" .. libName)
        if ok and info then return true end
    end
    return false
end

-- Window MSAA: 2x on the handheld (cuts Mali-G31 sample/fragment work in half
-- while staying crisp on the 3.5" 640x480 IPS), 4x on desktop.
-- display.txt "msaa=0|2|4" overrides it anywhere.
local function windowMSAA()
    local text = readDisplayTxt()
    if text then
        local n = tonumber(text:match("msaa=(%d+)") or "")
        if n then return n end
    end
    local getenv = os and os.getenv
    if getenv and (getenv("POCKIMUSI_UP0") or "") ~= "" then
        return 2
    end
    return 4
end

function love.conf(t)
    t.identity = "pockimusi"
    t.appendidentity = true
    t.externalstorage = true     -- Android: keep saves & WAV exports in user-reachable external app storage
    t.version = "11.5"
    -- The web runtime (love.js) is LÖVE 11.4; claim the running version there so
    -- the browser doesn't pop up a version warning on every page load
    if love._os == "Web" and love.getVersion then
        local major, minor = love.getVersion()
        t.version = major .. "." .. minor
    end
    t.console = false

    t.audio.mixwithsystem = true

    t.window.title = "Pockimusi - 4-Track Handheld Groovebox"
    t.window.width = 640
    t.window.height = 480
    t.window.resizable = true
    t.window.minwidth = 640
    t.window.minheight = 480
    t.window.vsync = 1
    t.window.msaa = windowMSAA() -- smooth shape edges (LÖVE drops it if the GPU can't)
    t.window.highdpi = true      -- a Mac's Retina screen: draw at its real pixels

    t.modules.audio = not wantsNativeMiniaudio()
    t.modules.data = true
    t.modules.event = true
    t.modules.font = true
    t.modules.graphics = true
    t.modules.image = true
    t.modules.joystick = true
    t.modules.keyboard = true
    t.modules.math = true
    t.modules.mouse = true
    t.modules.physics = false
    t.modules.sound = true
    t.modules.system = true
    t.modules.thread = true
    t.modules.timer = true
    t.modules.touch = false
    t.modules.video = false
    t.modules.window = true
    if love and love._pockiBoot then love._pockiBoot.confDoneUp = uptimeNow() end
end
