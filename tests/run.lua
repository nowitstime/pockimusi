-- ============================================================================
-- tests/run.lua — runs every tests/test_*.lua file
--
-- Run from the repository root:
--   python3 tests/run.py          (uses lupa's LuaJIT: pip install lupa)
--   luajit tests/run.lua          (if LuaJIT is installed)
--   luajit tests/run.lua looper   (only files whose name contains "looper")
-- ============================================================================

package.path = "pockimusi/?.lua;pockimusi/?/init.lua;tests/?.lua;" .. package.path

local FILES = {
    "test_save",
    "test_theory",
    "test_input",
    "test_looper",
    "test_modes",
    "test_notes",
    "test_synth_contract",
    "test_native_backend",
    "test_web_backend",
    "test_soundcheck",
    "test_sound_hashes",
    "test_wav_export",
    "test_voices",
    "test_bass",
    "test_harmony",
    "test_pad",
    "test_lead",
    "test_patches",
    "test_pregen",
    "test_mix",
    "test_pump",
    "test_drums",
    "test_fastpads",
    "test_session",
    "test_lane",
    "test_autosave",
    "test_migrate",
    "test_perf",
    "test_perflog",
    "test_filewriter",
    "test_bytecode",
    "test_boottime",
    "test_osd",
    "test_stats",
    "test_menu",
    "test_song",
    "test_catalog",
    "test_display",
    "test_conf",
    "test_corners",
    "test_panelcache",
    "test_perfbench",
    "test_regressions",
    "test_smoke",
}

-- Every other instrument: test_<id>.lua runs when the file exists, so an
-- instrument adds its tests by adding the file. Read Instruments.ORDER directly
-- from src/instruments/init.lua so this list can never drift.
local ORDER = {}
do
    local f = io.open("pockimusi/src/instruments/init.lua", "r")
    if f then
        local src = f:read("*a"); f:close()
        local block = src:match("ORDER%s*=%s*(%b{})")
        if block then
            for id in block:gmatch('"([%w_]+)"') do
                ORDER[#ORDER + 1] = id
            end
        end
    end
end
local listed = {}
for _, f in ipairs(FILES) do listed[f] = true end
for _, id in ipairs(ORDER) do
    local name = "test_" .. id
    local f = not listed[name] and io.open("tests/" .. name .. ".lua", "r")
    if f then
        f:close()
        table.insert(FILES, #FILES, name)      -- before the smoke test
    end
end

local filter = (arg and arg[1]) or TEST_FILTER

local passed, failed, failures = 0, 0, {}

for _, file in ipairs(FILES) do
    if not filter or file:find(filter, 1, true) then
        local cases = dofile("tests/" .. file .. ".lua")
        for _, case in ipairs(cases) do
            local ok, err = xpcall(case[2], debug.traceback)
            if ok then
                passed = passed + 1
            else
                failed = failed + 1
                table.insert(failures, string.format("FAIL %s :: %s\n  %s", file, case[1], err:gsub("\n", "\n  ")))
            end
        end
    end
end

for _, f in ipairs(failures) do print(f) end
print(string.format("\n%d passed, %d failed", passed, failed))

TEST_FAILED = failed
if not TEST_EMBEDDED and os and os.exit then
    os.exit(failed == 0 and 0 or 1)
end
return failed
