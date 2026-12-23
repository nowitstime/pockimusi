# Lead / Arp — feedback

**Part:** Lead · **Feel:** machine patterns: held notes and arpeggios over the chord · **Plan:** [PHASE_F.md](../PHASE_F.md) · **Spec:** SPEC §7.5 · **Index:** [feedback/](README.md)

---

## How it plays

| Control | Job |
| :-- | :-- |
| D-pad | Scale degree, as Bass: neutral 1, `↙` 2, `←` 3, `↖` 4, `↑` 5, `↗` 6, `→` 7, `↘` 8, `↓` 5th below. For an arp, where the pattern starts |
| `B` | A held note; moving the D-pad or shoulders while holding glides it |
| `A` / `Y` / `X` | Three arp patterns from `ARP STYLE`, while held (`CLASSIC`: `UP` / `DOWN` / `PEDAL`; `POP`: `BROKEN` / `PLUCK` / `SPARKLE`; `DNB`: `ROLL` / `STAB` / `RUSH`; `ACID`: `DRIVE` / `SLIDE` / `BOUNCE`; `GROOVE`: `OCTAVE` / `SKIP` / `WEAVE`; `WILD`: `WALK` / `DOUBLE` / `CHAOS`) |
| `L1 / R1` | Octave down / up |
| `L1 + R1` | Arp rate ×2 while held |
| Rows | `PATCH` (opens on `SQUARE`), `ARP STYLE` (`CLASSIC`, `POP`, `DNB`, `ACID`, `GROOVE`, `WILD`), `ARP NOTES` (was `ARP PATTERN`: `CHORD`, `CHORD 2 OCT`, `7TH`, `7TH 2 OCT`, `SCALE`), `ARP RATE` (`1/4`, `1/8`, `1/16`, `1/8T`), `REGISTER` (`LOW` C3 / `MID` C4 / `HIGH` C5), `FOLLOW` |

---

## Questions to answer

### Does it do its part? (lead, MUSICAL_PARTS §2)

- [x] Do the arps sound like a part, or like a demo? Which pattern gets used? — *A part: the patterns make sense, and it's the easiest of the instruments to get going (session 2).*
- [x] Can I play a held-note tune with `B` and the D-pad, or is that Dial's and Slide's job now? — *Yes, and mixing `B` notes (with their glide) in between the arps is what makes this the most fully featured instrument musically (session 2).*
- [x] Do arps follow the chords nicely across changes? — *`FOLLOW` on chord works well (session 2).*
- [x] Does ×2 on `L1 + R1` work as a "density change" (MUSICAL_PARTS §2.3)? — *Yes, the most-used shoulder move. 1× and 2× is the right amount; more speeds would be overkill (session 2).*
- [x] Is a sequence (the same shape from another degree) easy, by moving the D-pad while the arp runs? — *Moving between single note and the arps feels natural (session 2).*
- [ ] Does it want staccato, accents or vibrato?

### Is it fun?

- [x] What does it pull me towards: trance arps, chiptune, synth-pop? — *Video-game boss music (true of the whole device so far). Wanted: jungle, D&B, pop (session 2).*
- [ ] Is it fun to *play*, or mostly fun to *set going*?
- [ ] With Dial, Slide and Valves in, what is Lead/Arp's own feel? (MUSICAL_PARTS §7.1 suggests patterns)

### Open from the plan

- [x] ~~Arp latch: tap to keep it running?~~ — *Not needed (session 2).*
- [ ] A press between steps: sound at once, or wait for the next step (today)?
- [ ] Note length 80 % of a step: right, or a row?
- [ ] Vibrato on long `B` notes?

---

## Feedback

### Session 2 — 2026-11-16 📱

- **Played:** a loop of drums, Chord Harp chords and a simple bass line first, then the arp on top. Started on `SQUARE`, moved to `SAW`. Started at 1/16, switched to 1/8 and held `L1 + R1` for 1/16 when wanted.
- **Good:**
  - Fun; enjoying it straight away. The easiest instrument to get going.
  - Probably the most fully featured musically: `B` single notes (with glide) mix in between the arps.
  - `L1 + R1` for ×2 is great, and the main shoulder move. 1× and 2× is enough.
  - `FOLLOW` on chord works well. Patterns (`CHORD`, `SCALE`, …) make sense.
  - Works with most patches; only the pads don't really suit it, but keep them as options for being creative.
- **Not yet:**
  - Loop slop: play too much, overdub after overdub, and the loop goes crazy. A worry on every session so far.
  - Songs come out sounding similar (maybe a skill issue): not sure how to structure chords in a 2- or 3-bar loop.
  - Everything sounds like video-game boss music. What's missing for jungle, D&B, pop?
  - Octave `L1 / R1` only used a little.
- **Ideas:**
  - A `1/4` arp rate (maybe even `1/2`), since ×2 already covers the next one up. Same thought for the Drums.
  - Could the higher octave also speed the arp up? (`R1` = up an octave *and* ×2?)
  - Repeat / arp on other instruments, e.g. a note repeat on the Bass. Maybe a later phase.
  - A look at button combos and whether the rows cover everything.
- **Answered:** no latch needed; ×2 works as the density change; arps follow chords; `B` + arps mix well.
- **Later the same session (talking it over):**
  - Yes to the `GATE` row and `1/4` on `ARP RATE`.
  - From the MiniFreak's arp: a **chaos / randomness** setting that makes some of the notes random. Low amounts, with a few levels (e.g. `OFF` / `LOW` / `MED` / `HIGH`), not all-or-nothing.
  - Also from the MiniFreak: **double**: each arp note plays twice (a ratchet).
  - **What each button plays, chosen per button**, the way the Drums give each button its own job. `B` stays the single note. `A` / `Y` / `X` could each be e.g. up the chord, down the chord, down the scale. Mostly as **ready-made sets** to pick from, so you don't have to build every combination yourself.
  - Not building yet: this goes into the next build pass.

---

## Ideas

- More patterns (broken thirds, pedal patterns, random within the chord).
- `1/4` (and maybe `1/2`) on `ARP RATE` (session 2).
- A `GATE` / note length row: short and plucky vs legato (open question below "Note length 80 %").
- Note repeat or arp on Bass (session 2). The Drums already have a grid-locked repeat on the shoulders.
- Help with loop slop: see the brainstorm in session 2's notes.
- **Chaos row** (from the MiniFreak): `OFF` / `LOW` / `MED` / `HIGH` share of steps that pick a random chord or scale tone, or skip, or jump an octave. Low levels should still sound like the pattern (session 2).
- **Double / ratchet** (from the MiniFreak): each step plays twice, as a row or a toggle (session 2).
- **Button sets:** `A` / `Y` / `X` each play a pattern-and-direction, from a ready-made set chosen on one row. `B` stays the single note. Possible sets (session 2):
  - `CLASSIC` (today): up / down / up-down over `ARP PATTERN`
  - `CHORD + SCALE`: up the chord / down the chord / down the scale
  - `DANCE`: octave / pedal / up 2 octaves
  - `WILD`: random in chord / up-down / scale with chaos
  If button sets come in, `ARP PATTERN` may fold into them, or stay as the note pool the set plays from.

## Decided

- No arp latch (session 2).
- Two arp speeds (1× and ×2 on `L1 + R1`) is enough; no faster/slower steps (session 2).
- **Default-track refresh (2026-12-06):**
  - Keep `B` as `NOTE` (held + glide) across every style; stay focused on upgrading Lead/Arp rather than adding a 14th pattern instrument now.
  - Add `REGISTER` (`LOW` C3 / `MID` C4 default / `HIGH` C5) shifting the track's live and playback register, while `L1 / R1` stays baked per note.
  - Add `1/4` to `ARP RATE`; mid-step presses fire step 0 immediately and lock on the following beat.
  - Add `ARP STYLE` (`CLASSIC`, `ACID`, `GROOVE`, `WILD`) kept separate from `ARP PATTERN` while playtesting; `CLASSIC` swaps `UP-DOWN` on `X` for `PEDAL`; styles own gate length, bar-locked rests/accents, and 303 legato slides (skip a separate `GATE` row for now).

- **Upgrade pass (2026-12-09, project thread):**
  - Away from boss music: `POP` (`BROKEN` 1-5-3-5, syncopated short `PLUCK`, `SPARKLE` high pedal) and `DNB` (`ROLL` two-step roller with ghost notes, `STAB` jungle off-beat skank, `RUSH` run down with 3-3-2 accents). Sequence styles now accent on the beat (not just the start of each pass) with a little velocity life.
  - Rows reordered so the musical choice comes first (`ARP STYLE` right after `PATCH`); `ARP PATTERN` renamed `ARP NOTES` since it's the note pool and `STYLE` is the pattern. Stage header shows style, notes and the button being previewed; ghost notes drawn small.
  - **Note sky (2026-12-10/11):** the lower box's pitch trace is replaced by stars that fly in from the right (recorded notes ahead of the playhead + the steps a held arp will play) and burst at the glowing left edge. Jack picked the plain look (out of POLISHED / LANES / MOON / WARP / GRID test looks), with the note letter bottom-left, no idle hint, and a soft star parked on the edge while `B` holds a note, sliding with its pitch. The test looks and switches are removed.

## Next

- [x] First pass (session 2).
- [x] Add `1/4` to `ARP RATE`.
- [x] Default-track refresh: `REGISTER`, `ARP STYLE` (`CLASSIC` / `ACID` / `GROOVE` / `WILD`), bar-locked grooves, immediate mid-step press, dynamic face icons & ladder preview.
- [ ] Loop slop: an overdub-replace mode was tried (2026-12-09) and pulled; needs more design before building.
- [ ] Playtest on device: do `POP` and `DNB` get away from boss music (try them on softer patches too)? Tune `ACID` / `GROOVE` / `WILD`.
- [x] Rebuild `Pockimusi.love`.
- [x] Note sky display (upgrade pass done 2026-12-11).
- [ ] Later phase: note repeat on Bass (covered by Roller).
