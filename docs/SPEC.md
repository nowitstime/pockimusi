# Pockimusi — Design & Technical Specification

**Name:** Pockimusi (*POCK-ee-MOO-see*: pocket + music). Written **Pockimusi** in prose, **POCKIMUSI** on screen, `pockimusi` for ids. The app was first called PocketGroove; the code, launcher (`Pockimusi.sh`), `.love` file, `pockimusi/` folder and save folder now use the new name, and the first launch copies old PocketGroove saves across (`src/migrate.lua`, plus the launcher on PortMaster).

**Target hardware:** Anbernic RG35XX Plus (Allwinner H700, ARM64 Linux, 1 GB RAM, 640×480 4:3 IPS, no touchscreen, **no analog sticks**), Steam Deck, desktop PC, Android, and Web browsers
**Engine & runtime:** LÖVE 11.5 running on the dedicated RG35XX Plus mainline Linux appliance image (`image/`, KMS/DRM + Mesa Panfrost + `pocki-powerd`/`pocki-usbd`), PortMaster (`gptokeyb` fallback), native desktop/Android, and Web (`love.js` + `pockidsp.wasm` AudioWorklet)
**Architecture:** headless domain engine (Input, Looper, Harmony, Synth, Instruments, Theory) + portable C99/C11 DSP core (`native/pockidsp`) + a 640×480 vector view (Chrome)

Companion: [ROADMAP.md](ROADMAP.md) says *in what order* this gets built.

> **Status legend:** ✅ implemented · 🔧 implemented but changing · 📐 designed, not built · ❓ open question

---

## 1. Design philosophy

1. **Playable without looking.** Every button has one clear job. Depth comes from *combining* simple controls, not from adding features to each control. The screen confirms what you did; it should not be required to do it.
2. **Same grammar on every track.** A button's *role* is the same on every instrument (§3). Learn it once.
3. **Zero-setup jamming.** The master loop is always rolling. Recording is a gesture, not a menu.
4. **Instrument ≠ sound.** An instrument is *how you play*. A sound is *what comes out*. They are chosen independently (§6).
5. **Four instrument tracks plus the song's chord lane, always visible.** The screen is sized for exactly four instrument tracks. Tracks are *slots*; the instrument in a slot can be swapped (§7). Four is a fixed design limit. Track C, the chord lane, sits outside the slots as a thin strip above them (§5.1). ✅
6. **Hard to play a wrong note.** Pitched instruments play scale degrees, and can follow track C's chords (§5).
7. **Look and feel together.** Each instrument pass includes its stage view in the shared visual template; the base look is set early and refined per instrument.
8. **Self-contained procedural audio.** All sounds are generated in RAM at boot. Optional `.wav` loading is a later milestone.

---

## 2. Hardware input abstraction ✅

All hardware maps to a virtual button table (`down`, `pressed`, `released`). Gamepad and keyboard are equivalent. On-device testing shows 8-way diagonals are reliable.

| Virtual | RG35XX Plus | SDL gamepad | Keyboard |
| :-- | :-- | :-- | :-- |
| `UP/DOWN/LEFT/RIGHT` | D-pad | `dp*` / left stick | `W S A D` |
| `B` (south) | bottom face | `a` | `J` / ↓ |
| `A` (east) | right face | `b` | `K` / → |
| `Y` (west) | left face | `x` | `U` / ← |
| `X` (north) | top face | `y` | `I` / ↑ |
| `L1` / `R1` | shoulders | `leftshoulder` / `rightshoulder` | `Q` / `E` |
| `L2` / `R2` | triggers | `triggerleft/right` axis, `leftstick/rightstick` | `Shift` / `Space` |
| `SELECT` | select | `back` | `Tab` |
| `START` | start | `start` | `Enter` |

---

## 3. Control grammar

### 3.1 Roles by physical zone ✅

| Zone | Role | Meaning |
| :-- | :-- | :-- |
| Right thumb `B A Y X` | **Trigger** | *What* plays and *when* |
| Left thumb D-pad | **Pitch / harmony / expression** | *Where* in pitch or harmony, or how hard the hit is |
| Shoulders `L1 R1` | **Register & density** | `L1` = lower / sparser, `R1` = higher / denser, both = a special "extra" |
| `L2` | **Record** | Latch or momentary (§4) |
| `R2` | **Performance** | Mutes and punch-in FX; with `L2` = erase |
| `SELECT` (hold) | **Sound page** | Sounds, settings, instrument and effects for the active track (§3.4) |
| `START` (hold) | **Transport = timing** | Tempo, key, scale, bars, and the active track's grid and swing (§3.5) |

**Rule:** a gesture may use at most two buttons plus the D-pad. No nested menus.

### 3.2 Instruments at a glance (target)

| Instrument | D-pad | `B A Y X` | `L1` | `R1` | `L1 + R1` |
| :-- | :-- | :-- | :-- | :-- | :-- |
| **Drums** ✅ | dynamics × articulation (§3.2a) | 4 pads | 1/4 repeat | 1/8 repeat | 1/16 repeat (1/12T on triplet grid) |
| **Chord Harp** ✅ | 9 chords (§3.3) | 4 strings of the chord | voicing −1 oct | voicing +1 oct | wide voicing |
| **Bass** ✅ | root on neutral + 8 directions (2–8, `↓` = 5th below) | articulations (§7.3) | oct −1 | oct +1 | — ❓ |
| **Pad** ✅ | brightness / movement | voicings + swell (§7.4) | oct −1 | oct +1 | — |
| **Lead / Arp** ✅ | as Bass; for arps, where the pattern starts | note + 3 arp patterns from `ARP STYLE` (§7.5) | oct −1 | oct +1 | arp rate ×2 |

Grain is retired as an instrument; its textures are the **Pad's patches** (§7.4). ✅ Chord harp shoulders shift the voicing octave; chord colour is on the Track page (§3.3). ✅

### 3.2a Drums: the D-pad is two axes ✅

The D-pad modifies every hit while held. It is read as two independent axes so a slip into a diagonal still gives roughly what was meant; diagonals never have meanings of their own.

| Axis | ← / ↓ | → / ↑ |
| :-- | :-- | :-- |
| Vertical = **dynamics** | `DOWN` ghost (40 %, short) | `UP` accent (100 %, longer) |
| Horizontal = **articulation** | `LEFT` flam: grace note 28 ms before the hit | `RIGHT` ratchet: 3 hits inside one 1/16 (one triplet step on 1/12T) |

- Diagonals combine both axes (`UP+LEFT` = accented flam, `DOWN+RIGHT` = ghost ratchet).
- Flam and ratchet are stored on the event (`orn = "flam"`, `ratchet = 3`). On playback the flam's grace note fires just before the beat, so the main hit stays on the grid.
- Pad tuning moved off the D-pad (it was ±4 st) and will become a per-pad setting.
- **Note repeat (L1/R1)** is locked to the grid. A press within 45 ms of a tick plays at once and stands in for that tick, so it never doubles. A press further away waits for the next tick, and still plays there even if the pad is released first. Repeats follow the track's swing.
- **Choke:** closed hats cut a ringing open hat.
- **Display:** the face buttons stay unlabelled. The centre shows four lanes ordered like the button diamond (X, Y, A, B top to bottom), each with a mini diamond, the pad's sound and a step strip: bar height = dynamics, a tick before = flam, slivers = ratchet.

### 3.3 Chord map & colour

D-pad picks one of 9 chords from the current key: neutral = **I**, `↑` = **♭VI** (was a second I), `↖` ii, `↗` iii, `←` IV, `→` V, `↓` vi, `↙` ♭VII, `↘` iv (borrowed). ✅ (plan: [PHASE_D.md](phases/PHASE_D.md))

- **Chord colour** (triad, 7th, 9th, sus4, add9) is a **Track page setting row** (§3.4), set once and left. ✅ Strings per colour: triad root-3rd-5th-8ve · 7th root-3rd-5th-7th · 9th root-3rd-7th-9th · sus4 root-4th-5th-8ve · add9 root-3rd-5th-9th. The 7th comes from the scale, so V7 is dominant (G7) and vi7 is minor (Am7).
- ❓ Momentary colour gesture for live variation. Decide after playtesting.

### 3.4 Sound page (hold `SELECT`) ✅ / 📐

On screen it is `SOUND` (its tag, the top bar's badge and the `HOLD SELECT SOUND` hint) since 2026-12-03; older notes call it the Track page. On S the same hold opens the song rows, tagged `SONG`.

The same layout on every instrument:

| Control | Job |
| :-- | :-- |
| `UP / DOWN` | Move the row cursor |
| `LEFT / RIGHT` | Previous / next value for the selected row; holding repeats. A press previews a sound at once; held scrolling previews once it settles ✅ |
| `L1 / R1` | Preview the previous / next instrument for this slot (§7); applied on `SELECT` release. The instruments are a carousel across the top of the page: the selected one in the centre, the rest a ring that fades towards the edges. The catalogue runs group by group (RHYTHM, BASS, CHORDS, TEXTURE, LEAD); each tab has a bar in its group's colour and a hairline marks where a group ends; the swap card is tinted in the group's colour and names the group ✅ (Phase L) |
| Face tap | Effect on / off: `X` tone, `Y` drive, `A` echo, `B` space. The cursor jumps to that effect's row ✅ |
| `SELECT` tap (< 0.25 s, no combo) | Next track 1 → 2 → 3 → 4 → C (the chord lane, §5.1) → 1 ✅ |

**Rows** are the place every per-track option lives, so a new option costs a row, not a button. ✅ today: drums have `KIT, X, Y, A, B` (the kit row swaps all four sounds; a pad row swaps one); other instruments have a single `PATCH` row. The cursor opens on the **last pad you hit**, so "hit the snare, hold SELECT, press RIGHT" swaps the snare.

**Setting rows** ✅ are added below the sound rows and drawn as hollow rings (sounds are stars); `LEFT / RIGHT` change their value, with no sound preview. All core instruments' setting rows are built:

| Instrument | Sound rows | Setting rows |
| :-- | :-- | :-- |
| Drums | `KIT, X, Y, A, B` | `TUNE`, `LEVEL` (for the selected pad), `VARIATION` (§7.1) |
| Chord Harp | `PATCH` | `COLOUR`, `FOLLOW` (§7.2) |
| Bass | `PATCH` | `GLIDE`, `FOLLOW`, `PUMP` (§7.3) |
| Pad | `PATCH` | `FOLLOW`, `ATTACK`, `RELEASE`, `PUMP` (§7.4) |
| Lead / Arp | `PATCH` | `ARP STYLE`, `ARP NOTES`, `ARP RATE`, `REGISTER`, `FOLLOW`, `PUMP` (§7.5) |

**Effect rows** ✅ follow every instrument's rows: four swappable slots (`X`, `Y`, `A`, `B`, defaulting to `TONE`, `DRIVE`, `ECHO`, `SPACE`) chosen from 16 stereo effects (§9.4). `LEFT / RIGHT` changes the amount in 10 % steps; changing it switches the effect on, and 0 switches it off. The list wraps, so the effects are also a few presses `UP` from the top row.

**Row types** ✅ decide how a row is shown and changed:

| Type | Row carries | Shown as |
| :-- | :-- | :-- |
| List (sounds, kits, patches, colour, follow, glide, ...) | `items` (label, optional `group` and `full` name) and `index` | The **picker**: a shelf over the tape deck while the row is being changed |
| Number (`TUNE`, `LEVEL`, the four effects) | `amount` 0..1 | A bar in the row; no picker |

The picker shows group tabs when the list has groups (the 40 drum sounds: kick, snare, hat, ...), the current group's items as chips (a list without groups shows up to five around the current item), and a bottom line with the full name, a map of the whole list and the position. It closes 1.2 s after the last change, or when the cursor moves.

The list shows six rows at a time and scrolls with the cursor (marks show when there is more above or below). ✅ Timing settings (grid, swing) stay on the Transport page.

✅ **Safe instrument swap:** `L1 / R1` only previews the next instrument; it is applied when `SELECT` is released. While a swap is previewed a card with the new instrument's name takes the place of the rows, and the rows and effects wait. Applying stashes the old instrument, state and events on the undo stack, so **undo restores them** (one stack for takes and swaps, `L2 + R2 + LEFT`). Stepping back to the current instrument cancels the swap and brings the rows back; the instrument shelf over the tape deck stays up, marking it `NOW`, until a row or an effect is used. ✅ Same-class swaps (Bass ↔ Lead, both mono-melodic) keep events, because v2 events store degrees (§8).

### 3.5 Clock = timing (hold `START`) ✅

| Control | Job |
| :-- | :-- |
| `L1 / R1` | BPM −5 / +5 (60–240); held, it keeps stepping, faster after 1.5 s ✅ |
| `LEFT / RIGHT` | Key (root) |
| `UP / DOWN` | Scale (next / previous) |
| `B` | Bars 2 / 4 |
| `A` | Grid for the active track (1/4 → 1/8 → 1/16 → 1/12T → FREE) |
| `Y` + `UP / DOWN` | Swing for the active track, 50–75 % in 2 % steps |
| `X` | Metronome click on / off |
| `START` tap | Play / pause; double tap = reset playhead to 1.1 and silence everything still ringing (stuck notes, echo and reverb tails); it keeps playing if it was playing and waits there paused if it was paused |

The D-pad holds the musical choices (key, scale), the shoulders the tempo. BPM, key, scale and bars are global. Grid and swing belong to the active track and are drawn in its colour. 

✅ **Click and count-in:** `X` cycles click **off → on → count-in → on + count-in**. With count-in, a record *tap* arms recording instead of starting it: the beats are clicked and counted down in the top bar, and recording latches at the next bar line (the one after, if that is under two beats away), opening a 1/16 early so a note played a touch ahead still lands on beat 1. Tap again, or pause, to cancel. From a paused clock the count starts the clock one bar before the loop's start. Holding `L2` still punches in at once.

### 3.6 Other global combos ✅

| Combo | Action |
| :-- | :-- |
| `R2` + `B/A/Y/X` | Mute tracks 1/2/3/4 (the pads name their tracks, `1 DRUMS` … `4 PAD`, in each instrument's colour; a muted one is dark with a dashed ring) |
| `R2` + D-pad (hold) | Master punch-in FX: ↑ stutter, ↓ half-speed, ← low-pass sweep (a volume duck without EFX), → bitcrush |
| `SELECT + R2` | Mix page: `LEFT/RIGHT` track/master, `UP/DOWN` level, `B/A/Y/X` mutes, `L1/R1` master trim |
| `L2 + R2` + `B/A/Y/X` | Erase that pad/action on the active track |
| `L2 + R2` + `LEFT` or `L1` | Undo last take |
| `L2 + R2` + `START` | Clear active track |
| `L2 + R2 + SELECT` (hold ~1 s) | ✅ Fresh session: clear every track's notes and mutes, keep the setup; undoable (§10) |
| `SELECT + START` (hold 0.3 s) | ✅ Menu (§10.1). On the Clock page a quick `SELECT` tap still changes track |
| `SELECT + START` (quick tap) | ✅ Song mode: go to S (§10.2) |
| `R2 + L1 / R1` | ✅ Song mode: fade out / in, from any page (§10.2) |

🔧 Mix page level should change once per press (plus key repeat), not every frame.

---

## 4. Recording model ✅ / 📐

Hybrid **latch / momentary** on `L2` ✅:

- **Tap** `L2` (< 0.25 s, no other button used): toggle record on/off (latched).
- **Hold** `L2` (≥ 0.25 s): record only while held (momentary punch-in).
- Combos with `L2` never toggle the latch.
- The top bar always shows `REC LATCH` / `REC HOLD` / `PLAY`.

Changes:

- ✅ **Takes split per loop pass**: while recording, a new take starts every time a full loop has gone by since recording began, so undo removes one pass, not the whole session. A note held across that boundary stays one note.
- ✅ **Count-in** (§3.5).
- **Held notes** record their length and bends (§8); a note still held at the loop seam is handled cleanly.
- ❓ Replace vs overdub toggle. ❓ Auto-stop after one pass. Not built: both need a control and the Transport page has no free button.

---

## 5. Harmony: track C & chord-follow ✅ (details: [PHASE_D.md](phases/PHASE_D.md), [PHASE_K.md](phases/PHASE_K.md))

There is always a **current chord** at every point in the loop. **Track C (§5.1) is the only chord source**; a small `Harmony` module resolves it:

1. ✅ A live change played on track C without recording, or a progression being tried on its stamp wheel, wins for as long as it lasts.
2. ✅ Track C's chords: the most recent chord at that point of the lane (wrapping: before the lane's first chord, the last one carries over; a chord up to a 1/16 late still counts on the beat).
3. ✅ Otherwise the **tonic** (I of the current key and scale).

A Chord Harp's chords (recorded or live) are its own and steer nothing. So nothing depends on writing chords first: with track C empty, followers simply play in the key.

### 5.1 Track C: the chord lane ✅ (details: [PHASE_K.md](phases/PHASE_K.md), code `src/instruments/lane.lua`)

- **What:** a silent built-in track outside the four slots (`Looper.tracks[Looper.LANE]`), reached with `SELECT` taps after track 4. No `PATCH`, no mute, no effects; always the chords.
- **Length:** `BARS` row, 2 / 4 / 8 / 16, independent of the loop. The looper counts loop passes (`Looper.pass`), so a lane longer than the loop plays a different part on each pass; a shorter one repeats. A double `START` tap returns to pass 1. A longer `BARS` repeats what is there; a shorter one drops the end (undoable).
- **The playhead is the cursor; `B` writes where it is heading.**

| Control | Clock running (live) | Clock stopped (writing it out) |
| :-- | :-- | :-- |
| D-pad | Which chord | Which chord (the outlined box under the playhead is where it goes) |
| `B` | Change at the next box (up to a 1/16 late counts for the box just begun). Recording: written; not recording: the followers play it for one box, nothing written | Write this box, step on |
| `L1` / `R1` tap | — | Step back / on a box (the chord carries on) |
| `A` held + D-pad | Colour the chord playing | Colour the chord behind the playhead |
| `Y` | Clear the box playing (hold: keep clearing each box reached) | Clear the box under the playhead (it doesn't move) |
| `X` held | The progression wheel: point at one to hear it on the other tracks; `L1` / `R1` flip the page; let go = picked, nothing written | The same |
| `X` tap | Stamp the picked progression from the box the playhead is on, no waiting | Stamp it from the playhead's box, step past it |

- **One box = one `GRID` unit:** 1/2, 1 (default), 2, 3 or 4 bars. `B` writes one box, a stamp puts one chord in each box, `Y` clears one box. Changing `GRID` moves no chords; the chart just redraws its boxes (the last box stops at the lane's end).
- **The same chord twice in a row joins into one** on the timeline, so a long chord is the same chord again, or a box stepped over. Lengths mix freely: pick the finest grid you need.
- Writing a box leaves the rest of the lane as it was: a chord that was sounding at the end of the box comes back there if more chords follow.
- Undo: stopped writes, stamps, colours and clears are one undo per press; recording live is one undo per pass of the lane.
- **Rows:** `BARS`, `GRID`, `PREVIEW` (`STRUM` / `STAB` / `OFF`: the chord plays softly as you write with the clock stopped), `SOUND` (the preview sound, default `HARP`), `COLOUR` (for new chords), `SPICE`.
- **Wheel:** page 1 POP, 50S, SAD POP, ROCK, JAZZ ii-V-I, ROYAL ROAD, MIXO, CANON; page 2 DESCEND, HEROIC, BITTERSWEET, BLUES 8.
- **FOLLOW:** a follower's `FOLLOW ON` row reads `ON - NO CHORDS YET` while nothing sets chords (it then plays as `OFF`); starting to record with `FOLLOW OFF` while chords are set warns.
- Saved with the session (settings and chords); a fresh session clears it.

**Followers** (Bass, Pad and Lead/Arp) have a **FOLLOW** setting row (Track page, default **on**):

- **On:** a note's stored *degree* (for the Pad: its voicing shape) is played relative to the chord at the note's start. Recording or changing chords later re-harmonises lines already recorded. A held bass note keeps its pitch through a chord change; a held **Pad** chord moves to the new chord, on the chord's own tick (§7.4).
- **Off:** the note's stored *absolute pitch* is played, exactly as recorded.

Live playing uses the same rule, so what you hear while playing is what replays.

Mapping (follow on): chord roots more than a tritone above the key root are played below it (V = G below C). Degree 1 = chord root, 3 = chord third, 5 = chord fifth, 7 = chord seventh, 8 = octave, L5 = fifth below. On diatonic chords, 2, 4 and 6 walk the key's scale from the chord root; on borrowed chords (♭VI, ♭VII, iv) they are +2, +5 and +8/+9 above the root. ❓ Tune after playtesting.

Clearing track C makes followers fall back to the tonic; nothing breaks.

---

## 6. Sounds: instruments vs sound pools

| | **Instrument** (controller) | **Sound** (voice) |
| :-- | :-- | :-- |
| Defines | button/D-pad mapping, stage view, event format | the audio that plays |
| Chosen on | Track page `LEFT/RIGHT` | Track page sound rows, `L1/R1` |

Two shared pools:

1. **One-shot pool** — drum hits, perc, FX. Any drum pad can hold any one-shot. ✅ 40-sound catalogue (`src/synth/catalog.lua`), sorted by category, and eleven kits (808 Classic, 909 House, Lo-Fi, Acoustic, Latin, Industrial, Funk Breaks, Jungle, Latin Breaks, Neuro, Liquid; a changed pad marks the kit with `*`). On v1, the acoustic sounds are built in the background after boot and snares/hats/claps render three variants; on Audio Engine v2 (§9.4), 24 drums synthesize live at audio rate and 16 acoustic/FX sounds pre-render once in C (~25 ms startup). ✅ (Phase L, N3)
2. **Pitched patch pool** ✅ — one catalogue (`src/synth/catalog.lua`, v1 wavetable renderer in `src/synth/synths_bank.lua`, v2 real-time DSP in `native/src/`) shared by Chord Harp, Bass, Pad, Lead/Arp, Roller, Wobble, Strum, Slide, Dial, and Valves. On v1 a patch has an *attack one-shot*, a *seamless loop*, or both (§9.2); on v2 every patch synthesizes live across 5 topologies (§9.4). Each instrument's `PATCH` row lists the whole pool with its own group first.

   | Group | Patches |
   | :-- | :-- |
   | `BASS` | `SAW`, `SUB`, `PLUCK`, `808`, `REESE`, `DNB SUB`, `NEURO`, `HOOVER`, `ACID`, `FM BASS` |
   | `LEAD` | `SQUARE`, `SAW`, `PLUCK`, `KEYS`, `SUPERSAW`, `BRASS`, `MUTED`, `ORGAN`, `FLUTE` |
   | `PAD` | `WARM`, `BELL`, `CHOIR`, `DRONE`, `STRINGS`, `ATMOS`, `VOX`, `SHIMMER` |
   | `PLUCK` | `HARP`, `NYLON`, `GUITAR`, `RHODES`, `KALIMBA`, `STAB`, `SILENT` |
   | `ODD` | `SHEPARD`, `JUST`, `THROAT`, `WAVE`, `GONG`, `REVERSE`, `TALK`, `SWARM` |
   | `CUSTOM` | `CUSTOM SYNTH` (`custom_1`, editable per-track synth on Audio Engine v2; 43 patches total) |

   - **Restrictions come from what a patch has, not from who owns it.** The Pad and Wobble need a sustaining patch, so they skip one-shot patches (`HARP`, `NYLON`, `KALIMBA`, `GONG`, `REVERSE`). `SILENT` is offered only to chord instruments (the Chord Harp): the chords still drive the followers. On v1, Wobble filters to patches with a bright layer (`NEEDS_BRIGHT`); on Audio Engine v2, every sustaining patch has a real-time resonant filter and audio-rate wobble LFO, so Wobble unlocks all sustaining patches.
   - **A patch says how it behaves** and instruments read that: `rings` (notes ring out by themselves and overlap) or `sustains` (a note lasts as long as it is held). Bass and Lead are mono on a sustaining patch and overlap on a ringing one. The Chord Harp, whose presses have no length, lets a ringing patch ring and holds a sustaining one for 0.35 s.
   - **Register belongs to the instrument.** A patch stores the octave its 0 semitones plays; the instrument's register (Bass C3, the others C4) moves any patch into its own octave.
   - **Voice count belongs to the instrument** (Bass 6, Lead 8, Harp 8, Pad 12); a patch's pools grow to what is asked.
   - **Generated on first use.** Only the eleven original patches are generated at boot; the others when first selected or loaded, so the boot time doesn't grow with the catalogue.
   - Adding a patch = one entry in the catalogue; every instrument that can play it lists it.

Goal: swapping the patch changes how the part sits with the drums **without changing how you play it**.

---

## 7. Instruments

Four slots, default **1 Drums · 2 Bass · 3 Lead/Arp · 4 Pad** (`Config.DEFAULT_INSTRUMENTS`). One catalogue, in group order (`Instruments.ORDER`): RHYTHM Drums, Hand Drums, Breaks · BASS Bass, Roller, Wobble · CHORDS Chord Harp, Strum · TEXTURE Pad · LEAD Lead/Arp, Dial, Slide, Valves (§7.6, §7.7). There is no lab split any more; only test screens (FINGERS) sit behind `Config.DEV_TOOLS`. Each must be a *different way of playing*, not a different sound.

### 7.1 Drums ✅

- ✅ 4 pads; D-pad dynamics × articulation (§3.2a); grid-locked repeat; hat choke; kits; swing; four-lane view.
- ✅ **`VARIATION`** row (`OFF` / `LIGHT` / `WILD`, details: [PHASE_H.md](phases/PHASE_H.md)), applied on playback only, so the recorded pattern is never altered and `OFF` plays it exactly. `LIGHT`: each hit's level moves by up to ±12 %. `WILD`: ±22 %, about a third of the hits that aren't on a beat land up to 14 ms late, and **fills**: in the last beat of each bar an empty step has a 22 % chance of a ghost hit on a pad the pattern already uses (never a kick).
- ✅ **Chance hits:** a *ghost* hit recorded while `VARIATION` is not `OFF` is stored with `chance = 0.5` and sounds on about half the passes (always, with `VARIATION OFF`). A flam's grace note and hit share one roll. Chance hits are drawn hollow in the lanes.
- ✅ **Per-pad tune and level:** `TUNE` (±12 semitones) and `LEVEL` (10–120 %) rows act on the selected pad, which is the last pad hit or the last one whose sound was changed; the row labels name it. They apply when a hit sounds, so they also change hits already recorded.
- ❓ After playing: fill rate; whether `LIGHT` and `WILD` want different chances.

### 7.2 Chord Harp ✅ (details: [PHASE_D.md](phases/PHASE_D.md))

- ✅ Chords on the D-pad (§3.3); each face button plucks one string of the chord (`B` root, `A`, `Y`, `X` top). One press, one note.
- ✅ Shoulders = voicing octave; both = wide voicing. Colour on the `COLOUR` row.
- ✅ Rows: `PATCH` (the sound pool, §6, starting on `HARP`; `SILENT` too), `COLOUR`, `FOLLOW` (off by default; on, it plays track C's chord instead of choosing).
- ✅ Every harp event stores its chord relative to the key (root offset, 3rd, 5th, 7th, suffix, numeral, colour, recording key); a key change transposes recorded notes and chords. The harp's chords are its own: track C sets the song's chords (§5).
- ✅ Strumming is built as a separate instrument, Strum (§7.6).

### 7.3 Bass ✅ (details: [PHASE_B.md](phases/PHASE_B.md))

- ✅ D-pad = scale degrees: neutral = **1** (the root, the easiest note to land on, and the chord root once chord-follow arrives), `↙` 2, `←` 3, `↖` 4, `↑` 5, `↗` 6, `→` 7, `↘` 8, and `↓` = **L5**, the 5th below the root (stored as degree −2). Root, low fifth and octave are all one move away. `L1/R1` = octave.
- ✅ **Held notes:** a note sounds while its button is held and releases on button-up (§9.2). `SAW`/`SUB` are mono (a new press ends the previous note, exactly at the new note's start); `PLUCK` notes overlap.
- ✅ Face buttons = articulations only: `B` hold, `A` legato (glides from the held note without a new attack, or from the last note), `Y` staccato (one step of the track's grid), `X` accent with vibrato. The old `Y` +octave and `X` +fifth shortcuts go: `R1` is the octave and degree 5 is on the D-pad.
- ✅ Moving the D-pad or shoulders while holding a note **glides** to the new pitch at the track's glide speed; recorded as `bend` keyframes and replayed. After letting go, the fading tail keeps following D-pad directions (not neutral), also recorded. Glide points show as ticks on the tape-deck ribbon.
- ✅ Rows: `PATCH` (the sound pool, §6, starting on `SAW`; ringing patches such as `PLUCK` overlap), `GLIDE` (fast / medium / slow), `FOLLOW` (on / off: degrees are played over the current chord, §5).

### 7.4 Pad ✅ (replaces Grain; details: [PHASE_E.md](phases/PHASE_E.md))

- ✅ Each face button holds the current chord as a sustained voicing: `B` full (four notes, taking the harp's colour: 7th, 9th, sus4, add9), `A` open (root, fifth, octave), `Y` high (fifth, octave, third above), `X` swell (the full chord, attack 3× the `ATTACK` row and at least 1.2 s). Buttons layer. One press = one event with a length.
- ✅ `L1/R1` = octave, read at the press. With no harp chords the pad plays the key's I chord.
- ✅ `FOLLOW ON`: a held or recorded chord glides to each new chord as it arrives. `FOLLOW OFF`: a held chord stays put and playback uses the notes as recorded (moved with the key).
- ✅ D-pad = tone, and the values stay where they are left: `↑/↓` brightness (the level of the patch's bright layer), `←/→` movement (slow per-note pitch drift, the bright layer detuned and shimmering). Sweeps while holding are recorded as keyframes on the event and replayed.
- ✅ Rows: `PATCH` (the sound pool, §6, starting on `WARM`; patches with a loop only), `FOLLOW`, `ATTACK` (fast / medium / slow), `RELEASE` (short / medium / long).
- ✅ Stage view: the chord, the shape and octave, one glowing line per sounding note, `BRIGHT` and `MOVE` bars.
- ❓ After playing on the device: glide or re-attack on chord changes; values that spring back; `X` as a charge.

### 7.5 Lead / Arp ✅ (details: [PHASE_F.md](phases/PHASE_F.md), [feedback/lead.md](feedback/lead.md))

- ✅ Built on the Bass: the same D-pad degrees, event fields and follow rule, one octave higher (`MID` = C4). Default in slot 3 (`Drums · Bass · Lead/Arp · Pad`).
- ✅ `B` = a held note; moving the D-pad or shoulders while holding glides it (recorded bends).
- ✅ `A` / `Y` / `X` play three arp patterns from the active **`ARP STYLE`**, running while held (the newest held button wins):
  - `CLASSIC`: `UP` / `DOWN` / `PEDAL`
  - `POP`: `BROKEN` (1-5-3-5) / `PLUCK` (syncopated short) / `SPARKLE` (high pedal)
  - `DNB`: `ROLL` (two-step roller with ghost notes) / `STAB` (jungle off-beat skank) / `RUSH` (3-3-2 run down)
  - `ACID`: `DRIVE` / `SLIDE` (303 legato slides) / `BOUNCE`
  - `GROOVE`: `OCTAVE` / `SKIP` (3-3-2) / `WEAVE`
  - `WILD`: `WALK` / `DOUBLE` / `CHAOS`
- ✅ The arp draws pitches from a ladder over the current chord (`ARP NOTES`); the D-pad degree is where the pattern starts (neutral = root, `↑` = from the 5th), and can move while it runs. Every step reads the current chord, with bar-locked groove masks, ghost notes, beat-aware accents, and 303 legato slides owned by the style.
- ✅ Steps fall on the clock's grid at `ARP RATE` (`1/4`, `1/8`, `1/16`, `1/8T`) with the track's swing. Mid-step presses fire step 0 immediately and lock on the following beat; a press within 45 ms of a step counts as that step. With the clock paused the arp keeps its own time.
- ✅ Each arp step is recorded as an ordinary note (degree, octave, pitch, style gate length) on the arp's own grid.
- ✅ `REGISTER` (`LOW` C3 / `MID` C4 / `HIGH` C5) shifts the track's voice register live and on playback; `L1/R1` = live octave; `L1 + R1` = arp rate ×2 while held. Notes too high for the voices drop an octave.
- ✅ Rows: `PATCH` (the sound pool, §6, starting on `SQUARE`), `ARP STYLE`, `ARP NOTES` (`CHORD`, `CHORD 2 OCT`, `7TH`, `7TH 2 OCT`, `SCALE`), `ARP RATE`, `REGISTER`, `FOLLOW`, `PUMP`.
- ✅ **Stage view (`src/ui/chrome/lead.lua`, `src/ui/chrome/leadsky.lua`):** arp ladder preview (style/notes header, active button, rests, accents, ghost dots, octave jumps, slides) above the **Note Sky** lower display (incoming recorded notes and held-arp steps fly in from the right as stars and burst on the glowing left edge, with a soft sliding hold star while `B` is held and the note letter bottom-left).
- ✅ Bass ↔ Lead swaps keep the track's notes and grid (undoable like any swap).
- ✅ Follow lookahead is under half a 1/32 for the Lead (a 1/16 for the Bass), so the arp step before a chord change keeps the old chord.
- ❓ Arp latch; note length as a row; vibrato on long notes. Strumming is its own instrument, Strum (built in lab wave 1).

### 7.6 From lab wave 1 ✅ (design notes in [lab/](lab/README.md))

Ordinary instruments while the app is in testing; each gets a pass ([feedback/](feedback/README.md)). The part each plays and what it still needs: [MUSICAL_PARTS.md](MUSICAL_PARTS.md).

| Instrument | Part | Way of playing | Plan |
| :-- | :-- | :-- | :-- |
| Hand Drums | Rhythm | Two thumbs: the D-pad is four more pads; shoulders ghost / accent | [lab/HANDS.md](lab/HANDS.md) |
| Strum | Chords | Thumbs choose the notes silently; `R1` / `L1` strum down / up; both damp | [lab/STRUM.md](lab/STRUM.md) |
| Slide | Lead | The D-pad steers one pitch that stays where it's left | [lab/SLIDE.md](lab/SLIDE.md) |
| Dial | Lead | Roll the right thumb round eight positions to walk the scale | [lab/DIAL.md](lab/DIAL.md) |
| Valves | Lead | D-pad open note, face buttons valves, shoulders breath | [lab/VALVES.md](lab/VALVES.md) |

### 7.7 Phase L: electronic ✅ (details: [PHASE_L.md](phases/PHASE_L.md))

| Instrument | Part | Way of playing | Feedback |
| :-- | :-- | :-- | :-- |
| Breaks | Rhythm | A famous break plays while a face button is held (`B` play in time, `A` stutter, `Y` reverse, `X` choke); the D-pad jumps to one of 8 slices at the next 1/8 line; `L1` / `R1` half / double time, both a snare roll into the bar line. Records the moves, so a take replays on another break or kit. Rows `BREAK`, `KIT` | [feedback/breaks.md](feedback/breaks.md) |
| Roller | Bass | Pitched note repeat: hold `B` 1/16, `A` 1/8, `Y` 1/8T, `X` 1/16 with accented off-beats; the D-pad and shoulders set the next repeat's note; both shoulders double the rate. Rows `PATCH` (`REESE`), `FOLLOW`, `LENGTH` | [feedback/roller.md](feedback/roller.md) |
| Wobble | Bass | `B` root, `Y` 3rd, `X` 5th, `A` octave of the chord; the D-pad sets how fast the tone moves, locked to the beat (`↓` closed); both shoulders open it fully. Unlocks all sustaining patches on Audio Engine v2 (patches with a bright layer on v1). Rows `PATCH` (`NEURO`), `SHAPE`, `DEPTH`, `GLIDE`, `FOLLOW` | [feedback/wobble.md](feedback/wobble.md) |

- **Pump** ✅: a `PUMP` row (`OFF` / `LIGHT` / `MEDIUM` / `HARD`) on every track that isn't a rhythm instrument, saved with the track. Any sound in the `KICK` category on another track ducks it at once and it curves back up; with no kick for two beats (clock running) it pumps on every beat. §9.3.
- The `.wav` render tool (`tools/render.py`) writes patches, drum sounds and breaks to `renders/` to listen to without the device.

### 7.8 Parked ideas

- Sample chop instrument (needs `.wav` loading; not planned).
- Separate Perc/FX instrument — superseded by Drums Variation.

---

## 8. Looper & events

### 8.1 Timing ✅ / 🔧

- Loop is **2 or 4 bars** of 4/4. Per-track quantize grid: `1/4`, `1/8`, `1/16`, `1/12T`, `FREE`. ✅
- Per-track **swing** ✅ applied at playback to odd 8ths/16ths (by the event's grid), so it can change after recording; live repeats follow it.
- ✅ **Clock from real time:** the playhead advances by the real time between frames (`love.timer.getTime()`), not the clamped frame `dt`, so frame drops never slow the tempo. A frame longer than 0.25 s fires none of its skipped events.
- ✅ **Integer ticks:** positions are stored as ticks at **480 PPQN** (2 bars = 3840 ticks; 4 bars = 7680; 1 tick ≈ 1.1 ms at 115 BPM). Grid steps: 1/4 = 480, 1/8 = 240, 1/16 = 120, 1/12T = 160; FREE rounds to 1 tick. Snapping, dedup, 2↔4 bar toggling, triplets and swing offsets are exact. `phase` remains a derived value for drawing.

### 8.2 Event format v2 🔧 (core ✅; `chance`, `bend`, `chordRef` come with their phases)

```lua
Event = {
  tick     = 960,          -- start position (480 PPQN) ✅
  len      = 240,          -- held length in ticks (0 = one-shot hit)
  grid     = 120,          -- grid step it was snapped to (for swing), nil = FREE ✅
  action   = "B",          -- which button
  vel      = 0.85,
  chance   = 0.5,          -- drums: probability of playing when VARIATION is on (absent = always)
  takeId   = 3,

  -- pitched instruments only
  degree   = 5,            -- D-pad degree (1..8)
  octave   = 0,            -- shoulder octave offset
  semis    = 7,            -- absolute pitch at record time (used when FOLLOW = off)
  chordRef = "V",          -- chord that was current at record time (display)
  bend     = { {dt = 60, degree = 6, octave = 0, semis = 9} },  -- pitch changes, ticks after start; ✅ format
                                         -- (keyframes after len = bends in the release tail)

  -- drums only
  soundId  = "kick_808",
  orn      = "flam", ratchet = 3, decay = 1.0,

  -- chord harp only
  chord    = { roman = "V", colour = "7" },
}
```

- ✅ Track-level fields (`instrumentId`, `trackSlot`) live on the track, not on each event.
- ✅ Continuous textures record **notes with length**, never a stream of grains. One held pad chord = one event. A note still held while recording is marked `open` and not played back until released.
- ✅ Playback: note-on at `tick` (+ swing), note-off at `tick + len` (wrapping across the loop seam), bend keyframes (📐) applied in between. The looper keeps a set of sounding notes per track and always releases them on mute, clear, erase, undo, 2↔4 bars, pause, re-record and instrument swap.
- ✅ Instrument API: `noteOn(ev, state, track, isPlayback)`, `noteOff(...)`, `grace(...)` (drum flam), optional `updateVoices(dt, state, track)` every frame; live input uses `play(ev)` for one-shots and `hold(ev)` for held notes, which release themselves when the button goes up or a page takes the controls.
- Saved files store events as-is plus a `version` field (§10).

---

## 9. Audio engine

### 9.1 Current ✅

- 44.1 kHz, 16-bit mono `SoundData` generated at boot; pools of cloned `Source`s for polyphony; voice stealing.
- Live FX: beat repeat, half-speed, low-pass sweep (§9.3), bitcrush-style pitch quantize.

### 9.2 Sustained voices ✅ (engine; instruments start using it in Phase B)

- Each sustaining patch is generated as an **attack layer** (one-shot) plus a **seamless loop layer** (whole number of cycles, so `setLooping(true)` is click-free).
- A voice = attack (optional) + loop sources with an envelope (attack / release, per note if asked) driven in `Synth:update` via `setVolume`; pitch and glide via `setPitch`. Voices route through the track's effects like one-shots do.
- API: `Synth:noteOn(patch, semis, vel, opts) → voice`, `voice:setPitch(semis)`, `voice:noteOff()`. One-shots keep using `Synth:trigger`.
- Pad patches have a second **bright** loop layer (upper harmonics) paired with the main one: its level is the voice's brightness; the voice's movement drifts the pitch (±9 cents), detunes the bright layer (7 cents) and makes it shimmer.
- A patch with no loop layer is a **one-shot voice**: the same voice object, alive as long as its one-shot, so instruments handle both kinds the same way. `noteOff` cuts it over the patch's release.
- `opts.register` moves a patch to the instrument's octave; `opts.voices` grows its pools. `Synth:preparePatch(id, voices)` generates a patch ahead of its first note.
- The patches are listed in §6. Loops must repeat exactly: whole harmonics of the fundamental, or of the whole loop (`SWARM`: three saws on harmonics 191 to 193 of a 96-period loop, a few cents apart). Attack one-shots may hold anything (noise, inharmonic partials, pitch sweeps; `NYLON` is a Karplus-Strong string). A patch steals its oldest voice when full. `Synth.bootTimes` / `log.txt` report the boot's generation cost.

### 9.3 Effects & mix

- ✅ Per-track and master volume.
- ✅ **Per-track FX** (set-and-forget, Track page): tone = low-pass filter on each voice; drive (distortion), echo and space (reverb) = per-track OpenAL EFX sends. Without EFX, drive falls back to a gain push. ❓ Check EFX support and CPU cost on the RG35XX.
- ✅ Swing per track (§8.1). ✅ Humanize = Drums `VARIATION` (§7.1).
- ✅ **Pump** (sidechain): per-track gain envelope restarted by any `KICK` sound on another track, applied in the same per-frame volume pass as the duck, for one-shot and sustained voices (`Synth:pumpGain`). §7.7.
- ✅ **Master low-pass** on `R2 + ←`: closes in about 0.2 s while held and opens on release, applied to every sounding source with the same filter as tone (the two multiply). Without EFX it falls back to the old volume duck.
- ✅ **Meters** are estimated from the sounding voices on v1 (since LÖVE can't read the output) and measured from real post-FX audio RMS/peak + brickwall limiter gain reduction on v2 (§9.4). They fall cleanly with a peak hold mark and turn red when hot / limiting.

### 9.4 Audio Engine v2 (`native/pockidsp`, Phase N) ✅ (default since 2026-11-30; details: [PHASE_N.md](phases/PHASE_N.md))

- **Portable C99/C11 DSP core** (`native/src/`): zero heap allocation after `pocki_init` (exact static/arena footprint ~2.71 MB), zero OS/libc/libm calls inside the core, `-ffp-contract=off` for cross-architecture bit-determinism (`aarch64` ↔ `x86_64` ↔ `wasm32`), non-finite input hardening + self-heal (`nan_resets`), and idle/silent-tail gating.
- **Dual-backend facade** (`src/synth/init.lua`):
  - **Native (`backend_native.lua` + `native_loader.lua`):** loaded via LuaJIT FFI from self-contained `Pockimusi.love` (`libs/<target>/`, detected in `conf.lua` even on Boot 1 so OpenAL stays off on ALSA handhelds) or side-by-side platform libs (`linux-aarch64`, `linux-x86_64`, `windows-x64`, `macos-x86_64`, `macos-aarch64`, `android-aarch64`). Two audio I/O shims: `QueueableSource` (desktop/Android) and `miniaudio.h` ALSA/WASAPI/CoreAudio (RG35XX Plus / low-latency handhelds).
  - **Handheld audio & startup performance:** async background sound-device open (`pocki_host_start_async()`), Linux `SCHED_FIFO` RT audio thread (`POCKIDSP_RT_PRIO`), hotplug USB-C headphone / USB audio switching (`POCKIDSP_PREFER_USB=1` opens `default:CARD=<id>`, polls ~1 s, and recovers cleanly on ALSA `-ENODEV` / `DISCONNECTED` without spinning the RT thread), ALSA underrun/xrun counting + device logging (`pocki_host_describe()`), line-buffered `stdout` at the top of `conf.lua` (so `logs/pockimusi.txt` streams live), configurable `audio_block=N` in `display.txt`, cached C drum bank (`src/synth/drum_bank_cache.lua`), and precompiled LuaJIT bytecode (`build.py --bytecode` + `src/bytecode.lua`).
  - **Web (`backend_web.lua` + `web/pockidsp-worklet.js` + `web/pockidsp-bridge.js`):** zero-imports `pockidsp.wasm` (~144 KB) running inside a Web Audio `AudioWorklet` on GitHub Pages with zero `love.js` fork and zero `SharedArrayBuffer`, automatically scaling 44.1/48 kHz browser clocks and falling back to v1 if `AudioWorklet` is unavailable.
  - **V1 fallback (`backend_love.lua`):** kept intact and switchable via `MENU → TESTING` (`AUDIO ENGINE` / `AUDIO SHIM`), with `AUDIO BENCH` (TYPICAL & HEAVY 24-voice stress tests) and `SOUND CHECK` (loudness-matched V1 vs V2 A/B audition with per-sound V2 render-hash invalidation in `src/synth/v2_hashes.lua`).
- **Synthesis, FX & offline export:**
  - Sample-accurate command scheduling from the hardware audio clock (`sample_pos`), 5 real-time synthesis topologies covering all **43 pitched patches** (`voice_sub`, `voice_fm`, `voice_formant`, `voice_ks`, `voice_wave`, including the per-track Custom Synth), and **40 hybrid drums** (24 real-time + 16 C-pre-rendered PCM).
  - Per-track stereo **16-FX catalog** across 4 swappable slots (`tone`, `hpf` Low Cut, `radio`, `drive`, `punch`, `chorus`, `flange`, `ring`, `echo`, `space`, `crush`, `tape`, `phaser`, `trem` Tremolo, `gate`, `shimmer`), stereo pan, audio-rate kick pump, master live FX (`R2` + D-pad), and 2 ms lookahead brickwall limiter (−0.3 dBFS ceiling).
  - **Offline deterministic `.wav` loop export** (`src/export/wav.lua`): isolated second `PockiEngine`, Seamless Loop (2-pass) and Loop + Tail (auto-trimmed) modes, 16-bit and 24-bit 44.1 kHz stereo PCM, chunked coroutine with live progress bar and clipboard path copy.

---

## 10. Persistence ✅ (details: [PHASE_C.md](phases/PHASE_C.md))

- **Autosave** after you touched something (≥ 10 s apart, at a moment with no buttons held, or after 30 s regardless), and on quit / focus loss: tempo, key, scale, bars, click, master volume, active track, and each track's instrument, settings, grid, swing, volume, mute, effects and events. Not saved: undo history, record latch, playhead.
- **Background-thread file writer** (`src/filewriter.lua` + `src/filewriter_thread.lua`): session, pattern slot, and stats writes run in order on a `love.thread` (preventing SD-card autosave freezes on handhelds), with instant in-memory read-through for queued writes, synchronous fallback where threads are unavailable (Web/tests), and `flush()` on quit and focus loss. Each file is replaced only once its new text is completely written (`src/safewrite.lua`), and a write that fails (a full card) is kept in memory and tried again every 10 s and on quit.
- Files live on the writable `POCKIMUSI` FAT32 partition (`conf/love/pockimusi/`) on the RG35XX Plus appliance image (accessible over USB-C via `/updater/` or Select USB-drive mode), in the port folder (`conf/love/pockimusi/`, via `XDG_DATA_HOME` in `Pockimusi.sh`) on PortMaster, standard LÖVE save dir on desktop, and user-reachable external app storage (`t.externalstorage = true` in `conf.lua`, with automatic one-time migration from internal storage in `src/migrate.lua`) on Android so exported `.wav` files are accessible.
- Two alternating save slots with sequence numbers, so a power cut mid-write never loses the previous save. Plain Lua-style table text (`format = 1`, events v2), read back by a parser that never runs it as code; unreadable or newer files are ignored and the game still boots.
- **Fresh session:** hold `L2 + R2 + SELECT` for about 1 s. Clears every track's notes and mutes; keeps tempo, key, scale, instruments, sounds and effects. Undoable with `L2 + R2 + LEFT`.
- The song (song mode, §10.2) is saved in `song.txt`; lifetime play tallies live in `stats.txt` (`src/stats.lua`); Sound Check verdicts live in `soundcheck.txt`; exported loops are written to `exports/pockimusi_<slot>_<timestamp>.wav`.

### 10.1 Menu and living pattern slots ✅ (`src/menu.lua`, `src/patterns.lua`, `src/ui/chrome/menu.lua`)

- **Open:** hold `SELECT + START` for 0.3 s (just past a tap). The music keeps playing; the instrument and record are blocked. Opening and closing both wait until every button is let go, so nothing leaks in or out.
- **Buttons:** `UP / DOWN` move, `B` choose, `LEFT / RIGHT` change a value, `A` back (closes from the top list), `START` close.
- **Items:** `GO TO PATTERN`, `COPY PATTERN`, `CLEAR PATTERN`, `EXPORT LOOP WAV` (§9.4, Mode & 16/24-bit selectors, progress bar, clipboard path copy), `SONG MODE` (on / off, §10.2), `FONTS`, `MOTION`, `BOOT SCREEN`, `PERF METER`, `HELP` (`CONTROLS`, `FOUND`), `MY STATS` (`RACE` & `TALLIES`), `TESTING` (visual/onboarding test switches + `AUDIO BENCH`, `SOUND CHECK`, `AUDIO ENGINE`, `AUDIO SHIM`), and `QUIT`. Display preferences are kept in `display.txt` (`src/prefs.lua`, which also preserves manual `msaa=` and `audio_block=` overrides).
- **A pattern is the whole session** (`Session.snapshot`): four tracks with instruments, sounds, effects, notes and mutes, track C, tempo, key, scale, loop length.
- **Living slots (Phase M):** the loop on screen always belongs to a slot (`Session.patternSlot`; a session without one takes the first empty slot) and the autosave writes that slot's file along with the session. There is no separate save: what you hear is what's in the slot. The bottom line says so (`AUTOSAVED - EVERY CHANGE IS KEPT`) on the menu's three pattern rows and in their slot lists, except while saves are failing.
  - **Go to** another slot: the loop on screen is kept in its slot first, so nothing is lost; no confirm. An empty slot starts a new pattern with the same instruments, sounds, tempo and key, and no notes.
  - **Copy** the loop on screen into another slot (the current pattern stays); over a full slot `B` asks and a second `B` copies.
  - **Clear** a slot (asks first). The slot on screen can't be cleared.
- **Slots A–Z** in pages of 8 (A–H, I–P, Q–X, Y–Z; L1 / R1 turn the page in the list), one file each (`pattern_a.txt` … `pattern_z.txt`, next to the autosaves): `{slot="A",saved=<os.time>,session={...}}`. The list shows each slot's tempo, key, when it was saved, its instruments and a **little tape deck** in a small inset frame. `NOW` marks the slot on screen.
- Later ❓: slot names, Song `.wav` export (deferred until Song Mode finalizes).

### 10.2 Song mode ✅ (details: [PHASE_M.md](phases/PHASE_M.md), code `src/song/` (`init.lua`, `page.lua`, `tape.lua`), `src/ui/chrome/song.lua`)

Turn it on in the menu (`SONG MODE`, saved with the session). The instrument pages don't change; song mode adds one page (**S**), one strip and one red badge.

- **Reaching S:** in song mode a `SELECT` tap on any track goes back to S, and on S it goes to track C (the one track the face buttons don't reach); a quick `SELECT + START` tap also goes to S. Song mode off, `SELECT` cycles 1 → 2 → 3 → 4 → C as before.
- **S** is a page like the others in the song's aurora colour (`Config.COLORS.SONG`): the compass shows a page of 8 patterns (A–H, I–P, Q–X, Y–Z; D-pad held + L1 / R1 turns the page, and S opens on the playing pattern's page) (lower case = empty, a number = its place in the queue, the playing one marked), the face diamond the four tracks, the middle NOW → NEXT, "in N beats", the bar progress and this pattern's chords.

| On S | Clock running | Clock stopped (writing) |
| :-- | :-- | :-- |
| Face alone | Go to that track (B 1, A 2, Y 3, X 4) | The same |
| D-pad held + `B` | Add that pattern to the queue (any order, repeats too: A, A, B, B, A; the one playing again = one more loop of it) | Write it into the step under the cursor, step on |
| D-pad held + `A` | Cut to it on the next beat | — |
| D-pad held + `Y` | Copy the playing pattern into it (asks over a full slot) | The same |
| D-pad held + `X` (hold) | Clear that slot | The same |
| `L1 / R1` | Fade out / in | Step cursor back / on |
| `R2` + face | Mute / unmute, landing on the next bar | That track in / out on the step |
| `L2` | Record the song (below) | — |
| `L2 + R2` + `B` / `X` | Take the last queued pattern out / empty the queue | The same |
| `START` | Tap: pause / carry on. Double tap: play the song from the top (anywhere in song mode) | The same |
| hold `SELECT` | The song's rows | The same |

- **Switching** never stops the clock: a queued pattern switches in at the loop end (or the next bar: `SWITCH ON` row), a cut on the next beat. The pattern left behind is kept in its slot; the next one brings its own tempo, key, scale and loop length; track C starts from its first bar. Turning song mode on reads every slot and prepares its sounds.
- **The song strip** replaces the chord strip in song mode: the patterns played before (darkened), the one playing widened to one chord box per bar with the sounding chord lit, then the queue (the next one dashed), past a fixed NOW line. While the song plays it shows the song's own steps.
- **Recording the song** works like a tape. `L2` on S starts it (an empty song on the next loop; an existing one plays from the top and records over it); `L2` anywhere stops it. While it rolls (red `SONG REC` badge, frame and playheads on every page) everything goes into the song as moves: pattern switches, mutes, live FX (`R2` + D-pad), fades, and notes played on any track as one-off takes (no second `L2`). Without the tape rolling, `L2` on a track records into the pattern playing, as always.
- **Overdub:** rolling over a song keeps what you don't touch. A kind of move you touch (a track's mutes, the FX, the fade) is replaced from then until you stop; notes add; a switch you make rewrites the rest of the song. `L2 + R2 + LEFT` on S undoes the last pass.
- **Playback:** steps switch on time with their start mutes; moves and takes come back. A switch you make during playback takes over (the song stops following). At the end: `STOP` or `LOOP` (row).
- **Song rows** (hold `SELECT` on S, the Track page's look): `STEP`, `PATTERN`, `LOOPS`, `1–4` `IN / OUT`, `DELETE` (asks), `AT THE END`, `SWITCH ON`, `FADE TIME` (1–8 bars), `CLEAR SONG` (asks).
- **Saved** in `song.txt` (steps with slot, start, length, start mutes, moves, takes), read with the safe parser and checked.
- Later ❓: a step's track borrowing another pattern's loop; 1-bar patterns; tempo ramps; `.wav` export of the song.

## 11. UI layout (640×480) 🔧

1. **Top bar:** active track + instrument, grid, bars, BPM, key/scale, current chord (📐), beat stars, mode badge.
2. **Center stage:** one fixed template — shoulder badges top, D-pad left, face buttons right, instrument display middle, hint strip bottom. Track, Clock and Mix draw over the stage.
3. **Chord strip** ✅ (y 359–373): track C's whole lane at once with its own playhead; a frame marks the part under this loop pass when the lane is longer than the loop; only the chord playing is lit; a live change shows dashed. Names and numerals up to 8 bars, names only at 16. The top bar shows `LANE` length in place of the grid on track C, and the lane bar (`5/8`) by the chord.
4. **Tape deck** 🔧 (y 376–474): four tracks and a shared playhead. Defaults (the picks of 2026-11-29; `src/ui/chrome/tapedeck.lua`):
   - **Hits** are stars sized by velocity (a white core on the loudest), on their **button's row** in the order of the button diamond (`X` top, `B` bottom), so a kit reads clap, snare, hat, kick top to bottom. Chance hits are hollow diamonds.
   - **Held notes** are ribbons with a star where they start. A **bend** moves the ribbon itself: it steps up or down at each bend with a short slope for the glide, never further than three quarters of the way to the next row. A dot rides it where it plays.
   - **Life:** a note flares as the playhead passes it; the lane being recorded gets a crimson edge; a soft shimmer as the loop comes round.
   - **Header:** star or diamond, `1 DRUMS`, grid right-aligned; a red `M` tag only when muted. The level meter lights the divider between headers and lanes.
   - **Frame:** cut corners. Bar shading, grid and playhead as before.

Principles: show mode in the same place always; hints for the held modifier only; colour-code tracks consistently and add shape cues so colour is never the only signal.

**Colour belongs to instruments** ✅. Two kinds of screen, told apart by shape and material rather than by hue:

- **Play pages** wear the instrument: its colour owns the stage, with its sky and ornaments (halos) and a rounded frame.
- **Settings pages** (Track, Clock, Mix, Live FX, Erase, Fresh and the menu) are the **PLATE** look: the current track's sky and ornaments stay visible, dimmed, so you always know which track you are on; a solid dark **plate** with cut corners sits over the centre column for the page's content; a clean cut-corner frame is edge-lit in cool white ("moonlight"); controls, shoulders and badge are silver. The instrument's colour appears only as an accent: the header pill, the selection marker, the held direction, active values.
- **Which settings page** is shown by its title and a **glyph** in the top-bar badge (shape, not colour), plus a faint emblem on the plate and a slight warm/cool shift in the edge light:

| Page | Glyph | Emblem | Edge light |
| :-- | :-- | :-- | :-- |
| Track | gear | astrolabe | neutral moonlight |
| Clock | hourglass | the sun: a corona round the clock face | warm |
| Mix | faders | the moon: phases by the title, a crescent | cool |
| Live FX | lightning | a comet's tail | violet-white |
| Erase / Fresh | X / eclipse | an eclipse | coral: this one deletes |
| Menu | compass rose | a compass rose | moonlight |

- **CLEAN** (the default emblem setting) keeps the hierarchy plain: the plate is the brightest thing, the D-pad star and face ring step back to a quiet grey-silver, a dark halo sits round the plate, and the emblem appears on the plate only.
- **D-pad on a settings page:** the play pages' star in silver. Its directions are named only while held (**REVEAL**): the held direction's name lights under it; the footer hint strip names them all. On the Track page, where the D-pad just moves round the list, the caption is `NAVIGATE`.
- A page shows only controls that do something there: an empty shoulder or face ring is left out.
- Recording keeps crimson `#FB7185` on the frame, badge, footer and playhead.
- Text on screen is in capitals throughout. Spaced lettering (`M E N U`) is for short titles (8 letters or fewer).

Test settings in the menu (to compare looks on the device; to go behind `Config.DEV_TOOLS` before release): `LOOK` (CLASSIC, the earlier one-colour-per-page look; ENGRAVED, OVERLAY, EDGE-LIT, other Track-page studies; PLATE), and for PLATE: `D-PAD` (DIAL / STAR), `LABELS` (TABS, ARC, CHART, LEGEND, REVEAL, GLYPH), `EMBLEM` (OFF / CLEAN / ON); style tests (`src/ui/chrome/ornament.lua`): `ORNAMENT` (OFF / CORNERS / CARTOUCHE / FULL, default FULL: engraved corner flourishes, the title on a plaque, an inner rule), `LOOP TICKS` (a graduated top edge lit by the loop), `MOTION` (default ON; `src/ui/chrome/motion.lua` and `moves.lua`: pages cross-fade in 0.18 s, the red record line runs round the stage, the next track scrolls up from below, as the deck lists them, a new instrument opens out of both hands, notes leave and land as stars, selections glide, shelves and toasts slide, the count-in joins up four stars, a stamp runs round the chord ring, mutes wane and wax, stars found light up once, a ripple on each press, corner stars that pulse on the beat, a rare twinkle; it never holds up the sound, and OFF turns all of it off), `BOOT SCREEN` (default ON; works on the RG35XX since 2026-11-29: the camera flies through a point cloud onto a starfield whose stars are joined into the name; any button skips it; B on the row previews it. Its first frame shows while the sounds are generated; after a few slow frames it draws lite, with fewer stars and no streaks; how it ran goes to the log as `boot screen: done / skipped ...`). CORNERS tests (`src/ui/chrome/corners.lua`, `footer.lua`; docs/phases/PHASE_O.md): `HOLDS: FILL` (ON / OFF: a held key's cap fills towards its page; `START PAUSE` says `CLOCK` while held), `TEMPO: DOOR` (HOLD / ON / OFF: the tempo block shows the way to the Clock while `START` is held; ON adds a `START` cap beside it), `TOP BAR: MIDDLE` (PULSE / FULL / NO-CHORD / BARE: one line, the number large and the key in silver, with a star; the chord pill and beat dots; without the pill; the line without the star), `TOP BAR: STAR` (ONE / BEAT: the star swells once a bar or on every beat), `TOP BAR: LINE` (ON / OFF: a faint line under the one-line middle that `START`'s hold fills), `CLOCK HINT` (IDLE / OFF: when nothing is pressed, the floor's `HOLD SELECT SOUND` takes turns with `HOLD START CLOCK`), `UNDO HINT` (TAKE / OFF: for 8 s after a take that kept notes, the floor's `HOLD SELECT SOUND` becomes `HOLD L2+R2 + ← UNDO`), `TOASTS` (QUIET / ALL: QUIET keeps toasts that repeat the corners off the floor; the L2 cell answers instead), `TRACK C: MARK` (LETTER / TRIAD). Tape deck tests (`src/ui/chrome/tapedeck.lua`; defaults in brackets): `LANES` (EVEN / SOFT / FOCUS), `ROWS` (CENTRE / BUTTON), `NOTES` (CLASSIC / STARS / STAR-RIBBON / STAR-THREAD), `BENDS` (TICKS / CARET / DOT / LINE; marks light while their bend plays), `HEADER` (FULL / TIDY / DIVIDER / SLIM), `FRAME` (OFF / CORNERS / BRACKETS / RULE / CHAMFER / FULL), `SCALE` (OFF / SCALE), `PLAYHEAD` (BAR / MERIDIAN), `LIFE` (OFF / ON / RING / GLOW); defaults BUTTON, STAR-RIBBON, LINE, DIVIDER, CHAMFER, ON, the rest first. With every deck switch on its first value the original deck draws. Font sets ENGRAVED (Cinzel), ASTROLABE (Marcellus SC) and OBSERVATORY (Julius Sans One) try classical display faces. Saved in `display.txt`. Desktop keys: F8 the font set, F9 the look, F11 fullscreen, and **1 / 2 / 3** step the last three display settings changed (newest on 1; Ctrl or Alt steps back; a toast names the setting and its new value). Code: `src/ui/chrome/modeplate.lua`. Most of these will go once chosen; a few may stay under a look / appearance heading.

The older rule, **one colour per page**, is what the `CLASSIC` look still draws: while playing, the instrument's colour owns the stage; on a settings page the mode colour replaces it on the frame (with a soft glow), badge, footer, D-pad, face rings, shoulders and selection; the only track colour left is a small identity capsule. Its mode colours avoid the track colours:

**Names** ✅. Every page and instrument has one plain name, used the same in the top bar, footer, heading, tabs, mixer and tape deck. Flavour lives in the halos and colours, not the words. Short names are whole words (no abbreviations) and at most about 5 capitals, so they fit the mixer column and the tape deck header.

| Page | Opened by | Name on screen |
| :-- | :-- | :-- |
| Play | — | `PLAY` |
| Sound (Track) | hold `SELECT` | `SOUND` |
| Clock | hold `START` | `CLOCK` |
| Mix | `SELECT + R2` | `MIX` |
| Erase | `L2 + R2` | `ERASE` |
| Fresh | from Erase | `FRESH` |
| Live FX | `R2` | `LIVE FX` |

| Instrument | Name | Short name (tabs, mixer, tape deck) |
| :-- | :-- | :-- |
| drums | DRUMS | DRUMS |
| hands | HAND DRUMS | HANDS |
| harp | CHORD HARP | HARP |
| bass | BASS | BASS |
| pad | PAD | PAD |
| lead | LEAD & ARP | LEAD |
| strum | STRUM | STRUM |
| slide | SLIDE | SLIDE |
| dial | DIAL | DIAL |
| valves | VALVES | VALVES |
| breaks | BREAKS | BRKS |
| roller | ROLLER | ROLL |
| wobble | WOBBLE | WOB |
| fingers (test screen) | FINGERS | FINGER |

Internally the Clock page is still the `TRANSPORT` mode and the Fresh page is `NEW`.

The tape deck dims while a settings page is open. The Pad has Grain's mint. Tracks are coloured by slot, so a Lead takes the colour of the slot it is put in.

**Fonts** ✅ (`src/ui/fonts.lua`). Each font set pairs a *text* face for the small labels with a *display* face for titles and the big readouts (note and chord names, BPM). All are free (SIL Open Font License), in `pockimusi/assets/fonts/` with their licences. Each face is sized so its capitals match the built-in font's and nudged so they start on the same row, so changing the set never moves the layout.

| Set | Text | Display |
| :-- | :-- | :-- |
| NEON (default) | Chakra Petch SemiBold | Audiowide |
| STARLIGHT | Tomorrow SemiBold | Zen Dots |
| SOFT | Atkinson Hyperlegible Bold | Righteous |
| ENGRAVED | Chakra Petch SemiBold | Cinzel |
| ASTROLABE | Atkinson Hyperlegible Bold | Marcellus SC |
| OBSERVATORY | Tomorrow SemiBold | Julius Sans One |
| CLASSIC | LÖVE's built-in font | — |

**Display & handheld OSD** ✅ (`src/ui/display.lua`, `src/osd.lua`, `src/ui/chrome/osd.lua`). The picture scales to fit any window: CRISP draws at the screen's resolution (fonts rebuilt at that size, text snapped to whole pixels), PIXEL enlarges a 640×480 picture with nearest-neighbour. High-DPI screens draw at their real pixels (Retina via `highdpi`, Windows scaling via `SetProcessDPIAware`); 4× MSAA smooths shape edges everywhere, handhelds included (the frame there is CPU-bound and the Mali GPU resolves samples in tile memory; `msaa=0|2|4` in `display.txt` overrides anywhere). When `POCKIMUSI_OSD_FILE` is set (appliance image), Pockimusi polls `/run/pocki-osd` at 20 Hz to draw a floating volume/brightness pop-up above all pages and menus. Desktop keys: `F8` font set, `F9` CRISP / PIXEL, `F11` fullscreen, all remembered in `display.txt`.

---

## 12. Code layout

```text
pockimusi/
 ├── docs/                      # SPEC.md, ROADMAP.md, FUTURE_PLANS.md, APPLIANCE_IMAGE.md, phases/, feedback/, lab/
 ├── image/                     # RG35XX Plus Buildroot 2026.11 appliance OS (mainline Linux 7.3.5, pocki-init, pocki-powerd, pocki-usbd)
 ├── Pockimusi.sh               # PortMaster launcher (sets XDG_DATA_HOME + POCKIDSP_LIB)
 ├── build.py                   # packs self-contained pockimusi/Pockimusi.love (+ native libs + --bytecode)
 ├── native/                    # Phase N portable C99/C11 DSP core (zig build test/bench/libs/wasm)
 │    ├── include/pockidsp.h
 │    ├── src/{engine,voice_sub,voice_fm,voice_formant,voice_ks,voice_wave,voice_drum,drum_pcm_gen,fx_track,bus_master,host_miniaudio,host_stub,wasm_exports}.c
 │    └── tests/{test_dsp,bench_dsp}.c
 ├── web/                       # Web AudioWorklet + bridge (pockidsp-worklet.js, pockidsp-bridge.js) & USB Web Updater (updater/index.html)
 ├── tools/                     # web_theme.py, render.py, screenshot.py, measure_v1_levels.lua, update_v2_hashes.lua
 ├── tests/                     # Lua tests (luajit tests/run.lua) & Web WASM bridge tests (node tests/test_wasm_bridge.js)
 └── pockimusi/
      ├── main.lua  conf.lua  controls.gptk  Pockimusi.love
      ├── assets/fonts/          # the font sets' faces and their licences (OFL)
      └── src/
           config.lua  theory.lua  input.lua  looper.lua  harmony.lua  modes.lua  track_fx.lua  toast.lua
           session.lua  autosave.lua  filewriter.lua  filewriter_thread.lua  safewrite.lua  save.lua  prefs.lua  migrate.lua
           menu.lua  patterns.lua  soundcheck.lua  stats.lua  osd.lua  bytecode.lua  boottime.lua  perf.lua  perflog.lua  devstats.lua
           breaks.lua  chordkit.lua
           export/wav.lua
           song/{init,page,tape}.lua
           instruments/{init,patches,util,drums,hands,breaks,bass,roller,wobble,harp,strum,pad,lead,dial,slide,valves,lane}.lua
           synth/{init,catalog,backend_love,backend_native,backend_web,native_loader,native_bench,audio_thread,drum_bank_cache,voice,v2_voice,drums_bank,synths_bank,v1_levels,v2_hashes}.lua
           ui/chrome.lua  ui/display.lua  ui/fonts.lua  ui/chrome/*.lua
```

Global modes and combos live in `modes.lua` (`Modes.current` is read by the UI); `main.lua` only wires the LÖVE callbacks.

---

## 13. Open questions

1. Chord Harp revamp: shoulder momentary chord colour (`L1` sus4 / `R1` 7th) vs. octave; neutral D-pad tonic vs. last chord. (§3.3, §7.2)
2. Bass & Dial feel: Bass face-button articulations; Dial slur vs. re-strike. (§7.3, §7.6)
3. Chord-follow degree mapping details, especially on borrowed chords. (§5)
4. Drum chance hits & per-pad tune/level mid-jam ergonomics (active pass on `claude/drums-pass-1796798118`). (§7.1)
5. Arp latch, Pad latch, and remaining instrument stage-view winners (Lead/Arp Note Sky landed in PR #80; other passes active on synced branches). (§7.4, §7.5)
6. Count-in: to the next bar line (built) or a fixed four beats? (§3.5)
7. Replace vs. overdub; auto-stop after one pass; **Keep** (Capture MIDI) gesture. (§4, [FUTURE_PLANS.md](FUTURE_PLANS.md) §11c)
8. Song mode refinement pass: how far Phase M's tape/S-page workflow should evolve before Song `.wav` export. (§10.2)
