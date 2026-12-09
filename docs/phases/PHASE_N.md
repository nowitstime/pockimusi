# Phase N · Audio engine v2 — Working Plan

Part of [ROADMAP.md](../ROADMAP.md). Implements [FUTURE_PLANS.md](../FUTURE_PLANS.md) §9 (Audio engine v2), unblocks Phase J `.wav` export, brings full effects to the Web build, and lays the portable DSP foundation for dedicated hardware ([FUTURE_PLANS.md](../FUTURE_PLANS.md) §10).

**Goal:** replace LÖVE's pre-rendered mono sample pools and OpenAL EFX with a portable, zero-allocation **C99 real-time DSP engine** (`pockidsp`) driven from Lua via LuaJIT FFI on native platforms and via WebAssembly `AudioWorklet` in the browser — delivering sample-accurate timing, band-limited oscillators, resonant filters with envelopes, stereo mix & FX, audio-rate sidechain pump, a master limiter, true meters, and bit-exact `.wav` export.

**North star:** Lua keeps owning everything musical and visual (all 13 instruments, `Looper`, `Harmony`, `Song`, UI, saves, onboarding). The native core is a **thin, deterministic, zero-dependency block renderer** (`pocki_render(engine, out_lr, frames)`). Every existing save file, patch ID, drum ID, and FX slot stays compatible.

**Rule for every step:** one step = one or a few commits, app playable, all tests green. 📱 = check on the RG35XX Plus.

**Test benches:** the user's everyday benches are, in order, a **Windows desktop** (the main one) and an **Android laptop** (Snapdragon, `arm64`) running the plain `.love` in **LÖVE for Android**; the RG35XX Plus is the target handheld and the CPU floor. Every native step has to work on all three from the plain `.love` (the rolling "Latest build" only rebuilds `Pockimusi.love`), not just in the per-platform release zips.

**Status:** N0–N7 complete ✅ · **Audio Engine v2 is the default** on every platform since 2026-11-30 (the user's call, made before the device checks below; `MENU → AUDIO ENGINE` switches back to V1 on the next boot). Device results so far: v2 judged clearly better by ear; all three test machines and the web build work; on the RG35XX (2026-12-01) the HEAVY bench passes at 28.4% of one core with 0 xruns, and headphone hot-plug works on `miniaudio`. Still to do: a measured tap-to-sound latency number, the 3.5 mm jack and suspend/resume, a full-FX jam on the device, WAV reachability, and the web late-note fix (Lua reads a ~17 ms-stale worklet clock).

**Gate after N2:** N1–N2 are the decision point. If the N2 slice doesn't sound and feel clearly better than v1 on the RG35XX speaker, stop there: keep whatever stands on its own (the sample-accurate timing work, the latency numbers) and rethink before starting N3–N7.

---

## 1. Decisions

| Topic | Decision | Why |
| :-- | :-- | :-- |
| **Core language & toolchain** | **Portable C99** (plus C11 `<stdatomic.h>` for the lock-free queue and telemetry: plain C99 has no thread-safe memory ordering, and the header is freestanding so it's fine on MCUs), cross-compiled with **`zig cc`** | LuaJIT `ffi.cdef` parses C headers natively; zero runtime baggage for Daisy Seed / Teensy 4.1 (§10); `zig cc` cross-compiles Linux `aarch64`/`x86_64`, Windows `x64`, macOS, and `wasm32-freestanding` from a single toolchain |
| **Core boundary (Thin C)** | Lua keeps `Looper`, `Harmony`, `Song`, and all 13 instruments; C owns synthesis, audio-rate modulators (ADSR, glide, vibrato, wobble LFO, pump), FX, stereo mix, and limiter | Keeps workflow and instrument passes cheap to iterate in Lua ([FUTURE_PLANS.md](../FUTURE_PLANS.md) §1); zero duplicated sequencer logic; offline `.wav` export is deterministic (same session → same file, every run). It is not a bit-for-bit copy of what was heard live: live presses land at the next block start, export uses exact offsets |
| **Pitched patches (34)** | **100% real-time synthesis** via 5 shared voice topologies + declarative C preset structs | Eliminates boot/pregen cost and static pitch-scaled loops; unlocks resonant filter envelopes, fixed-cent stereo unison, and universal `bright`/`move` modulation (including brass for `Valves` and all patches for `Wobble`) |
| **Drum library (40)** | **Hybrid:** real-time synth voices for 24 electronic drums + built-in C **PCM one-shot player** for the 16 heavy acoustic break hits (pre-rendered once in C at startup into ~2 MB RAM) | Electronic drums get continuous velocity-to-filter/pitch variation; acoustic cymbals/rooms avoid 52-partial per-sample CPU spikes on H700/MCU; lays the exact foundation for Phase J user `.wav` sample loading |
| **Audio output path (native)** | **Decided by RG35XX benchmark in N1:** `miniaudio.h` (direct OS RT callback) on Linux/Windows/macOS + LÖVE `QueueableSource` + `love.thread` on Android | RG35XX Plus A/B test settled it decisively: **`miniaudio` (ALSA) ran at ~10% CPU with 0 xruns**, while `QueueableSource` hit ~10 xruns per button press. **Android keeps `QueueableSource`** so `android-aarch64/libpockidsp.so` stays libc-free (29 KB, 0 `NEEDED` libs, no NDK/AAudio required) |
| **Where native libs live** | **Inside the `.love`** under `libs/<os>-<arch>/` (+ `libs/manifest.txt`); at startup `backend_native.lua` copies the matching library to the save directory (only when its SHA-256 tag changed) and `ffi.load`s it by full path | Nothing can `dlopen` from inside a zip, and on Android the save directory is the only writable path. One `Pockimusi.love` brings v2 to Windows, Android, Linux/RG35XX, and macOS alike; with no matching library it falls back to v1 |
| **Web build (`love.js`)** | Compile the exact same C99 core to **`pockidsp.wasm`** (`wasm32-freestanding`) running in a Web Audio **`AudioWorklet`** (no `SharedArrayBuffer` / COOP-COEP headers required), bridged via [tools/web_theme.py](../../tools/web_theme.py) | Brings full Audio Engine v2 — all 10 FX, resonant filters, stereo, limiter — to GitHub Pages without forking `love.js` |
| **v1 fallback** | Keep current v1 engine intact as `src/synth/backend_love.lua` behind a backend-agnostic `Synth` facade | Bare universal `Pockimusi.love` still boots anywhere without native libs; safe A/B comparison during development; zero breakage while N0–N6 land |
| **Zero-alloc / MCU discipline** | Caller-owned fixed memory arena (caller allocates `pocki_mem_size()` bytes and passes them to `pocki_init(eng, sample_rate, seed)`), single-precision `float`, zero `malloc`/`free` after init, zero OS/libc/libm calls inside `native/src/` (self-contained `dsp_math.h`) | Zero audio-thread stalls; matching math across `aarch64`, `x86_64`, `wasm32`, and Cortex-M7, provided the build uses `-ffp-contract=off` and never `-ffast-math` (otherwise the compiler fuses multiply-adds differently per chip); ready for Daisy Seed / Teensy 4.1 (§10) |
| **Save & catalog compatibility** | Keep all 34 patch IDs, 40 drum IDs, 10 FX IDs, register octaves, `rings`/`sustains` flags, choke groups, and `session.txt` / `pattern_*.txt` schema | Existing songs and patterns load unchanged; match perceived RMS levels against v1 via [tools/render.py](../../tools/render.py) |
| **Stereo & mix bus** | Full stereo pipeline (44.1 kHz, `float32` internal): stereo unison/pan/FX, audio-rate `PUMP` sidechain, subtle master bus saturation + lookahead soft/brickwall limiter, true RMS + peak meters | Solves mono center mud and OpenAL hard-clipping; maximizes punch on the RG35XX built-in speaker |

### Open questions to settle by measurement ❓

| # | Question | Settled in |
| :-- | :-- | :-- |
| 1 | Native audio output: `miniaudio.h` vs. `QueueableSource` + `love.thread` on RG35XX Plus (muOS / Knulli / Stock)? | **N1** 📱 |
| 2 | Reverb topology budget on H700: per-track FDN/Dattorro vs. shared stereo reverb send with per-track send levels? | **N4 ✅** (Shared stereo hall send: 18 ms pre-delay + 110 Hz HPF + 4+4 damped combs + 3+3 allpasses; ~3.2% core with all 10 FX active) |
| 3 | Web JS→Lua telemetry path: `MEMFS` file poll vs. `Module` hook in `love.js` compatibility build? | **N6** |
| 4 | New UI controls unlocked by v2 (`PAN` on Mix page, filter `RESO`, `ECHO` sync division, `Wobble` on all patches): ship in N7 or defer to the clarity/instrument passes? | **N7** |

---

## 2. Parallel Work Compatibility

Onboarding (§5), UI clarity (§4), and instrument passes can run **concurrently** with Phase N as soon as **N0** lands:

- **N0** freezes the Lua-side `Synth` & `Voice` contract (`src/synth/init.lua` + `src/synth/catalog.lua`). After N0, `native/` is completely isolated from `src/ui/`, `src/modes.lua`, `src/song.lua`, and `src/instruments/`.
- **Rule for parallel Lua work after N0:** instruments and UI talk to audio *only* through `Synth` and `Voice` methods — never read `v.loopSrc`, `v.brightSrc`, `Synth.activeVoices`, `Synth.pools`, `Synth.sourceTone`, or `Synth.fxSupported`.
- **New patches (e.g., the brass wave for `Valves` from [MUSICAL_PARTS.md](../MUSICAL_PARTS.md) §7.3):** once N3 lands, adding a patch is one declarative preset struct in `native/src/presets.c` + one metadata entry in `src/synth/catalog.lua` (optional stub in `synths_bank.lua` for v1 fallback).

---

## 3. Architecture Overview

### Signal Flow

```text
  Lua (60 Hz UI / Input / Looper / Song / Harmony / 13 Instruments)
    │
    │  Timestamped commands (at_sample, voice_id, track, params...)
    ▼
  Lock-Free SPSC Ringbuffer (Native FFI)  ──or──  Batched postMessage (Web AudioWorklet)
    │
    ▼
  ┌───────────────────────── native/pockidsp (C99, float32) ─────────────────────────┐
  │                                                                                   │
  │  Sample-Accurate Command Dispatcher (advances sample_pos per block/sub-block)     │
  │     │                                                                             │
  │     ├─► Voice Pool (32 stereo voices, zero-alloc, voice stealing)                 │
  │     │     • voice_sub     PolyBLEP osc + sub + unison + resonant SVF + 2× ADSR   │
  │     │     • voice_fm      2–3 op PM/FM + modal partials + reverse env            │
  │     │     • voice_formant Harmonic/osc + dual parallel resonant formants + air   │
  │     │     • voice_ks      Karplus-Strong delay line + damping filter             │
  │     │     • voice_wave    4-bit 32-step wavetable + SVF                          │
  │     │     • voice_drum    24 RT drum synths + 16 C-pre-rendered PCM one-shots    │
  │     │     • Per-voice audio-rate glide, vibrato, drift, shimmer, wobble LFO      │
  │     │                                                                             │
  │     ├─► 4 Stereo Track Buses (Track 1..4 + aux click/preview bus)                 │
  │     │     • 4 swappable FX slots: TONE / HPF / RADIO / DRIVE / PUNCH /           │
  │     │       CHORUS / FLANGE / RING / ECHO (tempo-synced) / SPACE (stereo)        │
  │     │     • Audio-rate sidechain PUMP (triggered by KICK on any other track)     │
  │     │     • Track volume, stereo pan, mute ramp (click-free 5 ms)                │
  │     │     • Track RMS & peak meter tap                                           │
  │     │                                                                             │
  │     └─► Master Bus                                                                │
  │           • Stereo sum + Live FX: Resonant LP (R2+←), Real Bitcrush (R2+→),      │
  │             Half-Speed pitch/clock (R2+↓), Beat Repeat (R2+↑)                    │
  │           • Master volume × Song fadeGain (click-free smoothed)                  │
  │           • Gentle bus saturation + lookahead brickwall limiter (-0.3 dBFS)      │
  │           • Master L/R RMS & peak meter tap (atomic snapshot back to Lua)        │
  └───────────────────────────────────────────────────────────────────────────────────┘
    │
    ├─► Native: miniaudio RT callback  (or LÖVE QueueableSource + love.thread)
    ├─► Web:    pockidsp.wasm inside Web Audio AudioWorkletProcessor
    ├─► Export: Offline deterministic loop → 16/24-bit stereo .wav
    └─► MCU:    Direct DMA audio callback on Daisy Seed / Teensy 4.1 (§10)
```

### Repository Layout

```text
pockimusi/
├── native/                          # Portable C99 DSP core (zero OS/libc/alloc deps)
│   ├── include/
│   │   └── pockidsp.h               # Public C ABI (shared by C, LuaJIT ffi.cdef, WASM)
│   ├── src/
│   │   ├── dsp_math.h               # Self-contained float sin/cos/exp2/tanh/PolyBLEP/SVF/PRNG
│   │   ├── engine.c                 # Arena layout, SPSC queue, voice allocator, render loop
│   │   ├── voice_sub.c              # Subtractive / unison topology
│   │   ├── voice_fm.c               # FM / modal / reverse topology
│   │   ├── voice_formant.c          # Formant / additive / drawbar organ topology
│   │   ├── voice_ks.c               # Karplus-Strong physical string
│   │   ├── voice_wave.c             # 4-bit wavetable topology
│   │   ├── voice_drum.c             # 24 RT electronic drums + PCM one-shot player
│   │   ├── drum_pcm_gen.c           # Startup C generator for the 16 acoustic break hits
│   │   ├── presets.c                # Declarative table of 34 pitched patches + 40 drums
│   │   ├── fx_track.c               # 10 per-track stereo FX blocks
│   │   ├── bus_master.c             # Pan, audio-rate pump, live FX, saturation, limiter, meters
│   │   ├── host_miniaudio.c         # Optional native audio device wrapper (miniaudio.h)
│   │   └── wasm_exports.c           # Thin wasm32-freestanding entry points (ring + render)
│   ├── third_party/
│   │   └── miniaudio.h              # Single-header MIT-0 audio I/O (only if Path B wins N1)
│   ├── tests/
│   │   ├── test_dsp.c               # C unit tests: silence, NaN, bounds, timing, limiter, FX
│   │   └── bench_dsp.c              # Worst-case polyphony + FX benchmark (run on RG35XX)
│   └── build.zig                    # Host tests + cross-compile all native + wasm32 targets
├── web/
│   ├── pockidsp-worklet.js          # Web Audio AudioWorkletProcessor hosting pockidsp.wasm
│   └── pockidsp-bridge.js           # Main-thread command forwarder, AudioContext unlock, WAV download
├── pockimusi/
│   ├── libs/                        # Gitignored dev-local builds; CI packs per-platform libs
│   └── src/synth/
│       ├── init.lua                 # Backend-agnostic Synth facade, clock sync, backend picker
│       ├── catalog.lua              # Shared metadata (34 patches, 40 drums, 10 FX, pump levels)
│       ├── backend_native.lua       # LuaJIT FFI loader, Voice proxy, command encoder, meters
│       ├── audio_thread.lua         # LÖVE audio thread (only if QueueableSource wins N1)
│       ├── backend_web.lua          # Web AudioWorklet command batcher (love.js)
│       ├── backend_love.lua         # Existing v1 engine (fallback for bare .love / no-WASM)
│       ├── voice.lua                # v1 voice engine (used only by backend_love)
│       ├── synths_bank.lua          # v1 patch generators (used only by backend_love)
│       ├── drums_bank.lua           # v1 drum generators (used only by backend_love)
│       └── wav_export.lua           # Offline deterministic Loop & Song .wav writer
└── tools/
    ├── render.py                    # Extended with --engine=v1|v2|both for A/B WAV inspection
    └── web_theme.py                 # Injects pockidsp-bridge.js + pockidsp-worklet.js + .wasm
```

### Stable C ABI (`native/include/pockidsp.h`)

Flat, C99-only, zero callbacks into Lua, deterministic layout across 32/64-bit:

```c
typedef struct PockiEngine PockiEngine;

typedef struct {
    float attack_sec;     // < 0 = patch default
    float release_sec;    // < 0 = patch default
    float glide_from;     // NaN = none
    float glide_rate;     // 1/sec
    float bright;         // 0..1
    float move;           // 0..1
    uint8_t vibrato;      // 0/1
    uint8_t no_attack;    // 0/1
    int8_t  register_oct; // instrument register (e.g. 3 for Bass, 4 for Lead/Pad)
    uint8_t voice_budget; // per-track stealing budget
    float   decay_mod;    // one-shot length multiplier
} PockiNoteOpts;

typedef struct {
    float track_rms[4];
    float track_peak[4];
    float master_rms_l, master_rms_r;
    float master_peak_l, master_peak_r;
    float limiter_gr;     // gain reduction 0..1 (for UI hot indicator)
    float pump_now[4];    // current pump gain 0..1 (for tests & UI)
    uint64_t sample_pos;  // authoritative audio clock
    uint32_t active_voices;
    uint32_t xruns;       // buffer underruns (diagnostics)
} PockiTelemetry;

// Lifecycle & memory (zero malloc inside core)
size_t   pocki_mem_size(void);
int      pocki_init(PockiEngine *eng, float sample_rate, uint32_t seed);
void     pocki_reset(PockiEngine *eng);   // panic: silences voices + clears FX tails
// Drum bank kept between launches (pocki_init then skips rendering it):
// export after a first init; import on a fresh arena BEFORE pocki_init
uint32_t pocki_pcm_bank_blob_size(const PockiEngine *eng);
uint32_t pocki_pcm_bank_export(const PockiEngine *eng, void *out, uint32_t cap);
int      pocki_pcm_bank_import(PockiEngine *eng, const void *blob, uint32_t len, float sample_rate);

// Lock-free command queue (at_sample == 0 means ASAP / next block offset 0)
int pocki_cmd_note_on(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                      uint8_t track, uint16_t patch_idx, float semis, float vel,
                      const PockiNoteOpts *opts);
int pocki_cmd_note_off(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id, float damp_sec);
int pocki_cmd_voice_resume(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id);
int pocki_cmd_voice_pitch(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                          float semis, float glide_rate, uint8_t instant);
int pocki_cmd_voice_tone(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                         float bright, float move);
int pocki_cmd_voice_wobble(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                           float rate_hz, uint8_t shape, float depth, uint8_t open);
int pocki_cmd_drum(PockiEngine *eng, uint64_t at_sample, uint8_t track, uint16_t drum_idx,
                   float semis, float vel, float decay_mod, float tone);
int pocki_cmd_choke_track(PockiEngine *eng, uint64_t at_sample, uint8_t track, float fade_sec);

// Mix, FX & transport state (pushed once per frame or on change)
int pocki_cmd_track_mix(PockiEngine *eng, uint8_t track, float vol, float pan,
                        uint8_t muted, uint8_t pump_level);
int pocki_cmd_track_fx(PockiEngine *eng, uint8_t track, uint8_t slot,
                       uint8_t fx_id, uint8_t on, float amount);
int pocki_cmd_master(PockiEngine *eng, float vol, float fade, float bpm,
                     uint8_t playing, float beat_phase, uint8_t live_fx_mask);

// Audio rendering & telemetry
void pocki_render(PockiEngine *eng, float *interleaved_lr, uint32_t frames);
void pocki_read_telemetry(const PockiEngine *eng, PockiTelemetry *out);
```

---

## 4. Order of Work

| Step | What | Size | Depends on | Key Risk Retired / Deliverable |
| :-- | :-- | :-- | :-- | :-- |
| **N0** | **Synth facade hardening & dual-backend seam** | S | — | Seals all 6 Lua abstraction leaks; unblocks parallel onboarding/instrument work; all 591 tests stay green |
| **N1** | **C99 core skeleton, `zig cc` build & audio I/O spike (RG35XX, Windows, Android) 📱** | M | N0 | **Retires #1 risk:** proves latency, CPU headroom on the real H700, `miniaudio` vs. `QueueableSource`, and libs-inside-the-`.love` loading on Windows and LÖVE for Android |
| **N2** | **Sample-accurate clock bridge & 6-sound musical vertical slice 📱** | M–L | N1 | Proves sample-accurate groove at 240 BPM and validates the sonic leap on the RG35XX speaker early |
| **N3** | **All 5 synthesis topologies, 34 pitched patches & 40 hybrid drums** | XL | N2 | Full sound-pool parity + resonant filter envelopes + A/B listening in `tools/render.py` |
| **N4** | **Per-track FX rack (10), stereo pan, audio-rate pump & master bus 📱** | L | N3 | Stereo width, tempo-synced echo, reverb, real bitcrush/LP, lookahead limiter, true meters |
| **N5** | **Offline `.wav` export (loops & full songs)** | S–M | N4 | Deterministic bit-exact Loop & Song `.wav` export in the `SELECT + START` menu |
| **N6** | **Web Audio Engine v2 (`pockidsp.wasm` + `AudioWorklet`)** | M | N4 | Full 10 FX, stereo, and limiter in the GitHub Pages browser version with zero `love.js` fork |
| **N7** | **Cross-platform CI packaging, docs & optional v2 controls** | M | N5, N6 | Releases ship native libs for PortMaster, Linux/Steam Deck, Windows, macOS, Android (inside the `.love`), and Web WASM |

---

## 5. Step-by-Step Plan

### N0 · Synth Facade Hardening & Dual-Backend Seam ✅

Pure Lua refactor. Zero audible change. Prepares the exact boundary that `backend_native.lua`, `backend_web.lua`, and `backend_love.lua` implement.

**Six abstraction leaks sealed:**

| # | Previous leak | Fix |
| :-- | :-- | :-- |
| 1 | `Wobble:applyTone` (`src/instruments/wobble.lua`) read `Synth.fxSupported`, wrote `Synth.sourceTone[src]`, accessed `v.loopSrc`/`v.brightSrc`, called `Synth:applyFilter` | Replaced with `v:setTone(b, nil, true)` and `v:setFilterTone(0.1 + 0.9 * b)` |
| 2 | `Breaks:choke` (`src/instruments/breaks.lua`) iterated `Synth.activeVoices` | Replaced with `Synth:chokeTrack(track, 0.02)` |
| 3 | `Strum`, `Patches.preview`, `Harp` inspected `v.loopSrc`, `v.alive`, `v.attack.maxLife` | Replaced with `v:isSustaining()` and `v:damp(releaseSec)` |
| 4 | `Dial` and `Valves:correct` wrote `v.currentSemis` / `v.attack.currentSemis` | Replaced with `v:setPitch(semis, true)` |
| 5 | `Pad`, `Bass`, `Slide`, `Valves`, `Strum` mutated `v.glideRate`, `v.bright`, `v.move` directly and read `v.currentSemis`, `v.targetSemis`, `v.releaseTime`, `v.brightNow`, `v.releasedAt`, `v:envelope()` | Replaced with `v:setGlideRate(r)`, `v:setTone(b, m, immediate)`, `v:getPitch()`, `v:getTargetPitch()`, `v:getReleaseTime()`, `v:getLevel()`, `v:getBright()`, `v:getMove()`, `v:isReleased()` |
| 6 | `Modes`, `Song`, `Session`, and `Looper` mutated `Synth.fx*`, `Synth.masterVolume`, `Synth.fadeGain`, `track.volume`, `track.pump` without notifying `Synth` | Added `Synth:setMasterVolume`, `Synth:setFadeGain`, `Synth:setLiveFx`, plus per-frame diffed `Synth:syncState()` pushing changes to `backend:syncMix(...)` |

**Module split:**
- [x] Extract `src/synth/catalog.lua` holding canonical indexed metadata (`PATCHES` 34, `DRUMS` 40, `FX_CATALOG` 10, `PUMP_LEVELS`, `CHOKE_GROUP`/`CHOKEABLE`); `synths_bank.lua` and `drums_bank.lua` now consume it instead of duplicating metadata.
- [x] Move v1 LÖVE/OpenAL engine to `src/synth/backend_love.lua` (`voice.lua`, `synths_bank.lua`, `drums_bank.lua` intact underneath).
- [x] Make `src/synth/init.lua` a thin facade delegating to `Synth.backend` via `Config.AUDIO_BACKEND = "auto" | "native" | "web" | "love"`.
- [x] Add `tests/test_synth_contract.lua` (6 contract tests covering `Catalog`, pluggable backend dispatch, `syncState` diffing, all `Voice` facade methods, `chokeTrack`, and a static guard ensuring no instrument file touches v1 internals).
- [x] Full test suite passes (**591 passed, 0 failed**) and `Pockimusi.love` rebuilt cleanly (`python3 build.py`).

---

### N1 · C99 Core Skeleton, `zig cc` Build & RG35XX Audio I/O Spike 📱

Retire the #1 risk (real-time audio stability, latency, and cross-compilation on the Allwinner H700) before building the synth library.

- [ ] **📱 v1 latency baseline first (can run any time, even before N1):** measure today's tap-to-sound latency on the RG35XX, the Windows desktop and the Android laptop so "does it feel laggy?" gets a number and v2 has something to beat. Measure each separately: Android's audio output (OpenAL Soft on OpenSL/AAudio) often adds tens of ms on its own, and the `QueueableSource` shim inherits that, so lag on the Android bench shouldn't be blamed on the engine, or expected to vanish with it. Cheap method: record the device with a phone held close (audio only is enough). The physical button click and the speaker note both land in the recording, so the gap between the two spikes is the latency. Average ~10 presses of a short percussive sound (`hat_closed` on Drums). Note the CFW and whether headphones or speaker.
- [ ] **Latency target for v2:** ≤ 20 ms tap-to-sound on the device (stretch ≤ 12 ms), with a render block of 128–256 frames (2.9–5.8 ms at 44.1 kHz). If v1 already beats this, record that and make sure v2 doesn't regress it.
- [x] Create [`native/include/pockidsp.h`](../../native/include/pockidsp.h), [`native/src/dsp_math.h`](../../native/src/dsp_math.h) (fast `float` `sin`/`cos`, `exp2`, `sqrt`, `tanh`, PolyBLEP, SVF, xorshift32 PRNG — zero `libm` dependency), [`native/src/engine.c`](../../native/src/engine.c) (1.43 MB fixed memory arena, power-of-two `<stdatomic.h>` SPSC ringbuffer, block-oriented voice/track-outer 64-sample renderer, 32-voice allocator, PolyBLEP saw/square/sine/unison voices + 4-category drums, 4 stereo track buses with SVF/drive/echo/space + sidechain pump, lookahead brickwall limiter, seqlock telemetry snapshot).
- [x] Create [`native/build.zig`](../../native/build.zig) supporting:
  - `zig build test` — compiles and runs [`native/tests/test_dsp.c`](../../native/tests/test_dsp.c) (12/12 passing: math accuracy, idle silence, note lifecycle, exact sample-offset impulse timing, out-of-order + immediate preemption, voice budget/stealing, register-preserving pitch glide, hat choke + sidechain pump, 32-voice limiter ceiling, FX reset clearing, xrun telemetry, bit-exact determinism)
  - `zig build bench` — compiles and runs [`native/tests/bench_dsp.c`](../../native/tests/bench_dsp.c) (worst-case 24 stereo unison voices + kicks + 4× SVF/drive/echo/space + limiter; **1.02% of 1 core / 97.6× RT** on host `aarch64`, **~10% of 1 core on RG35XX Plus**)
  - `zig build libs` — cross-compiles stripped `libpockidsp.so` (`x86_64-linux-gnu.2.31` 340 KB, `aarch64-linux-gnu.2.31` 311 KB + standalone `bench_dsp_aarch64`), `pockidsp.dll` (`x86_64-windows-gnu` 321 KB), `libpockidsp.dylib` (`x86_64-macos` 46 KB + `aarch64-macos` 66 KB), libc-free **Android** `libpockidsp.so` (`android-aarch64`, **29 KB, 0 `NEEDED` libs, 0 undefined symbols**, using [`freestanding_rt.c`](../../native/src/freestanding_rt.c)), and `pockidsp.wasm` (`wasm32-freestanding`, **21.2 KB, 0 imports**)
  - `zig build love` — packs all built libraries into `Pockimusi.love` under `libs/<os>-<arch>/` + `libs/manifest.txt` via [`build.py --native-libs`](../../build.py)
- [x] Build [`pockimusi/src/synth/backend_native.lua`](../../pockimusi/src/synth/backend_native.lua): picks `libs/<os>-<arch>/` from `love.system.getOS()` + `jit.arch`, extracts from `.love` to the save directory only when changed, and `ffi.load`s by full path (PortMaster `libs/`, executable dir, and `POCKIDSP_LIB` remain as fallbacks; clean fallback to `backend_love.lua`; `"auto"` remains on v1 until N3 sign-off; covered by [`tests/test_native_backend.lua`](../../tests/test_native_backend.lua)).
- [x] **CI from N1:** installed Zig `0.14.1` in [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml) (`zig build test` + `zig build bench` + `zig build libs` + LuaJIT FFI tests + self-contained `Pockimusi.love`) and in the `latest-love` rolling pre-release job in [`.github/workflows/release.yml`](../../.github/workflows/release.yml).
- [x] **Android spike:** verified on the Snapdragon laptop in LÖVE for Android — self-contained `Pockimusi.love` extracted libc-free `android-aarch64/libpockidsp.so` to save dir, `ffi.load` + `love.thread` + `QueueableSource` worked cleanly with **`JIT: OFF`** at **1–3% CPU** (only 2 xruns across ~100 rapid test runs).
- [x] **Output path A/B spike implemented (both shims kept per platform):**
  - **Shim A ([`pockimusi/src/synth/audio_thread.lua`](../../pockimusi/src/synth/audio_thread.lua)):** `t.modules.thread = true` in `conf.lua`, dedicated LuaJIT audio thread calling `pocki_render` into pre-allocated `SoundData` chunks via `getFFIPointer()` feeding `love.audio.newQueueableSource(44100, 16, 2, 4)` with `collectgarbage("stop")` and lossless 64-bit pointer handoff over `love.thread` channel (default on Android).
  - **Shim B ([`native/src/host_miniaudio.c`](../../native/src/host_miniaudio.c)):** `miniaudio.h` v0.11.22 opening the OS playback device directly on a C RT callback thread; [`pockimusi/conf.lua`](../../pockimusi/conf.lua) checks persisted `display.txt` + extracted/external `libpockidsp` on disk before setting `t.modules.audio = false` so OpenAL does not lock ALSA when Shim B is active (default on Linux/Windows/macOS).
- [x] **On-device `AUDIO BENCH` screen & `TEST: AUDIO V2` switches:** added `AUDIO BENCH` (shows CPU %, ms/1s, xruns, active shim/host, `JIT: ON/OFF`, target), `AUDIO ENGINE` (`V1 LOVE` / `V2 NATIVE`), and `AUDIO SHIM` (`MINIAUDIO` / `QUEUEABLE`) to the `SELECT + START` Menu ([`src/menu.lua`](../../pockimusi/src/menu.lua), [`src/ui/chrome/menu.lua`](../../pockimusi/src/ui/chrome/menu.lua), persisted in `display.txt`).
- [ ] **📱 RG35XX Plus, Windows desktop & Android laptop benchmark / go-no-go gate:**
  - [x] **RG35XX Plus CPU & Shim A/B:** worst-case load dropped from ~34–35.8% to **~10% of 1 core** after block-oriented optimization; **`miniaudio` (ALSA) ran with 0 xruns** vs. ~10 xruns/press on `QueueableSource`.
  - [x] **Android Snapdragon laptop (`QueueableSource`):** verified from single `Pockimusi.love` — **1–3% CPU**, `ffi.load` from save dir + `love.thread` working cleanly.
  - [x] **Windows desktop (`miniaudio` WASAPI):** verified from single `Pockimusi.love` — **≤ 2% CPU (19 ms/1s, 50× realtime)**, `JIT: ON`, 0 xruns, 0 drops, 25 voices @ 256 frames.
  - [ ] Confirm RG35XX Plus 10-minute playtest on `miniaudio` (tap-to-sound latency, headphone plug/unplug, PortMaster suspend/resume).
    - [x] 2026-12-01: plays and feels responsive on `miniaudio`; `QUEUEABLE` sounds worse on the device, so `MINIAUDIO` stays the default there.
    - [x] Headphone hot-plug: Apple USB-C headphones switch over on plug and unplug with no restart (before this, switching needed a restart). 3.5 mm not tried yet.
    - [ ] Tap-to-sound latency as a number (phone-recording method above), PortMaster suspend/resume.

---

### N2 · Sample-Accurate Timing Bridge & 6-Sound Musical Vertical Slice 📱

Solve timing precision *and* prove the musical leap on the RG35XX speaker before scaling to all 34 patches and 40 drums.

**Sample-accurate bridge:**
- [x] Drive [`Looper:update`](../../pockimusi/src/looper.lua#L755-L886) from the native engine's monotonic `sample_pos` (falling back to `love.timer.getTime()` when on v1 or headless tests) with a `1 block + 1 frame` lookahead window (~22 ms).
- [x] Update [`Looper:fireRange`](../../pockimusi/src/looper.lua#L890-L967) to pass exact per-event sample timestamps via [`Synth:withTimestamp`](../../pockimusi/src/synth/init.lua#L190-L197) into `noteOn` / `noteOff` / `trigger` / `chokeTrack` (including metronome clicks).
- [x] Live button presses pass `at_sample = 0` (immediate at next block start).
- [x] Upgrade [`Synth:schedule`](../../pockimusi/src/synth/init.lua#L222-L231) on `backend_native` so non-cancellable audio delays (flam main hit, WILD late-hit jitter, drum ratchets, auto-gate `noteOff` in Harp/Strum/Lane/Preview) schedule exact C timestamps `at_sample = baseSample + round(delay * SR)` (keeping `cancellable = true` in `strum.lua` for live stroke cancellation).
- [x] Verified edge cases (covered by [`tests/test_native_backend.lua`](../../tests/test_native_backend.lua) & [`native/tests/test_dsp.c`](../../native/tests/test_dsp.c)):
  - Song mode `boundaryTick` mid-frame split (exact `boundarySample` handoff across tempo/pattern switches)
  - `fxBeatRepeat` backward jump (cancels stale queued future commands via [`pocki_cmd_cancel_future`](../../native/include/pockidsp.h#L122))
  - `fxHalfSpeed` (0.5× clock rate + −7 semitone pitch shift)
  - `Breaks:advance` (forward, reverse, stutter, 1/32 snare roll), `Lead:updateArp`, and `Roller:updateRoll` timestamping intra-frame hits via `Looper:sampleAtOffsetTicks`
  - Android `JIT: OFF` fast path: added [`pocki_render_i16`](../../native/include/pockidsp.h#L135) so [`audio_thread.lua`](../../pockimusi/src/synth/audio_thread.lua) renders directly to `SoundData` `int16_t*` in one FFI call.
- [x] Lua `NativeVoice` proxy mirrors lightweight smoothed pitch/envelope state (including delayed visual release for future-scheduled gates) for stage views (`Bass` trace, `Pad` ribbons) without locking the audio thread.

**6-sound musical vertical slice (early speaker validation):**
- [x] Implement [`native/src/voice_sub.c`](../../native/src/voice_sub.c) + [`native/src/pocki_internal.h`](../../native/src/pocki_internal.h) (PolyBLEP saw/square/sine + phase-locked `-1 oct` sub + 2/4-osc fixed-cent stereo unison + true stereo L/R resonant Cytomic ZDF SVF + independent Amp/Filter ADSR + velocity-to-cutoff + pitch envelope + wobble LFO + warm saturation) alongside track SVF, stereo ping-pong echo, shared hall reverb, and lookahead brickwall limiter.
- [x] **`TEST: AUDIO V2` menu switch** (`AUDIO ENGINE`: `V1 LOVE` / `V2 NATIVE`, `AUDIO SHIM`: `MINIAUDIO` / `QUEUEABLE`, `AUDIO BENCH`) persisted in `display.txt` so the same session can be compared by ear on device.
- [x] Wired all 6 representative showcase sounds end-to-end (plus siblings): `bass_saw` (saw + square sub + resonant filter snap), `bass_reese` (wide stereo detuned Reese over solid mono sine sub + wobble SVF), `lead_saw` (dual-saw with velocity-sensitive brass filter bloom for `Lead` & `Valves`), `pad_warm` (4-osc stereo ensemble with slow-bloom stereo SVF), `kick_909` (215→50 Hz fast sweep + 2nd harmonic punch + beater click), `snare_analog` (triangle body + stereo SVF snare wire), and `hat_closed` (6-osc metallic square bank + resonant HPF).
- [ ] **🎧 Desktop headphones + 📱 RG35XX Plus translation gate:** use `MENU -> SOUND CHECK` on desktop headphones as the primary sound-design reference for the N2 slice (`bass_saw`, `bass_reese`, `lead_saw`, `pad_warm`, `kick_909`, `snare_analog`, `hat_closed`), then confirm mono/small-speaker translation and headphone playback on the RG35XX Plus before scaling to N3.

---

### N2b · Sound Check Page (Loudness-Matched V1 vs V2 A/B & Sign-Off)

Menu-only audition and ear sign-off tool ([`pockimusi/src/soundcheck.lua`](../../pockimusi/src/soundcheck.lua), [`pockimusi/src/ui/chrome/soundcheck.lua`](../../pockimusi/src/ui/chrome/soundcheck.lua)) so every sound in N3 (and FX/Export in N4–N5) can be compared V1 vs V2 instantaneously without restarting or relying on memory. Isolated to its own module + one menu entry so it can be hidden or removed at N7; never touches session, autosave, or track state.

- [x] Add `v2 = "placeholder" | "slice" | "done"` status field to every patch (34) and drum (40) in [`pockimusi/src/synth/catalog.lua`](../../pockimusi/src/synth/catalog.lua) and every break (7) in [`pockimusi/src/breaks.lua`](../../pockimusi/src/breaks.lua).
- [x] Offline V2 renderer ([`BackendNative.createOfflineEngine`](../../pockimusi/src/synth/backend_native.lua)) + bounded 10-slot LRU `SoundData` cache playing through static `love.audio.Source`, paired with a live V1 (`backend_love`) step sequencer sharing the exact same deterministic phrase definitions (`NOTE`, `CHORD`, `LINE`, `BEND`, `VEL`, `TONE` for pitched; `HIT`, `GROOVE`, `FAST` for drums; `120`, `174` for breaks).
- [x] Loudness matching (`MATCH ON/OFF`, ±18 dB cap, attenuating the louder side so OpenAL gain never exceeds 1.0): committed reference table [`pockimusi/src/synth/v1_levels.lua`](../../pockimusi/src/synth/v1_levels.lua) generated by [`tools/measure_v1_levels.lua`](../../tools/measure_v1_levels.lua) (304 sound-phrase RMS entries).
- [x] Full menu page in the PLATE look (`SOUND CHECK` next to `AUDIO BENCH`), including group progress counters, `BLIND` mode (`START`, randomized `1`/`2` sides revealed after verdict), verdicts (`L1`: `—` / `OK` / `OFF` / `GREAT`), loudness `MATCH` toggle (`R1`), multi-select character tags (`L2` cursor / `R2` toggle across 11 tags), persistent `soundcheck.txt` with auto-invalidation (`prev=`) when a sound's `v2` status changes, and one-tap clipboard report (`SELECT`).
- [x] Extension hooks (`SoundCheck:registerExtraGroup`) reserved for N4 `FX` group and N5 `EXPORT` check.
- [x] Covered by [`tests/test_soundcheck.lua`](../../tests/test_soundcheck.lua) with `POCKIDSP_REQUIRED=1` enforced in CI.

---

### N3 · All 5 Synthesis Topologies, 34 Pitched Patches & 40 Hybrid Drums

Scale the validated core to 100% sound-pool coverage with A/B verification against v1.

- [x] Implement the remaining 4 pitched topologies in C:
  - [`native/src/voice_sub.c`](../../native/src/voice_sub.c) — unison stereo spread (`SAW`/`SQUARE`/`SINE`/`UNISON2`/`UNISON4`/`HOOVER3`/`SUPERSAW5`/`SWARM3`), PWM, sub & click/air noise layer, velocity-to-cutoff, pitch env, stereo resonant ZDF SVF, wobble LFO hook.
  - [`native/src/voice_fm.c`](../../native/src/voice_fm.c) — 2–3 operator phase modulation with feedback, per-op exponential decay, modal inharmonic bank (`pluck_kalimba`, `odd_gong`), and reverse envelope mode (`odd_reverse`).
  - [`native/src/voice_formant.c`](../../native/src/voice_formant.c) — saw/FM/throat excitation into 3 parallel resonant bandpass formant filters (`F1`, `F2`, `F3` morphable via `bright` / attack envelope) + filtered breath noise + drawbar/additive mode (`pluck_stab`, `odd_shepard`, `odd_just`).
  - [`native/src/voice_ks.c`](../../native/src/voice_ks.c) — Karplus-Strong fractional-delay string (`12`-slot pool in `PockiEngine`) with pick-position comb notch, DC blocker, 1-pole loop damping, and guitar body resonance (`pluck_nylon`).
  - [`native/src/voice_wave.c`](../../native/src/voice_wave.c) — 32-step 4-bit quantized handheld wavetable with stereo `move` detune + SVF (`odd_wave`).
- [x] Author declarative preset structs for all **34 pitched patches** in [`native/src/presets.c`](../../native/src/presets.c) (mapping table in §6 below), preserving `octave`, `rings`, `sustains`, `overlap`, and `silent` semantics, calibrated to within ±1.42 dB of v1 across all 81 catalog sounds (`maxPk ≤ 0.905`).
- [x] Implement [`native/src/voice_drum.c`](../../native/src/voice_drum.c):
  - **24 real-time electronic drums** with continuous velocity-to-filter-cutoff, subtle per-hit micro-variation, and natural stereo kit pan.
  - **PCM one-shot player voice** (linear pitch interpolation, round-robin variant cursor, velocity low-pass SVF, choke group support, decay envelope).
- [x] Implement [`native/src/drum_pcm_gen.c`](../../native/src/drum_pcm_gen.c): ported all **16 acoustic break drum generators** (`kick_funk`, `snare_funk`, `hat_acoustic`, `hat_half`, `hat_pedal`, `cym_ride_ac`, `cym_bell`, `cym_crash_ac`, `tom_high`, `tom_low`, `bongo_high`, `bongo_low`, `perc_tamb`, `perc_sidestick`, `fx_revsnare`, `fx_revcym`, plus `vintage()` room/tape chain) into C startup pre-render (~1.0 MB `int16_t` mono pool inside `PockiEngine`, stack < 4 KB, preserved across resets) with 2–3 round-robin noise variants.
- [x] Implement choke groups (`hat` group: closed/tick/acoustic/pedal choke open/half) and `KICK`-category sidechain triggers (including `kick_funk`) inside C.
- [x] Extend [tools/render.py](../../tools/render.py) with `--engine=v1|v2|both`:
  - Renders every patch, drum, and break through `libpockidsp` via Python `ctypes` (works with or without `lupa` for `--engine=v2`).
  - Prints automated RMS loudness & peak comparison table (v1 vs. v2) so mix balance stays consistent on existing saves.
- [ ] **Bonus readiness (deferred post-N3 sign-off to keep v1/v2 catalog parity):** add the initial **Brass** patch wave (`brass_trumpet`, `brass_horns`, `brass_muted`, `brass_stab` from [MUSICAL_PARTS.md](../MUSICAL_PARTS.md) §7.3) cleanly as 4 `voice_sub` presets for `Valves`!
- [x] **Ear verdict (2026-12-01):** v2 is clearly better to the user's ears on desktop and the RG35XX, which is why it became the default. A per-group pass in `SOUND CHECK` is still useful for the sound audit before the alpha.
- [ ] **🎧 + 📱 Ear sign-off per patch group via `SOUND CHECK` before v2 becomes the default.** All 34 patches, 40 drums, and 7 breaks are now marked `v2 = "done"` in `catalog.lua` / `breaks.lua` (clearing prior placeholder verdicts while keeping `prev=`). Work through each group (`BASS`, `LEAD`, `PAD`, `PLUCK`, `ODD`, `DRUMS`, `BREAKS`) on desktop headphones in `MENU -> SOUND CHECK` (with `MATCH ON` and optional `BLIND` mode), tag anything that's off, copy the `soundcheck.txt` report (`SELECT`) back to iterate, and follow with a quick RG35XX Plus speaker/headphone translation pass. Until every group is signed off, `"auto"` keeps choosing v1 even when the native library is present.
- [x] Tests: C suite (22/22) renders all 34 patches and 40 drums asserting non-silent (except `silent`), finite, peak ≤ 0.98, clean release to silence, acoustic+electronic hat choke, `kick_funk` pump trigger, round-robin variants, and centered `pocki_exp2f`/`pocki_log2f` precision; Lua contract suite passes with `POCKIDSP_REQUIRED=1`.

---

### N4 · Per-Track FX Rack (10), Stereo Pan, Audio-Rate Pump & Master Bus 📱

Complete the full stereo mixing console and effects engine.

**10 Per-Track FX (`native/src/fx_track.c`) — 4 swappable slots per track:**

| FX ID | Group | v2 C99 DSP Implementation | Key Upgrade over v1 OpenAL EFX |
| :-- | :-- | :-- | :-- |
| `tone` | FILTER | 12/24 dB resonant SVF low-pass (200 Hz–18 kHz log sweep + musical resonance) | Real cutoff frequency + resonance |
| `hpf` | FILTER | 12 dB resonant SVF high-pass (30 Hz–4 kHz + gentle bump) | Real frequency sweep, tightens low-end |
| `radio` | FILTER | Band-pass SVF (300 Hz–3.2 kHz) + subtle asymmetric grit | Authentic lo-fi / telephone character |
| `drive` | GRIT | 2× oversampled soft-clip / asymmetric `tanh` + tilt tone + auto-gain | Warm analog saturation without aliasing |
| `punch` | GRIT | Feed-forward bus compressor (fast attack, musical release, makeup gain) | Real transient glue (OpenAL EFX compressor had no amount scaling) |
| `chorus` | MOD | Dual-tap stereo modulated delay (quadrature LFOs, ±90° L/R) | Lush true stereo width |
| `flange` | MOD | Short stereo modulated comb delay (0.3–6 ms) with feedback | Sweeping jet resonance |
| `ring` | MOD | Sine carrier (60–900 Hz) × stereo signal + wet/dry + post-LP | Clean controllable metallic modulation |
| `echo` | SPACE | **Tempo-synced stereo ping-pong delay** (1/8D or 3/16 L/R offset, damped LP feedback) | Locked to BPM instead of clashing ms values |
| `space` | SPACE | Stereo FDN / Dattorro hall reverb with pre-delay and HF damping | Warm stereo space, tuned to H700 CPU budget |

- [x] **All 10 per-track FX implemented in [`native/src/fx_track.c`](../../native/src/fx_track.c)** across all 4 swappable slots per track (`FILTER` → `GRIT` → `MOD` → `SPACE` chain, click-free bypass ramps, portable `pocki_flush_zero` denormal protection, amortized O(1) echo wipe on bypass):
  - `tone` (12 dB resonant SVF LP, 18 kHz–200 Hz log sweep), `hpf` (12 dB resonant SVF HP, 30 Hz–4 kHz), `radio` (resonant BP SVF 350 Hz–2.8 kHz + asymmetric grit + DC blocker)
  - `drive` (2× oversampled asymmetric `tanh` + tilt LP + auto-gain), `punch` (stereo-linked feed-forward compressor with real amount-scaled threshold/ratio + auto-makeup)
  - `chorus` (quadrature ±90° stereo modulated delay), `flange` (0.35–6 ms stereo jet comb delay with feedback), `ring` (60–900 Hz stereo sine ring modulator + warm post-LP)
  - `echo` (BPM-synced 3:2 stereo ping-pong delay with smooth tempo tracking + LP/HP damped feedback), `space` (post-fader stereo send to shared hall reverb)
- [x] **Stereo & Pan:** smooth per-sample constant-power pan (`-1..+1`), natural stereo spread on unison synths and drum kits (hats/perc slightly off-center, kicks/sub dead center).
- [x] **Audio-rate Sidechain `PUMP`:** any `KICK`-category hit on track `k` restarts the pump envelope on all other tracks `j != k` at the exact hit sample; per-sample `1.0 ms` click-free duck attack + quadratic recovery curve (`LIGHT`/`MEDIUM`/`HARD`) with automatic 2-beat clock fallback (advancing `beat_phase` smoothly inside C).
- [x] **Master Bus ([`native/src/bus_master.c`](../../native/src/bus_master.c)):**
  - Shared stereo hall reverb (`18 ms` pre-delay, `110 Hz` input HPF, stereo cross-coupled 4+4 damped combs, 3+3 allpass diffusers).
  - `fxLowPass` (`R2 + ←`): smooth resonant master SVF LP sweep (`18 kHz → 220 Hz`, `Q = 1.05..1.6`).
  - `fxBitcrush` (`R2 + →`): real stereo 6× sample-and-hold decimation + 5-bit quantization with click-free wet crossfade.
  - `fxHalfSpeed` (`R2 + ↓`): smooth 14 ms tape pitch glide (`−7` semitones) synchronized with Looper 0.5× rate.
  - `fxBeatRepeat` (`R2 + ↑`): works seamlessly with Looper stutter & `cancelFuture`.
  - Gentle master soft-saturation + **true 2.18 ms (96-sample) lookahead brickwall limiter** (amortized O(1) sliding window max, anticipatory attack ramp, ceiling −0.3 dBFS = `0.966`, zero hard digital clipping).
  - **True RMS & peak meters:** per-track + master L/R + `limiterGr` read lock-free into `Synth.meters` every frame (master hot indicator tied to active limiter gain reduction / ceiling).
- [x] `pocki_reset` (`START` double-tap panic) cleanly zeroes all delay lines, mod lines, reverb tank, master live FX, limiter buffer, and voice states without clicks.
- [x] **N2b–N4 Review Hardening:**
  - Strict finite/range validation at every `pocki_cmd_*` entry point, bounds-safe `double`-position PCM drum player (`voice_drum.c`), and bus/master non-finite self-healing counted in `PockiTelemetry.nan_resets` (`NAN` on `AUDIO BENCH`).
  - Span-start recursive complex-phasor oscillators for `odd_just`, `odd_shepard`, `pluck_stab`, `odd_gong`, `kalimba`, and `bass_neuro` — eliminates the 5× heavy-patch CPU cliff (`HEAVY 24v` scene runs at **3.0% core / 33× RT** on VM, matching `TYPICAL 24v` at **3.3% / 30× RT**).
  - Per-track & master **idle / silent-tail gating** drops pure idle & drained silent-tail CPU from ~5–10 ms/s down to **~0.28 ms/s (0.03% core)** for handheld battery & thermals.
  - Startup `pocki_init` latency logged at boot (`[Pockimusi] native init N ms`) and shown alongside `TYPICAL` / `HEAVY` / `IDLE` / `NAN RST` on `AUDIO BENCH`.
- [x] Tests: 30/30 C unit tests (incl. non-finite command hardening, 200-block randomized adversarial stress, idle-gate wake & tail preservation, heavy bench smoke); 611/611 Lua tests with `POCKIDSP_REQUIRED=1`.
- [ ] **📱 RG35XX Plus check:** (2026-12-01 HEAVY bench: render 284 ms per 1 s of audio = 3.5× real time, **28.4% of one core**, idle 3 ms/s, 0 `nan_resets`, 0 drops, 0 xruns: passes HEAVY < 50%; it sounds right on the device. Still to do: the TYPICAL number and the full-FX jam.) Run `AUDIO BENCH` (`B` TYPICAL + `Y` HEAVY + `INIT ms` + `IDLE ms`) and play all 4 tracks active with 4 FX slots each (including `echo` + `space`), heavy `PUMP`, and live `R2` sweeps at 60 fps. Confirm TYPICAL < 35%, HEAVY < 50%, 0 xruns, 0 `nan_resets`, and clean loudness on the built-in speaker.

---

### N5 · Offline `.wav` Export (Loops & Songs)

Because the DSP core is headless and deterministic, offline export needs **zero separate synthesis code**.

- [x] Create [`pockimusi/src/synth/wav_export.lua`](../../pockimusi/src/synth/wav_export.lua):
  - Allocates a **second, isolated `PockiEngine`** via `BackendNative.newOfflineBackend` (never disturbs live audio or leaks FX tails into the session; works even while live playback runs on v1).
  - Snapshots the current session and steps `Looper:stepOffline` + `Instruments:updateVoices` (tracks 1–4 + Track C chord lane) deterministically in fixed 128-sample slices (`dt = 128 / 44100`), stamping every event with exact sample offsets, compensating the 96-sample limiter lookahead latency, seeding drum/spice PRNG deterministically, and calling `pocki_render()`.
  - Supports two loop modes:
    - **Seamless Loop (`loop`):** renders 2 passes and writes pass 2 so reverb, echo, modulation, and pump wrap cleanly across the loop seam.
    - **Loop + Tail (`tail`):** renders 1 pass + reverb/echo ring-out tail (auto-trimmed once silent below −72 dBFS, with gentle 20 ms fade-out if hitting max tail cap).
  - Writes standard **16-bit or 24-bit PCM 44.1 kHz stereo `.wav`** to `exports/pockimusi_<slot>_<timestamp>.wav` inside the save/port folder.
  - Runs chunked (~10 ms per frame via coroutine) so the UI stays responsive with a live export progress bar (`EXPORTING 42%...`) and clean `A` cancel.
- [x] Add `EXPORT LOOP WAV` page (`EXPORT` sub-page with Mode/Bit-Depth selectors, loop summary, `RENDERED WITH AUDIO ENGINE V2` indicator, live progress bar, post-export stats, and automatic clipboard copy of full exported path) to the `SELECT + START` Menu ([`src/menu.lua`](../../pockimusi/src/menu.lua) & [`src/ui/chrome/menu.lua`](../../pockimusi/src/ui/chrome/menu.lua)).
- [x] Android WAV export reachability: enabled `t.externalstorage = true` in [`pockimusi/conf.lua`](../../pockimusi/conf.lua), one-time non-destructive Android internal→external save migration in [`src/migrate.lua`](../../pockimusi/src/migrate.lua), and executable internal-storage `.so` extraction in [`src/synth/backend_native.lua`](../../pockimusi/src/synth/backend_native.lua) (avoiding Android's `noexec` external storage on `dlopen`).
- [x] Per-sound V2 render fingerprint & Sound Check drift guard: committed [`src/synth/v2_hashes.lua`](../../pockimusi/src/synth/v2_hashes.lua) + [`tools/update_v2_hashes.lua`](../../tools/update_v2_hashes.lua) + [`tests/test_sound_hashes.lua`](../../tests/test_sound_hashes.lua); Sound Check now stores `h=<hash>` and auto-invalidates verdicts (preserving `prev=`) on *any* sound render change, including legacy invalidation of `pluck_stab` after fixing its sub-octave span phase-wrap & attack-decay step in [`native/src/voice_formant.c`](../../native/src/voice_formant.c).
- [ ] **Song export (`EXPORT SONG WAV`):** deferred until Song Mode is finalized (reuses the same isolated offline engine, context swapper, tail trimmer, and WAV writer built here).
- [ ] User export reachability check on Windows desktop and Android laptop (confirm exported `.wav` opens cleanly).
- [x] Tests ([`tests/test_wav_export.lua`](../../tests/test_wav_export.lua)): exports a 2-bar loop with drums + bass + pad + echo/reverb + pump; verifies valid 16-bit & 24-bit RIFF/WAVE headers, exact expected sample count, non-silent stereo separation, peak ≤ −0.3 dBFS, bit-for-bit determinism across runs, tail capture/auto-trim, live-session non-interference across multi-frame chunks, clipboard path copy, `t.externalstorage = true`, and full Menu UI flow.

---

### N6 · Web Audio Engine v2 (`pockidsp.wasm` + `AudioWorklet`)

Bring the **full** Audio Engine v2 (all 10 FX, stereo, resonant filters, limiter, sample-accurate timing) to the GitHub Pages browser build without forking `love.js` and without requiring `SharedArrayBuffer` / COOP-COEP headers.

- [x] Update [`native/src/wasm_exports.c`](../../native/src/wasm_exports.c) & [`native/build.zig`](../../native/build.zig) (`zig build wasm`): exact compile-time BSS `PockiEngine`, 16 KB packed 32-bit word command batch buffer (`wasm_cmd_buf_ptr`/`wasm_push_cmds` covering all 14 opcodes), planar stereo L/R buffers (`wasm_render_planar`), and flat 24-float telemetry (`wasm_telemetry_f32_ptr` with exact 48-bit split `sample_pos`).
- [x] Verify `zig build wasm` (`wasm32-freestanding`, `-OReleaseSmall`, `-fno-entry`) produces a self-contained **~144 KB (~55 KB gzipped) `pockidsp.wasm`** with **zero WASI or JS imports**.
- [x] Create [`web/pockidsp-worklet.js`](../../web/pockidsp-worklet.js):
  - `AudioWorkletProcessor` instantiates `pockidsp.wasm` from the `ArrayBuffer` passed via `port.postMessage` on startup (works inside `AudioWorkletGlobalScope` with no `fetch` and no `SharedArrayBuffer`).
  - Renders 128-sample stereo blocks directly into `outputs[0][0]` (L) and `outputs[0][1]` (R) via zero-loop `TypedArray.set`.
  - Posts a 24-float telemetry + `sample_pos` update back to the main thread every ~16 ms (6 blocks).
- [x] Create [`web/pockidsp-bridge.js`](../../web/pockidsp-bridge.js) & update [`tools/web_theme.py`](../../tools/web_theme.py) + [`.github/workflows/web.yml`](../../.github/workflows/web.yml):
  - Hooks browser user gesture (pointer/key/touch/gamepad) to create/resume `AudioContext` and register `pockidsp-worklet.js`.
  - Intercepts compact batched `@@PDSP:` lines on `Module.print` (zero `eval`, zero `love.js` fork), packs into `Uint32Array`, and transfers zero-copy to `workletNode.port`.
  - Writes telemetry back to Emscripten MEMFS (`_pockidsp_telem.txt`) and signals `-1` for automatic `backend_love` fallback if `AudioWorklet` is unavailable.
  - Includes MEMFS Blob download (`@@PDSP:DL:`) and reusable 16/24-bit RIFF/WAVE encoder (`encodeWavBytes`).
- [x] Create [`pockimusi/src/synth/backend_web.lua`](../../pockimusi/src/synth/backend_web.lua):
  - Auto-selected when `love.system.getOS() == "Web"`; scales timestamps & `sample_pos` transparently between Looper's 44.1 kHz clock and 44.1/48 kHz browser hardware rates; falls back cleanly to `backend_love.lua` if `AudioWorklet` is unavailable.
  - Batches all frame commands into one compact `@@PDSP:` line per `Synth:update(dt)`.
- [x] Automated end-to-end verification ([`tests/test_wasm_bridge.js`](../../tests/test_wasm_bridge.js) + [`tests/test_web_backend.lua`](../../tests/test_web_backend.lua)): exercises real compiled `pockidsp.wasm` + `PockiDspProcessor` + `PockiDspBridge` + `tools/web_theme.py` + `backend_web.lua` under Node.js & LuaJIT (wired into CI).
- [ ] Live browser smoke-check in Chrome, Firefox, and Safari (desktop + mobile) on GitHub Pages with keyboard and USB gamepad. (2026-12-01: the web build has been tested and works and looks good; which browsers wasn't logged.)
- [x] Update [`README.md`](../../README.md) to remove the "Browser Audio: EFX disabled" caveat.

---

### N7 · Cross-Platform CI Packaging, Docs & Optional v2 Controls ✅

- [x] Update [.github/workflows/ci.yml](../../.github/workflows/ci.yml):
  - Install Zig, run `zig build test` (C unit tests), run `POCKIDSP_REQUIRED=1 luajit tests/run.lua` (both `backend_love`, `backend_native`, `backend_web`, and 81-sound V2 render-hash drift check), and run `node tests/test_wasm_bridge.js`.
- [x] Update [.github/workflows/release.yml](../../.github/workflows/release.yml) & [Pockimusi.sh](../../Pockimusi.sh):
  - Cross-compile `native/` once (all 7 targets), run the full test bar (`zig build test`, `POCKIDSP_REQUIRED=1 luajit tests/run.lua`, `node tests/test_wasm_bridge.js`), and bundle matching shared libs into every platform package:
    - **PortMaster (`Pockimusi-portmaster.zip`):** `pockimusi/libs/linux-aarch64/libpockidsp.so` (`aarch64-linux-gnu.2.31`), with `POCKIDSP_LIB` + `LD_LIBRARY_PATH` exported in [Pockimusi.sh](../../Pockimusi.sh).
    - **Linux / Steam Deck (`AppImage`):** fused with self-contained `Pockimusi.love` (auto-extracts embedded `libs/linux-x86_64/libpockidsp.so` on first launch).
    - **Windows (`Pockimusi-win64.zip`):** `pockidsp.dll` (`x86_64-windows-gnu`) beside `Pockimusi.exe`.
    - **macOS (`Pockimusi-macos.zip`):** `libs/macos-x86_64/libpockidsp.dylib` + `libs/macos-aarch64/libpockidsp.dylib` inside `Pockimusi.app/Contents/Resources/libs/` (plus embedded in `Pockimusi.love`).
    - **Self-contained `Pockimusi.love`:** embeds all 6 native libs + `manifest.txt` (works directly on Android LÖVE, desktop LÖVE, and falls back cleanly to `backend_love` on unsupported platforms).
- [x] Update [.github/workflows/web.yml](../../.github/workflows/web.yml):
  - Compile `pockidsp.wasm` with Zig and copy `pockidsp.wasm`, `pockidsp-worklet.js`, `pockidsp-bridge.js` into `dist-web/`.
- [x] **Optional v2-unlocked controls:**
  - [x] **Wobble (`src/instruments/patches.lua`):** lifted `NEEDS_BRIGHT` restriction on Audio Engine v2 (`native`/`web`) so every sustaining pitched patch can wobble via v2's real-time resonant filter & audio-rate wobble LFO (V1 keeps the bright-layer gate).
  - [ ] *Deferred for uncluttered playtesting:* Mix page per-track `PAN` (L/C/R), Track FX `ECHO` sync division (`1/8`, `1/8D`, `1/4`, `3/16`), optional filter `RESO` feel.
- [x] Update [SPEC.md](../SPEC.md) (§6, §9, §10, §12), [ROADMAP.md](../ROADMAP.md), and [FUTURE_PLANS.md](../FUTURE_PLANS.md).
- [x] **Default-backend cutover (2026-11-30, user decision, ahead of the device checks):** the app boots Audio Engine v2 by default. `display.txt` stores `audio_v2=1/0` (the old `audio_engine=` key was written for everyone while v1 was the default, so it is ignored and existing installs move to v2); `MENU → AUDIO ENGINE` picks V1 for the next boot. `conf.lua` only switches LÖVE audio off on Linux (ALSA can't share the device with miniaudio), so on Windows a failed v2 load still falls back to v1 with sound. `Synth:selectBackend("auto")` itself still means v1 on native, which keeps the headless test suite on v1 (`H.loadMain` seeds `audio_v2=0`). The device checks above still apply.

---

## 6. Sound Library Mapping Reference

### Pitched Patches (34 → 5 Topologies)

Every sounding patch responds to `bright` (filter cutoff / FM index / formant morph) and `move` (stereo detune / drift / shimmer) in v2.

| Topology | Patches (count) | Core DSP Recipe |
| :-- | :-- | :-- |
| **`voice_sub`** (Subtractive / Unison) | **16:** `bass_saw`, `bass_sub`, `bass_pluck`, `bass_808`, `bass_reese`, `bass_dnbsub`, `bass_hoover`, `lead_square`, `lead_saw`, `lead_pluck`, `lead_supersaw`, `pad_warm`, `pad_drone`, `pad_strings`, `pad_atmos`, `odd_swarm` *(+ future Brass wave)* | 1–5 PolyBLEP oscillators (saw/pulse/tri/sine, fixed-cent detune, stereo spread) + sub osc + click/air noise → resonant SVF LP/BP/HP with filter ADSR & velocity sensitivity → amp ADSR + pitch drop/dip env (`808`, `hoover`) + soft drive |
| **`voice_fm`** (2–3 Op FM / Modal) | **7:** `lead_keys`, `pad_bell`, `harp`, `pluck_rhodes`, `pluck_kalimba`, `odd_gong`, `odd_reverse` | Phase-modulated carrier + 1–2 modulators with independent index decay envelopes; modal inharmonic mode for `kalimba`/`gong`; reverse time-envelope (`r = dur - t`) for `odd_reverse` |
| **`voice_formant`** (Formant / Additive / Organ) | **8:** `bass_neuro`, `pad_choir`, `pad_vox`, `odd_talk`, `odd_throat`, `pluck_stab`, `odd_shepard`, `odd_just` | FM/saw/harmonic excitation → 2–3 parallel resonant bandpass formant filters (`F1`/`F2` morphed by `bright` or attack env for `neuro`/`vox`/`talk`/`throat`) + breath noise; additive ratio mode for `stab`/`shepard`/`just` |
| **`voice_ks`** (Karplus-Strong) | **1:** `pluck_nylon` | Noise-burst excitation into fractional-delay ring buffer + 1-pole loop damping + body EQ |
| **`voice_wave`** (4-bit Wavetable) | **1:** `odd_wave` | 32-step 4-bit quantized wavetable oscillator + optional SVF |
| **No-op** | **1:** `silent` | No voice spawned (harmony-only track) |

### Drum & Percussion Sounds (40 → Hybrid RT + PCM)

| Strategy | Sounds (count) | Notes |
| :-- | :-- | :-- |
| **Real-time drum synths (`voice_drum.c`)** | **24:** `kick_808`, `kick_909`, `kick_lofi`, `kick_acoustic`, `kick_gabber`, `snare_analog`, `snare_tight`, `snare_lofi`, `snare_gated`, `snare_brush`, `hat_closed`, `hat_tick`, `hat_open`, `cym_ride`, `cym_crash`, `clap_studio`, `perc_snap`, `perc_shaker`, `perc_wood`, `perc_tom`, `perc_conga`, `perc_cowbell`, `perc_agogo`, `fx_zap` | Pitch-sweep sine/tri bodies, 6-osc metallic square bank, multi-burst clap env, SVF noise shaping, continuous velocity-to-brightness & subtle per-hit noise/pitch variation |
| **C-pre-rendered PCM one-shots (`drum_pcm_gen.c`)** | **16:** `kick_funk`, `snare_funk`, `hat_acoustic`, `hat_half`, `hat_pedal`, `cym_ride_ac`, `cym_bell`, `cym_crash_ac`, `tom_high`, `tom_low`, `bongo_high`, `bongo_low`, `perc_tamb`, `perc_sidestick`, `fx_revsnare`, `fx_revcym` | Rendered once at C startup (~15 ms, ~2 MB RAM as `int16_t` with 2–3 noise variants on snares/hats/ride/bongos/tambourine), played through the PCM voice with pitch shift, velocity SVF, and hat choke |

---

## 7. Hardware (§10) Readiness & Out of Scope

**Enforced throughout Phase N so Daisy Seed / Teensy 4.1 (§10) stays cheap:**
- Zero heap allocation after `pocki_init` (exact memory footprint known at compile time via `pocki_mem_size()`).
- Configurable profile macros (`POCKI_MAX_VOICES`, `POCKI_ENABLE_PCM_DRUMS`, `POCKI_REVERB_SIZE`) so an SRAM-constrained MCU can shrink delay buffers without touching DSP code.
- Zero OS headers (`<pthread.h>`, `<stdio.h>`, `<stdlib.h>`, `<math.h>`) inside `native/src/` core files.

**Explicitly out of scope for Phase N (follow-ons):**
- User `.wav` sample browser / importer / sample-chop instrument (Phase J — unblocked by N3's PCM voice).
- MIDI out / USB clock sync ([FUTURE_PLANS.md](../FUTURE_PLANS.md) §11).
- Dedicated MCU board bring-up ([FUTURE_PLANS.md](../FUTURE_PLANS.md) §10).
- Deleting `backend_love.lua` (kept as a lightweight safety net until v2 native + Web are battle-tested across a full release cycle).
