-- ============================================================================
-- src/prefs.lua — App-Wide User Preferences Persistence (display.txt)
--
-- Pure persistence leaf for display, audio engine/shim, UI option toggles,
-- and desktop 1/2/3 quick-cycle history. Keeps the legacy `display.txt`
-- filename so existing saves and conf.lua's pre-boot ALSA check stay intact.
-- ============================================================================

local Prefs = {
    FILE = "display.txt",
    -- 2: CORNERS became the default layout (2026-12-03). A file from before
    -- then saved every option, so its layout= line is the old default, not a
    -- choice: it is dropped once and the new default shows
    -- 3: the one-line top bar became the default (2026-12-04): topbar= and
    -- door= are dropped once the same way
    -- 4: the boot screen became off by default on the handheld (2026-12-26):
    -- boot= is dropped once there; elsewhere it stays as it was
    VERSION = 4,
}

-- Started by the handheld's launcher (pocki-init or Pockimusi.sh)
function Prefs.isHandheld()
    local getenv = os and os.getenv
    return ((getenv and getenv("POCKIMUSI_UP0")) or "") ~= ""
end

function Prefs.defaultAudioShim()
    local osName = love and love.system and love.system.getOS and love.system.getOS()
    if osName == "Android" or osName == "OS X" or osName == "OSX" then return "QUEUEABLE" end
    return "MINIAUDIO"
end

-- Number settings only set by editing display.txt (Prefs.write keeps them)
Prefs.HAND_KEYS = { "msaa", "audio_block" }

function Prefs.read(validStyles)
    local fs = love and love.filesystem
    if not (fs and fs.getInfo and fs.getInfo(Prefs.FILE)) then return nil end
    local ok, text = pcall(fs.read, Prefs.FILE)
    if not ok or type(text) ~= "string" then return nil end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end

    local out = { mockOpts = {} }
    local style = text:match("style=(%u+)")
    if style and validStyles then
        for _, s in ipairs(validStyles) do
            if s == style then out.style = s; break end
        end
    elseif style then
        out.style = style
    end
    out.fullscreen = text:match("fullscreen=1") ~= nil
    out.font = text:match("font=(%u+)")

    local v2 = text:match("audio_v2=(%d)")
    if v2 then out.audioEngine = (v2 == "0") and "LOVE" or "NATIVE" end

    -- audio_block=N: frames per sound device period (more = fewer dropouts,
    -- more delay); a power of two from 64 to 2048
    local block = tonumber(text:match("audio_block=(%d+)") or "")
    if block then
        local p = 64
        while p < block and p < 2048 do p = p * 2 end
        if p == block then out.audioBlock = block end
    end

    local shim = text:match("audio_shim=(%u+)")
    if shim == "QUEUEABLE" or shim == "MINIAUDIO" then out.audioShim = shim end

    for key, value in text:gmatch("(%l+)=([%u%-]+)\n") do
        out.mockOpts[key:upper()] = value
    end
    out.version = tonumber(text:match("prefs=(%d+)")) or 1
    if out.version < 2 then out.mockOpts.LAYOUT = nil end
    if out.version < 3 then out.mockOpts.TOPBAR, out.mockOpts.DOOR = nil, nil end
    if out.version < 4 and Prefs.isHandheld() then out.mockOpts.BOOT = nil end

    local rec = text:match("recent=([%u,%-]+)\n")
    if rec then
        out.recent = {}
        for k in rec:gmatch("[%u%-]+") do out.recent[#out.recent + 1] = k end
    end
    return out
end

-- A hand-written setting's value in display.txt now (a string), or nil
function Prefs.readHand(key)
    local fs = love and love.filesystem
    if not (fs and fs.getInfo and fs.read and fs.getInfo(Prefs.FILE)) then return nil end
    local ok, text = pcall(fs.read, Prefs.FILE)
    if not ok or type(text) ~= "string" then return nil end
    return text:match(key .. "=(%d+)")
end

function Prefs.write(state)
    local fs = love and love.filesystem
    if not (fs and fs.write) then return false end
    local text = string.format("prefs=%d\nstyle=%s\nfullscreen=%d\nfont=%s\naudio_v2=%d\naudio_shim=%s\n",
        Prefs.VERSION,
        state.style or "CRISP",
        state.fullscreen and 1 or 0,
        state.font or "NEON",
        (state.audioEngine == "LOVE") and 0 or 1,
        state.audioShim or "QUEUEABLE")
    local opt = state.mockOpt or {}
    for _, key in ipairs(state.mockOptOrder or {}) do
        if opt[key] then text = text .. key:lower() .. "=" .. opt[key] .. "\n" end
    end
    if state.recent then
        text = text .. "recent=" .. table.concat(state.recent, ",") .. "\n"
    end
    -- Settings written by hand, not from the menu, are kept as they were:
    -- msaa=N (conf.lua reads it before the window opens) and audio_block=N
    -- state.hand[key] sets one of them (a number) or takes it out (false)
    local hand = state.hand or {}
    local old
    if fs.getInfo and fs.read and fs.getInfo(Prefs.FILE) then
        local okOld, o = pcall(fs.read, Prefs.FILE)
        if okOld and type(o) == "string" then old = o end
    end
    for _, key in ipairs(Prefs.HAND_KEYS) do
        local v = hand[key]
        if v == nil then v = old and old:match(key .. "=(%d+)") end
        if v then text = text .. key .. "=" .. v .. "\n" end
    end
    local ok, written = pcall(fs.write, Prefs.FILE, text)
    return ok and written and true or false
end

return Prefs
