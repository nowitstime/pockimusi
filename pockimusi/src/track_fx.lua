-- ============================================================================
-- src/track_fx.lua — Per-Track 4-Slot FX Rack & Custom Synth Controller
--
-- Extracted from src/looper.lua so FX slot/param & custom patch mutations live
-- cleanly alongside Synth/Catalog rather than inside the sequencer clock.
-- ============================================================================

local Synth = require("src.synth")
local Toast = require("src.toast")

local math_floor = math.floor
local math_abs   = math.abs
local math_max   = math.max
local math_min   = math.min

local TrackFx = {
    FX_BUTTON_ORDER = { "X", "Y", "A", "B" },
    FX_SLOTS        = { X = "tone", Y = "drive", A = "echo", B = "space" },
    FX_ORDER        = { "tone", "drive", "echo", "space" },
    FX_BUTTONS      = { tone = "X", drive = "Y", echo = "A", space = "B" },
}

function TrackFx.newDefaultFx()
    return {
        slots = { X = "tone", Y = "drive", A = "echo", B = "space" },
        tone = 0.5, drive = 0.5, echo = 0.4, space = 0.5,
        params = {
            tone  = { Synth.Catalog.getFxParamDefault("tone",  2) },
            drive = { Synth.Catalog.getFxParamDefault("drive", 2) },
            echo  = { Synth.Catalog.getFxParamDefault("echo",  2) },
            space = { Synth.Catalog.getFxParamDefault("space", 2) },
        },
        on = { tone = false, drive = false, echo = false, space = false },
    }
end

function TrackFx.installOn(Looper)
    Looper.FX_BUTTON_ORDER = TrackFx.FX_BUTTON_ORDER
    Looper.FX_SLOTS        = TrackFx.FX_SLOTS
    Looper.FX_ORDER        = TrackFx.FX_ORDER
    Looper.FX_BUTTONS      = TrackFx.FX_BUTTONS

    function Looper:getTrackFxId(trackIdx, btn)
        local track = self.tracks[trackIdx]
        if not track or not track.fx then return self.FX_SLOTS[btn] end
        if track.fx.slots and track.fx.slots[btn] then return track.fx.slots[btn] end
        return self.FX_SLOTS[btn]
    end

    function Looper:getTrackFilterBtn(trackIdx)
        local track = self.tracks[trackIdx]
        if not track or not track.fx then return nil end
        for _, btn in ipairs(self.FX_BUTTON_ORDER) do
            local id = self:getTrackFxId(trackIdx, btn)
            if Synth:isFilterFx(id) then return btn, id end
        end
        return nil
    end

    function Looper:setTrackFxSlot(trackIdx, btn, fxId)
        local track = self.tracks[trackIdx]
        if not track or not track.fx or not btn or not Synth.FX_BY_ID[fxId] then return false end
        track.fx.slots = track.fx.slots or { X = "tone", Y = "drive", A = "echo", B = "space" }
        local oldId = track.fx.slots[btn]
        if oldId == fxId then return true end

        for _, other in ipairs(self.FX_BUTTON_ORDER) do
            if other ~= btn and track.fx.slots[other] == fxId then
                self:showToast(Synth.FX_BY_ID[fxId].label .. " IS ALREADY ON " .. other)
                return false
            end
        end

        local wasOn = oldId and track.fx.on[oldId] or false
        if oldId then track.fx.on[oldId] = false end
        track.fx.slots[btn] = fxId
        if track.fx[fxId] == nil then
            track.fx[fxId] = Synth.Catalog.getFxParamDefault(fxId, 1)
        end
        track.fx.params = track.fx.params or {}
        if not track.fx.params[fxId] then
            track.fx.params[fxId] = { Synth.Catalog.getFxParamDefault(fxId, 2) }
        end
        track.fx.on[fxId] = wasOn
        Synth:configureTrackFx(track)
        self:showToast(string.format("TRACK %d %s: %s", trackIdx, btn, Synth.FX_BY_ID[fxId].label))
        return true
    end

    function Looper:getTrackFxParam(trackIdx, fxId, pIdx)
        local track = self.tracks[trackIdx]
        if not track or not track.fx then return Synth.Catalog.getFxParamDefault(fxId, pIdx) end
        if pIdx == 1 then
            if track.fx[fxId] ~= nil then return track.fx[fxId] end
            return Synth.Catalog.getFxParamDefault(fxId, 1)
        end
        local extra = track.fx.params and track.fx.params[fxId]
        if extra and extra[pIdx - 1] ~= nil then return extra[pIdx - 1] end
        return Synth.Catalog.getFxParamDefault(fxId, pIdx)
    end

    function Looper:adjustTrackFxParam(trackIdx, slot, pIdx, delta)
        local track = self.tracks[trackIdx]
        if not track or not slot then return end
        if self.FX_SLOTS[slot] then slot = self:getTrackFxId(trackIdx, slot) end
        pIdx = pIdx or 1
        if pIdx == 1 then
            return self:adjustTrackFx(trackIdx, slot, delta)
        end
        local fxDef = Synth.FX_BY_ID[slot]
        local pSpec = fxDef and fxDef.params and fxDef.params[pIdx]
        local step = (pSpec and pSpec.step) or 0.05
        local dir = delta >= 0 and 1 or -1
        local amtDelta = (math_abs(delta) <= 1.0 and pSpec and pSpec.step) and (dir * step) or delta
        track.fx.params = track.fx.params or {}
        track.fx.params[slot] = track.fx.params[slot] or { Synth.Catalog.getFxParamDefault(slot, 2) }
        local cur = track.fx.params[slot][pIdx - 1] or Synth.Catalog.getFxParamDefault(slot, pIdx)
        local nv = math_floor(math_max(0.0, math_min(1.0, cur + amtDelta)) * 100 + 0.5) / 100
        track.fx.params[slot][pIdx - 1] = nv
        if not track.fx.on[slot] then track.fx.on[slot] = true end
        Synth:configureTrackFx(track)
        local fxLabel = (fxDef and fxDef.label) or slot:upper()
        local pLabel = (pSpec and pSpec.label) or ("P" .. pIdx)
        self:showToast(string.format("TRACK %d %s %s: %s",
            trackIdx, fxLabel, pLabel, Synth.Catalog.formatFxParam(slot, pIdx, nv)))
    end

    function Looper:ensureTrackCustom(trackIdx)
        local track = self.tracks[trackIdx]
        if not track then return nil end
        if not track.custom then
            track.custom = Synth.Catalog.newCustomPatch()
        end
        return track.custom
    end

    function Looper:adjustTrackCustomParam(trackIdx, paramId, delta)
        local custom = self:ensureTrackCustom(trackIdx)
        local cp = Synth.Catalog.CUSTOM_PARAM_BY_ID[paramId]
        if not custom or not cp then return end
        local cur = custom[paramId]
        if cur == nil then cur = cp.default end
        local nv
        if cp.isWave then
            local n = #Synth.Catalog.CUSTOM_WAVES
            nv = (math_floor(cur + 0.5) + (delta >= 0 and 1 or -1)) % n
        else
            nv = math_floor(math_max(0.0, math_min(1.0, cur + delta * 0.05)) * 100 + 0.5) / 100
        end
        custom[paramId] = nv
        Synth:syncCustomPatch(trackIdx, custom)
        self:showToast(string.format("CUSTOM %s: %s", cp.label, Synth.Catalog.formatCustomParam(paramId, nv)))
    end

    function Looper:stepTrackCustomTemplate(trackIdx, delta)
        local custom = self:ensureTrackCustom(trackIdx)
        if not custom then return end
        local n = #Synth.Catalog.CUSTOM_TEMPLATES
        local idx = (((custom.template or 1) - 1 + (delta >= 0 and 1 or -1)) % n) + 1
        local tpl = Synth.Catalog.CUSTOM_TEMPLATES[idx]
        custom.template = idx
        for _, cp in ipairs(Synth.Catalog.CUSTOM_PARAMS) do
            custom[cp.id] = tpl.vals[cp.id] ~= nil and tpl.vals[cp.id] or cp.default
        end
        Synth:syncCustomPatch(trackIdx, custom)
        self:showToast("CUSTOM BASE: " .. tpl.label)
    end

    function Looper:toggleTrackFx(trackIdx, slot)
        local track = self.tracks[trackIdx]
        if not track or not slot then return end
        if self.FX_SLOTS[slot] then slot = self:getTrackFxId(trackIdx, slot) end
        track.fx[slot] = track.fx[slot] or 0.5
        track.fx.on[slot] = not track.fx.on[slot]
        if track.fx.on[slot] and track.fx[slot] <= 0.0 then track.fx[slot] = 0.5 end
        if track.fx.on[slot] then require("src.stats"):fxOn(slot) end
        Synth:configureTrackFx(track)
        local label = (Synth.FX_BY_ID[slot] and Synth.FX_BY_ID[slot].label) or slot:upper()
        self:showToast(string.format("TRACK %d %s: %s", trackIdx, label,
            track.fx.on[slot] and (math_floor(track.fx[slot] * 100 + 0.5) .. "%") or "OFF"))
    end

    function Looper:adjustTrackFx(trackIdx, slot, delta)
        local track = self.tracks[trackIdx]
        if not track or not slot then return end
        if self.FX_SLOTS[slot] then slot = self:getTrackFxId(trackIdx, slot) end
        local cur = track.fx[slot] or 0.5
        track.fx[slot] = math_floor(math_max(0.0, math_min(1.0, cur + delta)) * 100 + 0.5) / 100
        track.fx.on[slot] = track.fx[slot] > 0.0
        Synth:configureTrackFx(track)
        local label = (Synth.FX_BY_ID[slot] and Synth.FX_BY_ID[slot].label) or slot:upper()
        self:showToast(string.format("TRACK %d %s: %d%%", trackIdx, label, math_floor(track.fx[slot] * 100 + 0.5)))
    end
end

return TrackFx
