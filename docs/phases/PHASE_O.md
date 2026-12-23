# Phase O · Onboarding — Working Plan

Part of [ROADMAP.md](../ROADMAP.md). Builds [FUTURE_PLANS.md](../FUTURE_PLANS.md) §4 (clarity pass) and §5 (learning it without help).

**Goal:** someone who has never seen Pockimusi picks it up, makes a loop in the first minute without help, and knows where to find the rest. Onboarding plus a little sound and instrument polish is what stands between today's build and the **alpha** handed to friends, and later the video release.

**Runs alongside Phase N.** Nothing here touches audio.

**Rule for every step:** one step = one or a few commits, app playable, all tests green. New looks go in as menu test switches first (`TEST: ONBOARDING`), the same way the plate and tape deck looks were picked.

**Where it stands (2026-12-05):**

| Step | State | What's left |
| :-- | :-- | :-- |
| O1 Footer | ✅ settled by `CORNERS` and the unified glyphs | Lock the CORNERS switches (pick on device, delete the losing looks), retire `CLASSIC` and `FOOTER: HINTS` |
| O2 Pass-around help | ✅ answered by the guide (O2b/O6) | Where Live FX (hold `R2`) gets taught |
| O2b / O6 Guide and coach | 🎯 decided (Round 7), not built | The end of the coach: a card or a last floor line |
| O3 Toasts | ✅ | — |
| O4 First-minute clarity | ✅ | — |
| O4b Track C's page | 🧪 round 9 built behind TESTING switches (2026-12-06) | Which view and which ideas stay, tried on the device |
| O5 Menu | 🧪 categories proposed | Tabs or one list; a few placements |
| O7 Defaults and demo | 🎯 demo placement decided | The new lineup in code, protecting pattern A, the default key, the ear pass |
| O8 Hand-off test | Waiting on the rest | — |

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
| The coach (2026-12-05) | The Round 7 guide path is the O6 coach: pads → record → the empty stops → the chord step on track C. It follows the loop's state, not the learner (§O6). |
| Guide strength (2026-12-05) | The light swells **once a bar**, not on every beat. |
| Guide patience (2026-12-05) | The light goes at the first note and comes back after **one bar** of quiet. |
| Coach words (2026-12-05) | **On the floor**, one line in the hint glyphs, with the lights doing the pointing. No callouts on the stage. |
| Demo (2026-12-05) | A fresh device starts on **pattern B**; the demo loop lives on **pattern A** (§O7). |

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
| Floor | `SELECT` ▸ the track you're on as a chip, then the other stops as numbers (`2 · 3 · 4 · C`; in song mode the track and `S`), then the page's hints, with `HOLD SELECT+START MENU` on the right. Resting: `HOLD SELECT SOUND` · `START PAUSE` (`START PLAY` while the music is stopped). Recording: `HOLD L2 PUNCH-IN` · `HOLD L2+R2 ERASE`. Settings pages show their tag and hints, minus the `L1`/`R1` hint the corners already show. A toast takes the hints' place beside the tracks, except a track-switch toast, which only repeats the chip |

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

**Answered (2026-12-05) by the guide (O2b, O6):** a is partly built (held caps fill, `START PAUSE` reads `CLOCK` while held); c is `CLOCK HINT`'s idle turns; d becomes the `GUIDE` switch (OFF / SOFT / ON). b isn't needed: the idle turns do its job. Still open: Live FX (hold `R2`) isn't on the resting row. It's in Help › Controls and on FOUND; it could also join the idle turns (SOUND · CLOCK · MIX · LIVE FX).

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

Open (answered 2026-12-05, from the canvas's "Round 7" board, which mocked them on today's build with the new lineup):

- ✅ **How strong:** once a bar. One slow swell from the 1 that fades over the bar, at about three quarters of the brightness (every beat was busy).
- ✅ **Patience:** one timer, the time since the last note. The light fades out in about a fifth of a second when you play and comes back over a second after one bar of quiet. The menu and the setting pages pause it.
- ✅ **Words:** on the floor (compared with light only and with callouts pinned beside the lit element). Light only failed at the chord step, where nothing says the D-pad and `B` go together.
- ✅ **The demo:** on pattern A (§O7). ❓ Whether the coach ends with a card (`THERE'S A DEMO ON PATTERN A · HELP IS IN THE MENU`) or a last floor line saying the same: the user doesn't love pop-ups, but one at the end of a tutorial seems unintrusive.
- ✅ First-minute fixes (O4) are done.
- 💤 The pads playing a phrase by themselves (FUTURE_PLANS §11c) as a step 0: a maybe, not planned.

With the harp gone from the default lineup, step 4 moved to **track C**: a light runs round the D-pad and the write pad (`B`) breathes; the floor says `D-PAD + B  WRITE A CHORD`. That makes O4b a prerequisite for the coach's step 4.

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

### O4b · Track C's page ❓ (added 2026-12-05)

Playing it on the device, the user found the chord page isn't intuitive the way the other pages are. The coach's chord step (O6 step 4) sends people there, so it needs to be clear before that step ships. It needs a design round first (mockups on the canvas), then a build.

What a review of 14 states on today's build turned up, as a starting point:

1. **The chart is the smallest thing on the page:** four boxes of about 55×44 px with small text, and empty stage below them. The biggest thing is the chord name above.
2. **A fresh lane shows a big `C` over empty boxes.** That's the key's home chord playing by default, but it reads as a chord already written.
3. **Words only a manual explains:** `LIVE - 4 BARS - BOX 1 BAR`, `X: POP`, `B: NEXT BOX - L2 RECORDS`, `%` for "the chord carries on", `AT BAR 3 - LIVE, NOT RECORDED`. A waiting change is said twice, in the middle and in a floor toast.
4. **`B` does two jobs.** With the clock running it changes the chord at the next box and writes it only while recording; stopped, it writes and steps on. Only a tiny line says which.
5. **The progression wheel doesn't preview:** holding `X` names the progression and its numerals, but the boxes don't show what a stamp will put down.
6. **Long lanes get noisy:** 8 bars at half-bar boxes is a 16-box grid that's mostly `%`.
7. **Spelling bug:** flat chords come out as sharps (`Theory.NOTE_NAMES` is sharps only). In C major, bVI shows `G#` instead of `Ab` and bVII `A#` instead of `Bb`; in F major, IV shows `A#`. Small fix, independent of the redesign.
8. ❓ The D-pad shows numerals (bVI, iii). Chord names with the numeral small under them might read better; for the user to decide.

**Rounds 8 and 9 (canvas, 2026-12-05/06).** Stamping is the main use, writing by the bar or half bar; the user isn't strong on progressions and wants something to refer to that takes no space. Orbit (the lane as a ring) and a grid like today's were the two displays left; the user leans to orbit. Of round 9's six ideas, they wanted to try 1 (the lane's chords as a constellation on the compass), 2 (fit glow), 3 (rhythms) and the new controls; 6 (a tension line) was dropped as clutter. 4 (grow to fit) and 5 (mood names) come with the list.

**Built for the device (2026-12-06), `MENU → TESTING → TRACK C`:**

| Switch | Values (default first) | What it does |
| :-- | :-- | :-- |
| `CHORDS: VIEW` | ORBIT · GRID · CLASSIC | The middle of the stage: the lane as a ring (one arc a chord, the playhead going round, the hand in the middle), a grid of boxes in rows of four (held chords drawn as a line), or the chart as before |
| `CHORDS: X` | LIST · WHEEL | LIST (stamp first, 2026-12-23): track C opens on STAMP, the progression list. The D-pad points (by mood: BRIGHT, SWEET …, or C1-C8; the band plays it, the lane shows ghosts), `B` stamps from the box under the playhead (bar 1 while playing) to the end and the list stays open, `L1`/`R1` make the chords shorter / longer (1/2, 1, 2, 4 bars; AUTO fills the bars once), `A` pages STANDARDS 1, 2 and CUSTOMS, `Y` clears, `X` goes to CUSTOM (the compass) where `X` saves the lane's chords to C1-C8 (kept across songs in chordprogs.txt). LENGTH and FEEL (long-short) are track settings. WHEEL: hold `X`, tap stamps, as before |
| `CHORDS: STARS` | ON · OFF | The lane's chords drawn as a constellation over the compass, the chord playing lit, a spark moving along to the next |
| `CHORDS: FIT` | ON · OFF | The D-pad's chords that fit between the chord before and after where `B` writes glow; the rest dim. The table (`Lane.MOVES`) is rough and wants tuning by ear |
| `CHORDS: D-PAD` | NAMES · NUMERALS | Chord names on the D-pad (the hand shows the numeral), or numerals as before |

With LIST, `B` reads CHORD and `X` reads PROGS. Item 7 is fixed for every view: b2, b3, b6 and b7 are spelled with flats, and IV in F is Bb (`Theory:chordName`).

### O5 · Menu split 🧪 (categories proposed 2026-12-05)

The user agreed the menu needs slimming like the Round 7 mock. Proposed categories:

- **Music:** go to / copy / clear pattern, song mode, export WAV. (Quit sits at the end.)
- **Help:** replay the intro, controls, found, my stats.
- **Settings:** chosen once for the device: `GUIDE`, motion, boot screen, perf meter.
- **Lab:** fonts, the style tests (shrinking as looks are locked), boot preview, audio bench, sound check, audio engine, audio shim.

Ordering rules: what you open the menu for most goes first (`GO TO PATTERN`); things that change the music before things about the app; rows that do the same kind of job stay together; `QUIT` last; the menu always opens in the same place, for whoever is holding it.

Two ways to move around: **A**, one short list (MUSIC rows, then HELP ›, SETTINGS ›, LAB ›, QUIT) or **B**, tabs switched with `L1` / `R1` (MUSIC · HELP · SETTINGS · LAB), recommended: everything one shoulder press away, `L1` / `R1` already turn the slot lists' pages, no tab scrolls, and hiding the Lab is dropping its tab. Later idea: fold go to / copy / clear into one PATTERNS page where the face buttons do the job (`B` go, `X` copy here, `Y` clear, as on track C); pattern A labelled `DEMO`.

- ❓ Tabs or one list.
- ❓ Fonts: a player setting, or Lab.
- ❓ My stats under Help, beside Found.
- ❓ For the alpha: keep Lab reachable but tucked away, or hide it.

### O6 · First-run coach 🎯 (decided 2026-12-05, Round 7)

The coach is the O2b guide path with words, on the **real screen**. One thing lights, in time with the music; each step ends when you do the thing; there's never a "press B to continue", nothing blocks, so there's no skip button. Each step follows the state of the loop:

| Step | Lights when | What lights | Floor line |
| :-- | :-- | :-- | :-- |
| 1 · Pads | Nothing played yet | The four face pads breathe | `XYAB  PLAY THE PADS` |
| 2 · Record | Played, nothing recorded | `L2 RECORD` glows in its corner, white | `L2  RECORDS WHAT YOU PLAY` |
| 3 · Stops | A track has notes, others are empty | `SELECT` and the empty stops twinkle on the 1; stops with notes stop twinkling | `SELECT  THE NEXT TRACK` |
| 4 · Chord | On track C with no chords | A light runs round the D-pad; the write pad breathes | `D-PAD + B  WRITE A CHORD` |
| Then | The path is done | The floor goes back to normal; its hold slot takes turns (SOUND · CLOCK · MIX) | — |

- The pads don't breathe again on a new track: once you've played one track, you know the pads.
- The floor line carries four diamonds for progress, washed in the track's colour, with `HOLD SELECT+START MENU` staying on the right.
- Strength once a bar, patience one bar (§O2b). A `GUIDE` switch (OFF / SOFT / ON) sits in Settings.
- Words on first boot only (a flag in the display settings save); the lights follow the loop for anyone, so a fresh session guides the next person. `MENU → HELP → REPLAY INTRO` runs the steps again from the first over the current loop, clearing nothing.
- ❓ **The end:** a card once the chord is written (`THERE'S A DEMO ON PATTERN A · HELP IS IN THE MENU`, gone on any press, never back on its own), or the same words as a last floor line for a few bars. No card asks a question or borrows the face buttons.
- Step 4 needs O4b first. Steps 1 to 3 can be built before it.

### O7 · Defaults and demo

- **Demo loop:** the user builds it on the device. It ships as **pattern A**; a fresh device starts on **pattern B**, empty, so the coach starts on an empty loop and the demo is one `GO TO PATTERN` away (decided 2026-12-05).
- ❓ Can pattern A be overwritten or cleared? If so, a Help row (`HEAR THE DEMO`) could bring it back from `assets/`.
- **Lineup:** `Drums · Bass · Lead/Arp · Pad` (decided 2026-12-04) isn't in the code yet: `src/looper.lua` still starts with drums · harp · bass · pad.
- ❓ **Default key:** still C major. G major, A minor and D major came up in the canvas's "Round 2" (track C's letter clashes with a C chord). Fix the flat spelling (O4b item 7) before picking a flat key.
- **Defaults:** an ear pass on the four default instruments, their patches, the tempo and the key, after Phase N's sound settles.

### O8 · Alpha hand-off test

[FUTURE_PLANS.md](../FUTURE_PLANS.md) §5 "test unwatched": hand it over with one sentence, leave for 5–10 minutes, then ask to be shown what was made. Note what was never found, not only what was asked.
