-- tools/bassmock.lua — Bass stage mock-ups (not game code).
-- Loaded by bassmock_shots.py: replaces Chrome:drawBassView with one of
-- four centre-display concepts, drawn from the live session state.
local Config  = require("src.config")
local Theory  = require("src.theory")
local Looper  = require("src.looper")
local Harmony = require("src.harmony")
local Input   = require("src.input")
local floor, sin, pi, min, max, abs = math.floor, math.sin, math.pi, math.min, math.max, math.abs

return function(Chrome, variant)

local C = Config.COLORS
local NN = Theory.NOTE_NAMES
local function nn(s) return NN[(floor(s + 0.5) % 12) + 1] end

local function panel(self, x, y, w, h)
    self:setColor(C.BG)
    love.graphics.rectangle("fill", x, y, w, h, 4, 4)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", x, y, w, h, 4, 4)
end

local function centred(self, font, txt, cx, y, colr, a)
    love.graphics.setFont(font)
    self:setColor(colr, a)
    love.graphics.print(txt, floor(cx - font:getWidth(txt) * 0.5), y)
end

-- The chord now and the next one, and how far to the change (0..1)
local function chords()
    local now = Harmony:chordAt(Looper.tick)
    local nxt = Harmony:nextChordAt(Looper.tick)
    local track = Harmony:source()
    local frac = 0
    if track then
        local list = Harmony:changes(track)
        local pos = Looper:lanePos(Looper:songTick())
        local prev, nextT = list[#list].tick - Looper:getLaneTicks(), nil
        for i = 1, #list do
            if list[i].tick <= pos then prev = list[i].tick else nextT = list[i].tick break end
        end
        nextT = nextT or (list[1].tick + Looper:getLaneTicks())
        frac = (pos - prev) / max(1, nextT - prev)
    end
    return now, nxt, frac
end

-- Header: note name, the line under it, the three capsules
local function header(self, def, state, col, voice, sub)
    local semis = voice and voice:getPitch()
    if not semis and state.approach then semis = def:approachPitch(state, state.approach, state.approachInto) end
    semis = semis or def:pitchFor(state, state.activeDegree or 1, 0, (Harmony:chordAt(Looper.tick)))
    centred(self, self.fontHuge, nn(semis), 320, 100, voice and C.TEXT or col)
    centred(self, self.fontTiny, sub, 320, 136, C.MUTED)
    local patch = def:getPatch(state)
    self:drawCapsuleRow(320, 152, 14, {
        { patch and patch.label or "?", C.GRID, C.PANEL_HI, col },
        { "GLIDE " .. (state.glide or "MEDIUM"), C.GRID, C.PANEL_HI, C.MUTED },
        { Harmony:followChip(state.follow), C.GRID, C.PANEL_HI, C.MUTED },
    })
end

-- What each D-pad direction plays over a chord (degree, label)
local DIRS = {
    { "UP_LEFT", -1, -1 }, { "UP", 0, -1 }, { "UP_RIGHT", 1, -1 },
    { "LEFT", -1, 0 }, { "NEUTRAL", 0, 0 }, { "RIGHT", 1, 0 },
    { "DOWN_LEFT", -1, 1 }, { "DOWN", 0, 1 }, { "DOWN_RIGHT", 1, 1 },
}
local DEG_NAME = { [1] = "ROOT", [2] = "2ND", [3] = "3RD", [4] = "4TH", [5] = "5TH", [6] = "6TH", [7] = "7TH", [8] = "OCTAVE", [-2] = "LOW 5TH" }
local CHORD_TONE = { [1] = true, [3] = true, [5] = true, [7] = true, [8] = true, [-2] = true }

-- ---------------------------------------------------------------------------
-- The chord's notes as a compass: each direction shows the note it plays now
-- ---------------------------------------------------------------------------
local function compass(self, def, state, col, cx, cy, r, chord, approachInto, dim)
    local dir = dim and "-" or Input:get8WayDirection()
    if dim then col = C.MUTED end
    self:setColor(C.GRID, 0.6)
    love.graphics.circle("line", cx, cy, r)
    love.graphics.circle("line", cx, cy, r * 0.5)
    for _, d in ipairs(DIRS) do
        local deg = def.COMPASS_DEGREE_MAP[d[1]]
        local len = (d[2] ~= 0 and d[3] ~= 0) and 0.72 or 1
        local x, y = cx + d[2] * r * len * 0.82, cy + d[3] * r * len * 0.82
        local on = (d[1] == dir)
        local tone = CHORD_TONE[deg]
        local s = def:pitchFor(state, deg, 0, chord)
        if approachInto then
            s = def:approachPitch(state, def.APPROACH_FOR[d[1]], approachInto)
            tone = true
        end
        if on then
            self:setColor(col, 0.25); love.graphics.circle("fill", x, y, 10)
            self:setColor(col); love.graphics.circle("line", x, y, 10)
        elseif tone then
            self:setColor(C.PANEL_HI); love.graphics.circle("fill", x, y, 8)
        end
        centred(self, self.fontTiny, nn(s), x, y - 6, on and C.TEXT or (approachInto and C.AMBER or (tone and col or C.DIM)))
    end
    if approachInto then
        local root = Theory:getChordDegreeSemis(approachInto, 1)
        centred(self, self.fontTiny, "INTO " .. nn(root), cx, cy + r + 4, C.AMBER)
    end
end

-- ---------------------------------------------------------------------------
-- One bar of the line as steps: bass notes by pitch, slides as links,
-- the kick underneath, chord names on top
-- ---------------------------------------------------------------------------
local function stepLane(self, def, state, col, x, y, w, h, opts)
    panel(self, x, y, w, h)
    local bar = Looper.BAR_TICKS
    local step = bar / 16
    local barStart = floor(Looper.tick / bar) * bar
    local sw = (w - 8) / 16
    local top, bot = y + 14, y + h - 12
    -- beat lines
    for i = 0, 16 do
        local lx = x + 4 + i * sw
        self:setColor(C.GRID, (i % 4 == 0) and 0.9 or 0.35)
        love.graphics.line(lx, top, lx, bot)
    end
    -- chord names where they change in this bar
    local last
    for i = 0, 15 do
        local c = Harmony:chordAt(barStart + i * step, 0)
        local name = Theory:chordName(c)
        if name ~= last then
            love.graphics.setFont(self.fontTiny)
            self:setColor(C.MUTED)
            love.graphics.print(name, floor(x + 6 + i * sw), y + 2)
            last = name
        end
    end
    -- kick hits
    local drums = Looper.tracks[1]
    for _, ev in ipairs(drums.events) do
        if ev.action == "B" and ev.tick >= barStart and ev.tick < barStart + bar then
            local i = (ev.tick - barStart) / step
            self:drawDiamond(x + 4 + (i + 0.5) * sw, bot + 5, 2.6, C.ORANGE, C.ORANGE)
        end
    end
    -- bass notes: height = pitch (low 5th at the bottom, octave at the top)
    local evs = {}
    for _, ev in ipairs(Looper.tracks[3].events) do
        if ev.tick >= barStart and ev.tick < barStart + bar and not ev.open then evs[#evs + 1] = ev end
    end
    table.sort(evs, function(a, b) return a.tick < b.tick end)
    local function yOf(s) return bot - 4 - (s + 12) / 26 * (bot - top - 8) end
    local prevEnd
    for _, ev in ipairs(evs) do
        local s = ev.approach and def:approachPitch(state, ev.approach, Harmony:nextChordAt(ev.tick))
                  or def:pitchFor(state, ev.degree or 1, ev.octave or 0, (Harmony:chordAt(ev.tick)))
        local i = (ev.tick - barStart) / step
        local n = max(0.6, (ev.len or step) / step)
        local nx, ny = x + 4 + i * sw + 1, yOf(s)
        local played = Looper.tick >= ev.tick
        local c = ev.approach and C.AMBER or col
        if prevEnd and ev.legato then
            self:setColor(col, 0.8); love.graphics.setLineWidth(1.4)
            love.graphics.line(prevEnd[1], prevEnd[2], nx, ny + 2)
            love.graphics.setLineWidth(1)
        end
        self:setColor(c, played and 1 or 0.45)
        love.graphics.rectangle("fill", nx, ny - 1, n * sw - 2, 6, 2, 2)
        if ev.action == "X" then
            self:setColor(C.TEXT); love.graphics.circle("fill", nx + 2, ny - 3, 1.3)
        end
        prevEnd = { nx + n * sw - 2, ny + 2 }
    end
    -- playhead
    local px = x + 4 + (Looper.tick - barStart) / step * sw
    self:setColor(C.TEXT, 0.9)
    love.graphics.line(px, top - 2, px, bot + 2)
end

-- ---------------------------------------------------------------------------
-- Chord strings: L5, 1, 3, 5, 8 as strings named for the chord now; the
-- sounding note glows on its string, the next chord waits at the right
-- ---------------------------------------------------------------------------
local STRINGS = { { 8, "8" }, { 5, "5" }, { 3, "3" }, { 1, "1" }, { -2, "L5" } }
local function strings(self, def, state, col, voice, x, y, w, h, now, nxt, frac)
    panel(self, x, y, w, h)
    local sounding = voice and floor(voice:getPitch() + 0.5)
    local gap = (h - 12) / (#STRINGS - 1)
    local nextX = x + w - 34
    for i, st in ipairs(STRINGS) do
        local sy = y + 6 + (i - 1) * gap
        local s = def:pitchFor(state, st[1], 0, now)
        local on = sounding and (s == sounding)
        self:setColor(on and col or C.DIM, on and 1 or 0.7)
        love.graphics.setLineWidth(on and 2 or 1)
        local pts = {}
        for px = x + 26, nextX - 6, 3 do
            local wob = on and sin((px - x) * 0.35 + love.timer.getTime() * 30) * 2.2 or 0
            pts[#pts + 1] = px; pts[#pts + 1] = sy + wob
        end
        love.graphics.line(pts)
        love.graphics.setLineWidth(1)
        love.graphics.setFont(self.fontTiny)
        self:setColor(on and C.TEXT or C.MUTED)
        love.graphics.print(st[2], x + 5, sy - 6)
        local lx = x + 46 + (i % 2) * 40
        self:setColor(C.BG)
        love.graphics.rectangle("fill", lx - 3, sy - 6, self.fontTiny:getWidth(nn(s)) + 6, 12)
        self:setColor(on and C.TEXT or col, on and 1 or 0.8)
        love.graphics.print(nn(s), lx, sy - 6)
        -- next chord's note on the same string
        local n2 = def:pitchFor(state, st[1], 0, nxt)
        self:setColor(C.MUTED, 0.5 + 0.5 * frac)
        love.graphics.print(nn(n2), nextX + 8, sy - 6)
    end
    -- the change: a bar filling towards the next chord
    self:setColor(C.GRID)
    love.graphics.line(nextX, y + 4, nextX, y + h - 4)
    self:setColor(C.AMBER)
    love.graphics.setLineWidth(2)
    love.graphics.line(nextX, y + h - 4, nextX, y + h - 4 - (h - 8) * frac)
    love.graphics.setLineWidth(1)
end

function Chrome:drawBassView(def, state, track, col)
    local voice = def:getDisplayVoice(state)
    local now, nxt, frac = chords()
    local nowName, nextName = Theory:chordName(now), Theory:chordName(nxt)

    if variant == "strings" then
        header(self, def, state, col, voice, string.format("%s OF %s  -  NEXT %s", DEG_NAME[state.activeDegree or 1] or "", nowName, nextName))
        strings(self, def, state, col, voice, 212, 172, 216, 84, now, nxt, frac)

    elseif variant == "steps" then
        header(self, def, state, col, voice, string.format("%s OF %s", DEG_NAME[state.activeDegree or 1] or "", nowName))
        stepLane(self, def, state, col, 212, 172, 216, 84)

    elseif variant == "compass" then
        local sub = state.approach and ("APPROACH  -  INTO " .. Theory:chordName(state.approachInto))
                    or string.format("%s OF %s  -  NEXT %s", DEG_NAME[state.activeDegree or 1] or "", nowName, nextName)
        header(self, def, state, col, voice, sub)
        panel(self, 212, 172, 216, 84)
        compass(self, def, state, col, 268, 210, 32, now, state.approach and state.approachInto)
        compass(self, def, state, col, 372, 210, 32, nxt, nil, true)
        centred(self, self.fontTiny, "NOW " .. nowName, 268, 244, C.MUTED)
        centred(self, self.fontTiny, "NEXT " .. nextName, 372, 244, C.DIM)
        self:setColor(C.AMBER); love.graphics.setLineWidth(2)
        love.graphics.line(306, 250, 306 + 28 * frac, 250); love.graphics.setLineWidth(1)

    elseif variant == "pick" then
        -- compass (what each direction plays now) + one bar of the line
        local sub = state.approach and ("APPROACH  -  INTO " .. Theory:chordName(state.approachInto))
                    or string.format("%s OF %s  -  NEXT %s", DEG_NAME[state.activeDegree or 1] or "", nowName, nextName)
        header(self, def, state, col, voice, sub)
        panel(self, 212, 172, 78, 84)
        compass(self, def, state, col, 251, 214, 30, now, state.approach and state.approachInto)
        stepLane(self, def, state, col, 294, 172, 134, 84)
    end
end

end
