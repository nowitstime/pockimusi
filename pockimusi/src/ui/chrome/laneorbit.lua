-- ============================================================================
-- src/ui/chrome/laneorbit.lua — Track C's page, round 9: ORBIT and GRID
-- (part of src/ui/chrome.lua: adds methods to the Chrome table)
--
-- TESTING > CHORDS: VIEW picks the middle of the stage (CLASSIC is the chart
-- in src/ui/chrome/lane.lua):
--   ORBIT  the lane as a ring that the playhead goes round; one arc a chord,
--          its length its time; the hand (what B puts down) in the middle
--   GRID   every box in rows of four; a held chord is drawn as a line; the
--          hand under it
-- Both show where B lands (a bright edge; stopped, an outline and L1 / R1),
-- ghosts (dashed) for a chord about to go down, a change waiting for the
-- line, or the progression the list points at, and the playhead.
--
-- The compass (src/ui/chrome/dpad.lua) gets the lane's chords as a
-- constellation (CHORDS: STARS) and the fit glow (CHORDS: FIT) from
-- Chrome:laneCompassDeco.
-- ============================================================================

local Config = require("src.config")
local Theory = require("src.theory")
local Input  = require("src.input")
local Looper = require("src.looper")

local math_floor = math.floor
local math_min   = math.min
local math_max   = math.max
local math_ceil  = math.ceil
local math_abs   = math.abs
local math_pi    = math.pi
local math_cos   = math.cos
local math_sin   = math.sin

local DIRS = { "NEUTRAL", "UP", "UP_RIGHT", "RIGHT", "DOWN_RIGHT", "DOWN", "DOWN_LEFT", "LEFT", "UP_LEFT" }

local function FC(b) return { "face", b } end

return function(Chrome)

local function opt(self, key) return self.mockOpt and self.mockOpt[key] end

local function listOpen(def, state) return state.wheelOpen and def.X_MODE == "LIST" end

-- ---------------------------------------------------------------------------
-- The compass: the lane's path and the fit glow
-- ---------------------------------------------------------------------------
function Chrome:laneCompassDeco(def, state, track)
    if not track or state.wheelOpen or Input.down.A then return nil end
    local stars, fit = opt(self, "CHSTARS") == "ON", opt(self, "CHFIT") == "ON"
    if not (stars or fit) then return nil end
    local deco = {}
    if fit then deco.fit = def:fitScores(state, track) end
    if stars then
        local dirs, cur, frac = def:lanePath(state, track)
        if #dirs > 0 then deco.path = { dirs = dirs, cur = cur, frac = frac } end
    end
    return deco
end

-- ---------------------------------------------------------------------------
-- The lane as spans (a chord and the boxes it holds) and ghosts
-- ---------------------------------------------------------------------------
local function spansOf(def, state, track)
    local cells = def:cells(state, track)
    local out = {}
    for b, cell in ipairs(cells) do
        local last = out[#out]
        if #cell.starts > 0 then
            local names = {}
            for i, st in ipairs(cell.starts) do names[i] = Theory:chordName(st.chord) end
            out[#out + 1] = { from = b, n = 1, chord = cell.starts[1].chord, name = table.concat(names, " "),
                              multi = #cell.starts > 1 }
        elseif cell.carry and last and last.chord then
            last.n = last.n + 1
        elseif last and not last.chord then
            last.n = last.n + 1
        else
            out[#out + 1] = { from = b, n = 1 }
        end
    end
    return out, #cells, cells
end

-- { { from, n, name } } and a kind: "list" (the list's progression), "rec" /
-- "queued" (a change waiting for the line), "aim" (where B would write)
local function ghosts(def, state, track, nBoxes)
    local out = {}
    if state.wheelOpen then
        if not (state.hover and def.X_MODE == "LIST") or state.page == "SAVE" then return out, "list" end
        local unit = def:unit(state)
        local plan = def:stampPlan(state, track, state.hover)
        for _, s in ipairs(plan) do
            local b = math_floor(s.pos / unit) + 1
            if b <= nBoxes then
                out[#out + 1] = { from = b, n = math_max(1, math_floor(s.len / unit + 0.5)),
                                  name = Theory:chordName(def:chordFor(state, s.dir, s.colour)) }
            end
        end
        return out, "list"
    end
    if Input.down.A then return out end
    local q = state.queued
    if Looper.playing and q and q.at > Looper:songTick() then
        local _, _, qi = def:boxAt(state, Looper:lanePos(q.at))
        out[1] = { from = qi + 1, n = 1, name = Theory:chordName(q.chord) }
        return out, q.rec and "rec" or "queued"
    end
    -- where B would write: while the D-pad is held, or stopped on a box
    -- with no chord of its own (so the chord under the cursor stays readable)
    local dir = Input:get8WayDirection()
    local b = def:target(state)
    local cell = def:cells(state, track)[b]
    if dir ~= "NEUTRAL" or (not Looper.playing and not (cell and cell.starts[1])) then
        out[1] = { from = b, n = 1, name = Theory:chordName(state.currentChord or def:chordFor(state, dir)) }
        return out, "aim"
    end
    return out
end

-- While the list points at a progression that will grow an empty lane or
-- change GRID, the view draws the lane as it will be after the stamp
local function asStamped(def, state, track, fn)
    if not (listOpen(def, state) and state.hover and state.page ~= "SAVE" and def:progression(state.hover)) then
        return fn(nil)
    end
    local _, grow, _, _, newGrid = def:stampPlan(state, track, state.hover)
    local bars, grid = state.bars, state.grid
    if grow then state.bars = grow end
    state.grid = newGrid
    local ok, err = pcall(fn, grow)
    state.bars, state.grid = bars, grid
    if not ok then error(err, 0) end
end

-- ---------------------------------------------------------------------------
-- The hand: B's glyph, the chord B would put down, and what happens
-- ---------------------------------------------------------------------------
local function handText(def, state, track)
    if Input.down.A then
        local ev = def:targetChord(track)
        if not ev then return nil, "NO CHORD HERE", "A + D-PAD SETS NEW CHORDS' COLOUR", "COLOUR" end
        return ev.chord, Theory:chordName(ev.chord), "COLOUR: " .. (ev.chord.colour or "TRIAD"), "COLOUR"
    end
    local chord = state.currentChord or def:chordFor(state, "NEUTRAL")
    local q = state.queued
    if Looper.playing and q and q.at > Looper:songTick() then
        return q.chord, Theory:chordName(q.chord),
            (q.rec and "RECORDED AT " or "PLAYS AT ") .. def:posLabel(Looper:lanePos(q.at)), q.rec and "REC" or "NEXT"
    end
    local _, s = def:target(state)
    local where = def:posLabel(s)
    if Looper.playing then
        if Input:isRecording() then return chord, Theory:chordName(chord), "RECORDS AT " .. where, "REC" end
        return chord, Theory:chordName(chord), where .. "  -  L2 TO KEEP IT", "LIVE"
    end
    return chord, Theory:chordName(chord), "INTO " .. where .. ", THEN STEPS ON", "STOP"
end

local function wrapLines(f, sub, maxW)
    if f:getWidth(sub) <= maxW - 4 then return { sub } end
    local a, b = sub:match("^(.-)%s+%-%s+(.*)$")
    if not a then a, b = sub:match("^(.-,)%s+(.*)$") end
    if not a then
        local mid, best = math_floor(#sub / 2), nil
        for i = 1, #sub do
            if sub:sub(i, i) == " " and (not best or math_abs(i - mid) < math_abs(best - mid)) then best = i end
        end
        if best then a, b = sub:sub(1, best - 1), sub:sub(best + 1) end
    end
    return a and { a, b } or { sub }
end

local function drawHand(self, def, state, track, col, cx, y, maxW, compact)
    local C = Config.COLORS
    local lg = love.graphics
    local chord, big, sub, kind = handText(def, state, track)
    local fontBig = compact and self.fontMed or self.fontLarge
    if fontBig:getWidth(big) > maxW - 40 then fontBig = self.fontMed end
    local glyph = (kind == "COLOUR") and { FC("A") } or { FC("B") }
    local gw = 0
    self:atHintLine(0, function() gw = self:drawUnifiedHint(0, { g = glyph, w = "" }, C.TEXT, true) end)
    local total = gw + 8 + fontBig:getWidth(big)
    local x0 = math_floor(cx - total * 0.5)
    local lh = self:lineHeight(fontBig)
    self:atHintLine(y + lh * 0.5, function() self:drawUnifiedHint(x0, { g = glyph, w = "", c = C.TEXT }, C.TEXT) end)
    lg.setFont(fontBig)
    self:setColor(kind == "COLOUR" and col or C.TEXT)
    lg.print(big, x0 + gw + 8, y)
    local sy = y + lh + 2
    if chord and kind ~= "COLOUR" then
        local num = def:numeral(chord)
        lg.setFont(self.fontTiny)
        self:setColor(Config.shade(col, 0.8))
        lg.print(num, math_floor(cx - self.fontTiny:getWidth(num) * 0.5), sy)
        sy = sy + 12
    end
    lg.setFont(self.fontTiny)
    for li, t in ipairs(wrapLines(self.fontTiny, sub, maxW)) do
        local sx = math_floor(cx - self.fontTiny:getWidth(t) * 0.5)
        if kind == "REC" and li == 1 then
            self:setColor(C.RED)
            lg.circle("fill", sx - 6, sy + 5, 2.6)
        end
        self:setColor(C.MUTED)
        lg.print(t, sx, sy)
        sy = sy + 11
    end
    -- an empty lane points at the progressions
    if def:isEmpty(track) and kind ~= "COLOUR" then
        sy = sy + 4
        local h = { g = { FC("X") }, w = def.X_MODE == "LIST" and "PROGRESSIONS" or "HOLD: PROGRESSIONS", c = C.TEXT }
        local w = 0
        self:atHintLine(0, function() w = self:drawUnifiedHint(0, h, C.TEXT, true) end)
        self:atHintLine(sy + 6, function() self:drawUnifiedHint(math_floor(cx - w * 0.5), h, C.MUTED) end)
        sy = sy + 14
    end
    return sy
end

-- The hand while the list is open: the progression's constellation, its
-- mood, its chords, its name, the chord length (L1 / R1) and what the stamp
-- does to the lane. On SAVE: the slot and the lane's chords going into it.
local function centred(self, t, cx, y, colour, alpha)
    self:setColor(colour, alpha)
    love.graphics.print(t, math_floor(cx - self.fontTiny:getWidth(t) * 0.5), y)
end

local function namesLine(self, names, maxW)
    local line = table.concat(names, "  ")
    if self.fontTiny:getWidth(line) > maxW - 4 then
        local cut = {}
        for i = 1, math_min(4, #names) do cut[i] = names[i] end
        line = table.concat(cut, "  ") .. "  ..."
    end
    return line
end

local function drawListHand(self, def, state, track, col, cx, y, maxW, compact, grow)
    local C = Config.COLORS
    local lg = love.graphics
    local name = state.hover
    local p = name and def:progression(name)
    local saving = state.page == "SAVE"
    local fontBig = compact and self.fontMed or self.fontLarge
    local sy
    if not name then
        lg.setFont(self.fontMed)
        self:setColor(C.TEXT)
        local t = "POINT AT ONE"
        lg.print(t, math_floor(cx - self.fontMed:getWidth(t) * 0.5), y)
        sy = y + self:lineHeight(self.fontMed) + 3
        lg.setFont(self.fontTiny)
        centred(self, def:onCustomPage(state) and "YOUR PROGRESSIONS, C1-C8" or "THE D-PAD LISTS THEM BY MOOD", cx, sy, C.MUTED)
        return sy + 14
    end
    if saving or not p then
        -- a slot: SAVE AS C4 / REPLACE C2, or an empty slot on STAMP
        local title = saving and ((p and "REPLACE " or "SAVE AS ") .. name) or name
        if fontBig:getWidth(title) > maxW - 20 then fontBig = self.fontMed end
        lg.setFont(fontBig)
        self:setColor(col)
        lg.print(title, math_floor(cx - fontBig:getWidth(title) * 0.5), y)
        sy = y + self:lineHeight(fontBig) + 3
        lg.setFont(self.fontTiny)
        if saving then
            local names = {}
            for i, c in ipairs(def:draft(track)) do
                if i > 8 then break end
                names[i] = Theory:chordName(def:chordFor(state, c.dir, c.colour))
            end
            centred(self, namesLine(self, names, maxW), cx, sy, C.TEXT, 0.9)
            sy = sy + 11
            local hint = (p and state.confirm == name) and "B AGAIN TO REPLACE" or (p and "USED - B TWICE REPLACES" or "B SAVES  -  X SKIPS")
            centred(self, hint, cx, sy, p and col or C.MUTED)
        else
            centred(self, "EMPTY", cx, sy, C.DIM)
            sy = sy + 11
            centred(self, "B: MAKE ONE ON CUSTOM", cx, sy, C.MUTED)
        end
        return sy + 13
    end
    local mood = def.MOODS[name] or name
    if fontBig:getWidth(mood) > maxW - 40 then fontBig = self.fontMed end
    local lh = self:lineHeight(fontBig)
    local gs = 0.26                          -- the mini constellation: 110 x gs wide
    local gw = math_floor(110 * gs)
    local total = gw + 10 + fontBig:getWidth(mood)
    local x0 = math_floor(cx - total * 0.5)
    local gcx, gcy = x0 + gw * 0.5, y + lh * 0.5
    for _, d in ipairs(DIRS) do
        local x, y2 = self:compassPoint(gcx, gcy, d, gs)
        self:setColor(col, 0.45)
        lg.polygon("fill", x, y2 - 1.1, x + 1.1, y2, x, y2 + 1.1, x - 1.1, y2)
    end
    self:drawChordPath(gcx, gcy, gs, p.dirs, nil, nil, true)
    lg.setFont(fontBig)
    self:setColor(col)
    lg.print(mood, x0 + gw + 10, y)
    sy = y + lh + 3
    local names = {}
    for i = 1, #p.dirs do
        local nm = Theory:chordName(def:chordFor(state, p.dirs[i], p.colours and p.colours[i] or nil))
        if i == 1 or nm ~= names[#names] then names[#names + 1] = nm end
    end
    lg.setFont(self.fontTiny)
    centred(self, namesLine(self, names, maxW), cx, sy, C.TEXT, 0.9)
    sy = sy + 11
    if not p.custom then
        centred(self, p.name, cx, sy, C.DIM)
        sy = sy + 13
    else
        sy = sy + 2
    end
    local bars = def:lengthOf(state, track, name)
    centred(self, "< " .. def:lengthLabel(bars) .. " >", cx, sy, C.TEXT)
    sy = sy + 11
    -- (drawn while the view shows the lane as it will be: a lane that grows
    -- says so from `grow`, as the lane here already has the new bars)
    centred(self, grow and ("LANE GROWS TO " .. grow .. " BARS") or def:stampEffect(state, track, name), cx, sy, col)
    return sy + 11
end

local function theHand(self, def, state, track, col, cx, y, maxW, compact, grow)
    if listOpen(def, state) then return drawListHand(self, def, state, track, col, cx, y, maxW, compact, grow) end
    return drawHand(self, def, state, track, col, cx, y, maxW, compact)
end

-- ---------------------------------------------------------------------------
-- GRID: every box in rows of four, a held chord drawn as a line
-- ---------------------------------------------------------------------------
local function drawGrid(self, def, state, track, col, grow)
    local C = Config.COLORS
    local lg = love.graphics
    local spans, nBoxes, cells = spansOf(def, state, track)
    local pos = Looper:lanePos()
    local running = Looper.playing
    local boxStart, boxLen, boxIdx = def:boxAt(state, pos)
    local cur = boxIdx + 1
    local per = 4
    local rows = math_ceil(nBoxes / per)
    local winRows = math_min(rows, 4)
    local firstRow = 0
    if rows > 4 then firstRow = math_floor((cur - 1) / per / 4) * 4 end
    local first = firstRow * per + 1
    local last = math_min(nBoxes, (firstRow + winRows) * per)
    local CH = { 63, 44, 34, 30 }
    local ch = CH[winRows] or 30
    local gx, gy, gw = 210, 94, 220
    local gap = 4
    local cw = (gw - (per - 1) * gap) / per
    local tBox = def:target(state)
    local gl, gkind = ghosts(def, state, track, nBoxes)
    local function cellXY(b)
        local i = b - first
        local r, c = math_floor(i / per), i % per
        return gx + c * (cw + gap), gy + r * (ch + gap)
    end
    -- a run of boxes [a, z], row by row: fn(x, y, w, firstBox, lastBox)
    local function segments(a, z, fn)
        a, z = math_max(a, first), math_min(z, last)
        local b = a
        while b <= z do
            local rowEnd = (math_floor((b - first) / per) + 1) * per + first - 1
            local e = math_min(z, rowEnd)
            local x, y = cellXY(b)
            fn(x, y, (e - b + 1) * cw + (e - b) * gap, b, e)
            b = e + 1
        end
    end
    local function nameFont(name, w)
        local f = (ch >= 40) and self.fontLarge or self.fontMed
        if f:getWidth(name) > w - 6 then f = self.fontMed end
        if f:getWidth(name) > w - 4 then f = self.fontSmall end
        if f:getWidth(name) > w - 2 then f = self.fontTiny end
        return f
    end
    local any = false
    for _, s in ipairs(spans) do
        local a, z = s.from, s.from + s.n - 1
        local playing = running and cur >= a and cur <= z and s.chord
        if s.chord then any = true end
        segments(a, z, function(x, y, w, sb, se)
            self:setColor(playing and Config.shade(col, 0.32) or (s.chord and Config.shade(col, 0.12) or C.PANEL))
            lg.rectangle("fill", x, y, w, ch, 4, 4)
            self:setColor(s.chord and Config.shade(col, playing and 0.9 or 0.45) or C.GRID)
            lg.rectangle("line", x + 0.5, y + 0.5, w - 1, ch - 1, 4, 4)
            if not s.chord then return end
            local hy = math_floor(y + ch * 0.5) + 0.5
            local nameW
            if sb == s.from then
                local nw = s.multi and w or cw
                local f = nameFont(s.name, nw)
                lg.setFont(f)
                local lhF = self:lineHeight(f)
                local showNum = ch >= 44
                local ny = y + ch * 0.5 - lhF * 0.5 - (showNum and 6 or 0)
                self:setColor(playing and C.TEXT or col)
                lg.print(s.name, math_floor(x + (nw - f:getWidth(s.name)) * 0.5), math_floor(ny))
                if showNum then
                    local num = def:numeral(s.chord)
                    lg.setFont(self.fontTiny)
                    self:setColor(playing and C.TEXT or Config.shade(col, 0.7), playing and 0.8 or 1)
                    lg.print(num, math_floor(x + (nw - self.fontTiny:getWidth(num)) * 0.5), math_floor(ny + lhF + 1))
                end
                nameW = nw
            else
                -- carried on from the row before
                self:setColor(col, playing and 0.8 or 0.45)
                lg.polygon("fill", x + 3, hy - 3, x + 7, hy, x + 3, hy + 3)
                nameW = 6
            end
            if w > nameW + 6 then
                -- held: a line to where the chord ends
                local ends = (se == s.from + s.n - 1)
                self:setColor(col, playing and 0.8 or 0.45)
                local xe = x + w - (ends and 10 or 2)
                lg.line(x + nameW - (sb == s.from and 2 or 0), hy, xe, hy)
                if ends then lg.polygon("fill", xe, hy - 3, xe + 5, hy, xe, hy + 3) end
            end
        end)
    end
    -- bar numbers, tiny: in the corner of a box on a bar line (one row: above it)
    lg.setFont(self.fontTiny)
    for b = first, last do
        local cell = cells[b]
        if cell and cell.onBar then
            local x, y = cellXY(b)
            self:setColor(C.DIM)
            if winRows > 1 then
                lg.print(tostring(cell.bar), math_floor(x + 3), math_floor(y + 1))
            else
                lg.print(tostring(cell.bar), math_floor(x + 2), gy - 12)
            end
        end
    end
    if not any and #gl == 0 then
        local t = "NO CHORDS YET"
        local _, y = cellXY(first)
        local hgt = winRows * ch + (winRows - 1) * gap
        self:setColor(C.MUTED)
        lg.print(t, math_floor(gx + (gw - self.fontTiny:getWidth(t)) * 0.5), math_floor(y + hgt * 0.5 - 5))
    end
    -- ghosts
    for _, gh in ipairs(gl) do
        local c0 = cells[gh.from]
        local there = c0 and c0.starts[1] and Theory:chordName(c0.starts[1].chord) == gh.name
        segments(gh.from, gh.from + gh.n - 1, function(x, y, w, sb)
            if not there then
                self:setColor(C.BG)
                lg.rectangle("fill", x + 1, y + 1, w - 2, ch - 2, 4, 4)
            end
            self:setColor(gkind == "rec" and C.RED or C.TEXT, gkind == "aim" and 0.7 or 0.95)
            self:dashedRect(x + 0.5, y + 0.5, w - 1, ch - 1)
            if not there and sb == gh.from then
                local f = nameFont(gh.name, cw)
                if f == self.fontLarge then f = self.fontMed end
                lg.setFont(f)
                self:setColor(C.TEXT, gkind == "aim" and 0.75 or 1)
                lg.print(gh.name, math_floor(x + (cw - f:getWidth(gh.name)) * 0.5),
                    math_floor(y + ch * 0.5 - self:lineHeight(f) * 0.5))
                if w > cw + 6 then
                    local hy = math_floor(y + ch * 0.5) + 0.5
                    self:setColor(C.TEXT, 0.5)
                    lg.line(x + cw - 2, hy, x + w - 8, hy)
                end
            end
        end)
    end
    -- where B lands: a bright top edge (and stopped, an outline and L1 / R1)
    if not state.wheelOpen and not Input.down.A and tBox >= first and tBox <= last then
        local x, y = cellXY(tBox)
        self:setColor(Input:isRecording() and C.RED or C.TEXT)
        lg.rectangle("fill", x + 4, y - 1, cw - 8, 3, 1, 1)
        if not running then
            lg.setLineWidth(2)
            self:setColor(C.TEXT)
            lg.rectangle("line", x - 1, y - 1, cw + 2, ch + 2, 5, 5)
            lg.setLineWidth(1)
            self:mockChevron(gx - 9, y + ch * 0.5, "LEFT", 3.5, C.TEXT, 0.9)
            self:mockChevron(gx + gw + 9, y + ch * 0.5, "RIGHT", 3.5, C.TEXT, 0.9)
        end
    end
    -- the playhead
    if running and cur >= first and cur <= last then
        local frac = (pos - boxStart) / boxLen
        local x, y = cellXY(cur)
        local px = x + frac * cw
        self:setColor(C.TEXT, 0.85)
        lg.line(px, y + 2, px, y + ch - 2)
        self:drawStarGlint(px, y, 4, C.TEXT, 1)
    end
    -- the hand, under a divider
    local bottom = (winRows == 1) and 196 or (gy + winRows * (ch + gap) + 2)
    self:setColor(C.GRID, 0.5)
    lg.line(236, bottom, 404, bottom)
    local hy = (winRows == 1) and 210 or bottom + 8
    theHand(self, def, state, track, col, 320, hy, gw, winRows >= 3, grow)
end

-- ---------------------------------------------------------------------------
-- ORBIT: the lane as a ring, the hand in the middle
-- ---------------------------------------------------------------------------
local function fillBand(cx, cy, r1, r2, a1, a2)
    local n = math_max(2, math_floor((a2 - a1) / 0.08))
    for i = 0, n - 1 do
        local b1 = a1 + (a2 - a1) * i / n
        local b2 = a1 + (a2 - a1) * (i + 1) / n
        love.graphics.polygon("fill",
            cx + math_cos(b1) * r2, cy + math_sin(b1) * r2, cx + math_cos(b2) * r2, cy + math_sin(b2) * r2,
            cx + math_cos(b2) * r1, cy + math_sin(b2) * r1, cx + math_cos(b1) * r1, cy + math_sin(b1) * r1)
    end
end

local function bandOutline(cx, cy, r1, r2, a1, a2)
    local pts = {}
    local n = math_max(2, math_floor((a2 - a1) / 0.08))
    for i = 0, n do
        local a = a1 + (a2 - a1) * i / n
        pts[#pts + 1] = cx + math_cos(a) * r2; pts[#pts + 1] = cy + math_sin(a) * r2
    end
    for i = n, 0, -1 do
        local a = a1 + (a2 - a1) * i / n
        pts[#pts + 1] = cx + math_cos(a) * r1; pts[#pts + 1] = cy + math_sin(a) * r1
    end
    pts[#pts + 1] = pts[1]; pts[#pts + 1] = pts[2]
    return pts
end

local function dashedArc(cx, cy, r, a1, a2)
    local step = 0.09
    local a = a1
    while a < a2 do
        love.graphics.arc("line", "open", cx, cy, r, a, math_min(a2, a + step * 0.6), 4)
        a = a + step
    end
end

local function drawOrbit(self, def, state, track, col, grow)
    local C = Config.COLORS
    local lg = love.graphics
    local spans, nBoxes, cells = spansOf(def, state, track)
    local pos = Looper:lanePos()
    local laneT = Looper:getLaneTicks()
    local running = Looper.playing
    local _, _, boxIdx = def:boxAt(state, pos)
    local cur = boxIdx + 1
    local cx, cy = 320, 194
    local r1, r2 = 64, 94
    local top = -math_pi * 0.5
    local unit = def:unit(state)
    local function ang(b) return top + 2 * math_pi * math_min(1, ((b - 1) * unit) / laneT) end
    local tBox = def:target(state)
    local gl, gkind = ghosts(def, state, track, nBoxes)

    self:setColor(C.BG)
    fillBand(cx, cy, r1, r2, 0, 2 * math_pi)
    self:setColor(Config.shade(col, 0.35))
    lg.circle("line", cx, cy, r2)
    lg.circle("line", cx, cy, r1)
    local function arcName(name, a1, b2, alpha, c)
        local mid = (a1 + b2) * 0.5
        local rr = (r1 + r2) * 0.5
        local f = (b2 - a1 > 0.9) and self.fontMed or self.fontSmall
        if b2 - a1 < 0.45 then f = self.fontTiny end
        lg.setFont(f)
        self:setColor(c, alpha)
        local tx, ty = cx + math_cos(mid) * rr, cy + math_sin(mid) * rr
        lg.print(name, math_floor(tx - f:getWidth(name) * 0.5), math_floor(ty - self:lineHeight(f) * 0.5))
    end
    local any = false
    for _, s in ipairs(spans) do
        local a1, a2 = ang(s.from), ang(s.from + s.n)
        local playing = running and cur >= s.from and cur <= s.from + s.n - 1 and s.chord
        if s.chord then
            any = true
            -- a stamp runs round the ring, filling each chord behind its star
            local to, glow, star = self:stampReveal((a1 - top) / (2 * math_pi), (a2 - top) / (2 * math_pi))
            s.hidden = not to
            local b2 = to and math_min(a2 - 0.012, top + 2 * math_pi * to)
            if b2 and b2 > a1 + 0.02 then
                self:setColor(playing and Config.shade(col, 0.42) or Config.shade(col, 0.2))
                fillBand(cx, cy, r1 + 1, r2 - 1, a1 + 0.012, b2)
                if glow > 0 then
                    self:setColor(col, 0.55 * glow * glow)
                    fillBand(cx, cy, r1 + 1, r2 - 1, a1 + 0.012, b2)
                end
            end
            if star then
                local rr = (r1 + r2) * 0.5
                self:drawStarGlint(cx + math_cos(b2) * rr, cy + math_sin(b2) * rr, 11, C.TEXT, 1)
            end
        end
        self:setColor(Config.shade(col, 0.7))
        lg.setLineWidth(1.4)
        lg.line(cx + math_cos(a1) * r1, cy + math_sin(a1) * r1, cx + math_cos(a1) * r2, cy + math_sin(a1) * r2)
        lg.setLineWidth(1)
        if s.chord and not s.hidden then
            arcName(s.name, a1, a2, 1, playing and C.TEXT or col)        -- in the middle of its arc
        end
    end
    -- box ticks on the outer edge, bar numbers outside it
    for b = 2, nBoxes do
        local a = ang(b)
        self:setColor(col, 0.22)
        lg.line(cx + math_cos(a) * (r2 - 5), cy + math_sin(a) * (r2 - 5), cx + math_cos(a) * r2, cy + math_sin(a) * r2)
    end
    lg.setFont(self.fontTiny)
    local bars = laneT / Looper.BAR_TICKS
    local step = (bars > 8) and 4 or ((bars > 4) and 2 or 1)
    for b = 1, nBoxes do
        local cell = cells[b]
        if cell and cell.onBar and ((cell.bar - 1) % step == 0) then
            local a = ang(b) + 0.06
            local rx, ry = cx + math_cos(a) * (r2 + 9), cy + math_sin(a) * (r2 + 9)
            self:setColor(C.DIM)
            local t = tostring(cell.bar)
            lg.print(t, math_floor(rx - self.fontTiny:getWidth(t) * 0.5), math_floor(ry - 5))
        end
    end
    -- ghosts
    for _, gh in ipairs(gl) do
        local a1, a2 = ang(gh.from), ang(gh.from + gh.n)
        local c0 = cells[gh.from]
        local there = c0 and c0.starts[1] and Theory:chordName(c0.starts[1].chord) == gh.name
        if not there then
            self:setColor(C.BG)
            fillBand(cx, cy, r1 + 1, r2 - 1, a1 + 0.01, a2 - 0.01)
        end
        self:setColor(gkind == "rec" and C.RED or C.TEXT, gkind == "aim" and 0.7 or 0.95)
        dashedArc(cx, cy, r2 - 1, a1 + 0.02, a2 - 0.02)
        dashedArc(cx, cy, r1 + 1, a1 + 0.02, a2 - 0.02)
        lg.line(cx + math_cos(a1 + 0.02) * (r1 + 1), cy + math_sin(a1 + 0.02) * (r1 + 1),
                cx + math_cos(a1 + 0.02) * (r2 - 1), cy + math_sin(a1 + 0.02) * (r2 - 1))
        if not there then arcName(gh.name, a1, a2, gkind == "aim" and 0.75 or 1, C.TEXT) end
    end
    -- where B lands: a pointer outside the ring (stopped, the box outlined)
    if not state.wheelOpen and not Input.down.A then
        local a = running and ang(tBox) or (ang(tBox) + ang(tBox + 1)) * 0.5
        self:setColor(Input:isRecording() and C.RED or C.TEXT)
        local ox, oy = cx + math_cos(a) * (r2 + 3), cy + math_sin(a) * (r2 + 3)
        local px, py = -math_sin(a), math_cos(a)
        lg.polygon("fill", ox, oy, ox + math_cos(a) * 7 + px * 4, oy + math_sin(a) * 7 + py * 4,
            ox + math_cos(a) * 7 - px * 4, oy + math_sin(a) * 7 - py * 4)
        if not running then
            lg.setLineWidth(2)
            self:setColor(C.TEXT)
            lg.line(bandOutline(cx, cy, r1 - 1, r2 + 1, ang(tBox), ang(tBox + 1)))
            lg.setLineWidth(1)
        end
    end
    if running then
        local a = top + 2 * math_pi * (pos / laneT)
        self:setColor(C.TEXT, 0.9)
        lg.setLineWidth(1.5)
        lg.line(cx + math_cos(a) * (r1 - 4), cy + math_sin(a) * (r1 - 4), cx + math_cos(a) * (r2 + 2), cy + math_sin(a) * (r2 + 2))
        lg.setLineWidth(1)
        self:drawStarGlint(cx + math_cos(a) * (r2 + 2), cy + math_sin(a) * (r2 + 2), 4.5, C.TEXT, 1)
    elseif not state.wheelOpen then
        self:setColor(C.TEXT, 0.9)
        lg.setFont(self.fontTiny)
        lg.print("L1", cx - r2 - 4, cy + r2 - 8)
        lg.print("R1", cx + r2 - 8, cy + r2 - 8)
    end
    local hy = listOpen(def, state) and (cy - 36) or (cy - 24)
    local endY = theHand(self, def, state, track, col, cx, hy, r1 * 2 - 18, false, grow)
    if not any and #gl == 0 and not def:isEmpty(track) then
        lg.setFont(self.fontTiny)
        local t = "NO CHORDS YET"
        self:setColor(C.DIM)
        lg.print(t, math_floor(cx - self.fontTiny:getWidth(t) * 0.5), endY + 4)
    end
end

-- Chrome:drawLaneView (src/ui/chrome/lane.lua) hands over here for ORBIT / GRID
function Chrome:drawLaneRound9(def, state, track, col, style)
    asStamped(def, state, track, function(grow)
        if style == "GRID" then
            drawGrid(self, def, state, track, col, grow)
        else
            drawOrbit(self, def, state, track, col, grow)
        end
    end)
end

end
