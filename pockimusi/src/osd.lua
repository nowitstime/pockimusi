-- ============================================================================
-- src/osd.lua — Volume / brightness pop-up state (appliance image only)
--
-- On the RG35XX Plus appliance image the volume and brightness keys belong to
-- the system daemon (pocki-powerd), not to the app. It writes each change to a
-- small file in tmpfs, named by POCKIMUSI_OSD_FILE:
--     seq=12  kind=volume|brightness  value=17  max=31  muted=0
--     output=speaker|headphones|usb   (which output the volume is for)
-- (one key=value per line). This module polls that file and keeps what the
-- pop-up (src/ui/chrome/osd.lua) shows. Without POCKIMUSI_OSD_FILE (desktop,
-- web, Android, muOS/PortMaster) it does nothing and never touches the disk.
-- ============================================================================

local rawIoOpen = io and io.open
local inotify = nil
do
    if jit and jit.os == "Linux" and (jit.arch == "arm64" or jit.arch == "x64") then
        local ok, ffi = pcall(require, "ffi")
        if ok and ffi then
            local okDef = pcall(ffi.cdef, [[
                int inotify_init1(int flags);
                int inotify_add_watch(int fd, const char *pathname, uint32_t mask);
                long read(int fd, void *buf, size_t count);
                int close(int fd);
            ]])
            if okDef then
                inotify = {
                    ffi = ffi,
                    buf = ffi.new("uint8_t[512]"),
                    -- O_NONBLOCK (0x800) | O_CLOEXEC (0x80000) on x86_64 & arm64 Linux
                    FLAGS = 0x80800,
                    -- IN_CLOSE_WRITE (0x8) | IN_MOVED_TO (0x80) | IN_CREATE (0x100)
                    MASK  = 0x188,
                }
            end
        end
    end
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
    output = "speaker", -- "speaker", "headphones" or "usb"
    shown = 0,         -- seconds since the pop-up was (re)triggered, or nil
    sincePoll = 0,
    _watchFd = nil,    -- optional Linux inotify fd watching path's parent dir
    _watchReady = false,
}

-- Parse the daemon's file. Returns a table, or nil if it is incomplete.
function Osd.parse(text)
    if type(text) ~= "string" then return nil end
    local t = {}
    for k, v in text:gmatch("(%w+)=([^\n]*)") do t[k] = v end
    local seq, value, max = tonumber(t.seq), tonumber(t.value), tonumber(t.max)
    if not (seq and value and max and max > 0) then return nil end
    if t.kind ~= "volume" and t.kind ~= "brightness" then return nil end
    local output = (t.output == "headphones" or t.output == "usb") and t.output or "speaker"
    return { seq = seq, kind = t.kind, value = value, max = max, muted = t.muted == "1", output = output }
end

local function closeWatch(self)
    if self._watchFd and inotify then
        pcall(inotify.ffi.C.close, self._watchFd)
    end
    self._watchFd = nil
    self._watchReady = false
end

local function setupWatch(self)
    closeWatch(self)
    if not (inotify and self.path and io and io.open == rawIoOpen) then return end
    local dir = self.path:match("^(.*)/[^/]+$") or "."
    local ok, fd = pcall(inotify.ffi.C.inotify_init1, inotify.FLAGS)
    if not ok or fd < 0 then return end
    local okW, wd = pcall(inotify.ffi.C.inotify_add_watch, fd, dir, inotify.MASK)
    if not okW or wd < 0 then
        pcall(inotify.ffi.C.close, fd)
        return
    end
    self._watchFd = fd
    self._watchReady = false
end

local function watchHasEvents(self)
    if not (self._watchFd and inotify) then return true end
    -- If tests mocked io.open after init(), bypass inotify so mocks see reads.
    if not (io and io.open == rawIoOpen) then return true end
    local any = false
    while true do
        local n = inotify.ffi.C.read(self._watchFd, inotify.buf, 512)
        if n <= 0 then break end
        any = true
    end
    return any
end

function Osd:init(path)
    if path == nil and os and os.getenv then path = os.getenv("POCKIMUSI_OSD_FILE") end
    self.path = (path and path ~= "") and path or nil
    self.seq = nil
    self.shown = nil
    self.sincePoll = self.POLL      -- read once straight away
    setupWatch(self)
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
    self.output = s.output or "speaker"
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
        -- Always perform the initial baseline read; thereafter, if Linux inotify
        -- is active and delivered no dir events, skip io.open/read/close entirely.
        if self._watchReady and not watchHasEvents(self) then return end
        self._watchReady = (self._watchFd ~= nil)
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
