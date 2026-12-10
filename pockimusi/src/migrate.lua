-- src/migrate.lua — one-time copy of saves from the old name
--
-- The app used to be called PocketGroove, and LÖVE keeps each app's saves in
-- a folder named after its identity. The identity is now "pockimusi", so on
-- the first boot under the new name the old folder's files (sessions,
-- pattern slots, the song, display settings) are copied across. The old
-- folder is left as it was. Nothing is copied once the new folder has saves.

local Migrate = {
    OLD = "pocketgroove",
    NEW = "pockimusi",
}

local function log(msg)
    print("[Pockimusi] " .. msg)
end

-- Save files only: with the save folder mounted over the game's own files,
-- getDirectoryItems also lists the sources, so keep what lives in the save
-- folder itself
local function savedFiles(fs)
    local out, saveDir = {}, fs.getSaveDirectory()
    for _, name in ipairs(fs.getDirectoryItems("") or {}) do
        local info = fs.getInfo(name)
        if name:match("%.txt$") and info and info.type == "file"
            and fs.getRealDirectory(name) == saveDir then
            out[#out + 1] = name
        end
    end
    table.sort(out)
    return out
end

local ANDROID_KNOWN_FILES = {
    "session_a.txt", "session_b.txt", "display.txt", "soundcheck.txt", "song.txt", "stats.txt",
}
for c = string.byte("a"), string.byte("z") do
    ANDROID_KNOWN_FILES[#ANDROID_KNOWN_FILES + 1] = "pattern_" .. string.char(c) .. ".txt"
end

-- One-time copy of saves from Android internal app storage when
-- t.externalstorage = true moves the save folder to user-reachable external
-- storage (so exported WAVs and saves are accessible on Android devices).
function Migrate.migrateAndroidInternal(fs, opts)
    opts = opts or {}
    local isAndroid = opts.forceAndroid
        or (love and love.system and love.system.getOS and love.system.getOS() == "Android")
    if not isAndroid then return 0 end
    if not (fs and fs.getSaveDirectory and fs.getAppdataDirectory and fs.write and io and io.open) then
        return 0
    end
    local saveDir = (fs.getSaveDirectory() or ""):gsub("/+$", "")
    local appData = (fs.getAppdataDirectory() or ""):gsub("/+$", "")
    if appData == "" or saveDir == "" then return 0 end

    local candidates = {
        appData .. "/save/" .. Migrate.NEW,
        appData .. "/" .. Migrate.NEW,
        appData .. "/save/" .. Migrate.OLD,
        appData .. "/" .. Migrate.OLD,
    }
    local copied = 0
    for _, dir in ipairs(candidates) do
        if dir ~= saveDir then
            local found = {}
            for _, fname in ipairs(ANDROID_KNOWN_FILES) do
                local f = io.open(dir .. "/" .. fname, "rb")
                if f then
                    local data = f:read("*a")
                    f:close()
                    if data then found[#found + 1] = { name = fname, text = data } end
                end
            end
            if #found > 0 then
                for _, item in ipairs(found) do
                    if fs.write(item.name, item.text) then copied = copied + 1 end
                end
                if copied > 0 then
                    log(("copied %d save file(s) from Android internal storage to external storage"):format(copied))
                end
                return copied
            end
        end
    end
    return 0
end

-- Returns how many files were copied (0 when there was nothing to do)
function Migrate.run(fs, opts)
    fs = fs or (love and love.filesystem)
    if not (fs and fs.setIdentity and fs.getDirectoryItems and fs.getRealDirectory
            and fs.getSaveDirectory and fs.getInfo and fs.read and fs.write) then
        return 0
    end
    if #savedFiles(fs) > 0 then return 0 end     -- already has saves

    -- Android: migrate from internal app storage to external storage first
    local androidCopied = Migrate.migrateAndroidInternal(fs, opts)
    if androidCopied > 0 then return androidCopied end

    local copied = 0
    local ok, err = pcall(function()
        fs.setIdentity(Migrate.OLD, true)
        local files = {}
        for _, name in ipairs(savedFiles(fs)) do
            local text = fs.read(name)
            if text then files[#files + 1] = { name = name, text = text } end
        end
        fs.setIdentity(Migrate.NEW, true)
        for _, f in ipairs(files) do
            if fs.write(f.name, f.text) then copied = copied + 1 end
        end
    end)
    pcall(fs.setIdentity, Migrate.NEW, true)     -- always end on the new name
    if not ok then
        log("could not copy old PocketGroove saves: " .. tostring(err))
    elseif copied > 0 then
        log(("copied %d save file(s) from the old PocketGroove folder"):format(copied))
    end
    return copied
end

return Migrate
