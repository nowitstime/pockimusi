-- conf.lua: whether OpenAL (t.modules.audio) is switched off so miniaudio
-- can hold the ALSA device on Linux handhelds
local H = require("helpers")

-- Run conf.lua in a sandbox: no files on disk except `disk`, and a fake
-- love.filesystem holding `archive` (the mounted Pockimusi.love)
local function runConf(disk, archive)
    local env = {
        ipairs = ipairs, pairs = pairs, pcall = pcall, type = type, tostring = tostring,
        tonumber = tonumber,
        table = table, string = string,
        jit = { os = "Linux", arch = "arm64" },
        os = { getenv = function(k)
            if k == "XDG_DATA_HOME" then return "/data/conf" end
            if k == "HOME" then return "/data" end
        end },
        io = { open = function(p)
            local body = disk[p]
            if body == nil then return nil end
            return { read = function() return body end, close = function() end }
        end },
        love = { filesystem = { getInfo = function(p)
            if archive[p] then return { type = "file", size = #archive[p] } end
        end } },
    }
    local chunk = assert(loadfile("pockimusi/conf.lua"))
    setfenv(chunk, env)
    chunk()
    local t = { audio = {}, window = {}, modules = {} }
    env.love.conf(t)
    return t
end

local LIB_IN_ARCHIVE = { ["libs/linux-aarch64/libpockidsp.so"] = "ELF" }
local EXTRACTED = "/data/conf/love/pockimusi/native_libs/linux-aarch64/libpockidsp.so"

return {
    { "first launch: library only inside the .love still turns OpenAL off", function()
        local t = runConf({}, LIB_IN_ARCHIVE)
        H.eq(t.modules.audio, false, "OpenAL off so miniaudio gets the device")
    end },
    { "later launches: extracted library turns OpenAL off", function()
        local t = runConf({ [EXTRACTED] = "ELF" }, {})
        H.eq(t.modules.audio, false, "OpenAL off")
    end },
    { "no library anywhere keeps OpenAL on", function()
        local t = runConf({}, {})
        H.eq(t.modules.audio, true, "OpenAL on for the v1 engine")
    end },
    { "audio_v2=0 in display.txt keeps OpenAL on", function()
        local t = runConf({ ["/data/conf/love/pockimusi/display.txt"] = "audio_v2=0\n" }, LIB_IN_ARCHIVE)
        H.eq(t.modules.audio, true, "the player chose v1")
    end },
}
