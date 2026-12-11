#!/usr/bin/env python3
"""Render Lead / Arp bottom-display mock-ups: python3 tools/leadmock3_shots.py [left right sky ribbon twoway]"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screenshot as S
COMMON = ('local I = require("src.instruments"); I:swapTrackInstrument(3, "lead"); '
          'local st = require("src.looper").tracks[3].state; st.style = "%s"; st.pattern = "%s"; '
          'H.tap("SELECT"); H.tap("SELECT"); dofile("tools/leadmock3.lua")(require("src.ui.chrome"), "%s", %s); '
          'H.play(3.0); H.hold("%s"); H.play(0.9)')
SHOTS = {
    "left":   ("CLASSIC", "CHORD 2 OCT", "A", 21.25),
    "right":  ("POP",     "CHORD",       "A", 21.2),
    "sky":    ("CLASSIC", "7TH",         "X", 21.3),
    "ribbon": ("ACID",    "CHORD",       "Y", 21.2),
    "twoway": ("DNB",     "CHORD",       "A", 21.25),
}
names = sys.argv[1:] or list(SHOTS)
for v in names:
    style, pat, btn, now = SHOTS[v]
    S.SCENES["leadmock3-" + v] = COMMON % (style, pat, v, now, btn)
sys.argv = ["x"] + ["leadmock3-" + v for v in names]
S.main()
