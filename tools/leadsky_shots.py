#!/usr/bin/env python3
"""Render the in-app Lead note sky in each look: python3 tools/leadsky_shots.py [POLISHED LANES MOON WARP GRID TRACE]"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import screenshot as S
# record a bar of the arp, then let it play back with Y held over it
SCENE = ('local I = require("src.instruments"); I:swapTrackInstrument(3, "lead"); '
         'local st = require("src.looper").tracks[3].state; st.style = "%s"; st.pattern = "%s"; '
         'require("src.ui.chrome"):setMockOpt("LEADSKY", "%s"); '
         'H.tap("SELECT"); H.tap("SELECT"); H.play(2.5); H.tap("L2"); H.hold("A"); H.play(2.2); H.release("A"); H.tap("L2"); '
         'H.play(1.37); %s')
LOOKS = {
    "POLISHED": ("CLASSIC", "CHORD 2 OCT", 'H.hold("X"); H.play(0.21)'),
    "LANES":    ("POP",     "CHORD",       'H.hold("Y"); H.play(0.21)'),
    "MOON":     ("CLASSIC", "7TH",         ''),
    "WARP":     ("CLASSIC", "CHORD 2 OCT", 'H.hold("Y"); H.play(0.21)'),
    "GRID":     ("DNB",     "CHORD",       ''),
    "TRACE":    ("CLASSIC", "CHORD",       ''),
    # POLISHED with B held and the D-pad bending it up (LEAD: HOLD STAR)
    "HOLD":     ("CLASSIC", "CHORD 2 OCT", 'H.hold("B"); H.play(0.3); H.hold("UP"); H.play(0.25)'),
}
names = sys.argv[1:] or list(LOOKS)
for v in names:
    style, pat, extra = LOOKS[v]
    S.SCENES["leadsky-" + v.lower()] = SCENE % (style, pat, "POLISHED" if v == "HOLD" else v, extra)
sys.argv = ["x"] + ["leadsky-" + v.lower() for v in names]
S.main()
