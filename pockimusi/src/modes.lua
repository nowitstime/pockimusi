-- ============================================================================
-- src/modes.lua — Global modes and modifier combos (SPEC §3.4–3.6)
--
-- Each frame: record latch (L2) → resolve the mode → run that mode's handler
-- → taps (SELECT, START) and always-on combos. Returns whether the active
-- instrument should ignore the controls this frame.
-- ============================================================================

local Config      = require("src.config")
local Theory      = require("src.theory")
local Input       = require("src.input")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Menu        = require("src.menu")
local Song        = require("src.song")

local clamp = Config.clamp

local Modes = {
    -- NORMAL, REC_LATCH, REC_HOLD, NEW, ERASE, MIX, TRACK, TRANSPORT, FX,
    -- MENU_HOLD (SELECT + START held, counting up), MENU (src/menu.lua)
    current  = "NORMAL",
    previous = "NORMAL",

    -- Page state (read by Chrome)
    -- pending = instrument id previewed with L1/R1, applied on SELECT release
    -- picker  = { key, timer }: the list picker is open for the row `key`
    -- previewIn = seconds until the sound row `previewRow` is previewed
    -- browsing = L1/R1 opened the instrument shelf; it stays up, on the current
    -- instrument too, until a row or an effect is used
    trackPage = { row = 1, browsing = false, pending = nil, pendingSlot = nil, picker = nil, previewIn = nil, previewRow = nil, previewCustom = false },
    mixTrack  = 1,                       -- 1..4 = track, 5 = master

    -- Timings (seconds)
    TAP_MAX       = 0.25,                -- shorter than this = a tap
    TRACK_HOLD    = 0.18,                -- SELECT held this long opens the Track page
    TRANSPORT_HOLD = 0.22,               -- START held this long opens Transport
    DOUBLE_TAP    = 0.32,                -- two START taps within this = reset playhead
    NEW_HOLD      = 1.0,                 -- L2 + R2 + SELECT held this long = fresh session
    PICKER_HOLD   = 1.2,                 -- the list picker stays this long after the last change
    PREVIEW_SETTLE = 0.15,               -- held scrolling: preview the sound after this pause

    -- Count-in (SPEC §3.5): a record tap arms recording; it latches at `target`
    arm = nil,                           -- { target = tick, dist = ticks still to go }
    COUNT_MIN_BEATS = 2,                 -- a bar line nearer than this: use the one after
    COUNT_EARLY = 120,                   -- recording opens this many ticks before the bar line

    -- Recording passes: a new take every full loop, so undo removes one pass
    recPass = nil,                       -- { elapsed = ticks, lastTick }

    newHold = 0.0,                       -- seconds the fresh-session combo has been held
    newFired = false,                    -- fired during this hold (once per hold)
    menuHoldTime = 0.0,                  -- seconds MENU_HOLD has been active this press
}

local FACE = { "B", "A", "Y", "X" }
local MUTE_BUTTON = { B = 1, A = 2, Y = 3, X = 4 }

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local function setLiveFx(stutter, half, duck, crush)
    Synth:setLiveFx(stutter, half, duck, crush)
end

-- R2 + face: mute / unmute. In song mode it lands on the next bar.
local function face_mutes()
    for btn, slot in pairs(MUTE_BUTTON) do
        if Input.pressed[btn] then
            if Song:isOn() then Song:queueMute(slot) else Looper:toggleMute(slot) end
        end
    end
end

local function setMaster(v)
    Synth:setMasterVolume(v)
end

-- ---------------------------------------------------------------------------
-- Record: tap L2 = latch on/off, hold L2 = record while held (SPEC §4)
-- ---------------------------------------------------------------------------
local function cancelCountIn(toast)
    if not Modes.arm then return end
    Modes.arm = nil
    Looper.counting = false
    if toast then Looper:showToast(toast, "blip") end
end

-- Arm recording: it starts at the next bar line (the one after, if that is
-- very close). From a paused clock, start one bar before the loop's start.
local function startCountIn()
    local loop, bar = Looper:getLoopTicks(), Looper.PPQN * 4
    local target
    if not Looper.playing then
        Looper:seek((loop - bar) / loop)
        Looper:setPlaying(true)
        Synth:trigger("perc_wood", 5, 0.55, 0.8)        -- the first count
        target = 0
    else
        local nextBar = (math.floor(Looper.tick / bar) + 1) * bar
        if nextBar - Looper.tick < Modes.COUNT_MIN_BEATS * Looper.PPQN then nextBar = nextBar + bar end
        target = nextBar % loop
    end
    Modes.arm = { target = target, dist = (target - Looper.tick) % loop }
    Looper.counting = true
    Looper:showToast("COUNT-IN: RECORD STARTS ON THE BAR (TAP L2 TO CANCEL)", "state")
end

-- Beats left in the count-in (for the top bar), or nil
function Modes:countInBeats()
    if not self.arm then return nil end
    return math.max(1, math.ceil(self.arm.dist / Looper.PPQN))
end

function Modes:cancelCountIn()
    if self.arm then cancelCountIn() end
end

local function updateCountIn()
    local arm = Modes.arm
    if not arm then return end
    if not Looper.playing then return cancelCountIn("COUNT-IN CANCELLED") end
    local loop = Looper:getLoopTicks()
    local dist = (arm.target - Looper.tick) % loop
    -- nearly there, or already past it (the distance jumped back up)
    if dist <= Modes.COUNT_EARLY or dist > arm.dist + loop * 0.5 then
        cancelCountIn()
        Input.recLatched = true
        Looper:beginRecordingTake()
        Modes.takeFrom = Looper.currentTakeId
        Looper:showToast("[REC] RECORD LATCHED (TAP L2 TO STOP)", "state")
    else
        arm.dist = dist
    end
end

-- While recording, every full loop since it began starts a new take
local function updateRecPass()
    if not Input:isRecording() then
        Modes.recPass = nil
        return
    end
    local pass = Modes.recPass
    if not pass then
        Modes.recPass = { elapsed = 0.0, lastTick = Looper.tick }
        return
    end
    local loop = Looper:getLoopTicks()
    local d = (Looper.tick - pass.lastTick) % loop
    if d < loop * 0.5 then pass.elapsed = pass.elapsed + d end     -- stutter jumps back don't count
    pass.lastTick = Looper.tick
    if pass.elapsed >= loop then
        pass.elapsed = pass.elapsed - loop
        Looper:beginRecordingTake()
    end
end

-- Recording on a track whose FOLLOW is off while chords are set: its notes
-- won't move with the chords. A warning, or nil.
function Modes:followWarning()
    local def, state, track = Instruments:getTrackInstrument(Looper.activeTrack)
    if not state or state.follow ~= false or not track or track.isLane then return nil end
    local hasRow = false
    for _, row in ipairs(Instruments:getSoundRows(def, state)) do
        if row.key == "FOLLOW" then hasRow = true end
    end
    if not hasRow or not require("src.harmony"):source() then return nil end
    return "FOLLOW OFF - THESE NOTES STAY PUT WHEN THE CHORDS CHANGE"
end

-- "RECORD STOPPED - 12 NOTES": what the recording kept, every take since L2
-- started it
function Modes:stoppedToast()
    if not self.takeFrom then return "RECORD STOPPED" end
    local n = Looper:countTakeNotes(self.takeFrom)
    if n == 0 then return "RECORD STOPPED - NO NOTES" end
    return string.format("RECORD STOPPED - %d NOTE%s", n, n == 1 and "" or "S")
end

-- After a take that kept notes, the floor shows how to undo it for a while
-- (src/ui/chrome/corners.lua). It goes at the next take, once undo is used,
-- or when the time runs out.
Modes.UNDO_HINT_TIME = 8
Modes.undoHint = 0
local function offerUndo()
    if Modes.takeFrom and Looper:countTakeNotes(Modes.takeFrom) > 0 then
        Modes.undoHint = Modes.UNDO_HINT_TIME
        Modes.undoDepth = #Looper.undoStack
    end
end

local BLOCKING_REC_MODES = {
    MENU = true, NEW = true, ERASE = true, MENU_HOLD = true,
    MIX = true, TRACK = true, TRANSPORT = true,
}

local function updateRecord()
    if Menu:isActive() then
        if Modes.arm then cancelCountIn() end
        return                                     -- L2 and count-in do nothing in the menu
    end
    updateCountIn()
    updateRecPass()
    if BLOCKING_REC_MODES[Modes:resolve()] then
        if Input.down.L2 or Input.pressed.L2 then Input.comboUsed.L2 = true end
        return
    end
    if Input.pressed.L2 then
        Modes.undoHint = 0
        Looper:beginRecordingTake()
        -- the first take of this recording (RECORD STOPPED counts from it)
        if not Input.recLatched and not Modes.arm then Modes.takeFrom = Looper.currentTakeId end
        Modes.warned = Modes:followWarning()
        if Modes.warned then Looper:showToast(Modes.warned, "warn") end
    end
    if not Input.released.L2 then return end

    local used = Input.comboUsed.L2
    -- Song mode: L2 on S rolls the song tape; L2 anywhere stops it
    if not used and Input.l2HoldTime < Modes.TAP_MAX and (Song.recording or Song.armed) then
        Song:stopRecording()
        return
    end
    if not used and Input.l2HoldTime < Modes.TAP_MAX and Song.page and Song:isOn() and not Input.recLatched then
        Song:startRecording()
        return
    end
    if not used and Input.l2HoldTime < Modes.TAP_MAX then
        if Modes.arm then
            cancelCountIn("COUNT-IN CANCELLED")
        elseif not Input.recLatched and Looper.countIn then
            startCountIn()
        else
            Input.recLatched = not Input.recLatched
            Looper:showToast(
                Input.recLatched and (Modes.warned or "[REC] RECORD LATCHED (TAP L2 TO STOP)") or Modes:stoppedToast(),
                Input.recLatched and Modes.warned and "warn" or "state")
            if not Input.recLatched then offerUndo() end
        end
    elseif not used and Input.recLatched and Input.l2HoldTime >= Modes.TAP_MAX then
        -- Releasing a held punch-in also clears the latch
        Input.recLatched = false
        Looper:showToast(Modes:stoppedToast(), "state")
        offerUndo()
    elseif not used and Input.l2HoldTime >= Modes.TAP_MAX then
        offerUndo()                                 -- the end of a held take
    end
end

-- ---------------------------------------------------------------------------
-- Mode resolution (strict priority)
-- ---------------------------------------------------------------------------
function Modes:resolve()
    local d = Input.down
    if Menu:isActive() then return "MENU" end
    if d.L2 and d.R2 and d.SELECT then return "NEW" end
    if d.L2 and d.R2 then return "ERASE" end
    if d.SELECT and d.START then
        -- On the Clock page a quick SELECT tap still changes track; only a
        -- SELECT held past a tap counts towards the menu. Once MENU_HOLD has
        -- started, never let START crossing TRANSPORT_HOLD yank us into Clock.
        if self.current == "TRANSPORT" and Input.selectHoldTime < self.TAP_MAX then
            return "TRANSPORT"
        end
        return "MENU_HOLD"
    end
    if d.SELECT and d.R2 then return "MIX" end
    if d.SELECT and Input.selectHoldTime >= self.TRACK_HOLD
            and (not Input.comboUsed.SELECT or self.current == "TRACK") then
        return "TRACK"
    end
    if d.START and Input.startHoldTime >= self.TRANSPORT_HOLD
            and (not Input.comboUsed.START or self.current == "TRANSPORT") then
        return "TRANSPORT"
    end
    if d.R2 then return "FX" end
    if d.L2 and not Input.comboUsed.L2 then return "REC_HOLD" end
    if Input.recLatched then return "REC_LATCH" end
    return "NORMAL"
end

-- ---------------------------------------------------------------------------
-- Mode handlers: each returns true when it owns the frame (no taps, no
-- always-on combos, instrument blocked).
-- ---------------------------------------------------------------------------
local handlers = {}

-- What a face button clears on the Erase page: its own notes, or what the
-- instrument's ERASE map gives it ({ B = { actions = { "R1" }, label =
-- "DOWNSTROKES" } }; a button the map leaves out clears nothing).
-- Returns actions, label, or nil.
function Modes:eraseTarget(def, state, btn)
    if def.ERASE then
        local entry = def.ERASE[btn]
        if not entry then return nil end
        return entry.actions, entry.label
    end
    return btn, def.getActionLabel and def:getActionLabel(state, btn) or btn
end

-- L2 + R2: erase a pad, undo a take, clear the track
function handlers.ERASE(ctx)
    Input.comboUsed.L2, Input.comboUsed.R2 = true, true
    local tIdx = Looper.activeTrack
    -- On S the Erase page works on the queue: B takes the last one out, X empties it
    if Song.page then
        if Input.pressed.B then
            local slot = Song:popQueue()
            Looper:showToast(slot and (slot .. " REMOVED FROM QUEUE") or "QUEUE IS EMPTY", slot and "blip" or "warn")
        elseif Input.pressed.X then
            Song:clearQueue()
            Looper:showToast("QUEUE CLEARED", "blip")
        end
        if Input.pressed.LEFT or Input.pressed.L1 then Song:undo() end
        if Input.pressed.START then
            Song:clearSong()
            Looper:showToast("SONG CLEARED", "state")
            Input.comboUsed.START = true
        end
        return true
    end
    for _, btn in ipairs(FACE) do
        if Input.pressed[btn] then
            local actions, label = Modes:eraseTarget(ctx.def, ctx.state, btn)
            if actions then Looper:clearTrackAction(tIdx, actions, label) end
        end
    end
    if Input.pressed.LEFT or Input.pressed.L1 then
        Instruments:releaseAll()      -- held notes end on the instrument that started them
        Looper:undo()
        local Stats = package.loaded["src.stats"]
        if Stats then Stats:find("UNDO") end
    end
    if Input.pressed.START then
        Looper:clearTrack(tIdx)
        Input.comboUsed.START = true
    end
    return true
end

-- L2 + R2 + SELECT held: a fresh session after NEW_HOLD seconds (once per
-- hold). Clears every track's notes and mutes, keeps the setup; undoable.
function handlers.NEW(ctx, dt)
    Input.comboUsed.L2, Input.comboUsed.R2, Input.comboUsed.SELECT = true, true, true
    Modes.trackPage.pending, Modes.trackPage.pendingSlot = nil, nil
    Modes.trackPage.picker, Modes.trackPage.previewIn = nil, nil
    if Modes.previous ~= "NEW" then
        Modes.newHold, Modes.newFired = 0.0, false
    end
    Modes.newHold = Modes.newHold + (dt or 0)
    if not Modes.newFired and Modes.newHold >= Modes.NEW_HOLD then
        Modes.newFired = true
        Instruments:releaseAll()
        Looper:freshSession()
    end
    return true
end

-- SELECT + START held: the menu opens once MENU_HOLD has lasted Menu.HOLD seconds
function handlers.MENU_HOLD(ctx, dt)
    Input.comboUsed.SELECT, Input.comboUsed.START = true, true
    if Modes.previous == "MENU_HOLD" then
        Modes.menuHoldTime = Modes.menuHoldTime + (dt or 0)
    end
    if Modes.menuHoldTime >= Menu.HOLD then
        -- a swap previewed on the Track page is dropped, not applied
        Modes.trackPage.pending, Modes.trackPage.pendingSlot = nil, nil
        Modes.trackPage.picker, Modes.trackPage.previewIn = nil, nil
        Instruments:releaseAll()
        Menu:openMenu()
    end
    return true
end

-- The menu is up: it reads the buttons (src/menu.lua)
-- (L2 and R2 are not marked used: that mark only clears on their next
-- press, and a stale L2 mark would swallow every SELECT tap after the menu.
-- updateRecord skips L2 while the menu is active instead.)
function handlers.MENU(ctx, dt)
    Input.comboUsed.SELECT, Input.comboUsed.START = true, true
    Menu:update(dt)
    return true
end

-- SELECT + R2: mix page
function handlers.MIX()
    Input.comboUsed.SELECT, Input.comboUsed.R2 = true, true
    Modes.trackPage.pending, Modes.trackPage.pendingSlot = nil, nil
    Modes.trackPage.picker, Modes.trackPage.previewIn = nil, nil

    if Input.pressed.LEFT then
        Modes.mixTrack = ((Modes.mixTrack - 2) % 5) + 1
    elseif Input.pressed.RIGHT then
        Modes.mixTrack = (Modes.mixTrack % 5) + 1
    end

    local step = (Input.repeated.UP and 0.08) or (Input.repeated.DOWN and -0.08) or 0
    if step ~= 0 then
        if Modes.mixTrack <= 4 then
            local trk = Looper.tracks[Modes.mixTrack]
            trk.volume = clamp(trk.volume + step, 0.0, 1.0)
        else
            setMaster(Synth.masterVolume + step)
        end
    end

    face_mutes()

    local trim = (Input.pressed.L1 and -0.1) or (Input.pressed.R1 and 0.1) or nil
    if trim then
        setMaster(Synth.masterVolume + trim)
    end
    return true
end

-- Hold SELECT: Track page = sound.
--   UP / DOWN     row cursor (the instrument's rows, then the four effects)
--   LEFT / RIGHT  change the selected row; holding repeats
--   L1 / R1       preview another instrument; the swap happens on SELECT release
--   face tap      effect on / off, and the cursor jumps to that effect's row
function handlers.TRACK(ctx, dt)
    Input.comboUsed.SELECT = true
    local page = Modes.trackPage
    -- On S: the song's rows (src/song.lua)
    if Song.page then
        local rows = Song:rows()
        if Modes.previous ~= "TRACK" then page.row = 1 end
        page.row = clamp(page.row, 1, #rows)
        if Input.repeated.UP or Input.repeated.DOWN then
            page.row = Input.repeated.UP and ((page.row - 2) % #rows) + 1 or (page.row % #rows) + 1
            Song.confirmRow = nil
        end
        if Input.pressed.L1 then Song:moveCursor(-1) end
        if Input.pressed.R1 then Song:moveCursor(1) end
        local delta = (Input.repeated.LEFT and -1) or (Input.repeated.RIGHT and 1) or nil
        if delta then Song:cycleRow(rows[page.row].key, delta) end
        return true
    end
    local def, state = ctx.def, ctx.state
    local track = Looper.tracks[Looper.activeTrack]
    local rows = Instruments:getSoundRows(def, state, track)

    if Modes.previous ~= "TRACK" then
        page.row = (def.getDefaultSoundRow and def:getDefaultSoundRow(state)) or 1
        page.browsing = false
        page.picker, page.previewIn, page.previewCustom = nil, nil, false
    end
    page.row = clamp(page.row, 1, #rows)

    -- Instrument: L1 / R1 only preview; the swap happens on SELECT release.
    -- Track C is always the chord lane.
    if track.isLane and (Input.pressed.L1 or Input.pressed.R1) then
        Looper:showToast("TRACK C IS ALWAYS CHORDS", "warn")
    elseif Input.pressed.L1 or Input.pressed.R1 then
        page.browsing = true
        local from = page.pending or track.instrumentId
        local nextId = Instruments:stepInstrumentId(from, Input.pressed.L1 and -1 or 1)
        page.picker, page.previewIn, page.previewCustom = nil, nil, false
        if nextId == track.instrumentId then
            page.pending, page.pendingSlot = nil, nil
        else
            page.pending, page.pendingSlot = nextId, track.slot
        end
    end
    -- A previewed swap shows its card in place of the rows, so they wait
    if page.pending then return true end

    -- Effects on the face buttons: toggle on/off and jump directly to that slot's primary param
    for _, btn in ipairs({ "X", "Y", "A", "B" }) do
        if Input.pressed[btn] and not def.NO_FX then
            page.fxBtn = btn
            page.browsing = false
            Looper:toggleTrackFx(Looper.activeTrack, btn)
            for i, row in ipairs(rows) do
                if row.key == "FX_" .. btn then page.row = i; break end
            end
            page.picker, page.previewIn, page.previewCustom = nil, nil, false
        end
    end

    if Input.repeated.UP or Input.repeated.DOWN then
        page.row = Input.repeated.UP and ((page.row - 2) % #rows) + 1 or (page.row % #rows) + 1
        page.browsing = false
        page.picker, page.previewIn, page.previewCustom = nil, nil, false
    end

    -- LEFT / RIGHT: change the selected row. A press previews a sound at once;
    -- held scrolling previews only once it settles.
    local delta = (Input.repeated.LEFT and -1) or (Input.repeated.RIGHT and 1) or nil
    if delta then
        page.browsing = false
        local row = rows[page.row]
        local quiet = not (Input.pressed.LEFT or Input.pressed.RIGHT)
        Instruments:cycleRow(def, state, page.row, delta, track, quiet)
        if row and row.items then
            page.picker = { key = row.key, timer = Modes.PICKER_HOLD }
        else
            page.picker = nil
        end
        if quiet and row and (not row.kind or row.kind == "custom_param" or row.kind == "custom_base") then
            page.previewIn = Modes.PREVIEW_SETTLE
            page.previewRow = page.row
            page.previewCustom = (row.kind == "custom_param" or row.kind == "custom_base")
        else
            page.previewIn = nil
            page.previewCustom = false
        end
    end

    if page.picker then
        page.picker.timer = page.picker.timer - (dt or 0)
        if page.picker.timer <= 0 then page.picker = nil end
    end
    if page.previewIn then
        page.previewIn = page.previewIn - (dt or 0)
        if page.previewIn <= 0 then
            page.previewIn = nil
            if page.previewCustom then
                page.previewCustom = false
                Instruments:previewCustom(def, state, track)
            elseif def.previewRowSound then
                def:previewRowSound(state, page.previewRow)
            end
        end
    end
    return true
end

-- Hold START: Transport = timing. A SELECT tap still changes track here, so
-- grid and swing can be set for each track without leaving the page.
local updateSelectTap
-- Tempo (L1 / R1): a press steps 5 BPM; held, it keeps stepping after TEMPO_REPEAT[1]
-- seconds, every TEMPO_REPEAT[2] seconds, and twice as fast after
-- TEMPO_REPEAT[3] seconds, so 60 -> 240 is a short hold, not 36 presses
Modes.TEMPO_REPEAT = { 0.4, 0.12, 1.5 }
Modes.tempoHold = { dir = 0, held = 0.0, next = 0.0 }

local function stepTempo(dir)
    Looper.bpm = clamp(Looper.bpm + dir * 5, Config.MIN_BPM, Config.MAX_BPM)
    Looper:showToast("TEMPO: " .. Looper.bpm .. " BPM", "blip")
end

-- Tempo on the shoulders: R1 up, L1 down
local function updateTempo(dt)
    local th = Modes.tempoHold
    if Input.pressed.R1 or Input.pressed.L1 then
        th.dir = Input.pressed.R1 and 1 or -1
        th.held, th.next = 0.0, Modes.TEMPO_REPEAT[1]
        stepTempo(th.dir)
        return
    end
    if th.dir == 0 then return end
    if not Input.down[th.dir > 0 and "R1" or "L1"] then
        th.dir = 0
        return
    end
    th.held = th.held + (dt or 0)
    while th.held >= th.next do
        stepTempo(th.dir)
        local rate = Modes.TEMPO_REPEAT[2]
        if th.held >= Modes.TEMPO_REPEAT[3] then rate = rate * 0.5 end
        th.next = th.next + rate
    end
end

function handlers.TRANSPORT(ctx, dt)
    Input.comboUsed.START = true
    updateSelectTap(true)
    local tIdx = Looper.activeTrack
    local lane = Looper.tracks[tIdx] and Looper.tracks[tIdx].isLane

    updateTempo(dt)

    -- D-pad = the music: LEFT / RIGHT key, UP / DOWN scale (with Y: swing)
    if Input.down.Y and lane then
        if Input.pressed.UP or Input.pressed.DOWN then
            Looper:showToast("TRACK C HAS NO SWING", "warn")
        end
    elseif Input.down.Y then
        if Input.pressed.UP then
            Looper:adjustSwing(tIdx, 0.02)
        elseif Input.pressed.DOWN then
            Looper:adjustSwing(tIdx, -0.02)
        end
    elseif Input.pressed.UP or Input.pressed.DOWN then
        Theory:cycleScale(Input.pressed.UP and 1 or -1)
        Modes.transportPicker = { key = "SCALE", timer = Modes.PICKER_HOLD }
    end

    if Input.pressed.LEFT or Input.pressed.RIGHT then
        Theory:cycleRoot(Input.pressed.RIGHT and 1 or -1)
        Modes.transportPicker = { key = "KEY", timer = Modes.PICKER_HOLD }
    end

    if Modes.transportPicker then
        Modes.transportPicker.timer = Modes.transportPicker.timer - (dt or 0)
        if Modes.transportPicker.timer <= 0 then Modes.transportPicker = nil end
    end

    if Input.pressed.B then Looper:toggleBars() end
    if Input.pressed.A then
        if lane then
            Looper:showToast("TRACK C: GRID IS ON SOUND", "warn", require("src.toast").HINT_SOUND)
        else
            Looper:cycleGridMode(tIdx)
        end
    end
    if Input.pressed.X then Looper:cycleClickMode() end
    return true
end

-- Hold R2: face = mutes, D-pad = live FX. The instrument is blocked, but taps
-- and the L2 + START clear still apply.
function handlers.FX()
    face_mutes()
    -- R2 + L1 / R1: song mode fades, from any page
    if Song:isOn() then
        if Input.down.L1 and not Input.down.R1 then Song.fadeDir = -1
        elseif Input.down.R1 and not Input.down.L1 then Song.fadeDir = 1 end
    end
    setLiveFx(Input.down.UP, Input.down.DOWN, Input.down.LEFT, Input.down.RIGHT)
    return false
end

-- ---------------------------------------------------------------------------
-- Taps and always-on combos (only when no page owns the frame)
-- ---------------------------------------------------------------------------
function updateSelectTap(fromTransport)
    if not Input.released.SELECT then return end
    if not Input.comboUsed.SELECT and not Input.comboUsed.L2 and Input.selectHoldTime < Modes.TAP_MAX then
        -- 1 -> 2 -> 3 -> 4 -> C (the chord lane) -> 1.
        -- On TRANSPORT (Clock page), always cycle through every track (1..4, C)
        -- even in song mode so grid and swing on tracks 1-4 remain reachable.
        if fromTransport then
            if Song.page then
                Song:leavePage(1)
            else
                Looper.activeTrack = (Looper.activeTrack % #Looper.tracks) + 1
            end
            return
        end
        -- In song mode the face buttons on S reach the tracks, so SELECT goes
        -- home to S, and from S to track C (the one track the face buttons don't reach).
        if Song:isOn() then
            if Song.page then
                Song:leavePage(Looper.LANE)
            else
                Song:goToPage()
            end
            return
        end
        Looper.activeTrack = (Looper.activeTrack % #Looper.tracks) + 1
    end
end

local function updateStartTap()
    if not (Input.released.START and not Input.comboUsed.START and not Input.down.L2
            and not Input.down.SELECT and Input.startHoldTime < Modes.TAP_MAX) then
        return
    end
    local now = love.timer.getTime()
    local double = (now - Input.lastStartTapTime) < Modes.DOUBLE_TAP
    -- A double tap goes back to the top and keeps the clock as it was before
    -- the first tap: from playing it plays from the top, from paused it
    -- waits there, paused (the first tap's brief start is undone)
    local resume = Input.startTapWasPlaying
    -- Song mode with a song: a double tap goes to the song's top (a single
    -- tap pauses and carries on, as always)
    if double and Song:isOn() and Song:hasSong() then
        Song:playFromTop()
        if not resume then
            Looper:setPlaying(false)
            Looper:showToast("AT THE TOP OF THE SONG - PAUSED", "blip")
        end
        Input.lastStartTapTime = now
        return
    end
    if double then
        -- Back to bar 1.1 from silence: whatever is still ringing (a stuck
        -- note, echo and reverb tails) stops
        Instruments:releaseAll()
        Looper:silenceAll()
        Synth:panic()
        Looper:resetPlayhead()
        Looper:setPlaying(resume)
        Looper:showToast(resume and "PLAYHEAD RESET TO BAR 1.1 - ALL SOUND CLEARED"
            or "PLAYHEAD AT BAR 1.1 - PAUSED", "blip")
        Input.lastStartTapTime = now       -- (a third quick tap resets again)
        return
    end
    Input.startTapWasPlaying = Looper.playing
    Looper:setPlaying(not Looper.playing)
    Input.lastStartTapTime = now
end

-- L2 + START: clear the active track (ignored on the S page so it never
-- silently clears a hidden track with no undo)
local function updateClearCombo()
    if Input.down.L2 and Input.pressed.START then
        Input.comboUsed.L2, Input.comboUsed.START = true, true
        if Song.page then return true end
        Looper:clearTrack(Looper.activeTrack)
        return true
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Frame entry point
-- ---------------------------------------------------------------------------
-- Apply a previewed instrument swap once SELECT is let go cleanly from TRACK
local function applyPendingSwap()
    local page = Modes.trackPage
    if page.pending and Input.released.SELECT then
        if Modes.current == "TRACK" and not Input.down.START and not Input.down.R2 then
            Instruments:swapTrackInstrument(page.pendingSlot, page.pending)
            page.row = 1
        end
        page.pending, page.pendingSlot = nil, nil
        page.picker, page.previewIn = nil, nil
    end
end

-- Is the instrument shelf up on the Track page?
function Modes:browsingInstruments()
    return (self.trackPage.pending or self.trackPage.browsing) and true or false
end

function Modes:update(dt)
    updateRecord()
    if self.undoHint > 0 then
        self.undoHint = self.undoHint - dt
        if #Looper.undoStack < (self.undoDepth or 0) then self.undoHint = 0 end
    end
    applyPendingSwap()

    self.previous = self.current
    self.current = self:resolve()
    if self.current ~= "TRACK" and self.trackPage.pending then
        -- Leaving TRACK for MENU_HOLD, MIX, NEW, etc. cancels any previewed swap
        self.trackPage.pending, self.trackPage.pendingSlot = nil, nil
        self.trackPage.picker, self.trackPage.previewIn = nil, nil
    end
    if self.current == "MENU_HOLD" and self.previous ~= "MENU_HOLD" then
        self.menuHoldFrom = self.previous
        self.menuHoldTime = 0.0
    elseif self.current ~= "MENU_HOLD" then
        self.menuHoldFrom = nil
        self.menuHoldTime = 0.0
    end

    -- A quick SELECT + START tap (let go before the menu opens): to S
    if self.previous == "MENU_HOLD" and self.current ~= "MENU_HOLD"
            and not handlers[self.current] and not Menu:isActive() then
        Song:goToPage()
    end

    if self.current ~= "FX" then
        setLiveFx(Song:playbackFx())          -- the song's recorded FX, or none
    end
    if self.current ~= "TRANSPORT" then
        self.transportPicker = nil
    end

    local def, state = Instruments:getTrackInstrument(Looper.activeTrack)
    local handler = handlers[self.current]
    local blocked = false
    if handler then
        blocked = true
        if handler({ def = def, state = state }, dt) then
            Input:clearReleasedCombos()
            return true
        end
    end

    -- The S page owns the play controls (src/song.lua)
    if Song.page and not handler then
        Song:updatePage(dt)
        blocked = true
    end

    updateSelectTap()
    updateStartTap()
    if updateClearCombo() then blocked = true end

    Input:clearReleasedCombos()
    return blocked
end

return Modes
