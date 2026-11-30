-- Per-sound V2 render drift guard & Sound Check hash auto-invalidation tests.
-- Fails if ANY patch, drum, or break changes its offline V2 render without
-- updating `pockimusi/src/synth/v2_hashes.lua` (which in turn auto-invalidates
-- existing Sound Check verdicts for the modified sound).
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
    {
        "v2_hashes: every sound matches committed V2 render hash (fails on unbumped drift)",
        function()
            H.fresh()
            local BN = require("src.synth.backend_native")
            if not requireNativeOrSkip(BN, "v2_hashes drift guard") then return end

            local SoundCheck = require("src.soundcheck")
            local V2Hashes   = require("src.synth.v2_hashes")
            SoundCheck:rebuildCatalog()

            local missing = {}
            local drifted = {}
            local count = 0
            for _, g in ipairs(SoundCheck.groups) do
                for _, item in ipairs(g.items) do
                    count = count + 1
                    local expected = V2Hashes[item.id]
                    if not expected then
                        missing[#missing + 1] = item.id
                    else
                        local phraseId = SoundCheck.phrasesFor(item)[1]
                        local res = SoundCheck:renderV2(item, phraseId, { noCache = true, noSoundData = true })
                        H.truthy(res and res.ok and res.finite, "render failed for " .. item.id)
                        local actual = string.format("%08x", res.hash)
                        if actual ~= expected then
                            drifted[#drifted + 1] = string.format("%s (expected %s, got %s)",
                                item.id, expected, actual)
                        end
                    end
                end
            end

            H.truthy(count >= 81, "expected >= 81 sounds, got " .. tostring(count))
            H.truthy(#missing == 0,
                "missing v2_hashes entries: " .. table.concat(missing, ", ")
                .. " — run `luajit tools/update_v2_hashes.lua`")
            H.truthy(#drifted == 0,
                "preset V2 render changed without bumping src/synth/v2_hashes.lua: "
                .. table.concat(drifted, "; ")
                .. " — run `luajit tools/update_v2_hashes.lua` if intentional")
        end,
    },

    {
        "soundcheck: render hash change invalidates verdict even when v2=done stays unchanged",
        function()
            H.fresh()
            local SoundCheck = require("src.soundcheck")
            local V2Hashes   = require("src.synth.v2_hashes")
            SoundCheck:rebuildCatalog()

            local bassHash = V2Hashes["bass_saw"]
            local stabHash = V2Hashes["pluck_stab"]
            H.truthy(bassHash and stabHash, "hashes present")

            -- 1. Matching hash keeps verdict & tags; mismatched hash clears verdict + sets prev=
            local saved = table.concat({
                "# pockimusi sound check · engine v2 build dev · 2026-11-30",
                string.format("bass_saw        GREAT  TOO BRIGHT           v2=done h=%s", bassHash),
                "pluck_stab      OK     TOO DULL             v2=done h=00000000",
                "kick_808        GREAT                       v2=done",
                "pluck_stab_old  OK                          v2=done",
            }, "\n") .. "\n"

            SoundCheck:parseText(saved)
            H.eq(SoundCheck.records.bass_saw.verdict, "GREAT", "matching hash preserves verdict")
            H.truthy(SoundCheck.records.bass_saw.tags["TOO BRIGHT"], "matching hash preserves tags")

            H.eq(SoundCheck.records.pluck_stab.verdict, nil, "drifted hash clears verdict despite v2=done")
            H.eq(SoundCheck.records.pluck_stab.prev, "OK", "drifted hash preserves prev=")
            H.truthy(not SoundCheck.records.pluck_stab.tags["TOO DULL"], "drifted hash clears old tags")

            -- 2. Legacy file without h= keeps unchanged sounds (kick_808) but invalidates pluck_stab
            local legacy = table.concat({
                "kick_808        GREAT                       v2=done",
                "pluck_stab      OK     TOO DULL             v2=done",
            }, "\n") .. "\n"
            SoundCheck:parseText(legacy)
            H.eq(SoundCheck.records.kick_808.verdict, "GREAT", "legacy unchanged sound preserved")
            H.eq(SoundCheck.records.pluck_stab.verdict, nil, "legacy pluck_stab invalidated for re-listen")
            H.eq(SoundCheck.records.pluck_stab.prev, "OK", "legacy pluck_stab preserves prev=")

            -- 3. Serialize emits h=<hash> and round-trips cleanly
            local out = SoundCheck:serialize("2026-11-30")
            H.truthy(out:find("h=" .. V2Hashes["kick_808"], 1, true), "serialize writes h= hash")
            H.truthy(out:find("prev=OK", 1, true), "serialize keeps prev=")
        end,
    },
}
