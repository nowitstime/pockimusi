#!/usr/bin/env python3
"""Render Lead / Arp bottom-display mock-ups: python3 tools/leadmock2_shots.py [comets staff constellation starfall]"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screenshot as S
COMMON = ('local I = require("src.instruments"); I:swapTrackInstrument(3, "lead"); '
          'local st = require("src.looper").tracks[3].state; st.style = "%s"; st.pattern = "%s"; '
          'H.tap("SELECT"); H.tap("SELECT"); dofile("tools/leadmock2.lua")(require("src.ui.chrome"), "%s", %s); '
          'H.play(3.0); H.hold("%s"); H.play(0.9)')
SHOTS = {
    "comets":        ("CLASSIC", "CHORD 2 OCT", "A", 21.35),
    "staff":         ("POP",     "CHORD",       "A", 21.2),
    "constellation": ("CLASSIC", "7TH",         "X", 21.2),
    "starfall":      ("CLASSIC", "CHORD 2 OCT", "A", 21.15),
}
names = sys.argv[1:] or list(SHOTS)
for v in names:
    style, pat, btn, now = SHOTS[v]
    S.SCENES["leadmock2-" + v] = COMMON % (style, pat, v, now, btn)
sys.argv = ["x"] + ["leadmock2-" + v for v in names]
S.main()
