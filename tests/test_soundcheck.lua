-- Phase N2b: Sound Check menu page tests (catalog coverage, deterministic V2
-- offline render, ±18 dB loudness matching, soundcheck.txt persistence & v2=
-- auto-invalidation, clipboard report, and graceful degradation).
local H = require("helpers")

local function requireNativeOrSkip(BN, label)
    if BN.isAvailable() then return true end
    local req = os and os.getenv and os.getenv("POCKIDSP_REQUIRED")
    if req == "1" or req == "true" then
        error("POCKIDSP_REQUIRED=1 but libpockidsp unavailable: " .. tostring(BN.getLastError()), 0)
    end
    io.write("  SKIP  " .. label .. " (libpockidsp not staged; set POCKIDSP_REQUIRED=1 to fail)\n")
    return false
end

return {
    -- ------------------------------------------------------------------
    -- 1. Menu integration, controls, drawing, zero session/autosave mutation
    -- ------------------------------------------------------------------
    { "SOUND CHECK opens from Menu, handles controls, draws in PLATE/CLASSIC, and leaves session untouched", function()
        H.loadMain()
        local Menu       = require("src.menu")
        local Chrome     = require("src.ui.chrome")
        local SoundCheck = require("src.soundcheck")
        local Session    = require("src.session")
        local Autosave   = require("src.autosave")
        local Looper     = require("src.looper")

        local copiedText = nil
        love.system = love.system or {}
        love.system.setClipboardText = function(txt) copiedText = txt end

        H.play(0.1)
        local beforeEvents = #Looper.tracks[1].events
        local beforeDirty  = Autosave.dirty
        local beforeSlot   = Session.patternSlot
        local beforePlaying = Looper.playing

        Menu:openMenu()
        Menu.waitRelease = false
        local scIdx = nil
        for i, item in ipairs(Menu.ITEMS) do
            if item.id == "SOUND_CHECK" then scIdx = i; break end
        end
        H.truthy(scIdx, "SOUND_CHECK present in Menu.ITEMS")
        Menu.row = scIdx

        H.tap("B")
        H.eq(Menu.page, "SOUND_CHECK", "B on SOUND_CHECK opens SOUND_CHECK page")
        H.truthy(SoundCheck.active, "SoundCheck marked active")
        H.eq(Looper.playing, false, "Looper paused while auditioning in Sound Check")

        -- Exercise controls: play, switch side, phrase, verdict, match, tags, blind, clipboard
        H.tap("B")
        H.play(0.05)
        H.tap("X")
        H.tap("Y")
        H.tap("L1") -- verdict OK
        H.tap("R1") -- match OFF
        H.eq(SoundCheck.matchOn, false, "R1 toggled MATCH off")
        H.tap("R1") -- match ON
        H.eq(SoundCheck.matchOn, true, "R1 toggled MATCH back on")
        H.tap("L2") -- tag cursor moves
        H.tap("R2") -- tag toggles on
        H.tap("START") -- BLIND on (must NOT close Menu!)
        H.eq(Menu.open, true, "START in SOUND_CHECK toggles BLIND without closing Menu")
        H.eq(Menu.page, "SOUND_CHECK", "still on SOUND_CHECK after START")
        H.eq(SoundCheck.blind, true, "BLIND mode toggled on")
        H.tap("SELECT")
        H.truthy(type(copiedText) == "string" and copiedText:find("# summary", 1, true),
            "SELECT copied report with group summary to clipboard")

        -- Draw cleanly in both PLATE and CLASSIC looks
        Chrome:setLook("PLATE")
        Chrome:drawMenu()
        Chrome:setLook("CLASSIC")
        Chrome:drawMenu()

        -- Switch groups and sounds
        H.tap("RIGHT")
        H.eq(SoundCheck:currentGroup().id, "LEAD", "RIGHT advances group BASS -> LEAD")
        H.tap("DOWN")
        Chrome:drawMenu()

        -- A returns to Menu root and restores Looper playback state
        H.tap("A")
        H.eq(Menu.page, "ROOT", "A returns to Menu ROOT")
        H.eq(SoundCheck.active, false, "SoundCheck closed on A")
        H.eq(Looper.playing, beforePlaying, "Looper playing state restored on exit")

        -- Session & autosave completely untouched
        H.eq(#Looper.tracks[1].events, beforeEvents, "track events untouched")
        H.eq(Autosave.dirty, beforeDirty, "Autosave.dirty untouched")
        H.eq(Session.patternSlot, beforeSlot, "Session.patternSlot untouched")
    end },

    -- ------------------------------------------------------------------
    -- 2. Catalog coverage: every sound in exact 1 group + valid phrases & v1_levels
    -- ------------------------------------------------------------------
    { "Every catalog patch, drum, and break appears in exactly one Sound Check group with valid phrases & v1 RMS", function()
        H.fresh()
        local Catalog    = require("src.synth.catalog")
        local Breaks     = require("src.breaks")
        local SoundCheck = require("src.soundcheck")
        local V1Levels   = require("src.synth.v1_levels")
        SoundCheck:rebuildCatalog()

        local seen = {}
        local validV2 = { placeholder = true, slice = true, done = true }

        for _, g in ipairs(SoundCheck.groups) do
            H.truthy(#g.items > 0, "group " .. g.id .. " non-empty")
            for _, item in ipairs(g.items) do
                H.eq(seen[item.id], nil, "sound " .. item.id .. " appears in more than one group")
                seen[item.id] = g.id
                H.truthy(validV2[item.v2], "sound " .. item.id .. " has valid v2 status: " .. tostring(item.v2))

                local phrases = SoundCheck.phrasesFor(item)
                H.truthy(#phrases >= 1, item.id .. " has >= 1 phrase")
                for _, pid in ipairs(phrases) do
                    local ph = SoundCheck.buildPhrase(item, pid)
                    H.truthy(ph.duration > 0, item.id .. ":" .. pid .. " positive duration")
                    H.truthy(#ph.events > 0, item.id .. ":" .. pid .. " non-empty events")
                    H.truthy(V1Levels[item.id] and V1Levels[item.id][pid] ~= nil,
                        "v1_levels.lua has RMS for " .. item.id .. ":" .. pid)
                end
            end
        end

        for _, p in ipairs(Catalog.PATCHES) do
            H.truthy(seen[p.id], "patch " .. p.id .. " present in Sound Check")
        end
        for _, d in ipairs(Catalog.DRUMS) do
            H.truthy(seen[d.id], "drum " .. d.id .. " present in Sound Check")
        end
        for _, b in ipairs(Breaks.LIST) do
            H.truthy(seen[b.id], "break " .. b.id .. " present in Sound Check")
        end
    end },

    -- ------------------------------------------------------------------
    -- 3. Loudness matching: ±18 dB bounds, <= 1.0 source gains, MATCH OFF = 1.0
    -- ------------------------------------------------------------------
    { "Loudness match gain stays within +/-18 dB, never exceeds 1.0 per source, and is 1.0 when MATCH is off", function()
        H.fresh()
        local SoundCheck = require("src.soundcheck")
        local maxGain = 10 ^ (18.0 / 20.0)
        local minGain = 1.0 / maxGain

        -- V2 louder by 6 dB (2x RMS) -> gain = 0.5, v2 attenuated to 0.5, v1 = 1.0
        local g1, db1, v1a, v2a = SoundCheck.computeMatchGain(0.10, 0.20, true)
        H.near(g1, 0.5, "6 dB louder V2 gets 0.5 gain", 1e-4)
        H.near(db1, 6.0206, "raw dB ~ +6.02 dB", 0.05)
        H.eq(v1a, 1.0, "v1 stays 1.0 when V2 is louder")
        H.near(v2a, 0.5, "v2 attenuated to 0.5", 1e-4)

        -- V2 quieter by 6 dB (0.5x RMS) -> gain = 2.0, v1 attenuated to 0.5, v2 = 1.0 (no OpenAL >1.0 clip!)
        local g2, db2, v1b, v2b = SoundCheck.computeMatchGain(0.20, 0.10, true)
        H.near(g2, 2.0, "6 dB quieter V2 gets 2.0 effective gain", 1e-4)
        H.near(db2, -6.0206, "raw dB ~ -6.02 dB", 0.05)
        H.near(v1b, 0.5, "v1 attenuated to 0.5", 1e-4)
        H.eq(v2b, 1.0, "v2 stays 1.0 (no boost clipping)")
        H.near(v2b / v1b, g2, "effective ratio equals gain", 1e-4)

        -- Extreme ratio clamped to +/-18 dB
        local gHi = SoundCheck.computeMatchGain(1.0, 0.0001, true)
        H.near(gHi, maxGain, "positive gain clamped to +18 dB", 1e-3)
        local gLo = SoundCheck.computeMatchGain(0.0001, 1.0, true)
        H.near(gLo, minGain, "negative gain clamped to -18 dB", 1e-4)

        -- MATCH OFF -> exact 1.0
        local gOff, dbOff, v1o, v2o = SoundCheck.computeMatchGain(0.10, 0.30, false)
        H.eq(gOff, 1.0, "MATCH off gain is 1.0")
        H.eq(v1o, 1.0, "MATCH off v1Vol is 1.0")
        H.eq(v2o, 1.0, "MATCH off v2Vol is 1.0")
        H.truthy(dbOff and dbOff > 9.0, "rawDb still reported when MATCH is off")

        -- Zero / silent RMS safely yields 1.0 and nil rawDb
        local gZ, dbZ = SoundCheck.computeMatchGain(0.0, 0.0, true)
        H.eq(gZ, 1.0, "silent RMS gain is 1.0")
        H.eq(dbZ, nil, "silent RMS rawDb is nil")
    end },

    -- ------------------------------------------------------------------
    -- 4. soundcheck.txt round-trip & auto-invalidation on v2 status change
    -- ------------------------------------------------------------------
    { "soundcheck.txt round-trips verdicts/multi-word tags and clears verdict with prev= when v2 status changes", function()
        H.fresh()
        local SoundCheck = require("src.soundcheck")
        SoundCheck:rebuildCatalog()

        local r1 = SoundCheck:getRecord("pad_choir")
        r1.verdict = "OFF"
        r1.tags = { ["TOO DULL"] = true, ["WRONG CHARACTER"] = true, ["THIN"] = true }
        r1.v2 = SoundCheck.itemById["pad_choir"].v2

        local r2 = SoundCheck:getRecord("bass_reese")
        r2.verdict = "GREAT"
        r2.v2 = SoundCheck.itemById["bass_reese"].v2

        local r3 = SoundCheck:getRecord("kick_909")
        r3.verdict = "OK"
        r3.tags = { ["TOO QUIET"] = true }
        r3.v2 = SoundCheck.itemById["kick_909"].v2

        local txt = SoundCheck:serialize("2026-12-01")
        H.truthy(txt:find("# pockimusi sound check", 1, true), "header present")
        H.truthy(txt:find("TOO DULL,WRONG CHARACTER,THIN", 1, true), "multi-word tags serialized in order")

        -- Round-trip with unchanged v2 statuses
        SoundCheck:parseText(txt)
        H.eq(SoundCheck.records["pad_choir"].verdict, "OFF", "pad_choir verdict restored")
        H.truthy(SoundCheck.records["pad_choir"].tags["TOO DULL"], "TOO DULL restored")
        H.truthy(SoundCheck.records["pad_choir"].tags["WRONG CHARACTER"], "WRONG CHARACTER restored")
        H.truthy(SoundCheck.records["pad_choir"].tags["THIN"], "THIN restored")
        H.eq(SoundCheck.records["bass_reese"].verdict, "GREAT", "bass_reese verdict restored")
        H.eq(SoundCheck.records["kick_909"].verdict, "OK", "kick_909 verdict restored")

        -- Simulate pad_choir upgrading from an older v2 status in saved file
        local oldV2 = SoundCheck.itemById["pad_choir"].v2
        local upgradedTxt = txt:gsub("pad_choir[^\n]*", function(line)
            return line:gsub("v2=" .. oldV2, "v2=placeholder")
        end)
        SoundCheck:parseText(upgradedTxt)
        H.eq(SoundCheck.records["pad_choir"].verdict, nil, "changed v2 status cleared verdict")
        H.eq(SoundCheck.records["pad_choir"].prev, "OFF", "old verdict preserved in prev=")
        H.eq(SoundCheck.records["pad_choir"].v2, oldV2, "record updated to new v2 status")
        local txt2 = SoundCheck:serialize("2026-12-02")
        H.truthy(txt2:find("prev=OFF", 1, true), "prev=OFF written back to soundcheck.txt")
        -- Unchanged sounds remain signed off
        H.eq(SoundCheck.records["bass_reese"].verdict, "GREAT", "unchanged sound kept verdict")
    end },

    -- ------------------------------------------------------------------
    -- 5. Deterministic V2 offline rendering (enforced with POCKIDSP_REQUIRED=1)
    -- ------------------------------------------------------------------
    { "V2 offline render of (sound, phrase) is deterministic, finite, and peak <= 1.0", function()
        H.fresh({ realSynth = true })
        local BN = require("src.synth.backend_native")
        if not requireNativeOrSkip(BN, "Sound Check offline V2 render") then return end

        local SoundCheck = require("src.soundcheck")
        SoundCheck:rebuildCatalog()

        local ok, err = pcall(function()
            local cases = {
                { "bass_reese", "LINE",   true },
                { "pad_warm",   "CHORD",  true },
                { "kick_909",   "GROOVE", true },
                { "amen",       "174",    true },
                { "silent",     "NOTE",   false },
            }
            for _, tc in ipairs(cases) do
                local item = SoundCheck.itemById[tc[1]]
                local r1 = SoundCheck:renderV2(item, tc[2], { noCache = true, noSoundData = true })
                local r2 = SoundCheck:renderV2(item, tc[2], { noCache = true, noSoundData = true })
                H.truthy(r1.ok and r2.ok, tc[1] .. ":" .. tc[2] .. " rendered ok")
                H.truthy(r1.finite, tc[1] .. ":" .. tc[2] .. " samples finite")
                H.truthy(r1.peak <= 1.0001, tc[1] .. ":" .. tc[2] .. " peak <= 1.0 (" .. r1.peak .. ")")
                H.eq(r1.hash, r2.hash, tc[1] .. ":" .. tc[2] .. " deterministic across two renders")
                H.eq(r1.rms, r2.rms, tc[1] .. ":" .. tc[2] .. " identical RMS across two renders")
                if tc[3] then
                    H.truthy(r1.rms > 0.005, tc[1] .. ":" .. tc[2] .. " audible (rms=" .. r1.rms .. ")")
                else
                    H.eq(r1.peak, 0.0, "silent patch renders exact 0.0")
                end
            end

            -- Verify LRU cache bounds (does not grow past MAX_CACHE)
            SoundCheck:_clearCache()
            local drumGroup
            for _, g in ipairs(SoundCheck.groups) do
                if g.id == "DRUMS" then drumGroup = g; break end
            end
            H.truthy(drumGroup and #drumGroup.items >= SoundCheck.MAX_CACHE + 3, "DRUMS group present")
            for i = 1, SoundCheck.MAX_CACHE + 3 do
                local d = drumGroup.items[i]
                SoundCheck:renderV2(d, "HIT", { noSoundData = true })
            end
            H.eq(#SoundCheck._cacheOrder, SoundCheck.MAX_CACHE, "LRU cache bounded to MAX_CACHE")
        end)

        SoundCheck:close()
        if not ok then error(err, 0) end
    end },

    -- ------------------------------------------------------------------
    -- 6. Graceful degradation: missing native lib & love.audio == nil
    -- ------------------------------------------------------------------
    { "Sound Check degrades cleanly when native lib is missing (V1 only) and when love.audio is nil", function()
        H.loadMain()
        local Chrome     = require("src.ui.chrome")
        local SoundCheck = require("src.soundcheck")
        local origNative = package.loaded["src.synth.backend_native"]
        local origAudio  = love.audio

        local ok, err = pcall(function()
            -- Case A: native lib unavailable -> V1 plays cleanly, V2 reports LIB NOT FOUND
            package.loaded["src.synth.backend_native"] = {
                createOfflineEngine = function() return nil, nil, nil, "mock missing lib" end,
            }
            SoundCheck:close()
            SoundCheck:open()
            H.eq(SoundCheck.v2Available, false, "v2Available false when lib missing")
            SoundCheck.side = "V1"
            H.truthy(SoundCheck:playCurrent(), "V1 playback still works when native lib missing")
            SoundCheck.side = "V2"
            H.eq(SoundCheck:playCurrent(), false, "V2 playback safely returns false when lib missing")
            Chrome:drawSoundCheck()

            -- Case B: love.audio == nil (e.g. V2 + MINIAUDIO boot) -> clear message, no crash
            SoundCheck:close()
            love.audio = nil
            SoundCheck:open()
            H.truthy(SoundCheck.audioError and SoundCheck.audioError:find("V1 LOVE", 1, true),
                "clear audioError shown when love.audio is nil")
            H.eq(SoundCheck:playCurrent(), false, "playback safely returns false when love.audio is nil")
            Chrome:drawSoundCheck()
            SoundCheck:close()
        end)

        love.audio = origAudio
        package.loaded["src.synth.backend_native"] = origNative
        if not ok then error(err, 0) end
    end },
}
