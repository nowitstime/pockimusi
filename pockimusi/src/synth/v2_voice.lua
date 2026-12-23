-- ============================================================================
-- src/synth/v2_voice.lua — Shared Voice Proxy & Constants for Audio Engine v2
--
-- Used by both backend_native (LuaJIT FFI) and backend_web (WASM AudioWorklet)
-- so visual glide/envelope mirroring and voice command semantics stay identical.
-- ============================================================================

local Config  = require("src.config")
local Catalog = require("src.synth.catalog")

local clamp = Config.clamp
local math_max = math.max
local NAN = 0 / 0

local V2Voice = {}
V2Voice.__index = V2Voice

V2Voice.WOBBLE_SHAPES = {
    sine = 0, tri = 0, triangle = 0,
    saw = 1, ramp = 1,
    square = 2, sq = 2,
    stepped = 3, step = 3,
}

V2Voice.LIVE_STUTTER = 1
V2Voice.LIVE_HALF    = 2
V2Voice.LIVE_LP      = 4
V2Voice.LIVE_CRUSH   = 8

-- The live-FX mask's high bits carry the beat inside the bar, so the GATE
-- pedal's 16-step pattern starts on beat 1 (bit 7 = valid, bits 4-5 = beat).
-- Older engines read only the low four bits and ignore these.
V2Voice.MASTER_BAR_VALID = 128

-- The playhead's beat phase (0..1) and the mask bits for its beat in the bar
function V2Voice.transportPhase(Looper)
    if not (Looper and Looper.playing) then return 0.0, 0 end
    local ppqn = Looper.PPQN or 480
    local tick = Looper.tick or 0.0
    local beat = math.floor(tick / ppqn) % 4
    return (tick % ppqn) / ppqn, V2Voice.MASTER_BAR_VALID + beat * 16
end

V2Voice.FX_SLOT_BUTTONS = { "X", "Y", "A", "B" }
V2Voice.DEFAULT_FX_SLOTS = { X = "tone", Y = "drive", A = "echo", B = "space" }

function V2Voice.installCatalog(facade)
    facade.patches = {}
    facade.patchOrder = {}
    for i, id in ipairs(Catalog.PATCH_ORDER) do
        facade.patches[id] = Catalog.clonePatch(id)
        facade.patchOrder[i] = id
    end
    facade.drumCatalog = Catalog.cloneDrums()
    facade.KICK_SOUNDS = Catalog.KICK_SOUNDS
end

function V2Voice.oneShotDuration(patch, opts)
    if not patch or patch.hasLoop == true then return nil end
    local rel = (opts and opts.release) or patch.release or 0.5
    local dec = (opts and opts.decay) or 1.0
    return math_max(0.8, rel * 3.0 * dec)
end

function V2Voice:_markReleased(fadeSec)
    if self.dead then return end
    if self.released then
        if fadeSec ~= nil and fadeSec > 0 then
            local want = math_max(0.005, fadeSec)
            local rem = math_max(0.0, (self.releaseTime or 0.14) - (self.releaseAge or 0.0))
            if want < rem then
                self.releaseFrom = self.env
                self.releaseAge = 0.0
                self.releaseTime = want
            end
        end
        return
    end
    self._schedRelDelay = nil
    self._schedRelDamp = nil
    self.released = true
    self.releasedAt = self.age
    self.releaseAge = 0.0
    self.releaseFrom = self.env
    if fadeSec ~= nil and fadeSec > 0 and fadeSec < (self.releaseTime or math.huge) then
        self.releaseTime = math_max(0.005, fadeSec)
    end
end

function V2Voice:noteOff(dampTime)
    if self.dead then return end
    if self.released then
        -- Already releasing: only allow an explicit shorter dampTime to tighten the fade
        if dampTime == nil or dampTime <= 0 then return end
        local want = math_max(0.005, dampTime)
        local rem = math_max(0.0, (self.releaseTime or 0.14) - (self.releaseAge or 0.0))
        if want >= rem then return end
        self:_markReleased(want)
        local at = self._backend:_eventSample(self._facade)
        self._backend:_sendNoteOff(at, self.id, want)
        return
    end
    local dt = (dampTime ~= nil) and math_max(0.0, dampTime) or -1.0
    local at = self._backend:_eventSample(self._facade)
    -- `at` and `cur` are both in the engine's own sample space (the web
    -- worklet may run at 48 kHz while Lua counts at 44.1 kHz)
    local cur, rate = self._backend:_eventClock()
    if at and at > cur then
        -- Scheduled gate: keep the visual mirror lit until the C note-off
        -- lands; a second note-off keeps the earliest, as the engine does
        local delay = (at - cur) / rate
        if self._schedRelDelay == nil or delay < self._schedRelDelay then
            self._schedRelDelay = delay
            self._schedRelDamp = dampTime
        end
    else
        self:_markReleased(dampTime)
    end
    self._backend:_sendNoteOff(at, self.id, dt)
end

function V2Voice:damp(t)
    self:noteOff(t or 0.04)
end

function V2Voice:resume()
    if self.dead then return end
    self._schedRelDelay = nil
    self.released = false
    self.releasedAt = nil
    self.releaseAge = 0.0
    self.releaseTime = self.defaultRelease or (self.patch and self.patch.release) or 0.14
    local at = self._backend:_eventSample(self._facade)
    self._backend:_sendVoiceResume(at, self.id)
end

function V2Voice:releasedFor()
    return self.released and (self.releaseAge or 0.0) or 0.0
end

function V2Voice:setPitch(semis, instant)
    if self.dead or semis == nil then return end
    self.targetSemis = semis
    if instant then self.semis = semis end
    local at = self._backend:_eventSample(self._facade)
    self._backend:_sendVoicePitch(at, self.id, semis, self.glideRate, instant and 1 or 0)
end

function V2Voice:setGlideRate(rate)
    if rate and rate > 0 and rate ~= self.glideRate then
        self.glideRate = rate
        local at = self._backend:_eventSample(self._facade)
        self._backend:_sendVoicePitch(at, self.id, self.targetSemis, rate, 0)
    end
end

function V2Voice:setTone(bright, move)
    if self.dead then return end
    if bright ~= nil then self.bright = clamp(bright, 0.0, 1.0) end
    if move   ~= nil then self.move   = clamp(move,   0.0, 1.0) end
    local at = self._backend:_eventSample(self._facade)
    -- NaN = leave that one unchanged (C and the web bridge both treat a
    -- non-finite value that way; -1 would clamp to 0)
    self._backend:_sendVoiceTone(at, self.id,
        bright ~= nil and self.bright or NAN,
        move   ~= nil and self.move   or NAN)
end

function V2Voice:setFilterTone(t)
    self:setTone(t, nil)
end

function V2Voice:setWobble(rateHz, shape, depth, open)
    if self.dead then return end
    local sh = V2Voice.WOBBLE_SHAPES[shape]
    if sh == nil then sh = (type(shape) == "number") and shape or 0 end
    local at = self._backend:_eventSample(self._facade)
    self._backend:_sendVoiceWobble(at, self.id, rateHz or 0.0, sh, depth or 0.0, open and 1 or 0)
end

function V2Voice:update(dt)
    if self.dead then return end
    dt = dt or 0
    self.age = self.age + dt
    if self._schedRelDelay ~= nil then
        self._schedRelDelay = self._schedRelDelay - dt
        if self._schedRelDelay <= 0.0 then
            self._schedRelDelay = nil
            if not self.released then
                self.released = true
                self.releasedAt = self.age
                self.releaseAge = 0.0
                self.releaseFrom = self.env
            end
            local d = self._schedRelDamp
            if d ~= nil and d > 0 and d < (self.releaseTime or math.huge) then
                self.releaseTime = math_max(0.005, d)
            end
            self._schedRelDamp = nil
        end
    end
    if self.semis ~= self.targetSemis then
        local step = 1.0 - math.exp(-dt * self.glideRate)
        self.semis = self.semis + (self.targetSemis - self.semis) * step
    end
    if self.released then
        self.releaseAge = (self.releaseAge or 0.0) + dt
        local r = math_max(0.005, self.releaseTime or 0.14)
        self.env = math_max(0.0, (self.releaseFrom or 1.0) * (1.0 - self.releaseAge / r))
        if self.releaseAge >= r + 0.05 then
            self.dead = true
        end
    elseif self.oneShotDur then
        local a = math_max(0.001, self.attackSec or self.attackTime or 0.008)
        if self.age < a then
            self.env = (self.sustainLvl or 1.0) * (self.age / a)
        else
            local rem = 1.0 - (self.age - a) / math_max(0.05, self.oneShotDur - a)
            self.env = math_max(0.0, (self.sustainLvl or 1.0) * rem)
        end
        if self.age >= self.oneShotDur then
            self.env = 0.0
            self.dead = true
        end
    else
        local a = math_max(0.001, self.attackSec or self.attackTime or 0.008)
        if self.age < a then
            self.env = (self.sustainLvl or 1.0) * (self.age / a)
        else
            self.env = self.sustainLvl or 1.0
        end
    end
end

function V2Voice:isDead()         return self.dead end
function V2Voice:isSounding()     return not self.dead end
function V2Voice:isReleased()     return self.released end
function V2Voice:isSustaining()   return (not self.dead) and (self.patch and self.patch.hasLoop == true or false) end
function V2Voice:getPitch()       return self.semis end
function V2Voice:getTargetPitch() return self.targetSemis end
function V2Voice:getReleaseTime() return self.releaseTime end
function V2Voice:envelope()       return self.env end
function V2Voice:getLevel()       return self.env * self.vel end
function V2Voice:getBright()      return self.bright end
function V2Voice:getMove()        return self.move end

function V2Voice:kill()
    if self.dead then return end
    self.dead = true
    self.released = true
    self.env = 0.0
    self._schedRelDelay = nil
    -- Immediate: sample 0, never the facade's (possibly future) event time
    self._backend:_sendNoteOff(0, self.id, 0.005)
end

return V2Voice
