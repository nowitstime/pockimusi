/*
 * native/src/voice_ks.c — Karplus-Strong Fractional-Delay Plucked String (Phase N3)
 *
 * Implements `pluck_nylon` (patch 22) with soft low-passed pick burst, DC removal,
 * pick-position comb notch, fractional-delay pitch glide support, 1-pole loop
 * damping modulated by `bright`, and warm guitar-body resonance.
 */

#include "pocki_internal.h"

static int8_t alloc_ks_slot(PockiEngine *eng) {
    /* Free any slot whose owning voice is no longer active */
    uint8_t used[POCKI_KS_SLOTS];
    for (int s = 0; s < POCKI_KS_SLOTS; s++) used[s] = 0u;
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind == VOICE_PITCHED && eng->voices[i].topo == TOPO_KS &&
            eng->voices[i].ks_slot >= 0 && eng->voices[i].ks_slot < POCKI_KS_SLOTS) {
            used[eng->voices[i].ks_slot] = 1u;
        }
    }
    for (int s = 0; s < POCKI_KS_SLOTS; s++) {
        if (!used[s]) return (int8_t)s;
    }
    /* Steal oldest KS voice's slot */
    int oldest_vi = -1;
    uint64_t oldest_born = ~0ull;
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind == VOICE_PITCHED && eng->voices[i].topo == TOPO_KS &&
            eng->voices[i].ks_slot >= 0 && eng->voices[i].born_sample < oldest_born) {
            oldest_born = eng->voices[i].born_sample;
            oldest_vi = i;
        }
    }
    if (oldest_vi >= 0) {
        int8_t s = eng->voices[oldest_vi].ks_slot;
        eng->voices[oldest_vi].ks_slot = -1;
        eng->voices[oldest_vi].kind = VOICE_OFF;
        return s;
    }
    return 0;
}

void pocki_ks_init_voice(PockiEngine *eng, PockiVoice *v, const PockiCmd *c, float sr) {
    v->topo = TOPO_KS;
    const int is_elec = (c->idx == 40u); /* pluck_guitar (40) vs pluck_nylon (22) */
    pocki_voice_init_common(v, c, &eng->rng,
                            0.001f, is_elec ? 2.10f : 1.55f, 0.0f, is_elec ? 0.55f : 0.50f,
                            1u, 0.0f, 0.04f);
    v->out_gain = is_elec ? 1.38f : 1.50f;
    v->stereo_width = is_elec ? 0.24f : 0.36f;

    int8_t slot = alloc_ks_slot(eng);
    v->ks_slot = slot;
    PockiKsLine *ks = &eng->ks_pool[slot];
    pocki_memzero(ks, sizeof(*ks));
    ks->in_use = 1u;

    /* Initial string period N = sr / freq */
    float freq = 261.625565f * pocki_exp2f(v->cur_semis * (1.0f / 12.0f));
    float period_f = pocki_clampf(sr / pocki_maxf(freq, 44.0f), 8.0f, (float)(POCKI_KS_MAX_LEN - 4));
    uint32_t N = (uint32_t)period_f;
    if (N < 8u) N = 8u;
    if (N > POCKI_KS_MAX_LEN - 4u) N = POCKI_KS_MAX_LEN - 4u;

    /* Pick burst: bright plectrum steel-string attack (guitar) vs warm finger (nylon) */
    float pick_a = is_elec ? (0.62f + 0.30f * v->bright) : (0.34f + 0.24f * v->bright);
    float prev = 0.0f, mean = 0.0f;
    for (uint32_t j = 0; j < N; j++) {
        float w = pocki_noise(&eng->rng);
        prev += (w - prev) * pick_a;
        ks->buf[j] = prev;
        mean += prev;
    }
    mean /= (float)N;
    for (uint32_t j = 0; j < N; j++) {
        ks->buf[j] -= mean;
    }
    /* Pick/pickup-position comb notch (glassy Strat/Tele twang vs warm nylon) */
    uint32_t pick_off = is_elec ? (N / 7u) : (N / 5u);
    float notch_amt   = is_elec ? 0.38f : 0.12f;
    if (pick_off >= 2u) {
        for (uint32_t j = N; j > pick_off; j--) {
            ks->buf[j - 1u] -= ks->buf[j - 1u - pick_off] * notch_amt;
        }
    }
    ks->write_pos = N % POCKI_KS_MAX_LEN;

    /* Electric pickup midrange presence (~1100 Hz) vs nylon wood body (~210 Hz) */
    if (is_elec) {
        pocki_svf_init(&v->filter_l, 1100.0f, 1.35f, sr);
    } else {
        pocki_svf_init(&v->filter_l, 210.0f, 1.5f, sr);
    }
}

void pocki_ks_render_voice(PockiEngine *eng, PockiVoice *v, float *bl, float *br,
                           uint32_t frames, float sr, float dt, float fx_half_semis) {
    if (v->ks_slot < 0 || v->ks_slot >= POCKI_KS_SLOTS) {
        v->kind = VOICE_OFF;
        return;
    }
    PockiKsLine *ks = &eng->ks_pool[v->ks_slot];
    const float span_dt = (float)frames * dt;
    float wob_mod = 0.0f;
    float freq = pocki_voice_ctrl_freq(v, span_dt, fx_half_semis, &wob_mod);

    /* Fractional delay length accounting for 1-pole loop filter's ~0.5 sample phase delay */
    float delay = pocki_clampf(sr / pocki_maxf(freq, 44.0f) - 0.5f, 4.0f, (float)(POCKI_KS_MAX_LEN - 3));
    uint32_t d_int = (uint32_t)delay;
    float d_frac = delay - (float)d_int;

    /* String loop damping & feedback loss */
    const int is_elec = (v->patch_idx == 40u);
    const float bright = pocki_clampf(v->bright_now + wob_mod * 0.6f, 0.0f, 1.0f);
    const float lp_c = is_elec ? (0.64f + 0.24f * bright) : (0.44f + 0.18f * bright);
    const float fb   = is_elec ? (0.9991f + 0.0005f * bright) : (0.9988f + 0.0007f * bright);
    const float mask = (float)(POCKI_KS_MAX_LEN - 1u); (void)mask;
    const uint32_t M = POCKI_KS_MAX_LEN - 1u;

    const float atk_step = (v->attack_sec > 0.001f) ? (dt / v->attack_sec) : 1.0f;
    const float rel_step = dt / pocki_maxf(v->release_sec, 0.005f);
    const float max_dur  = pocki_clampf(v->decay_sec, 0.4f, 3.0f);
    const float gain_l = v->vel * v->out_gain * v->pan_l;
    const float gain_r = v->vel * v->out_gain * v->pan_r;

    float env = v->env;
    float age = v->age;
    uint8_t stage = v->env_stage;
    const float rel_from = v->release_from;
    uint32_t wp = ks->write_pos;
    float lp = ks->lp_state;
    float dc_x = ks->dc_x, dc_y = ks->dc_y;

    const float decay_k = is_elec ? 0.52f : 0.72f;
    float decay_env = pocki_expf(-age * decay_k);
    const float decay_mul = pocki_expf(-dt * decay_k);

    for (uint32_t n = 0; n < frames; n++) {
        age += dt;
        decay_env *= decay_mul;
        if (age >= max_dur) {
            env = 0.0f;
            v->kind = VOICE_OFF;
            break;
        }
        if (stage == ENV_ATTACK) {
            env += atk_step;
            if (env >= 1.0f) { env = 1.0f; stage = ENV_SUSTAIN; }
        } else if (stage == ENV_SUSTAIN) {
            if (env < 1.0f) env = pocki_minf(1.0f, env + dt * 125.0f);
        } else if (stage == ENV_RELEASE) {
            env -= rel_from * rel_step;
            if (env <= 0.0002f) { env = 0.0f; v->kind = VOICE_OFF; break; }
        }

        uint32_t r0 = (wp - d_int) & M;
        uint32_t r1 = (r0 - 1u) & M;
        float x = ks->buf[r0] * (1.0f - d_frac) + ks->buf[r1] * d_frac;

        /* 1-pole loop damping + DC blocker (portable flush-to-zero) */
        lp = pocki_flush_zero(lp + (x - lp) * lp_c);
        float fb_s = pocki_flush_zero(lp * fb);
        ks->buf[wp] = fb_s;
        wp = (wp + 1u) & M;

        float y = pocki_flush_zero(x - dc_x + 0.995f * dc_y);
        dc_x = x;
        dc_y = y;

        /* Electric pickup presence + tube warmth vs nylon acoustic wood body */
        float body_lp = 0.0f, body_bp = 0.0f;
        pocki_svf_step(&v->filter_l, y, &body_lp, &body_bp, NULL);
        float dry = is_elec
            ? pocki_tanhf(y * 2.85f + body_bp * 1.15f + body_lp * 0.45f)
            : pocki_tanhf(y * 3.2f + body_lp * 1.45f + body_bp * 0.85f);
        float fade = (max_dur - age < 0.04f) ? ((max_dur - age) * 25.0f) : 1.0f;
        float e = env * decay_env * fade;

        /* Subtle stereo spread */
        float spr = is_elec ? 0.14f : 0.22f;
        float out_l = (dry + body_bp * spr) * e;
        float out_r = (dry - body_bp * spr) * e;
        bl[n] += out_l * gain_l;
        br[n] += out_r * gain_r;
    }

    ks->write_pos = wp;
    ks->lp_state = lp;
    ks->dc_x = dc_x;
    ks->dc_y = dc_y;
    v->env = env;
    v->age = age;
    v->env_stage = stage;
}
