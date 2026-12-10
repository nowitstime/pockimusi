-- ============================================================================
-- src/synth/backend_love.lua — v1 LÖVE / OpenAL Audio Backend (Phase N0)
--
-- Pre-rendered mono SoundData pools + sustained loop layers (voice.lua) +
-- OpenAL EFX per-track sends and direct source filters. Kept intact as the
-- universal fallback backend for bare Pockimusi.love and environments without
-- the native/WASM DSP core.
-- ============================================================================

local Config     = require("src.config")
local DrumsBank  = require("src.synth.drums_bank")
local SynthsBank = require("src.synth.synths_bank")
local Voice      = require("src.synth.voice")

local clamp      = Config.clamp
local math_sin   = math.sin
local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max

local ffi do
    local ok, mod = pcall(require, "ffi")
    ffi = ok and mod or nil
end

local BackendLove = { name = "love" }

function BackendLove.isAvailable()
    return true
end

-- ============================================================================
-- Writing samples (FFI fast path on LÖVE 11.3+, setSample fallback in tests)
-- ============================================================================
local function fillSamples(Synth, sd, n, sampleAt)
    local ptr = ffi and sd.getFFIPointer and sd:getFFIPointer()
    local out = ptr and ffi.cast("int16_t *", ptr)
    local chunk = Synth.FILL_CHUNK
    local i = 0
    while i < n do
        local stop = math_min(n, i + chunk) - 1
        if out then
            for j = i, stop do
                local s = sampleAt(j)
                if s > 1.0 then s = 1.0 elseif s < -1.0 then s = -1.0 end
                out[j] = s * 32767      -- truncates, the same as setSample
            end
        else
            for j = i, stop do
                sd:setSample(j, clamp(sampleAt(j), -1.0, 1.0))
            end
        end
        i = stop + 1
        Synth:pregenPause()
    end
end

local function createBuffer(Synth, durationSec, generatorFn)
    local sr = Config.SAMPLE_RATE
    local sampleCount = math_floor(durationSec * sr)
    local sd = love.sound.newSoundData(sampleCount, sr, 16, 1)
    Synth:fillSamples(sd, sampleCount, function(i)
        return generatorFn(i / sr, durationSec, i)
    end)
    return sd
end

local function createPool(Synth, name, soundData, poolSize, baseDuration)
    local voices = {}
    for i = 1, poolSize do
        voices[i] = love.audio.newSource(soundData, "static")
    end
    Synth.pools[name] = {
        voices = voices,
        cursor = 1,
        size = poolSize,
        baseDuration = baseDuration,
        data = soundData,
    }
end

local function growPool(Synth, name, size)
    local pool = Synth.pools[name]
    if not pool or not pool.data then return end
    for i = pool.size + 1, size do
        pool.voices[i] = love.audio.newSource(pool.data, "static")
    end
    pool.size = math_max(pool.size, size)
end

-- ============================================================================
-- Pre-generation coroutine (lazy acoustic drums + non-core patches)
-- ============================================================================
function BackendLove:ensureDrum(Synth, id)
    if Synth.drumBuilding == id then
        while Synth.drumBuilding == id and Synth.pregen do Synth:stepPregen(0) end
        return
    end
    local build = Synth.lazyDrums[id]
    if not build then return end
    Synth.lazyDrums[id] = nil
    build()
end

function BackendLove:ensureAllDrums(Synth)
    for _, id in ipairs(Synth.lazyOrder) do Synth:ensureDrum(id) end
end

function BackendLove:startPregen(Synth)
    local drums = {}
    for _, id in ipairs(Synth.lazyOrder) do
        if Synth.lazyDrums[id] then drums[#drums + 1] = id end
    end
    local queue = {}
    for _, id in ipairs(Synth.patchOrder) do
        local p = Synth.patches[id]
        if not p.built and not p.silent then queue[#queue + 1] = id end
    end
    if #queue == 0 and #drums == 0 then return end
    Synth.pregen = {
        queue = queue,
        drums = drums,
        deadline = 0.0,
        running = false,
        started = love.timer.getTime(),
        co = coroutine.create(function()
            for _, id in ipairs(drums) do
                local build = Synth.lazyDrums[id]
                if build then
                    Synth.lazyDrums[id] = nil
                    Synth.drumBuilding = id
                    build()
                    Synth.drumBuilding = nil
                end
            end
            for _, id in ipairs(queue) do Synth:preparePatch(id) end
        end),
    }
end

function BackendLove:stopPregen(Synth)
    local function building()
        if Synth.drumBuilding then return true end
        for _, p in pairs(Synth.patches) do
            if p.building then return true end
        end
        return false
    end
    while building() and Synth.pregen do Synth:stepPregen(0) end
    Synth.pregen = nil
end

local function pregenPause(Synth)
    local job = Synth.pregen
    if job and job.running and love.timer.getTime() >= job.deadline then
        coroutine.yield()
    end
end

function BackendLove:stepPregen(Synth, budget)
    local job = Synth.pregen
    if not job then return end
    job.running = budget ~= nil
    job.deadline = budget and (love.timer.getTime() + budget) or math.huge
    local ok, err = coroutine.resume(job.co)
    job.running = false
    if not ok then
        Synth.pregen = nil
        error("sound pre-generation failed: " .. tostring(err))
    end
    if coroutine.status(job.co) == "dead" then
        Synth.pregen = nil
        print(string.format("[Pockimusi] pre-generated %d drum sounds and %d patches in the background (%.1fs)",
            #job.drums, #job.queue, love.timer.getTime() - job.started))
    end
end

local function finishPregenOf(Synth, p)
    while p.building and Synth.pregen do Synth:stepPregen(0) end
end

-- ============================================================================
-- OpenAL EFX per-track effects
-- ============================================================================
local function initTrackFx(Synth)
    Synth.sourceFx = setmetatable({}, { __mode = "k" })
    Synth.sourceTone = setmetatable({}, { __mode = "k" })
    Synth.fxSupported = false
    Synth.maxSends = 0
    if love.audio.isEffectsSupported and love.audio.isEffectsSupported() then
        Synth.fxSupported = true
        Synth.maxSends = love.audio.getMaxSourceEffects and love.audio.getMaxSourceEffects() or 0
    end
end

local function fxName(_, trackSlot, fxId)
    return "trk" .. trackSlot .. "_" .. fxId
end

local function buildFxConfig(id, amt)
    amt = clamp(amt or 0.5, 0.0, 1.0)
    if id == "space" then
        return { type = "reverb", gain = 0.32, decaytime = 0.6 + amt * 3.4, density = 1.0, diffusion = 1.0 }
    elseif id == "echo" then
        return { type = "echo", delay = 0.11 + amt * 0.09, tapdelay = 0.2 + amt * 0.2,
                 feedback = 0.25 + amt * 0.5, damping = 0.4, spread = -0.8 }
    elseif id == "drive" then
        return { type = "distortion", gain = 0.2 + amt * 0.6, edge = 0.2 + amt * 0.7,
                 lowcut = 80, center = 3600, bandwidth = 3600 }
    elseif id == "punch" then
        return { type = "compressor", enable = true }
    elseif id == "chorus" then
        return { type = "chorus", waveform = "triangle", rate = 0.8 + amt * 2.4,
                 depth = 0.25 + amt * 0.65, feedback = 0.15 + amt * 0.35, delay = 0.012 }
    elseif id == "flange" then
        return { type = "flanger", waveform = "sine", rate = 0.25 + amt * 1.5,
                 depth = 0.3 + amt * 0.65, feedback = 0.2 + amt * 0.55, delay = 0.002 }
    elseif id == "ring" then
        return { type = "ringmodulator", waveform = "sine", frequency = 80 + amt * 720, highcut = 2400 }
    end
    return nil
end

function BackendLove:configureTrackFx(Synth, track)
    if not Synth.fxSupported or not track then return end
    local fx = track.fx
    if not fx then return end
    local slots = fx.slots or { X = "tone", Y = "drive", A = "echo", B = "space" }
    local seen = {}
    for _, fxId in pairs(slots) do
        if not Synth:isFilterFx(fxId) and not seen[fxId] then
            seen[fxId] = true
            local cfg = buildFxConfig(fxId, fx[fxId])
            if cfg then pcall(love.audio.setEffect, Synth:fxName(track.slot, fxId), cfg) end
        end
    end
end

local function activeFilterSlot(Synth, fx)
    if not fx or not fx.on then return nil, 0 end
    local slots = fx.slots
    if slots then
        for _, id in pairs(slots) do
            if Synth:isFilterFx(id) and fx.on[id] then return id, fx[id] or 0.5 end
        end
    elseif fx.on.tone then
        return "tone", fx.tone or 0.5
    end
    return nil, 0
end

local function applyFilter(Synth, src, track)
    if not Synth.fxSupported then return end
    local fx = track and track.fx
    local high = (Synth.sourceTone[src] or 1.0) * (1.0 - Synth.lpEnvelope * Synth.LP_DEPTH)
    local low = 1.0
    if fx and fx.on then
        local slots = fx.slots or { X = "tone", Y = "drive", A = "echo", B = "space" }
        for _, fId in pairs(slots) do
            if Synth:isFilterFx(fId) and fx.on[fId] then
                local fAmt = fx[fId] or 0.5
                if fId == "tone" then
                    high = high * math_max(0.03, 1.0 - fAmt * 0.97)
                elseif fId == "hpf" then
                    low = low * math_max(0.03, 1.0 - fAmt * 0.97)
                elseif fId == "radio" then
                    low = low * math_max(0.05, 1.0 - fAmt * 0.95)
                    high = high * math_max(0.08, 1.0 - fAmt * 0.85)
                end
            end
        end
    end
    if low < 0.999 and high < 0.999 then
        pcall(src.setFilter, src, { type = "bandpass", volume = 1.0, lowgain = math_max(0.02, low), highgain = math_max(0.02, high) })
    elseif low < 0.999 then
        pcall(src.setFilter, src, { type = "highpass", volume = 1.0, lowgain = math_max(0.02, low) })
    elseif high < 0.999 then
        pcall(src.setFilter, src, { type = "lowpass", volume = 1.0, highgain = math_max(0.02, high) })
    else
        pcall(src.setFilter, src)
    end
end

local function applyTrackFx(Synth, src, track)
    local prev = Synth.sourceFx[src]
    if prev then
        for _, name in ipairs(prev) do pcall(src.setEffect, src, name, false) end
    end
    Synth.sourceFx[src] = nil
    if not Synth.fxSupported then return end

    local fx = track and track.fx
    Synth:applyFilter(src, track)
    if not fx then return end

    local activeSlots = {}
    local slots = fx.slots or { X = "tone", Y = "drive", A = "echo", B = "space" }
    for _, id in pairs(slots) do activeSlots[id] = true end

    local applied, used = {}, 0
    for _, fxId in ipairs(Synth.FX_SEND_ORDER) do
        if activeSlots[fxId] and fx.on[fxId] and used < Synth.maxSends then
            local name = Synth:fxName(track.slot, fxId)
            local amt = fx[fxId] or 0.5
            local sendGain = (fxId == "drive" or fxId == "punch") and 1.0 or clamp(0.25 + amt * 0.75, 0.0, 1.0)
            local ok = pcall(src.setEffect, src, name, { type = "lowpass", volume = sendGain, highgain = 1.0 })
            if ok then
                table.insert(applied, name)
                used = used + 1
            end
        end
    end
    if #applied > 0 then Synth.sourceFx[src] = applied end
end

-- ============================================================================
-- Pump (sidechain, PHASE_L L3)
-- ============================================================================
function BackendLove:noteKick(Synth, track)
    local slot = track and track.slot
    if not slot then return end
    for s = 1, 4 do
        if s ~= slot then Synth.kickAge[s] = 0.0 end
    end
    Synth.lastKick = Synth.clock
end

function BackendLove:pumpGain(Synth, track)
    local slot = track and track.slot
    return slot and Synth.pumpNow[slot] or 1.0
end

local function updatePump(Synth, dt)
    local Looper = package.loaded["src.looper"]
    local tps = Looper and Looper.getTicksPerSecond and Looper:getTicksPerSecond() or 0
    local beatSec = tps > 0 and (480 / tps) or 0.5
    local fallback = (Synth.clock - Synth.lastKick) > math_max(0.5, beatSec * Synth.PUMP_FALLBACK_BEATS)
    local beatAge = (fallback and Looper and Looper.playing and tps > 0) and ((Looper.tick % 480) / tps) or nil
    for s = 1, 4 do
        Synth.kickAge[s] = Synth.kickAge[s] + dt
        local track = Looper and Looper.tracks and Looper.tracks[s]
        local lvl = track and Synth.PUMP_LEVELS[track.pump or 1]
        local g = 1.0
        if lvl and lvl.depth then
            local age, recover = Synth.kickAge[s], lvl.recover
            if fallback then
                age = beatAge
                recover = math_min(recover, beatSec * 0.9)
            end
            if age then
                local x = clamp(age / recover, 0.0, 1.0)
                g = 1.0 - lvl.depth * (1.0 - x) * (1.0 - x)
            end
        end
        Synth.pumpNow[s] = g
    end
end

-- ============================================================================
-- Lifecycle, triggers, chokes, voices & meters
-- ============================================================================
function BackendLove:init(Synth)
    local rng = love.math.newRandomGenerator(1337)
    local function whiteNoise()
        return rng:random() * 2.0 - 1.0
    end
    Synth.whiteNoise = whiteNoise

    local t0 = love.timer.getTime()
    DrumsBank.build(Synth, whiteNoise)
    local t1 = love.timer.getTime()
    SynthsBank.build(Synth)
    local t2 = love.timer.getTime()
    Synth:initTrackFx()
    Synth.bootTimes = { drums = t1 - t0, patches = t2 - t1, total = t2 - t0 }
    print(string.format("[Pockimusi] sound generation: drums %.2fs, patches %.2fs, total %.2fs",
        t1 - t0, t2 - t1, t2 - t0))
end

function BackendLove:panic(Synth)
    Synth:killAllVoices()
    for _, pool in pairs(Synth.pools) do
        for _, src in ipairs(pool.voices) do src:stop() end
    end
    for _, pool in pairs(Synth.loopPools) do
        for _, src in ipairs(pool.sources) do src:stop() end
        pool.inUse = {}
    end
    for _, v in ipairs(Synth.activeVoices) do v.evicted = true end
    Synth.activeVoices = {}
    Synth.scheduled = {}
    if love.audio.stop then love.audio.stop() end

    if Synth.fxSupported then
        for src, names in pairs(Synth.sourceFx) do
            for _, name in ipairs(names) do pcall(src.setEffect, src, name, false) end
        end
        Synth.sourceFx = setmetatable({}, { __mode = "k" })
        Synth.sourceTone = setmetatable({}, { __mode = "k" })
        local Looper = package.loaded["src.looper"]
        for slot = 1, 4 do
            for _, name in ipairs(Synth.FX_SEND_ORDER) do
                pcall(love.audio.setEffect, Synth:fxName(slot, name), false)
            end
            local track = Looper and Looper.tracks and Looper.tracks[slot]
            if track then Synth:configureTrackFx(track) end
        end
    end
end

function BackendLove:choke(Synth, soundName)
    local group = Synth.CHOKE_GROUP[soundName]
    if not group then return end
    for i = 1, #Synth.activeVoices do
        local v = Synth.activeVoices[i]
        if v.soundName ~= soundName and Synth.CHOKEABLE[v.soundName] and Synth.CHOKE_GROUP[v.soundName] == group then
            v.maxLife = math_min(v.maxLife, v.elapsed + 0.03)
        end
    end
end

function BackendLove:chokeTrack(Synth, track, fadeSec)
    fadeSec = fadeSec or 0.02
    for _, v in ipairs(Synth.activeVoices) do
        if v.track == track then
            v.maxLife = math_min(v.maxLife, v.elapsed + fadeSec)
        end
    end
    for _, v in ipairs(Synth.sustainVoices) do
        if v.track == track and v.alive then
            v:damp(fadeSec)
        end
    end
end

local function triggerPool(Synth, poolName, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
    local pool = Synth.pools[poolName]
    local src = pool.voices[pool.cursor]
    pool.cursor = (pool.cursor % pool.size) + 1

    pitchSemis = pitchSemis or 0
    volume = volume or 0.85
    decayMod = decayMod or 1.0
    local trkVol = trackVolume or 1.0

    local fxPitchOffset = Synth.fxHalfSpeed and -7.0 or 0.0
    if Synth.fxBitcrush then
        pitchSemis = math_floor(pitchSemis * 0.5) * 2.0 + 0.35
        volume = math_min(1.0, volume * 1.15)
    end

    if track and track.fx and track.fx.on and track.fx.on.drive and not Synth.fxSupported then
        volume = math_min(1.0, volume * (1.0 + (track.fx.drive or 0.5) * 0.5))
    end

    local effectiveVolume = clamp(volume * trkVol * Synth.masterVolume * Synth.fadeGain * Synth.duckEnvelope * Synth:pumpGain(track), 0.0, 1.0)
    local startSemis = glideFromSemis or pitchSemis
    local pitchRatio = clamp(2.0 ^ ((startSemis + fxPitchOffset) / 12.0), 0.125, 8.0)

    for i = #Synth.activeVoices, 1, -1 do
        if Synth.activeVoices[i].source == src then
            Synth.activeVoices[i].evicted = true
            table.remove(Synth.activeVoices, i)
        end
    end

    src:stop()
    Synth.sourceTone[src] = (tone and tone < 0.999) and tone or nil
    Synth:applyTrackFx(src, track)
    src:setPitch(pitchRatio)
    src:setVolume(effectiveVolume)
    src:play()

    local voiceRecord = {
        source = src,
        soundName = soundName,
        elapsed = 0.0,
        maxLife = pool.baseDuration * clamp(decayMod, 0.15, 2.5),
        baseVolume = clamp(volume, 0.05, 1.0),
        trackVolume = trkVol,
        track = track,
        targetSemis = pitchSemis,
        currentSemis = startSemis,
        hasGlide = (glideFromSemis ~= nil and glideFromSemis ~= pitchSemis),
        vibrato = false,
    }
    table.insert(Synth.activeVoices, voiceRecord)
    return voiceRecord
end

function BackendLove:trigger(Synth, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
    if Synth.lazyDrums[soundName] or Synth.drumBuilding == soundName then Synth:ensureDrum(soundName) end
    local variants = Synth.VARIANTS[soundName]
    if variants then
        local n = (Synth.variantTurn[soundName] or 0) % #variants + 1
        Synth.variantTurn[soundName] = n
        local name = variants[n]
        if Synth.pools[name] then
            if Synth.KICK_SOUNDS[soundName] then Synth:noteKick(track) end
            Synth:choke(soundName)
            return Synth:triggerPool(name, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
        end
    end
    local pool = Synth.pools[soundName]
    if not pool then return nil end
    Synth:choke(soundName)
    if Synth.KICK_SOUNDS[soundName] then Synth:noteKick(track) end
    return Synth:triggerPool(soundName, soundName, pitchSemis, volume, decayMod, glideFromSemis, trackVolume, track, tone)
end

function BackendLove:preparePatch(Synth, id, voices)
    return self._voicePreparePatch(Synth, id, voices)
end

function BackendLove:noteOn(Synth, patchId, semis, vel, opts)
    return self._voiceNoteOn(Synth, patchId, semis, vel, opts)
end

function BackendLove:killAllVoices(Synth)
    return self._voiceKillAll(Synth)
end

local function updateMeters(Synth, dt)
    local power, total = { 0.0, 0.0, 0.0, 0.0 }, 0.0
    local common = Synth.masterVolume * Synth.fadeGain * Synth.duckEnvelope
    for i = 1, #Synth.activeVoices do
        local v = Synth.activeVoices[i]
        local left = 1.0 - v.elapsed / v.maxLife
        local g = v.baseVolume * (v.trackVolume or 1.0) * common * left * left
        local slot = v.track and v.track.slot
        if slot and power[slot] then power[slot] = power[slot] + g * g end
        total = total + g * g
    end
    for i = 1, #Synth.sustainVoices do
        local v = Synth.sustainVoices[i]
        if v.alive and v.loopSrc then
            local g = v:envelope() * v.vel * v.trackVolume * common
            local p = g * g * (1.0 + (v.brightSrc and v.brightNow * v.brightNow or 0.0))
            local slot = v.track and v.track.slot
            if slot and power[slot] then power[slot] = power[slot] + p end
            total = total + p
        end
    end

    local function move(m, now)
        m.level = math_max(now, m.level - dt * Synth.METER_FALL)
        if now >= m.peak then
            m.peak, m.hold = now, Synth.METER_HOLD
        else
            m.hold = m.hold - dt
            if m.hold <= 0.0 then m.peak = math_max(m.level, m.peak - dt * Synth.METER_FALL) end
        end
    end
    for slot = 1, 4 do move(Synth.meters[slot], math_min(1.5, math.sqrt(power[slot]))) end
    move(Synth.meters.master, math_min(1.5, math.sqrt(total)))
end

function BackendLove:update(Synth, dt)
    Synth:updatePump(dt)
    Synth:updateVoices(dt)
    Synth:runScheduled()

    if Synth.fxSupported then
        local lp = Synth.lpEnvelope
        if Synth.fxLowPass then
            lp = clamp(lp + dt * Synth.LP_CLOSE, 0.0, 1.0)
        else
            lp = clamp(lp - dt * Synth.LP_OPEN, 0.0, 1.0)
        end
        if lp ~= Synth.lpEnvelope then
            Synth.lpEnvelope = lp
            for i = 1, #Synth.activeVoices do
                local v = Synth.activeVoices[i]
                Synth:applyFilter(v.source, v.track)
            end
            for i = 1, #Synth.sustainVoices do
                local v = Synth.sustainVoices[i]
                if v.loopSrc then Synth:applyFilter(v.loopSrc, v.track) end
                if v.brightSrc then Synth:applyFilter(v.brightSrc, v.track) end
            end
        end
    elseif Synth.fxLowPass then
        Synth.duckEnvelope = clamp(Synth.duckEnvelope - dt * 4.5, 0.22, 1.0)
    else
        Synth.duckEnvelope = clamp(Synth.duckEnvelope + dt * 3.2, 0.22, 1.0)
    end

    local fxPitchOffset = Synth.fxHalfSpeed and -7.0 or 0.0

    for i = #Synth.activeVoices, 1, -1 do
        local v = Synth.activeVoices[i]
        v.elapsed = v.elapsed + dt

        if not v.source:isPlaying() or v.elapsed >= v.maxLife then
            v.source:stop()
            table.remove(Synth.activeVoices, i)
        else
            if v.hasGlide then
                local diff = v.targetSemis - v.currentSemis
                v.currentSemis = v.currentSemis + diff * math_min(1.0, dt * (v.glideRate or 18.0))
            end
            local vibOffset = v.vibrato and (math_sin(v.elapsed * 38.0) * 0.35) or 0.0
            local pitchRatio = clamp(2.0 ^ ((v.currentSemis + vibOffset + fxPitchOffset) / 12.0), 0.125, 8.0)
            v.source:setPitch(pitchRatio)

            local remaining = v.maxLife - v.elapsed
            local fade = (remaining < 0.04) and (remaining / 0.04) or 1.0
            v.source:setVolume(clamp(v.baseVolume * (v.trackVolume or 1.0) * Synth.masterVolume * Synth.fadeGain * fade * Synth.duckEnvelope
                * Synth:pumpGain(v.track), 0.0, 1.0))
        end
    end

    Synth:updateMeters(dt)

    if Synth.pregen then Synth:stepPregen(Synth.PREGEN_BUDGET) end
end

-- No-op on v1: v1 reads Synth.masterVolume / track.volume directly each frame
function BackendLove:syncMix() end

-- Bind v1 state and helper methods onto the Synth facade
function BackendLove:install(Synth)
    Synth.pools = {}
    Synth.activeVoices = {}
    Synth.loopPools = {}
    Synth.sustainVoices = {}
    Synth.VARIANTS = {}
    Synth.variantTurn = {}
    Synth.lazyDrums = {}
    Synth.lazyOrder = {}
    Synth.sourceTone = setmetatable({}, { __mode = "k" })
    Synth.sourceFx = setmetatable({}, { __mode = "k" })
    Synth.fxSupported = false
    Synth.maxSends = 0
    Synth.duckEnvelope = 1.0
    Synth.lpEnvelope = 0.0
    Synth.kickAge = { math.huge, math.huge, math.huge, math.huge }
    Synth.lastKick = -math.huge

    Synth.FILL_CHUNK = 512
    Synth.PREGEN_BUDGET = 0.002
    Synth.LP_DEPTH = 0.96
    Synth.LP_CLOSE = 4.5
    Synth.LP_OPEN = 3.2
    Synth.METER_FALL = 2.5
    Synth.METER_HOLD = 0.8

    -- Install Voice helpers, preserving the facade's preparePatch/noteOn/killAllVoices
    local facadePrepare = Synth.preparePatch
    local facadeNoteOn = Synth.noteOn
    local facadeKillAll = Synth.killAllVoices
    Voice.install(Synth)
    self._voicePreparePatch = Synth.preparePatch
    self._voiceNoteOn = Synth.noteOn
    self._voiceKillAll = Synth.killAllVoices
    Synth.preparePatch = facadePrepare
    Synth.noteOn = facadeNoteOn
    Synth.killAllVoices = facadeKillAll

    Synth.fillSamples = fillSamples
    Synth.createBuffer = createBuffer
    Synth.createPool = createPool
    Synth.growPool = growPool
    Synth.pregenPause = pregenPause
    Synth.finishPregenOf = finishPregenOf
    Synth.initTrackFx = initTrackFx
    Synth.fxName = fxName
    Synth.applyFilter = applyFilter
    Synth.applyTrackFx = applyTrackFx
    Synth.updatePump = updatePump
    Synth.triggerPool = triggerPool
    Synth.updateMeters = updateMeters
end

local V1_FACADE_KEYS = {
    "pools", "activeVoices", "loopPools", "sustainVoices", "VARIANTS", "variantTurn",
    "lazyDrums", "lazyOrder", "sourceTone", "sourceFx", "fxSupported", "maxSends",
    "duckEnvelope", "lpEnvelope", "kickAge", "lastKick",
    "FILL_CHUNK", "PREGEN_BUDGET", "LP_DEPTH", "LP_CLOSE", "LP_OPEN", "METER_FALL", "METER_HOLD",
    "fillSamples", "createBuffer", "createPool", "growPool", "pregenPause", "finishPregenOf",
    "initTrackFx", "fxName", "applyFilter", "applyTrackFx", "updatePump", "triggerPool", "updateMeters",
}

function BackendLove:uninstall(Synth)
    for _, k in ipairs(V1_FACADE_KEYS) do
        Synth[k] = nil
    end
end

return BackendLove
