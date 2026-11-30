/*
 * native/src/voice_formant.c — Parallel Formant Filter & Additive Drawbar Voice (Phase N3)
 *
 * Implements 8 patches:
 *   FORMANT_MODE_VOWEL:    bass_neuro (FM growl + yoi), pad_choir (ooh->ah),
 *                          pad_vox (breathy oh->ah), odd_throat (8th->12th overtone),
 *                          odd_talk (auto oo->ah wah)
 *   FORMANT_MODE_ADDITIVE: pluck_stab (90s rave organ), odd_shepard (octaves),
 *                          odd_just (pure 4:5:6:7 barbershop chord)
 */

#include "pocki_internal.h"

void pocki_formant_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng) {
    PockiFormantPreset p;
    pocki_get_formant_preset(c->idx, &p);

    v->topo = TOPO_FORMANT;
    pocki_voice_init_common(v, c, rng,
                            p.amp_atk, p.amp_dec, p.amp_sus, p.amp_rel,
                            p.one_shot, 0.0f, 0.04f);

    v->osc_mode     = p.fmt_mode;
    v->mode_b       = p.exc_type;
    v->sub_mix      = p.sub_mix;
    v->detune_cents = p.detune_cents;
    v->stereo_width = p.stereo_width;
    v->drive        = p.drive;
    v->out_gain     = p.out_gain;

    v->fparam[0]  = p.f1_dark;   v->fparam[1]  = p.f2_dark;   v->fparam[2]  = p.f3_dark;
    v->fparam[3]  = p.f1_bright; v->fparam[4]  = p.f2_bright; v->fparam[5]  = p.f3_bright;
    v->fparam[6]  = p.q1;        v->fparam[7]  = p.q2;        v->fparam[8]  = p.q3;
    v->fparam[9]  = p.env_open_rate;
    v->fparam[10] = p.breath_mix;

    for (int k = 0; k < 8; k++) {
        v->phase[k] = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
    }

    pocki_svf_init(&v->filter_l, p.f1_dark > 80.0f ? p.f1_dark : 500.0f, p.q1 > 0.5f ? p.q1 : 4.0f, sr);
    pocki_svf_init(&v->filter_r, p.f2_dark > 80.0f ? p.f2_dark : 1000.0f, p.q2 > 0.5f ? p.q2 : 5.0f, sr);
    pocki_svf_init(&v->filter_c, p.f3_dark > 80.0f ? p.f3_dark : 2500.0f, p.q3 > 0.5f ? p.q3 : 4.0f, sr);
}

void pocki_formant_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                                float sr, float dt, float fx_half_semis, uint32_t *rng) {
    const float span_dt = (float)frames * dt;
    float wob_mod = 0.0f;
    float freq = pocki_voice_ctrl_freq(v, span_dt, fx_half_semis, &wob_mod);

    const float bright = pocki_clampf(v->bright_now + wob_mod * 0.90f, 0.0f, 1.0f);
    const float gain_l = v->vel * v->out_gain * v->pan_l;
    const float gain_r = v->vel * v->out_gain * v->pan_r;
    const float sw = v->stereo_width;
    const float drive = v->drive;
    const float atk_step = (v->attack_sec > 0.001f) ? (dt / v->attack_sec) : 1.0f;
    const float dec_coef = (v->decay_sec > 0.005f) ? (1.0f - pocki_expf(-dt / v->decay_sec)) : 0.0f;
    const float rel_step = dt / pocki_maxf(v->release_sec, 0.005f);
    const float sus = v->sustain_lvl;
    const float rel_from = v->release_from;
    const uint8_t one_shot = v->one_shot;

    float env = v->env;
    float age = v->age;
    uint8_t stage = v->env_stage;

    if (v->osc_mode == FORMANT_MODE_VOWEL) {
        /* Compute formant frequencies for this span */
        float morph = bright;
        if (v->fparam[9] > 0.1f) {
            /* odd_talk automatic "oo" -> "ah" sweep (opens cleanly to full "ah") */
            float open = 1.0f - pocki_expf(-age * v->fparam[9]);
            morph = pocki_clampf(open * (0.82f + 0.18f * bright), 0.0f, 1.0f);
        }

        float f1, f2, f3;
        if (v->mode_b == 2u) {
            /* odd_throat: razor-narrow whistling overtone tracking 8th -> 12th harmonic */
            f1 = pocki_clampf(freq * (8.0f + 4.0f * morph), 250.0f, 12000.0f);
            f2 = pocki_clampf(freq * 2.0f, 120.0f, 4000.0f);
            f3 = pocki_clampf(freq * 4.0f, 200.0f, 6000.0f);
        } else {
            f1 = v->fparam[0] + (v->fparam[3] - v->fparam[0]) * morph;
            f2 = v->fparam[1] + (v->fparam[4] - v->fparam[1]) * morph;
            f3 = v->fparam[2] + (v->fparam[5] - v->fparam[2]) * morph;
        }
        pocki_svf_set(&v->filter_l, pocki_clampf(f1, 100.0f, 14000.0f), v->fparam[6], sr);
        pocki_svf_set(&v->filter_r, pocki_clampf(f2, 140.0f, 15000.0f), v->fparam[7], sr);
        pocki_svf_set(&v->filter_c, pocki_clampf(f3, 250.0f, 16000.0f), v->fparam[8], sr);

        const float det = pocki_exp2f((v->detune_cents * (1.0f + 0.45f * v->move)) * (1.0f / 1200.0f));
        const float inc    = pocki_clampf(freq * dt, 0.0001f, 0.45f);
        const float inc_lo = pocki_clampf(inc / det, 0.0001f, 0.45f);
        const float inc_hi = pocki_clampf(inc * det, 0.0001f, 0.45f);
        const float sub_inc = inc * 0.5f;
        const float mod_inc = pocki_clampf(inc * 3.0f, 0.0001f, 0.45f);
        const float breath_mix = v->fparam[10] * (0.25f + 0.75f * morph);
        const float sub_mix = v->sub_mix;
        const uint8_t exc = v->mode_b;

        float p0 = v->phase[0], p1 = v->phase[1], pm = v->phase[2], psub = v->sub_phase;
        const float fm_idx = 0.85f + 2.35f * morph;

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (dec_coef > 0.0f && env > sus) env += (sus - env) * dec_coef;
            } else {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            }

            p0 += inc_lo; if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_hi; if (p1 >= 1.0f) p1 -= 1.0f;

            float s0, s1;
            if (exc == 1u) {
                /* bass_neuro: FM growl excitation */
                pm += mod_inc; if (pm >= 1.0f) pm -= 1.0f;
                float m = pocki_sinf(pm * POCKI_TWO_PI) * fm_idx;
                s0 = pocki_sinf(p0 * POCKI_TWO_PI + m + pocki_sinf(p0 * POCKI_TWO_PI) * 1.1f);
                s1 = pocki_sinf(p1 * POCKI_TWO_PI + m + pocki_sinf(p1 * POCKI_TWO_PI) * 1.1f);
            } else {
                s0 = (2.0f * p0 - 1.0f) - pocki_polyblep(p0, inc_lo);
                s1 = (2.0f * p1 - 1.0f) - pocki_polyblep(p1, inc_hi);
            }

            float src_m = (s0 + s1) * 0.5f;
            float src_s = (s0 - s1) * 0.5f * sw;
            if (v->patch_idx == 16u) {
                /* pad_choir: velvety glottal warmth (soften raw saw buzz with pure fundamental) */
                float glot = pocki_sinf(p0 * POCKI_TWO_PI) * 0.50f + pocki_sinf(p1 * POCKI_TWO_PI) * 0.50f;
                src_m = src_m * (0.48f + 0.32f * morph) + glot * (0.55f - 0.25f * morph);
            }
            if (breath_mix > 0.001f) {
                src_m += pocki_noise(rng) * breath_mix;
            }

            float b1 = 0.0f, b2 = 0.0f, b3 = 0.0f, lp1 = 0.0f;
            pocki_svf_step(&v->filter_l, src_m, &lp1, &b1, NULL);
            pocki_svf_step(&v->filter_r, src_m, NULL, &b2, NULL);
            pocki_svf_step(&v->filter_c, src_m, NULL, &b3, NULL);

            float body_l, body_r;
            if (exc == 2u) {
                /* odd_throat: warm low drone + whistling narrow overtone b1 */
                float drone = lp1 * 0.55f + b2 * 0.45f;
                float whistle = b1 * 2.2f;
                body_l = drone + whistle + src_s * 0.25f;
                body_r = drone + whistle - src_s * 0.25f;
            } else if (exc == 1u) {
                /* bass_neuro: FM growl + stereo formant split */
                float fmt_sum = b1 * 1.35f + b2 * 1.15f + b3 * 0.55f + lp1 * 0.22f;
                float fmt_side = (b1 - b2) * 0.22f * sw + src_s * 0.35f;
                body_l = fmt_sum + fmt_side;
                body_r = fmt_sum - fmt_side;
            } else {
                /* Vocal formant patches (pad_choir, pad_vox, odd_talk): NO raw unfiltered saw bleed! */
                float fmt_sum = b1 * 1.45f + b2 * 1.25f + b3 * 0.50f + lp1 * (v->patch_idx == 16u ? 0.36f : 0.14f);
                float fmt_side = (b1 - b2) * 0.32f * sw;
                body_l = fmt_sum + fmt_side;
                body_r = fmt_sum - fmt_side;
            }

            if (sub_mix > 0.001f) {
                psub += sub_inc; if (psub >= 1.0f) psub -= 1.0f;
                float sub = pocki_sinf(psub * POCKI_TWO_PI) * sub_mix;
                body_l += sub;
                body_r += sub;
            }

            if (drive > 1.05f) {
                body_l = pocki_tanhf(body_l * drive);
                body_r = pocki_tanhf(body_r * drive);
            }

            bl[n] += body_l * env * gain_l;
            br[n] += body_r * env * gain_r;
        }
        v->phase[0] = p0; v->phase[1] = p1; v->phase[2] = pm; v->sub_phase = psub;

    } else {
        /* FORMANT_MODE_ADDITIVE: pluck_stab (25), odd_shepard (27), odd_just (28) */
        const uint16_t pid = v->patch_idx;
        float ratios[8];
        float amps[8];
        int count = 0;

        if (pid == 25u) {
            /* pluck_stab: 90s rave organ drawbars {0.5, 1, 2, 3, 4, 6, 8} */
            static const float r_stab[7] = { 0.5f, 1.0f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f };
            static const float a_stab[7] = { 0.35f, 0.90f, 0.58f, 0.38f, 0.30f, 0.16f, 0.12f };
            count = 7;
            for (int k = 0; k < 7; k++) {
                ratios[k] = r_stab[k];
                amps[k] = a_stab[k] * ((k >= 3) ? (0.65f + 0.70f * bright) : 1.0f);
            }
        } else if (pid == 27u) {
            /* odd_shepard: balanced 6-octave Shepard blend matching v1 (never hollow or piercing) */
            static const float r_shep[6] = { 0.5f, 1.0f, 2.0f, 4.0f, 8.0f, 16.0f };
            static const float d_shep[6] = { 0.34f, 0.50f, 0.36f, 0.16f, 0.04f, 0.00f };
            static const float b_shep[6] = { 0.00f, 0.00f, 0.10f, 0.38f, 0.38f, 0.20f };
            count = 6;
            for (int k = 0; k < 6; k++) {
                ratios[k] = r_shep[k];
                amps[k] = d_shep[k] * (1.0f - 0.20f * bright) + b_shep[k] * bright;
            }
        } else {
            /* odd_just (28): pure-tuned 4:5:6:7 barbershop chord + bright 7th */
            static const float r_just[8] = { 1.0f, 1.25f, 1.50f, 1.75f, 2.0f, 2.50f, 3.0f, 3.50f };
            float a_just[8] = {
                0.50f, 0.34f, 0.34f, 0.14f + 0.44f * bright,
                0.12f, 0.16f * bright, 0.16f * bright, 0.14f * bright
            };
            count = 8;
            for (int k = 0; k < 8; k++) { ratios[k] = r_just[k]; amps[k] = a_just[k]; }
        }

        float inc_k[8];
        for (int k = 0; k < count; k++) {
            float f = freq * ratios[k];
            inc_k[k] = (f < sr * 0.44f) ? (f * dt) : 0.0f;
        }
        const float det_inc = pocki_clampf(freq * pocki_exp2f(v->detune_cents * (1.0f / 1200.0f)) * dt, 0.0001f, 0.45f);
        float p_det = v->sub_phase;

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (one_shot) {
                    if (pid == 25u) {
                        /* pluck_stab: punchy 90s rave stab dual decay matching v1 */
                        env = 0.55f * pocki_expf(-age * 9.0f) + 0.45f * pocki_expf(-age * 3.2f);
                        if (age >= 0.85f || env <= 0.0005f) { env = 0.0f; v->kind = VOICE_OFF; break; }
                    } else {
                        env -= env * (dt / pocki_maxf(v->decay_sec, 0.05f));
                        if (env <= 0.0003f) { env = 0.0f; v->kind = VOICE_OFF; break; }
                    }
                } else if (dec_coef > 0.0f && env > sus) {
                    env += (sus - env) * dec_coef;
                }
            } else {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            }

            float sl = 0.0f, sr_ = 0.0f;
            if (pid == 25u) {
                p_det += det_inc; if (p_det >= 1.0f) p_det -= 1.0f;
            }
            for (int k = 0; k < count; k++) {
                if (inc_k[k] <= 0.0f) continue;
                v->phase[k] += inc_k[k];
                if (v->phase[k] >= 1.0f) v->phase[k] -= 1.0f;
                float s = pocki_sinf(v->phase[k] * POCKI_TWO_PI) * amps[k];
                if (pid == 25u) {
                    /* Detuned drawbar pair (1.0035x) on every harmonic for thick 90s organ chorus */
                    float s_det = pocki_sinf(p_det * ratios[k] * POCKI_TWO_PI) * amps[k] * 0.55f;
                    sl  += s + s_det * (1.0f + sw * 0.4f);
                    sr_ += s + s_det * (1.0f - sw * 0.4f);
                } else {
                    float pan = (k & 1) ? sw * 0.28f : -sw * 0.28f;
                    sl  += s * (1.0f + pan);
                    sr_ += s * (1.0f - pan);
                }
            }

            /* Organ stab crisp key click */
            if (pid == 25u) {
                if (age < 0.018f) {
                    float clk = pocki_sinf(age * (POCKI_TWO_PI * 3100.0f)) * 0.38f * pocki_expf(-age * 280.0f);
                    sl += clk; sr_ += clk;
                }
                sl *= 0.36f; sr_ *= 0.36f;
            } else {
                sl *= 0.56f; sr_ *= 0.56f;
            }

            if (drive > 1.05f) {
                sl  = pocki_tanhf(sl  * drive);
                sr_ = pocki_tanhf(sr_ * drive);
            }

            bl[n] += sl  * env * gain_l;
            br[n] += sr_ * env * gain_r;
        }
        v->sub_phase = p_det;
    }

    v->env = env;
    v->age = age;
    v->env_stage = stage;
}
