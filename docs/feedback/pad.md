# Pad — feedback

**Part:** Texture · **Feel:** held chords that breathe: voicings, swells, brightness and movement · **Plan:** [PHASE_E.md](../PHASE_E.md) · **Spec:** SPEC §7.4 · **Index:** [feedback/](README.md)

---

## How it plays

| Control | Job |
| :-- | :-- |
| `B` | Full chord (four notes, with the harp's colour) |
| `A` | Open: root, fifth, octave |
| `Y` | High: fifth, octave, third above |
| `X` | Swell: the full chord, fading in slowly |
| `LATCH` on (default) | Tap a shape: it holds. Tap it again: let go. Tap another shape: swap. Press one while another is down: layer |
| `LATCH` off | A chord sounds while its button is held; buttons layer |
| D-pad `↑ / ↓` | Brightness; stays where it's left, recorded; `BRIGHT` row shows / sets it |
| D-pad `← / →` | Movement (drift and shimmer); stays where it's left, recorded; `MOVE` row shows / sets it |
| Chord changes | With `FOLLOW` on, each voice glides to the nearest note of the new chord (voice leading) |
| `L1 / R1` | Octave down / up |
| Rows | `PATCH` (opens on `WARM`; sounds with a loop only), `LATCH`, `FOLLOW`, `ATTACK`, `RELEASE`, `BRIGHT`, `MOVE` |

---

## Questions to answer

### Does it do its part? (texture, MUSICAL_PARTS §4)

- [ ] Can I set it going and leave it? Or does it need a thumb held for the whole loop?
- [ ] Does it fill the space without getting in the way of the bass and lead?
- [ ] Does it move on its own over the bars, or sit still?
- [ ] Swells: can I time one to land on the next downbeat?
- [ ] Brightness sweeps over 4 to 8 bars: do they sound good when recorded?
- [ ] Is a drone (one note through every chord) wanted?
- [ ] Is a pulsing pad (gated, ducked by the kick) wanted?
- [ ] Is the Pad more useful in the default slots than a lead?

### Is it fun?

- [ ] Is it fun to *play*, or only to have running?
- [ ] What mood does each sound pull me towards?

### Open from the plan

- [ ] On a chord change: glide to the new chord (today), or re-attack?
- [ ] Should the D-pad values spring back when let go, instead of staying put?
- [ ] Should pad notes snap their start to the grid by default (today `FREE`)?
- [ ] `X` swell as a "charge" (hold longer = bigger swell)?
- [ ] Should a latched chord keep sounding on the Track page and when switching to another track?
- [ ] Voice leading: does it feel smoother on device, or is root position wanted (a row)?

---

## Feedback

*No pass yet.*

---

## Ideas

- A `PULSE` row: off, 1/4, 1/8, ducked by the kick.
- An air or noise pad sound.

## Decided

- 2026-12-09 upgrade pass (pre-alpha): `LATCH` row, on by default, so the pad can be set going and left. Voice-led chord changes when following (C E G C → C E A C → C F A C → B D G B instead of all four voices sliding together). `BRIGHT` / `MOVE` rows give the D-pad's tone a reading and a reset. Duplicated row helpers now come from `util.lua`.
- A latched chord still ends when a page (Track page, menus) takes the controls or another track is picked, like any held note. Open question below.

## Next

- [ ] First pass.
