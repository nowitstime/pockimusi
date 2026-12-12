# Pockimusi

**A pocket-sized, gamepad-first 4-track groovebox, chord lane, and song arranger.**

[![CI](https://github.com/nowitstime/pockimusi/actions/workflows/ci.yml/badge.svg)](https://github.com/nowitstime/pockimusi/actions/workflows/ci.yml)
[![Appliance image](https://github.com/nowitstime/pockimusi/actions/workflows/image.yml/badge.svg)](https://github.com/nowitstime/pockimusi/actions/workflows/image.yml)
[![Web Preview](https://github.com/nowitstime/pockimusi/actions/workflows/web.yml/badge.svg)](https://nowitstime.github.io/pockimusi/)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

[**Play in Browser**](https://nowitstime.github.io/pockimusi/) · [**USB Web Updater**](https://nowitstime.github.io/pockimusi/updater/) · [**Downloads & Releases**](https://github.com/nowitstime/pockimusi/releases) · [**Latest Build**](https://github.com/nowitstime/pockimusi/releases/tag/latest-build) · [**RG35XX Plus Appliance OS**](image/README.md)

---

Pockimusi (*POCK-ee-MOO-see*) is built for jamming on a retro handheld (like the Anbernic RG35XX Plus), Steam Deck, laptop with a controller, or right in your browser. The loop is always rolling, every button has one clear job, and all pitched instruments play in scale and follow your chords — so you can pick it up, lay down a beat and a progression in seconds, and turn it off without ever touching a file menu.

---

## Highlights

- **4 swappable instrument tracks + Track C chord lane** — 13 distinct playable instruments across 5 musical parts (default lineup: **Drums · Bass · Lead/Arp · Pad**), each with its own play surface and stage visual.
- **Chord-follow harmony** — record or stamp progressions on the silent **Track C** chord lane (2–16 bars) and have Bass, Pad, Lead/Arp, and other pitched tracks re-harmonize live and on playback.
- **Zero-sample procedural Audio Engine v2** — a portable, allocation-free C99/C11 DSP core (`native/pockidsp`, loaded via LuaJIT FFI natively and `pockidsp.wasm` AudioWorklet on Web) synthesizing **43 pitched patches** (including a per-track Custom Synth) and **40 hybrid drums** live with sample-accurate timing, audio-rate kick pump, and a 2 ms lookahead brickwall limiter.
- **4 swappable per-track stereo FX slots** — pick any 4 of **16 stereo effects** per track (`TONE`, `LOW CUT`, `RADIO`, `DRIVE`, `PUNCH`, `CHORUS`, `FLANGE`, `RING`, `ECHO`, `SPACE`, `CRUSH`, `TAPE`, `PHASER`, `TREMOLO`, `GATE`, `SHIMMER`) plus live master punch-in FX on `R2`.
- **Living pattern slots A–Z, Song Mode & `.wav` loop export** — autosaves continuously on a background thread, switches/queues patterns seamlessly without stopping the clock, records full song performances (mutes, switches, fades, FX, overdubs), and renders deterministic 16/24-bit stereo `.wav` loops offline.
- **Dedicated RG35XX Plus Appliance OS & USB Web Updater** — boot straight from power-off into Pockimusi in ~5–6 seconds on mainline Linux + Mesa Panfrost with dedicated power/volume/brightness keys (no stray OS hotkeys), 3.5 mm and hotplug USB-C headphone support, automatic crash recovery (`logs/crash.txt`), and live `.love` updates, save/pattern backups, and real-time log capture over a single USB-C cable from Chrome/Edge.

---

## The 13 Instruments

| Part | Instruments | How they play |
| :--- | :--- | :--- |
| **Rhythm** | **Drums** · **Hand Drums** · **Breaks** | 4-pad kit with D-pad dynamics/flam/ratchet, variation & grid repeat; two-thumb 8-pad percussion; live-sliced classic breaks (`Amen`, `Think`, `Funky Drummer`, …) |
| **Bass** | **Bass** · **Roller** · **Wobble** | Held-note synth with glides/bends & articulations; pitched note-repeat roller; beat-locked filter wobble |
| **Chords** | **Chord Harp** · **Strum** | 9-chord D-pad map + 4 individual strings; thumb-chosen chord voicings strummed on the shoulders |
| **Texture** | **Pad** | Sustained 4-voicing chord beds with live D-pad brightness and movement |
| **Lead** | **Lead/Arp** · **Dial** · **Slide** · **Valves** | Held melody + 6-style clock-locked arpeggiator (`CLASSIC`, `POP`, `DNB`, `ACID`, `GROOVE`, `WILD`) with Note Sky display; 8-position thumb-roll scale dial; continuous pitch slide; brass-style valve fingering |

*(Plus **Track C**, the built-in silent chord lane with live/stepped writing and a progression stamp wheel.)*

---

## Ways to Play

### 1. Try in Browser
Open [**nowitstime.github.io/pockimusi**](https://nowitstime.github.io/pockimusi/) with a USB/Bluetooth gamepad or keyboard. Powered by Audio Engine v2 (`pockidsp.wasm` + Web Audio `AudioWorklet`) with automatic WebAudio v1 fallback on older browsers.

### 2. Dedicated RG35XX Plus Appliance SD Image
Turn an Anbernic RG35XX Plus into a single-purpose pocket instrument on a spare microSD card — download `Pockimusi-RG35XXPlus.img.gz` from [**v0.3.0 / GitHub Releases**](https://github.com/nowitstime/pockimusi/releases/latest):
- **Mainline Linux 7.3.5 + Mesa Panfrost + Buildroot** booting straight into Pockimusi in **~5–6 seconds** with a read-only LZ4 squashfs rootfs, 4× MSAA graphics, and writable `POCKIMUSI` FAT32 data partition.
- **Hardware keys & audio (`pocki-powerd`)**: hold Power to save and shut down cleanly, Volume ± and Menu + Volume ± with an on-screen floating OSD, 3.5 mm headphone jack switching, hotplug **USB-C headphones / USB audio** (with hardware volume-key control), automatic crash recovery (`logs/crash.txt` + auto-restart), and automatic save + power-off at ≤ 3 % battery.
- **USB Web Updater (`/updater/`)**: plug the USB-C port into a computer and open [**nowitstime.github.io/pockimusi/updater/**](https://nowitstime.github.io/pockimusi/updater/) in Chrome or Edge to push the latest `Pockimusi.love` live (CRC-32 checked, automatic save & restart, no reboot), manage A–Z patterns and `.zip` save backups, or copy live device logs while the app runs.
- **USB-drive mode**: hold **Select** while powering on to mount `POCKIMUSI` as a removable USB drive; eject or press **Start** to continue into Pockimusi.

See [image/README.md](image/README.md) for flashing instructions and [docs/APPLIANCE_IMAGE.md](docs/APPLIANCE_IMAGE.md) for the OS architecture.

### 3. PortMaster (muOS, Knulli, etc.)
Download `Pockimusi-portmaster.zip` from [**GitHub Releases**](https://github.com/nowitstime/pockimusi/releases/latest) (or drop the latest `Pockimusi.love` from [**Latest build**](https://github.com/nowitstime/pockimusi/releases/tag/latest-build) into your existing port folder).

### 4. Desktop & Android
Grab prebuilt packages from [**GitHub Releases**](https://github.com/nowitstime/pockimusi/releases/latest) (starting with **`v0.3.0`** for Audio Engine v2): **Windows (`Pockimusi-win64.zip`)**, **Linux / Steam Deck (`Pockimusi-linux-x86_64.AppImage`)**, **macOS (`Pockimusi-macos.zip`)**, or the universal self-contained **`Pockimusi.love`** (includes native DSP libraries for all 6 platforms + precompiled LuaJIT bytecode).

---

## Controls at a Glance

Every gesture uses at most two buttons plus the D-pad:

| Gamepad | Keyboard | Action |
| :--- | :--- | :--- |
| **D-Pad + `B A Y X` + `L1 / R1`** | `W A S D` + `J K U I` + `Q / E` | Play the active instrument |
| **`L2`** (tap / hold) | `Shift` | Latch record / momentary punch-in record |
| **`SELECT`** (tap / hold) | `Tab` | Switch track (`1–4 → C`) / **Sound** page (patches, instrument swap, 4 FX slots) |
| **`START`** (tap / 2× / hold) | `Enter` | Play-pause / reset to 1.1 & silence tails / **Clock** page (BPM, key, scale, grid, swing, bars) |
| **`R2`** (hold) | `Space` | Live performance FX (`R2` + D-pad) & quick track mutes (`R2` + face) |
| **`SELECT + R2`** | `Tab + Space` | **Mix** page (levels, real post-FX meters, mutes, master trim) |
| **`L2 + R2`** | `Shift + Space` | **Erase / Undo** (+ face = erase pad, + `←`/`L1` = undo take, + `START` = clear track, + `SELECT` hold = fresh session) |
| **`SELECT + START`** (tap / hold) | `Tab + Enter` | **Song** page (`S`, when Song Mode is on) / **Menu** (patterns A–Z, `.wav` export, display, Help, My Stats) |

Desktop display shortcuts: `F8` font set · `F9` CRISP / PIXEL scaling · `F11` fullscreen.

---

## Architecture & Development

Pockimusi separates its headless Lua musical engine (`pockimusi/src/`) from its 640×480 vector UI (`pockimusi/src/ui/chrome/`), its portable C99/C11 DSP core (`native/src/`), its Web WASM/Serial tooling (`web/`), and its Buildroot appliance OS (`image/`).

```bash
# Run locally (requires LÖVE 11.5)
love pockimusi

# Build & test native C99 DSP core + all 7 cross-compiled targets (requires Zig 0.14.1)
(cd native && zig build test bench libs)

# Run the headless Lua test suite (715 tests; POCKIDSP_REQUIRED=1 enforces native v2 FFI tests)
POCKIDSP_REQUIRED=1 luajit tests/run.lua

# Run Web WASM AudioWorklet & Bridge tests (requires Node 20+)
node tests/test_wasm_bridge.js native/zig-out/libs/wasm/pockidsp.wasm

# Package self-contained pockimusi/Pockimusi.love (native libs + LuaJIT bytecode)
python3 build.py --native-libs native/zig-out/libs --bytecode

# Render headless UI screenshots (requires lupa + Pillow)
python3 tools/screenshot.py
```

---

## Documentation

| Document | What it covers |
| :--- | :--- |
| [docs/SPEC.md](docs/SPEC.md) | Full design, control grammar, audio engine, persistence, and UI specification |
| [docs/ROADMAP.md](docs/ROADMAP.md) | Build order, completed phases (A–O), appliance OS status, and upcoming priorities |
| [docs/FUTURE_PLANS.md](docs/FUTURE_PLANS.md) | Playtest findings, UX research, Keep (Capture MIDI), and long-term ideas |
| [docs/APPLIANCE_IMAGE.md](docs/APPLIANCE_IMAGE.md) | RG35XX Plus mainline Linux appliance OS plan, boot budget, and hardware notes |
| [image/README.md](image/README.md) | Flashing, using, updating, and debugging the RG35XX Plus SD card image |
| [docs/phases/](docs/phases/) | Per-phase implementation notes (`PHASE_A.md` – `PHASE_O.md`) |
| [docs/feedback/](docs/feedback/) | Per-instrument playtest checklists and feedback logs |

---

## License

Licensed under the [Apache License 2.0](LICENSE). Bundled fonts under `pockimusi/assets/fonts/` are licensed under the SIL Open Font License (see the `OFL-*.txt` files alongside each font).
