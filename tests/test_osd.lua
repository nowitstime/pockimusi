-- Volume / brightness pop-up (appliance image): parsing pocki-powerd's state
-- file, no pop-up for the state that was there at boot, hold and fade timing,
-- and no file access at all without POCKIMUSI_OSD_FILE.
local H = require("helpers")

local function fresh()
    package.loaded["src.osd"] = nil
    return require("src.osd")
end

-- a fake state file served through io.open
local function withFile(text, fn)
    local orig = io.open
    local opened = 0
    io.open = function(path, mode)
        if path == "/run/pocki-osd" then
            opened = opened + 1
            if not text[1] then return nil end
            local data = text[1]
            return { read = function() return data end, close = function() end }
        end
        return orig(path, mode)
    end
    local ok, err = pcall(fn)
    io.open = orig
    if not ok then error(err, 0) end
    return opened
end

return {
    { "osd: parses the daemon's file and rejects broken ones", function()
        local Osd = fresh()
        local s = Osd.parse("seq=3\nkind=volume\nvalue=17\nmax=31\nmuted=0\n")
        H.eq(s.seq, 3); H.eq(s.kind, "volume"); H.eq(s.value, 17); H.eq(s.max, 31); H.falsy(s.muted)
        H.truthy(Osd.parse("seq=4\nkind=volume\nvalue=0\nmax=31\nmuted=1\n").muted, "muted")
        H.eq(Osd.parse("seq=5\nkind=brightness\nvalue=60\nmax=100\nmuted=0\n").kind, "brightness")
        H.eq(Osd.parse("seq=5\nkind=volume\nvalue=3\n"), nil, "half-written")
        H.eq(Osd.parse("seq=5\nkind=bass\nvalue=3\nmax=9\n"), nil, "unknown kind")
        H.eq(Osd.parse(nil), nil)
    end },

    { "osd: says which output the volume is for (speaker by default)", function()
        local Osd = fresh()
        H.eq(Osd.parse("seq=1\nkind=volume\nvalue=12\nmax=31\nmuted=0\n").output, "speaker", "older daemon")
        H.eq(Osd.parse("seq=1\nkind=volume\nvalue=12\nmax=31\nmuted=0\noutput=headphones\n").output, "headphones")
        H.eq(Osd.parse("seq=1\nkind=volume\nvalue=12\nmax=31\nmuted=0\noutput=usb\n").output, "usb")
        H.eq(Osd.parse("seq=1\nkind=volume\nvalue=12\nmax=31\nmuted=0\noutput=hdmi\n").output, "speaker", "unknown")
        local file = { "seq=0\nkind=volume\nvalue=22\nmax=31\nmuted=0\noutput=speaker\n" }
        withFile(file, function()
            Osd:init("/run/pocki-osd")
            Osd:update(0.016)
            file[1] = "seq=1\nkind=volume\nvalue=12\nmax=31\nmuted=0\noutput=headphones\n"
            Osd:update(0.05)
            H.eq(Osd.output, "headphones"); H.eq(Osd.value, 12); H.eq(Osd:alpha(), 1, "plugging in pops up")
        end)
    end },

    { "osd: the state at boot doesn't pop up; a change does, holds, then fades", function()
        local Osd = fresh()
        local file = { "seq=0\nkind=volume\nvalue=24\nmax=31\nmuted=0\n" }
        withFile(file, function()
            Osd:init("/run/pocki-osd")
            Osd:update(0.016)
            H.eq(Osd:alpha(), 0, "boot restore stays hidden")
            file[1] = "seq=1\nkind=volume\nvalue=25\nmax=31\nmuted=0\n"
            Osd:update(0.05)
            H.eq(Osd:alpha(), 1, "shown after a key")
            H.eq(Osd.value, 25)
            for _ = 1, 29 do Osd:update(0.05) end            -- 1.45 s
            H.eq(Osd:alpha(), 1, "still fully shown near the end of the hold")
            Osd:update(0.175)
            H.near(Osd:alpha(), 0.5, "half way through the fade", 0.1)
            Osd:update(0.2)
            H.eq(Osd:alpha(), 0, "gone after the fade")
            file[1] = "seq=2\nkind=brightness\nvalue=70\nmax=100\nmuted=0\n"
            Osd:update(0.05)
            H.eq(Osd.kind, "brightness"); H.eq(Osd:alpha(), 1, "brightness pops up too")
        end)
    end },

    { "osd: the first key after boot pops up (no file until the daemon writes one)", function()
        local Osd = fresh()
        local file = {}
        withFile(file, function()
            Osd:init("/run/pocki-osd")
            Osd:update(0.016)
            H.eq(Osd:alpha(), 0, "nothing at boot")
            file[1] = "seq=1\nkind=volume\nvalue=23\nmax=31\nmuted=0\n"
            Osd:update(0.05)
            H.eq(Osd:alpha(), 1, "shown on the first volume press")
            H.eq(Osd.value, 23)
        end)
    end },

    { "osd: off without POCKIMUSI_OSD_FILE, and never opens a file", function()
        local Osd = fresh()
        local opened = withFile({ "seq=9\nkind=volume\nvalue=1\nmax=31\nmuted=0\n" }, function()
            Osd:init("")
            for _ = 1, 20 do Osd:update(0.05) end
        end)
        H.eq(opened, 0, "no reads")
        H.eq(Osd:alpha(), 0)
    end },

    { "osd: the pop-up draws over the app for volume, mute and brightness", function()
        local M = H.loadMain()
        local Chrome = require("src.ui.chrome")
        local Osd = require("src.osd")
        for _, s in ipairs({
            { kind = "volume", value = 17, max = 31, muted = false },
            { kind = "volume", value = 0, max = 31, muted = true },
            { kind = "brightness", value = 60, max = 100, muted = false },
        }) do
            Osd.kind, Osd.value, Osd.max, Osd.muted, Osd.shown = s.kind, s.value, s.max, s.muted, 0.1
            local ok, err = pcall(function() Chrome:drawOsd() end)
            H.truthy(ok, tostring(err))
            ok, err = pcall(function() Chrome:draw() end)
            H.truthy(ok, "whole frame with the pop-up: " .. tostring(err))
        end
        Osd.shown = nil
        H.truthy(M ~= nil)
    end },
}
