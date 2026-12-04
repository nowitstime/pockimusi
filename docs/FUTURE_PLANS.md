# Pockimusi — Future Plans

Companion to [SPEC.md](SPEC.md), [ROADMAP.md](ROADMAP.md) and [FUTURE_INSTRUMENTS.md](FUTURE_INSTRUMENTS.md). The roadmap covers the phases already ordered. This file collects **feedback from playing and ideas for what comes after**: changes to the menus and the flow, song building, and the longer road to a new audio engine and hardware. Nothing here is scheduled. An idea moves to the roadmap once it is decided.

Legend: 👍 leaning yes · 🧪 try it first · ❓ undecided · 💤 later

---

## 1. Direction

1. **Workflow first.** Finish the concept in LÖVE until the workflow feels right. The workflow is cheap to change in Lua and expensive to change in a lower-level language or on a circuit board.
2. **Then the audio engine** (§9), once the workflow has settled.
3. **Then hardware** (§10), if a limit remains that software can't fix.

The LÖVE version stays as the edition anyone can download to a retro handheld. A dedicated device would be the full version of the same concept.

Two things keep the later remake cheap:

- Keep the engine headless: instruments, looper and harmony talk to audio only through the `Synth` calls.
- Don't polish sound inside the current engine beyond levels and patch choice; that work would be redone.

---

## 2. What playing has shown so far

| Finding | What it suggests |
| :-- | :-- |
| It has been played on the RG35XX throughout; the checks just weren't logged | ✅ The roadmap's "device check pending" lines are gone; findings go into the working sessions and the feedback files |
| The most fun setup so far is a laptop with an Xbox controller | Bigger controls, a bigger screen and good speakers all add up (§7, §10) |
| That clashes with the first idea: something for on the go | Treat them as two settings for one instrument; don't choose yet (§10) |
| A built-in speaker matters; headphones sound better on the RG35XX but are less fun | A constraint for any future device: a good speaker needs physical volume |
| Other people play notes within a second, but had to ask how to record and do the rest | The gap is the step after the first note (§5) |
| The early, simpler version was easier to read: one bright colour, a couple of options | Features were added faster than focus; pages need stripping back (§4) |
| Track page navigation feels wrong; every instrument's page looks the same | Rework the Track page (§3) ✅ |
| "Every instrument works the same" doesn't always suit the instrument | Loosen the grammar on the play surface (§6) |
| The chord mechanic is a favourite, but the harp's sound isn't always wanted | A chord track that makes no sound (§6.3) |

---

## 3. Track page rework ✅

Built; the details are in SPEC §3.4.

- **Controls swapped:** `LEFT / RIGHT` change the selected row (holding repeats); `L1 / R1` step the instrument, shown as tabs across the top. The safe swap stays: preview, applied on `SELECT` release, undoable.
- **Effect amounts are rows:** `TONE`, `DRIVE`, `ECHO`, `SPACE` follow the instrument's rows. The face buttons keep the on / off toggle, and a tap moves the cursor to that effect's row.
- **Picker:** every list row opens a shelf over the tape deck (group tabs, the group's items, full name, a map of the list). It replaced the carousel idea after mockups: the tape deck is unused while the page is open, so the shelf costs nothing. Number rows show a bar instead.
- **Swap card:** a previewed instrument replaces the rows with a card naming it.

Still open:

- 🧪 Play a short phrase on instrument preview; show that instrument's stage view behind the card.
- 🧪 The same picker for key and scale on the Transport page.
- ~~Patch groups, once there are more patches.~~ ✅ Built with the sound pool (SPEC §6).

---

## 4. Clarity pass

The aim is the focus of the early version with today's features. This would reshape Phase I (visual polish) and is worth doing before more features land on the same pages.

- Show the row you are on in full; dim or shrink the others.
- One bright highlight per screen, on the next thing to press. Decoration stays quiet.
- The first screen of each page holds only the two or three things changed most; rarely changed settings move off it.
- Hints show what each button does on the current instrument, which matters more once instruments differ (§6).

---

## 5. Learning it without help

- **First-run prompts:** a fresh session shows "tap L2 to record" until the first take lands, then the next step, then nothing.
- **Learn mode** 💤: a held button overlays the whole control map. Parked: there is no free button for it.
- **Test unwatched:** hand it over with one sentence ("it's a looper, make a beat"), leave for five to ten minutes, then ask to be shown what was made. Note what was never found, not only what was asked.

The target is not "no learning": depth is fine (Ableton is loved and not obvious). The target is that the first minute works alone.

---

## 6. Control grammar

### 6.1 Two tiers 👍

| Tier | Buttons | Rule |
| :-- | :-- | :-- |
| Global | `L2` record, `R2` performance, `SELECT` sound, `START` timing | Fixed everywhere, never reused |
| Play surface | D-pad, `B A Y X`, `L1`, `R1` | Belongs to the instrument. "Right thumb triggers, left thumb picks" stays a habit, not a law |

Drums already use the shoulders for note repeat. Octave stays on the shoulders where it is natural (Bass, Lead) and can give way where something else is more expressive.

### 6.2 Chord Harp: colour back on the shoulders 👍

> The Chord Harp needs a full revamp in its instrument pass; this idea goes into that pass rather than being built on its own.

Colour changes chord by chord; octave is set once. This answers SPEC §3.3's open question about a momentary colour gesture.

| Held | Chord colour |
| :-- | :-- |
| nothing | the `COLOUR` row's value (the base colour) |
| `L1` | sus4 (sparser) |
| `R1` | 7th (denser) |
| `L1 + R1` | 9th or add9 ❓ |

- Voicing octave becomes a setting row.
- Harp events already store their colour, and the Pad's full voicing and the followers' 7th read it, so holding `R1` on a V chord would carry the Pad and Bass into V7.
- ❓ Which colours go on which shoulder; whether the wide voicing (`L1 + R1` today) is kept anywhere.

### 6.3 A chord track that makes no sound 🧪

- **Works today:** record chords on the harp and mute that track (`R2` + its face button). Muting the chord source doesn't change the harmony (SPEC §5), so the followers still follow. Play this way for a few sessions first.
- **Option A:** a silent patch for the harp. Cheap, but it uses one of the four tracks. ✅ Built: `SILENT` on the harp's `PATCH` row.
- **Option B:** a chord lane outside the four tracks. Frees a slot, but adds a concept and needs somewhere to be recorded from. ✅ Built as track C (Phase K).
- **Also:** let the harp use the Pad and Lead patches, in case the problem is only the harp's sound. ✅ Built: the harp plays the whole sound pool (SPEC §6).

---

## 7. Controller experiments 🧪

- **Steam Deck:** LÖVE runs on it, so the current build should work as it is. Too big for the pocket version, but a stand-in for a larger device: full-size controls, a usable speaker, analog triggers, back buttons.
- **Analog controls on an Xbox-style pad:** today the left stick acts as a D-pad and the triggers are on / off. Try trigger pressure for drum velocity or Pad swell, and the right stick for bend or filter. Handhelds without them fall back to the digital controls.

---

## 8. Song building → [PHASE_M.md](phases/PHASE_M.md)

Decided and built in Phase M (SPEC §10.2). The proposal below was the starting point and is kept for the record; where it differs, PHASE_M wins.

### 8.1 Scenes

- A scene is what a session is today: four tracks with their instruments, sounds, settings and notes. Eight slots, A–H. Tempo and key stay song-wide.
- Each scene has its own four slots, so a song can use more than four instruments while every phrase still shows four tracks.
- **Copy** is the main move: copy A into B, then change one thing. That is how variations are made.
- A switch is queued and lands at the end of the loop.
- The autosave snapshot (`src/session.lua`) is already close to a scene.

### 8.2 The song is a recording of switching

- Arm song record, then perform: switch scenes and mute or unmute tracks. The app stores steps: scene, muted tracks, number of loops.
- Mutes do much of the arranging: an intro is the verse scene with only drums and pad; a breakdown is the chorus without drums.
- A strip of blocks shows the song for repairs (change a step's length, delete a step). Editing is for fixing, not for building.
- Playing live over the song gives one more layer.

### 8.3 Controls

- Hold `SELECT + START` (free today; sound + timing = song) for the Song page.
- The eight scenes sit in a ring, one per D-pad direction: flick towards a scene to queue it.
- Face buttons on the page: copy to the pointed slot, clear a slot, arm song record, play / stop the song.

### 8.4 Alternative: a grid

Each track switches its own loop independently (Ableton's session view). More flexible; needs a grid cursor and more explaining. Considered, not ruled out.

### 8.5 Open

1. Whole scenes or per-track clips?
2. Bars per scene (a 2-bar fill scene next to 4-bar scenes)?
3. Switch only at the loop end, or also at once?
4. Is the song performed, edited, or both?
5. Where does `.wav` export fit? It depends on the new audio engine (§9).

---

## 9. Audio engine v2 ✅ → [PHASE_N.md](phases/PHASE_N.md)

Implemented across Phase N0–N7 (portable C99 real-time DSP core + LuaJIT FFI on native + `pockidsp.wasm` AudioWorklet on Web + offline `.wav` loop export + cross-platform CI packaging, keeping v1 as fallback pending final RG35XX & browser live sign-off). The proposal below was the starting point and is kept for the record; where it differs, PHASE_N wins.

The current engine plays pre-rendered samples through LÖVE sources. Its limits:

- Notes start on a frame, so timing can be off by up to about 16 ms.
- Envelopes and glides move in 60 Hz steps.
- The only filter is the EFX low-pass, without resonance.
- There is no mix bus: no limiter, no true meters, no sidechain, no practical `.wav` export.

| Option | Gain | Cost |
| :-- | :-- | :-- |
| Own mixer in LuaJIT feeding a queueable source | Sample-accurate timing, real filters, a bus | Garbage-collection pauses become dropouts; CPU headroom on the H700 unknown |
| **Native DSP core (C, Rust or Zig) loaded from LÖVE via FFI** 👍 | The same with headroom, plus offline render for export | A cross-compiled library in the port; the looper sends timestamped events |
| Full rewrite on SDL2 | Faster boot, less memory | Loses the working Lua logic, UI and most tests |

Written as portable C (fixed blocks, no allocation), the native core could later run on a microcontroller (§10).

What it would allow: band-limited oscillators, a resonant filter with its own envelope, a master limiter, kick sidechain, tempo-synced delay, stereo and pan, `.wav` export.

---

## 10. Hardware 💤

Portability and comfort are two settings for the same instrument. A ladder, cheapest first:

1. **No new hardware:** handhelds with analog sticks; USB DAC and USB MIDI out or clock over OTG.
2. **Add-on:** a small RP2040 box with encoders or pads, as USB MIDI or HID.
3. **Linux board:** Pi Zero 2 or CM4 with an I2S DAC, running the same code.
4. **Microcontroller:** Daisy Seed or Teensy 4.1. The only step that needs the full low-level rewrite.

**Step 0 on the same handheld: the appliance image.** An SD card image that boots the RG35XX Plus straight into Pockimusi in about 5 s, turning it into a single-purpose instrument. Plan in [APPLIANCE_IMAGE.md](APPLIANCE_IMAGE.md); after Phase N.

Form factor: something Steam Deck-shaped has full-size controls, a bigger screen and room for a real speaker, and still goes in a bag. Smaller cases rule out a good speaker.

---

## 11. Other candidates

- MIDI out and clock sync.
- Transport setting rows, which would give replace / overdub and auto-stop a home (both blocked today by "no free button", SPEC §4).
- Named session slots, before or alongside scenes.
- More devices: resolution scaling.
- ✅ **Fun stats page** (asked for and built 2026-12-02): MENU → MY STATS. RACE view: instruments by notes played, as bars that race and overtake on open. TALLIES view: notes played (all time and this session), time jamming, longest jam, bends, loops recorded, chords played, favourite instrument, sound and effect, busiest track, home key, fastest BPM, days played, patterns saved, songs and WAVs. Counters live in `stats.txt` (`src/stats.lua`), written with the next real change and on quit. The FPS / CPU overlay is now called PERF METER. Ideas for later: a per-day history for a real bar-chart race over time, and records ("new longest jam" toasts).
- Housekeeping: ✅ README and licence, ✅ CI, ✅ release builds (`Pockimusi.love` stays committed so any device can download and play it without cloning or building), ✅ phase docs in a `docs/` folder, ✅ `ui/chrome.lua` split into `ui/chrome/`, ✅ the rename to Pockimusi (window title, launcher, `.love`, folder and save path, with a one-time copy of old saves).

---

## 11b. Look review follow-ups (2026-12-02)

From the real-render look review and your answers to it. Settings-page looks and the drum colour are on test now (MENU → TESTING → PAGES: STAGE and DRUMS: COLOUR).

- 🧪 **Settings pages in moonlight.** MOON (default): the instrument's sky as faint silver outlines over a ground with a trace of its colour, so you can still tell whose page it is. TINT is the same sky filled and nearly grey; COLOUR is the old look.
- 🧪 **Drums off red**, so red means record and danger. CORAL (default), EMBER, LIME, or the old RED.
- 👍 **One bottom shelf.** The shelf is the anchor that ties every page together, and the effects rack stays: it makes effect settings readable and obvious for new players. It needs more style (moon-phase dials, star-dot meters instead of LED ladders), and the picker cards and tape deck need to share its frame and weight so the cards stop looking generic next to it.
- 👍 **Blank spaces.** FRESH's empty disc on the right, the four empty circles on the song's Track S page, and mute drawn two ways (coloured on MIX, grey on LIVE FX).
- **Song page:** a complete revamp is planned (yours; it may change how song mode works, and silver needs background art if used). **Track S** settings: total overhaul. **MIX** is probably right as it is.
- In progress already: button hints (one grammar), the instrument passes (bare worlds on roller, wobble and breaks).
- ✅ Small fixes: harp shoulders say OCT -1 / OCT +1; a selected menu row names what B does (OPEN, PLAY, EXIT); the FOLLOW chip just says FOLLOW (no "NO CHORDS"), in the same grey as the other chips, and the Track page row drops "NO CHORDS YET".

---

## 11c. From the research rounds (2026-12-04)

Two research boards on the "Pockimusi Corners Ideas" canvas: the most praised tutorials (games and products), and tools people call both intuitive and powerful (grooveboxes, handheld trackers, creative apps, keyboard-first software). The "Round 6" board mocked six ideas from them on the real app; four are built (PHASE_O.md, Round 6). The onboarding ideas (the guide path) are in PHASE_O.md §O2b.

**The short version.** Tools that are easy and deep at once share a few habits: depth comes from combining a few parts that each mean one thing; the screen shows what each control does right now; every change is heard at once and can be taken back. Pockimusi already does most of this, and it's why the playing feels right. Protect it as features land:

- **A small grammar.** Right thumb = what plays, D-pad = where, shoulders = lower / higher, `L2` records, `R2` performs, at most two buttons plus the D-pad (SPEC §3.1). Trackers proved a grammar works; it was their tables that felt hard, so keep the stage and leave the tables out.
- **Modes you hold.** SOUND and the Clock are held pages: let go and you're home. Swaps preview while held. The modes that stay on (record latch, menu, song mode) are the loud ones.
- **The screen labels the controls as they are now.** The pads on the right and the D-pad on the left, where the thumbs are; the corners and floor say what `L2`, `SELECT` and `START` do now; held keys relabel the pads. Colour for instruments, red only for record.
- **Play first, depth one step away.** The play screen is the floor, SOUND and the Clock are one hold away, the menu is the third level.
- **Hard to sound bad.** Scale degrees, chord-follow and the D-pad's chords (including the borrowed ♭VI, ♭VII, iv).
- **Failure is cheap.** Undo is 64 steps deep; nothing a guide does may overwrite or clear a take.

### Keep: grab what you just played 👍 ❓ how

The best idea often comes before anyone presses record. You want something like this; Ableton's Capture MIDI is one of your favourite things in Ableton. Not decided: how it works. Takes are events, not audio, so holding the last few bars costs almost nothing.

Seen elsewhere: **Ableton Live, Capture MIDI** (always listening; press Capture and what you just played becomes a clip). **Roland SP-404MKII, Skip Back Sampling** (saves up to the last 40 seconds you played). **Teenage Engineering EP-133, Commit** (copies the scene and moves you into the copy; worth a look for song mode, which is your pass).

Three ways it could work:

1. **A capture gesture** (closest to Ableton). Nothing on screen while you jam; one gesture turns the last loop's worth of what you played on the active track into a take. Needs a gesture: a double tap of `L2` is one candidate (a single tap still starts recording at once; a quick second tap with nothing played in between drops that empty take and keeps instead).
2. **Record reaches back** (closest to SP-404). No new gesture: tapping `L2` starts recording and also keeps the loop you just played. The simplest, but it can keep a jam you didn't want (undo is right there).
3. **Visible ghosts** (the Round 6 mock). What you play while not recording shows on the loop as hollow ghost notes, so you can see it's listening. When you stop, the record corner offers `2× L2 KEEP 4 BARS`, glowing on the beat; once kept it says `KEPT 4 BARS` in the track's colour, and the floor offers undo.

Leaning: 1, maybe with 3's ghosts to show it's listening. Open questions:

- ❓ The gesture (for 1), or whether reaching back (2) surprises people.
- ❓ How much is kept: the last loop's length (notes land where they fell in the loop, the most recent pass on top), or everything since you started playing, up to the loop's length.
- ❓ What shows while jamming: nothing, ghosts, or a small counter in the record corner.
- It also answers the guide's patience question (PHASE_O §O2b): someone happily jamming without recording loses nothing.

Next step: mock the picked way, or build it as a test switch to try by playing.

### The pads play themselves ❓

From the tutorials board ("show it before you ask": Portal shows the portal gun firing by itself on a pedestal before you hold it; Rhythm Heaven plays an example of the timing first). On a fresh, silent session the pads would play one short phrase by themselves, in time and in the track's sound, each lighting as it sounds with a faint arc from pad to pad, then fall back to breathing. It would never record or repeat, and would stop on any press. Mocked as an animation on the "Round 6" board.

Your take: maybe. It could help a tutorial, but it may be unnecessary, strange, or leave someone wondering why it happened. If it comes back, it belongs in the guide (PHASE_O §O2b), behind the same switch as the other cues, and probably only in the coach or the demo, where the reason is clear.

### Watch-outs from the same tools

- **One combo, two unrelated jobs.** `SELECT + START`: hold 0.3 s for the menu, a quick tap for the song page (only while song mode is on). A button with more meanings misfires more often. Watch whether new people land on the song page when they meant the menu, once song mode is in use; any fix belongs to your song-mode pass.
- **Every combo used up** (LSDJ's most common complaint). Keep the two-buttons-plus-D-pad rule. Help › Controls is the check: if a new combo doesn't fit on that one page, the grammar is getting too big.
- **Labels for everything** (the Deluge printed every shortcut and still reads as a mess). Show what applies now, as the floor does.
- **Depth with no door.** The way to the second level has to be obvious: `HOLD SELECT SOUND` and the idle Clock hint are the doors today.
- **Friendly or fast, not both.** Blender kept both by letting experts switch; here that's CLASSIC and a `HINTS` setting (PHASE_O §O2d).

### Smaller ideas

- 💤 A printable one-page controls card, from the same list as Help › Controls.
- 👍 Help › Controls has its own list today (`Chrome.HELP_CONTROLS` in `src/ui/chrome/menu_help.lua`). Keep it in step when a combo changes; building it from the floor's hint data, or a test that compares them, would stop it drifting.
- 💤 MIDI export as the hand-off to the computer, where you tighten timing on a grid (Novation Circuit's split between the box and its browser editor). See §11 (MIDI out).

---

## 12. Suggested order

1. ~~Track page: control swap, effect rows, picker (§3)~~ ✅
2. Harp colour on the shoulders (§6.2), as part of the Chord Harp revamp
3. Clarity pass and first-run prompts (§4, §5)
   - Keep (§11c), once the way it works is picked
4. Song building, once designed (§8)
5. Audio engine v2, then hardware (§9, §10)
