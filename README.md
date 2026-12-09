# Pockimusi

A gamepad-first 4-track groovebox, chord lane, and song arranger built in [LÖVE](https://love2d.org/) for retro handhelds (RG35XX Plus / PortMaster), Steam Deck, and laptops with a controller.

## Highlights
- **4 swappable instrument tracks + Track C chord lane** — 13 playable instruments across Rhythm (Drums, Hand Drums, Breaks), Bass (Bass, Roller, Wobble), Chords (Chord Harp, Strum), Texture (Pad), and Lead (Lead/Arp, Dial, Slide, Valves).
- **Chord-follow harmony** — record or stamp progressions on Track C and have Bass, Pad, Lead, and others follow automatically.
- **4 swappable per-track FX slots** — 16 per-track stereo effects (`TONE`, `LOW CUT`, `RADIO`, `DRIVE`, `PUNCH`, `CHORUS`, `FLANGE`, `RING`, `ECHO`, `SPACE`, `CRUSH`, `TAPE`, `PHASER`, `TREM`, `GATE`, `SHIMMER`) with moon-phase gauges, audio-rate pump, and master brickwall limiter.
- **Song Mode, Pattern Slots A–Z & `.wav` Loop Export** — queue, cut, record mutes/FX/fades/overdubs, arrange full songs without stopping the clock, and export deterministic 16/24-bit stereo `.wav` loops.
- **Zero-sample procedural Audio Engine v2** — portable C99/C11 real-time DSP core (`native/pockidsp`, LuaJIT FFI on native + `pockidsp.wasm` AudioWorklet on Web) synthesizing all 43 pitched patches (including the track Custom Synth) and 40 hybrid drums live. It is the default everywhere; the pure-Lua LÖVE v1 engine stays isolated in the `TESTING` menu (`AUDIO ENGINE`).

## Downloads & Try in Browser
- **Native Releases** (Windows `.exe`, Linux / Steam Deck `.AppImage`, macOS `.app`, PortMaster `.zip`, and universal `.love`): grab a numbered release from [**GitHub Releases**](https://github.com/nowitstime/pockimusi/releases), or the newest `Pockimusi.love` from `main` in [**Latest build**](https://github.com/nowitstime/pockimusi/releases/tag/latest-build) (rebuilt on every merge).
- **Try in Browser**: [**Play on GitHub Pages**](https://nowitstime.github.io/pockimusi/) *(plug in a gamepad or use keyboard controls — powered by Audio Engine v2 via `pockidsp.wasm` + Web Audio `AudioWorklet` for all 16 per-track FX, stereo hall reverb, pump, and brickwall limiter; falls back cleanly to WebAudio v1 on older browsers)*.

## Controls Quick Reference
| Button | Action |
| :-- | :-- |
| **D-Pad + `B A Y X` + `L1 / R1`** | Play the active instrument |
| **`L2`** (tap / hold) | Latch record / punch-in record |
| **`SELECT`** (tap / hold) | Switch track / Track page (sound, instrument swap, 4 FX slots) |
| **`START`** (tap / double-tap / hold) | Play-pause / panic & reset / Clock page (BPM, key, scale, grid, swing, bars) |
| **`R2`** (hold) | Live performance FX & quick mutes |
| **`SELECT + R2`** | Mix page (levels, meters, mutes) |
| **`L2 + R2`** | Erase / undo |
| **`SELECT + START`** (tap / hold) | Song page (`S`) / Pattern & settings menu (patterns, export, display, MY STATS) |

## Development
```bash
# Run locally (requires LÖVE 11.x)
love pockimusi

# Build & test native C99 DSP core + all 7 cross-compiled targets (requires Zig 0.14.1)
(cd native && zig build test libs)

# Run the headless Lua test suite (requires LuaJIT; POCKIDSP_REQUIRED=1 enforces v2 tests)
POCKIDSP_REQUIRED=1 luajit tests/run.lua

# Run Web WASM AudioWorklet & Bridge tests (requires Node 20+)
node tests/test_wasm_bridge.js native/zig-out/libs/wasm/pockidsp.wasm

# Package self-contained pockimusi/Pockimusi.love (with embedded native libs)
python3 build.py --native-libs native/zig-out/libs

# Render headless UI screenshots (requires lupa + Pillow)
python3 tools/screenshot.py
```

## Documentation
- [SPEC.md](docs/SPEC.md) — full design & behavior specification
- [ROADMAP.md](docs/ROADMAP.md) — build order and completed phases
- [FUTURE_PLANS.md](docs/FUTURE_PLANS.md) — playtest notes, ideas, and Audio Engine v2
- [docs/phases/](docs/phases/) — per-phase implementation notes
- [docs/feedback/](docs/feedback/) — per-instrument playtest logs

## License
Licensed under the [Apache License 2.0](LICENSE). Bundled fonts under `pockimusi/assets/fonts/` are licensed under the SIL Open Font License (see `OFL-*.txt`).
