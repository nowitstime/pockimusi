-- ============================================================================
-- src/customprogs.lua — The chord track's own progressions, C1 to C8
--
-- Made on the chord track's CUSTOM page and saved to a slot; the STAMP page
-- lists them after the standard progressions. Kept across songs, in
-- chordprogs.txt. Each chord is a D-pad direction and a colour, so a custom
-- progression follows the key like the standard ones do.
-- ============================================================================

local Save = require("src.save")

local CustomProgs = {
    FILE = "chordprogs.txt",
    SLOTS = { "C1", "C2", "C3", "C4", "C5", "C6", "C7", "C8" },
    MAX_CHORDS = 8,
    data = nil,            -- [slot] = { { dir, colour }, ... }
}

local VALID_DIR = {
    NEUTRAL = true, UP = true, UP_RIGHT = true, RIGHT = true, DOWN_RIGHT = true,
    DOWN = true, DOWN_LEFT = true, LEFT = true, UP_LEFT = true,
}

local function isSlot(name)
    for _, s in ipairs(CustomProgs.SLOTS) do
        if s == name then return true end
    end
    return false
end
CustomProgs.isSlot = isSlot

-- Only well-formed chords survive a load
local function clean(raw)
    local out = {}
    if type(raw) ~= "table" then return out end
    for _, slot in ipairs(CustomProgs.SLOTS) do
        local list = raw[slot]
        if type(list) == "table" then
            local chords = {}
            for _, c in ipairs(list) do
                if type(c) == "table" and VALID_DIR[c.dir] and #chords < CustomProgs.MAX_CHORDS then
                    chords[#chords + 1] = { dir = c.dir, colour = type(c.colour) == "string" and c.colour or "TRIAD" }
                end
            end
            if #chords > 0 then out[slot] = chords end
        end
    end
    return out
end

function CustomProgs:load()
    local fs = love and love.filesystem
    local raw
    if fs and fs.getInfo and fs.getInfo(self.FILE) then
        local ok, text = pcall(fs.read, self.FILE)
        if ok and type(text) == "string" then
            local okDec, decoded = pcall(Save.decode, text)
            if okDec then raw = decoded end
        end
    end
    self.data = clean(raw)
    return self.data
end

local function ensure(self)
    return self.data or self:load()
end

-- The chords in `slot` ({ { dir, colour } }), or nil when it is empty
function CustomProgs:get(slot)
    return ensure(self)[slot]
end

function CustomProgs:write()
    local fs = love and love.filesystem
    if not (fs and fs.write) then return false end
    local okEnc, text = pcall(Save.encode, ensure(self))
    if not okEnc or type(text) ~= "string" then return false end
    return require("src.filewriter"):write(self.FILE, text) and true or false
end

-- Save `chords` ({ { dir, colour } }) to `slot`; false if nothing to save
function CustomProgs:set(slot, chords)
    if not isSlot(slot) then return false end
    local list = clean({ [slot] = chords })[slot]
    if not list then return false end
    ensure(self)[slot] = list
    self:write()
    return true
end

function CustomProgs:clear(slot)
    ensure(self)[slot] = nil
    self:write()
end

-- The first empty slot, or nil when all eight are used
function CustomProgs:firstEmpty()
    for _, s in ipairs(self.SLOTS) do
        if not self:get(s) then return s end
    end
    return nil
end

return CustomProgs
