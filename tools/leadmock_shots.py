#!/usr/bin/env python3
"""Render Lead / Arp centre-display mock-ups: python3 tools/leadmock_shots.py [lanes ring roll]"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screenshot as S
COMMON = ('local I = require("src.instruments"); I:swapTrackInstrument(3, "lead"); '
          'local st = require("src.looper").tracks[3].state; st.style = "%s"; st.rate = "1/16"; '
          'H.tap("SELECT"); H.tap("SELECT"); dofile("tools/leadmock.lua")(require("src.ui.chrome"), "%s"); '
          'H.play(3.0); H.hold("%s"); H.play(0.9)')
SHOTS = {"lanes": ("DNB", "A"), "ring": ("POP", "Y"), "roll": ("POP", "A")}
names = sys.argv[1:] or list(SHOTS)
for v in names:
    style, btn = SHOTS[v]
    S.SCENES["leadmock-" + v] = COMMON % (style, v, btn)
sys.argv = ["x"] + ["leadmock-" + v for v in names]
S.main()
