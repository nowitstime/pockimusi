# Render the Bass centre-display mock-ups (not part of the game).
import sys
sys.path.insert(0, "/home/user/pockimusi/tools")
import screenshot as S
COMMON = ('local I = require("src.instruments"); local T = require("src.theory"); local L = require("src.looper"); local Harp = I:getDefinition("harp"); '
  'local function ch(dir, tick) local c = T:getChordForDirection(dir, false, false); return { tick = tick, len = 0, action = "B", semis = c.notes[1], vel = 0.8, chord = Harp:chordData(c) } end; '
  'H.laneChords({ ch("NEUTRAL", 0), ch("DOWN", 960), ch("LEFT", 1920), ch("RIGHT", 2880) }); '
  'local function kick(t) return { tick = t, len = 0, action = "B", vel = 0.9 } end; '
  'L.tracks[1].events = { kick(0), kick(480), kick(960), kick(1440), kick(1920), kick(2400), kick(2880), kick(3360) }; '
  'local function n(t, d, len, x) local e = { tick = t, len = len, action = "B", degree = d, octave = 0, semis = 0, vel = 0.85 }; for k, v in pairs(x or {}) do e[k] = v end; return e end; '
  'L.tracks[3].events = { n(0, 1, 200), n(240, 1, 110, { action = "Y", octave = 1 }), n(480, 5, 200), n(720, 8, 100, { action = "A", legato = true }), '
  'n(840, 1, 110, { approach = "BELOW" }), n(960, 1, 200), n(1200, 1, 110, { action = "Y", octave = 1 }), n(1440, 5, 220, { action = "X" }), n(1680, 3, 100), n(1800, 1, 110, { approach = "ABOVE" }) }; '
  'H.tap("SELECT"); H.tap("SELECT"); L:seek(1500 / L:getLoopTicks()); L.lastClockTime = H.time; '
  'local Ch = require("src.ui.chrome"); ')
SHOTS = {
  "strings": 'H.hold("UP", "B"); H.play(0.12)',
  "steps": 'H.hold("UP", "B"); H.play(0.12)',
  "compass": 'H.hold("UP", "B"); H.play(0.12)',
  "pick": 'H.hold("UP", "B"); H.play(0.12)',
  "pick-approach": 'H.hold("L1", "R1"); H.play(0.12)',
}
names = sys.argv[1:] or list(SHOTS)
for v in names:
    variant = "pick" if v.startswith("pick") else v
    S.SCENES["bassmock-" + v] = COMMON + 'dofile("tools/bassmock.lua")(Ch, "%s"); %s' % (variant, SHOTS[v])
sys.argv = ["x"] + ["bassmock-" + v for v in names]
S.main()
