-- The instrument catalogue (Phase L0, first built as the lab foundation):
-- one list in group order, test screens behind Config.DEV_TOOLS, the tabs.
-- A stand-in instrument here is a module put in package.preload, so the
-- tests don't depend on which real instruments exist.
local H = require("helpers")

-- Stand-in lab modules, removed again by cleanup()
local preloaded = {}
local function preload(id, loader)
    package.preload["src.instruments." .. id] = loader
    preloaded[#preloaded + 1] = id
end
local function cleanup()
    for _, id in ipairs(preloaded) do
        package.preload["src.instruments." .. id] = nil
        package.loaded["src.instruments." .. id] = nil
    end
    preloaded = {}
end

-- A silent lab instrument
local function labDef(id, extra)
    local def = {
        id = id, name = id:upper(), shortName = id:upper():sub(1, 4), title = id:upper(), group = "LEAD",
        viewKind = "lab",
        newState = function() return {} end,
        noteOn = function() end,
    }
    for k, v in pairs(extra or {}) do def[k] = v end
    return def
end

-- Run `fn` with stand-in lab instruments in place; always clean up
local function withLab(defs, fn)
    return function()
        for id, extra in pairs(defs) do
            preload(id, function() return labDef(id, extra) end)
        end
        local ok, err = xpcall(fn, debug.traceback)
        cleanup()
        H.fresh()                    -- leave no stand-in in the loaded modules
        if not ok then error(err, 0) end
    end
end

-- The real game (sounds generated), as the session tests boot it
local function bootSession()
    local M = H.loadMain()
    M.Config = require("src.config")
    H.play(0.1)
    return M, M.Looper
end

-- A catalogue of exactly n instruments: the first real ones plus stand-ins
local function setCatalog(I, n)
    local real = {}
    for _, id in ipairs({ "drums", "harp", "bass", "pad", "lead" }) do   -- the slots' defaults first
        if #real < math.min(n, 5) then real[#real + 1] = I.byId[id] end
    end
    I.catalog, I.byId = {}, {}
    for i, inst in ipairs(real) do I.catalog[i] = inst end
    for i = #real + 1, n do I.catalog[i] = labDef("lab" .. i) end
    for _, inst in ipairs(I.catalog) do I.byId[inst.id] = inst end
end

-- The Track page's selected/previewed instrument index
local function selectedInst(M)
    local Chrome = require("src.ui.chrome")
    local track = M.Looper.tracks[M.Looper.activeTrack]
    return M.Instruments.catalog[Chrome:selectedTab(track)]
end

-- Boot the real game with a love.graphics that keeps every printed text.
-- Returns M and seen(text): was exactly this text printed in the next frame?
local function bootCapturing()
    local texts = {}
    local noop = function() end
    H.graphicsOverride = setmetatable({
        newFont = function(a, b)                       -- newFont(size) or newFont(path, size)
            local size = (type(a) == "string" and b or a) or 12
            return { size = size, getHeight = function() return size end,
                     getWidth = function(_, t) return #tostring(t) * math.floor(size * 0.6) end }
        end,
        getDimensions = function() return 640, 480 end,
        print = function(text) texts[#texts + 1] = tostring(text) end,
    }, { __index = function() return noop end })
    local M = bootSession()
    H.graphicsOverride = nil
    local function frame()
        for i = #texts, 1, -1 do texts[i] = nil end
        H.play(1 / 60)
        local set = {}
        for _, t in ipairs(texts) do set[t] = true end
        return set
    end
    return M, frame
end

-- Add stand-in instruments to the running catalogue
local function addInstrument(I, def)
    I.catalog[#I.catalog + 1] = def
    I.byId[def.id] = def
    return def
end

-- Make `id` the instrument of track `slot` and the active track
local function playOn(M, slot, id)
    M.Instruments:swapTrackInstrument(slot, id)
    M.Looper.activeTrack = slot
end

local function ids(I)
    local out = {}
    for i, inst in ipairs(I.catalog) do out[i] = inst.id end
    return table.concat(out, " ")
end

return {
    -- ------------------------------------------------------------------
    -- L0.1: the lab switch, reserved ids, saves
    -- ------------------------------------------------------------------
    { "DEV_TOOLS off: test screens leave the catalogue, the instruments stay", function()
        local M = H.fresh()
        M.Config.DEV_TOOLS = false
        M.Instruments:buildCatalog()
        H.eq(M.Instruments.catalog[1].id, "drums", "drums first")
        H.falsy(M.Instruments.byId.fingers, "the FINGERS test screen is not registered")
        for _, inst in ipairs(M.Instruments.catalog) do
            H.falsy(inst.dev, inst.id .. " is not a test screen")
        end
        -- stepping goes round the catalogue and never lands anywhere else
        local n, id = #M.Instruments.catalog, "drums"
        for i = 1, n do
            id = M.Instruments:stepInstrumentId(id, 1)
            H.eq(id, M.Instruments.catalog[(i % n) + 1].id, "step " .. i)
        end
        M.Config.DEV_TOOLS = true
        M.Instruments:buildCatalog()
    end },

    { "the catalogue runs group by group, in ORDER, test screens last", function()
        local M = H.fresh()
        local I = M.Instruments
        local lastGroup, lastPos = 0, 0
        local pos = {}
        for i, id in ipairs(I.ORDER) do pos[id] = i end
        for _, inst in ipairs(I.catalog) do
            local g = I:groupOf(inst)
            H.truthy(g.index >= lastGroup, inst.id .. " is not in an earlier group than the one before")
            H.truthy(pos[inst.id] > lastPos, inst.id .. " follows ORDER")
            lastGroup, lastPos = g.index, pos[inst.id]
            if not inst.dev then
                H.truthy(inst.group, inst.id .. " names its group")
                H.truthy(g.id ~= "TEST", inst.id .. " is in a real group")
            end
        end
    end },

    { "an id without a module is skipped", function()
        local M = H.fresh()
        for _, id in ipairs(M.Instruments.ORDER) do
            local f = io.open("pockimusi/src/instruments/" .. id .. ".lua", "r")
            if f then f:close() end
            H.eq(M.Instruments.byId[id] ~= nil, f ~= nil, id .. " is in the catalogue only if its file exists")
        end
    end },

    { "a lab module with an error fails loudly", function()
        preload("slide", function() error("slide is broken") end)
        local ok, err = pcall(H.fresh)
        cleanup()
        H.fresh()
        H.falsy(ok, "loading did not carry on without it")
        H.truthy(tostring(err):find("slide is broken", 1, true), "the module's own error: " .. tostring(err))
    end },

    { "a lab module that needs a missing module fails loudly", function()
        preload("slide", function() return require("src.instruments.no_such_helper") end)
        local ok, err = pcall(H.fresh)
        cleanup()
        H.fresh()
        H.falsy(ok, "not mistaken for a missing instrument")
        H.truthy(tostring(err):find("no_such_helper", 1, true), "names what is missing")
    end },

    { "the test runner knows the same ids", function()
        local M = H.fresh()
        local f = assert(io.open("tests/run.lua", "r"))
        local text = f:read("*a")
        f:close()
        H.truthy(text:find("pockimusi/src/instruments/init.lua", 1, true), "tests/run.lua reads Instruments.ORDER directly")
        local initFile = assert(io.open("pockimusi/src/instruments/init.lua", "r"))
        local src = initFile:read("*a"); initFile:close()
        local block = src:match("ORDER%s*=%s*(%b{})")
        local found = {}
        for id in (block or ""):gmatch('"([%w_]+)"') do found[#found + 1] = id end
        H.eq(table.concat(found, " "), table.concat(M.Instruments.ORDER, " "), "same ids, same order")
    end },

    { "a save holding an unknown instrument loads that track empty on the default", function()
        local M, L = bootSession()
        H.record(L, 1, "B", 0.0)
        H.record(L, 3, "A", 0.25, { len = 240, degree = 1, octave = 0, semis = 0 })
        local snap = M.Session.snapshot()
        snap.tracks[2].instrumentId = "theremin"
        snap.tracks[2].settings = { patch = "odd_gong" }
        snap.tracks[2].events = { { tick = 0, action = "B", vel = 0.8 }, { tick = 480, action = "X", vel = 0.8, len = 100 } }
        snap.tracks[2].volume = 0.3
        snap.tracks[2].muted = true

        H.truthy(M.Session.restore(snap), "restored")
        local t2 = L.tracks[2]
        H.eq(t2.instrumentId, "harp", "the slot's default instrument")
        H.eq(#t2.events, 0, "its notes are dropped")
        H.eq(t2.state.patch, M.Instruments.byId.harp:newState().patch, "its settings are not applied")
        H.near(t2.volume, 0.3, "the track's own values stay")
        H.truthy(t2.muted, "mute stays")
        H.eq(#L.tracks[1].events, 1, "track 1 intact")
        H.eq(#L.tracks[3].events, 1, "track 3 intact")
        H.eq(L.tracks[3].events[1].len, 240, "track 3's note intact")
    end },

    { "a test screen's notes save and load; with DEV_TOOLS off the track loads empty", withLab({ dial = { eventClass = "strum", dev = true } }, function()
        local M, L = bootSession()
        M.Instruments:swapTrackInstrument(2, "dial")
        H.record(L, 2, "R1", 0.0, { len = 200, semis = 4 })
        H.record(L, 2, "L1", 0.25)
        H.record(L, 1, "B", 0.5)
        local snap = M.Session.snapshot()

        H.truthy(M.Session.restore(snap), "restored")
        H.eq(L.tracks[2].instrumentId, "dial", "test screen back")
        H.eq(#L.tracks[2].events, 2, "shoulder notes kept")
        H.eq(L.tracks[2].events[1].action, "R1", "R1 note")
        H.eq(L.tracks[2].events[1].len, 200, "its length")
        H.eq(L.tracks[2].events[2].action, "L1", "L1 note")

        M.Config.DEV_TOOLS = false
        M.Instruments:buildCatalog()
        H.truthy(M.Session.restore(snap), "restored with the test screens off")
        H.eq(L.tracks[2].instrumentId, "harp", "default instrument")
        H.eq(#L.tracks[2].events, 0, "no test-screen notes on the harp")
        H.eq(#L.tracks[1].events, 1, "the drum track is intact")
        M.Config.DEV_TOOLS = true
    end) },

    -- ------------------------------------------------------------------
    -- L0.2: the instrument pill & ring stepping
    -- ------------------------------------------------------------------
    { "the selected tab is the track's own instrument, then the previewed one", function()
        local M = bootSession()
        local page = require("src.modes").trackPage
        H.hold("SELECT"); H.play(0.3)
        H.eq(selectedInst(M).id, "drums", "own instrument selected")

        local second = M.Instruments.catalog[2].id
        H.tap("R1"); H.play(0.3)
        H.eq(page.pending, second, "previewing the next instrument")
        H.eq(selectedInst(M).id, second, "the preview is selected")

        H.tap("L1"); H.play(0.3)
        H.eq(page.pending, nil, "back on the track's own: no preview")
        H.eq(selectedInst(M).id, "drums", "own instrument selected again")
        H.release("SELECT"); H.play(0.1)
    end },

    { "the catalog is a ring: stepping past either end wraps", function()
        local M = bootSession()
        local I = M.Instruments
        setCatalog(I, 7)
        local first, last = I.catalog[1].id, I.catalog[7].id
        H.eq(I:stepInstrumentId(last, 1), first, "past the last comes the first")
        H.eq(I:stepInstrumentId(first, -1), last, "before the first comes the last")
    end },

    { "every instrument can be reached with L1 alone and with R1 alone", function()
        for _, btn in ipairs({ "L1", "R1" }) do
            local M = bootSession()
            local I = M.Instruments
            setCatalog(I, 10)
            local page = require("src.modes").trackPage
            H.hold("SELECT"); H.play(0.3)
            local reached = { drums = true }
            local count = 1
            for _ = 1, 9 do
                H.tap(btn)
                H.truthy(page.pending, btn .. " previews an instrument")
                H.falsy(reached[page.pending], btn .. " never repeats before the ring is done: " .. page.pending)
                reached[page.pending] = true
                count = count + 1
                H.play(0.2)
                H.eq(selectedInst(M).id, page.pending, "selected tab follows")
            end
            H.eq(count, 10, "all ten with " .. btn)
            H.tap(btn)
            H.eq(page.pending, nil, "one more step is back home")
            H.release("SELECT"); H.play(0.1)
        end
    end },

    { "the Track page pill draws cleanly with 5, 6 and 10 instruments", function()
        for _, n in ipairs({ 5, 6, 10 }) do
            local M = bootSession()
            setCatalog(M.Instruments, n)
            H.hold("SELECT"); H.play(0.3)
            for _ = 1, n do
                H.tap("R1"); H.play(0.05)
                love.draw()
            end
            H.release("SELECT"); H.play(0.1)
            H.eq(M.Looper.tracks[1].instrumentId, "drums", "a full circle changes nothing")
        end
    end },

    { "the swap card names the previewed instrument's group", function()
        local M, frame = bootCapturing()
        local page = require("src.modes").trackPage
        H.hold("SELECT"); H.play(0.3)
        for _ = 1, #M.Instruments.catalog - 1 do
            H.tap("R1")
            local inst = M.Instruments.byId[page.pending]
            local seen = frame()
            H.truthy(seen[inst.name], "the name: " .. inst.name)
            H.truthy(seen[M.Instruments:groupOf(inst).id], inst.id .. " shows its group " .. M.Instruments:groupOf(inst).id)
        end
        H.release("SELECT"); H.play(0.1)
    end },

    -- ------------------------------------------------------------------
    -- L0.3: stage views from data (viewKind, VIEW, getReadout, LANES)
    -- ------------------------------------------------------------------
    { "viewKind \"bass\" on a Bass-built instrument: the Bass view with its own labels", function()
        local M, frame = bootCapturing()
        local Bass = require("src.instruments.bass")
        addInstrument(M.Instruments, setmetatable({
            id = "slide", name = "SLIDE", shortName = "SLID", title = "SLIDE", lab = true, viewKind = "bass",
            VIEW = { dpad = { UP = "RISE", DOWN = "FALL" }, face = { B = "PLAY", A = "SNAP", Y = "DIVE", X = "LOUD" },
                     l1 = "LOW", r1 = "HIGH", both = "WIDE" },
        }, { __index = Bass }))
        playOn(M, 3, "slide")
        local seen = frame()
        H.truthy(seen["PITCH TRACE"], "the Bass's pitch trace")
        H.truthy(seen["GLIDE MEDIUM"], "the Bass's capsules")
        H.truthy(seen["RISE"] and seen["FALL"], "its own D-pad labels")
        H.truthy(seen["PLAY"] and seen["SNAP"] and seen["DIVE"] and seen["LOUD"], "its own face labels")
        H.falsy(seen["LEGATO"] or seen["L5"], "none of the Bass's labels")
        H.truthy((seen["L1"] and seen["LOW"]) and (seen["R1"] and seen["HIGH"]), "its own shoulder labels")
        H.truthy(seen["SLIDE"], "its name as the title")
        H.hold("L1", "R1")
        seen = frame()
        -- CLASSIC writes "L1+R1"; CORNERS draws the two caps
        H.truthy(seen["WIDE"] and (seen["L1+R1"] or (seen["L1"] and seen["R1"])), "the label for both shoulders")
        H.release("L1", "R1")
    end },

    { "VIEW parts may be left out: the view's own labels fill in", function()
        local M, frame = bootCapturing()
        local Bass = require("src.instruments.bass")
        addInstrument(M.Instruments, setmetatable({
            id = "dial", name = "DIAL", shortName = "DIAL", lab = true, viewKind = "bass",
            VIEW = { face = { B = "ONE", A = "THREE", Y = "SEVEN", X = "FIVE" } },
        }, { __index = Bass }))
        playOn(M, 3, "dial")
        local seen = frame()
        H.truthy(seen["ONE"] and seen["FIVE"], "its face labels")
        H.truthy(seen["L5"], "the Bass's D-pad labels")
        H.truthy((seen["L1"] and seen["OCT -1"]) and (seen["R1"] and seen["OCT +1"]), "the Bass's shoulder labels")
        H.hold("L1", "R1")
        H.truthy((function(f) return f["L1"] and f["OCT -1"] end)(frame()), "no label for both: each shoulder keeps its own")
        H.release("L1", "R1")
    end },

    { "a Bass-view instrument may word the readout itself", function()
        local M, frame = bootCapturing()
        local Bass = require("src.instruments.bass")
        addInstrument(M.Instruments, setmetatable({
            id = "slide", name = "SLIDE", shortName = "SLID", lab = true, viewKind = "bass",
            getReadout = function() return "E +", "BETWEEN 3 AND 4" end,
        }, { __index = Bass }))
        playOn(M, 3, "slide")
        local seen = frame()
        H.truthy(seen["E +"] and seen["BETWEEN 3 AND 4"], "both lines from the instrument")
        H.truthy(seen["PITCH TRACE"], "still the Bass view")
    end },

    { "viewKind \"lab\": the plain view draws the readout", function()
        local M, frame = bootCapturing()
        addInstrument(M.Instruments, labDef("strum", {
            getReadout = function(_, state) return state.big, "DOWN STROKE", { "FIRST LINE", "SECOND LINE" } end,
            newState = function() return { big = "3  +  5TH" } end,
        }))
        playOn(M, 2, "strum")
        local seen = frame()
        H.truthy(seen["3  +  5TH"], "the large line, from the state")
        H.truthy(seen["DOWN STROKE"], "the small line")
        H.truthy(seen["FIRST LINE"] and seen["SECOND LINE"], "further lines")
        H.truthy(seen["LEAD"], "its group in the capsule row")
        if require("src.ui.chrome").mockOpt.LAYOUT == "CORNERS" then
            H.falsy(seen["L1"] or seen["R1"], "no shoulder labels of its own: the corners leave them out")
        else
            H.truthy((seen["L1"] and seen["-"]) and (seen["R1"] and seen["-"]), "no shoulder labels of its own")
        end
        H.truthy(seen["B"] and seen["X"], "plain face labels")
    end },

    { "an instrument with no view of its own gets the plain view", function()
        local M, frame = bootCapturing()
        local def = labDef("valves")
        def.viewKind = nil
        addInstrument(M.Instruments, def)
        H.eq(require("src.ui.chrome"):viewKind(def), "lab", "falls back to the plain view")
        playOn(M, 4, "valves")
        local seen = frame()
        H.truthy(seen["VALVES"], "its name, large")
        H.truthy(seen["LEAD"], "the plain view, with its group")
    end },

    { "viewKind \"drums\" on a Drums-built instrument: the four lanes with its own labels", function()
        local M, frame = bootCapturing()
        local Drums = require("src.instruments.drums")
        addInstrument(M.Instruments, setmetatable({
            id = "hands", name = "HAND DRUMS", shortName = "HAND", lab = true, viewKind = "drums", eventClass = "drums",
            VIEW = { dpad = { UP = "PAD X", DOWN = "PAD B", LEFT = "PAD Y", RIGHT = "PAD A" }, l1 = "SOFT", r1 = "LOUD" },
        }, { __index = Drums }))
        playOn(M, 1, "hands")
        H.tap("L2"); H.tap("B"); H.tap("L2")
        local seen = frame()
        H.truthy(seen["1 HIT"], "the lanes count the hit")
        H.falsy(seen["0 HITS"], "empty drum lanes hide 0 HITS")
        H.falsy(seen["NORMAL"], "at-rest NORMAL capsule hidden")
        H.falsy(seen["REPEAT OFF"], "at-rest REPEAT OFF capsule hidden")
        H.truthy(seen["PAD X"] and seen["PAD A"], "its own D-pad labels")
        H.falsy(seen["FLAM"], "not the Drums' labels")
        H.truthy((seen["L1"] and seen["SOFT"]) and (seen["R1"] and seen["LOUD"]), "its own shoulder labels")
    end },

    { "the five library instruments keep their views and labels", function()
        local M, frame = bootCapturing()
        local expect = {
            drums = { "ACCENT", "RATCHET", "1/4", "1/8" },
            harp  = { "bVI", "IVm", "OCT -1", "OCT +1" },
            bass  = { "L5", "LEGATO", "STAC", "OCT -1", "PITCH TRACE", "GLIDE MEDIUM" },
            pad   = { "BRIGHT +", "SWELL", "OCT -1", "MOVE +" },
            lead  = { "NOTE", "PEDAL", "OCT -1" },   -- the note sky (LEAD: NOTE SKY)
        }
        for id, labels in pairs(expect) do
            playOn(M, 3, id)
            local seen = frame()
            for _, label in ipairs(labels) do
                H.truthy(seen[label], id .. " shows " .. label)
            end
        end
        playOn(M, 3, "drums")
        H.hold("L1")
        H.truthy(frame()["REPEAT 1/4"], "drums shows active repeat capsule when held")
        H.release("L1")
        playOn(M, 3, "lead")
        H.hold("L1", "R1")
        H.truthy((function(f) return f["RATE x2"] and (f["L1+R1"] or (f["L1"] and f["R1"])) end)(frame()),
            "the Lead's both-shoulders label")
        H.release("L1", "R1")
    end },

    { "LANES: a shoulder-started note lands on the tape deck row the instrument names", function()
        local M, frame = bootCapturing()
        local Chrome = require("src.ui.chrome")
        local strum = addInstrument(M.Instruments, labDef("strum", { LANES = { R1 = 1, L1 = 2 } }))
        local bass = M.Instruments.byId.bass
        H.eq(Chrome:eventRow(strum, { action = "R1", len = 0 }), Chrome.LANE_ROW[1], "R1 hit on row 1")
        H.eq(Chrome:eventRow(strum, { action = "R1", len = 200 }), Chrome.LANE_ROW[1], "R1 held note on row 1")
        H.eq(Chrome:eventRow(strum, { action = "L1", len = 0 }), Chrome.LANE_ROW[2], "L1 on row 2")
        H.truthy(Chrome.LANE_ROW[1] < Chrome.LANE_ROW[2], "row 1 is above row 2")
        H.eq(Chrome:eventRow(strum, { action = "B", len = 200 }), Chrome.RIBBON_ROW.B, "a face button keeps its own row")
        H.eq(Chrome:eventRow(strum, { action = "B", len = 0 }), Chrome.RIBBON_ROW.B, "ROWS=BUTTON puts face hits on their button row")
        Chrome:setMockOpt("ROWS", "CENTRE")
        H.eq(Chrome:eventRow(strum, { action = "B", len = 0 }), 0, "ROWS=CENTRE puts face hits on the centre line")
        -- instruments without LANES
        H.eq(Chrome:eventRow(bass, { action = "A", len = 200 }), Chrome.RIBBON_ROW.A, "Bass held note")
        H.eq(Chrome:eventRow(bass, { action = "A", open = true }), Chrome.RIBBON_ROW.A, "Bass note still held")
        H.eq(Chrome:eventRow(bass, { action = "A", len = 0 }), 0, "hit on centre line when ROWS=CENTRE")
        H.eq(Chrome:eventRow(bass, { action = "R1", len = 200 }), 0, "an action nobody names: the centre line")
        Chrome:setMockOpt("ROWS", "BUTTON")

        -- and the deck draws them
        playOn(M, 2, "strum")
        H.record(M.Looper, 2, "R1", 0.1, { len = 300 })
        H.record(M.Looper, 2, "L1", 0.3)
        H.record(M.Looper, 2, "R1", 0.6, { vel = 1.0 })
        frame()
    end },

    -- ------------------------------------------------------------------
    -- L0.4: the ERASE map on the Erase page
    -- ------------------------------------------------------------------
    { "ERASE map: a face button clears the actions it names, nothing else", function()
        local M, frame = bootCapturing()
        local L = M.Looper
        addInstrument(M.Instruments, labDef("strum", {
            LANES = { R1 = 1, L1 = 2 },
            ERASE = { B = { actions = { "R1" }, label = "DOWNSTROKES" },
                      A = { actions = { "L1" }, label = "UPSTROKES" },
                      X = { actions = { "R1", "L1" }, label = "ALL STROKES" } },
        }))
        playOn(M, 2, "strum")
        L:beginRecordingTake()
        H.record(L, 2, "R1", 0.0); H.record(L, 2, "R1", 0.25, { len = 200 })
        H.record(L, 2, "L1", 0.5); H.record(L, 2, "B", 0.75)
        H.record(L, 1, "B", 0.0)

        H.hold("L2", "R2"); H.play(0.1)
        local seen = frame()
        local function shown(part)
            for text in pairs(seen) do
                if type(text) == "string" and text:find(part, 1, true) then return true end
            end
            return false
        end
        H.truthy(shown("B - DOWNSTROKES") and shown("A - UPSTROKES") and shown("X - ALL STROKES"), "the page lists the map")
        H.falsy(seen["Undo overdub"], "the rows are in capitals")
        H.tap("B")
        H.eq(L:countTrackAction(2, "R1"), 0, "B cleared the downstrokes")
        H.eq(L:countTrackAction(2, "L1"), 1, "upstrokes untouched")
        H.eq(L:countTrackAction(2, "B"), 1, "the B note is not what B clears here")
        H.eq(L.toastText, "ERASED DOWNSTROKES (2 HITS)", "the map's label in the toast")
        H.tap("Y")
        H.eq(#L.tracks[2].events, 2, "a button the map leaves out clears nothing")
        H.eq(#L.tracks[1].events, 1, "other tracks untouched")

        -- undo works on the track as for any instrument: the take's remaining notes go
        L.undoStack = { { kind = "take", takeId = L.tracks[2].events[1].takeId, trackSlot = 2 } }
        H.tap("LEFT")
        H.eq(#L.tracks[2].events, 0, "undo removes what is left of the take")
        H.release("L2", "R2"); H.play(0.1)
    end },

    { "ERASE map: a list of actions clears them all", function()
        local M = bootSession()
        local L = M.Looper
        addInstrument(M.Instruments, labDef("strum", {
            ERASE = { X = { actions = { "R1", "L1" }, label = "ALL STROKES" } },
        }))
        playOn(M, 2, "strum")
        H.record(L, 2, "R1", 0.0); H.record(L, 2, "L1", 0.5); H.record(L, 2, "A", 0.75)
        H.hold("L2", "R2"); H.play(0.1)
        H.tap("X")
        H.eq(#L.tracks[2].events, 1, "both shoulders' notes cleared, the A note kept")
        H.eq(L.tracks[2].events[1].action, "A", "the A note")
        H.eq(L.toastText, "ERASED ALL STROKES (2 HITS)", "counted together")
        H.release("L2", "R2"); H.play(0.1)
    end },

    { "without an ERASE map a face button clears its own notes, as before", function()
        local M, frame = bootCapturing()
        local L = M.Looper
        H.record(L, 1, "B", 0.0); H.record(L, 1, "Y", 0.25); H.record(L, 1, "B", 0.5)
        H.hold("L2", "R2"); H.play(0.1)
        local seen = frame()
        H.truthy(seen["Clear pad lane"] or seen["B / A / Y / X - Clear pad lane"] or seen["CLEAR FULL TRACK"], "the usual page")
        H.truthy(seen["CLR"] and seen["B"], "the face ring names the pads")
        H.tap("B")
        H.eq(L:countTrackAction(1, "B"), 0, "B's hits cleared")
        H.eq(L:countTrackAction(1, "Y"), 1, "Y's kept")
        H.truthy(L.toastText:find("^ERASED B %(.*KICK%)"), "the pad's label in the toast: " .. L.toastText)
        H.truthy(L.toastText:find("%(2 HITS%)$"), "the count: " .. L.toastText)
        H.release("L2", "R2"); H.play(0.1)

        -- the Looper call still takes one action, and a list without a label
        H.record(L, 1, "A", 0.1); H.record(L, 1, "X", 0.2)
        L:clearTrackAction(1, "A")
        H.eq(L.toastText, "ERASED A (1 HITS)", "one action")
        L:clearTrackAction(1, { "X", "Y" })
        H.eq(L.toastText, "ERASED X + Y (2 HITS)", "a list")
        H.eq(#L.tracks[1].events, 0, "all gone")
    end },

    -- ------------------------------------------------------------------
    -- L0.5: manual held notes; Drums pad hooks and event class
    -- ------------------------------------------------------------------
    { "a manual note survives its button going up and ends on h:release(), with the right length", function()
        local M = bootSession()
        local L = M.Looper
        local Input = M.Input
        local ons, offs = 0, 0
        -- B starts a note that X ends
        addInstrument(M.Instruments, labDef("dial", {
            noteOn = function() ons = ons + 1 end,
            noteOff = function() offs = offs + 1 end,
            updateInput = function(_, _, state, _, _, hold)
                if Input.pressed.B and not (state.h and state.h:isHeld()) then
                    state.h = hold({ action = "B", vel = 0.8 }, { manual = true })
                end
                if Input.pressed.X and state.h then state.h:release() end
            end,
        }))
        playOn(M, 2, "dial")
        local state = L.tracks[2].state
        L.tracks[2].gridIndex = 5                              -- FREE: lengths as played

        H.tap("L2")                                            -- record
        H.tap("B")
        H.play(0.5)
        H.truthy(state.h:isHeld(), "still held with B up")
        H.eq(offs, 0, "no note-off yet")
        H.truthy(L.tracks[2].events[1].open, "the recording is still open")
        H.tap("X")
        H.falsy(state.h:isHeld(), "released by the instrument")
        H.eq(ons, 1, "one note-on"); H.eq(offs, 1, "one note-off")
        local ev = L.tracks[2].events[1]
        H.falsy(ev.open, "the recording is closed")
        local tps = L:getTicksPerSecond()
        H.truthy(ev.len > 0.55 * tps and ev.len < 0.70 * tps, "about 0.6 s long: " .. ev.len / tps)
        H.tap("L2")

        -- an ordinary held note still ends with its button
        addInstrument(M.Instruments, labDef("slide", {
            noteOff = function() offs = offs + 1 end,
            updateInput = function(_, _, st, _, _, hold)
                if Input.pressed.B then st.h = hold({ action = "B", vel = 0.8 }) end
            end,
        }))
        playOn(M, 3, "slide")
        offs = 0
        H.tap("B")
        H.falsy(L.tracks[3].state.h:isHeld(), "ended on button-up")
        H.eq(offs, 1, "note-off sent")
    end },

    { "a manual note ends when a page takes the controls and when the track changes", function()
        local M = bootSession()
        local L = M.Looper
        local Input = M.Input
        local offs = 0
        addInstrument(M.Instruments, labDef("dial", {
            noteOff = function() offs = offs + 1 end,
            updateInput = function(_, _, state, _, _, hold)
                if Input.pressed.B then state.h = hold({ action = "B", vel = 0.8 }, { manual = true }) end
            end,
        }))
        playOn(M, 2, "dial")
        local state = L.tracks[2].state

        H.tap("B"); H.play(0.2)
        H.truthy(state.h:isHeld(), "held")
        H.hold("SELECT"); H.play(0.3)                          -- the Track page
        H.falsy(state.h:isHeld(), "the page ended it")
        H.eq(offs, 1, "note-off sent")
        H.release("SELECT"); H.play(0.1)

        H.tap("B"); H.play(0.2)
        H.truthy(state.h:isHeld(), "held again")
        H.tap("SELECT")                                        -- next track
        H.eq(L.activeTrack, 3, "on the next track")
        H.falsy(state.h:isHeld(), "the track change ended it")
        H.eq(offs, 2, "note-off sent")
        H.eq(#M.Instruments.held[2], 0, "nothing left held")
    end },

    { "Drums pad hooks: an instrument built on Drums plays the same pads from other buttons", function()
        local M = bootSession()
        local L = M.Looper
        local Input = M.Input
        local Drums = require("src.instruments.drums")
        local MIRROR = { X = "UP", B = "DOWN", Y = "LEFT", A = "RIGHT" }
        addInstrument(M.Instruments, setmetatable({
            id = "hands", name = "HAND DRUMS", shortName = "HAND", lab = true, viewKind = "drums",
            padPressed = function(self, btn)
                -- one hit when the face button and its direction land together
                return (Input.pressed[btn] and not Input.down[MIRROR[btn]])
                    or (Input.pressed[MIRROR[btn]] and not (Input.down[btn] and not Input.pressed[btn]))
            end,
            padDown = function(self, btn) return Input.down[btn] or Input.down[MIRROR[btn]] end,
            computeExpression = function(self, state) Drums.resetExpression(self, state) end,
        }, { __index = Drums }))
        H.eq(M.Instruments.byId.hands.eventClass, "drums", "the Drums' event class comes with it")
        playOn(M, 1, "hands")
        L.tracks[1].gridIndex = 5

        H.tap("L2")
        H.tap("UP"); H.play(0.1)                               -- X's sound from the D-pad
        H.tap("B"); H.play(0.1)
        H.tap("LEFT", "DOWN"); H.play(0.1)                     -- a diagonal: two hits
        H.tap("A", "RIGHT"); H.play(0.1)                       -- face and D-pad on one pad: one hit
        H.tap("L2")
        local n = { X = 0, B = 0, Y = 0, A = 0 }
        for _, ev in ipairs(L.tracks[1].events) do n[ev.action] = n[ev.action] + 1 end
        H.eq(n.X, 1, "UP recorded as X"); H.eq(n.B, 2, "B, and DOWN as B")
        H.eq(n.Y, 1, "LEFT as Y"); H.eq(n.A, 1, "A + RIGHT together: one hit")
        H.eq(L.tracks[1].events[1].soundId, Drums:getPadSound(L.tracks[1].state, "X").id, "with X's sound")

        -- note repeat asks the hooks too: RIGHT held with R1 repeats pad A
        L:clearTrack(1)
        H.tap("L2")
        H.hold("RIGHT", "R1"); H.play(1.1); H.release("RIGHT", "R1")
        H.tap("L2")
        H.truthy(L:countTrackAction(1, "A") >= 3, "repeated hits on A: " .. L:countTrackAction(1, "A"))
    end },

    { "Drums and a Drums-class instrument keep each other's hits on a swap", function()
        local M = bootSession()
        local L = M.Looper
        local Drums = require("src.instruments.drums")
        addInstrument(M.Instruments, setmetatable({ id = "hands", name = "HAND DRUMS", shortName = "HAND", lab = true },
            { __index = Drums }))
        H.record(L, 1, "B", 0.0); H.record(L, 1, "Y", 0.25); H.record(L, 1, "A", 0.5)
        M.Instruments:swapTrackInstrument(1, "hands")
        H.eq(#L.tracks[1].events, 3, "Drums -> Hand Drums keeps the hits")
        M.Instruments:swapTrackInstrument(1, "drums")
        H.eq(#L.tracks[1].events, 3, "and back")
        M.Instruments:swapTrackInstrument(1, "bass")
        H.eq(#L.tracks[1].events, 0, "another class still starts empty")
        L:undo()
        H.eq(L.tracks[1].instrumentId, "drums", "undo brings the drums back")
        H.eq(#L.tracks[1].events, 3, "with their hits")
    end },

    -- ------------------------------------------------------------------
    -- L0.6: the fingering reader
    -- ------------------------------------------------------------------
    { "getFingering reports each of the nine fingerings, and NONE", function()
        local M = H.fresh()
        local I = M.Input
        local function frames(n) for _ = 1, n do I:update(1 / 60) end end
        H.eq(I:getFingering().id, "NONE", "nothing down")
        local nine = { B = { "B" }, A = { "A" }, X = { "X" }, Y = { "Y" },
                       BA = { "B", "A" }, AX = { "A", "X" }, XY = { "X", "Y" }, YB = { "Y", "B" },
                       ALL = { "B", "A", "X", "Y" } }
        for id, btns in pairs(nine) do
            H.hold(unpack(btns)); frames(1)
            local f = I:getFingering()
            H.eq(f.id, id, "fingering " .. id)
            H.truthy(f.changed, id .. " changed this frame")
            H.falsy(f.settled, id .. " not settled at once")
            H.eq(f.prev, "NONE", id .. " came from nothing")
            frames(3)
            H.truthy(I:getFingering().settled, id .. " settled after the window")
            H.falsy(I:getFingering().changed, id .. " no longer changing")
            H.release(unpack(btns)); frames(4)
            H.eq(I:getFingering().id, "NONE", "released")
        end
    end },

    { "three buttons and opposite pairs are OTHER", function()
        local M = H.fresh()
        local I = M.Input
        for _, btns in ipairs({ { "B", "X" }, { "A", "Y" }, { "B", "A", "X" }, { "A", "X", "Y" }, { "X", "Y", "B" }, { "Y", "B", "A" } }) do
            H.hold(unpack(btns)); I:update(1 / 60)
            H.eq(I:getFingering().id, "OTHER", table.concat(btns, "+"))
            H.release(unpack(btns)); I:update(1 / 60)
        end
    end },

    { "a pair arriving one frame apart settles as the pair, never as the single", function()
        local M = H.fresh()
        local I = M.Input
        local settledAs = {}
        local function frame()
            I:update(1 / 60)
            local f = I:getFingering()
            if f.settled and f.id ~= "NONE" then settledAs[f.id] = true end
        end
        H.hold("B"); frame()
        H.eq(I:getFingering().id, "B", "the first button alone, for one frame")
        H.hold("A"); frame()
        local f = I:getFingering()
        H.eq(f.id, "BA", "now the pair"); H.eq(f.prev, "B", "it came through B"); H.truthy(f.changed, "changed")
        for _ = 1, 6 do frame() end
        H.truthy(settledAs.BA, "settled as the pair")
        H.falsy(settledAs.B, "the single never settled")
        H.truthy(I.FINGER_SETTLE > 1 / 60, "the window is longer than one frame")
    end },

    { "four buttons arriving over three frames settle as ALL", function()
        local M = H.fresh()
        local I = M.Input
        local settledAs, order = {}, {}
        local function frame()
            I:update(1 / 60)
            local f = I:getFingering()
            if f.changed then order[#order + 1] = f.id end
            if f.settled and f.id ~= "NONE" then settledAs[f.id] = true end
        end
        H.hold("B", "A"); frame()
        H.hold("X"); frame()
        H.hold("Y"); frame()
        for _ = 1, 6 do frame() end
        H.eq(table.concat(order, " "), "BA OTHER ALL", "what it passed through")
        H.truthy(settledAs.ALL, "settled as all four")
        H.falsy(settledAs.BA or settledAs.OTHER, "nothing on the way settled")
    end },

    { "changed and prev follow a roll round the diamond", function()
        local M = H.fresh()
        local I = M.Input
        local function frames(n) for _ = 1, n do I:update(1 / 60) end end
        local function step(expectId, expectPrev)
            frames(1)
            local f = I:getFingering()
            H.eq(f.id, expectId, "fingering"); H.eq(f.prev, expectPrev, "prev of " .. expectId)
            H.truthy(f.changed, expectId .. " changed")
            frames(4)
            f = I:getFingering()
            H.truthy(f.settled, expectId .. " settled"); H.falsy(f.changed, expectId .. " steady")
            H.eq(f.prev, expectPrev, "prev stays while it is held")
        end
        H.hold("B");    step("B", "NONE")
        H.hold("A");    step("BA", "B")
        H.release("B"); step("A", "BA")
        H.hold("X");    step("AX", "A")
        H.release("A"); step("X", "AX")
        H.hold("Y");    step("XY", "X")
        H.release("X"); step("Y", "XY")
        H.hold("B");    step("YB", "Y")
        H.release("Y"); step("B", "YB")
        H.release("B"); step("NONE", "B")
    end },

    { "instrument selector uses actual instrument colors, shows descriptions, note-keep status, and picker shelf", function()
        local M, frame = bootCapturing()
        local Chrome = require("src.ui.chrome")
        local Config = require("src.config")
        local I = M.Instruments
        local L = M.Looper

        -- Every real instrument has its own color, description, and play cue
        for _, inst in ipairs(I.catalog) do
            H.truthy(Config.INST_COLORS[inst.id], inst.id .. " has INST_COLORS entry")
            H.eq(Chrome:instrumentColor(inst), Config.INST_COLORS[inst.id],
                inst.id .. " uses its own instrument color, not group color")
            H.truthy(type(inst.desc) == "string" and #inst.desc > 0, inst.id .. " has a description")
            H.truthy(type(inst.cue) == "string" and #inst.cue > 0, inst.id .. " has a play cue")
        end
        -- Verify actual instrument colors differ from old group colors on instruments like harp, strum, slide, valves
        for _, id in ipairs({ "harp", "strum", "slide", "valves" }) do
            local inst = I.byId[id]
            local ic, gc = Chrome:instrumentColor(inst), I:groupOf(inst).rgb
            H.truthy(ic[1] ~= gc[1] or ic[2] ~= gc[2] or ic[3] ~= gc[3],
                id .. " color differs from its group color")
        end

        -- Record one drum hit so we can verify note-keep vs starts-fresh messaging on the swap card
        H.tap("L2"); H.tap("B"); H.tap("L2")
        H.eq(#L.tracks[1].events, 1, "one drum hit recorded")

        H.hold("SELECT"); H.play(0.3)
        -- Step to HAND DRUMS (same eventClass "drums" -> keeps notes; same group -> shelf marks CURRENT)
        H.tap("R1")
        local seen = frame()
        H.truthy(seen["HAND DRUMS"], "swap card shows HAND DRUMS")
        H.truthy(seen["RHYTHM"], "swap card shows group")
        H.truthy(seen[I.byId.hands.cue], "swap card shows play cue")
        H.truthy(seen["KEEPS 1 NOTE"], "compatible swap tells player notes are kept")
        H.truthy(seen["NOW"], "instrument shelf marks current track instrument")
        H.truthy(seen["RELEASE SELECT TO SWAP"], "swap card shows release action")

        -- Step to BREAKS (different eventClass -> starts fresh)
        H.tap("R1")
        seen = frame()
        H.truthy(seen["BREAKS"], "swap card shows BREAKS")
        H.truthy(seen[I.byId.breaks.cue], "swap card shows BREAKS cue")
        H.truthy(seen["STARTS FRESH  ·  UNDO: L2+R2+LEFT"], "incompatible swap notes fresh start + undo")

        -- Step through the rest of the catalog back to DRUMS: every instrument renders cleanly
        for _ = 1, #I.catalog - 2 do
            H.tap("R1")
            local pending = require("src.modes").trackPage.pending
            seen = frame()
            if pending then
                local inst = I.byId[pending]
                H.truthy(seen[inst.name], "shows " .. inst.name)
                H.truthy(seen[inst.cue], "shows cue for " .. inst.id)
            end
        end
        H.eq(require("src.modes").trackPage.pending, nil, "full ring returns home")
        H.release("SELECT"); H.play(0.1)
    end },
}
