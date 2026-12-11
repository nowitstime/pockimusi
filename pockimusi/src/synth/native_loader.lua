-- ============================================================================
-- src/synth/native_loader.lua — LuaJIT FFI cdef & Native Library Loader
--
-- Handles FFI C ABI declarations, platform detection, manifest-verified .love
-- extraction, Android 14+ W^X (0555) internal-storage extraction, and 16-byte
-- aligned PockiEngine arena allocation.
-- ============================================================================

local Catalog = require("src.synth.catalog")
local okFfi, ffi = pcall(require, "ffi")

local cachedLib, cachedPath, lastLoadError, probeDone = nil, nil, nil, false
-- The embedded library's extracted path and its manifest fingerprint
-- ("size:sha256 prefix"), so data derived from that exact build can be cached.
local embeddedPath, embeddedTag = nil, nil

local function ensureCdef()
    if not okFfi then return end
    if pcall(ffi.typeof, "PockiTelemetry") then return end
    ffi.cdef[[
typedef struct PockiEngine PockiEngine;

typedef struct {
    float attack_sec;
    float release_sec;
    float glide_from;
    float glide_rate;
    float bright;
    float move;
    uint8_t vibrato;
    uint8_t no_attack;
    int8_t  register_oct;
    uint8_t voice_budget;
    float   decay_mod;
} PockiNoteOpts;

typedef struct {
    float track_rms[4];
    float track_peak[4];
    float master_rms_l;
    float master_rms_r;
    float master_peak_l;
    float master_peak_r;
    float limiter_gr;
    float pump_now[4];
    uint64_t sample_pos;
    uint32_t active_voices;
    uint32_t xruns;
    uint32_t cmd_drops;
    uint32_t nan_resets;
} PockiTelemetry;

size_t   pocki_mem_size(void);
uint32_t pocki_patch_count(void);
uint32_t pocki_drum_count(void);
uint32_t pocki_fx_count(void);
int      pocki_init(PockiEngine *eng, float sample_rate, uint32_t seed);
void     pocki_reset(PockiEngine *eng);
uint32_t pocki_pcm_bank_blob_size(const PockiEngine *eng);
uint32_t pocki_pcm_bank_export(const PockiEngine *eng, void *out, uint32_t cap);
int      pocki_pcm_bank_import(PockiEngine *eng, const void *blob, uint32_t len,
                               float sample_rate);
int      pocki_pcm_bank_copy(PockiEngine *dst, const PockiEngine *src,
                             float sample_rate);

int pocki_cmd_note_on(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                      uint8_t track, uint16_t patch_idx, float semis, float vel,
                      const PockiNoteOpts *opts);
int pocki_cmd_note_off(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                       float damp_sec);
int pocki_cmd_voice_resume(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id);
int pocki_cmd_voice_pitch(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                          float semis, float glide_rate, uint8_t instant);
int pocki_cmd_voice_tone(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                         float bright, float move);
int pocki_cmd_voice_wobble(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                           float rate_hz, uint8_t shape, float depth, uint8_t open);
int pocki_cmd_drum(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                   uint16_t drum_idx, float semis, float vel,
                   float decay_mod, float tone);
int pocki_cmd_choke_track(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                          float fade_sec);
int pocki_cmd_cancel_future(PockiEngine *eng, uint64_t after_sample);

int pocki_cmd_track_mix(PockiEngine *eng, uint8_t track, float vol, float pan,
                        uint8_t muted, uint8_t pump_level);
int pocki_cmd_track_fx(PockiEngine *eng, uint8_t track, uint8_t slot,
                       uint8_t fx_id, uint8_t on, float amount);
int pocki_cmd_track_fx_ex(PockiEngine *eng, uint8_t track, uint8_t slot,
                          uint8_t fx_id, uint8_t on, float p0, float p1, float p2);
int pocki_cmd_custom_param(PockiEngine *eng, uint8_t track, uint8_t param_id, float value);
int pocki_cmd_master(PockiEngine *eng, float vol, float fade, float bpm,
                     uint8_t playing, float beat_phase, uint8_t live_fx_mask);

void pocki_render(PockiEngine *eng, float *interleaved_lr, uint32_t frames);
void pocki_render_i16(PockiEngine *eng, int16_t *interleaved_lr, uint32_t frames);
void pocki_read_telemetry(const PockiEngine *eng, PockiTelemetry *out);
void pocki_record_xrun(PockiEngine *eng);
void pocki_bench_setup(PockiEngine *eng);
void pocki_bench_setup_heavy(PockiEngine *eng);

int  pocki_host_start(PockiEngine *eng, float sample_rate, uint32_t period_frames);
int  pocki_host_start_async(PockiEngine *eng, float sample_rate, uint32_t period_frames);
int  pocki_host_start_status(void);
int  pocki_host_open_ms(void);
void pocki_host_stop(void);
int  pocki_host_is_running(void);
int  pocki_host_poll(void);
const char *pocki_host_backend_name(void);
const char *pocki_host_describe(void);
]]
end


local function detectPlatform()
    local loveOS = love and love.system and love.system.getOS and love.system.getOS()
    local arch   = (jit and jit.arch) or (ffi and ffi.arch) or "x64"
    local osKey  = loveOS or (ffi and ffi.os) or "Linux"

    if osKey == "Android" then
        if arch == "arm64" then return "android-aarch64", "libpockidsp.so" end
        return "android-" .. arch, "libpockidsp.so"
    elseif osKey == "Windows" then
        return "windows-x64", "pockidsp.dll"
    elseif osKey == "OS X" or osKey == "OSX" then
        local a = (arch == "arm64") and "aarch64" or "x86_64"
        return "macos-" .. a, "libpockidsp.dylib"
    else
        local a = (arch == "arm64") and "aarch64" or "x86_64"
        return "linux-" .. a, "libpockidsp.so"
    end
end

local function readManifestTag(fs, arcPath)
    if not (fs and fs.getInfo and fs.read) then return nil end
    if not fs.getInfo("libs/manifest.txt") then return nil end
    local ok, text = pcall(fs.read, "libs/manifest.txt")
    if not ok or type(text) ~= "string" then return nil end
    for line in text:gmatch("[^\r\n]+") do
        local k, v = line:match("^([^=]+)=(.+)$")
        if k == arcPath then return v end
    end
    return nil
end

local function ensureAndroidPosixCdef()
    if not okFfi then return end
    if not pcall(ffi.typeof, "int(*)(const char*, unsigned int)") then return end
    pcall(ffi.cdef, "int chmod(const char *path, unsigned int mode);")
    pcall(ffi.cdef, "const char *SDL_AndroidGetInternalStoragePath(void);")
end

local function readSelfPackageName()
    if not (io and io.open) then return nil end
    local f = io.open("/proc/self/cmdline", "rb")
    if not f then return nil end
    local raw = f:read(256)
    f:close()
    if type(raw) ~= "string" or raw == "" then return nil end
    local pkg = raw:match("^([^%z:%s]+)")
    if pkg and pkg:find(".", 1, true) and not pkg:find("/", 1, true) then
        return pkg
    end
    return nil
end

local function androidInternalDirs(fs)
    local dirs, seen = {}, {}
    local function add(d)
        if type(d) ~= "string" or d == "" then return end
        d = d:gsub("/+$", "")
        if d == "" or seen[d] then return end
        if d:match("^/storage/") or d:match("^/sdcard/") or d:match("^/mnt/") then return end
        seen[d] = true
        dirs[#dirs + 1] = d
    end

    -- 1. SDL2's authoritative internal storage path (ignores t.externalstorage=true)
    if okFfi then
        ensureAndroidPosixCdef()
        for _, loader in ipairs({
            function() return ffi.C end,
            function() return ffi.load("SDL2") end,
        }) do
            local okSdl, p = pcall(function()
                local lib = loader()
                local cstr = lib.SDL_AndroidGetInternalStoragePath()
                if cstr ~= nil then return ffi.string(cstr) end
                return nil
            end)
            if okSdl and p then add(p); break end
        end
    end

    -- 2. Derive /data/user/<uid>/<pkg>/files from external storage paths + /proc/self/cmdline
    local saveDir = fs and fs.getSaveDirectory and fs.getSaveDirectory() or ""
    local appDir  = fs and fs.getAppdataDirectory and fs.getAppdataDirectory() or ""
    local uid, pkg
    for _, p in ipairs({ saveDir, appDir }) do
        if type(p) == "string" then
            local u, k = p:match("^/storage/emulated/(%d+)/Android/data/([^/]+)")
            if u and k then uid, pkg = u, k; break end
        end
    end
    pkg = pkg or readSelfPackageName()
    if not uid then
        for _, p in ipairs({ saveDir, appDir }) do
            if type(p) == "string" then
                local u = p:match("^/storage/emulated/(%d+)/")
                if u then uid = u; break end
            end
        end
    end
    if pkg then
        if uid then
            add("/data/user/" .. uid .. "/" .. pkg .. "/files")
            add("/data/user/" .. uid .. "/" .. pkg .. "/cache")
        end
        add("/data/user/0/" .. pkg .. "/files")
        add("/data/data/" .. pkg .. "/files")
    end

    -- 3. LÖVE appdata directory if it already points to internal storage
    add(appDir)
    return dirs
end

local function chmodReadOnlyExec(path)
    if not okFfi then return end
    ensureAndroidPosixCdef()
    -- 0555 (r-xr-xr-x): executable AND read-only (Android 14+ API 34 safer DCL)
    pcall(function() ffi.C.chmod(path, 365) end)
end

local function extractToInternalAndroid(fs, arcPath, name, tag)
    if not (io and io.open) then return nil end
    local dirs = androidInternalDirs(fs)
    if #dirs == 0 then return nil end

    local cachedBytes = nil
    for _, dir in ipairs(dirs) do
        local dstPath = dir .. "/" .. name
        local tagPath = dstPath .. ".tag"

        local needCopy = true
        local tf = io.open(tagPath, "rb")
        if tf then
            local curTag = tf:read("*a")
            tf:close()
            if curTag == tag then
                local df = io.open(dstPath, "rb")
                if df then
                    df:close()
                    chmodReadOnlyExec(dstPath)
                    needCopy = false
                end
            end
        end

        if not needCopy then
            return dstPath
        end

        if not cachedBytes then
            local okRead, bytes = pcall(fs.read, arcPath)
            if not okRead or type(bytes) ~= "string" or #bytes == 0 then
                return nil
            end
            cachedBytes = bytes
        end

        -- Write to a fresh temp file, set 0555 (read-only + exec), and swap into place
        -- so Android 14+ W^X / DCL allows dlopen and future updates can replace it cleanly.
        local tmpPath = dstPath .. ".tmp"
        if os and os.remove then pcall(os.remove, tmpPath) end
        local out = io.open(tmpPath, "wb")
        if out then
            local okW = out:write(cachedBytes)
            out:close()
            if okW then
                chmodReadOnlyExec(tmpPath)
                if os and os.remove then pcall(os.remove, dstPath) end
                local okRen = os and os.rename and os.rename(tmpPath, dstPath)
                if not okRen then
                    if os and os.remove then pcall(os.remove, tmpPath) end
                    local out2 = io.open(dstPath, "wb")
                    if out2 then
                        local okW2 = out2:write(cachedBytes)
                        out2:close()
                        if okW2 then
                            chmodReadOnlyExec(dstPath)
                            okRen = true
                        end
                    end
                end
                if okRen then
                    local tout = io.open(tagPath, "wb")
                    if tout then tout:write(tag); tout:close() end
                    return dstPath
                end
            else
                if os and os.remove then pcall(os.remove, tmpPath) end
            end
        end
    end
    return nil
end

local function extractEmbeddedLib()
    local fs = love and love.filesystem
    if not (fs and fs.getInfo and fs.read and fs.write and fs.getSaveDirectory) then
        return nil
    end
    local target, name = detectPlatform()
    local arcPath = "libs/" .. target .. "/" .. name
    local info = fs.getInfo(arcPath)
    if not info then return nil end

    local manifestTag = readManifestTag(fs, arcPath)
    local tag = manifestTag or tostring(info.size or 0)
    local function found(p)
        if p then embeddedPath, embeddedTag = p, manifestTag end
        return p
    end

    -- On Android with t.externalstorage = true, getSaveDirectory() lives on
    -- external storage which is mounted noexec; dlopen requires internal app
    -- storage (getAppdataDirectory()). Extract there first before falling back.
    if target:sub(1, 8) == "android-" then
        local internalDst = extractToInternalAndroid(fs, arcPath, name, tag)
        if internalDst then return found(internalDst) end
    end

    -- When launched from an unpacked directory (e.g. /usr/share/pockimusi on
    -- the appliance image), the library is already on disk and can be loaded
    -- directly without copying it into the save directory.
    if target:sub(1, 8) ~= "android-" and fs.getSource and not (fs.isFused and fs.isFused()) and io and io.open then
        local src = fs.getSource()
        if type(src) == "string" and src ~= "" and not src:lower():match("%.love$") then
            local directPath = src:gsub("[/\\]+$", "") .. "/" .. arcPath
            local f = io.open(directPath, "rb")
            if f then
                f:close()
                return found(directPath)
            end
        end
    end

    local dstDir  = "native_libs/" .. target
    local dstRel  = dstDir .. "/" .. name
    local tagRel  = dstRel .. ".tag"
    local fullDst = fs.getSaveDirectory() .. "/" .. dstRel

    local needCopy = true
    if fs.getInfo(dstRel) and fs.getInfo(tagRel) then
        local okTag, curTag = pcall(fs.read, tagRel)
        if okTag and curTag == tag then
            needCopy = false
        end
    end

    if needCopy then
        if fs.createDirectory then pcall(fs.createDirectory, dstDir) end
        local okRead, bytes = pcall(fs.read, arcPath)
        if not okRead or type(bytes) ~= "string" or #bytes == 0 then
            lastLoadError = "failed to read embedded " .. arcPath
            return nil
        end
        local okWrite, errW = pcall(fs.write, dstRel, bytes)
        if not okWrite or errW == false then
            lastLoadError = "failed to write " .. dstRel .. ": " .. tostring(errW)
            return nil
        end
        pcall(fs.write, tagRel, tag)
    end
    return found(fullDst)
end

local function candidatePaths()
    local target, name = detectPlatform()
    local list = {}
    local function add(p)
        if p and p ~= "" then list[#list + 1] = p end
    end

    local env = os and os.getenv and os.getenv("POCKIDSP_LIB")
    if env and env ~= "" then add(env) end

    -- 1. Embedded library inside Pockimusi.love (extracted to save directory)
    add(extractEmbeddedLib())

    -- 2. External libraries beside Pockimusi.love (PortMaster / desktop zips)
    local fs = love and love.filesystem
    if fs then
        if fs.getSourceBaseDirectory then
            local base = fs.getSourceBaseDirectory()
            if base and base ~= "" then
                add(base .. "/libs/" .. target .. "/" .. name)
                add(base .. "/libs/" .. name)
                add(base .. "/" .. name)
            end
        end
        if fs.getSource then
            local src = fs.getSource()
            if src and src ~= "" and not src:match("%.love$") then
                add(src .. "/libs/" .. target .. "/" .. name)
                add(src .. "/libs/" .. name)
                add(src .. "/" .. name)
            end
        end
    end

    -- 3. Dev working tree & system fallbacks
    add("pockimusi/libs/" .. target .. "/" .. name)
    add("pockimusi/libs/" .. name)
    add("libs/" .. target .. "/" .. name)
    add("libs/" .. name)
    add("./" .. name)
    add("pockidsp")
    return list
end

local function allocAlignedEngine(sz)
    local arena = ffi.new("uint8_t[?]", sz + 16)
    local rem = tonumber(ffi.cast("uintptr_t", arena) % 16)
    local off = (16 - rem) % 16
    return arena, ffi.cast("PockiEngine*", arena + off)
end

local function queryPatchCount(lib)
    local okCnt, cnt = pcall(function() return tonumber(lib.pocki_patch_count()) end)
    if okCnt and cnt and cnt > 0 then return cnt end
    return 0
end

local function queryFxCount(lib)
    local okCnt, cnt = pcall(function() return tonumber(lib.pocki_fx_count()) end)
    if okCnt and cnt and cnt > 0 then return cnt end
    return 10
end

local function loadNativeLib()
    if probeDone then return cachedLib, cachedPath end
    probeDone = true
    if not okFfi then
        lastLoadError = "LuaJIT FFI unavailable"
        return nil, nil
    end
    ensureCdef()

    local needPatches = #Catalog.PATCHES
    local needFx = #Catalog.FX_CATALOG
    local staleLib, stalePath, staleCount = nil, nil, 0
    local errs = {}
    for _, path in ipairs(candidatePaths()) do
        local ok, lib = pcall(ffi.load, path)
        if ok and lib then
            local okSz, sz = pcall(function() return tonumber(lib.pocki_mem_size()) end)
            if okSz and sz and sz > 0 then
                local cnt = queryPatchCount(lib)
                local fxc = queryFxCount(lib)
                if cnt >= needPatches and fxc >= needFx then
                    cachedLib = lib
                    cachedPath = path
                    lastLoadError = nil
                    return cachedLib, cachedPath
                elseif not staleLib or cnt > staleCount then
                    staleLib = lib
                    stalePath = path
                    staleCount = cnt
                end
            end
        elseif not ok then
            errs[#errs + 1] = tostring(path) .. ": " .. tostring(lib)
        end
    end
    if staleLib then
        cachedLib = staleLib
        cachedPath = stalePath
        lastLoadError = string.format(
            "stale libpockidsp (%s): supports %d patches, catalog expects %d",
            tostring(stalePath), staleCount, needPatches
        )
        return cachedLib, cachedPath
    end
    if not lastLoadError then
        lastLoadError = errs[1] or "libpockidsp not found"
    end
    return nil, nil
end

return {
    okFfi               = okFfi,
    ffi                 = ffi,
    ensureCdef          = ensureCdef,
    detectPlatform      = detectPlatform,
    allocAlignedEngine  = allocAlignedEngine,
    androidInternalDirs = androidInternalDirs,
    _extractEmbeddedLib = extractEmbeddedLib,
    _getEmbeddedInfo    = function() return embeddedPath, embeddedTag end,
    queryPatchCount     = queryPatchCount,
    queryFxCount        = queryFxCount,
    loadNativeLib       = loadNativeLib,
    getLastError        = function() return lastLoadError end,
    getLibPath          = function() return cachedPath end,
    -- Fingerprint of the loaded library build, or nil when it is not the
    -- manifest-checked library embedded in the .love (dev builds, overrides)
    getLibTag           = function()
        if cachedPath and cachedPath == embeddedPath then return embeddedTag end
        return nil
    end,
    isAvailable         = function()
        local lib = loadNativeLib()
        return lib ~= nil
    end,
}
