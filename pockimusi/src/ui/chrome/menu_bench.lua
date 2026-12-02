-- ============================================================================
-- src/ui/chrome/menu_bench.lua — Audio Engine v2 Benchmark & Diagnostics Page
-- (part of src/ui/chrome.lua: adds Chrome:drawMenuBench())
-- ============================================================================

local Config = require("src.config")
local Menu   = require("src.menu")

local clamp      = Config.clamp
local math_floor = math.floor

return function(Chrome)

local X, Y, W, H = 8, 52, 624, 422

local function accent()
    return Config.MODE_COLORS.MENU or Config.COLORS.CYAN
end

function Chrome:drawMenuBench()
    local C, col = Config.COLORS, accent()
    local Display = require("src.ui.display")
    local Synth   = require("src.synth")
    local diag    = Menu.benchDiag or Synth:getAudioDiagnostics()
    local res     = Menu.benchResult

    self:drawMenuFrame( "AUDIO BENCH", "PHASE N1 SPIKE")

    local bx, bw = X + 22, W - 44

    -- Top card: runtime engine & shim status
    local y1, h1 = Y + 60, 118
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y1, bw, h1, 6, 6)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", bx, y1, bw, h1, 6, 6)

    local engNow = (diag.engine == "native") and "V2 NATIVE"
                or (diag.engine == "silent" and "SILENT (ERR)" or "V1 LOVE")
    local engBoot = (Display.audioEngine == "NATIVE") and "V2 NATIVE" or "V1 LOVE"
    local colNow = (diag.engine == "native") and C.MINT
                or (diag.engine == "silent" and C.RED or C.TEXT)

    self:menuText("ACTIVE ENGINE", bx + 14, y1 + 20, self.fontTiny, C.MUTED)
    self:menuText(engNow, bx + 128, y1 + 20, self.fontMed, colNow)
    self:menuText("NEXT BOOT", bx + 310, y1 + 20, self.fontTiny, C.MUTED)
    self:menuText(engBoot, bx + 402, y1 + 20, self.fontMed,
        engBoot == "V2 NATIVE" and C.MINT or C.MUTED)

    self:menuText("OUTPUT SHIM", bx + 14, y1 + 48, self.fontTiny, C.MUTED)
    self:menuText((diag.shim or "none"):upper(), bx + 128, y1 + 48, self.fontSmall, C.TEXT)
    self:menuText("HOST AUDIO", bx + 310, y1 + 48, self.fontTiny, C.MUTED)
    self:menuText(self:fitText(tostring(diag.hostBackend or "n/a"), self.fontSmall, 165),
        bx + 402, y1 + 48, self.fontSmall, C.TEXT)

    self:menuText("NATIVE CORE", bx + 14, y1 + 76, self.fontTiny, C.MUTED)
    if diag.available then
        local mb = (diag.memBytes or 0) / (1024 * 1024)
        local initMs = (res and res.initMs) or diag.initMs or 0
        self:menuText(string.format("READY (%.2f MB  INIT %.0f ms)", mb, initMs), bx + 128, y1 + 76, self.fontSmall, C.MINT)
    else
        self:menuText("NOT FOUND  (libpockidsp)", bx + 128, y1 + 76, self.fontSmall, C.RED)
    end

    self:menuText("LIVE STATUS", bx + 14, y1 + 100, self.fontTiny, C.MUTED)
    local xruns = diag.xruns or 0
    local drops = diag.cmdDrops or 0
    local nans  = diag.nanResets or 0
    self:menuText(string.format("V:%d  XR:%d  DRP:%d  NAN:%d",
        diag.activeVoices or 0, xruns, drops, nans), bx + 128, y1 + 100, self.fontSmall,
        (xruns > 0 or drops > 0 or nans > 0) and C.RED or C.MINT)
    self:menuTextRight(string.format("JIT: %s  (%s)", diag.jitStatus or "?", diag.platform or "?"),
        bx + bw - 14, y1 + 100, self.fontTiny, C.MUTED)

    -- Bottom card: worst-case 24-voice + 4x FX benchmark result
    local y2, h2 = y1 + h1 + 12, 186
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y2, bw, h2, 6, 6)
    self:setColor(res and res.ok and (res.pass and C.MINT or C.RED) or C.GRID)
    love.graphics.rectangle("line", bx, y2, bw, h2, 6, 6)

    local isHeavy = (res and res.scene == "heavy") or (Menu.benchScene == "heavy")
    local sceneTitle = isHeavy
        and "HEAVY BENCH: 24v (JUST/NEURO/GONG/SHEPARD) + PUNCH/CHORUS/FLANGE/SPACE"
        or  "TYPICAL BENCH: 24 UNISON VOICES + ALL 16 FX + PUMP + LIMITER"
    self:menuText(sceneTitle, bx + 14, y2 + 20, self.fontTiny, isHeavy and C.AMBER or C.SILVER)

    if res and res.ok then
        local gatePct = res.gatePct or (isHeavy and 50.0 or 35.0)
        local passCol = res.pass and C.MINT or C.RED
        self:menuText(string.format("CPU: %.1f%% OF 1 CORE", res.cpuPct), bx + 14, y2 + 54, self.fontLarge, passCol)
        local tag = res.pass and string.format("PASS  (< %.0f%% GATE)", gatePct)
                              or string.format("FAIL  (>= %.0f%% GATE)", gatePct)
        self:menuTextRight(tag, bx + bw - 14, y2 + 54, self.fontMed, passCol)

        -- CPU load bar with gate marker (35% typical / 50% heavy)
        local barX, barY, barW, barH = bx + 14, y2 + 80, bw - 28, 14
        self:setColor(C.BG)
        love.graphics.rectangle("fill", barX, barY, barW, barH, 3, 3)
        local fillW = clamp(res.cpuPct / 100.0, 0.0, 1.0) * barW
        self:setColor(passCol, 0.85)
        love.graphics.rectangle("fill", barX, barY, fillW, barH, 3, 3)
        local gateX = math_floor(barX + barW * (gatePct / 100.0)) + 0.5
        self:setColor(C.AMBER)
        love.graphics.line(gateX, barY - 3, gateX, barY + barH + 3)
        self:menuText(string.format("%.0f%%", gatePct), gateX + 4, barY + barH + 10, self.fontTiny, C.AMBER)

        local blockMs = (res.blockFrames or 256) * 1000.0 / (Config.SAMPLE_RATE or 44100)
        self:menuText(string.format("RENDER: %.1f ms/s (%.1fx RT)   IDLE: %.2f ms/s",
            res.renderMs, res.xRealtime or 0, res.idleMs or 0), bx + 14, y2 + 124, self.fontSmall, C.TEXT)
        self:menuText(string.format("BLOCK: %df (%.2f ms)   VOICES: %d   NAN RST: %d",
            res.blockFrames or 256, blockMs, res.activeVoices or 0, res.nanResets or 0), bx + 14, y2 + 148, self.fontSmall, C.MUTED)
        self:menuText(string.format("PEAKS: L %.2f  R %.2f   SILENT TAIL: %.2f ms/s (%s)",
            res.peakL or 0, res.peakR or 0, res.silentMs or 0,
            res.denormalOk ~= false and "OK" or "SLOW"),
            bx + 14, y2 + 168, self.fontTiny, res.denormalOk ~= false and C.MUTED or C.RED)
    else
        self:menuText("NATIVE DSP LIBRARY NOT LOADED", bx + 14, y2 + 64, self.fontMed, C.RED)
        self:menuText("COPY libpockidsp.so INTO libs/ NEXT TO Pockimusi.love",
            bx + 14, y2 + 96, self.fontSmall, C.MUTED)
        if diag.lastError then
            self:menuText("ERR: " .. self:fitText(tostring(diag.lastError), self.fontTiny, bw - 48),
                bx + 14, y2 + 124, self.fontTiny, C.AMBER)
        end
    end

    self:drawMenuFooter( "B  TYPICAL     Y  HEAVY     L1/R1  BLOCK     X  TAP     A  BACK")
end


end
