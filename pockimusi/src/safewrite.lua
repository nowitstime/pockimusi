-- ============================================================================
-- src/safewrite.lua — Replace a save file without risking the one that's there
--
-- love.filesystem.write empties the file first, so a write that fails halfway
-- (the card is full) used to destroy the save it was replacing. Here the new
-- text goes to <name>.tmp and takes the old file's place only once all of it
-- is written. Used on the file writer's thread (src/filewriter_thread.lua).
-- ============================================================================

local fs = love.filesystem

local function saveFolder()
    -- Windows won't rename over a file that exists
    if (jit and jit.os == "Windows") or not (os and os.rename) then return nil end
    local dir = fs.getSaveDirectory and fs.getSaveDirectory()
    return dir and dir ~= "" and dir or nil
end

-- Overwrite in place; if the new text doesn't fit, the old one goes back
local function writeInPlace(name, text)
    local old = fs.getInfo(name) and fs.read(name) or nil
    local ok, err = fs.write(name, text)
    if ok then return true end
    if old then
        fs.write(name, old)          -- its own space was just freed
    else
        fs.remove(name)
    end
    return false, err
end

-- Returns true, or false and the reason (the old file is then unchanged)
return function(name, text)
    local dir = saveFolder()
    if dir then
        local tmp = name .. ".tmp"
        if fs.write(tmp, text) and os.rename(dir .. "/" .. tmp, dir .. "/" .. name) then
            return true
        end
        fs.remove(tmp)
        -- a full card may still have room once the old file makes way
    end
    return writeInPlace(name, text)
end
