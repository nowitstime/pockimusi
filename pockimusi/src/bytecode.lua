-- ============================================================================
-- src/bytecode.lua — Load precompiled Lua when the .love carries it
--
-- build.py --bytecode puts every module, compiled to LuaJIT bytecode, under
-- bc/ (bc/src/looper.lua for src/looper.lua). Bytecode skips the parser:
-- the ~1.5 MB of source takes LuaJIT about 0.15 s to parse on the handheld,
-- the bytecode loads in a few ms. The sources stay in the .love, so a
-- runtime that can't read this bytecode (an older LuaJIT format, or not
-- LuaJIT at all) just uses them, as does POCKIMUSI_BYTECODE=0.
-- conf.lua installs it, so main.lua and everything after it can use it.
-- ============================================================================

local M = { installed = false, used = 0, off = nil }

local function log(msg)
    if print then print("[Pockimusi] " .. msg) end
end

-- Add the bc/ searcher in front of LÖVE's own. fs, loaders and getenv are
-- for the tests. Returns whether it was added.
function M.install(fs, loaders, getenv)
    if M.installed then return false end
    fs = fs or (love and love.filesystem)
    loaders = loaders or package.loaders or package.searchers
    getenv = getenv or (os and os.getenv)
    if not (jit and fs and fs.read and fs.getInfo and loaders) then return false end
    if getenv and getenv("POCKIMUSI_BYTECODE") == "0" then return false end
    if not fs.getInfo("bc/VERSION", "file") then return false end
    M.installed, M.fs = true, fs
    table.insert(loaders, 2, M.search)
    local built = fs.read("bc/VERSION")
    built = built and built:match("^%s*(.-)%s*$") or "?"
    if built ~= jit.version then
        log("precompiled Lua built with " .. built .. ", running " .. tostring(jit.version))
    end
    return true
end

-- The searcher: require("src.looper") -> bc/src/looper.lua (or .../init.lua)
function M.search(name)
    if M.off then return nil end
    local fs = M.fs
    local base = name:gsub("%.", "/")
    local path = base .. ".lua"
    local data = fs.read("bc/" .. path)
    if not data then
        path = base .. "/init.lua"
        data = fs.read("bc/" .. path)
    end
    if type(data) ~= "string" then return nil end
    local fn, err = loadstring(data, "@" .. path)
    if fn then
        M.used = M.used + 1
        return fn
    end
    -- This LuaJIT can't read it: stop trying, the sources are there
    M.off = tostring(err)
    log("precompiled Lua not used (" .. M.off .. "), loading the sources")
    return nil
end

return M
