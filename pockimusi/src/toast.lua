-- ============================================================================
-- src/toast.lua — Lightweight Global Footer Toast Notification Bus
-- ============================================================================

local Toast = {
    text = "READY - TAP [SELECT] TO SWITCH TRACKS",
    timer = 2.5,
    DEFAULT_TIME = 2.5,
}

function Toast:show(msg, duration)
    self.text = msg
    self.timer = duration or self.DEFAULT_TIME
end

function Toast:update(dt)
    if self.timer > 0 then
        self.timer = self.timer - (dt or 0)
        if self.timer < 0 then self.timer = 0 end
    end
end

return Toast
