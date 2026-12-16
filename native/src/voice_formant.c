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
    if (c->idx == 37u) {
        pocki_svf_init(&v->filter_c, 4400.0f, 1.1f, sr);
    } else {
        pocki_svf_init(&v->filter_c, p.f3_dark > 80.0f ? p.f3_dark : 2500.0f, p.q3 > 0.5f ? p.q3 : 4.0f, sr);
    }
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
        const int is_choir = (v->patch_idx == 16u);
        const int use_sub  = (sub_mix > 0.001f);

        /* Span-start complex phasors eliminate redundant per-sample sinf calls
         * for bass_neuro (mod + self-fb + sub) and pad_choir (glottal sine). */
        float re_m = 1.0f, im_m = 0.0f, dr_m = 1.0f, di_m = 0.0f;
        float re_0 = 1.0f, im_0 = 0.0f, dr_0 = 1.0f, di_0 = 0.0f;
        float re_1 = 1.0f, im_1 = 0.0f, dr_1 = 1.0f, di_1 = 0.0f;
        float re_sub = 1.0f, im_sub = 0.0f, dr_sub = 1.0f, di_sub = 0.0f;
        if (exc == 1u) {
            float wm = pm * POCKI_TWO_PI, dwm = mod_inc * POCKI_TWO_PI;
            re_m = pocki_cosf(wm); im_m = pocki_sinf(wm);
            dr_m = pocki_cosf(dwm); di_m = pocki_sinf(dwm);
        }
        if (exc == 1u || is_choir) {
            float w0 = p0 * POCKI_TWO_PI, dw0 = inc_lo * POCKI_TWO_PI;
            float w1 = p1 * POCKI_TWO_PI, dw1 = inc_hi * POCKI_TWO_PI;
            re_0 = pocki_cosf(w0); im_0 = pocki_sinf(w0);
            dr_0 = pocki_cosf(dw0); di_0 = pocki_sinf(dw0);
            re_1 = pocki_cosf(w1); im_1 = pocki_sinf(w1);
            dr_1 = pocki_cosf(dw1); di_1 = pocki_sinf(dw1);
        }
        if (use_sub) {
            float ws = psub * POCKI_TWO_PI, dws = sub_inc * POCKI_TWO_PI;
            re_sub = pocki_cosf(ws); im_sub = pocki_sinf(ws);
            dr_sub = pocki_cosf(dws); di_sub = pocki_sinf(dws);
        }

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (dec_coef > 0.0f && env > sus) env += (sus - env) * dec_coef;
                else if (env < sus) env = pocki_minf(sus, env + dt * 125.0f);
            } else {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            }

            p0 += inc_lo; if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_hi; if (p1 >= 1.0f) p1 -= 1.0f;

            float s0, s1;
            if (exc == 1u) {
                /* bass_neuro: FM growl excitation (phasors replace 3 of 5 sinf calls) */
                pm += mod_inc; if (pm >= 1.0f) pm -= 1.0f;
                float nrm = re_m * dr_m - im_m * di_m; im_m = re_m * di_m + im_m * dr_m; re_m = nrm;
                float nr0 = re_0 * dr_0 - im_0 * di_0; im_0 = re_0 * di_0 + im_0 * dr_0; re_0 = nr0;
                float nr1 = re_1 * dr_1 - im_1 * di_1; im_1 = re_1 * di_1 + im_1 * dr_1; re_1 = nr1;
                float m = im_m * fm_idx;
                s0 = pocki_sinf(p0 * POCKI_TWO_PI + m + im_0 * 1.1f);
                s1 = pocki_sinf(p1 * POCKI_TWO_PI + m + im_1 * 1.1f);
            } else {
                s0 = (2.0f * p0 - 1.0f) - pocki_polyblep(p0, inc_lo);
                s1 = (2.0f * p1 - 1.0f) - pocki_polyblep(p1, inc_hi);
            }

            float src_m = (s0 + s1) * 0.5f;
            float src_s = (s0 - s1) * 0.5f * sw;
            if (is_choir) {
                /* pad_choir: velvety glottal warmth (soften raw saw buzz with pure fundamental) */
                float nr0 = re_0 * dr_0 - im_0 * di_0; im_0 = re_0 * di_0 + im_0 * dr_0; re_0 = nr0;
                float nr1 = re_1 * dr_1 - im_1 * di_1; im_1 = re_1 * di_1 + im_1 * dr_1; re_1 = nr1;
                float glot = (im_0 + im_1) * 0.50f;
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
                float fmt_sum = b1 * 1.45f + b2 * 1.25f + b3 * 0.50f + lp1 * (is_choir ? 0.36f : 0.14f);
                float fmt_side = (b1 - b2) * 0.32f * sw;
                body_l = fmt_sum + fmt_side;
                body_r = fmt_sum - fmt_side;
            }

            if (use_sub) {
                psub += sub_inc; if (psub >= 1.0f) psub -= 1.0f;
                float nrs = re_sub * dr_sub - im_sub * di_sub;
                im_sub = re_sub * di_sub + im_sub * dr_sub;
                re_sub = nrs;
                float sub = im_sub * sub_mix;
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
        } else if (pid == 37u) {
            /* pad_shimmer: crystalline ambient pad with swelling +12/+19/+24/+31st octave shimmer */
            static const float r_shim[7] = { 0.5f, 1.0f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f };
            float bloom = pocki_minf(1.0f, age * 0.90f);
            float a_shim[7] = {
                0.20f, 0.42f,
                0.24f + 0.34f * bloom * (0.45f + 0.55f * bright),
                0.10f + 0.24f * bloom * (0.35f + 0.65f * bright),
                0.12f + 0.36f * bloom * (0.30f + 0.70f * bright),
                0.06f + 0.22f * bloom * bright,
                0.04f + 0.24f * bloom * bright
            };
            count = 7;
            for (int k = 0; k < 7; k++) { ratios[k] = r_shim[k]; amps[k] = a_shim[k]; }
        } else if (pid == 41u) {
            /* lead_organ: sustaining Hammond B3 drawbars {0.5, 1, 1.5, 2, 3, 4, 6, 8} */
            static const float r_org[8] = { 0.5f, 1.0f, 1.5f, 2.0f, 3.0f, 4.0f, 6.0f, 8.0f };
            static const float a_org[8] = { 0.42f, 0.62f, 0.38f, 0.44f, 0.24f, 0.26f, 0.14f, 0.14f };
            count = 8;
            for (int k = 0; k < 8; k++) {
                ratios[k] = r_org[k];
                amps[k] = a_org[k] * ((k >= 4) ? (0.35f + 0.95f * bright) : 1.0f);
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
        float re_k[8], im_k[8], dr_k[8], di_k[8];
        float re_dk[8], im_dk[8], dr_dk[8], di_dk[8];
        float pan_l_k[8], pan_r_k[8];
        const int use_det = (pid == 25u || pid == 37u);
        const float det_inc = pocki_clampf(freq * pocki_exp2f((v->detune_cents * (1.0f + 0.45f * v->move)) * (1.0f / 1200.0f)) * dt, 0.0001f, 0.45f);
        float p_det = v->sub_phase;
        int active_k = 0;
        int map_k[8];

        for (int k = 0; k < count; k++) {
            float f = freq * ratios[k];
            if (f < sr * 0.44f && amps[k] > 1e-5f) {
                float ik = f * dt;
                float w  = v->phase[k] * POCKI_TWO_PI;
                float dw = ik * POCKI_TWO_PI;
                inc_k[active_k] = ik;
                re_k[active_k]  = pocki_cosf(w) * amps[k];
                im_k[active_k]  = pocki_sinf(w) * amps[k];
                dr_k[active_k]  = pocki_cosf(dw);
                di_k[active_k]  = pocki_sinf(dw);
                float pan = (k & 1) ? sw * 0.28f : -sw * 0.28f;
                pan_l_k[active_k] = 1.0f + pan;
                pan_r_k[active_k] = 1.0f - pan;
                if (use_det) {
                    float wd  = p_det * ratios[k] * POCKI_TWO_PI;
                    float dwd = det_inc * ratios[k] * POCKI_TWO_PI;
                    float ad  = amps[k] * ((pid == 37u) ? 0.65f : 0.55f);
                    re_dk[active_k] = pocki_cosf(wd) * ad;
                    im_dk[active_k] = pocki_sinf(wd) * ad;
                    dr_dk[active_k] = pocki_cosf(dwd);
                    di_dk[active_k] = pocki_sinf(dwd);
                }
                map_k[active_k] = k;
                active_k++;
            }
        }

        /* Multiplicative dual-decay registers for pluck_stab (0 expf per sample) */
        float stab_e1 = (pid == 25u) ? (0.55f * pocki_expf(-age * 9.0f)) : 0.0f;
        float stab_e2 = (pid == 25u) ? (0.45f * pocki_expf(-age * 3.2f)) : 0.0f;
        const float stab_m1 = (pid == 25u) ? pocki_expf(-dt * 9.0f) : 1.0f;
        const float stab_m2 = (pid == 25u) ? pocki_expf(-dt * 3.2f) : 1.0f;
        const float sw_l_stab = 1.0f + sw * 0.4f;
        const float sw_r_stab = 1.0f - sw * 0.4f;
        float rot_re = 1.0f, rot_im = 0.0f, rot_dr = 1.0f, rot_di = 0.0f;
        float rot_inc = 0.0f;
        if (pid == 41u) {
            rot_inc = (1.4f + 4.8f * v->move) * dt;
            float rw = v->fparam[11] * POCKI_TWO_PI;
            float rdw = rot_inc * POCKI_TWO_PI;
            rot_re = pocki_cosf(rw); rot_im = pocki_sinf(rw);
            rot_dr = pocki_cosf(rdw); rot_di = pocki_sinf(rdw);
        }
        uint32_t rendered_n = 0u;

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (pid == 25u) {
                stab_e1 *= stab_m1;
                stab_e2 *= stab_m2;
            }
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (one_shot) {
                    if (pid == 25u) {
                        env = stab_e1 + stab_e2;
                        if (age >= 0.85f || env <= 0.0005f) { env = 0.0f; v->kind = VOICE_OFF; break; }
                    } else {
                        env -= env * (dt / pocki_maxf(v->decay_sec, 0.05f));
                        if (env <= 0.0003f) { env = 0.0f; v->kind = VOICE_OFF; break; }
                    }
                } else if (dec_coef > 0.0f && env > sus) {
                    env += (sus - env) * dec_coef;
                } else if (env < sus) {
                    env = pocki_minf(sus, env + dt * 125.0f);
                }
            } else {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            }

            float sl = 0.0f, sr_ = 0.0f;
            if (use_det) {
                for (int k = 0; k < active_k; k++) {
                    float nr = re_k[k] * dr_k[k] - im_k[k] * di_k[k];
                    im_k[k]  = re_k[k] * di_k[k] + im_k[k] * dr_k[k];
                    re_k[k]  = nr;
                    float nrd = re_dk[k] * dr_dk[k] - im_dk[k] * di_dk[k];
                    im_dk[k]  = re_dk[k] * di_dk[k] + im_dk[k] * dr_dk[k];
                    re_dk[k]  = nrd;
                    if (pid == 37u) {
                        /* pad_shimmer: wide stereo detuned octave halo */
                        float sp = (k & 1) ? (1.0f + sw * 0.45f) : (1.0f - sw * 0.45f);
                        float sp2 = 2.0f - sp;
                        sl  += im_k[k] * sp  + im_dk[k] * sp2;
                        sr_ += im_k[k] * sp2 + im_dk[k] * sp;
                    } else {
                        sl  += im_k[k] + im_dk[k] * sw_l_stab;
                        sr_ += im_k[k] + im_dk[k] * sw_r_stab;
                    }
                }
                if (pid == 25u) {
                    if (age < 0.018f) {
                        float clk = pocki_sinf(age * (POCKI_TWO_PI * 3100.0f)) * 0.38f * pocki_expf(-age * 280.0f);
                        sl += clk; sr_ += clk;
                    }
                    sl *= 0.36f; sr_ *= 0.36f;
                } else {
                    /* pad_shimmer: airy crystalline halo sparkle */
                    float air_lvl = v->fparam[10] * (0.20f + 0.80f * bright);
                    if (air_lvl > 0.001f) {
                        float bp = 0.0f, hp = 0.0f;
                        pocki_svf_step(&v->filter_c, pocki_noise(rng), NULL, &bp, &hp);
                        float halo = (bp * 0.65f + hp * 0.45f) * air_lvl;
                        sl  += halo;
                        sr_ -= halo * 0.85f;
                    }
                    sl *= 0.34f; sr_ *= 0.34f;
                }
            } else {
                for (int k = 0; k < active_k; k++) {
                    float nr = re_k[k] * dr_k[k] - im_k[k] * di_k[k];
                    im_k[k]  = re_k[k] * di_k[k] + im_k[k] * dr_k[k];
                    re_k[k]  = nr;
                    sl  += im_k[k] * pan_l_k[k];
                    sr_ += im_k[k] * pan_r_k[k];
                }
                if (pid == 41u) {
                    /* Hammond B3 Leslie rotary stereo swirl (phase-continuous across v->move) */
                    float nrr = rot_re * rot_dr - rot_im * rot_di;
                    rot_im = rot_re * rot_di + rot_im * rot_dr;
                    rot_re = nrr;
                    float rot = 0.36f * rot_im;
                    sl *= (1.0f + rot);
                    sr_ *= (1.0f - rot);
                    if (age < 0.022f) {
                        float clk = pocki_sinf(age * (POCKI_TWO_PI * 2850.0f)) * 0.45f * pocki_expf(-age * 230.0f);
                        sl += clk; sr_ += clk;
                    }
                    sl *= 0.44f; sr_ *= 0.44f;
                } else {
                    sl *= 0.56f; sr_ *= 0.56f;
                }
            }

            if (drive > 1.05f) {
                sl  = pocki_tanhf(sl  * drive);
                sr_ = pocki_tanhf(sr_ * drive);
            }

            bl[n] += sl  * env * gain_l;
            br[n] += sr_ * env * gain_r;
            rendered_n++;
        }

        /* Advance exact scalar phases once per span (zero amplitude drift) */
        const float fn = (float)rendered_n;
        if (pid == 41u) {
            float rph = v->fparam[11] + rot_inc * fn;
            v->fparam[11] = rph - pocki_floorf(rph);
        }
        for (int k = 0; k < active_k; k++) {
            float ph = v->phase[map_k[k]] + inc_k[k] * fn;
            v->phase[map_k[k]] = ph - pocki_floorf(ph);
        }
        if (use_det) {
            /* Wrap modulo 2.0 so sub-octave ratio 0.5x stays phase-continuous across spans */
            float pd = p_det + det_inc * fn;
            v->sub_phase = pd - 2.0f * pocki_floorf(pd * 0.5f);
        }
    }

    v->env = env;
    v->age = age;
    v->env_stage = stage;
}
