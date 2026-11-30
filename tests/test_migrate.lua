-- The one-time copy of saves from the old PocketGroove save folder
local H = require("helpers")
local Migrate = require("src.migrate")

-- A fake love.filesystem with one save folder per identity, mounted over
-- the game's own files (which must never be copied)
local function fakeFs(folders)
    local fs = { identity = "pockimusi" }
    local source = { ["main.lua"] = true, ["conf.lua"] = true }
    local function dir() folders[fs.identity] = folders[fs.identity] or {} return folders[fs.identity] end
    function fs.setIdentity(name) fs.identity = name end
    function fs.getSaveDirectory() return "/save/" .. fs.identity end
    function fs.getDirectoryItems()
        local out = {}
        for name in pairs(source) do out[#out + 1] = name end
        for name in pairs(dir()) do out[#out + 1] = name end
        return out
    end
    function fs.getInfo(name)
        if dir()[name] or source[name] then return { type = "file" } end
    end
    function fs.getRealDirectory(name)
        if dir()[name] then return fs.getSaveDirectory() end
        if source[name] then return "/game" end
    end
    function fs.read(name) return dir()[name] end
    function fs.write(name, text) dir()[name] = text return true end
    return fs
end

return {
    { "old saves are copied to the new folder on the first boot", function()
        local folders = { pocketgroove = { ["session_a.txt"] = "A", ["pattern_b.txt"] = "PB", ["song.txt"] = "S" } }
        local fs = fakeFs(folders)
        H.eq(Migrate.run(fs), 3, "three files copied")
        H.eq(folders.pockimusi["session_a.txt"], "A", "session")
        H.eq(folders.pockimusi["pattern_b.txt"], "PB", "pattern")
        H.eq(folders.pockimusi["song.txt"], "S", "song")
        H.eq(folders.pockimusi["main.lua"], nil, "game files are not copied")
        H.eq(folders.pocketgroove["session_a.txt"], "A", "the old folder is left as it was")
        H.eq(fs.identity, "pockimusi", "ends on the new identity")
    end },

    { "nothing is copied once the new folder has saves", function()
        local folders = {
            pocketgroove = { ["session_a.txt"] = "OLD" },
            pockimusi = { ["session_a.txt"] = "NEW" },
        }
        local fs = fakeFs(folders)
        H.eq(Migrate.run(fs), 0, "no copy")
        H.eq(folders.pockimusi["session_a.txt"], "NEW", "new save kept")
    end },

    { "a fresh install with no old saves copies nothing", function()
        local fs = fakeFs({})
        H.eq(Migrate.run(fs), 0, "no copy")
        H.eq(fs.identity, "pockimusi", "ends on the new identity")
    end },

    { "a filesystem without setIdentity (tests, old runtimes) is left alone", function()
        H.eq(Migrate.run({ read = function() end }), 0, "no copy")
    end },

    { "Android internal storage saves migrate to external storage on first boot", function()
        local tmpRoot = "/tmp/pockimusi_android_mig_" .. tostring(os.time())
        os.execute(("mkdir -p %q"):format(tmpRoot .. "/save/pockimusi"))
        local function writeReal(path, txt)
            local f = assert(io.open(path, "wb"))
            f:write(txt)
            f:close()
        end
        writeReal(tmpRoot .. "/save/pockimusi/session_a.txt", "ANDROID_SESS")
        writeReal(tmpRoot .. "/save/pockimusi/soundcheck.txt", "ANDROID_SC")
        writeReal(tmpRoot .. "/save/pockimusi/pattern_c.txt", "ANDROID_PAT")

        local folders = {}
        local fs = fakeFs(folders)
        function fs.getSaveDirectory() return "/storage/emulated/0/Android/data/org.love2d.android/files/save/pockimusi" end
        function fs.getAppdataDirectory() return tmpRoot end

        local n = Migrate.run(fs, { forceAndroid = true })
        H.eq(n, 3, "three internal Android saves migrated")
        H.eq(folders.pockimusi["session_a.txt"], "ANDROID_SESS", "session migrated")
        H.eq(folders.pockimusi["soundcheck.txt"], "ANDROID_SC", "soundcheck migrated")
        H.eq(folders.pockimusi["pattern_c.txt"], "ANDROID_PAT", "pattern migrated")

        -- Second boot does not overwrite external saves
        folders.pockimusi["session_a.txt"] = "NEWER_EXT"
        H.eq(Migrate.run(fs, { forceAndroid = true }), 0, "second boot skips migration")
        H.eq(folders.pockimusi["session_a.txt"], "NEWER_EXT", "external save preserved")

        os.execute(("rm -rf %q"):format(tmpRoot))
    end },
}
