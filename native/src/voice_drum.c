/*
 * native/src/voice_drum.c — Hybrid 40-Drum Voice Engine (Phase N3)
 *
 *   - 24 real-time electronic drum voices with velocity-to-brightness SVF,
 *     per-hit micro-variation, and subtle stereo kit placement
 *   - 16 C-pre-rendered acoustic break drums played via PCM one-shot voice
 *     with pitch interpolation, round-robin variants, velocity SVF, and choke
 *   - Exact Catalog choke groups (hat group) & KICK-category sidechain pump
 */

#include "pocki_internal.h"

int pocki_drum_is_kick(uint16_t drum_idx) {
    /* 1:808, 2:909, 3:lofi, 4:acoustic, 5:gabber, 6:kick_funk */
    return (drum_idx >= 1u && drum_idx <= 6u);
}

int pocki_drum_is_hat_choker(uint16_t drum_idx) {
    /* 13:hat_closed, 14:hat_tick, 16:hat_acoustic, 18:hat_pedal */
    return (drum_idx == 13u || drum_idx == 14u || drum_idx == 16u || drum_idx == 18u);
}

int pocki_drum_is_hat_chokeable(uint16_t drum_idx) {
    /* 15:hat_open, 17:hat_half */
    return (drum_idx == 15u || drum_idx == 17u);
}

/* Subtle natural stereo pan per drum category (kicks & snares centered, hats/perc slightly spread) */
static void drum_kit_pan(uint16_t idx, float *pan_l, float *pan_r) {
    float pan = 0.0f;
    switch (idx) {
    case 13u: case 14u: case 15u: case 16u: case 17u: case 18u: pan = -0.18f; break; /* hats slightly L */
    case 19u: case 21u: case 22u:                               pan =  0.22f; break; /* ride slightly R */
    case 20u: case 23u: case 40u:                               pan = -0.14f; break; /* crash L */
    case 26u: case 28u:                                         pan =  0.20f; break; /* shaker/tamb R */
    case 27u: case 29u: case 36u: case 37u:                     pan = -0.16f; break; /* rim/bells L */
    case 30u: case 32u: case 34u:                               pan = -0.18f; break; /* high tom/bongo L */
    case 31u: case 33u: case 35u:                               pan =  0.18f; break; /* low tom/bongo R */
    default:                                                    pan =  0.0f;  break;
    }
    float ang = (pan + 1.0f) * 0.25f * POCKI_PI;
    *pan_l = pocki_cosf(ang) * 1.41421356f;
    *pan_r = pocki_sinf(ang) * 1.41421356f;
}

void pocki_drum_init_voice(PockiEngine *eng, PockiVoice *v, const PockiCmd *c, float sr) {
    const uint16_t idx = c->idx;
    const float pitch_scale = pocki_exp2f(c->f0 * (1.0f / 12.0f));
    const float decay_mod   = c->f2 > 0.05f ? c->f2 : 1.0f;

    v->kind        = VOICE_DRUM;
    v->drum_idx    = idx;
    v->born_sample = eng->sample_pos;
    v->vel         = c->f1;
    v->drum_tone   = pocki_clampf(c->f3, 0.05f, 1.0f);
    v->ks_slot     = -1;
    drum_kit_pan(idx, &v->pan_l, &v->pan_r);

    /* Trigger sidechain PUMP on all OTHER tracks for every KICK (incl. kick_funk) */
    if (pocki_drum_is_kick(idx) && v->track_bus < POCKI_NUM_TRACKS) {
        for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
            if (t != (int)v->track_bus) eng->tracks[t].kick_age = 0.0f;
        }
        eng->last_kick_age = 0.0f;
    }

    /* Choke open/half hats whenever any closed/pedal hat fires */
    if (pocki_drum_is_hat_choker(idx)) {
        for (int i = 0; i < POCKI_MAX_VOICES; i++) {
            PockiVoice *o = &eng->voices[i];
            if (o != v && o->kind == VOICE_DRUM && pocki_drum_is_hat_chokeable(o->drum_idx)) {
                o->drum_dur = pocki_minf(o->drum_dur, o->drum_age + 0.025f);
            }
        }
    }

    /* Check if this drum has a pre-rendered acoustic PCM slot (16 acoustic break drums) */
    if (idx <= POCKI_NUM_DRUMS && eng->pcm_bank.slots[idx].variant_count > 0u) {
        const PockiPcmSlot *sl = &eng->pcm_bank.slots[idx];
        uint8_t var_i = eng->drum_rr_cursor[idx] % sl->variant_count;
        eng->drum_rr_cursor[idx] = (uint8_t)((var_i + 1u) % sl->variant_count);

        uint32_t off = sl->offset[var_i];
        uint32_t len = sl->length[var_i];
        if (len < 2u || off >= POCKI_PCM_POOL_SAMPLES || len > POCKI_PCM_POOL_SAMPLES - off) {
            v->kind = VOICE_OFF;
            return;
        }
        v->drum_cat   = 4u; /* PCM one-shot player */
        v->pcm_offset = off;
        v->pcm_length = len;
        v->pcm_pos    = 0.0f;
        float pcm_sr = (sr > 44100.0f) ? 44100.0f : sr;
        float ps_clamped = pocki_sanitize(pitch_scale, 1.0f, 0.25f, 4.0f);
        v->pcm_step   = ps_clamped * (pcm_sr / sr);
        float nat_dur = (float)v->pcm_length / (pcm_sr * ps_clamped);
        v->fparam[0]  = nat_dur;
        v->drum_dur   = nat_dur * decay_mod;
        float lp_fc   = pocki_clampf(6500.0f + (0.45f + 0.55f * v->vel) * v->drum_tone * 12500.0f, 1200.0f, 19500.0f);
        pocki_svf_init(&v->filter_l, lp_fc, 0.71f, sr);
        return;
    }

    /* Subtle per-hit micro-variation (+/-0.4% pitch) on non-kick electronic drums */
    float micro = (idx > 6u) ? (1.0f + pocki_noise(&eng->rng) * 0.004f) : 1.0f;
    float ps = pitch_scale * micro;

    /* 24 Real-time electronic drums */
    if (idx >= 1u && idx <= 5u) {
        /* KICKS: 1=808, 2=909, 3=lofi, 4=acoustic, 5=gabber */
        v->drum_cat = 0u;
        if (idx == 1u) {        /* kick_808 */
            v->drum_dur = 0.42f * decay_mod; v->drum_f0 = 135.0f * ps; v->drum_f1 = 38.0f * ps;
            v->drum_sweep_k = 38.5f; v->drum_decay_k = 6.8f;
        } else if (idx == 2u) { /* kick_909 */
            v->drum_dur = 0.30f * decay_mod; v->drum_f0 = 210.0f * ps; v->drum_f1 = 50.0f * ps;
            v->drum_sweep_k = 71.4f; v->drum_decay_k = 11.5f;
        } else if (idx == 3u) { /* kick_lofi */
            v->drum_dur = 0.28f * decay_mod; v->drum_f0 = 161.0f * ps; v->drum_f1 = 46.0f * ps;
            v->drum_sweep_k = 55.5f; v->drum_decay_k = 12.5f;
        } else if (idx == 4u) { /* kick_acoustic */
            v->drum_dur = 0.24f * decay_mod; v->drum_f0 = 153.0f * ps; v->drum_f1 = 58.0f * ps;
            v->drum_sweep_k = 83.3f; v->drum_decay_k = 16.0f;
        } else {                /* kick_gabber */
            v->drum_dur = 0.32f * decay_mod; v->drum_f0 = 268.0f * ps; v->drum_f1 = 48.0f * ps;
            v->drum_sweep_k = 45.5f; v->drum_decay_k = 9.0f;
        }
        pocki_svf_init(&v->filter_l, 1400.0f + v->drum_tone * 9000.0f, 0.78f, sr);

    } else if (idx >= 7u && idx <= 11u) {
        /* SNARES: 7=analog, 8=tight, 9=lofi, 10=gated, 11=brush */
        v->drum_cat = 1u;
        float wire_fc = 2400.0f;
        float wire_q  = 1.05f;
        if (idx == 7u) {        /* snare_analog */
            v->drum_dur = 0.25f * decay_mod; v->drum_f0 = 180.0f * ps; v->drum_f1 = 110.0f * ps;
            v->drum_sweep_k = 28.0f; v->drum_decay_k = 18.0f; v->fparam[0] = 22.0f;
            wire_fc = 2600.0f; wire_q = 1.15f;
        } else if (idx == 8u) { /* snare_tight */
            v->drum_dur = 0.18f * decay_mod; v->drum_f0 = 285.0f * ps; v->drum_f1 = 165.0f * ps;
            v->drum_sweep_k = 42.0f; v->drum_decay_k = 32.0f; v->fparam[0] = 30.0f;
            wire_fc = 3400.0f; wire_q = 1.10f;
        } else if (idx == 9u) { /* snare_lofi */
            v->drum_dur = 0.22f * decay_mod; v->drum_f0 = 185.0f * ps; v->drum_f1 = 135.0f * ps;
            v->drum_sweep_k = 30.0f; v->drum_decay_k = 19.0f; v->fparam[0] = 20.0f;
            wire_fc = 1450.0f; wire_q = 0.85f;
        } else if (idx == 10u) { /* snare_gated */
            v->drum_dur = 0.28f * decay_mod; v->drum_f0 = 218.0f * ps; v->drum_f1 = 128.0f * ps;
            v->drum_sweep_k = 32.0f; v->drum_decay_k = 16.0f; v->fparam[0] = 16.0f;
            wire_fc = 2900.0f; wire_q = 0.90f;
        } else {                /* snare_brush */
            v->drum_dur = 0.20f * decay_mod; v->drum_f0 = 155.0f * ps; v->drum_f1 = 155.0f * ps;
            v->drum_sweep_k = 10.0f; v->drum_decay_k = 16.0f; v->fparam[0] = 28.0f;
            wire_fc = 4200.0f; wire_q = 0.75f;
        }
        float fc = pocki_clampf(wire_fc * (0.55f + 0.65f * v->drum_tone) * (0.75f + 0.35f * v->vel), 400.0f, 14000.0f);
        pocki_svf_init(&v->filter_l, fc, wire_q, sr);
        pocki_svf_init(&v->filter_r, pocki_clampf(fc * 1.12f, 400.0f, 15000.0f), wire_q * 0.95f, sr);

    } else if (idx == 13u || idx == 14u || idx == 15u || idx == 19u || idx == 20u) {
        /* HATS & ELECTRONIC CYMBALS: 13=hat_closed, 14=hat_tick, 15=hat_open, 19=cym_ride, 20=cym_crash */
        v->drum_cat = 2u;
        v->drum_f0 = ps;
        for (int k = 0; k < 6; k++) {
            v->phase[k] = (float)(pocki_xorshift32(&eng->rng) & 0xFFFFu) * (1.0f / 65536.0f);
        }
        if (idx == 13u) {       /* hat_closed */
            v->drum_dur = 0.11f * decay_mod; v->drum_decay_k = 48.0f;
            pocki_svf_init(&v->filter_l, 5200.0f + v->drum_tone * 4200.0f, 1.55f, sr);
        } else if (idx == 14u) { /* hat_tick */
            v->drum_dur = 0.06f * decay_mod; v->drum_decay_k = 95.0f;
            pocki_svf_init(&v->filter_l, 6400.0f + v->drum_tone * 4500.0f, 1.35f, sr);
        } else if (idx == 15u) { /* hat_open */
            v->drum_dur = 0.34f * decay_mod; v->drum_decay_k = 9.5f;
            pocki_svf_init(&v->filter_l, 4800.0f + v->drum_tone * 4400.0f, 1.45f, sr);
        } else if (idx == 19u) { /* cym_ride */
            v->drum_dur = 0.45f * decay_mod; v->drum_decay_k = 7.5f;
            pocki_svf_init(&v->filter_l, 3200.0f + v->drum_tone * 4800.0f, 0.90f, sr);
        } else {                 /* cym_crash */
            v->drum_dur = 0.55f * decay_mod; v->drum_decay_k = 5.8f;
            pocki_svf_init(&v->filter_l, 3600.0f + v->drum_tone * 5400.0f, 0.85f, sr);
        }

    } else {
        /* CLAP, SNAP, SHAKER, WOOD, TOM, CONGA, COWBELL, AGOGO, ZAP */
        v->drum_cat = 3u;
        v->drum_f0 = ps;
        if (idx == 24u) {       /* clap_studio */
            v->drum_dur = 0.22f * decay_mod;
            pocki_svf_init(&v->filter_l, 1400.0f + v->drum_tone * 1200.0f, 1.35f, sr);
            pocki_svf_init(&v->filter_r, 1580.0f + v->drum_tone * 1300.0f, 1.25f, sr);
        } else if (idx == 25u) { /* perc_snap */
            v->drum_dur = 0.10f * decay_mod;
            pocki_svf_init(&v->filter_l, 2200.0f + v->drum_tone * 2400.0f, 1.2f, sr);
        } else if (idx == 26u) { /* perc_shaker */
            v->drum_dur = 0.11f * decay_mod;
            pocki_svf_init(&v->filter_l, 5800.0f + v->drum_tone * 3800.0f, 1.1f, sr);
        } else if (idx == 27u) { /* perc_wood */
            v->drum_dur = 0.10f * decay_mod;
            pocki_svf_init(&v->filter_l, 1800.0f + v->drum_tone * 3000.0f, 0.9f, sr);
        } else if (idx == 30u) { /* perc_tom (FM synth tom) */
            v->drum_dur = 0.28f * decay_mod; v->drum_f0 = 205.0f * ps; v->drum_f1 = 92.0f * ps;
            v->drum_sweep_k = 24.0f; v->drum_decay_k = 12.0f;
        } else if (idx == 31u) { /* perc_conga */
            v->drum_dur = 0.22f * decay_mod; v->drum_f0 = 260.0f * ps; v->drum_f1 = 195.0f * ps;
            v->drum_sweep_k = 66.7f; v->drum_decay_k = 15.0f;
        } else if (idx == 36u) { /* perc_cowbell */
            v->drum_dur = 0.24f * decay_mod;
            pocki_svf_init(&v->filter_l, 720.0f * ps, 1.8f, sr);
        } else if (idx == 37u) { /* perc_agogo */
            v->drum_dur = 0.20f * decay_mod; v->drum_decay_k = 15.0f;
        } else {                 /* fx_zap (38) or fallback */
            v->drum_dur = 0.18f * decay_mod; v->drum_f0 = 1945.0f * ps; v->drum_f1 = 95.0f * ps;
            v->drum_sweep_k = 35.7f; v->drum_decay_k = 16.0f;
        }
    }
}

void pocki_drum_render_voice(PockiEngine *eng, PockiVoice *v, float *bl, float *br,
                             uint32_t frames, float sr, float dt) {
    (void)sr;
    const float vel_l = v->vel * v->pan_l;
    const float vel_r = v->vel * v->pan_r;
    const float dur   = v->drum_dur;
    const uint16_t idx = v->drum_idx;
    float t = v->drum_age;

    /* ------------------------------------------------------------------
     * Category 4: Pre-rendered Acoustic Break PCM One-Shot Player
     * ------------------------------------------------------------------ */
    if (v->drum_cat == 4u) {
        const uint32_t poff = v->pcm_offset;
        const uint32_t plen = v->pcm_length;
        if (plen < 2u || poff >= POCKI_PCM_POOL_SAMPLES || plen > POCKI_PCM_POOL_SAMPLES - poff ||
            !pocki_isfinite(v->pcm_pos) || !pocki_isfinite(v->pcm_step) || v->pcm_step <= 0.0f) {
            v->kind = VOICE_OFF;
            return;
        }
        const int16_t *pcm = &eng->pcm_bank.pool[poff];
        const double step  = (double)pocki_clampf(v->pcm_step, 0.0625f, 16.0f);
        const double limit = (double)(plen - 1u);
        double pos         = (double)v->pcm_pos;
        const float inv_i16 = 1.0f / 32767.0f;
        const int use_lp = (v->drum_tone < 0.80f);
        const int shortened = (dur < v->fparam[0] - 0.002f);

        for (uint32_t n = 0; n < frames; n++) {
            t += dt;
            if (t >= dur || pos < 0.0 || pos >= limit) {
                v->kind = VOICE_OFF;
                break;
            }
            uint32_t i0 = (uint32_t)pos;
            if (i0 + 1u >= plen) {
                v->kind = VOICE_OFF;
                break;
            }
            float frac = (float)(pos - (double)i0);
            float s = ((float)pcm[i0] * (1.0f - frac) + (float)pcm[i0 + 1u] * frac) * inv_i16;
            pos += step;

            if (use_lp) {
                float lp = 0.0f;
                pocki_svf_step(&v->filter_l, s, &lp, NULL, NULL);
                s = lp;
            }
            /* Only apply choke/short-decay fade when shortened (preserves fx_revcym/revsnare cliff!) */
            float fade = (shortened && (dur - t < 0.015f)) ? ((dur - t) * (1.0f / 0.015f)) : 1.0f;
            bl[n] += s * fade * vel_l;
            br[n] += s * fade * vel_r;
        }
        v->pcm_pos  = (float)pos;
        v->drum_age = t;
        return;
    }

    /* ------------------------------------------------------------------
     * Category 0: Electronic Kicks (1..5)
     * ------------------------------------------------------------------ */
    if (v->drum_cat == 0u) {
        float phase = v->phase[0];
        float dec = pocki_expf(-t * v->drum_decay_k);
        const float dec_m = pocki_expf(-dt * v->drum_decay_k);
        float swp = pocki_expf(-t * v->drum_sweep_k);
        const float swp_m = pocki_expf(-dt * v->drum_sweep_k);
        const float tone_boost = 0.55f + 0.55f * v->drum_tone;
        const int use_lp = (v->drum_tone < 0.80f);

        for (uint32_t n = 0; n < frames; n++) {
            t += dt;
            if (t >= dur) { v->kind = VOICE_OFF; break; }
            dec *= dec_m; swp *= swp_m;
            float fade = (dur - t < 0.012f) ? ((dur - t) * (1.0f / 0.012f)) : 1.0f;
            float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * swp;
            phase += pocki_clampf(f * dt, 0.0001f, 0.45f);
            if (phase >= 1.0f) phase -= 1.0f;

            float s;
            if (idx == 1u) { /* kick_808 */
                float body = pocki_sinf(phase * POCKI_TWO_PI) * dec;
                float clk = (t < 0.002f) ? (pocki_noise(&eng->rng) * 0.42f + pocki_sinf(t * (POCKI_TWO_PI * 1400.0f)) * 0.38f) * tone_boost : 0.0f;
                s = pocki_tanhf((body * 1.45f + clk) * 1.15f) * 0.90f;
            } else if (idx == 2u) { /* kick_909 */
                float body = (pocki_sinf(phase * POCKI_TWO_PI)
                            + 0.24f * pocki_sinf(phase * (POCKI_TWO_PI * 2.0f)) * pocki_expf(-t * 35.0f)) * dec;
                float clk = (t < 0.0038f) ? ((1.0f - t * (1.0f / 0.0038f)) * (pocki_sinf(t * (POCKI_TWO_PI * 2400.0f)) * 0.65f + pocki_noise(&eng->rng) * 0.45f) * tone_boost) : 0.0f;
                s = pocki_tanhf((body * 1.55f + clk) * 1.30f) * 0.90f;
            } else if (idx == 3u) { /* kick_lofi: gritty saturated boom-bap crunch kick */
                float raw = pocki_sinf(phase * POCKI_TWO_PI) * 2.0f
                          + pocki_sinf(phase * (POCKI_TWO_PI * 3.0f)) * 0.45f * pocki_expf(-t * 24.0f)
                          + pocki_noise(&eng->rng) * 0.35f * pocki_expf(-t * 110.0f);
                float sat = pocki_tanhf(raw * dec * 1.85f);
                /* Subtle 5-bit lo-fi SP-1200 crunch grit */
                s = (pocki_floorf(sat * 16.0f + 0.5f) * (1.0f / 16.0f) * 0.45f + sat * 0.55f) * 0.90f;
            } else if (idx == 4u) { /* kick_acoustic */
                float body = (pocki_sinf(phase * POCKI_TWO_PI)
                            + 0.30f * pocki_sinf(phase * (POCKI_TWO_PI * 1.58f)) * pocki_expf(-t * 28.0f)) * dec;
                float btr = pocki_noise(&eng->rng) * pocki_expf(-t * 140.0f) * 0.55f * tone_boost;
                s = pocki_tanhf((body * 1.40f + btr) * 1.15f) * 0.88f;
            } else { /* kick_gabber */
                float raw = pocki_sinf(phase * POCKI_TWO_PI) * 3.8f + pocki_sinf(phase * (POCKI_TWO_PI * 2.0f)) * 1.2f;
                s = pocki_tanhf(raw * dec) * 0.86f;
            }
            if (use_lp) {
                float lp = 0.0f;
                pocki_svf_step(&v->filter_l, s, &lp, NULL, NULL);
                s = lp;
            }
            bl[n] += s * fade * vel_l;
            br[n] += s * fade * vel_r;
        }
        v->phase[0] = phase;
        v->drum_age = t;
        return;
    }

    /* ------------------------------------------------------------------
     * Category 1: Electronic Snares (7..11)
     * ------------------------------------------------------------------ */
    if (v->drum_cat == 1u) {
        float phase = v->phase[0];
        float wdec = pocki_expf(-t * v->drum_decay_k);
        const float wdec_m = pocki_expf(-dt * v->drum_decay_k);
        float bdec = pocki_expf(-t * v->fparam[0]);
        const float bdec_m = pocki_expf(-dt * v->fparam[0]);
        float swp = pocki_expf(-t * v->drum_sweep_k);
        const float swp_m = pocki_expf(-dt * v->drum_sweep_k);
        const float tone_boost = 0.55f + 0.50f * v->drum_tone;

        for (uint32_t n = 0; n < frames; n++) {
            t += dt;
            if (t >= dur) { v->kind = VOICE_OFF; break; }
            wdec *= wdec_m; bdec *= bdec_m; swp *= swp_m;
            float fade = (dur - t < 0.012f) ? ((dur - t) * (1.0f / 0.012f)) : 1.0f;
            float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * swp;
            phase += pocki_clampf(f * dt, 0.0001f, 0.45f);
            if (phase >= 1.0f) phase -= 1.0f;

            float nzl = pocki_noise(&eng->rng);
            float nzr = pocki_noise(&eng->rng);
            float lpl = 0.0f, bpl = 0.0f, hpl = 0.0f, lpr = 0.0f, bpr = 0.0f, hpr = 0.0f;
            pocki_svf_step(&v->filter_l, nzl, &lpl, &bpl, &hpl);
            pocki_svf_step(&v->filter_r, nzr, &lpr, &bpr, &hpr);

            float sl, sr_;
            if (idx == 7u) { /* snare_analog: triangle body + stereo wire */
                float tri = 4.0f * pocki_fabsf(phase - 0.5f) - 1.0f;
                float body = tri * bdec * 0.72f;
                float wl = (bpl * 0.84f + hpl * 0.54f) * wdec * (0.95f * tone_boost);
                float wr = (bpr * 0.84f + hpr * 0.54f) * wdec * (0.95f * tone_boost);
                float snap = (t < 0.002f) ? (nzl * 0.45f) : 0.0f;
                sl  = pocki_tanhf((body + wl + snap) * 1.38f) * 0.92f;
                sr_ = pocki_tanhf((body + wr + snap) * 1.38f) * 0.92f;
            } else if (idx == 8u) { /* snare_tight: poppy rim sine + crisp noise */
                float body = pocki_sinf(phase * POCKI_TWO_PI) * bdec * 0.75f;
                float wl = (bpl * 0.65f + hpl * 0.45f) * wdec * 0.75f;
                float wr = (bpr * 0.65f + hpr * 0.45f) * wdec * 0.75f;
                sl  = pocki_tanhf((body + wl) * 1.40f) * 0.86f;
                sr_ = pocki_tanhf((body + wr) * 1.40f) * 0.86f;
            } else if (idx == 9u) { /* snare_lofi: dusty boxy low-passed snare */
                float body = pocki_sinf(phase * POCKI_TWO_PI) * bdec * 0.72f;
                float wl = (lpl * 0.80f + bpl * 0.45f) * wdec * 0.85f;
                float wr = (lpr * 0.80f + bpr * 0.45f) * wdec * 0.85f;
                sl  = pocki_tanhf((body + wl) * 1.35f) * 0.84f;
                sr_ = pocki_tanhf((body + wr) * 1.35f) * 0.84f;
            } else if (idx == 10u) { /* snare_gated: fat 80s gated noise plateau */
                float body = pocki_sinf(phase * POCKI_TWO_PI) * bdec * 0.78f;
                float genv = (t < 0.16f) ? (1.0f - t * 2.2f) : (pocki_expf(-(t - 0.16f) * 45.0f) * 0.65f);
                float wl = (bpl * 0.72f + hpl * 0.48f + nzl * 0.30f) * genv * 0.86f;
                float wr = (bpr * 0.72f + hpr * 0.48f + nzr * 0.30f) * genv * 0.86f;
                sl  = pocki_tanhf((body + wl) * 1.38f) * 0.90f;
                sr_ = pocki_tanhf((body + wr) * 1.38f) * 0.90f;
            } else { /* snare_brush: soft swishy brush attack */
                float swish_env = pocki_clampf(t * (1.0f / 0.015f), 0.2f, 1.0f) * wdec;
                float body = pocki_sinf(phase * POCKI_TWO_PI) * bdec * 0.40f;
                float wl = (hpl * 0.82f + bpl * 0.46f) * swish_env * 0.88f;
                float wr = (hpr * 0.82f + bpr * 0.46f) * swish_env * 0.88f;
                sl  = pocki_tanhf((body + wl) * 1.28f) * 0.88f;
                sr_ = pocki_tanhf((body + wr) * 1.28f) * 0.88f;
            }
            bl[n] += sl  * fade * vel_l;
            br[n] += sr_ * fade * vel_r;
        }
        v->phase[0] = phase;
        v->drum_age = t;
        return;
    }

    /* ------------------------------------------------------------------
     * Category 2: Electronic Hats & Cymbals (13, 14, 15, 19, 20)
     * ------------------------------------------------------------------ */
    if (v->drum_cat == 2u) {
        static const float hat_f[6] = { 3100.0f, 3950.0f, 4820.0f, 5610.0f, 6480.0f, 7400.0f };
        float dec = pocki_expf(-t * v->drum_decay_k);
        const float dec_m = pocki_expf(-dt * v->drum_decay_k);
        const float ps = v->drum_f0;

        float h_ph[6], h_inc[6];
        float p0 = v->phase[0], p1 = v->phase[1], p2 = v->phase[2];
        float i0 = 0.0f, i1 = 0.0f, i2 = 0.0f;
        float ride_e1 = 0.0f, ride_m1 = 1.0f, ride_e2 = 0.0f, ride_m2 = 1.0f;
        if (idx == 13u || idx == 15u) {
            for (int k = 0; k < 6; k++) {
                h_ph[k] = v->phase[k];
                h_inc[k] = pocki_clampf(hat_f[k] * ps * dt, 0.001f, 0.45f);
            }
        } else if (idx == 14u) {
            i0 = pocki_clampf(6200.0f * ps * dt, 0.001f, 0.45f);
            i1 = pocki_clampf(8900.0f * ps * dt, 0.001f, 0.45f);
        } else if (idx == 19u) {
            i0 = pocki_clampf(880.0f * ps * dt, 0.001f, 0.45f);
            i1 = pocki_clampf(2410.0f * ps * dt, 0.001f, 0.45f);
            i2 = pocki_clampf(5200.0f * ps * dt, 0.001f, 0.45f);
            ride_e1 = pocki_expf(-t * 14.0f); ride_m1 = pocki_expf(-dt * 14.0f);
            ride_e2 = pocki_expf(-t * 12.0f); ride_m2 = pocki_expf(-dt * 12.0f);
        } else {
            i0 = pocki_clampf(3400.0f * ps * dt, 0.001f, 0.45f);
            i1 = pocki_clampf(5120.0f * ps * dt, 0.001f, 0.45f);
        }

        for (uint32_t n = 0; n < frames; n++) {
            t += dt;
            if (t >= dur) { v->kind = VOICE_OFF; break; }
            dec *= dec_m;
            float fade = (dur - t < 0.012f) ? ((dur - t) * (1.0f / 0.012f)) : 1.0f;
            float nz = pocki_noise(&eng->rng);
            float sl, sr_;

            if (idx == 13u || idx == 15u) { /* hat_closed / hat_open: 6-osc metallic + HPF */
                float sq = 0.0f;
                for (int k = 0; k < 6; k++) {
                    h_ph[k] += h_inc[k];
                    if (h_ph[k] >= 1.0f) h_ph[k] -= 1.0f;
                    sq += (h_ph[k] < 0.5f) ? 1.0f : -1.0f;
                }
                sq *= (1.0f / 6.0f);
                float metal = (idx == 15u)
                    ? ((sq * 0.60f + nz * 0.40f) * (1.0f + 0.35f * pocki_sinf(t * (POCKI_TWO_PI * 920.0f * ps))))
                    : ((sq * 0.55f + nz * 0.45f) * (1.0f + 0.35f * sq * nz));
                float hp = 0.0f;
                pocki_svf_step(&v->filter_l, metal, NULL, NULL, &hp);
                float atk = (idx == 15u) ? pocki_clampf(t * 250.0f, 0.2f, 1.0f) : 1.0f;
                float s = pocki_clampf(hp * atk * dec * 0.82f, -0.92f, 0.92f);
                sl = s; sr_ = s;
            } else if (idx == 14u) { /* hat_tick: ultra-crisp micro trap hat */
                p0 += i0; if (p0 >= 1.0f) p0 -= 1.0f;
                p1 += i1; if (p1 >= 1.0f) p1 -= 1.0f;
                float ring = pocki_sinf(p0 * POCKI_TWO_PI) * pocki_sinf(p1 * POCKI_TWO_PI);
                float hp = 0.0f;
                pocki_svf_step(&v->filter_l, nz * 0.65f + ring * 0.55f, NULL, NULL, &hp);
                float s = pocki_clampf(hp * dec * 0.90f, -0.92f, 0.92f);
                sl = s; sr_ = s;
            } else if (idx == 19u) { /* cym_ride: FM bell ping + shimmering wash */
                p0 += i0; if (p0 >= 1.0f) p0 -= 1.0f;
                p1 += i1; if (p1 >= 1.0f) p1 -= 1.0f;
                p2 += i2; if (p2 >= 1.0f) p2 -= 1.0f;
                ride_e1 *= ride_m1;
                ride_e2 *= ride_m2;
                float bell = pocki_sinf(p0 * POCKI_TWO_PI + pocki_sinf(p1 * POCKI_TWO_PI) * 2.1f * ride_e1);
                float bp = 0.0f, hp = 0.0f;
                pocki_svf_step(&v->filter_l, nz, NULL, &bp, &hp);
                float wash = (bp * 0.6f + hp * 0.4f) * pocki_sinf(p2 * POCKI_TWO_PI) * ride_e2 * 0.65f;
                float s = pocki_tanhf((bell * 0.55f * dec + wash) * 1.1f) * 0.78f;
                sl = s; sr_ = s * 0.95f;
            } else { /* cym_crash (20): explosive bright crash sizzle */
                p0 += i0; if (p0 >= 1.0f) p0 -= 1.0f;
                p1 += i1; if (p1 >= 1.0f) p1 -= 1.0f;
                float hp = 0.0f;
                pocki_svf_step(&v->filter_l, nz, NULL, NULL, &hp);
                float metal = pocki_sinf(p0 * POCKI_TWO_PI + pocki_sinf(p1 * POCKI_TWO_PI) * 3.0f) * 0.42f;
                float s = pocki_clampf((hp * 0.86f + metal) * dec * 0.88f, -0.92f, 0.92f);
                sl = s; sr_ = s;
            }
            bl[n] += sl  * fade * vel_l;
            br[n] += sr_ * fade * vel_r;
        }
        if (idx == 13u || idx == 15u) {
            for (int k = 0; k < 6; k++) v->phase[k] = h_ph[k];
        } else {
            v->phase[0] = p0; v->phase[1] = p1; v->phase[2] = p2;
        }
        v->drum_age = t;
        return;
    }

    /* ------------------------------------------------------------------
     * Category 3: Clap, Snap, Shaker, Wood, Tom, Conga, Cowbell, Agogo, Zap
     * ------------------------------------------------------------------ */
    const float ps = v->drum_f0;
    float e_a = 0.0f, m_a = 1.0f, e_b = 0.0f, m_b = 1.0f;
    float e_c = 0.0f, m_c = 1.0f, e_d = 0.0f, m_d = 1.0f;
    float c_i0 = 0.0f, c_i1 = 0.0f;
    if (idx == 24u) {
        e_a = pocki_expf(-t * 55.0f); m_a = pocki_expf(-dt * 55.0f);
    } else if (idx == 25u) {
        e_a = pocki_expf(-t * 70.0f);  m_a = pocki_expf(-dt * 70.0f);
        e_b = pocki_expf(-t * 100.0f); m_b = pocki_expf(-dt * 100.0f);
    } else if (idx == 27u) {
        e_a = pocki_expf(-t * 85.0f); m_a = pocki_expf(-dt * 85.0f);
        e_b = pocki_expf(-t * 46.0f); m_b = pocki_expf(-dt * 46.0f);
    } else if (idx == 30u) {
        e_a = pocki_expf(-t * v->drum_sweep_k); m_a = pocki_expf(-dt * v->drum_sweep_k);
        e_b = pocki_expf(-t * 28.0f);           m_b = pocki_expf(-dt * 28.0f);
        e_c = pocki_expf(-t * v->drum_decay_k); m_c = pocki_expf(-dt * v->drum_decay_k);
        e_d = pocki_expf(-t * 160.0f);          m_d = pocki_expf(-dt * 160.0f);
    } else if (idx == 31u) {
        e_a = pocki_expf(-t * v->drum_sweep_k); m_a = pocki_expf(-dt * v->drum_sweep_k);
        e_b = pocki_expf(-t * 35.0f);           m_b = pocki_expf(-dt * 35.0f);
        e_c = pocki_expf(-t * v->drum_decay_k); m_c = pocki_expf(-dt * v->drum_decay_k);
        e_d = pocki_expf(-t * 115.0f);          m_d = pocki_expf(-dt * 115.0f);
    } else if (idx == 36u) {
        c_i0 = pocki_clampf(540.0f * ps * dt, 0.0005f, 0.45f);
        c_i1 = pocki_clampf(800.0f * ps * dt, 0.0005f, 0.45f);
        e_a = pocki_expf(-t * 36.0f); m_a = pocki_expf(-dt * 36.0f);
        e_b = pocki_expf(-t * 11.0f); m_b = pocki_expf(-dt * 11.0f);
    } else if (idx == 37u) {
        c_i0 = pocki_clampf(680.0f * ps * dt, 0.0005f, 0.45f);
        c_i1 = pocki_clampf(680.0f * 2.72f * ps * dt, 0.0005f, 0.45f);
        e_a = pocki_expf(-t * 22.0f); m_a = pocki_expf(-dt * 22.0f);
        e_b = pocki_expf(-t * 15.0f); m_b = pocki_expf(-dt * 15.0f);
    } else if (idx != 26u) {
        e_a = pocki_expf(-t * v->drum_sweep_k); m_a = pocki_expf(-dt * v->drum_sweep_k);
        e_b = pocki_expf(-t * v->drum_decay_k); m_b = pocki_expf(-dt * v->drum_decay_k);
    }
    const float inv_dur = (dur > 1e-6f) ? (1.0f / dur) : 1.0f;

    for (uint32_t n = 0; n < frames; n++) {
        t += dt;
        if (t >= dur) { v->kind = VOICE_OFF; break; }
        e_a *= m_a; e_b *= m_b; e_c *= m_c; e_d *= m_d;
        float fade = (dur - t < 0.010f) ? ((dur - t) * (1.0f / 0.010f)) : 1.0f;
        float sl = 0.0f, sr_ = 0.0f;

        if (idx == 24u) { /* clap_studio: 3 micro-bursts + stereo tail + wood knock */
            float nzl = pocki_noise(&eng->rng), nzr = pocki_noise(&eng->rng);
            float bpl = 0.0f, hpl = 0.0f, bpr = 0.0f, hpr = 0.0f;
            pocki_svf_step(&v->filter_l, nzl, NULL, &bpl, &hpl);
            pocki_svf_step(&v->filter_r, nzr, NULL, &bpr, &hpr);
            float env = 0.0f;
            if (t < 0.008f)                     env = pocki_expf(-t * 120.0f);
            else if (t >= 0.011f && t < 0.019f) env = pocki_expf(-(t - 0.011f) * 120.0f);
            else if (t >= 0.022f && t < 0.030f) env = pocki_expf(-(t - 0.022f) * 100.0f);
            else if (t >= 0.030f)               env = 0.58f * pocki_expf(-(t - 0.030f) * 16.0f);
            float wood = pocki_sinf(t * (POCKI_TWO_PI * 820.0f * ps)) * e_a * 0.28f;
            sl  = pocki_tanhf(((bpl * 1.65f + hpl * 0.55f) * env + wood) * 1.45f) * 0.92f;
            sr_ = pocki_tanhf(((bpr * 1.65f + hpr * 0.55f) * env + wood) * 1.45f) * 0.92f;
        } else if (idx == 25u) { /* perc_snap: crisp resonant pop + bright snap transient */
            float f = pocki_maxf(300.0f, (1950.0f - t * 9000.0f) * ps);
            v->phase[0] += pocki_clampf(f * dt, 0.0005f, 0.45f); if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            float pop = pocki_sinf(v->phase[0] * POCKI_TWO_PI) * e_a * 0.92f;
            float bp = 0.0f; pocki_svf_step(&v->filter_l, pocki_noise(&eng->rng), NULL, &bp, NULL);
            float clk = bp * e_b * 1.15f;
            sl = sr_ = pocki_tanhf((pop + clk) * 1.65f) * 0.94f;
        } else if (idx == 26u) { /* perc_shaker */
            float hp = 0.0f; pocki_svf_step(&v->filter_l, pocki_noise(&eng->rng), NULL, NULL, &hp);
            float u = pocki_sinf(pocki_clampf(t * inv_dur, 0.0f, 1.0f) * POCKI_PI);
            float env = u * u * 1.25f;
            sl = sr_ = pocki_clampf(hp * env * 0.88f, -0.92f, 0.92f);
        } else if (idx == 27u) { /* perc_wood */
            float w1 = pocki_sinf(t * (POCKI_TWO_PI * 840.0f * ps));
            float w2 = pocki_sinf(t * (POCKI_TWO_PI * 1380.0f * ps)) * e_a;
            float clk = (t < 0.002f) ? pocki_noise(&eng->rng) * 0.55f : 0.0f;
            float s = pocki_tanhf((w1 * 0.75f + w2 * 0.55f + clk) * e_b * 1.50f) * 0.86f;
            if (v->drum_tone < 0.80f) {
                float lp = 0.0f;
                pocki_svf_step(&v->filter_l, s, &lp, NULL, NULL);
                s = lp;
            }
            sl = sr_ = s;
        } else if (idx == 30u) { /* perc_tom (crisp FM synth tom) */
            float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * e_a;
            v->phase[0] += pocki_clampf(f * dt, 0.0001f, 0.45f); if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            float mod = pocki_sinf(v->phase[0] * (POCKI_TWO_PI * 2.4f)) * 1.35f * e_b;
            float body = pocki_sinf(v->phase[0] * POCKI_TWO_PI + mod) * e_c;
            float stick = pocki_noise(&eng->rng) * e_d * 0.28f;
            sl = sr_ = pocki_tanhf((body + stick) * 1.35f) * 0.88f;
        } else if (idx == 31u) { /* perc_conga */
            float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * e_a;
            v->phase[0] += pocki_clampf(f * dt, 0.0001f, 0.45f); if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            float body = (pocki_sinf(v->phase[0] * POCKI_TWO_PI)
                        + 0.35f * pocki_sinf(v->phase[0] * (POCKI_TWO_PI * 2.0f)) * e_b) * e_c;
            float slap = pocki_noise(&eng->rng) * e_d * 0.52f;
            sl = sr_ = pocki_tanhf((body + slap) * 1.52f) * 0.94f;
        } else if (idx == 36u) { /* perc_cowbell: classic 808 dual square 540 + 800 Hz */
            v->phase[0] += c_i0; if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            v->phase[1] += c_i1; if (v->phase[1] >= 1.0f) v->phase[1] -= 1.0f;
            float sq1 = ((v->phase[0] < 0.5f) ? 1.0f : -1.0f) + pocki_polyblep(v->phase[0], c_i0);
            float sq2 = ((v->phase[1] < 0.5f) ? 1.0f : -1.0f) + pocki_polyblep(v->phase[1], c_i1);
            float bp = 0.0f; pocki_svf_step(&v->filter_l, (sq1 + sq2) * 0.5f, NULL, &bp, NULL);
            float ring = bp * 0.85f + pocki_sinf(v->phase[0] * POCKI_TWO_PI) * 0.40f;
            float env = 0.65f * e_a + 0.35f * e_b;
            sl = sr_ = pocki_tanhf(ring * env * 1.25f) * 0.80f;
        } else if (idx == 37u) { /* perc_agogo: bright Latin FM bell */
            v->phase[0] += c_i0; if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            v->phase[1] += c_i1; if (v->phase[1] >= 1.0f) v->phase[1] -= 1.0f;
            float mod = pocki_sinf(v->phase[1] * POCKI_TWO_PI) * 1.8f * e_a;
            float s = pocki_sinf(v->phase[0] * POCKI_TWO_PI + mod) * e_b;
            sl = sr_ = pocki_tanhf(s * 1.30f) * 0.82f;
        } else { /* fx_zap (38) */
            float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * e_a;
            v->phase[0] += pocki_clampf(f * dt, 0.0002f, 0.45f); if (v->phase[0] >= 1.0f) v->phase[0] -= 1.0f;
            float s = pocki_sinf(v->phase[0] * POCKI_TWO_PI + pocki_sinf(v->phase[0] * (POCKI_TWO_PI * 2.0f)) * 0.6f)
                    * e_b;
            sl = sr_ = pocki_tanhf(s * 1.35f) * 0.84f;
        }

        bl[n] += sl  * fade * vel_l;
        br[n] += sr_ * fade * vel_r;
    }
    v->drum_age = t;
}
