-- ============================================================================
-- src/toast.lua — Lightweight Global Footer Toast Notification Bus
--
-- Durations by kind (Phase O3):
--   blip  (1.2 s)  small confirmations (patch, tempo, mute, pattern, chord step)
--   state (2.0 s)  things you can't see elsewhere (undo, song mode, swap, restore)
--   warn  (3.0 s)  destructive clears, errors, confirm prompts, blocked actions
--
-- An optional unified hint spec ({ g = ..., w = ..., how = ... }) renders as
-- real keycap / D-pad / face glyphs beside the toast text on the floor.
-- ============================================================================

local Toast = {
    KINDS = {
        blip  = 1.2,
        state = 2.0,
        warn  = 3.0,
    },
    DEFAULT_KIND = "state",
    DEFAULT_TIME = 2.0,

    text     = "",
    timer    = 0,
    duration = 2.0,
    kind     = "state",
    hint     = nil,

    -- Reusable unified hint specs (zero allocation per toast)
    HINT_UNDO   = { g = { { "cap", { "L2", "R2" } }, "+", { "dpad", "L" } }, w = "UNDO", how = "hold" },
    HINT_REC_S  = { g = { { "cap", { "L2" } } }, w = "RECORD ON S" },
    HINT_PLAY_S = { g = { { "cap", { "START" } } }, w = "REPLAY" },
    HINT_STAMP  = { g = { { "face", "X" } }, w = "STAMP" },
    HINT_WRITE  = { g = { { "dpad", "UDLR" }, "+", { "face", "B" } }, w = "WRITE" },
    HINT_COPY_Y = { g = { { "face", "Y" } }, w = "CONFIRM" },
    HINT_SOUND  = { g = { { "cap", { "SELECT" } } }, w = "SOUND", how = "hold" },
}

function Toast:show(msg, kindOrDuration, hint)
    local kind, dur = self.DEFAULT_KIND, self.DEFAULT_TIME
    if type(kindOrDuration) == "string" and self.KINDS[kindOrDuration] then
        kind = kindOrDuration
        dur = self.KINDS[kind]
    elseif type(kindOrDuration) == "number" then
        dur = kindOrDuration
    end
    self.text     = msg or ""
    self.kind     = kind
    self.duration = dur
    self.timer    = dur
    self.hint     = hint
end

function Toast:update(dt)
    if self.timer > 0 then
        self.timer = self.timer - (dt or 0)
        if self.timer <= 0 then
            self.timer = 0
            self.hint  = nil
        end
    end
end

return Toast
