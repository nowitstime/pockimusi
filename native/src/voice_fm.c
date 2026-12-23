/*
 * native/src/voice_fm.c — 2-3 Operator FM, Modal Bell/Gong & Reverse Voice (Phase N3)
 *
 * Implements 7 patches:
 *   FM_MODE_DUAL:    lead_keys, pad_bell, harp, pluck_rhodes
 *   FM_MODE_MODAL:   pluck_kalimba, odd_gong
 *   FM_MODE_REVERSE: odd_reverse
 */

#include "pocki_internal.h"

void pocki_fm_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng) {
    PockiFmPreset p;
    pocki_get_fm_preset(c->idx, &p);

    v->topo = TOPO_FM;
    pocki_voice_init_common(v, c, rng,
                            p.amp_atk, p.amp_dec, p.amp_sus, p.amp_rel,
                            p.one_shot, 0.0f, 0.04f);

    v->osc_mode     = p.fm_mode;
    v->stereo_width = p.stereo_width;
    v->sub_mix      = p.sub_mix;
    v->out_gain     = p.out_gain;

    v->fparam[0] = p.carrier_ratio;
    v->fparam[1] = p.mod1_ratio;
    v->fparam[2] = p.mod1_index;
    v->fparam[3] = p.mod1_sus;
    v->fparam[4] = p.mod1_dec;
    v->fparam[5] = p.mod2_ratio;
    v->fparam[6] = p.mod2_index;
    v->fparam[7] = p.mod2_dec;
    v->fparam[8] = p.feedback;
    v->fparam[9] = 0.0f; /* feedback prev sample */
    v->fparam[10] = p.amp_dec; /* reverse window / one-shot decay ref */

    /* Gentle stereo shimmer phase offset for sustained pads/bells */
    if (p.stereo_width > 0.5f && !p.one_shot) {
        v->phase[5] = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
    }

    pocki_svf_init(&v->filter_l, 12000.0f, 0.8f, sr);
}

void pocki_fm_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                           float sr, float dt, float fx_half_semis, uint32_t *rng) {
    (void)sr;
    const float span_dt = (float)frames * dt;
    float wob_mod = 0.0f;
    float freq = pocki_voice_ctrl_freq(v, span_dt, fx_half_semis, &wob_mod);

    const float bright = pocki_clampf(v->bright_now + wob_mod * 0.75f, 0.0f, 1.4f);
    const float vel = v->vel;
    const float gain_l = vel * v->out_gain * v->pan_l;
    const float gain_r = vel * v->out_gain * v->pan_r;
    const float sw = v->stereo_width;
    const float atk_step = (v->attack_sec > 0.001f) ? (dt / v->attack_sec) : 1.0f;
    const float rel_step = dt / pocki_maxf(v->release_sec, 0.005f);

    float env = v->env;
    float age = v->age;
    uint8_t stage = v->env_stage;
    const float rel_from = v->release_from;

    if (v->osc_mode == FM_MODE_DUAL) {
        const float cf = freq * v->fparam[0];
        const float c_inc  = pocki_clampf(cf * dt, 0.0001f, 0.45f);
        const float m1_inc = pocki_clampf(cf * v->fparam[1] * dt, 0.0001f, 0.45f);
        const float m2_inc = (v->fparam[5] > 0.0f)
            ? pocki_clampf(cf * v->fparam[5] * dt, 0.0001f, 0.45f) : 0.0f;
        /* Subtle detuned twin for wide stereo bells/keys/harp */
        const float twin_det = pocki_exp2f((4.5f + 8.0f * v->move) * (1.0f / 1200.0f));
        const float c2_inc = pocki_clampf(c_inc * twin_det, 0.0001f, 0.45f);
        const float sub_inc = c_inc * 0.5f;

        /* Bright & velocity open the FM modulation index cleanly */
        const float idx_scale = (0.45f + 0.95f * bright) * (0.65f + 0.55f * vel);
        const float m1_base = v->fparam[2] * idx_scale;
        const float m1_sus  = v->fparam[3] * (0.4f + 0.9f * bright);
        const float m1_dec  = v->fparam[4];
        const float m2_base = v->fparam[6] * idx_scale;
        const float m2_dec  = v->fparam[7];
        const float fb_amt  = v->fparam[8];
        const float sub_mix = v->sub_mix;
        const float dec_coef = (v->decay_sec > 0.005f) ? (1.0f - pocki_expf(-dt / v->decay_sec)) : 0.0f;
        const float sus = v->sustain_lvl;
        const uint8_t one_shot = v->one_shot;

        float pc = v->phase[0], pm1 = v->phase[1], pm2 = v->phase[2];
        float pc2 = v->phase[5], psub = v->sub_phase;
        float fb = v->fparam[9];

        float e1 = pocki_expf(-age * m1_dec);
        const float e1_mul = pocki_expf(-dt * m1_dec);
        float e2 = (m2_base > 0.001f) ? pocki_expf(-age * m2_dec) : 0.0f;
        const float e2_mul = (m2_base > 0.001f) ? pocki_expf(-dt * m2_dec) : 1.0f;
        const int is_harp = (v->patch_idx == 21u);
        float hp_e1 = is_harp ? pocki_expf(-age * 2.8f) : 0.0f;
        const float hp_m1 = is_harp ? pocki_expf(-dt * 2.8f) : 1.0f;
        float hp_e2 = is_harp ? pocki_expf(-age * 0.95f) : 0.0f;
        const float hp_m2 = is_harp ? pocki_expf(-dt * 0.95f) : 1.0f;
        float hp_mt = is_harp ? pocki_expf(-age * 2.5f) : 1.0f;
        const float hp_mt_m = is_harp ? pocki_expf(-dt * 2.5f) : 1.0f;
        float sub_e = (sub_mix > 0.001f) ? pocki_expf(-age * 3.8f) : 0.0f;
        const float sub_m = (sub_mix > 0.001f) ? pocki_expf(-dt * 3.8f) : 1.0f;

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (is_harp) { hp_e1 *= hp_m1; hp_e2 *= hp_m2; hp_mt *= hp_mt_m; }
            if (sub_mix > 0.001f) sub_e *= sub_m;
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (one_shot) {
                    if (is_harp) {
                        /* harp: dual-stage Starlight pluck ring-out matching v1 */
                        env = 0.72f * hp_e1 + 0.28f * hp_e2;
                        if (age >= 1.45f || env <= 0.0005f) { env = 0.0f; v->kind = VOICE_OFF; break; }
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

            pc  += c_inc;  if (pc  >= 1.0f) pc  -= 1.0f;
            pm1 += m1_inc; if (pm1 >= 1.0f) pm1 -= 1.0f;
            pc2 += c2_inc; if (pc2 >= 1.0f) pc2 -= 1.0f;

            float m1_tail = is_harp ? (m1_sus * hp_mt) : m1_sus;
            float mod = pocki_sinf(pm1 * POCKI_TWO_PI + fb * fb_amt) * (m1_base * e1 + m1_tail);
            e1 *= e1_mul;

            float tine = 0.0f;
            if (m2_base > 0.001f) {
                pm2 += m2_inc; if (pm2 >= 1.0f) pm2 -= 1.0f;
                /* For Rhodes (ratio 14), add metallic tine; for Harp/Bell/Keys, add FM shimmer */
                if (v->fparam[5] >= 10.0f) {
                    tine = pocki_sinf(pm2 * POCKI_TWO_PI + mod * 0.25f) * m2_base * e2 * 0.65f;
                } else {
                    mod += pocki_sinf(pm2 * POCKI_TWO_PI) * m2_base * e2;
                }
                e2 *= e2_mul;
            }

            float car1 = pocki_sinf(pc * POCKI_TWO_PI + mod);
            float car2 = pocki_sinf(pc2 * POCKI_TWO_PI + mod * 0.85f);
            fb = pocki_flush_zero(car1);

            float mid  = (car1 * 0.72f + car2 * 0.28f) + tine;
            float side = (car1 - car2) * 0.36f * sw;

            if (is_harp && age < 0.010f) {
                /* Crisp harp string pluck micro-transient */
                float plk = pocki_noise(rng) * 0.14f * pocki_expf(-age * 380.0f);
                mid += plk;
            }

            if (sub_mix > 0.001f) {
                psub += sub_inc; if (psub >= 1.0f) psub -= 1.0f;
                float sub = pocki_sinf(psub * POCKI_TWO_PI) * sub_mix * sub_e;
                mid += sub;
            }

            bl[n] += (mid + side) * env * gain_l;
            br[n] += (mid - side) * env * gain_r;
        }

        v->phase[0] = pc; v->phase[1] = pm1; v->phase[2] = pm2; v->phase[5] = pc2;
        v->sub_phase = psub;
        v->fparam[9] = fb;

    } else if (v->osc_mode == FM_MODE_MODAL) {
        /* Kalimba (patch 24) vs Struck Gong (patch 31) */
        const int is_gong = (v->patch_idx == 31u);
        static const float kal_rat[4] = { 1.0f, 2.0f, 5.6f, 9.3f };
        static const float kal_amp[4] = { 0.85f, 0.14f, 0.32f, 0.16f };
        static const float kal_dec[4] = { 3.8f, 7.0f, 15.0f, 34.0f };

        static const float gng_rat[7] = { 0.50f, 1.00f, 1.012f, 1.48f, 2.74f, 3.51f, 5.33f };
        static const float gng_amp[7] = { 0.48f, 0.40f, 0.32f, 0.32f, 0.26f, 0.18f, 0.14f };
        static const float gng_dec[7] = { 1.1f, 1.4f, 1.5f, 1.9f, 2.6f, 3.4f, 8.5f };

        const int n_modes = is_gong ? 7 : 4;
        const float max_dur = is_gong ? 2.7f : 1.15f;
        float inc_m[7], re_m[7], im_m[7], dr_m[7], di_m[7];
        float pan_l_m[7], pan_r_m[7];
        const float br_tilt = 0.65f + 0.85f * bright;

        /* Span-start damped complex-phasor bank: 0 sinf & 0 expf per sample! */
        for (int k = 0; k < n_modes; k++) {
            float r  = is_gong ? gng_rat[k] : kal_rat[k];
            float d  = is_gong ? gng_dec[k] : kal_dec[k];
            float a  = is_gong ? gng_amp[k] : kal_amp[k];
            float ik = pocki_clampf(freq * r * dt, 0.00005f, 0.46f);
            float ea = ((k >= 2) ? (a * br_tilt) : a) * pocki_expf(-age * d);
            float dm = pocki_expf(-dt * d);
            float w  = v->phase[k] * POCKI_TWO_PI;
            float dw = ik * POCKI_TWO_PI;
            inc_m[k] = ik;
            re_m[k]  = pocki_cosf(w) * ea;
            im_m[k]  = pocki_sinf(w) * ea;
            dr_m[k]  = pocki_cosf(dw) * dm;
            di_m[k]  = pocki_sinf(dw) * dm;
            float pan = (k & 1) ? sw * 0.35f : -sw * 0.35f;
            pan_l_m[k] = 1.0f + pan;
            pan_r_m[k] = 1.0f - pan;
        }

        float bloom_rem = is_gong ? pocki_expf(-age * 7.0f) : 0.0f;
        const float bloom_mul = is_gong ? pocki_expf(-dt * 7.0f) : 1.0f;
        uint32_t rendered_n = 0u;

        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (age >= max_dur) { env = 0.0f; v->kind = VOICE_OFF; break; }
            if (stage == ENV_ATTACK) {
                env += atk_step;
                if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
            } else if (stage == ENV_SUSTAIN) {
                if (env < 1.0f) env = pocki_minf(1.0f, env + dt * 125.0f);
            } else if (stage == ENV_RELEASE) {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            }

            bloom_rem *= bloom_mul;
            float bloom = is_gong ? (1.0f - bloom_rem) : 1.0f;
            float fade_end = (max_dur - age < 0.05f) ? ((max_dur - age) * 20.0f) : 1.0f;
            float sl = 0.0f, sr_ = 0.0f;

            for (int k = 0; k < n_modes; k++) {
                float nr = re_m[k] * dr_m[k] - im_m[k] * di_m[k];
                im_m[k]  = re_m[k] * di_m[k] + im_m[k] * dr_m[k];
                re_m[k]  = nr;
                float m = im_m[k];
                if (is_gong && k >= 3 && k <= 5) m *= bloom;
                sl  += m * pan_l_m[k];
                sr_ += m * pan_r_m[k];
            }

            /* Crisp strike transient (kalimba thumbnail tick / gong mallet shimmer) */
            if (!is_gong && age < 0.012f) {
                float tick = pocki_noise(rng) * 0.34f * pocki_expf(-age * 420.0f);
                sl += tick; sr_ += tick;
            } else if (is_gong && age < 0.040f) {
                float mallet = pocki_noise(rng) * 0.14f * pocki_expf(-age * 110.0f);
                sl += mallet; sr_ -= mallet * 0.7f;
            }

            float e = env * fade_end;
            bl[n] += sl  * e * gain_l;
            br[n] += sr_ * e * gain_r;
            rendered_n++;
        }

        const float fn = (float)rendered_n;
        for (int k = 0; k < n_modes; k++) {
            float ph = v->phase[k] + inc_m[k] * fn;
            v->phase[k] = ph - pocki_floorf(ph);
        }

    } else {
        /* FM_MODE_REVERSE (patch 32: odd_reverse — sharp reversed FM pluck r = dur - t) */
        const float dur = v->fparam[10] > 0.1f ? v->fparam[10] : 0.80f;
        const float c_inc = pocki_clampf(freq * dt, 0.0001f, 0.45f);
        const float br_scale = 0.65f + 0.85f * bright;

        float pc = v->phase[0];
        const float r0 = dur - age;
        float rm_e = pocki_expf(-r0 * 11.0f);
        const float rm_m = pocki_expf(dt * 11.0f);
        float re1  = pocki_expf(-r0 * 4.5f);
        const float re1_m = pocki_expf(dt * 4.5f);
        float re2  = pocki_expf(-r0 * 1.6f);
        const float re2_m = pocki_expf(dt * 1.6f);
        for (uint32_t n = 0; n < frames; n++) {
            age += dt;
            if (age >= dur) { env = 0.0f; v->kind = VOICE_OFF; break; }
            float r = dur - age;
            rm_e *= rm_m;
            re1  *= re1_m;
            re2  *= re2_m;
            if (stage == ENV_RELEASE) {
                env -= rel_from * rel_step;
                if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
            } else {
                env = 1.0f;
            }

            pc += c_inc;
            if (pc >= 1.0f) pc -= 1.0f;

            /* Exact phase-locked 2:1 FM reverse pluck building to sharp cliff */
            float w = pc * POCKI_TWO_PI;
            float mod = pocki_sinf(w * 2.0f) * (2.9f * rm_e + 0.25f) * br_scale;
            float rev_env = (0.75f * re1 + 0.25f * re2);
            float win = pocki_clampf(r * 250.0f, 0.0f, 1.0f) * pocki_clampf(age * 50.0f, 0.0f, 1.0f);
            float s_l = pocki_sinf(w + mod);
            float s_r = pocki_sinf(w + mod * (1.0f - 0.12f * sw));
            float e = rev_env * win * env;
            bl[n] += s_l * e * gain_l;
            br[n] += s_r * e * gain_r;
        }
        v->phase[0] = pc;
    }

    v->env = env;
    v->age = age;
    v->env_stage = stage;
}
