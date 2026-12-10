# Render the Bass round-3 mock-ups (not part of the game).
import sys
sys.path.insert(0, "/home/user/pockimusi/tools")
import screenshot as S
COMMON = ('local I = require("src.instruments"); local T = require("src.theory"); local L = require("src.looper"); local Harp = I:getDefinition("harp"); '
  'local function ch(dir, tick) local c = T:getChordForDirection(dir, false, false); return { tick = tick, len = 0, action = "B", semis = c.notes[1], vel = 0.8, chord = Harp:chordData(c) } end; '
  'H.laneChords({ ch("NEUTRAL", 0), ch("DOWN", 960), ch("LEFT", 1920), ch("RIGHT", 2880) }); '
  'H.tap("SELECT"); H.tap("SELECT"); L:seek(0.3); L.lastClockTime = H.time; '
  'local Bass = I:getDefinition("bass"); local Ch = require("src.ui.chrome"); ')
# a little phrase: staccato root, accent on the 5th, held note gliding up to the octave
PHRASE = ('H.hold("Y"); H.play(0.06); H.release("Y"); H.play(0.14); '
  'H.hold("UP"); H.play(0.03); H.hold("X"); H.play(0.25); H.release("X", "UP"); H.play(0.12); '
  'H.hold("B"); H.play(0.25); H.hold("DOWN", "RIGHT"); H.play(0.35); ')
SHOTS = {
  "astrolabe": ("astrolabe", ""),
  "neck": ("neck", ""),
  "moonribbon": ("moonribbon", ""),
  "neck-guitar": ("neck", 'L.tracks[3].state.patch = "pluck_guitar"; '),
}
names = sys.argv[1:] or list(SHOTS)
for v in names:
    variant, pre = SHOTS[v]
    S.SCENES["bassmock3-" + v] = COMMON + pre + 'dofile("tools/bassmock3.lua")(Ch, "%s", Bass); %s' % (variant, PHRASE)
sys.argv = ["x"] + ["bassmock3-" + v for v in names]
S.main()
