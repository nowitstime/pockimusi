# Phase O · Onboarding — Working Plan

Part of [ROADMAP.md](../ROADMAP.md). Builds [FUTURE_PLANS.md](../FUTURE_PLANS.md) §4 (clarity pass) and §5 (learning it without help).

**Goal:** someone who has never seen Pockimusi picks it up, makes a loop in the first minute without help, and knows where to find the rest. Onboarding plus a little sound and instrument polish is what stands between today's build and the **alpha** handed to friends, and later the video release.

**Runs alongside Phase N.** Nothing here touches audio.

**Rule for every step:** one step = one or a few commits, app playable, all tests green. New looks go in as menu test switches first (`TEST: ONBOARDING`), the same way the plate and tape deck looks were picked.

---

## 1. Decisions so far (2026-12-01)

| Topic | Decision |
| :-- | :-- |
| First boot | Boots into the **empty** loop, as today. A coach walks through a couple of things (§O6). |
| After the coach | It asks: **listen to a demo loop**, or **keep exploring**. |
| Demo loop | The user builds it by hand (§O7). It loads without touching the player's own loop. |
| Footer separators | The ✦ between hints reads as "+": it goes. |
| `SELECT` | Its two jobs (tap = next track, hold = Track page) must be clear on screen. |
| Pass-around | The device gets handed between people, so help must not depend on who held it before. This rules out hints that retire per learner (§O2). |
| Toasts | Duration by kind: some stay longer, some much shorter (§O3). |

---

## 2. What a first-timer meets today (screenshot review, 2026-11-30)

1. **Footer:** the ✦ separators look like plus signs, so `SELECT R2 MIX ✦ L2 R2 ERASE` reads as one long combo. Combos are two caps side by side with nothing joining them.
2. **Footer:** tap and hold look the same. `SELECT → TRACK` covers both "next track" (tap) and "Track page" (hold).
3. **Footer:** on settings pages `L1 R1` means *either* key, but it's drawn exactly like the `SELECT R2` combo.
4. **Never shown on the main screen:** the menu (hold `SELECT+START`) and Live FX (hold `R2`). Switching tracks appears only in the boot toast, for 2.5 s, while the player is looking at the drums.
5. **Toasts:** switching tracks shows `CHORD HARP · TRACK 2` for 2.4 s. That repeats the header, the stage and the deck, and it hides the hints. Many toasts are instructions written as sentences (`RECORD LATCHED (TAP L2 TO STOP)`), naming buttons in text in three styles (`[SELECT]`, `L2`, `SELECT`).
6. **Status pill:** `PLAY` (top right) reads like a prompt to press play, and `REC LATCH` is jargon.
7. **Track C strip:** `C CHORDS 4B · EMPTY - PLAYS IN C MAJ (SELECT TO ADD)` is a lot of concept for minute one.
8. **Pad:** `FOLLOW - NO CHORDS` reads like an error.
9. **Drums:** `0 HITS` ×4, `NORMAL` and `REPEAT OFF` are clutter for a beginner.
10. **Chord Harp:** the compass is labelled bVI, IVm, vii and so on. Chord names (C, F, G, Am) would get newcomers further.
11. **Menu:** about 30 rows, roughly two thirds of them TEST rows.

---

## 3. Steps

### O1 · Footer redesign 🔧 (test switch built)

`MENU → FOOTER: HINTS` cycles six looks (src/ui/chrome/footer.lua):

| Look | What it does |
| :-- | :-- |
| `CLASSIC` | Today's row |
| `CAPSULE` | A combo is one cap (`SELECT+START`), alternatives are one cap (`L1/R1`), a hold has a bar under its cap, plain gaps between hints |
| `TAGGED` | Like `CAPSULE`, but a hold says `HOLD` in small letters before its cap |
| `SPLIT` | The strip in two zones, `TAP` and `HOLD`, each named once |
| `UNIFIED` | One grammar for every button (2026-12-02 mockup, "Pockimusi Button Hints"): keycap · face diamond by position (never by letter) · D-pad with lit arms and dim rest. Tap = the bare glyph; `HOLD` / `LET GO` / `2×` before it; together = one cap with `+` inside; either = `/` between two glyphs; add = `+` before a glyph. Space between hints, no separators. Hints for every page, and on the resting row an idle reveal (§O2 c): after 4 s without input it takes turns with a second row (`HOLD R2 LIVE FX` · `HOLD SELECT+R2 MIX` · `HOLD L2+R2 ERASE` · `START PAUSE` · `2× START TO BAR 1`). A row too wide for the device font drops trailing hints rather than overlapping |
| `CALM` | `SPLIT`'s two zones drawn with the `UNIFIED` glyphs, with less in the row (2026-12-02). Taps on the left, holds on the right, one thin line between. The zone names are dim and said once; `TAP` appears only when a `HOLD` zone sits beside it. Resting row: `TAP` `L2` RECORD · `SELECT` NEXT TRACK ┃ `HOLD` `SELECT` SOUND · `SELECT+START` MENU. The menu is the door to the rest, so there's no idle second row. Other pages use the `UNIFIED` rows, split the same way |

The new looks also change the content:

- **Resting row:** `L2 RECORD` · `SELECT NEXT TRACK` (tap) · `SELECT SOUND` (hold) · `START CLOCK` (hold) · `SELECT+START MENU` (hold). MIX and ERASE move to the page or record state where their second key is pressed.
- **Recording:** `L2 STOP` · `L2 PUNCH-IN` (hold) · `L2+R2 ERASE` (hold). While `L2` is held: `LET GO L2 STOP` · `+R2 ERASE`.
- **Track page:** adds `+R2 MIX`.
- **Open:** Live FX (hold `R2`) doesn't fit on the resting row any more. It could go on a tip line (§O2), into the coach, or into Help.
- **To check on the device:** widths. The preview renderer uses DejaVu, and the device fonts may run wider, so `TAGGED` is the tightest fit.

Next, once a look is picked: modifier-held hints everywhere (ROADMAP "Hints only for the held modifier"), and the same caps in toasts and the coach.

**Layout (2026-12-03): `CORNERS` is the default.** A `display.txt` from before then gives way to it once (it saved every setting, so its `layout=CLASSIC` was the old default, not a choice); `CLASSIC` stays in the menu. `MENU → SCREEN: LAYOUT` switches between `CLASSIC` and `CORNERS` (src/ui/chrome/corners.lua). `CORNERS` is "D with the gaps closed" from the layout mockups (the "Layout Ideas" canvas, round 5):

| Band | What it shows |
| :-- | :-- |
| Top bar | The four shoulder buttons in its corners, the way they sit on the device: `L2` · `L1` on the left, `R1` · `R2` on the right, in cells tinted with the page's colour. While recording, the left cell turns red: `● REC` `L2` STOP. Count-in and song recording show there too. The middle has tempo and key over the beat dots and the loop length (`2 BARS`), plus the chord in a pill. It's centred on the screen, under the stage's title, and moves aside only when a corner cell would touch it (2026-12-04). The pill steps aside when the corners are too wide, which happens only on Slide while `L2` is held |
| Stage | 26 px shorter: no hint strip inside it, and no shoulder chips on it |
| Chord strip | Track C, on its own under the stage, as thin as CLASSIC's and drawn the same way (2026-12-03: the taller strip, with bigger type, clipped its labels and felt heavy) |
| Deck | As before, 25 px higher |
| Floor | `SELECT` ▸ the track you're on as a chip, then the other stops as numbers (`2 · 3 · 4 · C`; in song mode the track and `S`), then the page's hints, with `HOLD SELECT+START MENU` on the right. Resting: `HOLD SELECT SOUND` · `START PAUSE`. Recording: `HOLD L2 PUNCH-IN` · `HOLD L2+R2 ERASE`. Settings pages show their tag and hints, minus the `L1`/`R1` hint the corners already show. A toast takes the hints' place beside the tracks, except a track-switch toast, which only repeats the chip |

Settings-page shelves (Track page sounds, pickers) cover the chord strip and the deck, so the floor stays visible. The corners are empty on the Track page, whose pill has `L1`/`R1`, and in the menu.

**CORNERS tests (2026-12-03 and 04, rounds 2 to 4 of the "Pockimusi Corners Ideas" canvas).** Switches in `MENU → TEST`, under ONBOARDING. Since 2026-12-04 the defaults give the round 4 pick: one line in the top bar (the number large, the key in silver), a faint line under it that `START`'s hold fills, and a star that swells once a bar. `display.txt` files from before then (prefs below 3) drop their `topbar=` and `door=` once, so the new defaults show:

| Switch | Values (default first in bold) | What it does |
| :-- | :-- | :-- |
| `HOLDS: FILL` | **ON** / OFF | A hold hint's cap fills from the left while its key is held, as far as the hold has gone: `SELECT` to the Sound page (0.18 s), `START` to the Clock (0.22 s), `SELECT+START` to the menu (0.3 s). While both are held only the menu's cap fills. `START PAUSE` reads `START CLOCK` while `START` is held, so the hold that opens the Clock shows. The holds are short, so the fill is a quick sweep |
| `TEMPO: DOOR` | **HOLD** / ON / OFF | The tempo block is what the Clock page edits, so it shows the way in. HOLD: nothing at rest; while `START` is held the block is outlined and a line fills under it (along `TOP BAR: LINE`'s line), full once the page is open. ON: a `START` cap beside the block all the time. OFF: neither. (CELL, a quiet cell like the corners' at rest, was dropped on 2026-12-04: the box looked heavy when nothing was held) |
| `TOASTS` | **QUIET** / ALL | QUIET: toasts that only repeat the corners or the floor stay off the floor, so the hints stay up: `RECORD LATCHED` (the L2 cell flashes red for 0.5 s instead), `COUNT-IN` (the corner counts already), `RECORD STOPPED` (the L2 cell says what the take kept, `+12 NOTES` in the track's colour or a dim `NO NOTES`, for 1.5 s), and the boot's `READY - TAP [SELECT]…` (SELECT and the stops pulse instead). `RECORD STOPPED - 12 NOTES` is the toast's text either way: the notes still on the tracks from every take since `L2` started the recording |
| `TOP BAR: MIDDLE` | **PULSE** / FULL / NO-CHORD / BARE | Less in the top bar's middle at each step. FULL: tempo and key over the beat dots and loop length, and the chord pill. NO-CHORD drops the pill: the chord strip already shows the chord, and on the harp the pill could name a different chord from the harp's own. PULSE: one line, the tempo as the Clock dial shows it (the number in the display face, a small muted `BPM`), the key in silver (colour is the tracks'; the old cyan sat close to the harp's blue), then a star at the right end in place of the beat dots and loop length, which the deck's playhead and bar lines already show. BARE: the same line without the star. In song mode the pattern follows the key |
| `TOP BAR: STAR` | **ONE** / BEAT | PULSE's star: a dim diamond while stopped, red while recording. ONE: only the bar's first beat swells, in the track's colour; the other beats are a faint, steady glint, a heartbeat once a bar. BEAT: a swell on every beat, white, bigger and in the track's colour on the first |
| `TOP BAR: LINE` | **ON** / OFF | PULSE and BARE: a faint line under the tempo with a diamond at each end. It anchors the middle without a box, and it's the Clock's door: `START`'s hold fills it |
| `CLOCK HINT` | **IDLE** / OFF | With nothing pressed for 4 s, the floor's `HOLD SELECT SOUND` takes turns (4 s each) with `HOLD START CLOCK`, as the footer's idle row does, so the Clock shows on screen without a `START` cap in the top bar. The same for whoever holds the device. Both hints don't fit beside `START PAUSE` and `MENU`, so they share a slot |
| `UNDO HINT` | **TAKE** / OFF | For 8 s after a recording stops with notes kept (a tap stop, a held take, a punch-in), the floor's `HOLD SELECT SOUND` becomes `HOLD L2+R2 + ← UNDO`; `START PAUSE` stays beside it. It goes at the next take or once undo is used. Added 2026-12-04 from the canvas's "Round 6" board (undo exists, but only showed while `L2+R2` was held) |
| `TRACK C: MARK` | **LETTER** / TRIAD | TRIAD: track C's letter becomes three small diamonds, the chord's three notes, in a digit's room on the floor; its chip reads `CHORDS` and its strip `CHORDS 4B`. CORNERS only. A different default key was also mocked (the C clashes only when the key or a chord is C; D major's chords have no C) |

**Round 6 (2026-12-04), from the canvas's two research boards and its "Round 6" board.** Built: the live FX and Mix pads name their tracks (`1 DRUMS` / `2 HARP` / `3 BASS` / `4 PAD`, each in its instrument's colour; a muted track's pad goes dark with a dashed ring, in place of the lit `M1`–`M4` and the red mute on Mix); `UNDO HINT` above; and `MENU → HELP` with **CONTROLS** (every control on one page, grouped as play, record, perform, erase and pages, drawn as floor hints: if a new combo doesn't fit there, the grammar is getting too big) and **FOUND** (a star map of twelve things the device has done: play, record, next track, layer, sound, chords, live FX, clock, undo, mix, bend, song; a star lights the first time and is kept in `stats.txt`; a dim star still says what it is and how to get there; nothing is locked; `src/ui/chrome/menu_help.lua`). Still open, in [FUTURE_PLANS.md](../FUTURE_PLANS.md) §11c: **Keep**, grabbing what was just played without having pressed record (the user wants something like Ableton's Capture MIDI but not necessarily as mocked: ghost notes, a corner offer, a double tap of `L2`; three ways it could work are written up there), and the pads playing a phrase by themselves as a demo (a maybe: it could leave people wondering why it happened).

### O2 · Help that suits a device passed around ❓ (to workshop)

Hints that retire per learner are out (§1). Options that behave the same for everyone:

- **a. Held-modifier hints:** holding a key shows what it opens. Fully universal; partly built by O1.
- **b. Tip slot:** one spot on the resting row rotates through extras (Live FX, mutes, Mix, Erase) every so often, the same for everyone.
- **c. Idle reveal:** after a few seconds with no input, the hints brighten or expand. That catches the person who just picked it up and is hesitating.
- **d. A `HINTS: FULL / CALM / OFF` setting** in the menu, for owners who know it all.

Leaning: a + c, with d as the owner's escape hatch.

### O2b · The UI as the guide 🧪 (mocked 2026-12-04, not built)

From the canvas's "Round 5" board, after you said a very short tutorial is fine but as much as possible should be a journey where the UI itself shows you what everything is. Every cue comes from the **state of the loop**, not from who's holding the device, so it suits passing it around: someone handed a fresh loop walks the path from the start; someone handed a full loop sees the later steps. Nothing blocks the music, nothing says "press B to continue", nothing goes away for good. One thing already on screen glows in time with the music; when the loop moves on, the light moves on.

The path:

| Step | When | What lights | Stops when |
| :-- | :-- | :-- | :-- |
| 1 · Play | This track is empty and no pad has been hit for a few seconds | The four face pads breathe on the beat, in the track's colour (today at boot it's `SELECT` and the stops that pulse, which points at switching tracks before a note is played) | A pad is hit |
| 2 · Record | You're playing, but this track has no notes | `L2 RECORD` in the top-left corner glows on the beat, white, never red (red means it's already recording) | A take lands |
| 3 · More tracks | This track has notes and the others are empty | On each 1, `SELECT` and the empty stops twinkle in their own colours, with the top bar's star | Two tracks have notes |
| 4 · Chords | On the harp, and track C has no chords | A light travels round the D-pad's compass, two directions a beat | You play with a direction held |
| 5 · Going deeper | A few tracks have notes and nothing has been pressed for 4 s | The floor's hold slot takes turns: SOUND, CLOCK, MIX, 4 s each (`CLOCK HINT`, built, does the first two) | Any press |
| Always · The menu | Every play screen | `HOLD SELECT+START MENU` on the right of the floor | — |

**The short tutorial:** on first boot only, steps 1 to 3 also get words, one line at a time on the floor where the hints go, washed in the track's colour, with four diamonds for progress. Each goes once it's done: `1 · PLAY THE PADS`, `2 · L2 RECORDS WHAT YOU PLAY`, `3 · SELECT: THE NEXT TRACK`, `4 · HOLD SELECT+START: A DEMO LOOP, HELP AND MORE`. The fourth points at the menu, which opens on **START HERE** (the demo loop and Help): that's the "listen to a demo or keep exploring" choice (O6) without a card that interrupts the music, and it teaches where the menu is. `HELP → REPLAY INTRO` brings the lines back for someone new.

Rules, from the tutorials research board:

- Every cue moves with the loop's own tempo, never on a timer of its own.
- Light one thing at a time; never red.
- Any line of words stays under eight words, with its button drawn beside it.
- No step of the path ever overwrites or clears a take.
- A **`GUIDE` switch** (OFF / SOFT / ON, after Mirror's Edge's Runner Vision setting) turns all the cues on, down or off together.

Open:

- ❓ **How strong:** the mock breathes on every beat; once a bar, like the top bar's star, would be calmer.
- ❓ **Patience:** if someone ignores a cue (say they're happy jamming without recording), does it fade after a few bars and come back only when they stop pressing? Keep (FUTURE_PLANS §11c) would make ignoring step 2 cost nothing.
- ❓ **The demo choice:** through the menu (START HERE) or a card on the play screen, as first planned in O6.
- The words the path leans on still need the first-minute fixes (O4): track C's empty strip text and the drums' `0 HITS`.
- ❓ The pads playing a phrase by themselves (FUTURE_PLANS §11c) as a step 0: a maybe.

Recommended: build steps 1 to 3 and the four lines first, behind `GUIDE`; they cover the first minute, which is what the alpha needs. Steps 4 and 5 next. O8's hand-off test is how to know it works.

### O3 · Toast audit ✅ (2026-12-04)

Sorted all ~144 `showToast` calls into four kinds (`src/toast.lua` `Toast.KINDS`):

| Kind | Example | Time |
| :-- | :-- | :-- |
| **Drop** | Already on screen: Sound/Clock/Mix row edits (except `PATCH` and `TEMPO`), track switches, clock play/pause, swap previews, wheel overlays, boot toast | — |
| **Blip** | Small confirmations: `TEMPO: 120 BPM`, `PATCH: …`, mutes, pattern switches, Track C chord steps | `1.2 s` |
| **State** | Things you can't see elsewhere: undo, loop length, swaps, session restore, song mode / tape | `2.0 s` |
| **Warn** | Destructive or blocked: erase, fresh session, `NOTHING TO UNDO`, save errors, confirm prompts | `3.0 s` |

Also done: floor toasts render unified cap-glyph hints (`Toast.hint`, e.g. `HOLD L2+R2 + ← UNDO` on `FRESH` / `LOOP LENGTH: 2 BARS` / `STEP DELETED` / `SONG CLEARED`), progress bars scale to the active toast's own duration, the initial boot toast is removed, and the total `showToast` call count dropped from 144 to 88.

### O4 · First-minute clarity ✅ (2026-12-04)

Fixes for §2 items 6–10:

- ~~Status pill (`PLAY` / `REC LATCH`):~~ skipped — the non-CORNERS layout is slated to be retired.
- Track C empty strip: desaturated when empty and unselected, wording shortened to `<KEY> · SELECT TO ADD CHORDS` (`src/ui/chrome/tapedeck.lua`).
- Pad: Follow chip simplified to `FOLLOW` (done 2026-12-02).
- Drums: empty lanes hide `0 HITS`, and at-rest `NORMAL` / `REPEAT OFF` capsules are hidden (`src/ui/chrome/drums.lua`).
- Harp: leaving default slots as `Drums · Bass · Lead/Arp · Pad` (decided 2026-12-04, pending quality pass / O7), so Chord Harp label changes wait for the Harp revamp.

### O5 · Menu split

- **Main menu:** Patterns (go / copy / clear) · Export WAV · Song mode · **Help ›** (Replay intro, Controls) · Quit. `HELP` is in since 2026-12-04 with CONTROLS and FOUND (above); Replay intro joins it with the coach.
- **Lab ›:** Fonts, Look, every TEST row, Audio bench, Sound check, Audio engine, Audio shim.
- ❓ For the alpha: keep Lab reachable but tucked away, or hide it.

### O6 · First-run coach

The coach runs on the **real screen**, not in a separate mode. A card replaces the footer and one element pulses. Each step finishes when you actually do the thing; there's never a "press B to continue". Nothing blocks, so it needs no skip button.

1. **Hit the face buttons** → done after a few hits
2. **Tap `L2`, play, tap `L2`** → done when a take with notes lands
3. **Tap `SELECT`** → you're on the harp
4. **Hold a direction and press `B`**, which plays chords → "the bass and pad follow these"
5. **Hold `SELECT+START`** → the menu
6. **Choice:** listen to a demo loop / keep exploring

It runs on first boot only (a flag in the display settings save) and replays from `MENU → HELP → REPLAY INTRO`. ❓ Does the demo choice appear in the menu, or as a card on the play screen? (O2b's four floor lines and the menu's START HERE are a candidate shape for this coach.)

### O7 · Defaults and demo

- **Demo loop:** the user builds it on the device. It ships in `assets/` and loads into its own pattern slot, so the player's loop stays where it is.
- **Defaults:** an ear pass on the four default instruments, their patches, the tempo and the key, after Phase N's sound settles.

### O8 · Alpha hand-off test

[FUTURE_PLANS.md](../FUTURE_PLANS.md) §5 "test unwatched": hand it over with one sentence, leave for 5–10 minutes, then ask to be shown what was made. Note what was never found, not only what was asked.
