-- ============================================================================
-- Pockimusi — 4-Track Procedural Handheld Groovebox
-- Target Hardware: Anbernic RG35XX Plus (640x480 4:3 IPS) & Desktop PC
-- Engine: LÖVE (Love2D 11.x) — Modular Pluggable Track/Instrument Architecture
-- ============================================================================

-- Line-buffered stdout is set at the top of conf.lua: setvbuf only works
-- before the first output, and conf.lua prints first.

-- Room for LuaJIT's compiled code. At the defaults (512 KB, 1000 traces) the
-- app's UI fills it, and LuaJIT throws away everything it compiled and starts
-- again, dozens of times while paging around, which costs whole frames. Up
-- to 4 MB of RAM; does nothing where the JIT is off or there is no LuaJIT
if jit and jit.opt and jit.opt.start then
    pcall(jit.opt.start, "maxmcode=4096", "maxtrace=4000")
end

-- Tighten LuaJIT's incremental GC so heap growth stays bounded and atomic
-- sweep pauses don't cause 30+ ms frame spikes on handheld CPUs.
collectgarbage("setpause", 115)
collectgarbage("setstepmul", 300)

-- Start-up timeline (to log.txt): from here, before the app's code loads
local BootTime    = require("src.boottime")

local Input       = require("src.input")
local Synth       = require("src.synth")
local Looper      = require("src.looper")
local Instruments = require("src.instruments")
local Modes       = require("src.modes")
local Chrome      = require("src.ui.chrome")
local Display     = require("src.ui.display")
local Autosave    = require("src.autosave")
local Stats       = require("src.stats")
local Patterns    = require("src.patterns")
local Song        = require("src.song")
local Migrate     = require("src.migrate")
local Osd         = require("src.osd")
local PerfLog     = require("src.perflog")
local Perf        = require("src.perf")
local PerfBench   = require("src.perfbench")
local FileWriter  = require("src.filewriter")

local math_min = math.min

-- ============================================================================
-- LÖVE (LOVE2D) LIFECYCLE CALLBACKS
-- ============================================================================

function love.load()
    local t0 = love.timer.getTime()
    BootTime.mark("load")
    love.window.setTitle("Pockimusi - 4-Track Handheld Groovebox")
    Migrate.run()              -- first boot under the new name: copy old PocketGroove saves
    Chrome:init()
    Osd:init()                 -- volume/brightness pop-up (appliance image only)
    Display:init(Chrome)       -- remembered look (CRISP / PIXEL), fullscreen & audio test opts
    Chrome:showBootFrame()     -- the boot screen (if on) shows while the sounds are made
    BootTime.mark("audio0")
    local Config = require("src.config")
    Config.NATIVE_AUDIO_SHIM = (Display.audioShim == "MINIAUDIO") and "miniaudio" or "queueable"
    if Display.audioBlock then Config.NATIVE_BLOCK_FRAMES = Display.audioBlock end  -- display.txt audio_block=N
    if Display.audioEngine == "NATIVE" then
        local isWeb = love and love.system and love.system.getOS and love.system.getOS() == "Web"
        Synth:selectBackend(isWeb and "web" or "native")
    end
    Synth:init()
    BootTime.mark("audio1")
    Looper:init(Instruments)
    Looper:setNoteHandler(function(kind, ev, track)
        Instruments:handleLooperNote(kind, ev, track)
    end)
    Autosave:load()            -- the last session comes back
    Stats:load()               -- the fun stats (MENU -> MY STATS)
    Patterns.ensureSlot()      -- and always lives in a pattern slot
    Song:load()                -- the song (song mode)
    Synth:startPregen()        -- the other sounds, a little each frame
    if Synth.bootWarning then
        Looper:showToast(Synth.bootWarning, 6.0)
        print("[Pockimusi] WARNING: " .. Synth.bootWarning)
    end
    -- Boot cost, to the PortMaster log (log.txt) on the device
    print(string.format("[Pockimusi] loaded in %.2fs", love.timer.getTime() - t0))
    BootTime.mark("loaded")
    -- Reclaim startup/restore garbage once before steady-state frames begin
    -- (skip inside headless test loops where love.load runs hundreds of times)
    if love._pockiBoot then collectgarbage("collect") end
end

-- Save on the way out, and when the app goes to the background
function love.quit()
    Autosave:saveNow()
    Stats:save()
    if Song:hasSong() then Song:save() end
    PerfLog:finish(Synth)      -- perf log on: this session's summary line
    Synth:shutdown()
    FileWriter:flush(5.0)      -- the saves above are on the card before LÖVE exits
    return false
end

function love.focus(focused)
    if not focused then Autosave:saveNow(); Stats:save(); FileWriter:flush(2.0) end
    Chrome:invalidateStageCache()  -- the GPU may drop canvas pictures while away
end

-- The window changed: pictures drawn for the old one are redrawn
function love.resize() Chrome:invalidateStageCache() end
function love.visible() Chrome:invalidateStageCache() end
function love.displayrotated() Chrome:invalidateStageCache() end
function love.joystickadded() Input:refreshJoysticks() end
function love.joystickremoved() Input:refreshJoysticks() end

function love.update(dt)
    Perf:beginFrame(dt)        -- STATS FULL / PERF BENCH: the frame's parts
    PerfLog:frame(dt, Synth)   -- handheld: a smoothness line in the log every 5 s
    PerfLog:beginUpdate()
    dt = math_min(dt, 0.05)

    Input:update(dt)
    -- Only invalidate the Track page sound-rows cache when input activity
    -- occurs (steady frames reuse the cached rows, saving ~28 KB/frame).
    local bl = Input.BUTTON_LIST
    local anyInput = false
    for i = 1, #bl do
        local b = bl[i]
        if Input.pressed[b] or Input.repeated[b] or Input.released[b] then
            Instruments:invalidateRows()
            anyInput = true
            break
        elseif Input.down[b] then
            anyInput = true
        end
    end
    if anyInput and love.timer and love.timer.getTime then
        love._pockiLastInput = love.timer.getTime()
    end
    local bootBlocked = Chrome.updateBoot and Chrome:updateBoot()
    local benchBlocked = PerfBench:update(dt) -- TESTING -> PERF BENCH, while it runs
    local controlsBlocked = bootBlocked or benchBlocked or Modes:update(dt)
    if Chrome.motionUpdate then Chrome:motionUpdate() end
    PerfLog:mark("input/modes")

    Song:update(dt)            -- song mode: fades and the next switch point
    Looper:update(dt)
    Song:afterLooper()         -- the song position follows the playhead
    PerfLog:mark("song/looper")

    Instruments:update(dt, controlsBlocked)
    PerfLog:mark("instruments")
    Synth:update(dt, Looper)
    PerfLog:mark("synth")
    Autosave:update(dt)
    PerfLog:mark("autosave")
    Stats:update(dt)
    PerfLog:mark("stats")
    FileWriter:update()        -- saves finished on the writer thread
    Osd:update(dt)
    PerfLog:endUpdate()
    Perf:markUpdate()
end

function love.draw()
    PerfLog:beginDraw()
    Instruments:beginDrawMemo()
    Chrome:draw()
    Instruments:endDrawMemo()
    PerfLog:endDraw()
    Perf:markDraw()
    if not BootTime.reported then
        if not BootTime.t.frame then BootTime.mark("frame") end
        -- the app takes input once the boot screen (if on) is over
        if not Chrome:bootActive() then BootTime.report() end
    end
end

-- Desktop-only test keys for sustained voices: hold H (bass) or G (warm pad, bright)
local testVoices = {}
local TEST_KEYS = { h = { patch = "bass_saw", track = 3, semis = 0 }, g = { patch = "pad_warm", track = 4, semis = 0, bright = 0.6, move = 0.5 } }

function love.gamepadpressed(_, button) Input:padEvent(button, true) end
function love.gamepadreleased(_, button) Input:padEvent(button, false) end
function love.gamepadaxis(_, axis, value) Input:axisEvent(axis, value) end

function love.keypressed(key, _, isRepeat)
    if not isRepeat then Input:keyEvent(key, true) end
    if key == "escape" then
        love.event.quit()
    elseif key == "f9" then
        Looper:showToast(Display:cycleStyle(), "blip")
    elseif key == "f8" then
        Looper:showToast(Chrome:cycleFonts(), "blip")
    elseif key == "f11" then
        Looper:showToast(Display:toggleFullscreen(), "blip")
    else
        -- 1 / 2 / 3: step the last three display settings changed
        -- (Ctrl or Alt: back; Shift is L2 on the keyboard)
        local n = tonumber(key:match("^kp(%d)$") or key:match("^(%d)$"))
        if n and n >= 1 and n <= Chrome.RECENT_MAX then
            local kb = love.keyboard
            local back = false
            for _, k in ipairs({ "lctrl", "rctrl", "lalt", "ralt" }) do
                if kb and kb.isDown and kb.isDown(k) then back = true end
            end
            local label = Chrome:cycleRecent(n, back and -1 or 1)
            if label then
                local Menu = require("src.menu")
                if Menu.open then Menu:say(label) else Looper:showToast(label, "blip") end
            end
        end
    end
    local t = TEST_KEYS[key]
    if t and not testVoices[key] then
        testVoices[key] = Synth:noteOn(t.patch, t.semis, 0.9, { track = Looper.tracks[t.track], bright = t.bright, move = t.move })
    end
end

function love.keyreleased(key)
    Input:keyEvent(key, false)
    if testVoices[key] then
        testVoices[key]:noteOff()
        testVoices[key] = nil
    end
end

-- ============================================================================
-- ADAPTIVE MAIN LOOP (idle / paused / settled-menu frame-rate throttling)
--
-- Keeps full 60 FPS whenever playing, animating, or taking input, and drops
-- gently to 20-30 FPS once completely quiet & still (saving Mali-G31 GPU &
-- CPU wakeups on handheld battery without noticeable input lag).
-- Skips extra sleep on Web where Emscripten drives the loop via rAF.
-- ============================================================================
local function desiredIdleSleep(now)
    if Chrome.bootActive and Chrome:bootActive() then return 0 end
    if PerfBench.active then return 0 end
    local lastIn = love._pockiLastInput or now
    local sinceIn = now - lastIn
    if sinceIn < 0.5 then return 0 end
    if Osd:alpha() > 0 then return 0 end
    if (Looper.toastTimer or 0) > 0 then return 0 end
    if Chrome.ripples and #Chrome.ripples > 0 then return 0 end
    if Chrome.moonFade and Chrome:moonFade() ~= nil then return 0 end
    if Chrome.motionBusy and Chrome:motionBusy() then return 0 end
    local slide = Chrome.menuSlide
    if slide and slide > 0.002 and slide < 0.999 then return 0 end

    -- Settled full-screen Menu: static unless Export / Bench / Soundcheck is running
    local Menu = package.loaded["src.menu"]
    if Chrome.menuCovering and Chrome:menuCovering() then
        local sc = package.loaded["src.soundcheck"]
        if (sc and sc.active) or (Menu and (Menu.exportJob or Menu.benchRunning)) then
            return 0
        end
        return 0.045 -- ~20 FPS while browsing/resting in Menu
    end

    if Looper.playing or Input:isRecording() then return 0 end
    if sinceIn < 1.0 then return 0 end
    local mm = Synth.meters and Synth.meters.master
    if mm and (mm.level or 0) > 0.005 then return 0 end
    local b = Synth.backend
    if b and (b._lastActiveVoices or 0) > 0 then return 0 end

    -- Paused & completely quiet: 30 FPS for 1..5 s, then 20 FPS
    return (sinceIn >= 5.0) and 0.048 or 0.030
end

local INPUT_EVENTS = {
    keypressed = true, keyreleased = true,
    gamepadpressed = true, gamepadreleased = true,
    joystickpressed = true, joystickreleased = true, joystickhat = true,
    mousepressed = true, touchpressed = true,
}

-- Handle every queued event. Returns (quitCode or nil, sawInput).
local function dispatchEvents()
    local sawInput = false
    love.event.pump()
    for name, a, b, c, d, e, f in love.event.poll() do
        if name == "quit" then
            if not love.quit or not love.quit() then
                return a or 0, sawInput
            end
        elseif INPUT_EVENTS[name]
            or ((name == "gamepadaxis" or name == "joystickaxis")
                and type(c) == "number" and math.abs(c) > 0.45) then
            sawInput = true
            if love.timer then love._pockiLastInput = love.timer.getTime() end
        end
        if love.handlers[name] then
            love.handlers[name](a, b, c, d, e, f)
        end
    end
    return nil, sawInput
end

-- Idle wait in short slices, so a button press during a throttled frame is
-- picked up within ~4 ms instead of after the whole 30-48 ms sleep.
local IDLE_SLICE = 0.004
local function idleWait(total)
    local getTime, sleep = love.timer.getTime, love.timer.sleep
    local deadline = getTime() + total
    while true do
        local left = deadline - getTime()
        if left <= 0 then return nil end
        sleep(left < IDLE_SLICE and left or IDLE_SLICE)
        if love.event then
            local quit, sawInput = dispatchEvents()
            if quit then return quit end
            if sawInput then return nil end
        end
    end
end

love._pockiIdleWait = idleWait   -- exposed for tests

function love.run()
    if love.load then love.load(love.arg.parseGameArguments(arg), arg) end
    if love.timer then love.timer.step() end
    local isWeb = love.system and love.system.getOS and love.system.getOS() == "Web"
    local dt = 0

    return function()
        if love.event then
            local quit = dispatchEvents()
            if quit then return quit end
        end

        if love.timer then dt = love.timer.step() end
        if love.update then love.update(dt) end

        if love.graphics and love.graphics.isActive() then
            love.graphics.origin()
            if love.draw then love.draw() end
            love.graphics.present()
            Perf:endFrame()
        end

        if love.timer and not isWeb then
            local extra = desiredIdleSleep(love.timer.getTime())
            if extra > 0 then
                PerfLog:idled()   -- the next frame's time is rest, not work
                local quit = idleWait(extra)
                if quit then return quit end
            elseif not PerfBench.uncapped then
                -- (PERF BENCH's uncapped runs measure the frame itself)
                love.timer.sleep(0.001)
            end
        end
    end
end
