-- ============================================================================
-- src/ui/chrome/menu_export.lua — Offline .wav Loop Export Menu Page
-- (part of src/ui/chrome.lua: adds Chrome:drawMenuExport())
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

function Chrome:drawMenuExport()
    local C, col = Config.COLORS, accent()
    local WavExport = require("src.export.wav")
    local info = Menu.exportInfo or WavExport.describeSnapshot()
    local job  = Menu.exportJob
    local running = job and job:isRunning()
    local modeDef = WavExport.MODES[Menu.exportModeIdx] or WavExport.MODES[1]
    local bitDepth = WavExport.BIT_DEPTHS[Menu.exportBitIdx] or 16
    local instCol = self:trackColor(require("src.looper").activeTrack)

    self:drawMenuFrame( "EXPORT LOOP WAV", self:menuCurrentLabel())

    local bx, bw = X + 22, W - 44

    -- Top card: pattern / loop summary
    local y1, h1 = Y + 60, 74
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y1, bw, h1, 6, 6)
    self:setColor(C.GRID)
    love.graphics.rectangle("line", bx, y1, bw, h1, 6, 6)

    local slotName = info.slot and ("PATTERN " .. info.slot) or "CURRENT LOOP"
    local barsTag = info.laneDriven
        and string.format("%d BARS (CHORD LANE)", info.exportBars)
        or string.format("%d BARS", info.exportBars)
    self:menuText(slotName, bx + 14, y1 + 22, self.fontMed, C.TEXT)
    self:menuTextRight(string.format("%d BPM   %s   %.2fs", info.bpm, barsTag, info.durationSec),
        bx + bw - 14, y1 + 22, self.fontSmall, C.SILVER)

    local Synth = require("src.synth")
    local liveIsV1 = (Synth.backendName == "love")
    if info.totalNotes > 0 then
        self:menuText(string.format("%d ACTIVE TRACK%s   %d NOTE%s",
            info.activeTracks, info.activeTracks == 1 and "" or "S",
            info.totalNotes, info.totalNotes == 1 and "" or "S"),
            bx + 14, y1 + 50, self.fontSmall, C.MINT)
    else
        self:menuText("NO NOTES RECORDED YET (WILL EXPORT SILENCE)",
            bx + 14, y1 + 50, self.fontSmall, C.AMBER)
    end
    self:menuTextRight("RENDERED WITH AUDIO ENGINE V2",
        bx + bw - 14, y1 + 50, self.fontTiny, liveIsV1 and C.AMBER or C.MINT)

    -- Middle option rows: MODE and BIT DEPTH
    local rows = {
        { label = "EXPORT MODE", value = modeDef.label, hint = modeDef.desc },
        { label = "BIT DEPTH",   value = bitDepth .. "-BIT PCM",
          hint = (bitDepth == 24) and "STUDIO 24-BIT INTEGER PCM (LARGER FILE)" or "STANDARD 16-BIT CD-QUALITY PCM" },
    }
    local oy, oh, ogap = y1 + h1 + 12, 34, 6
    for i, r in ipairs(rows) do
        local ry = oy + (i - 1) * (oh + ogap)
        local cur = (not running) and (Menu.exportRow == i)
        local pts = self.mockChamfer(bx + 0.5, ry + 0.5, bw, oh, 5)
        if cur then
            self:setColor(instCol, 0.16)
            love.graphics.polygon("fill", pts)
            self:mockGlowPoly(pts, self.MOCK_MOON, 0.9)
            self:setColor(instCol)
            love.graphics.rectangle("fill", bx + 6, ry + 7, 3, oh - 14, 1, 1)
        else
            self:setColor(C.SILVER, 0.14)
            love.graphics.polygon("line", pts)
        end
        local cy = ry + oh * 0.5
        self:menuText(r.label, bx + 18, cy, self.fontMed, cur and C.TEXT or C.MUTED)
        local valTxt = "<  " .. r.value .. "  >"
        self:menuTextRight(valTxt, bx + bw - 16, cy, self.fontMed,
            cur and instCol or (running and C.DIM or C.TEXT))
    end
    local activeRow = rows[Menu.exportRow] or rows[1]
    self:menuText(activeRow.hint, bx + 6, oy + 2 * (oh + ogap) + 8, self.fontTiny, C.MUTED)

    -- Bottom status / progress / result card
    local y3, h3 = oy + 2 * (oh + ogap) + 24, 126
    local borderCol = C.GRID
    if not Menu.exportAvail or (job and job.state == "error") then
        borderCol = C.RED
    elseif running then
        borderCol = instCol
    elseif job and job.state == "done" then
        borderCol = C.MINT
    end
    self:setColor(C.PANEL, 0.85)
    love.graphics.rectangle("fill", bx, y3, bw, h3, 6, 6)
    self:setColor(borderCol)
    love.graphics.rectangle("line", bx, y3, bw, h3, 6, 6)

    if not Menu.exportAvail then
        if Synth.backendName == "web" then
            self:menuText("OFFLINE WAV EXPORT - DESKTOP / MOBILE APP", bx + 14, y3 + 34, self.fontMed, C.AMBER)
            self:menuText("DOWNLOAD THE NATIVE APP FOR 16/24-BIT OFFLINE .WAV EXPORT",
                bx + 14, y3 + 64, self.fontSmall, C.MUTED)
        else
            self:menuText("NATIVE DSP LIBRARY NOT FOUND", bx + 14, y3 + 34, self.fontMed, C.RED)
            self:menuText("OFFLINE WAV EXPORT USES THE V2 NATIVE CORE (libpockidsp)",
                bx + 14, y3 + 64, self.fontSmall, C.MUTED)
            if Menu.exportAvailErr then
                self:menuText("ERR: " .. self:fitText(tostring(Menu.exportAvailErr), self.fontTiny, bw - 48),
                    bx + 14, y3 + 94, self.fontTiny, C.AMBER)
            end
        end
    elseif running then
        local pct = math_floor(clamp(job.progress or 0, 0, 1) * 100 + 0.5)
        self:menuText(string.format("EXPORTING %d%%...", pct), bx + 14, y3 + 28, self.fontLarge, instCol)
        self:menuTextRight(job.phase or "RENDERING", bx + bw - 14, y3 + 28, self.fontSmall, C.SILVER)

        local barX, barY, barW, barH = bx + 14, y3 + 58, bw - 28, 18
        self:setColor(C.BG)
        love.graphics.rectangle("fill", barX, barY, barW, barH, 4, 4)
        local fillW = clamp(job.progress or 0, 0, 1) * barW
        if fillW > 0 then
            self:setColor(instCol, 0.9)
            love.graphics.rectangle("fill", barX, barY, fillW, barH, 4, 4)
        end
        self:setColor(C.GRID)
        love.graphics.rectangle("line", barX, barY, barW, barH, 4, 4)

        self:menuText("RENDERING IN ISOLATED ENGINE - LIVE AUDIO UNINTERRUPTED",
            bx + 14, y3 + 98, self.fontTiny, C.MUTED)
    elseif job and job.state == "done" then
        local kb = (job.bytes or 0) / 1024
        self:menuText("EXPORTED!", bx + 14, y3 + 22, self.fontLarge, C.MINT)
        self:menuTextRight(string.format("%.1f KB   %.2fs   (%.2fs RENDER)",
            kb, job.durationSec or 0, job.elapsedSec or 0),
            bx + bw - 14, y3 + 22, self.fontSmall, C.SILVER)

        self:menuText("FILE: " .. self:fitText(tostring(job.relPath or ""), self.fontSmall, bw - 82),
            bx + 14, y3 + 54, self.fontSmall, C.TEXT)
        local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
            and love.filesystem.getSaveDirectory() or ""
        if #saveDir > 0 then
            self:menuText("DIR:  " .. self:fitText(saveDir .. "/" .. WavExport.EXPORT_DIR, self.fontTiny, bw - 82),
                bx + 14, y3 + 78, self.fontTiny, C.MUTED)
        end
        local pkText = (job.peak and job.peak > 1e-6)
            and string.format("PEAK %.1f dBFS", job.peakDb or -120)
            or "SILENT"
        self:menuText(string.format("%s   %d FRAMES   44.1 KHZ  %d-BIT",
            pkText, job.frames or 0, job.bitDepth or 16),
            bx + 14, y3 + 104, self.fontTiny, C.MINT)
        if job.pathCopied then
            self:menuTextRight("PATH COPIED", bx + bw - 14, y3 + 104, self.fontTiny, C.MINT)
        end
    elseif job and job.state == "error" then
        self:menuText("EXPORT FAILED", bx + 14, y3 + 34, self.fontMed, C.RED)
        self:menuText(self:fitText(tostring(job.err or "UNKNOWN ERROR"), self.fontSmall, bw - 28),
            bx + 14, y3 + 68, self.fontSmall, C.AMBER)
    else
        self:menuText("READY TO EXPORT", bx + 14, y3 + 22, self.fontMed, C.TEXT)
        self:menuTextRight(string.format("44.1 KHZ  %d-BIT  STEREO", bitDepth),
            bx + bw - 14, y3 + 22, self.fontTiny, C.MUTED)
        self:menuText("PRESS B TO RENDER A 44.1 KHZ STEREO .WAV OF THIS LOOP",
            bx + 14, y3 + 50, self.fontSmall, C.SILVER)
        if liveIsV1 then
            self:menuText("LIVE ENGINE IS V1 LOVE - FILE IS RENDERED WITH AUDIO ENGINE V2",
                bx + 14, y3 + 74, self.fontTiny, C.AMBER)
        end
        local saveDir = (love and love.filesystem and love.filesystem.getSaveDirectory)
            and love.filesystem.getSaveDirectory() or ""
        local dest = (#saveDir > 0) and (saveDir .. "/" .. WavExport.EXPORT_DIR) or WavExport.EXPORT_DIR
        self:menuText("SAVES TO: " .. self:fitText(dest, self.fontTiny, bw - 100),
            bx + 14, y3 + 100, self.fontTiny, C.MUTED)
    end

    if running then
        self:drawMenuFooter( "A  CANCEL EXPORT     START  CANCEL & CLOSE")
    else
        self:drawMenuFooter( "UP / DOWN  OPTION     LEFT / RIGHT  CHANGE     B  EXPORT WAV     A  BACK")
    end
end


end
