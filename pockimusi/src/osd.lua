-- ============================================================================
-- src/osd.lua — Volume / brightness pop-up state (appliance image only)
--
-- On the RG35XX Plus appliance image the volume and brightness keys belong to
-- the system daemon (pocki-powerd), not to the app. It writes each change to a
-- small file in tmpfs, named by POCKIMUSI_OSD_FILE:
--     seq=12  kind=volume|brightness  value=17  max=31  muted=0
-- (one key=value per line). This module polls that file and keeps what the
-- pop-up (src/ui/chrome/osd.lua) shows. Without POCKIMUSI_OSD_FILE (desktop,
-- web, Android, muOS/PortMaster) it does nothing and never touches the disk.
-- ============================================================================

local rawIoOpen = io and io.open
local statHelper = nil -- nil = unprobed, false = unavailable, function = ready

-- Fast Linux 64-bit stat() check via LuaJIT FFI: on both aarch64 (asm-generic)
-- and x86_64, struct stat places st_ino at byte offset 8 (u64[1]) and
-- st_mtim.{tv_sec, tv_nsec} at byte offsets 88 and 96 (u64[11], u64[12]).
local function getStatHelper()
    if statHelper ~= nil then return statHelper end
    if not (jit and jit.os == "Linux" and (jit.arch == "arm64" or jit.arch == "x64")) then
        statHelper = false
        return false
    end
    local okFfi, ffi = pcall(require, "ffi")
    if not okFfi then
        statHelper = false
        return false
    end
    pcall(ffi.cdef, "int stat(const char *path, void *buf);")
    local buf = ffi.new("uint64_t[32]")
    local okCall, rc = pcall(function() return ffi.C.stat("/", buf) end)
    if okCall and rc == 0 then
        statHelper = function(path)
            if ffi.C.stat(path, buf) ~= 0 then return false end
            return true, tonumber(buf[1]), tonumber(buf[11]), tonumber(buf[12])
        end
        return statHelper
    end
    -- Older glibc (< 2.33) exports __xstat instead of stat
    local ver = (jit.arch == "x64") and 1 or 0
    pcall(ffi.cdef, "int __xstat(int ver, const char *path, void *buf);")
    local okX, rcX = pcall(function() return ffi.C.__xstat(ver, "/", buf) end)
    if okX and rcX == 0 then
        statHelper = function(path)
            if ffi.C.__xstat(ver, path, buf) ~= 0 then return false end
            return true, tonumber(buf[1]), tonumber(buf[11]), tonumber(buf[12])
        end
        return statHelper
    end
    statHelper = false
    return false
end

local Osd = {
    POLL = 0.05,       -- seconds between reads (20 Hz)
    HOLD = 1.5,        -- seconds fully shown after the last change
    FADE = 0.25,       -- seconds of fade-out after that

    path = nil,        -- the state file, or nil when the pop-up is off
    seq = nil,         -- last sequence number seen (nil until the first read)
    kind = "volume",
    value = 0,
    max = 1,
    muted = false,
    shown = 0,         -- seconds since the pop-up was (re)triggered, or nil
    sincePoll = 0,
    _lastIno = nil,
    _lastMsec = nil,
    _lastMnsec = nil,
}

-- Parse the daemon's file. Returns a table, or nil if it is incomplete.
function Osd.parse(text)
    if type(text) ~= "string" then return nil end
    local t = {}
    for k, v in text:gmatch("(%w+)=([^\n]*)") do t[k] = v end
    local seq, value, max = tonumber(t.seq), tonumber(t.value), tonumber(t.max)
    if not (seq and value and max and max > 0) then return nil end
    if t.kind ~= "volume" and t.kind ~= "brightness" then return nil end
    return { seq = seq, kind = t.kind, value = value, max = max, muted = t.muted == "1" }
end

function Osd:init(path)
    if path == nil and os and os.getenv then path = os.getenv("POCKIMUSI_OSD_FILE") end
    self.path = (path and path ~= "") and path or nil
    self.seq = nil
    self.shown = nil
    self.sincePoll = self.POLL      -- read once straight away
    self._lastIno = nil
    self._lastMsec = nil
    self._lastMnsec = nil
end

function Osd:read()
    local f = io and io.open and io.open(self.path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return Osd.parse(text)
end

-- Take a new state. The first one seen only sets the baseline, so whatever
-- the daemon wrote before the app started doesn't pop up at boot.
function Osd:apply(s)
    if not s then return end
    local first = self.seq == nil
    if s.seq == self.seq then return end
    self.seq, self.kind, self.value, self.max, self.muted = s.seq, s.kind, s.value, s.max, s.muted
    if not first then self.shown = 0 end
end

function Osd:update(dt)
    if not self.path then return end
    dt = dt or 0
    if self.shown then
        self.shown = self.shown + dt
        if self.shown > self.HOLD + self.FADE then self.shown = nil end
    end
    self.sincePoll = self.sincePoll + dt
    if self.sincePoll >= self.POLL then
        self.sincePoll = 0
        -- Fast path on Linux/LuaJIT when io.open is unmocked: stat() first and
        -- skip open/read/close + string allocation when missing or unchanged.
        local statFn = (io and io.open == rawIoOpen) and getStatHelper() or false
        if statFn then
            local ok, ino, msec, mnsec = statFn(self.path)
            if not ok then
                if self.seq == nil then self.seq = -1 end
                self._lastIno, self._lastMsec, self._lastMnsec = nil, nil, nil
                return
            end
            if ino == self._lastIno and msec == self._lastMsec and mnsec == self._lastMnsec then
                return
            end
            local s = self:read()
            if s then
                self._lastIno, self._lastMsec, self._lastMnsec = ino, msec, mnsec
            elseif self.seq == nil then
                self.seq = -1
            end
            self:apply(s)
            return
        end
        local s = self:read()
        -- No file yet: pocki-powerd writes one only on the first key, so
        -- whatever appears from now on is a change and pops up
        if not s and self.seq == nil then self.seq = -1 end
        self:apply(s)
    end
end

-- 0..1 how visible the pop-up is now (0 = not drawn)
function Osd:alpha()
    if not self.shown then return 0 end
    if self.shown <= self.HOLD then return 1 end
    return math.max(0, 1 - (self.shown - self.HOLD) / self.FADE)
end

return Osd
