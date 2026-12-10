-- ============================================================================
-- src/synth/drum_bank_cache.lua — Keeps the native drum bank between launches
--
-- pocki_init renders the whole PCM drum bank (~1 MB of int16) from scratch,
-- which is most of the native start-up time on a handheld. The bank depends
-- only on the library build and the sample rate, so it is saved once in the
-- save folder and loaded on later launches instead of rendered again.
--
-- The saved file is keyed by the embedded library's manifest fingerprint: any
-- library update (new drum sounds included) makes a fresh one. The library
-- checks the blob itself (length, checksum, every slot) before using it, so a
-- torn or damaged file only costs one regular render.
--
-- Engines made while the app runs (WAV export, sound check) copy the bank of
-- the live engine in memory instead of rendering their own.
-- ============================================================================

local NativeLoader = require("src.synth.native_loader")
local ffi = NativeLoader.ffi

local M = {}

M.FILE = "drum_bank.bin"
-- Tests set this to stand in for the embedded library's manifest fingerprint
M.forceTag = nil
-- Where the last prepared engine's bank came from: "copy", "disk" or "render"
M.lastSource = nil

local hasApiByLib = setmetatable({}, { __mode = "k" })
local hasCopyByLib = setmetatable({}, { __mode = "k" })
local donor = nil   -- { lib, eng, arena, sr } of the live engine

-- Libraries built before the bank functions existed lack the symbols
local function hasApi(lib)
    if not (ffi and lib) then return false end
    local known = hasApiByLib[lib]
    if known ~= nil then return known end
    local ok = pcall(function()
        return lib.pocki_pcm_bank_blob_size, lib.pocki_pcm_bank_export, lib.pocki_pcm_bank_import
    end)
    hasApiByLib[lib] = ok
    return ok
end

local function hasCopyApi(lib)
    if not (ffi and lib) then return false end
    local known = hasCopyByLib[lib]
    if known ~= nil then return known end
    local ok = pcall(function()
        return lib.pocki_pcm_bank_copy
    end)
    hasCopyByLib[lib] = ok
    return ok
end

local function fs()
    local f = love and love.filesystem
    if f and f.read and f.write then return f end
    return nil
end

-- The cache file and the header that must open it, or nil when this library
-- build has no fingerprint (dev builds, POCKIDSP_LIB overrides)
function M.key(sr)
    local tag = M.forceTag or NativeLoader.getLibTag()
    if not tag then return nil end
    local target = NativeLoader.detectPlatform()
    local dir = "native_libs/" .. target
    return {
        dir    = dir,
        path   = dir .. "/" .. M.FILE,
        header = string.format("PKBANK1|%s|%s|%.0f\n", target, tag, sr),
    }
end

local function exportBlob(lib, eng)
    local n = tonumber(lib.pocki_pcm_bank_blob_size(eng)) or 0
    if n <= 0 then return nil, 0 end
    local buf = ffi.new("uint8_t[?]", n)
    if tonumber(lib.pocki_pcm_bank_export(eng, buf, n)) ~= n then return nil, 0 end
    return buf, n
end

local function copyFromDonor(lib, eng, sr)
    local d = donor
    if not (d and d.lib == lib and d.sr == sr and d.eng ~= eng) then return false end
    if hasCopyApi(lib) then
        local ok, res = pcall(function()
            return lib.pocki_pcm_bank_copy(eng, d.eng, sr) == 1
        end)
        if ok and res == true then return true end
    end
    local ok, res = pcall(function()
        local buf, n = exportBlob(lib, d.eng)
        if not buf then return false end
        return lib.pocki_pcm_bank_import(eng, buf, n, sr) == 1
    end)
    return ok and res == true
end

local function loadFromDisk(lib, eng, sr)
    local f, key = fs(), M.key(sr)
    if not (f and key) then return false end
    if f.getInfo and not f.getInfo(key.path) then return false end
    local okR, data = pcall(f.read, key.path)
    if not okR or type(data) ~= "string" then return false end
    local hl = #key.header
    if #data <= hl or data:sub(1, hl) ~= key.header then return false end
    local ok, res = pcall(function()
        local p = ffi.cast("const uint8_t *", data) + hl
        return lib.pocki_pcm_bank_import(eng, p, #data - hl, sr) == 1
    end)
    return ok and res == true
end

-- Fill the drum bank of a fresh (zeroed) arena BEFORE pocki_init.
-- opts.disk: also try the saved file (the live engine; copies need not).
-- Returns "copy", "disk", or "render" when pocki_init must render it.
function M.prefill(lib, eng, sr, opts)
    local src = "render"
    if hasApi(lib) then
        if copyFromDonor(lib, eng, sr) then
            src = "copy"
        elseif opts and opts.disk and loadFromDisk(lib, eng, sr) then
            src = "disk"
        end
    end
    M.lastSource = src
    return src
end

-- Save a freshly rendered bank for the next launch. Returns true when written.
function M.save(lib, eng, sr)
    local f, key = fs(), M.key(sr)
    if not (f and key and hasApi(lib)) then return false end
    local ok, res = pcall(function()
        local buf, n = exportBlob(lib, eng)
        if not buf then return false end
        if f.createDirectory then pcall(f.createDirectory, key.dir) end
        local okW, w = pcall(f.write, key.path, key.header .. ffi.string(buf, n))
        return okW and w == true
    end)
    return ok and res == true
end

-- The live engine lends its bank to engines made later (arena kept alive)
function M.setDonor(lib, eng, arena, sr)
    if lib and eng and hasApi(lib) then
        donor = { lib = lib, eng = eng, arena = arena, sr = sr }
    else
        donor = nil
    end
end

function M.clearDonor() donor = nil end

return M
