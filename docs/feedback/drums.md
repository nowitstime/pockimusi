# Drums — feedback

**Part:** Rhythm · **Feel:** the kit: four pads, the D-pad as dynamics and articulation · **Plans:** [PHASE_H.md](../PHASE_H.md) (pass 2) · **Spec:** SPEC §3.2a, §7.1 · **Index:** [feedback/](README.md)

---

## How it plays

| Control | Job |
| :-- | :-- |
| `B A Y X` | Four pads |
| D-pad `↑ / ↓` | Accent / ghost |
| D-pad `← / →` | Flam / ratchet (three hits in one 1/16). Diagonals combine both |
| `L1` / `R1` / both | Note repeat at the `REPEAT` row's rates: `SLOW` 1/2 · 1/4 · 1/8, `NORMAL` 1/4 · 1/8 · 1/16 (default), `FAST` 1/8 · 1/16 · 1/32. Both shoulders on a triplet grid play the triplet (1/16 → 1/12T). Locked to the grid while playing; while stopped it repeats at the tempo from the press |
| Rows | Kit, pad sounds, `PAD` (which pad `TUNE` and `LEVEL` edit; starts on the last pad hit), `TUNE`, `LEVEL`, `REPEAT`, `VARIATION` (`OFF` / `LIGHT` / `WILD`). A new kit resets tune and level |

Closed hats cut an open hat. Ghost hits recorded with `VARIATION` on sound about half the time.

---

## Questions to answer

### Does it do its part? (rhythm, MUSICAL_PARTS §5)

- [ ] Does a basic groove (kick, snare on 2 and 4, hats) come together in one pass?
- [ ] Does it groove at 1/16 with swing?
- [ ] Ghost notes and accents: easy enough to use all the time, not just as an effect?
- [ ] Fills at the end of a phrase: can I play one, and does `VARIATION` add good ones?
- [ ] Flam and ratchet: musical, or novelties?
- [ ] Note repeat: do 1/4, 1/8 and 1/16 all get used? Is a build (repeat speeding up) wanted?
- [ ] Do the kits cover the styles I play? Which sound is missing?
- [ ] Half-time / double-time feel: wanted as a move?

### Is it fun?

- [ ] Is finger drumming on the face buttons satisfying, or fiddly?
- [ ] What style does each kit pull me towards?
- [ ] Is it the instrument I start every loop with? Should it be?

### Open from the plans

- [ ] Fill rate, and the "last beat only" rule.
- [ ] Chance 0.5 for ghost hits: right? Should `LIGHT` and `WILD` differ?
- [ ] Should `TUNE` / `LEVEL` sit above the pad rows instead of below?

---

## Feedback

### Note — 2026-11-16 📱 (during the Lead / Arp session)

- **Not yet:** note repeat (`L1` / `R1` / both) doesn't repeat while the transport is stopped. Just playing with the music paused, holding a shoulder should still repeat (e.g. at the tempo, from the press). The Lead/Arp already does this: its arp keeps running while stopped on its own timer (`state.arpTimer` in `lead.lua`), so the drums can copy that (today `drums.lua` skips the repeat when `not Looper.playing`).

---

## Ideas

- Section moves (crash on the downbeat, drop-outs) with song building (FUTURE_PLANS §8).
- A build: repeat rate rising over a bar into the next loop.
- **`1/2` note rate / repeat option** (2026-12-06, noted for the default-tracks Drums pass): right now repeat bottoms out at `1/4`, and timing half-note hits by hand comes up often enough to want a `1/2` option.

## Decided

- **2026-12-09, default-tracks pass:** note repeat runs while stopped (own timer, like the Lead's arp; a shoulder pressed over a held pad starts it at once). A `REPEAT` row chooses the shoulder rates (`SLOW` adds 1/2, `FAST` adds 1/32) instead of a fourth shoulder combo. The pad that `TUNE` / `LEVEL` edit is shown and chosen on a `PAD` row. Changing kit resets tune and level. The play screen's shoulder labels show the current rates, and `L1+R1` shows its rate while both are held.

## Next

- [x] First pass (default-tracks polish).
- [x] Note repeat works while stopped.
- [x] A `1/2` note option on Drums repeat (`REPEAT` row, `SLOW`).
- [ ] Play it on the device: does repeat while stopped feel right, and is resetting tune / level on a kit change wanted?
- [ ] A build (repeat rate rising over a bar) still open.
