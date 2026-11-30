#!/usr/bin/env luajit
-- ============================================================================
-- tools/measure_v1_levels.lua — Measure exact v1 (backend_love) RMS levels
-- for every (sound, phrase) in SoundCheck and emit pockimusi/src/synth/v1_levels.lua.
--
-- Runs offline under plain `luajit` using a software-mixing love.audio shim so
-- loudness matching on the Sound Check page works identically on day one.
-- ============================================================================

package.path = "pockimusi/?.lua;pockimusi/?/init.lua;" .. package.path

local ffi = require("ffi")
local math_floor = math.floor
local math_sqrt  = math.sqrt
local math_max   = math.max

local SR = 44100
local nowTime = 0.0
local activeSources = {}

-- Minimal FFI-backed SoundData + software-mixing Source mock of LÖVE 11.5
local function makeSoundData(samples, rate, bits, ch)
    ch = ch or 1
    local buf = ffi.new("int16_t[?]", samples * ch)
    return {
        _buf = buf,
        _n = samples,
        _ch = ch,
        _sr = rate or SR,
        getFFIPointer = function() return buf end,
        getSampleCount = function() return samples end,
        getSampleRate  = function() return rate or SR end,
        getChannelCount = function() return ch end,
        setSample = function(_, idx, val)
            if val > 1.0 then val = 1.0 elseif val < -1.0 then val = -1.0 end
            buf[idx] = val * 32767
        end,
        getSample = function(_, idx)
            return buf[idx] * (1.0 / 32767.0)
        end,
    }
end

local function makeSource(sd)
    local s = {
        _sd = sd,
        _playing = false,
        _looping = false,
        _vol = 1.0,
        _pitch = 1.0,
        _pos = 0.0,
    }
    function s:play()
        self._playing = true
        activeSources[self] = true
    end
    function s:stop()
        self._playing = false
        self._pos = 0.0
        activeSources[self] = nil
    end
    function s:seek(sec)
        self._pos = (sec or 0.0) * (self._sd and self._sd._sr or SR)
    end
    function s:tell()
        return self._pos / (self._sd and self._sd._sr or SR)
    end
    function s:isPlaying() return self._playing end
    function s:setVolume(v) self._vol = v or 1.0 end
    function s:getVolume() return self._vol end
    function s:setPitch(p) self._pitch = math_max(0.05, p or 1.0) end
    function s:getPitch() return self._pitch end
    function s:setLooping(b) self._looping = b and true or false end
    function s:setFilter() end
    function s:setEffect() end
    function s:setPosition() end
    function s:setRelative() end
    return s
end

local function makeRng(seed)
    local s = (seed or 1) % 2147483647
    if s == 0 then s = 1 end
    return {
        random = function(_, a, b)
            s = (s * 48271) % 2147483647
            local u = s / 2147483647.0
            if not a then return u end
            if not b then return math_floor(u * a) + 1 end
            return a + math_floor(u * (b - a + 1))
        end,
    }
end

_G.love = {
    timer = { getTime = function() return nowTime end },
    math = { setRandomSeed = math.randomseed, random = math.random, newRandomGenerator = makeRng },
    sound = { newSoundData = makeSoundData },
    audio = {
        newSource = makeSource,
        isEffectsSupported = function() return false end,
        getMaxSourceEffects = function() return 0 end,
        setEffect = function() return false end,
        setVolume = function() end,
        stop = function()
            for s in pairs(activeSources) do s:stop() end
        end,
    },
    filesystem = {
        read = function() return nil end,
        write = function() return true end,
        getSaveDirectory = function() return "/tmp" end,
    },
    system = {
        getOS = function() return "Linux" end,
    },
    keyboard = { isDown = function() return false end },
    joystick = { getJoysticks = function() return {} end },
}

local Synth      = require("src.synth")
local SoundCheck = require("src.soundcheck")

Synth:selectBackend("love")
Synth:init()
Synth:ensureAllDrums()
for _, id in ipairs(Synth.patchOrder) do
    if not Synth.patches[id].silent then
        Synth:preparePatch(id, 4)
    end
end

local dryTrack = {
    id = 1, slot = 1, volume = 0.80, pan = 0.0, muted = false, pump = 1,
    fx = {
        slots = { X = "tone", Y = "drive", A = "echo", B = "space" },
        tone = 0.5, drive = 0.5, echo = 0.4, space = 0.5,
        on = { tone = false, drive = false, echo = false, space = false },
    },
}

-- Software-mix all playing mock Sources for `nSamples` at 44.1 kHz
local INV_32767 = 1.0 / 32767.0
local mixBuf = ffi.new("float[?]", 1024)

local function renderStep(nSamples)
    for i = 0, nSamples - 1 do mixBuf[i] = 0.0 end
    local toStop = nil
    for src in pairs(activeSources) do
        local sd = src._sd
        if sd and src._playing then
            local buf = sd._buf
            local n = sd._n
            local vol = src._vol * INV_32767
            local pitch = src._pitch
            local pos = src._pos
            local looping = src._looping
            for i = 0, nSamples - 1 do
                local idx = math_floor(pos)
                if idx >= n then
                    if looping and n > 0 then
                        pos = pos % n
                        idx = math_floor(pos)
                    else
                        src._playing = false
                        toStop = toStop or {}
                        toStop[#toStop + 1] = src
                        break
                    end
                end
                mixBuf[i] = mixBuf[i] + buf[idx] * vol
                pos = pos + pitch
            end
            src._pos = pos
        end
    end
    if toStop then
        for _, s in ipairs(toStop) do activeSources[s] = nil end
    end
    local sq = 0.0
    for i = 0, nSamples - 1 do
        local v = mixBuf[i]
        if v > 1.0 then v = 1.0 elseif v < -1.0 then v = -1.0 end
        sq = sq + v * v
    end
    return sq
end

local function measurePhrase(item, phraseId)
    Synth:panic()
    love.audio.stop()
    local phrase = SoundCheck.buildPhrase(item, phraseId)
    local events = phrase.events
    local evIdx = 1
    local voices = {}
    local totalSamples = math_floor(phrase.duration * SR + 0.5)
    local stepSamples = 735 -- 1/60s control frame matching live v1
    local stepDt = stepSamples / SR
    local t = 0.0
    local done = 0
    local sumSq = 0.0

    while done < totalSamples do
        while evIdx <= #events and events[evIdx].t <= t + 1e-6 do
            local ev = events[evIdx]; evIdx = evIdx + 1
            if ev.kind == "noteOn" then
                local v = Synth:noteOn(ev.patchId, ev.semis or 0, ev.vel or 0.85, {
                    track = dryTrack,
                    bright = ev.bright or 0.55,
                    move = ev.move or 0.35,
                })
                if v then voices[ev.slot or 1] = v end
            elseif ev.kind == "noteOff" then
                local v = voices[ev.slot or 1]
                if v then v:noteOff(); voices[ev.slot or 1] = nil end
            elseif ev.kind == "pitch" then
                local v = voices[ev.slot or 1]
                if v then v:setGlideRate(ev.rate or 14); v:setPitch(ev.semis or 0, false) end
            elseif ev.kind == "tone" then
                local v = voices[ev.slot or 1]
                if v then v:setTone(ev.bright, ev.move) end
            elseif ev.kind == "drum" then
                Synth:trigger(ev.drumId, ev.semis or 0, ev.vel or 0.85,
                    ev.decay or 1.0, nil, 0.80, dryTrack, ev.tone or 0.85)
            end
        end

        local n = totalSamples - done
        if n > stepSamples then n = stepSamples end
        Synth:update(n / SR)
        sumSq = sumSq + renderStep(n)
        done = done + n
        t = t + n / SR
        nowTime = nowTime + stepDt
    end

    Synth:panic()
    love.audio.stop()
    return math_sqrt(sumSq / math_max(1, totalSamples))
end

local t0 = os.clock()
local lines = {
    "-- ============================================================================",
    "-- src/synth/v1_levels.lua — Committed v1 (backend_love) reference RMS levels",
    "-- Auto-generated by tools/measure_v1_levels.lua for Sound Check (Phase N2b).",
    "-- ============================================================================",
    "return {",
}

local totalCount = 0
for _, g in ipairs(SoundCheck.groups) do
    lines[#lines + 1] = "    -- " .. g.label
    for _, item in ipairs(g.items) do
        local phrases = SoundCheck.phrasesFor(item)
        local parts = {}
        for _, pid in ipairs(phrases) do
            local rms = measurePhrase(item, pid)
            parts[#parts + 1] = string.format("[%q] = %.5f", pid, rms)
            totalCount = totalCount + 1
        end
        lines[#lines + 1] = string.format("    [%q] = { %s },", item.id, table.concat(parts, ", "))
    end
end
lines[#lines + 1] = "}"
lines[#lines + 1] = ""

local outPath = "pockimusi/src/synth/v1_levels.lua"
local f = assert(io.open(outPath, "w"))
f:write(table.concat(lines, "\n"))
f:close()
print(string.format("Generated %s (%d sound-phrase RMS entries in %.2fs)", outPath, totalCount, os.clock() - t0))
