/*
 * native/src/voice_wave.c — 32-Step 4-Bit Quantized Handheld Wavetable (Phase N3)
 *
 * Implements `odd_wave` (patch 30): exact 32-step, 4-bit quantized wave matching
 * v1's retro handheld wave channel, with optional SVF tone shaping (`bright`),
 * Wobble LFO support, and subtle stereo detune shimmer via `move`.
 */

#include "pocki_internal.h"

/* Precomputed 32-step 4-bit quantized table of 0.62*sin(x)+0.26*sin(2x)+0.12*sin(5x) */
static const float k_wave4[32] = {
     0.200000f,  0.466667f,  0.733333f,  0.866667f,
     0.866667f,  0.733333f,  0.600000f,  0.600000f,
     0.600000f,  0.600000f,  0.466667f,  0.333333f,
     0.333333f,  0.333333f,  0.200000f,  0.066667f,
    -0.066667f, -0.200000f, -0.333333f, -0.333333f,
    -0.333333f, -0.466667f, -0.600000f, -0.600000f,
    -0.600000f, -0.600000f, -0.733333f, -0.866667f,
    -0.866667f, -0.733333f, -0.466667f, -0.200000f
};

void pocki_wave_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng) {
    v->topo = TOPO_WAVE;
    pocki_voice_init_common(v, c, rng,
                            0.004f, 0.14f, 0.62f, 0.08f,
                            0u, 0.0f, 0.04f);
    v->out_gain = 0.40f;
    v->stereo_width = 0.24f;
    v->phase[1] = 0.25f;

    float fc = pocki_clampf(1800.0f * pocki_exp2f(v->bright * 3.8f), 220.0f, 19500.0f);
    pocki_svf_init(&v->filter_l, fc, 0.85f, sr);
    pocki_svf_init(&v->filter_r, fc, 0.85f, sr);
}

void pocki_wave_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                             float sr, float dt, float fx_half_semis) {
    const float span_dt = (float)frames * dt;
    float wob_mod = 0.0f;
    float freq = pocki_voice_ctrl_freq(v, span_dt, fx_half_semis, &wob_mod);

    /* Keep 4-bit staircase crisp and raw at high bright; smoothly crossfade into
     * continuously-stepped SVF across [0.42, 0.48] (or on wobble) so tone sweeps never pop. */
    const float bright = pocki_clampf(v->bright_now + wob_mod * 0.85f, 0.0f, 1.2f);
    const float br_wet  = pocki_clampf((0.48f - bright) * (1.0f / 0.06f), 0.0f, 1.0f);
    const float wob_wet = pocki_clampf(wob_mod * 50.0f, 0.0f, 1.0f);
    const float svf_wet = pocki_maxf(br_wet, wob_wet);
    const float fc = pocki_clampf(1400.0f * pocki_exp2f(bright * 4.0f), 180.0f, 19000.0f);
    const float q  = pocki_clampf(0.95f + wob_mod * 1.6f, 0.7f, 4.0f);
    pocki_svf_set(&v->filter_l, fc, q, sr);
    pocki_svf_set(&v->filter_r, fc, q, sr);

    const float inc  = pocki_clampf(freq * dt, 0.0001f, 0.45f);
    const float det  = pocki_exp2f((3.0f + 9.0f * v->move) * (1.0f / 1200.0f));
    const float inc2 = pocki_clampf(inc * det, 0.0001f, 0.45f);

    const float atk_step = (v->attack_sec > 0.001f) ? (dt / v->attack_sec) : 1.0f;
    const float dec_coef = (v->decay_sec > 0.005f) ? (1.0f - pocki_expf(-dt / v->decay_sec)) : 0.0f;
    const float rel_step = dt / pocki_maxf(v->release_sec, 0.005f);
    const float sus = v->sustain_lvl;
    const float rel_from = v->release_from;
    const float gain_l = v->vel * v->out_gain * v->pan_l;
    const float gain_r = v->vel * v->out_gain * v->pan_r;
    /* Keep pure crisp 4-bit handheld wave at low/default move; add stereo shimmer at high move */
    const float sw = (v->move > 0.45f) ? ((v->move - 0.45f) * 0.55f * v->stereo_width) : 0.0f;

    float p0 = v->phase[0], p1 = v->phase[1];
    float env = v->env, age = v->age;
    uint8_t stage = v->env_stage;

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

        p0 += inc;  if (p0 >= 1.0f) p0 -= 1.0f;
        float s0 = k_wave4[((uint32_t)(p0 * 32.0f)) & 31u];
        float raw_l = s0, raw_r = s0;
        if (sw > 0.001f) {
            p1 += inc2; if (p1 >= 1.0f) p1 -= 1.0f;
            float s1 = k_wave4[((uint32_t)(p1 * 32.0f)) & 31u];
            raw_l = s0 * (1.0f - sw) + s1 * sw;
            raw_r = s0 * (1.0f - sw * 1.4f) + s1 * (sw * 1.4f);
        }

        float fl = raw_l, fr = raw_r;
        pocki_svf_step(&v->filter_l, raw_l, &fl, NULL, NULL);
        pocki_svf_step(&v->filter_r, raw_r, &fr, NULL, NULL);
        float ol = raw_l + (fl - raw_l) * svf_wet;
        float or_ = raw_r + (fr - raw_r) * svf_wet;

        bl[n] += ol  * env * gain_l;
        br[n] += or_ * env * gain_r;
    }

    v->phase[0] = p0; v->phase[1] = p1;
    v->env = env; v->age = age; v->env_stage = stage;
}
