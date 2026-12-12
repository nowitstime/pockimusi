#!/usr/bin/env python3
"""Render Pockimusi screens to PNG without LÖVE (rough preview).

Boots the real game headless (LuaJIT via lupa, LÖVE faked by tests/helpers.lua),
drives inputs for a named scene, records every love.graphics call made by
love.draw(), and rasterises them with Pillow at 2x. Text uses DejaVu Sans
(derived from LÖVE's default Vera Sans), so layout is close but not exact;
check the real device for final pixels.

    python3 tools/screenshot.py                 # every scene -> screenshots/
    python3 tools/screenshot.py harp-colour     # one scene
"""
import math
import os
import sys

try:
    from lupa.luajit21 import LuaRuntime
except ImportError:
    from lupa import LuaRuntime
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCALE = 2
_BUNDLED_FONT = os.path.join(ROOT, "pockimusi", "assets", "fonts", "AtkinsonHyperlegible-Bold.ttf")
FONT_FILE = _BUNDLED_FONT if os.path.isfile(_BUNDLED_FONT) else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"

# Each scene is Lua run after boot, using the tests/helpers.lua input helpers
SCENES = {
    "mystats-race": 'local St = require("src.stats"); local d = St.data; d.notes = 5815; St.sessionNotes = 312; d.notesBy = { drums = 1840, bass = 1310, harp = 920, lead = 760, pad = 410, strum = 230, slide = 150, wobble = 95, lane = 60, dial = 40 }; d.soundBy = { kick_808 = 900, bass_reese = 640 }; d.trackNotes = { 1900, 1200, 1700, 1015 }; d.bends = 1420; d.loops = 37; d.songs = 2; d.exports = 3; d.fxOn = { space = 22, echo = 15 }; d.keySec = { ["C MAJ"] = 5400 }; d.appSec = 41000; d.jamSec = 26000; d.longestJam = 2460; d.fastestBpm = 174; d.days = 9; d.firstDay = "2026-11-24"; local M = require("src.menu"); H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1); M:openStats(); H.play(3.0)',
    "mystats-tallies": 'local St = require("src.stats"); local d = St.data; d.notes = 5815; St.sessionNotes = 312; d.notesBy = { drums = 1840, bass = 1310, harp = 920, lead = 760, pad = 410, strum = 230, slide = 150, wobble = 95, lane = 60, dial = 40 }; d.soundBy = { kick_808 = 900, bass_reese = 640 }; d.trackNotes = { 1900, 1200, 1700, 1015 }; d.bends = 1420; d.loops = 37; d.songs = 2; d.exports = 3; d.fxOn = { space = 22, echo = 15 }; d.keySec = { ["C MAJ"] = 5400 }; d.appSec = 41000; d.jamSec = 26000; d.longestJam = 2460; d.fastestBpm = 174; d.days = 9; d.firstDay = "2026-11-24"; local M = require("src.menu"); H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1); M:openStats(); H.tap("RIGHT"); H.play(1.0)',
    "stats": 'local C = require("src.ui.chrome"); C:setMockOpt("STATS", "ON"); local P = require("src.perf"); H.play(0.2); P.fps, P.frameMs, P.cpu, P.battery, P.charging = 60, 16.7, 0.284, 84, false; P.update = function() end',
    # the floor's battery (src/ui/chrome/battery.lua): style, then level / charging
    "battery-split": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.play(0.3)',
    "battery-cell": 'require("src.ui.chrome"):setMockOpt("BATCAP", "CELL"); local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.play(0.3)',
    "battery-bar": 'require("src.ui.chrome"):setMockOpt("BATCAP", "BAR"); local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.play(0.3)',
    "battery-low": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 12, false end; P._capTimer = nil; H.play(0.3)',
    "battery-charging": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 55, true end; P._capTimer = nil; H.play(0.3)',
    "battery-rec": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.tap("L2"); H.play(0.3)',
    "battery-sound": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.hold("SELECT"); H.play(0.3)',
    "battery-toast": 'local P = require("src.perf"); P.readBattery = function(self) self.battery, self.charging = 64, false end; P._capTimer = nil; H.play(0.3); require("src.looper"):showToast("SAVED PATTERN A", 3)',
    "menu": 'H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1)',
    "menu-save": 'local P = require("src.patterns"); local L = require("src.looper");'
                 ' local function put(slot, act, n, len) local t = L.tracks[slot]; for i = 0, n - 1 do t.events[#t.events + 1] = { tick = math.floor(i * L:getLoopTicks() / n), len = len or 0, action = act, vel = 0.8, degree = 1, octave = 0 } end end;'
                 ' put(1, "B", 8); put(1, "A", 16); put(1, "Y", 4); put(3, "B", 6, 300); put(4, "B", 2, 1700); P.save("A");'
                 ' L.bars = 4; L.bpm = 96; for i = 1, 4 do L.tracks[i].events = {} end; put(1, "B", 4); put(1, "A", 32); put(2, "B", 8, 200); put(3, "B", 16, 100); put(4, "B", 1, 7000); P.save("C");'
                 ' H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1); H.tap("B"); H.tap("UP"); H.tap("UP"); H.tap("B")',
    "menu-load": 'local P = require("src.patterns"); local L = require("src.looper");'
                 ' local function put(slot, act, n, len) local t = L.tracks[slot]; for i = 0, n - 1 do t.events[#t.events + 1] = { tick = math.floor(i * L:getLoopTicks() / n), len = len or 0, action = act, vel = 0.8, degree = 1, octave = 0 } end end;'
                 ' put(1, "B", 8); put(1, "A", 16); put(1, "Y", 4); put(3, "B", 6, 300); put(4, "B", 2, 1700); P.save("A");'
                 ' L.bars = 4; L.bpm = 96; for i = 1, 4 do L.tracks[i].events = {} end; put(1, "B", 4); put(1, "A", 32); put(2, "B", 8, 200); put(3, "B", 16, 100); put(4, "B", 1, 7000); P.save("C");'
                 ' H.hold("SELECT", "START"); H.play(1.1); H.release("SELECT", "START"); H.play(0.1); H.tap("DOWN"); H.tap("B")',
    "wobble": 'local I = require("src.instruments"); I:swapTrackInstrument(3, "wobble"); H.tap("SELECT"); H.tap("SELECT"); H.hold("UP_RIGHT" and "UP"); H.hold("RIGHT"); H.hold("B"); H.play(0.6); H.release("RIGHT"); H.hold("UP"); H.play(0.6)',
    "breaks": 'local I = require("src.instruments"); I:swapTrackInstrument(1, "breaks"); local st = require("src.looper").tracks[1].state; st.breakId = "amen"; H.hold("B"); H.play(0.6); H.hold("RIGHT"); H.play(0.3)',
    "roller": 'local I = require("src.instruments"); I:swapTrackInstrument(3, "roller"); H.tap("SELECT"); H.tap("SELECT"); H.hold("X"); H.play(0.4); H.hold("UP"); H.play(0.3); H.hold("R1"); H.play(0.2)',
    "swap-card": 'H.hold("SELECT"); H.play(0.3); H.tap("R1"); H.tap("R1"); H.tap("R1"); H.play(0.4)',
    "lane-stopped": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 8; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
                    ' H.tap("X"); H.play(0.05, { "LEFT", "B" }); H.play(0.05); H.hold("DOWN"); H.play(0.1)',
    "lane-running": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 8; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
                    ' H.tap("X"); H.tap("X"); L:setPlaying(true); L:seekLane(2 * 1920 + 600); H.play(0.05, { "UP_LEFT" and "DOWN", "B" }); H.play(0.2)',
    "lane-wheel": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 16; L.activeTrack = L.LANE;'
                  ' H.tap("X"); H.hold("X"); H.play(0.4); H.hold("DOWN"); H.play(0.2)',
    "lane-trackpage": 'local L = require("src.looper"); L.activeTrack = L.LANE; H.hold("SELECT"); H.play(0.3); H.tap("DOWN")',
    "lane-half": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 16; lane.state.grid = 0.5; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
                 ' H.tap("X"); H.tap("X"); H.tap("R1"); H.play(0.05, { "RIGHT", "B" }); H.play(0.05)',
    "lane-grid2": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 8; lane.state.grid = 2; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
                  ' H.tap("X"); L:setPlaying(true); H.play(0.4)',
    "lane-empty": 'H.tap("SELECT"); H.tap("SELECT"); H.play(0.2)',
    "lane-16": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 16; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
               ' H.tap("X"); H.tap("X"); lane.state.picked = "ROYAL ROAD"; H.tap("X"); L:setPlaying(true); H.play(0.3)',
    "lane-bass": 'local L = require("src.looper"); local lane = L:getLane(); lane.state.bars = 8; L.activeTrack = L.LANE; L:setPlaying(false); L:seekLane(0);'
                 ' H.tap("X"); H.tap("X"); L.activeTrack = 3; L:setPlaying(true); L:seekLane(4 * 1920 + 300); H.play(0.3)',
    "play-drums": 'H.play(0.5)',
    "song-page": 'local P = require("src.patterns"); local S = require("src.song"); local L = require("src.looper"); P.copyTo("B"); P.copyTo("D"); S:setOn(true); S:goToPage(); S:toggleQueue("B"); S:toggleQueue("D"); L:resetPlayhead(); H.play(1.2)',
    "song-point": 'local P = require("src.patterns"); local S = require("src.song"); P.copyTo("B"); S:setOn(true); S:goToPage(); H.hold("UP", "RIGHT"); H.play(0.4)',
    "song-drums": 'local S = require("src.song"); S:setOn(true); H.play(0.5)',
    "song-grid": 'local P = require("src.patterns"); local S = require("src.song"); local L = require("src.looper"); P.copyTo("B"); P.copyTo("C"); S:setOn(true); S:goToPage(); L:setPlaying(false); for _, d in ipairs({ { "UP" }, { "UP", "RIGHT" }, { "UP", "RIGHT" }, { "RIGHT" } }) do H.hold(unpack(d)); H.play(0.05); H.tap("B"); H.release(unpack(d)); H.play(0.05) end; H.tap("L1"); H.tap("L1"); H.hold("R2"); H.tap("Y"); H.release("R2"); H.play(3)',
    "song-rows": 'local P = require("src.patterns"); local S = require("src.song"); local L = require("src.looper"); P.copyTo("B"); S:setOn(true); S:goToPage(); L:setPlaying(false); H.hold("UP"); H.play(0.05); H.tap("B"); H.release("UP"); H.play(0.05); S.cursor = 1; H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("DOWN")',
    "song-rec": 'local P = require("src.patterns"); local S = require("src.song"); local L = require("src.looper"); P.copyTo("B"); P.copyTo("C"); S:setOn(true); S:goToPage(); L:resetPlayhead(); H.tap("L2"); H.play(L:getLoopDuration()); S:toggleQueue("B"); H.play(L:getLoopDuration() + 1.0); S:toggleQueue("C")',
    "drums-pattern": 'H.tap("L2"); H.hold("B", "R1"); H.play(2.2); H.release("B", "R1");'
                     ' H.hold("Y", "UP"); H.play(0.05); H.release("Y", "UP"); H.play(1.0);'
                     ' H.hold("A", "L1", "R1"); H.play(1.0); H.release("A", "L1", "R1"); H.tap("L2"); H.play(0.3)',
    "track-drums": 'H.hold("SELECT"); H.play(0.3)',
    "swap-preview": 'H.hold("SELECT"); H.play(0.3); H.tap("R1")',
    "picker-drums": 'H.tap("Y"); H.hold("SELECT"); H.play(0.3); H.tap("RIGHT"); H.tap("RIGHT")',
    "picker-kit": 'H.hold("SELECT"); H.play(0.3); for _ = 1, 4 do H.tap("UP") end; H.tap("RIGHT")',
    "picker-pad-patch": 'for _ = 1, 3 do H.tap("SELECT") end; H.hold("SELECT"); H.play(0.3); H.tap("RIGHT")',
    "picker-harp-patch": 'H.tap("SELECT"); H.hold("SELECT"); H.play(0.3); H.tap("RIGHT"); H.tap("RIGHT")',
    "picker-bass-odd": 'H.tap("SELECT"); H.tap("SELECT"); H.hold("SELECT"); H.play(0.3); for _ = 1, 4 do H.tap("LEFT") end',
    "fx-rows": 'H.hold("SELECT"); H.play(0.3); H.tap("B"); H.tap("Y"); H.tap("RIGHT"); H.tap("RIGHT")',
    "fx-swap": 'H.tap("SELECT"); H.tap("SELECT"); local L = require("src.looper"); L:toggleTrackFx(3, "X"); L:toggleTrackFx(3, "Y"); L:toggleTrackFx(3, "A"); L:setTrackFxSlot(3, "A", "chorus"); H.hold("SELECT"); H.play(0.3); H.tap("A"); H.tap("UP"); H.tap("RIGHT")',
    "harp-play": 'H.tap("SELECT"); H.play(0.2)',
    "harp-colour": 'H.tap("SELECT"); H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("RIGHT")',
    "harp-maj7": 'H.tap("SELECT"); H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("RIGHT");'
                 ' H.release("SELECT"); H.play(0.2)',
    "transport": 'H.hold("START"); H.play(0.3)',
    "transport-scale": 'H.hold("START"); H.play(0.3); H.tap("UP"); H.play(0.1)',
    "follow": 'H.tap("SELECT"); H.tap("L2");'
              ' for _, d in ipairs({ false, "DOWN", "LEFT", "RIGHT" }) do if d then H.hold(d) end; H.tap("B"); H.play(0.15); H.tap("A");'
              ' if d then H.release(d) end; H.play(0.72) end;'
              ' H.tap("L2"); H.tap("SELECT"); H.tap("L2"); H.play(0.25);'
              ' for i = 1, 4 do H.hold("B"); H.play(0.5); H.release("B"); H.play(0.54) end; H.tap("L2"); H.play(1.3); H.hold("B"); H.play(0.2)',
    "erase": 'H.hold("L2", "R2"); H.play(0.2)',
    "fresh-holding": 'H.hold("L2", "R2", "SELECT"); H.play(0.6)',
    "fresh-done": 'H.tap("L2"); H.tap("B"); H.tap("L2"); H.hold("L2", "R2", "SELECT"); H.play(1.3)',
    "bass-idle": 'H.tap("SELECT"); H.tap("SELECT"); H.play(0.2)',
    "bass-low5": 'H.tap("SELECT"); H.tap("SELECT"); H.hold("DOWN", "B"); H.play(0.4)',
    "bass-glide": 'H.tap("SELECT"); H.tap("SELECT"); H.hold("B"); H.play(0.3); H.hold("UP"); H.play(0.35);'
                  ' H.release("UP"); H.hold("RIGHT"); H.play(0.3); H.hold("R1"); H.play(0.25)',
    "bass-legato": 'H.tap("SELECT"); H.tap("SELECT"); H.hold("B"); H.play(0.4); H.hold("UP", "A"); H.play(0.5)',
    "bass-line": 'H.tap("SELECT"); H.tap("SELECT"); H.tap("L2"); H.play(0.2); H.hold("B"); H.play(0.5);'
                 ' H.hold("UP"); H.play(0.4); H.release("UP"); H.hold("RIGHT"); H.play(0.3); H.release("RIGHT", "B");'
                 ' H.play(0.4); H.hold("Y"); H.play(0.05); H.release("Y"); H.play(0.3); H.hold("X", "R1"); H.play(0.6);'
                 ' H.hold("UP", "A"); H.play(0.5); H.release("A", "X", "UP", "R1"); H.tap("L2"); H.play(0.9)',
    "track-bass": 'H.tap("SELECT"); H.tap("SELECT"); H.hold("SELECT"); H.play(0.3); H.tap("RIGHT"); H.tap("RIGHT"); H.tap("DOWN")',
    "pad-idle": 'for _ = 1, 3 do H.tap("SELECT") end; H.play(0.2)',
    "pad-hold": 'for _ = 1, 3 do H.tap("SELECT") end; H.hold("B"); H.play(0.5); H.hold("UP", "RIGHT"); H.play(0.6)',
    "pad-layers": 'for _ = 1, 3 do H.tap("SELECT") end; H.hold("B"); H.play(0.3); H.hold("R1"); H.play(0.05);'
                  ' H.hold("Y"); H.play(0.6)',
    "pad-follow": 'H.tap("SELECT"); H.tap("L2");'
                  ' for _, d in ipairs({ false, "DOWN", "LEFT", "RIGHT" }) do if d then H.hold(d) end; H.tap("B"); H.play(0.15); H.tap("A");'
                  ' if d then H.release(d) end; H.play(0.72) end;'
                  ' H.tap("L2"); H.tap("SELECT"); H.tap("SELECT"); H.tap("L2"); H.play(0.2);'
                  ' H.hold("B"); H.play(2.6); H.hold("UP"); H.play(0.8); H.release("UP", "B"); H.play(0.05); H.tap("L2");'
                  ' H.play(2.2)',
    "track-pad": 'for _ = 1, 3 do H.tap("SELECT") end; H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("DOWN")',
    "lead-idle": 'require("src.instruments"):swapTrackInstrument(3, "lead"); H.tap("SELECT"); H.tap("SELECT"); H.play(0.2)',
    "lead-arp": 'require("src.instruments"):swapTrackInstrument(3, "lead"); local st = require("src.looper").tracks[3].state;'
                ' st.pattern = "CHORD 2 OCT"; H.tap("SELECT"); H.tap("SELECT"); H.tap("L2"); H.play(0.3); H.hold("X");'
                ' H.play(1.7); H.hold("UP"); H.play(0.62)',
    "lead-dnb": 'require("src.instruments"):swapTrackInstrument(3, "lead"); local st = require("src.looper").tracks[3].state;'
                ' st.style = "DNB"; H.tap("SELECT"); H.tap("SELECT"); H.tap("L2"); H.play(0.3); H.hold("Y"); H.play(2.2); H.release("Y");'
                ' H.tap("L2"); H.play(0.3); H.hold("A"); H.play(1.3)',
    "track-lead": 'require("src.instruments"):swapTrackInstrument(3, "lead"); H.tap("SELECT"); H.tap("SELECT");'
                  ' H.hold("SELECT"); H.play(0.3); H.tap("DOWN"); H.tap("DOWN"); H.tap("DOWN")',
    "mix-meters": 'H.tap("L2"); H.tap("B"); H.play(0.2); H.tap("Y"); H.tap("L2"); for _ = 1, 3 do H.tap("SELECT") end;'
                  ' H.hold("B"); H.play(0.6); H.hold("SELECT", "R2"); H.tap("X"); H.play(0.25)',
    "count-in": 'require("src.looper").countIn = true; H.play(0.3); H.tap("L2"); H.play(0.6)',
    "transport-count": 'H.hold("START"); H.play(0.3); H.tap("X"); H.tap("X")',
    "drums-rows": 'H.tap("Y"); H.hold("SELECT"); H.play(0.3); for _ = 1, 3 do H.tap("DOWN") end; H.tap("RIGHT"); H.tap("RIGHT")',
    "drums-variation": 'local st = require("src.looper").tracks[1].state; st.variation = "WILD"; st.padTune.Y = 3; st.padLevel.A = 0.6;'
                       ' H.tap("L2"); H.tap("B"); H.play(0.25); H.hold("DOWN"); H.tap("A"); H.play(0.1); H.tap("A"); H.release("DOWN");'
                       ' H.play(0.2); H.tap("Y"); H.play(0.2); H.hold("DOWN"); H.tap("Y"); H.release("DOWN"); H.tap("L2"); H.play(0.4)',
    "harp-follow": 'local I = require("src.instruments"); local L = require("src.looper"); local lane = L:getLane();'
                   ' I:getDefinition("lane"):stamp(lane.state, lane); I.byId.harp:cycleSetting(L.tracks[2].state, "FOLLOW", 1);'
                   ' L:resetPlayhead(); L.playing = true; H.tap("SELECT"); H.play(1.3); H.tap("B")',
    "fx-mutes": 'require("src.looper").tracks[3].muted = true; H.hold("R2"); H.play(0.3)',
    "strum-play": 'require("src.instruments"):swapTrackInstrument(3, "strum"); H.tap("SELECT"); H.tap("SELECT"); H.tap("L2");'
                  ' H.hold("B", "A", "UP"); for i = 1, 6 do H.hold(i % 3 == 0 and "L1" or "R1"); H.play(0.06);'
                  ' H.release("L1", "R1"); H.play(0.25) end; H.tap("L2"); H.hold("R1"); H.play(0.06); H.release("R1"); H.play(0.04)',
    "dial-play": 'require("src.instruments"):swapTrackInstrument(3, "dial"); H.tap("SELECT"); H.tap("SELECT");'
                 ' H.hold("B"); H.play(0.3); H.hold("A"); H.play(0.1); H.release("B"); H.play(0.3)',
    "slide-play": 'require("src.instruments"):swapTrackInstrument(3, "slide"); H.tap("SELECT"); H.tap("SELECT");'
                  ' H.hold("B"); H.play(0.2); H.hold("UP"); H.play(0.55); H.release("UP"); H.play(0.05)',
    "valves-play": 'require("src.instruments"):swapTrackInstrument(3, "valves"); H.tap("SELECT"); H.tap("SELECT");'
                   ' H.hold("R1"); H.play(0.3); H.hold("A"); H.play(0.3); H.hold("UP"); H.play(0.2)',
    "tabs-lab": 'H.hold("SELECT"); H.play(0.3); H.tap("L1"); H.play(0.3)',
    "held-notes": 'for _ = 1, 3 do H.tap("SELECT") end; H.tap("L2"); H.play(0.5); H.hold("B"); H.play(0.9); H.release("B");'
                  ' H.play(0.6); H.hold("Y"); H.play(0.4); H.release("Y"); H.play(1.6); H.hold("X"); H.play(1.2);'
                  ' H.release("X"); H.tap("L2"); H.play(1.1)',
}

_fonts = {}


def font(size):
    if size not in _fonts:
        _fonts[size] = ImageFont.truetype(FONT_FILE, max(1, int(size * SCALE)))
    return _fonts[size]


def measure(text, size):
    return font(size).getlength(str(text)) / SCALE


RECORDER = r'''
local ops = {}
local state = { color = {1,1,1,1}, lw = 1, font = nil, tx = 0, ty = 0, sx = 1, stack = {}, clip = nil }
local function rec(kind, ...) ops[#ops+1] = { kind, state.color, state.lw, state.font and state.font.size or 12,
                                              state.tx, state.ty, state.sx, {...}, state.clip } end
local function newFont(a, b)
    local size = (type(a) == "string" and b or a) or 12   -- newFont(size) or newFont(path, size)
    return { size = size,
             getWidth = function(_, t) return MEASURE(tostring(t), size) end,
             getHeight = function() return math.floor(size * 1.17 + 0.5) end }
end
GFX = setmetatable({
    newFont = newFont,
    getDimensions = function() return 640, 480 end,
    setColor = function(r, g, b, a) state.color = { r, g, b, a or 1 } end,
    setLineWidth = function(w) state.lw = w end,
    setFont = function(f) state.font = f end,
    push = function() table.insert(state.stack, { state.tx, state.ty, state.sx }) end,
    pop = function() local t = table.remove(state.stack); state.tx, state.ty, state.sx = t[1], t[2], t[3] end,
    translate = function(x, y) state.tx = state.tx + x * state.sx; state.ty = state.ty + y * state.sx end,
    scale = function(s) state.sx = state.sx * s end,
    clear = function(r, g, b) ops = {}; rec("clear", r, g, b) end,
    rectangle = function(...) rec("rectangle", ...) end,
    circle = function(...) rec("circle", ...) end,
    line = function(...) rec("line", ...) end,
    polygon = function(...) rec("polygon", ...) end,
    arc = function(...) rec("arc", ...) end,
    print = function(...) rec("print", ...) end,
    -- scissor, in screen pixels (layout pixels here: the window is 640x480)
    setScissor = function(x, y, w, h) state.clip = x and { x, y, w, h } or nil end,
    getScissor = function() if state.clip then return state.clip[1], state.clip[2], state.clip[3], state.clip[4] end end,
    intersectScissor = function(x, y, w, h)
        local c = state.clip
        if c then
            local x0, y0 = math.max(x, c[1]), math.max(y, c[2])
            local x1, y1 = math.min(x + w, c[1] + c[3]), math.min(y + h, c[2] + c[4])
            state.clip = { x0, y0, math.max(0, x1 - x0), math.max(0, y1 - y0) }
        else
            state.clip = { x, y, w, h }
        end
    end,
}, { __index = function() return function() end end })
function TAKE() return ops end
'''


def lua_list(t):
    return [t[i] for i in range(1, len(t) + 1)] if t is not None else []


def flat_points(args):
    if len(args) == 1 and not isinstance(args[0], (int, float)):
        args = lua_list(args[0])
    return [(args[i], args[i + 1]) for i in range(0, len(args) - 1, 2)]


def rgba(c, bg):
    r, g, b, a = (lua_list(c) + [1])[:4]
    a = max(0.0, min(1.0, a))
    return tuple(int(255 * max(0, min(1, v))) for v in (r, g, b)) + (int(255 * a),)


def render(ops, path):
    img = Image.new("RGBA", (640 * SCALE, 480 * SCALE), (0, 0, 0, 255))
    for op in lua_list(ops):
        kind, color, lw, fsize, tx, ty, sx, args = op[1], op[2], op[3], op[4], op[5], op[6], op[7], lua_list(op[8])
        clip = lua_list(op[9]) if op[9] is not None else None
        if kind == "clear":
            img.paste((int(args[0] * 255), int(args[1] * 255), int(args[2] * 255), 255), (0, 0, img.width, img.height))
            continue
        layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(layer)
        col = rgba(color, None)
        k = SCALE * sx
        P = lambda x, y: (tx * SCALE + x * k, ty * SCALE + y * k)
        w = max(1, int(round(lw * k)))
        if kind == "rectangle":
            mode, x, y, ww, hh = args[:5]
            rad = (args[5] if len(args) > 5 and args[5] else 0) * k
            box = [P(x, y), P(x + ww, y + hh)]
            if box[1][0] < box[0][0] or box[1][1] < box[0][1]:
                continue
            if mode == "fill":
                d.rounded_rectangle(box, radius=rad, fill=col)
            else:
                d.rounded_rectangle(box, radius=rad, outline=col, width=w)
        elif kind == "circle":
            mode, x, y, r = args[:4]
            (cx, cy), rr = P(x, y), r * k
            box = [(cx - rr, cy - rr), (cx + rr, cy + rr)]
            if mode == "fill":
                d.ellipse(box, fill=col)
            else:
                d.ellipse(box, outline=col, width=w)
        elif kind == "line":
            pts = [P(x, y) for x, y in flat_points(args)]
            if len(pts) >= 2:
                d.line(pts, fill=col, width=w)
        elif kind == "polygon":
            mode = args[0]
            pts = [P(x, y) for x, y in flat_points(args[1:])]
            if len(pts) >= 3:
                if mode == "fill":
                    d.polygon(pts, fill=col)
                else:
                    d.polygon(pts, outline=col, width=w)
        elif kind == "arc":
            mode = args[0]
            rest = args[1:]
            if isinstance(rest[0], str):
                rest = rest[1:]
            x, y, r, a1, a2 = rest[:5]
            (cx, cy), rr = P(x, y), r * k
            lo, hi = sorted((math.degrees(a1), math.degrees(a2)))
            box = [(cx - rr, cy - rr), (cx + rr, cy + rr)]
            if mode == "fill":
                d.pieslice(box, lo, hi, fill=col)
            else:
                d.arc(box, lo, hi, fill=col, width=w)
        elif kind == "print":
            text, x, y = str(args[0]), args[1], args[2]
            d.text(P(x, y), text, font=font(fsize * sx), fill=col)
        if clip:
            x, y, cw, ch = (v * SCALE for v in clip)
            mask = Image.new("L", img.size, 0)
            ImageDraw.Draw(mask).rectangle([x, y, x + cw - 1, y + ch - 1], fill=255)
            layer.putalpha(Image.composite(layer.getchannel("A"), mask, mask))
        img.alpha_composite(layer)
    img.convert("RGB").save(path)


def main():
    os.chdir(ROOT)
    names = sys.argv[1:] or list(SCENES)
    out_dir = os.path.join(ROOT, "screenshots")
    os.makedirs(out_dir, exist_ok=True)
    for name in names:
        lua = LuaRuntime()
        lua.globals().MEASURE = measure
        lua.execute(RECORDER)
        lua.execute('package.path = "pockimusi/?.lua;pockimusi/?/init.lua;tests/?.lua;" .. package.path')
        lua.execute('H = require("helpers"); H.graphicsOverride = GFX; H.loadMain(); H.play(0.1)')
        lua.execute(SCENES[name])
        lua.execute('love.draw()')
        path = os.path.join(out_dir, name + ".png")
        render(lua.eval('TAKE()'), path)
        print("wrote", os.path.relpath(path, ROOT))


if __name__ == "__main__":
    main()
