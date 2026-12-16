-- ============================================================================
-- src/synth/audio_thread.lua — Shim A: Dedicated love.thread + QueueableSource
--
-- Runs in an isolated LÖVE thread with LuaJIT GC paused (`collectgarbage("stop")`)
-- during the steady-state render loop. Receives the caller-owned PockiEngine*
-- address as two lossless uint32 halves from the main thread, renders float32
-- stereo blocks via pocki_render(), converts to int16 directly into pre-allocated
-- SoundData buffers via getFFIPointer(), and feeds QueueableSource.
-- ============================================================================

require("love.sound")
require("love.audio")
require("love.timer")

local ffi = require("ffi")

ffi.cdef[[
typedef struct PockiEngine PockiEngine;
void pocki_render_i16(PockiEngine *eng, int16_t *interleaved_lr, uint32_t frames);
void pocki_record_xrun(PockiEngine *eng);
]]

local ctrl = love.thread.getChannel("pocki_audio_ctrl")
local stat = love.thread.getChannel("pocki_audio_stat")

local cfg = ctrl:demand()
if type(cfg) ~= "table" or not cfg.libPath then
    stat:push({ ok = false, err = "missing config" })
    return
end

local okLib, lib = pcall(ffi.load, cfg.libPath)
if not okLib then
    stat:push({ ok = false, err = "ffi.load failed: " .. tostring(lib) })
    return
end
if ctrl:pop() == "stop" then return end

-- Reconstruct exact 64-bit/32-bit pointer losslessly from two uint32 halves
local ptrBox = ffi.new("union { void *p; uint32_t u[2]; }")
ptrBox.u[0] = cfg.u0
ptrBox.u[1] = cfg.u1
local eng = ffi.cast("PockiEngine*", ptrBox.p)

local sampleRate  = cfg.sampleRate or 44100
local blockFrames = cfg.blockFrames or 256
local bufferCount = cfg.bufferCount or 4

local okSrc, qsrc = pcall(love.audio.newQueueableSource, sampleRate, 16, 2, bufferCount)
if not okSrc or not qsrc then
    stat:push({ ok = false, err = "newQueueableSource failed: " .. tostring(qsrc) })
    return
end
if ctrl:pop() == "stop" then
    qsrc:stop()
    return
end

local sd  = love.sound.newSoundData(blockFrames, sampleRate, 16, 2)
local dst = ffi.cast("int16_t*", sd:getFFIPointer())

local function renderAndQueue()
    lib.pocki_render_i16(eng, dst, blockFrames)
    qsrc:queue(sd)
end

-- Pre-fill ring and start playback before reporting ready
for _ = 1, bufferCount do
    if ctrl:pop() == "stop" then
        qsrc:stop()
        return
    end
    renderAndQueue()
end
qsrc:play()
stat:push({ ok = true })

-- Steady-state zero-allocation audio pump: pause GC so no GC pauses cause xruns
collectgarbage("collect")
collectgarbage("stop")

local demand   = ctrl.demand
local pop      = ctrl.pop
local sleepSec = math.max(0.002, (blockFrames / sampleRate) * 0.45)

while true do
    local msg = pop(ctrl)
    if msg == "stop" then break end

    local free = qsrc:getFreeBufferCount()
    if free > 0 then
        local underrun = not qsrc:isPlaying()
        for _ = 1, free do
            renderAndQueue()
        end
        if underrun then
            lib.pocki_record_xrun(eng)
            qsrc:play()
        end
    else
        -- Timed condvar wait: wakes immediately on "stop" and cuts idle
        -- wakeups ~2.6-5.2x vs sleep(0.001) without risking ring underrun.
        if demand(ctrl, sleepSec) == "stop" then break end
    end
end

qsrc:stop()
collectgarbage("restart")
