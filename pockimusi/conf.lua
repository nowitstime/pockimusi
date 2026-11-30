-- Pockimusi — LÖVE (Love2D 11.x) Configuration
-- Target: Anbernic RG35XX Plus (640x480 4:3 IPS) & Desktop PC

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

-- Phase N1 Shim B (miniaudio.h): on ALSA handhelds (RG35XX Plus), OpenAL and
-- miniaudio cannot both hold exclusive hardware playback. Check persisted
-- display.txt before LÖVE initializes OpenAL; disable t.modules.audio ONLY when
-- the user explicitly chose V2 NATIVE + MINIAUDIO AND libpockidsp is present.
local function fileExists(path)
    if not (io and io.open and path and path ~= "") then return false end
    local f = io.open(path, "rb")
    if f then f:close(); return true end
    return false
end

local function wantsNativeMiniaudio()
    if not (os and os.getenv and io and io.open) then return false end
    -- Android and cross-compiled macOS libs use Shim A (QueueableSource) and need LÖVE's audio module active
    if os.getenv("ANDROID_ROOT") or os.getenv("ANDROID_DATA") then return false end
    if jit and jit.os == "OSX" then return false end

    local xdg  = os.getenv("XDG_DATA_HOME")
    local home = os.getenv("HOME")
    local appd = os.getenv("APPDATA")
    local saveDirs = {}
    if xdg and xdg ~= "" then
        saveDirs[#saveDirs + 1] = xdg .. "/love/pockimusi"
        saveDirs[#saveDirs + 1] = xdg .. "/pockimusi"
    end
    if home and home ~= "" then
        saveDirs[#saveDirs + 1] = home .. "/.local/share/love/pockimusi"
        saveDirs[#saveDirs + 1] = home .. "/.local/share/pockimusi"
        saveDirs[#saveDirs + 1] = home .. "/Library/Application Support/LOVE/pockimusi"
        saveDirs[#saveDirs + 1] = home .. "/Library/Application Support/pockimusi"
    end
    if appd and appd ~= "" then
        saveDirs[#saveDirs + 1] = appd .. "/LOVE/pockimusi"
        saveDirs[#saveDirs + 1] = appd .. "/pockimusi"
    end

    local text, foundSaveDir = nil, nil
    for _, dir in ipairs(saveDirs) do
        local f = io.open(dir .. "/display.txt", "rb")
        if f then
            text = f:read("*a")
            f:close()
            foundSaveDir = dir
            break
        end
    end
    if not text then return false end
    if text:match("audio_engine=NATIVE") == nil then return false end
    if text:match("audio_shim=MINIAUDIO") == nil then return false end

    -- Confirm the native library actually exists before disabling love.audio
    local envLib = os.getenv("POCKIDSP_LIB")
    if fileExists(envLib) then return true end
    local osName = jit and jit.os or "Linux"
    local arch   = jit and jit.arch or "x64"
    local target, libName
    if osName == "Windows" then
        target, libName = "windows-x64", "pockidsp.dll"
    elseif osName == "OSX" then
        target = (arch == "arm64") and "macos-aarch64" or "macos-x86_64"
        libName = "libpockidsp.dylib"
    else
        target = (arch == "arm64") and "linux-aarch64" or "linux-x86_64"
        libName = "libpockidsp.so"
    end

    local libCandidates = {
        foundSaveDir and (foundSaveDir .. "/native_libs/" .. target .. "/" .. libName) or nil,
        "libs/" .. target .. "/" .. libName,
        "libs/" .. libName,
        "pockimusi/libs/" .. target .. "/" .. libName,
        "pockimusi/libs/" .. libName,
        "./" .. libName,
    }
    for _, p in ipairs(libCandidates) do
        if fileExists(p) then return true end
    end
    return false
end

function love.conf(t)
    t.identity = "pockimusi"
    t.appendidentity = true
    t.externalstorage = true     -- Android: keep saves & WAV exports in user-reachable external app storage
    t.version = "11.5"
    t.console = false

    t.audio.mixwithsystem = true

    t.window.title = "Pockimusi - 4-Track Handheld Groovebox"
    t.window.width = 640
    t.window.height = 480
    t.window.resizable = true
    t.window.minwidth = 640
    t.window.minheight = 480
    t.window.vsync = 1
    t.window.msaa = 4            -- smooth shape edges (LÖVE drops it if the GPU can't)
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
end
