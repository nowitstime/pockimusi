-- Audio engine v2 foundation (Phase N0): backend-agnostic Synth facade,
-- shared Catalog, pluggable backend seam, Voice methods, and leak guard.
local H = require("helpers")

local function step(S, seconds, fps)
    fps = fps or 60
    for _ = 1, math.floor(seconds * fps + 0.5) do
        H.time = H.time + 1 / fps
        S:update(1 / fps)
    end
end

return {
    -- ------------------------------------------------------------------
    -- Shared Catalog integrity (34 patches, 40 drums, 10 FX)
    -- ------------------------------------------------------------------
    { "Catalog defines canonical indexed patches, drums, FX, and stays immutable", function()
        local M = H.fresh({ realSynth = true })
        local S = M.Synth
        local C = S.Catalog
        S:init()

        H.eq(#C.PATCHES, 43, "43 pitched patches (42 factory + 1 CUSTOM)")
        H.eq(#S.patchOrder, #C.PATCH_ORDER, "Synth.patchOrder matches Catalog")
        local seenIdx = {}
        for i, p in ipairs(C.PATCHES) do
            H.truthy(p.index >= 1 and p.index <= #C.PATCHES and not seenIdx[p.index],
                p.id .. " unique valid C preset index " .. tostring(p.index))
            seenIdx[p.index] = p.id
            H.eq(S.patchOrder[i], p.id, "order " .. i)
            H.eq(S.patches[p.id].index, p.index, p.id .. " index copied")
            H.eq(p.gen, nil, "Catalog patch stays free of v1 generators")
            H.eq(p.loop, nil, "Catalog patch stays free of v1 loop pool names")
            H.truthy(p.label and p.full and p.group, p.id .. " named")
        end

        H.eq(#C.DRUMS, 40, "40 drum sounds")
        H.eq(#S.drumCatalog, #C.DRUMS, "Synth.drumCatalog matches Catalog")
        for i, d in ipairs(C.DRUMS) do
            H.eq(d.index, i, d.id .. " contiguous drum index")
            H.eq(S.drumCatalog[i].id, d.id, "drum order " .. i)
            H.eq(d.sd, nil, "Catalog drum stays free of v1 SoundData")
            H.truthy(d.full:find(string.format("^%02d%%. ", i)), d.id .. " numbered " .. d.full)
            H.eq(S.KICK_SOUNDS[d.id] == true, C.KICK_SOUNDS[d.id] == true, d.id .. " kick flag")
        end

        H.eq(#C.FX_CATALOG, 16, "16 per-track FX")
        local filters, sends = 0, 0
        for i, fx in ipairs(C.FX_CATALOG) do
            H.eq(fx.index, i, fx.id .. " fx index")
            if S:isFilterFx(fx.id) then filters = filters + 1 else sends = sends + 1 end
        end
        H.eq(filters, 3, "3 filter FX")
        H.eq(sends, #C.FX_SEND_ORDER, "13 send FX")
    end },

    -- ------------------------------------------------------------------
    -- Pluggable backend seam & diffed syncState
    -- ------------------------------------------------------------------
    { "Synth selects backend_love by default and dispatches cleanly to a custom backend", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        H.eq(S.backendName, "love", "auto falls back to love without native/web lib")

        local log = {}
        local function rec(name, ...)
            log[#log + 1] = { name = name, args = { ... } }
        end
        local mock = {
            name = "mock_v2",
            init = function(_, synth) rec("init"); synth.patches = {} end,
            update = function(_, synth, dt) rec("update", dt); synth:runScheduled() end,
            panic = function() rec("panic") end,
            preparePatch = function(_, _, id, voices) rec("preparePatch", id, voices) end,
            noteOn = function(_, _, id, semis, vel) rec("noteOn", id, semis, vel); return { id = id } end,
            killAllVoices = function() rec("killAllVoices") end,
            trigger = function(_, _, snd, semis, vel) rec("trigger", snd, semis, vel); return { snd = snd } end,
            choke = function(_, _, snd) rec("choke", snd) end,
            chokeTrack = function(_, _, trk, fade) rec("chokeTrack", trk.slot, fade) end,
            configureTrackFx = function(_, _, trk) rec("configureTrackFx", trk.slot) end,
            noteKick = function(_, _, trk) rec("noteKick", trk.slot) end,
            syncMix = function(_, _, snap) rec("syncMix", snap.masterVolume, snap.fadeGain, snap.fxLowPass, snap.tracks[1].volume) end,
        }

        H.eq(S:setBackend(mock), "mock_v2", "backend installed")
        H.eq(S.backendName, "mock_v2", "backendName updated")

        S:init()
        S:preparePatch("bass_saw", 6)
        S:noteOn("bass_saw", 0, 0.9)
        S:trigger("kick_808", 0, 0.8)
        S:choke("hat_closed")
        S:chokeTrack(L.tracks[1], 0.02)
        S:configureTrackFx(L.tracks[2])
        S:noteKick(L.tracks[1])
        S:killAllVoices()
        S:panic()

        -- Optional pregen hooks are safe no-ops on backends without pregen
        S:startPregen()
        S:stepPregen(0.002)
        S:stopPregen()

        -- Scheduler runs on custom backends via Synth:runScheduled()
        local ran = false
        S:schedule(0.05, function() ran = true end)
        S:update(0.02); H.falsy(ran, "not due yet")
        S:update(0.04); H.truthy(ran, "scheduled job fired on custom backend")

        local names = {}
        for _, entry in ipairs(log) do names[entry.name] = (names[entry.name] or 0) + 1 end
        for _, req in ipairs({ "init", "preparePatch", "noteOn", "trigger", "choke",
                               "chokeTrack", "configureTrackFx", "noteKick", "killAllVoices",
                               "panic", "syncMix", "update" }) do
            H.truthy((names[req] or 0) >= 1, "dispatched " .. req)
        end
    end },

    { "Synth:syncState only notifies syncMix when master, live FX, tempo or track mix changes", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        local pushes = {}
        S:setBackend({
            name = "spy",
            update = function() end,
            syncMix = function(_, _, snap)
                pushes[#pushes + 1] = {
                    master = snap.masterVolume, fade = snap.fadeGain, lp = snap.fxLowPass,
                    bpm = snap.bpm, t1vol = snap.tracks[1].volume, t3pump = snap.tracks[3].pump,
                }
            end,
        })

        S:update(1 / 60)
        H.eq(#pushes, 1, "initial sync pushed")
        S:update(1 / 60)
        H.eq(#pushes, 1, "unchanged frame skips push")

        S:setMasterVolume(0.5)
        S:update(1 / 60)
        H.eq(#pushes, 2, "masterVolume change pushed")
        H.near(pushes[2].master, 0.5, "masterVolume value")

        S:setFadeGain(0.4)
        S:setLiveFx(false, false, true, false)
        S:update(1 / 60)
        H.eq(#pushes, 3, "fade + liveFx pushed")
        H.near(pushes[3].fade, 0.4, "fadeGain value")
        H.truthy(pushes[3].lp, "fxLowPass on")

        L.tracks[1].volume = 0.25
        L.tracks[3].pump = 3
        L.bpm = 174
        S:update(1 / 60)
        H.eq(#pushes, 4, "track mix + bpm change pushed")
        H.near(pushes[4].t1vol, 0.25, "track 1 volume")
        H.eq(pushes[4].t3pump, 3, "track 3 pump")
        H.eq(pushes[4].bpm, 174, "bpm")
    end },

    -- ------------------------------------------------------------------
    -- Voice facade methods & Synth:chokeTrack
    -- ------------------------------------------------------------------
    { "Voice facade methods: instant pitch jump, glideRate, tone, damp, getters", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        S:init()

        -- Sustaining patch with bright layer
        local v = S:noteOn("pad_warm", 0, 0.8, { track = L.tracks[4], bright = 0.1, move = 0.2, attack = 0.05, release = 0.6 })
        H.truthy(v:isSustaining(), "pad sustains")
        H.falsy(v:isReleased(), "not released")
        H.near(v:getReleaseTime(), 0.6, "release time")
        step(S, 0.1)
        H.truthy(v:getLevel() > 0.1, "sounding level > 0")

        -- Instant jump vs glide
        v:setPitch(7, true)
        H.near(v:getPitch(), 7, "instant pitch jump")
        H.near(v:getTargetPitch(), 7, "target updated")

        v:setGlideRate(2.0)
        v:setPitch(12, false)
        step(S, 0.05)
        H.truthy(v:getPitch() > 7 and v:getPitch() < 11.5, "slow glide in flight: " .. v:getPitch())

        -- Tone smoothing vs immediate jump
        v:setTone(0.9, 0.75)
        step(S, 1 / 60)
        H.truthy(v:getBright() < 0.8, "smoothed bright")
        H.near(v:getMove(), 0.75, "move updated")
        v:setTone(0.9, nil, true)
        H.near(v:getBright(), 0.9, "immediate bright jump")

        -- Filter tone hook (safe with or without EFX)
        v:setFilterTone(0.35)

        -- Damp cuts quickly even on a 0.6s release pad
        v:damp(0.04)
        H.truthy(v:isReleased(), "damp releases")
        step(S, 0.08)
        H.falsy(v:isSounding(), "damped silent well before original 0.6s release")

        -- One-shot patch
        local h = S:noteOn("harp", 0, 0.8, { track = L.tracks[2] })
        H.falsy(h:isSustaining(), "harp is a one-shot")
        step(S, 0.05)
        h:damp(0.03)
        step(S, 0.06)
        H.falsy(h:isSounding(), "one-shot damped cleanly")
    end },

    { "Synth:chokeTrack silences only the chosen track's active and sustained voices", function()
        local M = H.fresh({ realSynth = true })
        local S, L = M.Synth, M.Looper
        S:init()

        local drum1 = S:trigger("kick_808", 0, 0.9, 1.0, nil, 0.8, L.tracks[1])
        local drum2 = S:trigger("snare_analog", 0, 0.9, 1.0, nil, 0.8, L.tracks[2])
        local pad1  = S:noteOn("pad_warm", 0, 0.8, { track = L.tracks[1] })
        local pad4  = S:noteOn("pad_warm", 0, 0.8, { track = L.tracks[4] })
        step(S, 0.02)

        S:chokeTrack(L.tracks[1], 0.02)
        step(S, 0.05)

        H.falsy(drum1.source:isPlaying(), "track 1 one-shot choked")
        H.falsy(pad1:isSounding(), "track 1 sustained voice choked")
        H.truthy(drum2.source:isPlaying(), "track 2 one-shot untouched")
        H.truthy(pad4:isSounding(), "track 4 sustained voice untouched")
    end },

    -- ------------------------------------------------------------------
    -- Architecture guard: instruments never touch v1 Synth internals
    -- ------------------------------------------------------------------
    { "no instrument file touches v1 Synth/OpenAL internals", function()
        local M = H.fresh()
        local files = { "init", "patches", "lane" }
        for _, id in ipairs(M.Instruments.ORDER) do files[#files + 1] = id end
        local forbidden = {
            "loopSrc", "brightSrc", "activeVoices", "sustainVoices",
            "loopPools", "sourceTone", "fxSupported", "applyFilter", "applyTrackFx",
        }
        for _, name in ipairs(files) do
            local path = "pockimusi/src/instruments/" .. name .. ".lua"
            local f = io.open(path, "r")
            if f then
                local src = f:read("*a")
                f:close()
                for _, token in ipairs(forbidden) do
                    H.falsy(src:find(token, 1, true), path .. " leaks v1 internal '" .. token .. "'")
                end
            end
        end
    end },
}
