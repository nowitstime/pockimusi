/*
 * native/src/voice_sub.c — Real-Time Subtractive & Unison Synth Voice (Phase N3)
 *
 * Implements all 16 subtractive/unison patches:
 *   BASS:  bass_saw, bass_sub, bass_pluck, bass_808, bass_reese, bass_dnbsub, bass_hoover
 *   LEAD:  lead_square, lead_saw, lead_pluck, lead_supersaw
 *   PAD:   pad_warm, pad_drone, pad_strings, pad_atmos
 *   ODD:   odd_swarm
 */

#include "pocki_internal.h"

static inline float osc_pulse_blep(float p, float dt, float pw) {
    float s = (p < pw) ? 1.0f : -1.0f;
    s += pocki_polyblep(p, dt);
    float p2 = p - pw;
    if (p2 < 0.0f) p2 += 1.0f;
    s -= pocki_polyblep(p2, dt);
    return s;
}

static inline float osc_saw_blep(float p, float dt) {
    return (2.0f * p - 1.0f) - pocki_polyblep(p, dt);
}

static inline float osc_tri(float p) {
    return 1.0f - 4.0f * pocki_fabsf(p - 0.5f);
}

void pocki_sub_init_voice(const PockiEngine *eng, PockiVoice *v, const PockiCmd *c,
                          float sr, uint32_t *rng) {
    PockiSubPreset p;
    float custom_lfo_hz = 0.0f;
    float custom_lfo_depth = 0.0f;
    if (c->idx == POCKI_PATCH_CUSTOM && eng) {
        uint8_t bus = (v->track_bus < POCKI_NUM_BUSES) ? v->track_bus : 0u;
        pocki_get_custom_sub_preset(&eng->custom_patch[bus], &p, &custom_lfo_hz, &custom_lfo_depth);
    } else {
        pocki_get_sub_preset(c->idx, &p);
    }

    v->topo = TOPO_SUB;
    pocki_voice_init_common(v, c, rng,
                            p.amp_atk, p.amp_dec, p.amp_sus, p.amp_rel,
                            p.one_shot, p.pitch_env_semi, p.pitch_env_dec);

    v->osc_mode     = p.osc_mode;
    v->sub_wave     = p.sub_wave;
    v->sub_mix      = p.sub_mix;
    v->detune_cents = p.detune_cents;
    v->stereo_width = p.stereo_width;
    v->cutoff_base  = p.cutoff_base;
    v->bright_oct   = p.bright_oct;
    v->fenv_oct     = p.fenv_oct;
    v->fenv_atk     = p.fenv_atk;
    float decay_mod = c->f7 > 0.0f ? pocki_clampf(c->f7, 0.15f, 4.0f) : 1.0f;
    v->fenv_dec     = p.fenv_dec * decay_mod;
    v->fenv_sus     = p.fenv_sus;
    v->fenv_val     = (p.fenv_atk <= 0.002f) ? 1.0f : 0.0f;
    v->fenv_stage   = (p.fenv_atk <= 0.002f) ? 1u : 0u;
    v->res_q        = p.res_q;
    v->vel_to_cut   = p.vel_to_cut;
    v->drive        = p.drive;
    v->out_gain     = p.out_gain;

    v->fparam[0] = p.pulse_width;
    v->fparam[1] = p.air_mix;
    v->fparam[2] = p.click_mix;
    v->fparam[3] = custom_lfo_hz;
    v->fparam[4] = custom_lfo_depth;
    v->fparam[5] = 0.0f;

    /* Keep phase[0] = 0 for consistent punchy attack; spread unison siblings phase[1..4] */
    if (p.osc_mode == SUB_OSC_UNISON2 || p.osc_mode == SUB_OSC_UNISON4 ||
        p.osc_mode == SUB_OSC_HOOVER3 || p.osc_mode == SUB_OSC_SUPERSAW5 ||
        p.osc_mode == SUB_OSC_SWARM3) {
        v->phase[0] = 0.0f;
        for (int k = 1; k < 5; k++) {
            v->phase[k] = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
        }
    }

    float init_oct = v->bright * p.bright_oct
                   + v->fenv_val * p.fenv_oct
                   + (v->vel - 0.5f) * p.vel_to_cut;
    float init_fc = pocki_clampf(p.cutoff_base * pocki_exp2f(init_oct), 65.0f, 18000.0f);
    pocki_svf_init(&v->filter_l, init_fc, p.res_q, sr);
    pocki_svf_init(&v->filter_r, init_fc, p.res_q, sr);
    if (p.air_mix > 0.001f) {
        if (c->idx == 42u) {
            /* lead_flute: embouchure breath band centered around 2.6 kHz */
            pocki_svf_init(&v->filter_c, 2600.0f, 1.65f, sr);
        } else {
            pocki_svf_init(&v->filter_c, 3600.0f, 0.75f, sr);
        }
    }
}

void pocki_sub_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                            float sr, float dt, float fx_half_semis, uint32_t *rng) {
    const float span_dt = (float)frames * dt;
    float wob_mod = 0.0f;
    float freq = pocki_voice_ctrl_freq(v, span_dt, fx_half_semis, &wob_mod);
    float flute_trem = 1.0f;
    float custom_cut_mod = 0.0f;
    if (v->patch_idx == 42u && v->age > 0.12f) {
        /* Natural delayed singing flute vibrato + gentle breath tremolo */
        float vdepth = pocki_minf(1.0f, (v->age - 0.12f) * 3.0f);
        float vs = pocki_sinf(v->age * (POCKI_TWO_PI * 5.25f));
        freq *= pocki_exp2f((vs * 0.16f * vdepth) * (1.0f / 12.0f));
        flute_trem = 1.0f + vs * 0.06f * vdepth;
    } else if (v->patch_idx == POCKI_PATCH_CUSTOM && v->fparam[4] > 0.005f) {
        /* Custom synth LFO: musical filter sweep + subtle pitch vibrato */
        v->fparam[5] += v->fparam[3] * span_dt;
        if (v->fparam[5] >= 1.0f) v->fparam[5] -= pocki_floorf(v->fparam[5]);
        float lfo = pocki_sinf(v->fparam[5] * POCKI_TWO_PI);
        float dep = v->fparam[4];
        freq *= pocki_exp2f((lfo * 0.35f * dep) * (1.0f / 12.0f));
        custom_cut_mod = lfo * dep * 2.1f;
    }

    /* Control-rate filter envelope */
    if (v->fenv_stage == 0u) {
        if (v->fenv_atk > 0.001f) {
            v->fenv_val += span_dt / v->fenv_atk;
            if (v->fenv_val >= 1.0f) {
                v->fenv_val = 1.0f;
                v->fenv_stage = 1u;
            }
        } else {
            v->fenv_val = 1.0f;
            v->fenv_stage = 1u;
        }
    } else if (v->fenv_dec > 0.001f) {
        float target = (v->env_stage == ENV_RELEASE) ? 0.0f : v->fenv_sus;
        v->fenv_val += (target - v->fenv_val) * (1.0f - pocki_expf(-span_dt / v->fenv_dec));
    }

    /* Update SVF cutoff once per <=64-sample span */
    float eff_bright = pocki_clampf(v->bright_now + wob_mod * 0.85f, 0.0f, 1.35f);
    float cut_oct = eff_bright * v->bright_oct
                  + v->fenv_val * v->fenv_oct
                  + (v->vel - 0.5f) * v->vel_to_cut
                  + custom_cut_mod;
    float fc = pocki_clampf(v->cutoff_base * pocki_exp2f(cut_oct), 65.0f, 18000.0f);
    float q_extra = (v->patch_idx == 35u) ? (v->vel * 2.4f) : 0.0f; /* bass_acid accent squelch */
    float q  = pocki_clampf(v->res_q + q_extra + wob_mod * 1.4f, 0.6f, 7.5f);
    pocki_svf_set(&v->filter_l, fc, q, sr);
    if (v->stereo_width > 0.05f) {
        pocki_svf_set(&v->filter_r, pocki_clampf(fc * 1.03f, 65.0f, 18000.0f), q, sr);
    }

    /* Base & detuned oscillator phase increments (skip exp2/divs on mono oscillators) */
    const float inc = pocki_clampf(freq * dt, 0.0001f, 0.45f);
    const float sub_inc = inc * 0.5f;
    const uint8_t osc_mode = v->osc_mode;
    float inc_lo = inc, inc_hi = inc, inc_mlo = inc, inc_mhi = inc, inc_mid = inc;
    if (osc_mode == SUB_OSC_SWARM3) {
        /* odd_swarm: microtonal chaotic per-oscillator drifting swarm */
        const float det_cents = v->detune_cents * (1.0f + 0.55f * v->move);
        float c0 = -det_cents * (0.85f + 0.55f * pocki_sinf(v->age * 4.58f + 0.3f));
        float c1 =  det_cents * (0.37f * pocki_sinf(v->age * 7.47f + 1.9f));
        float c2 =  det_cents * (1.12f + 0.52f * pocki_sinf(v->age * 3.21f + 3.7f));
        inc_lo  = pocki_clampf(inc * pocki_exp2f(c0 * (1.0f / 1200.0f)), 0.0001f, 0.45f);
        inc_mid = pocki_clampf(inc * pocki_exp2f(c1 * (1.0f / 1200.0f)), 0.0001f, 0.45f);
        inc_hi  = pocki_clampf(inc * pocki_exp2f(c2 * (1.0f / 1200.0f)), 0.0001f, 0.45f);
    } else if (osc_mode >= SUB_OSC_UNISON2 && osc_mode != SUB_OSC_TRI) {
        const float det_cents = v->detune_cents * (1.0f + 0.55f * v->move);
        const float d1 = pocki_exp2f(det_cents * (1.0f / 1200.0f));
        const float d2 = pocki_exp2f(det_cents * (0.45f / 1200.0f));
        inc_lo  = pocki_clampf(inc / d1, 0.0001f, 0.45f);
        inc_hi  = pocki_clampf(inc * d1, 0.0001f, 0.45f);
        inc_mlo = pocki_clampf(inc / d2, 0.0001f, 0.45f);
        inc_mhi = pocki_clampf(inc * d2, 0.0001f, 0.45f);
    }

    const float pw = (osc_mode == SUB_OSC_SQUARE || osc_mode == SUB_OSC_HOOVER3)
        ? pocki_clampf(v->fparam[0] + pocki_sinf(v->drift_phase * POCKI_TWO_PI) * 0.06f * v->move, 0.15f, 0.85f)
        : 0.5f;
    const float air_mix = v->fparam[1] * (0.15f + 0.85f * v->bright_now);
    const float click_mix = v->fparam[2];

    const float atk_step = (v->attack_sec > 0.001f) ? (dt / v->attack_sec) : 1.0f;
    const float dec_coef = (v->env_stage != ENV_RELEASE && v->decay_sec > 0.005f)
        ? (1.0f - pocki_expf(-dt / v->decay_sec)) : 0.0f;
    const float rel_step = dt / pocki_maxf(v->release_sec, 0.005f);
    const float gain = v->vel * v->out_gain;
    const float gain_l = gain * v->pan_l;
    const float gain_r = gain * v->pan_r;
    const float sw = v->stereo_width;
    const float drive = v->drive;
    const float sub_mix = v->sub_mix;
    const uint8_t sub_wave = v->sub_wave;

    float p0 = v->phase[0], p1 = v->phase[1], p2 = v->phase[2], p3 = v->phase[3], p4 = v->phase[4];
    float sub_p = v->sub_phase;
    float env = v->env;
    float age = v->age;
    uint8_t stage = v->env_stage;
    const float sus = v->sustain_lvl;
    const float rel_from = v->release_from;
    const float a1 = v->filter_l.a1, a2 = v->filter_l.a2, a3 = v->filter_l.a3;
    float ic1_l = v->filter_l.ic1eq, ic2_l = v->filter_l.ic2eq;
    const float ra1 = v->filter_r.a1, ra2 = v->filter_r.a2, ra3 = v->filter_r.a3;
    float ic1_r = v->filter_r.ic1eq, ic2_r = v->filter_r.ic2eq;
    const int is_stereo = (sw > 0.05f);
    const int is_bass_sub = (osc_mode == SUB_OSC_SINE && v->patch_idx == 2u);
    float sub2_e = is_bass_sub ? pocki_expf(-age * 6.0f) : 0.0f;
    const float sub2_m = is_bass_sub ? pocki_expf(-dt * 6.0f) : 1.0f;

    for (uint32_t n = 0; n < frames; n++) {
        age += dt;
        if (is_bass_sub) sub2_e *= sub2_m;
        if (stage == ENV_ATTACK) {
            env += atk_step;
            if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
        } else if (stage == ENV_SUSTAIN) {
            if (dec_coef > 0.0f && env > sus) {
                env += (sus - env) * dec_coef;
            } else if (env < sus) {
                env = pocki_minf(sus, env + dt * 125.0f);
            }
        } else {
            env -= rel_from * rel_step;
            if (env <= 0.0002f) {
                env = 0.0f;
                v->kind = VOICE_OFF;
                break;
            }
        }

        float sl = 0.0f, sr_ = 0.0f;

        if (osc_mode == SUB_OSC_SAW) {
            p0 += inc; if (p0 >= 1.0f) p0 -= 1.0f;
            float s = osc_saw_blep(p0, inc);
            sl = s; sr_ = s;
        } else if (osc_mode == SUB_OSC_SQUARE) {
            p0 += inc; if (p0 >= 1.0f) p0 -= 1.0f;
            float s = osc_pulse_blep(p0, inc, pw);
            sl = s; sr_ = s;
        } else if (osc_mode == SUB_OSC_TRI) {
            p0 += inc; if (p0 >= 1.0f) p0 -= 1.0f;
            float s = osc_tri(p0);
            sl = s; sr_ = s;
        } else if (osc_mode == SUB_OSC_SINE) {
            p0 += inc; if (p0 >= 1.0f) p0 -= 1.0f;
            float s = pocki_sinf(p0 * POCKI_TWO_PI);
            if (v->patch_idx == 2u) { /* bass_sub: warm decaying 2nd harmonic body */
                s += pocki_sinf(p0 * (POCKI_TWO_PI * 2.0f)) * (0.07f + 0.12f * sub2_e);
            } else if (v->patch_idx == 6u) { /* bass_dnbsub: punchy harmonic saturation */
                s += pocki_sinf(p0 * (POCKI_TWO_PI * 2.0f)) * 0.26f
                   + pocki_sinf(p0 * (POCKI_TWO_PI * 3.0f)) * 0.12f;
            } else if (v->patch_idx == 42u) { /* lead_flute: warm hollow singing overtones */
                s += pocki_sinf(p0 * (POCKI_TWO_PI * 2.0f)) * (0.20f + 0.14f * v->bright_now)
                   + pocki_sinf(p0 * (POCKI_TWO_PI * 3.0f)) * 0.07f;
                s *= flute_trem;
            }
            sl = s; sr_ = s;
        } else if (osc_mode == SUB_OSC_UNISON2) {
            p0 += inc_lo; if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_hi; if (p1 >= 1.0f) p1 -= 1.0f;
            float s0 = osc_saw_blep(p0, inc_lo);
            float s1 = osc_saw_blep(p1, inc_hi);
            float mid = (s0 + s1) * 0.5f;
            float side = (s0 - s1) * 0.5f * sw;
            if (v->patch_idx == 19u) { /* pad_atmos: evolving +12st crystalline shimmer halo */
                float shim_lvl = (0.14f + 0.22f * v->bright_now) * pocki_minf(1.0f, age * 1.4f);
                float sh0 = pocki_sinf(p0 * (POCKI_TWO_PI * 2.0f)) * shim_lvl;
                float sh1 = pocki_sinf(p1 * (POCKI_TWO_PI * 2.0f)) * shim_lvl;
                sl = mid + side + sh0;
                sr_ = mid - side + sh1;
            } else {
                sl = mid + side; sr_ = mid - side;
            }
        } else if (osc_mode == SUB_OSC_UNISON4) {
            p0 += inc_lo;  if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_mlo; if (p1 >= 1.0f) p1 -= 1.0f;
            p2 += inc_mhi; if (p2 >= 1.0f) p2 -= 1.0f;
            p3 += inc_hi;  if (p3 >= 1.0f) p3 -= 1.0f;
            float s0 = osc_saw_blep(p0, inc_lo);
            float s1 = osc_saw_blep(p1, inc_mlo);
            float s2 = osc_saw_blep(p2, inc_mhi);
            float s3 = osc_saw_blep(p3, inc_hi);
            float raw_l = (s0 * 0.85f + s1 * 0.65f + s2 * 0.35f + s3 * 0.15f) * 0.48f;
            float raw_r = (s0 * 0.15f + s1 * 0.35f + s2 * 0.65f + s3 * 0.85f) * 0.48f;
            float mid = (raw_l + raw_r) * 0.5f;
            float side = (raw_l - raw_r) * 0.5f * sw;
            sl = mid + side; sr_ = mid - side;
        } else if (osc_mode == SUB_OSC_HOOVER3) {
            p0 += inc_lo; if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc;    if (p1 >= 1.0f) p1 -= 1.0f;
            p2 += inc_hi; if (p2 >= 1.0f) p2 -= 1.0f;
            float s0 = osc_pulse_blep(p0, inc_lo, pw);
            float s1 = osc_pulse_blep(p1, inc, pw);
            float s2 = osc_pulse_blep(p2, inc_hi, pw);
            float mid = (s0 + s1 + s2) * 0.34f;
            float side = (s0 - s2) * 0.32f * sw;
            sl = mid + side; sr_ = mid - side;
        } else if (osc_mode == SUB_OSC_SUPERSAW5) {
            p0 += inc_lo;  if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_mlo; if (p1 >= 1.0f) p1 -= 1.0f;
            p2 += inc;     if (p2 >= 1.0f) p2 -= 1.0f;
            p3 += inc_mhi; if (p3 >= 1.0f) p3 -= 1.0f;
            p4 += inc_hi;  if (p4 >= 1.0f) p4 -= 1.0f;
            float s0 = osc_saw_blep(p0, inc_lo);
            float s1 = osc_saw_blep(p1, inc_mlo);
            float s2 = osc_saw_blep(p2, inc);
            float s3 = osc_saw_blep(p3, inc_mhi);
            float s4 = osc_saw_blep(p4, inc_hi);
            float mid = (s0 * 0.55f + s1 * 0.80f + s2 + s3 * 0.80f + s4 * 0.55f) * 0.27f;
            float side = ((s0 - s4) * 0.38f + (s1 - s3) * 0.28f) * sw;
            sl = mid + side; sr_ = mid - side;
        } else { /* SUB_OSC_SWARM3 — chaotic microtonal drifting swarm */
            p0 += inc_lo;  if (p0 >= 1.0f) p0 -= 1.0f;
            p1 += inc_mid; if (p1 >= 1.0f) p1 -= 1.0f;
            p2 += inc_hi;  if (p2 >= 1.0f) p2 -= 1.0f;
            float s0 = osc_saw_blep(p0, inc_lo);
            float s1 = osc_saw_blep(p1, inc_mid);
            float s2 = osc_saw_blep(p2, inc_hi);
            float mid = (s0 * 0.8f + s1 + s2 * 0.8f) * 0.38f;
            float side = (s0 - s2) * 0.44f * sw;
            sl = mid + side; sr_ = mid - side;
        }

        /* Optional phase-locked -1 oct sub oscillator */
        if (sub_wave != 0u) {
            sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
            float sub_s = (sub_wave == 1u)
                ? pocki_sinf(sub_p * POCKI_TWO_PI)
                : osc_pulse_blep(sub_p, sub_inc, 0.5f);
            sl  = sl  * (1.0f - sub_mix * 0.45f) + sub_s * sub_mix;
            sr_ = sr_ * (1.0f - sub_mix * 0.45f) + sub_s * sub_mix;
        }

        /* Stereo resonant Cytomic ZDF SVF */
        float v3l = sl - ic2_l;
        float v1l = a1 * ic1_l + a2 * v3l;
        float v2l = ic2_l + a2 * ic1_l + a3 * v3l;
        ic1_l = pocki_flush_zero(2.0f * v1l - ic1_l);
        ic2_l = pocki_flush_zero(2.0f * v2l - ic2_l);
        float out_l = v2l;
        float out_r;
        if (is_stereo) {
            float v3r = sr_ - ic2_r;
            float v1r = ra1 * ic1_r + ra2 * v3r;
            float v2r = ic2_r + ra2 * ic1_r + ra3 * v3r;
            ic1_r = pocki_flush_zero(2.0f * v1r - ic1_r);
            ic2_r = pocki_flush_zero(2.0f * v2r - ic2_r);
            out_r = v2r;
        } else {
            out_r = out_l;
        }

        /* Post-SVF crisp attack transient (unmuffled by low-pass cutoff) */
        if (click_mix > 0.001f && age < 0.030f) {
            float clk;
            if (v->patch_idx == 2u) { /* bass_sub: 4x harmonic knock */
                clk = pocki_sinf(p0 * (POCKI_TWO_PI * 4.0f)) * click_mix * pocki_expf(-age * 60.0f);
            } else if (v->patch_idx == 4u) { /* bass_808: 3x beater punch */
                clk = pocki_sinf(p0 * (POCKI_TWO_PI * 3.0f)) * click_mix * pocki_expf(-age * 90.0f);
            } else if (v->patch_idx == 3u || v->patch_idx == 11u) { /* bass_pluck / lead_pluck: sharp pick snap */
                float pick_nz = pocki_noise(rng) * 0.55f + pocki_sinf(p0 * (POCKI_TWO_PI * 5.0f)) * 0.45f;
                clk = pick_nz * click_mix * pocki_expf(-age * 220.0f);
            } else { /* bass_dnbsub: crisp 1.9 kHz transient click */
                clk = pocki_sinf(age * (POCKI_TWO_PI * 1900.0f)) * click_mix * pocki_expf(-age * 160.0f);
            }
            out_l += clk; out_r += clk;
        }

        /* Optional filtered breath/air shimmer (pad_atmos, lead_brass, lead_flute) */
        if (air_mix > 0.001f) {
            float nzl = pocki_noise(rng);
            float bp = 0.0f, hp = 0.0f;
            pocki_svf_step(&v->filter_c, nzl, NULL, &bp, &hp);
            float chiff = (v->patch_idx == 42u && age < 0.075f)
                ? (1.0f + 2.6f * pocki_expf(-age * 45.0f)) : 1.0f;
            float air = (v->patch_idx == 42u)
                ? (bp * 1.15f + hp * 0.25f) * air_mix * chiff
                : (bp * 0.7f + hp * 0.35f) * air_mix * chiff;
            out_l += air;
            out_r -= air * 0.85f; /* gentle stereo decorrelation */
        }

        if (drive > 1.05f) {
            if (v->patch_idx == 35u) { /* bass_acid: asymmetric 303 diode overdrive */
                float dl = out_l * drive;
                float dr = out_r * drive;
                out_l = pocki_tanhf(dl + 0.14f * dl * pocki_fabsf(dl));
                out_r = pocki_tanhf(dr + 0.14f * dr * pocki_fabsf(dr));
            } else {
                out_l = pocki_tanhf(out_l * drive);
                out_r = pocki_tanhf(out_r * drive);
            }
        }

        bl[n] += out_l * env * gain_l;
        br[n] += out_r * env * gain_r;
    }

    v->phase[0] = p0; v->phase[1] = p1; v->phase[2] = p2; v->phase[3] = p3; v->phase[4] = p4;
    v->sub_phase = sub_p;
    v->env = env;
    v->age = age;
    v->env_stage = stage;
    v->filter_l.ic1eq = ic1_l; v->filter_l.ic2eq = ic2_l;
    v->filter_r.ic1eq = ic1_r; v->filter_r.ic2eq = ic2_r;
}
