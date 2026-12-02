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

function V2Voice:noteOff(dampTime)
    if self.dead then return end
    local dt = (dampTime ~= nil) and math_max(0.0, dampTime) or -1.0
    local at = self._backend:_eventSample(self._facade)
    local cur = self._backend:getSamplePos()
    if at and at > cur then
        self._schedRelDelay = (at - cur) / (Config.SAMPLE_RATE or 44100)
        self._schedRelDamp = dampTime
    else
        self._schedRelDelay = nil
        if not self.released then
            self.released = true
            self.releasedAt = self.age
            self.releaseAge = 0.0
            self.releaseFrom = self.env
        end
        if dampTime ~= nil then
            self.releaseTime = math_max(0.005, dampTime)
        end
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
    if rate and rate > 0 then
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
    self._backend:_sendVoiceTone(at, self.id,
        bright ~= nil and self.bright or -1.0,
        move   ~= nil and self.move   or -1.0)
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
    self.age = self.age + dt
    if self._schedRelDelay ~= nil then
        self._schedRelDelay = self._schedRelDelay - dt
        if self._schedRelDelay <= 0.0 then
            self._schedRelDelay = nil
            if not self.released then
                self.released = true
                self.releaseAge = 0.0
            end
            if self._schedRelDamp ~= nil then
                self.releaseTime = math_max(0.005, self._schedRelDamp)
            end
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
    if not self.dead then
        self:noteOff(0.005)
        self.dead = true
        self.env = 0.0
    end
end

return V2Voice
