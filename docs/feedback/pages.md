# Pages — feedback

**What:** everything that isn't an instrument: the Track page, Clock, Mix, the stage and tape deck, recording · **Spec:** SPEC §3.4–3.6, §4, §11 · **Background:** FUTURE_PLANS §2–§5 · **Index:** [feedback/](README.md)

---

## Track page (hold `SELECT`)

Sound rows, settings, instrument tabs and effects for the active track.

- [ ] Do the ten instrument tabs read clearly as a carousel? Does the slide show which way I stepped?
- [ ] Does the fade at the strip's edges read on the device's screen, or does it need arrows?
- [ ] Can I find a sound quickly with ten instruments' worth of patches in each list?
- [ ] Is the instrument swap (preview, apply on release, undo) clear?
- [ ] Are the setting rows understandable without the docs?

## Clock (hold `START`)

Tempo, key, scale, bars, grid and swing.

- [ ] Can I set up a loop (tempo, key, bars) quickly at the start of a session?
- [ ] Is per-track grid and swing used? Is it clear which track it applies to?

## Mix (`SELECT + R2`)

- [ ] Can I balance four tracks quickly? Are the meters useful?
- [ ] Do the punch-in effects on `R2` get used? Should they be recordable?

## Recording

- [ ] Is recording (latch / hold on `L2`) clear to a new player?
- [ ] Undo, erase and overdub: do they do what I expect?
- [ ] Replace vs overdub, auto-stop after one pass (SPEC §4): wanted?

## The stage and tape deck

- [ ] On each instrument's screen, can I see what I'm playing at a glance?
- [ ] Do the labels on the controls match what they do?
- [ ] Does the tape deck show the loop clearly (notes, bends, chords)?

## Lab tool: `FINGERS`

Hidden unless `Config.LAB` is on. Shows the fingering the app sees.

- [ ] Do pairs and all four land cleanly?
- [ ] Is the 35 ms settle window right on the RG35XX's buttons, or do pairs need longer?

---

## Feedback

### Session 4 — 2026-11-28 / 29 🖥️📱 — tape deck revamp and the display picks

- **Played:** the tape deck test switches (TEST: TAPE DECK) in rendered mockups and on the laptop with keys 1 / 2 / 3, plus the earlier style tests.
- **Good:** star hits; notes coming alive as the playhead passes (LIFE); losing the box that repeated the track's diamond in the header; drums on their own rows.
- **Not yet:** comets with a pitch line over them were cluttered (two lines on top of each other); the SLIM header went too far (its comb and struck-through name didn't read); the graduated scale and the meridian playhead lost the old look's character.
- **Leaning towards** (now the defaults): fonts NEON (still considering) · look PLATE · D-pad STAR · labels REVEAL · emblem CLEAN · ornament FULL (the corner embellishments need work) · loop ticks off · motion on (needs work and more of it) · boot screen on (doesn't work on the RG35XX yet, and may add boot time) · deck lanes EVEN (FOCUS wanted as a desktop option) · deck rows BUTTON (unsure about the spacing, and whether every instrument wants it) · deck notes STAR-RIBBON · deck bends LINE (carets might be cooler and ticks more readable; LINE is the balance) · deck header DIVIDER (needs more work) · deck frame CHAMFER (subtle; more ornament, or keep rounded corners like the rest of the screen?).
- **Later:** most test switches will go; a few may stay in the menu under a look / appearance heading.

---

## Ideas

- The tape deck's FOCUS lane (the selected lane opens up) as a desktop setting, where there is room for it.
- Button rows only where they help (drums and the hit instruments), or tighter spacing.

## Decided

- Tape deck defaults (2026-11-29): stars for hits, star-headed ribbons for held notes, bends as the ribbon stepping up or down, button rows, notes that flare as they play, the tidy header with its level meter in the divider, cut-corner frame. The old deck is still there with every TEST: TAPE DECK switch on its first value.

## Next

- [ ] Divider header: another pass
- [ ] Frame: richer cut corners, or rounded corners with a small ornament like the rest of the screen
- [ ] Row spacing per instrument
- [ ] ORNAMENT FULL: rework the corner embellishments
- [ ] MOTION: reworked and expanded 2026-12-27 (`src/ui/chrome/moves.lua`); to try on the RG35XX
- [x] Boot screen on the RG35XX: works (2026-11-29); on by default
- [ ] Boot time: build the sounds in the background behind the boot screen?
- [ ] Choose which test switches to drop, and which (if any) stay under a look / appearance heading
