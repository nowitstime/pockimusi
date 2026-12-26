-- The drum pads' button thread: src/fastpads.lua and native/src/fast_keys.c.
-- The app side runs against a stand-in library; the thread itself runs for
-- real, fed button events through a pipe.
local H = require("helpers")

local INDEX = { B = 0, A = 1, Y = 2, X = 3 }

-- A stand-in for the library: `played[pad]` = the thread sounded that press
local function fakeLib()
    local lib = { played = {}, taps = {}, arms = {}, forgets = 0, running = 1 }
    lib.pocki_keys_running = function() return lib.running end
    lib.pocki_keys_arm = function(others, hits)
        lib.arms[#lib.arms + 1] = hits and { others = others, vel = hits[0].vel, drum = hits[0].drum,
                                             semis = hits[0].semis, track = hits[0].track } or false
    end
    lib.pocki_keys_take = function(i)
        local p = lib.played[i]; lib.played[i] = nil
        return p and 1 or 0
    end
    lib.pocki_keys_take_tap = function(i)
        local p = lib.taps[i]; lib.taps[i] = nil
        return p and 1 or 0
    end
    lib.pocki_keys_forget = function() lib.forgets = lib.forgets + 1 end
    lib.last = function() return lib.arms[#lib.arms] end
    return lib
end

local function haveFfi() return pcall(require, "ffi") end

local function boot()
    local M = H.loadMain()
    require("src.synth.native_loader").loadNativeLib()    -- declares PockiPadHit
    H.play(0.1)
    local FP = require("src.fastpads")
    local lib = fakeLib()
    FP:attach(lib)
    FP._eng = M.Synth.backend._eng
    local hits = {}
    local orig = M.Synth.trigger
    M.Synth.trigger = function(self, name, ...)
        hits[#hits + 1] = name
        return orig(self, name, ...)
    end
    H.play(0.02)
    return M, lib, hits, M.Looper.tracks[1]
end

-- ---------------------------------------------------------------------------
-- The real thread, on a pipe
-- ---------------------------------------------------------------------------
local CODES = { 544, 545, 546, 547, 304, 305, 308, 307, 310, 311, 312, 313, 314, 315 }
local UP, B, A, L1 = 544, 304, 305, 310

local function withThread(fn)
    local ffi = require("ffi")
    if ffi.os ~= "Linux" then return end
    local lib = require("src.synth.native_loader").loadNativeLib()
    if not lib then
        if os.getenv("POCKIDSP_REQUIRED") == "1" then error("native library required") end
        return
    end
    pcall(ffi.cdef, [[
        typedef struct { long sec, usec; uint16_t type, code; int32_t value; } PkTestEvent;
        int pipe(int fds[2]); long write(int fd, const void *p, size_t n); int close(int fd); int usleep(unsigned us);
    ]])
    local arena, eng = require("src.synth.native_loader").allocAlignedEngine(tonumber(lib.pocki_mem_size()))
    lib.pocki_init(eng, 44100, 1)
    local fds = ffi.new("int[2]")
    H.eq(ffi.C.pipe(fds), 0)
    H.eq(lib.pocki_keys_start_fd(eng, fds[0], ffi.new("uint16_t[14]", CODES)), 1, "the thread starts")
    local n1, n2 = ffi.new("uint32_t[1]"), ffi.new("uint32_t[1]")
    local T = { lib = lib, eng = eng, ffi = ffi }
    function T.stats()
        lib.pocki_keys_stats(n1, n2, nil)
        return n1[0], n2[0]
    end
    -- Press or let go, and give the thread time to see it
    function T.key(code, value)
        local ev = ffi.new("PkTestEvent", { type = 1, code = code, value = value })
        ffi.C.write(fds[1], ev, ffi.sizeof(ev))
        ffi.C.usleep(20000)
    end
    function T.arm(others)
        local h = ffi.new("PockiPadHit[4]")
        for i = 0, 3 do h[i].vel, h[i].decay, h[i].tone, h[i].drum, h[i].track = 0.9, 1, 1, 1, 1 end
        lib.pocki_keys_arm(others, h)
    end
    function T.voices()
        local buf, t = ffi.new("float[512]"), ffi.new("PockiTelemetry")
        lib.pocki_render(eng, buf, 256)
        lib.pocki_read_telemetry(eng, t)
        return t.active_voices
    end
    local ok, err = pcall(fn, T)
    lib.pocki_keys_stop()
    ffi.C.close(fds[1])
    local _ = arena
    if not ok then error(err, 0) end
end

local tests = {
    { "fast pads: a press the thread played is recorded and shown, but not played again", function()
        local M, lib, hits, track = boot()
        lib.played[INDEX.B] = true
        M.Input.recLatched = true
        H.play(0.05, { "B" })
        H.eq(#hits, 0, "no second sound")
        H.truthy(track.state.padFlash.B > 0, "the pad lights up")
        H.eq(#track.events, 1, "recorded once")
        H.eq(track.events[1].sounded, nil, "the recording plays normally")
    end },

    { "fast pads: a press the thread left alone plays from Lua, once", function()
        local _, _, hits = boot()
        H.play(0.05, { "B" })
        H.eq(#hits, 1)
    end },

    { "fast pads: a tap shorter than a frame still counts as a hit", function()
        local _, lib, hits, track = boot()
        lib.taps[INDEX.A] = true
        H.play(0.02)
        H.eq(#hits, 0, "already heard")
        H.truthy(track.state.padFlash.A > 0, "seen by the app")
    end },

    { "fast pads: armed with the pad's own tune, level and the D-pad's accent", function()
        local M, lib, _, track = boot()
        track.state.padTune.B, track.state.padLevel.B = 5, 0.5
        H.play(0.05, { "UP" })
        local found
        for _, a in ipairs(lib.arms) do if a and a.others == 1 then found = a end end
        H.truthy(found, "armed for UP held")
        H.near(found.vel, 0.5, "accent x level", 1e-6)
        H.eq(found.semis, 5)
        H.eq(found.track, 1)
        H.eq(found.drum, require("src.synth.catalog").DRUM_BY_ID[M.Instruments:getDefinition("drums"):getPadSound(track.state, "B").id].index)
    end },

    { "fast pads: flams, ratchets, note repeat, pages and other instruments stay with Lua", function()
        local M, lib = boot()
        H.truthy(lib.last(), "armed on the plain kit")
        for _, held in ipairs({ "LEFT", "RIGHT", "L1", "SELECT" }) do
            H.keys[H.KEY[held]] = true
            H.play(0.3)                         -- SELECT opens its page after 0.18 s
            H.eq(lib.last(), false, held .. " held: not armed")
            H.keys[H.KEY[held]] = false
            H.play(0.7)
        end
        M.Instruments:swapTrackInstrument(1, "hands")
        H.play(0.05)
        H.eq(lib.last(), false, "Hand Drums: not armed")
        local before = lib.forgets
        M.Looper.activeTrack = 2
        H.play(0.05)
        H.eq(lib.last(), false, "another track: not armed")
        H.truthy(lib.forgets > before, "and old presses are dropped")
    end },

    { "fast pads: when the thread ends, every press is Lua's again", function()
        local _, lib, hits = boot()
        lib.running = 0
        H.play(0.02)
        H.eq(require("src.fastpads").lib, nil)
        lib.played[INDEX.B] = true
        H.play(0.05, { "B" })
        H.eq(#hits, 1)
    end },

    { "button thread: plays an armed pad once, whoever sees the press first", function()
        withThread(function(T)
            T.arm(0)
            T.key(B, 1)
            H.eq(T.voices(), 1, "sounding")
            H.eq(T.lib.pocki_keys_take(0), 1, "Lua is told")
            T.key(B, 0)
            -- Lua first
            H.eq(T.lib.pocki_keys_take(0), 0, "Lua plays it")
            T.key(B, 1)
            H.eq((T.stats()), 1, "so the thread doesn't")
            T.key(B, 0)
            T.key(B, 1)
            H.eq((T.stats()), 2, "the next press is the thread's again")
        end)
    end },

    { "button thread: other buttons held than Lua assumed, or nothing armed: Lua plays", function()
        withThread(function(T)
            T.key(B, 1)
            H.eq(T.lib.pocki_keys_take(0), 0, "not armed")
            T.key(B, 0)
            T.arm(0)
            T.key(L1, 1)
            T.key(A, 1)
            H.eq(T.lib.pocki_keys_take(1), 0, "L1 is held")
            T.key(A, 0); T.key(L1, 0)
            T.key(UP, 1)
            T.arm(1)
            T.key(A, 1)
            H.eq(T.lib.pocki_keys_take(1), 1, "UP was expected")
            local played, declined = T.stats()
            H.eq(played, 1); H.eq(declined, 2)
        end)
    end },

    { "button thread: short taps are reported once, and forgotten presses not at all", function()
        withThread(function(T)
            T.arm(0)
            T.key(B, 1); T.key(B, 0)
            H.eq(T.lib.pocki_keys_take_tap(0), 1)
            H.eq(T.lib.pocki_keys_take_tap(0), 0)
            T.key(B, 1); T.key(B, 0)
            T.lib.pocki_keys_forget()
            H.eq(T.lib.pocki_keys_take_tap(0), 0)
            -- a claim left over from a press the thread never saw goes at the next release
            T.lib.pocki_keys_take(0)
            T.key(B, 0)
            T.key(B, 1)
            H.eq(T.lib.pocki_keys_take(0), 1, "plays again")
        end)
    end },

    { "button thread: ends when its file closes, and can be stopped and started", function()
        for _ = 1, 3 do
            withThread(function(T)
                H.eq(T.lib.pocki_keys_running(), 1)
                T.lib.pocki_keys_stop()
                H.eq(T.lib.pocki_keys_running(), 0)
                T.lib.pocki_keys_stop()
            end)
        end
    end },
}

-- Without LuaJIT there is no library, and no thread to test
return haveFfi() and tests or {}
