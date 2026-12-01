-- ============================================================================
-- src/synth/backend_native.lua — Audio Engine v2 LuaJIT FFI Backend (Phase N1)
--
-- Binds the portable C99/C11 DSP core (libpockidsp.{so,dylib,dll}) via LuaJIT
-- FFI and implements the Phase N0 Synth backend contract.
--
-- Supports both Phase N1 RG35XX audio output shims:
--   • "queueable" (Shim A): love.thread + QueueableSource (safe with love.audio)
--   • "miniaudio" (Shim B): native OS RT audio callback (lowest latency; requires
--                           conf.lua t.modules.audio = false on ALSA devices)
--   • "headless"          : no audio output thread (unit tests / offline render)
-- ============================================================================

local Config  = require("src.config")
local Catalog = require("src.synth.catalog")

local clamp = Config.clamp
local math_min, math_max = math.min, math.max

local okFfi, ffi = pcall(require, "ffi")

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
void pocki_host_stop(void);
int  pocki_host_is_running(void);
int  pocki_host_poll(void);
const char *pocki_host_backend_name(void);
]]
end

local NAN = 0 / 0

local WOBBLE_SHAPES = {
    sine = 0, tri = 0, triangle = 0,
    saw = 1, ramp = 1,
    square = 2, sq = 2,
    stepped = 3, step = 3,
}

local LIVE_STUTTER = 1
local LIVE_HALF    = 2
local LIVE_LP      = 4
local LIVE_CRUSH   = 8

-- ----------------------------------------------------------------------------
-- Shared library discovery & extraction from .love to save directory
-- ----------------------------------------------------------------------------
local cachedLib, cachedPath, probeDone = nil, nil, false
local lastLoadError = nil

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

    local tag = readManifestTag(fs, arcPath) or tostring(info.size or 0)

    -- On Android with t.externalstorage = true, getSaveDirectory() lives on
    -- external storage which is mounted noexec; dlopen requires internal app
    -- storage (getAppdataDirectory()). Extract there first before falling back.
    if target:sub(1, 8) == "android-" then
        local internalDst = extractToInternalAndroid(fs, arcPath, name, tag)
        if internalDst then return internalDst end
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
    return fullDst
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

-- ----------------------------------------------------------------------------
-- NativeVoice Proxy (implements full Phase N0 Voice facade contract)
-- ----------------------------------------------------------------------------
local NativeVoice = {}
NativeVoice.__index = NativeVoice

local function eventSampleOf(facade, explicit)
    if explicit and explicit > 0 then return explicit end
    local s = facade and facade._eventSample
    return (s and s > 0) and s or 0
end

function NativeVoice:noteOff(dampTime)
    if self.released or self.dead then return end
    local at = eventSampleOf(self._facade)
    local d = dampTime or 0.0
    if self._eng and self._lib then
        self._lib.pocki_cmd_note_off(self._eng, at, self.id, d)
    end
    local curSample = self._backend and self._backend._lastSamplePos or 0
    if at > 0 and at > curSample then
        -- Scheduled future gate: keep visual mirror lit until the C note-off arrives
        local delay = (at - curSample) / Config.SAMPLE_RATE
        if not self._schedRelDelay or delay < self._schedRelDelay then
            self._schedRelDelay = delay
            self._schedDamp = d
        end
        return
    end
    self.released = true
    self.releasedAt = self.age
    if d > 0 and d < self.releaseTime then self.releaseTime = d end
    self.releaseFrom = self.env
end

function NativeVoice:damp(t)
    self:noteOff(t or 0.04)
end

function NativeVoice:resume()
    if self.dead then return end
    self._schedRelDelay = nil
    if not self.released then return end
    self.released = false
    self.releasedAt = nil
    if self._eng and self._lib then
        self._lib.pocki_cmd_voice_resume(self._eng, eventSampleOf(self._facade), self.id)
    end
end

function NativeVoice:releasedFor()
    return self.releasedAt and (self.age - self.releasedAt) or nil
end

function NativeVoice:setPitch(semis, instant)
    if not semis then return end
    self.targetSemis = semis
    if instant then self.semis = semis end
    if self._eng and self._lib then
        self._lib.pocki_cmd_voice_pitch(self._eng, eventSampleOf(self._facade), self.id, semis, 0.0, instant and 1 or 0)
    end
end

function NativeVoice:setGlideRate(rate)
    if not rate or rate <= 0 then return end
    self.glideRate = rate
    if self._eng and self._lib then
        self._lib.pocki_cmd_voice_pitch(self._eng, eventSampleOf(self._facade), self.id, NAN, rate, 0)
    end
end

function NativeVoice:setTone(bright, move)
    if bright ~= nil then self.bright = clamp(bright, 0.0, 1.0) end
    if move ~= nil then self.move = clamp(move, 0.0, 1.0) end
    if self._eng and self._lib then
        self._lib.pocki_cmd_voice_tone(
            self._eng, eventSampleOf(self._facade), self.id,
            bright ~= nil and self.bright or NAN,
            move ~= nil and self.move or NAN
        )
    end
end

function NativeVoice:setFilterTone(t)
    self:setTone(t, nil)
end

function NativeVoice:setWobble(rateHz, shape, depth, open)
    if self._eng and self._lib then
        local sh = type(shape) == "number" and shape or (WOBBLE_SHAPES[shape] or 0)
        self._lib.pocki_cmd_voice_wobble(
            self._eng, eventSampleOf(self._facade), self.id,
            rateHz or 0.0, sh, clamp(depth or 0.0, 0.0, 1.0), open and 1 or 0
        )
    end
end

function NativeVoice:update(dt)
    if self.dead then return end
    dt = dt or 0
    self.age = self.age + dt
    if self._schedRelDelay and not self.released then
        self._schedRelDelay = self._schedRelDelay - dt
        if self._schedRelDelay <= 0 then
            self._schedRelDelay = nil
            self.released = true
            self.releasedAt = self.age
            local d = self._schedDamp or 0.0
            if d > 0 and d < self.releaseTime then self.releaseTime = d end
            self.releaseFrom = self.env
        end
    end
    -- Lightweight Lua-side visual mirror for Bass trace & Pad ribbons
    self.semis = self.semis + (self.targetSemis - self.semis) * math_min(1.0, self.glideRate * dt)
    if not self.released then
        if self.env < self.sustainLvl then
            self.env = math_min(self.sustainLvl, self.env + (self.sustainLvl / math_max(0.002, self.attackSec)) * dt)
        end
    else
        self.env = self.env - (math_max(0.05, self.releaseFrom) / math_max(0.005, self.releaseTime)) * dt
        if self.env <= 0.001 then
            self.env = 0
            self.dead = true
        end
    end
end

function NativeVoice:isDead()         return self.dead end
function NativeVoice:isSounding()     return not self.dead end
function NativeVoice:isReleased()     return self.released end
function NativeVoice:isSustaining()   return (not self.dead) and (self.patch and self.patch.hasLoop == true or false) end
function NativeVoice:getPitch()       return self.semis end
function NativeVoice:getTargetPitch() return self.targetSemis end
function NativeVoice:getReleaseTime() return self.releaseTime end
function NativeVoice:envelope()       return self.env end
function NativeVoice:getLevel()       return self.env * self.vel end
function NativeVoice:getBright()      return self.bright end
function NativeVoice:getMove()        return self.move end

function NativeVoice:kill()
    if self.dead then return end
    self.dead = true
    self.released = true
    self.env = 0
    if self._eng and self._lib then
        self._lib.pocki_cmd_note_off(self._eng, 0, self.id, 0.005)
    end
end

-- ----------------------------------------------------------------------------
-- BackendNative
-- ----------------------------------------------------------------------------
local BackendNative = {
    name = "native",
    _androidInternalDirs = androidInternalDirs,
    _lib = nil,
    _libPath = nil,
    _arena = nil,
    _eng = nil,
    _telem = nil,
    _optsBuf = nil,
    _nextVoiceId = 1,
    _voices = {},
    _shimActive = "none",
    _thread = nil,
    _lastError = nil,
    _memBytes = 0,
    _lastSamplePos = 0,
    _lastActiveVoices = 0,
    _lastXruns = 0,
    _lastCmdDrops = 0,
    _lastNanResets = 0,
    _initMs = 0.0,
}

function BackendNative.getLastError()
    return BackendNative._lastError or lastLoadError
end

function BackendNative.isAvailable()
    local lib = loadNativeLib()
    return lib ~= nil
end

function BackendNative.getLibPath()
    local _, path = loadNativeLib()
    return path
end

function BackendNative:install(facade)
    facade.patches = {}
    facade.patchOrder = {}
    for i, id in ipairs(Catalog.PATCH_ORDER) do
        facade.patches[id] = Catalog.clonePatch(id)
        facade.patchOrder[i] = id
    end
    facade.drumCatalog = Catalog.cloneDrums()
    facade.KICK_SOUNDS = Catalog.KICK_SOUNDS
end

function BackendNative:_startQueueableShim(blockFrames)
    if not (love and love.thread and love.audio and love.sound) then
        self._lastError = "love.thread/audio unavailable"
        return false
    end
    local okThr, thr = pcall(love.thread.newThread, "src/synth/audio_thread.lua")
    if not okThr or not thr then
        self._lastError = "newThread failed: " .. tostring(thr)
        return false
    end

    local ctrl = love.thread.getChannel("pocki_audio_ctrl")
    local stat = love.thread.getChannel("pocki_audio_stat")
    ctrl:clear()
    stat:clear()

    local ptrBox = ffi.new("union { void *p; uint32_t u[2]; }")
    ptrBox.p = self._eng

    thr:start()
    ctrl:push({
        libPath     = self._libPath,
        u0          = tonumber(ptrBox.u[0]),
        u1          = tonumber(ptrBox.u[1]),
        sampleRate  = Config.SAMPLE_RATE,
        blockFrames = blockFrames,
        bufferCount = Config.NATIVE_BUFFER_COUNT or 4,
    })

    local res = stat:demand(3.0)
    if type(res) == "table" and res.ok then
        self._thread = thr
        self._shimActive = "queueable"
        self._lastError = nil
        return true
    end
    self._lastError = (type(res) == "table" and res.err) or thr:getError() or "audio thread start timeout"
    return false
end

function BackendNative:_startMiniaudioShim(blockFrames)
    local ok = self._lib.pocki_host_start(self._eng, Config.SAMPLE_RATE, blockFrames)
    if ok == 1 then
        self._shimActive = "miniaudio"
        self._lastError = nil
        return true
    end
    self._lastError = "pocki_host_start failed"
    return false
end

function BackendNative:shutdown()
    if self._thread then
        local ctrl = love and love.thread and love.thread.getChannel("pocki_audio_ctrl")
        if ctrl then ctrl:push("stop") end
        pcall(function() self._thread:wait() end)
        self._thread = nil
    end
    if self._lib and self._shimActive == "miniaudio" then
        pcall(function() self._lib.pocki_host_stop() end)
    end
    self._shimActive = "none"
end

function BackendNative:init(facade, opts)
    opts = opts or {}
    self:shutdown()

    local lib, path = loadNativeLib()
    if not lib then
        self._lastError = "libpockidsp not found"
        return false
    end
    self._lib = lib
    self._libPath = path

    self:install(facade)

    local sz = tonumber(lib.pocki_mem_size())
    self._memBytes = sz
    -- Allocate 16-byte aligned arena owned by LuaJIT GC
    self._arena, self._eng = allocAlignedEngine(sz)
    self._telem = ffi.new("PockiTelemetry")
    self._optsBuf = ffi.new("PockiNoteOpts")
    self._voices = {}
    self._nextVoiceId = 1

    local getTime = love and love.timer and love.timer.getTime
    local ti0 = getTime and getTime() or nil
    local ci0 = os and os.clock and os.clock() or 0
    lib.pocki_init(self._eng, Config.SAMPLE_RATE, opts.seed or 0x504F434B)
    local initSec = (ti0 and (getTime() - ti0)) or 0
    if initSec <= 0 and os and os.clock then initSec = os.clock() - ci0 end
    self._initMs = initSec * 1000.0
    self._lastNanResets = 0

    local wantShim = opts.shim or Config.NATIVE_AUDIO_SHIM or "queueable"
    local blockFrames = opts.blockFrames or Config.NATIVE_BLOCK_FRAMES or 256
    if opts.headless or wantShim == "headless" or not (love and love.timer) then
        self._shimActive = "headless"
    elseif wantShim == "miniaudio" then
        if not self:_startMiniaudioShim(blockFrames) then
            -- Fallback to Shim A if love.audio is still available
            if love and love.audio then
                self:_startQueueableShim(blockFrames)
            end
        end
    else
        if not self:_startQueueableShim(blockFrames) then
            -- Fallback to Shim B if QueueableSource unavailable
            self:_startMiniaudioShim(blockFrames)
        end
    end

    if self._shimActive == "none" then
        facade.bootWarning = "AUDIO V2 SHIM FAILED (" .. tostring(self._lastError or "unknown") .. ") - CHECK AUDIO SHIM IN MENU"
    end

    if print then
        print(string.format("[Pockimusi] native init %.1f ms", self._initMs or 0.0))
        print(string.format("[Pockimusi] native audio core ready (%s, shim=%s, arena=%d bytes)",
            tostring(path), self._shimActive, sz))
    end
    return true
end

function BackendNative:preparePatch(facade, id)
    return facade.patches[id]
end

function BackendNative:noteOn(facade, patchId, semis, vel, opts)
    if not self._eng then return nil end
    local patch = facade.patches[patchId] or Catalog.PATCH_BY_ID[patchId]
    if not patch or patch.silent then return nil end
    opts = opts or {}

    local vid = self._nextVoiceId
    self._nextVoiceId = (vid % 0x7FFFFFFE) + 1

    local trackSlot = (opts.track and opts.track.slot) or 0
    local o = self._optsBuf
    o.attack_sec   = opts.attack or -1.0
    o.release_sec  = opts.release or patch.release or -1.0
    o.glide_from   = opts.glideFrom or NAN
    o.glide_rate   = opts.glideRate or 18.0
    o.bright       = clamp(opts.bright or 0.5, 0.0, 1.0)
    o.move         = clamp(opts.move or 0.0, 0.0, 1.0)
    o.vibrato      = opts.vibrato and 1 or 0
    o.no_attack    = opts.noAttack and 1 or 0
    o.register_oct = opts.register or patch.octave or 4
    o.voice_budget = opts.voiceBudget or 0
    o.decay_mod    = opts.decay or 1.0

    local atSample = eventSampleOf(facade, opts.atSample)
    self._lib.pocki_cmd_note_on(
        self._eng, atSample, vid, trackSlot, patch.index,
        semis or 0.0, clamp(vel or 0.8, 0.0, 1.0), o
    )

    local v = setmetatable({
        id          = vid,
        patch       = patch,
        patchId     = patchId,
        trackSlot   = trackSlot,
        semis       = opts.glideFrom or (semis or 0.0),
        targetSemis = semis or 0.0,
        glideRate   = o.glide_rate,
        bright      = o.bright,
        move        = o.move,
        attackSec   = opts.attack or 0.008,
        sustainLvl  = patch.sustain or 0.60,
        releaseTime = opts.release or patch.release or 0.14,
        releaseFrom = patch.sustain or 0.60,
        vel         = clamp(vel or 0.8, 0.0, 1.0),
        env         = opts.noAttack and (patch.sustain or 0.60) or 0.0,
        age         = 0.0,
        releasedAt  = nil,
        released    = false,
        dead        = false,
        _eng        = self._eng,
        _lib        = self._lib,
        _facade     = facade,
        _backend    = self,
    }, NativeVoice)

    self._voices[#self._voices + 1] = v
    return v
end

function BackendNative:killAllVoices()
    for _, v in ipairs(self._voices) do v:kill() end
    self._voices = {}
end

function BackendNative:trigger(facade, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
    if not self._eng then return nil end
    local trackSlot = (track and track.slot) or 0
    local vel = clamp((volume or 0.8), 0.0, 1.0)
    local atSample = eventSampleOf(facade)

    local drum = Catalog.DRUM_BY_ID[soundName]
    if drum then
        self._lib.pocki_cmd_drum(
            self._eng, atSample, trackSlot, drum.index,
            pitchSemis or 0.0, vel, decayMod or 1.0, tone or 1.0
        )
        return nil
    end

    -- Pitched one-shot plucks (e.g. Harp calls Synth:trigger("harp", ...))
    local patch = Catalog.PATCH_BY_ID[soundName]
    if patch and not patch.silent then
        local v = self:noteOn(facade, soundName, pitchSemis or 0.0, vel, {
            track = track,
            glideFrom = glideFromSemis,
            attack = 0.003,
            release = (patch.release or 0.45) * (decayMod or 1.0),
            bright = tone or 0.7,
            atSample = atSample,
        })
        if v then
            -- Schedule note-off in C after a short pluck impulse (25 ms) using fresh audio clock
            local base = (atSample > 0) and atSample or (self:getSamplePos() + (Config.NATIVE_BLOCK_FRAMES or 256))
            local offAt = base + math.floor(Config.SAMPLE_RATE * 0.025)
            self._lib.pocki_cmd_note_off(self._eng, offAt, v.id, v.releaseTime)
            v._schedRelDelay = 0.025
            v._schedDamp = v.releaseTime
        end
        return v
    end
    return nil
end

function BackendNative:choke(_facade, _soundName)
    -- Hat choking is performed sample-accurately inside C CMD_DRUM
end

function BackendNative:chokeTrack(facade, track, fadeSec)
    if not self._eng then return end
    local slot = (type(track) == "table" and track.slot) or (type(track) == "number" and track) or 0
    if slot >= 1 and slot <= 4 then
        self._lib.pocki_cmd_choke_track(self._eng, eventSampleOf(facade), slot, fadeSec or 0.02)
        for _, v in ipairs(self._voices) do
            if v.trackSlot == slot and not v.released then
                v.released = true
                v.releaseTime = math_min(v.releaseTime, fadeSec or 0.02)
            end
        end
    end
end

function BackendNative:getSamplePos()
    if self._eng and self._telem then
        self._lib.pocki_read_telemetry(self._eng, self._telem)
        self._lastSamplePos = tonumber(self._telem.sample_pos)
    end
    return self._lastSamplePos or 0
end

function BackendNative:hasHardwareClock()
    return self._eng ~= nil and (self._shimActive == "miniaudio" or self._shimActive == "queueable")
end

function BackendNative:supportsSampleTimestamps()
    return self._eng ~= nil
end

function BackendNative:cancelFuture(_facade, afterSample)
    if self._eng then
        self._lib.pocki_cmd_cancel_future(self._eng, afterSample or 0)
    end
end

function BackendNative:ensureDrum() end
function BackendNative:ensureAllDrums() end
function BackendNative:noteKick() end
function BackendNative:startPregen() end
function BackendNative:stopPregen() end
function BackendNative:stepPregen() end

local FX_SLOT_BUTTONS  = { "X", "Y", "A", "B" }
local DEFAULT_FX_SLOTS = { X = "tone", Y = "drive", A = "echo", B = "space" }

function BackendNative:configureTrackFx(_facade, track)
    if not (self._eng and track and track.slot) then return end
    local fx = track.fx
    if not fx then return end
    local slots = fx.slots or DEFAULT_FX_SLOTS
    local onMap = fx.on or {}
    local pMap = fx.params or {}
    local hasEx = pcall(function() return self._lib.pocki_cmd_track_fx_ex end)
    for s = 1, 4 do
        local id = slots[FX_SLOT_BUTTONS[s]]
        local def = id and Catalog.FX_BY_ID[id]
        local fxIdx = def and def.index or 0
        local on = (id and onMap[id]) and 1 or 0
        local p0 = (id and fx[id]) or (id and Catalog.getFxParamDefault(id, 1)) or 0.5
        if hasEx then
            local extra = id and pMap[id]
            local p1 = (extra and extra[1]) or (id and Catalog.getFxParamDefault(id, 2)) or 0.5
            local c0, c1, c2 = Catalog.resolveFxCParams(id, p0, p1)
            self._lib.pocki_cmd_track_fx_ex(self._eng, track.slot, s - 1, fxIdx, on, c0, c1, c2)
        else
            self._lib.pocki_cmd_track_fx(self._eng, track.slot, s - 1, fxIdx, on, p0)
        end
    end
    if track.custom then
        self:syncCustomPatch(_facade, track.slot, track.custom)
    end
end

function BackendNative:syncCustomPatch(_facade, trackSlot, custom)
    if not (self._eng and trackSlot and custom) then return end
    if not pcall(function() return self._lib.pocki_cmd_custom_param end) then return end
    local resolved = Catalog.resolveCustomCParams(custom)
    for cIdx = 0, 12 do
        local val = resolved[cIdx] or 0.0
        self._lib.pocki_cmd_custom_param(self._eng, trackSlot, cIdx, val)
        -- Mirror to aux bus (0 -> bus 4) so muted-track/aux previews always hear live edits
        self._lib.pocki_cmd_custom_param(self._eng, 0, cIdx, val)
    end
end

function BackendNative:syncMix(_facade, state)
    if not self._eng then return end
    local mask = 0
    if state.fxBeatRepeat then mask = mask + LIVE_STUTTER end
    if state.fxHalfSpeed  then mask = mask + LIVE_HALF end
    if state.fxLowPass    then mask = mask + LIVE_LP end
    if state.fxBitcrush   then mask = mask + LIVE_CRUSH end

    local Looper = package.loaded["src.looper"]
    local beatPhase = 0.0
    if Looper and Looper.playing then
        local ppqn = Looper.PPQN or 480
        beatPhase = ((Looper.tick or 0.0) % ppqn) / ppqn
    end

    self._lib.pocki_cmd_master(
        self._eng,
        state.masterVolume or 0.85,
        state.fadeGain or 1.0,
        state.bpm or 115.0,
        state.playing and 1 or 0,
        beatPhase,
        mask
    )

    local tracks = state.tracks or {}
    for slot = 1, 4 do
        local ct = tracks[slot]
        if ct then
            self._lib.pocki_cmd_track_mix(
                self._eng, slot,
                ct.volume or 0.8,
                ct.pan or 0.0,
                ct.muted and 1 or 0,
                ct.pump or 1
            )
        end
    end
end

function BackendNative:update(facade, dt)
    facade:runScheduled()

    -- Poll miniaudio device restart flag (handles headphone reroute / suspend recovery safely)
    if self._lib and self._shimActive == "miniaudio" then
        if self._lib.pocki_host_poll() == 1 and print then
            print("[Pockimusi] miniaudio recovered from device stop/reroute")
        end
    end

    -- Advance Lua-side visual mirrors and reap finished voices
    for i = #self._voices, 1, -1 do
        local v = self._voices[i]
        v:update(dt)
        if v.dead then table.remove(self._voices, i) end
    end

    -- Pull lock-free seqlock telemetry snapshot from C core
    if self._eng and self._telem then
        self._lib.pocki_read_telemetry(self._eng, self._telem)
        local t = self._telem
        self._lastSamplePos    = tonumber(t.sample_pos)
        self._lastActiveVoices = tonumber(t.active_voices)
        self._lastXruns        = tonumber(t.xruns)
        self._lastCmdDrops     = tonumber(t.cmd_drops)
        self._lastNanResets    = tonumber(t.nan_resets)

        local holdDecay = math_max(0, (dt or 0.016) * 0.75)
        for slot = 1, 4 do
            local m = facade.meters[slot]
            local lv = tonumber(t.track_rms[slot - 1])
            local pk = tonumber(t.track_peak[slot - 1])
            m.level = clamp(lv * 1.4, 0.0, 1.0)
            m.peak  = clamp(pk, 0.0, 1.0)
            m.hold  = math_max(m.peak, math_max(0.0, (m.hold or 0) - holdDecay))
            facade.pumpNow[slot] = tonumber(t.pump_now[slot - 1])
        end
        local mm = facade.meters.master
        local ml = math_max(tonumber(t.master_rms_l), tonumber(t.master_rms_r))
        local mp = math_max(tonumber(t.master_peak_l), tonumber(t.master_peak_r))
        local gr = tonumber(t.limiter_gr) or 0.0
        mm.level = clamp(ml * 1.4, 0.0, 1.0)
        -- Tie master hot indicator to actual limiter gain reduction / brickwall ceiling
        local hotPeak = (gr > 0.025) and math_max(mp, (facade.METER_HOT or 0.9) + 0.05) or mp
        mm.peak  = clamp(hotPeak, 0.0, 1.0)
        mm.hold  = math_max(mm.peak, math_max(0.0, (mm.hold or 0) - holdDecay))
        mm.limiterGr = gr
    end
end

function BackendNative:pumpGain(facade, track)
    local slot = track and track.slot
    return (slot and facade.pumpNow[slot]) or 1.0
end

function BackendNative:panic(_facade)
    self._voices = {}
    if self._eng then
        self._lib.pocki_reset(self._eng)
    end
end

-- Direct render helper for headless tests & offline export
function BackendNative:render(outBuf, frames)
    if not self._eng then return nil end
    local buf = outBuf or ffi.new("float[?]", frames * 2)
    self._lib.pocki_render(self._eng, buf, frames)
    return buf
end

-- ----------------------------------------------------------------------------
-- On-device Worst-Case DSP Benchmark (isolated temporary engine, safe even on v1)
-- scene: "typical" (default) or "heavy" (4 heaviest patches x 6 voices + mod/space)
-- ----------------------------------------------------------------------------
function BackendNative.runBench(audioSecs, blockFrames, scene)
    local lib, path = loadNativeLib()
    if not lib then
        return {
            ok = false,
            err = "libpockidsp not found",
            libPath = nil,
        }
    end

    audioSecs   = audioSecs or 1.0
    blockFrames = blockFrames or (Config.NATIVE_BLOCK_FRAMES or 256)
    local isHeavy = (scene == "heavy")
    local sr    = Config.SAMPLE_RATE or 44100
    local getTime = love and love.timer and love.timer.getTime

    local sz = tonumber(lib.pocki_mem_size())
    local arena, eng = allocAlignedEngine(sz)

    local ti0 = getTime and getTime() or nil
    local ci0 = os and os.clock and os.clock() or 0
    lib.pocki_init(eng, sr, 42)
    local initElapsed = (ti0 and (getTime() - ti0)) or 0
    if initElapsed <= 0 and os and os.clock then initElapsed = os.clock() - ci0 end
    local initMs = initElapsed * 1000.0

    local buf = ffi.new("float[?]", blockFrames * 2)

    -- Pure idle cost (0 voices, gated FX/reverb/limiter)
    local idleBlocks = math.max(1, math.floor((0.25 * sr) / blockFrames))
    local idleSecs   = (idleBlocks * blockFrames) / sr
    local tid0 = getTime and getTime() or nil
    local cid0 = os and os.clock and os.clock() or 0
    for _ = 1, idleBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local idleElapsed = (tid0 and (getTime() - tid0)) or 0
    if idleElapsed <= 0 and os and os.clock then idleElapsed = os.clock() - cid0 end
    local idleMs = (idleElapsed / idleSecs) * 1000.0

    if isHeavy then
        lib.pocki_bench_setup_heavy(eng)
    else
        lib.pocki_bench_setup(eng)
    end

    local warmBlocks = math.max(1, math.floor((0.2 * sr) / blockFrames))
    for _ = 1, warmBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end

    local totalBlocks = math.max(1, math.floor((audioSecs * sr) / blockFrames))
    local actualSecs  = (totalBlocks * blockFrames) / sr
    local gongPeriod  = math.max(1, math.floor((1.2 * sr) / blockFrames))
    local gongOpts    = isHeavy and ffi.new("PockiNoteOpts") or nil
    if gongOpts then
        gongOpts.attack_sec = 0.01
        gongOpts.release_sec = 0.5
        gongOpts.glide_from = NAN
        gongOpts.glide_rate = 18.0
        gongOpts.bright = 0.70
        gongOpts.move = 0.65
        gongOpts.register_oct = 4
        gongOpts.decay_mod = 1.0
    end
    local gongChord = { 0.0, 4.0, 7.0, 11.0, 14.0, 19.0 }

    local t0 = getTime and getTime() or nil
    local c0 = os and os.clock and os.clock() or 0

    for b = 0, totalBlocks - 1 do
        if (b % 64) == 0 then
            lib.pocki_cmd_drum(eng, 0, 1, 1, 0.0, 0.85, 1.0, 1.0)
        end
        if isHeavy and b > 0 and (b % gongPeriod) == 0 then
            for n = 1, 6 do
                lib.pocki_cmd_note_on(eng, 0, 12 + n, 3, 31, gongChord[n], 0.45, gongOpts)
            end
        end
        lib.pocki_render(eng, buf, blockFrames)
    end
    local elapsed = (t0 and (getTime() - t0)) or 0
    if elapsed <= 0 and os and os.clock then
        elapsed = os.clock() - c0
    end

    local telem = ffi.new("PockiTelemetry")
    lib.pocki_read_telemetry(eng, telem)

    -- Silent-tail denormal & idle-gate check: release all 24 voices, drain 12s, measure 0.5s
    for vid = 1, 24 do
        lib.pocki_cmd_note_off(eng, 0, vid, 0.0)
    end
    local drainBlocks = math.max(1, math.floor((12.0 * sr) / blockFrames))
    for _ = 1, drainBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local silentBlocks = math.max(1, math.floor((0.5 * sr) / blockFrames))
    local silentSecs   = (silentBlocks * blockFrames) / sr
    local ts0 = getTime and getTime() or nil
    local cs0 = os and os.clock and os.clock() or 0
    for _ = 1, silentBlocks do
        lib.pocki_render(eng, buf, blockFrames)
    end
    local silentElapsed = (ts0 and (getTime() - ts0)) or 0
    if silentElapsed <= 0 and os and os.clock then
        silentElapsed = os.clock() - cs0
    end
    local silentPeak = 0.0
    for i = 0, blockFrames * 2 - 1 do
        local a = math.abs(buf[i])
        if a > silentPeak then silentPeak = a end
    end
    local _keep = arena[0] -- anchor GC arena until all FFI calls complete
    local _ = _keep

    local cpuPct       = (elapsed / actualSecs) * 100.0
    local renderMs     = (elapsed / actualSecs) * 1000.0
    local silentMs     = (silentElapsed / silentSecs) * 1000.0
    local silentCpuPct = (silentElapsed / silentSecs) * 100.0
    local denormalOk   = (silentMs <= renderMs * 1.25 + 5.0)
    local nanResets    = tonumber(telem.nan_resets) or 0
    local gatePct      = isHeavy and 50.0 or 35.0
    local hostName     = "none"
    if BackendNative._shimActive == "miniaudio" then
        hostName = ffi.string(lib.pocki_host_backend_name())
    elseif BackendNative._shimActive == "queueable" then
        hostName = "OpenAL Queueable"
    end

    return {
        ok           = true,
        scene        = isHeavy and "heavy" or "typical",
        gatePct      = gatePct,
        initMs       = initMs,
        idleMs       = idleMs,
        cpuPct       = cpuPct,
        renderMs     = renderMs,
        silentMs     = silentMs,
        silentCpuPct = silentCpuPct,
        silentPeak   = silentPeak,
        denormalOk   = denormalOk,
        nanResets    = nanResets,
        xRealtime    = actualSecs / math_max(1e-6, elapsed),
        audioSecs    = actualSecs,
        blockFrames  = blockFrames,
        memBytes     = sz,
        activeVoices = tonumber(telem.active_voices),
        peakL        = tonumber(telem.master_peak_l),
        peakR        = tonumber(telem.master_peak_r),
        limiterGr    = tonumber(telem.limiter_gr),
        pass         = (cpuPct < gatePct) and denormalOk and (nanResets == 0),
        libPath      = path,
        shim         = BackendNative._shimActive,
        hostBackend  = hostName,
        xruns        = BackendNative._lastXruns,
        cmdDrops     = BackendNative._lastCmdDrops,
    }
end

-- Allocate an isolated headless PockiEngine for offline rendering (Sound Check, WAV Export)
-- without disturbing any active audio shim or duplicating FFI declarations.
function BackendNative.createOfflineEngine(seed)
    local lib, path = loadNativeLib()
    if not lib then return nil, nil, nil, lastLoadError or "libpockidsp not found" end
    local sz = tonumber(lib.pocki_mem_size())
    local arena, eng = allocAlignedEngine(sz)
    lib.pocki_init(eng, Config.SAMPLE_RATE, seed or 1337)
    return lib, eng, arena, path
end

-- Allocate an isolated headless BackendNative instance wrapping its own
-- PockiEngine arena, voice pool, and telemetry struct (for Phase N5 WAV Export).
function BackendNative.newOfflineBackend(seed)
    local lib, eng, arena, pathOrErr = BackendNative.createOfflineEngine(seed)
    if not lib then return nil, pathOrErr end
    local b = setmetatable({
        name              = "native",
        _lib              = lib,
        _libPath          = pathOrErr,
        _arena            = arena,
        _eng              = eng,
        _telem            = ffi.new("PockiTelemetry"),
        _optsBuf          = ffi.new("PockiNoteOpts"),
        _nextVoiceId      = 1,
        _voices           = {},
        _shimActive       = "headless",
        _thread           = nil,
        _lastError        = nil,
        _memBytes         = tonumber(lib.pocki_mem_size()),
        _lastSamplePos    = 0,
        _lastActiveVoices = 0,
        _lastXruns        = 0,
        _lastCmdDrops     = 0,
    }, { __index = BackendNative })
    return b, pathOrErr
end

function BackendNative:getDiagnostics()
    local lib, path = loadNativeLib()
    local target = detectPlatform()
    local jitState = "N/A"
    if jit and jit.status then
        jitState = jit.status() and "ON" or "OFF"
    end
    local hostName = "inactive"
    if lib and self._shimActive == "miniaudio" then
        hostName = ffi.string(lib.pocki_host_backend_name())
    elseif self._shimActive == "queueable" then
        hostName = "OpenAL Queueable"
    elseif self._shimActive == "headless" then
        hostName = "headless"
    end
    return {
        available    = lib ~= nil,
        active       = self._eng ~= nil and self._shimActive ~= "none",
        libPath      = path,
        platform     = target,
        jitStatus    = jitState,
        shim         = self._shimActive,
        hostBackend  = hostName,
        memBytes     = lib and tonumber(lib.pocki_mem_size()) or 0,
        patchCount   = lib and queryPatchCount(lib) or 0,
        samplePos    = self._lastSamplePos,
        activeVoices = self._lastActiveVoices,
        xruns        = self._lastXruns,
        cmdDrops     = self._lastCmdDrops,
        nanResets    = self._lastNanResets,
        initMs       = self._initMs,
        lastError    = self._lastError or lastLoadError,
    }
end

return BackendNative
