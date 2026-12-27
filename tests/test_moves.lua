-- Glides, page fades and the loop's moments (src/ui/chrome/moves.lua,
-- 2026-12-27) and the held frame behind them (src/ui/display.lua)
local H = require("helpers")

-- Boot; fades are allowed without real canvases, the held frame stays empty
local function boot()
    local M = H.loadMain()
    M.Chrome, M.Display = require("src.ui.chrome"), require("src.ui.display")
    M.Chrome:setMockOpt("MOTION", "ON")
    M.Display.holdOldFrame = function() return true end
    H.play(0.5)
    return M, M.Chrome
end

local function note(L, slot, phase)
    return H.record(L, slot, "B", phase)
end

return {
    { "a glide eases to its target, and snaps with MOTION OFF or when it was off screen", function()
        local _, C = boot()
        local function step(v) H.time = H.time + 1 / 60; C:watchMoves(); return C:glide("t", v, 0.12) end
        H.eq(step(10), 10, "starts where it is")
        local a = step(50); local b = step(50)
        H.truthy(a >= 10 and a < b and b < 50, "on its way")
        for _ = 1, 10 do b = step(50) end
        H.near(b, 50, "arrives")
        for _ = 1, 3 do H.time = H.time + 1 / 60; C:watchMoves() end
        H.eq(step(90), 90, "a row that was not on screen starts at its target")
        C:setMockOpt("MOTION", "OFF")
        H.eq(step(20), 20, "MOTION OFF snaps")
    end },
    { "an angle glides the short way round", function()
        local _, C = boot()
        local function step(v) H.time = H.time + 1 / 60; C:watchMoves(); return C:glideAngle("a", v, 0.1) end
        step(math.rad(350))
        local v
        for _ = 1, 10 do v = step(math.rad(10)) end
        H.near(math.deg(v), 370, "forwards past 360", 0.01)
    end },
    { "recording draws the red line, without a page fade", function()
        local _, C = boot()
        H.tap("L2")
        H.truthy(C.fx.rec and C.fx.rec.on, "the line runs round")
        H.falsy(C.fx.page, "no page fade")
        H.play(0.5)
        H.eq(C:recLine(), nil, "then the plain red frame takes over")
        H.tap("L2")
        H.truthy(C.fx.rec and not C.fx.rec.on, "and it runs back")
    end },
    { "the next track, settings pages and the menu's pages each start their move", function()
        local M, C = boot()
        H.tap("SELECT")
        H.truthy(C.fx.track, "track change")
        H.play(0.5)
        H.hold("SELECT"); H.play(0.35)
        H.eq(H.mode(), "TRACK")
        H.truthy(C.fx.page or C:moonFade(), "page fade into Sound")
        H.play(0.4)
        H.release("SELECT"); H.play(0.02)
        H.truthy(C.fx.page, "and back out")
        H.play(0.5)
        H.hold("SELECT", "START"); H.play(0.8); H.release("SELECT", "START"); H.play(0.3)
        local Menu = require("src.menu")
        H.truthy(Menu.open)
        Menu.page = "FOUND"; H.play(0.02)
        H.eq(C.fx.menuPage and C.fx.menuPage.dir, 1, "deeper comes from the right")
        H.play(0.3)
        Menu.page = "ROOT"; H.play(0.02)
        H.eq(C.fx.menuPage and C.fx.menuPage.dir, -1, "back from the left")
    end },
    { "TRACK MOVE: up and down follows the deck, sideways follows the floor", function()
        local M, C = boot()
        local n = #M.Looper.tracks
        -- where the next stage comes from, per press: 1-4, then C, then 1 again
        local from = {
            LIST   = function(i) return 0, i == n - 1 and -1 or 1 end,
            DROP   = function(i) return 0, i == n - 1 and 1 or -1 end,
            SCROLL = function(i) return i == n and -1 or 1, 0 end,
        }
        from.SLIDE = from.SCROLL
        local function sign(v) return v > 0 and 1 or v < 0 and -1 or 0 end
        for _, style in ipairs(C.MOCK_OPTS.TRACKMOVE) do
            C:setMockOpt("TRACKMOVE", style)
            for i = 1, n do
                H.play(0.05, { "SELECT" }); H.play(0.02)
                local dx, dy, ox, oy = C:trackShift()
                H.eq(dx ~= nil, from[style] ~= nil, style .. " moves the stage")
                if dx then
                    local x, y = from[style](i)
                    H.eq(sign(dx), x, style .. " x " .. i); H.eq(sign(dy), y, style .. " y " .. i)
                    H.truthy(ox * x <= 0 and oy * y <= 0, "the old one leaves the other way")
                end
                H.play(0.5)
                H.eq(C:trackShift(), nil, "at rest")
            end
        end
    end },
    { "cleared notes leave, undone ones land, and neither lingers", function()
        local M, C = boot()
        local L = M.Looper
        note(L, 1, 0.1); note(L, 1, 0.5); H.play(0.6)
        H.eq(#C.landing, 0, "landed")
        L:freshSession(); H.play(0.02)
        H.eq(#C.leaving, 2, "both notes leave")
        H.truthy(C:motionBusy(), "at the full frame rate")
        H.play(0.7)
        H.eq(#C.leaving, 0, "gone")
        L:undo(); H.play(0.02)
        H.eq(#C.landing, 2, "they come back")
    end },
    { "a crowded lane sparkles with a limited number of notes", function()
        local M, C = boot()
        for i = 0, 199 do note(M.Looper, 1, i / 200) end
        H.play(0.8)
        M.Looper:clearTrack(1); H.play(0.02)
        H.truthy(#C.leaving > 0 and #C.leaving <= C.MAX_NOTES, "capped: " .. #C.leaving)
    end },
    { "MOTION OFF starts nothing and keeps no frame", function()
        local M, C = boot()
        C:setMockOpt("MOTION", "OFF"); H.play(0.1)
        H.hold("SELECT")
        H.play(0.05)
        H.falsy(C:keepsFrame(), "no frame kept")
        H.release("SELECT"); H.play(0.05)
        H.tap("L2"); H.tap("L2"); H.tap("START")
        note(M.Looper, 1, 0.2); H.play(0.05)
        M.Looper:clearTrack(1); H.play(0.05)
        H.eq(next(C.fx), nil, "no effects")
        H.eq(#C.leaving + #C.landing, 0, "no notes")
        H.falsy(C:motionBusy())
    end },
    { "a frame is only kept while a key that changes the page is down", function()
        local _, C = boot()
        H.play(0.5)
        H.falsy(C:keepsFrame(), "not while playing")
        H.play(0.1, { "B" })
        H.falsy(C:keepsFrame(), "not after a note")
        H.hold("SELECT"); H.play(0.02)
        H.truthy(C:keepsFrame(), "while SELECT is down")
        H.release("SELECT")
    end },
    { "at rest nothing asks for the full frame rate", function()
        local _, C = boot()
        H.tap("SELECT"); H.play(1.5)
        H.falsy(C:motionBusy())
    end },
    { "a found star is new once, and stays seen in the saved file", function()
        boot()
        local S = require("src.stats")
        S:takeNewFound()
        local id = S.FOUND_IDS[#S.FOUND_IDS]
        S.data.found[id], S.data.foundSeen[id] = 1, nil
        local new = S:takeNewFound()
        H.truthy(new and new[id], "new")
        H.eq(S:takeNewFound(), nil, "only once")
    end },
    { "without canvases there is no held frame, and pages still change", function()
        H.loadMain()
        H.tap("SELECT"); H.play(0.1)
        H.falsy(require("src.ui.display"):holdOldFrame(), "nothing held")
        H.eq(require("src.looper").activeTrack, 2)
    end },
}
