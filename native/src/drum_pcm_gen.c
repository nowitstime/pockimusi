/*
 * native/src/drum_pcm_gen.c — Startup C Pre-Renderer for 16 Acoustic Break Drums
 *
 * Ports all 16 acoustic break drum generators from `src/synth/drums_bank.lua`
 * (including RBJ biquad filters, fast recursive complex-phasor metallic partial
 * banks, round-robin noise variants, and the 60s `vintage()` room + tape chain)
 * into ~1.0 MB of `int16_t` mono PCM inside `PockiEngine::pcm_bank`.
 *
 * Uses caller-supplied `scratch8k` (eng->echo[0].l during pocki_init) so stack
 * usage stays < 4 KB (safe on WASM, Android threads, and SRAM-constrained MCUs).
 * Zero libc / libm calls.
 */

#include "pocki_internal.h"

#if POCKI_ENABLE_PCM_DRUMS

typedef struct {
    float b0, b1, b2, a1, a2;
    float x1, x2, y1, y2;
} PcmBiquad;

static void bq_init(PcmBiquad *q, int kind, float freq, float Q, float sr) {
    /* kind: 0=LP, 1=BP, 2=HP */
    float fc = pocki_clampf(freq, 20.0f, sr * 0.45f);
    float w0 = POCKI_TWO_PI * fc / sr;
    float cs = pocki_cosf(w0);
    float sn = pocki_sinf(w0);
    float alpha = sn / (2.0f * pocki_maxf(Q, 0.1f));
    float b0, b1, b2;
    if (kind == 1) {
        b0 = alpha; b1 = 0.0f; b2 = -alpha;
    } else if (kind == 2) {
        b0 = (1.0f + cs) * 0.5f; b1 = -(1.0f + cs); b2 = (1.0f + cs) * 0.5f;
    } else {
        b0 = (1.0f - cs) * 0.5f; b1 = 1.0f - cs; b2 = (1.0f - cs) * 0.5f;
    }
    float inv_a0 = 1.0f / (1.0f + alpha);
    q->b0 = b0 * inv_a0;
    q->b1 = b1 * inv_a0;
    q->b2 = b2 * inv_a0;
    q->a1 = (-2.0f * cs) * inv_a0;
    q->a2 = (1.0f - alpha) * inv_a0;
    q->x1 = q->x2 = q->y1 = q->y2 = 0.0f;
}

static inline float bq_step(PcmBiquad *q, float x) {
    float y = q->b0 * x + q->b1 * q->x1 + q->b2 * q->x2 - q->a1 * q->y1 - q->a2 * q->y2;
    q->x2 = q->x1; q->x1 = x;
    q->y2 = q->y1; q->y1 = y;
    return y;
}

/* --------------------------------------------------------------------------
 * Fast recursive damped complex-phasor bank (zero sin/exp per sample!)
 * -------------------------------------------------------------------------- */
#define PCM_MAX_PARTIALS 56

typedef struct {
    float re[PCM_MAX_PARTIALS];
    float im[PCM_MAX_PARTIALS];
    float dr[PCM_MAX_PARTIALS];
    float di[PCM_MAX_PARTIALS];
    int   count;
} MetalBank;

static void metal_init(MetalBank *mb, uint32_t seed, int count,
                       float lo, float hi, float dec_lo, float dec_hi, float sr) {
    if (count > PCM_MAX_PARTIALS) count = PCM_MAX_PARTIALS;
    mb->count = count;
    const float inv_sr = 1.0f / sr;
    const float inv_sqrt_n = 1.0f / pocki_sqrtf_nr((float)count);
    const float log_ratio = pocki_log2f(hi / lo);
    uint32_t s = seed;
    for (int i = 0; i < count; i++) {
        /* Park-Miller LCG matching drums_bank.lua metalPartials */
        s = (uint32_t)(((uint64_t)s * 16807ull) % 2147483647ull);
        float r0 = (float)s * (1.0f / 2147483647.0f);
        s = (uint32_t)(((uint64_t)s * 16807ull) % 2147483647ull);
        float r1 = (float)s * (1.0f / 2147483647.0f);
        s = (uint32_t)(((uint64_t)s * 16807ull) % 2147483647ull);
        float r2 = (float)s * (1.0f / 2147483647.0f);
        s = (uint32_t)(((uint64_t)s * 16807ull) % 2147483647ull);
        float r3 = (float)s * (1.0f / 2147483647.0f);

        float f = lo * pocki_exp2f(log_ratio * r0);
        float k = (f - lo) / (hi - lo);
        float amp = (0.35f + 1.1f * k) * (0.6f + 0.4f * r1) * inv_sqrt_n;
        float dec = dec_lo + (dec_hi - dec_lo) * k * (0.7f + 0.6f * r2);
        float ph  = r3 * POCKI_TWO_PI;
        float w   = POCKI_TWO_PI * f * inv_sr;
        float dm  = pocki_expf(-dec * inv_sr);

        mb->re[i] = amp * pocki_cosf(ph);
        mb->im[i] = amp * pocki_sinf(ph);
        mb->dr[i] = pocki_cosf(w) * dm;
        mb->di[i] = pocki_sinf(w) * dm;
    }
}

static inline float metal_step(MetalBank *mb) {
    float sum = 0.0f;
    for (int i = 0; i < mb->count; i++) {
        float r = mb->re[i], im = mb->im[i];
        sum += im;
        mb->re[i] = r * mb->dr[i] - im * mb->di[i];
        mb->im[i] = r * mb->di[i] + im * mb->dr[i];
    }
    return sum;
}

/* --------------------------------------------------------------------------
 * 60s `vintage()` room (5 early reflections + 3 dark combs) + tape chain
 * Scratch layout inside scratch8k (>= 8192 floats):
 *   [0..2047]    early reflection line (2048 floats, mask 2047)
 *   [2048..3583] comb 0 (max 1536)
 *   [3584..5631] comb 1 (max 2048)
 *   [5632..7679] comb 2 (max 2048)
 * -------------------------------------------------------------------------- */
typedef struct {
    float *line;
    float *c_buf[3];
    uint32_t c_len[3];
    uint32_t c_idx[3];
    float    c_lp[3];
    uint32_t pos;
    uint32_t taps[5];
    float    tap_g[5];
    PcmBiquad lp_a, lp_b, hp;
    float room, drive, out;
} VintageState;

static void vintage_init(VintageState *vs, float *scratch8k, float sr,
                         float lp_hz, float room, float drive, float out) {
    pocki_memzero(scratch8k, 8192u * sizeof(float));
    vs->line     = scratch8k;
    vs->c_buf[0] = scratch8k + 2048u;
    vs->c_buf[1] = scratch8k + 3584u;
    vs->c_buf[2] = scratch8k + 5632u;

    vs->c_len[0] = (uint32_t)(0.0297f * sr); if (vs->c_len[0] > 1535u) vs->c_len[0] = 1535u;
    vs->c_len[1] = (uint32_t)(0.0371f * sr); if (vs->c_len[1] > 2047u) vs->c_len[1] = 2047u;
    vs->c_len[2] = (uint32_t)(0.0411f * sr); if (vs->c_len[2] > 2047u) vs->c_len[2] = 2047u;
    vs->c_idx[0] = vs->c_idx[1] = vs->c_idx[2] = 0u;
    vs->c_lp[0]  = vs->c_lp[1]  = vs->c_lp[2]  = 0.0f;
    vs->pos = 0u;

    static const float t_sec[5] = { 0.0071f, 0.0113f, 0.0167f, 0.0229f, 0.0311f };
    static const float t_amp[5] = { 0.32f, 0.24f, 0.20f, 0.15f, 0.11f };
    for (int k = 0; k < 5; k++) {
        uint32_t d = (uint32_t)(t_sec[k] * sr);
        if (d >= 2047u) d = 2047u;
        vs->taps[k] = d;
        vs->tap_g[k] = t_amp[k];
    }
    bq_init(&vs->lp_a, 0, lp_hz, 0.6f, sr);
    bq_init(&vs->lp_b, 0, lp_hz * 1.3f, 0.6f, sr);
    bq_init(&vs->hp,   2, 45.0f, 0.7f, sr);
    vs->room  = room;
    vs->drive = drive;
    vs->out   = out;
}

static inline float vintage_step(VintageState *vs, float dry) {
    vs->pos = (vs->pos + 1u) & 2047u;
    vs->line[vs->pos] = dry;
    float early = 0.0f;
    for (int k = 0; k < 5; k++) {
        early += vs->line[(vs->pos - vs->taps[k]) & 2047u] * vs->tap_g[k];
    }
    float tail = 0.0f;
    for (int c = 0; c < 3; c++) {
        uint32_t i = vs->c_idx[c] + 1u;
        if (i >= vs->c_len[c]) i = 0u;
        vs->c_idx[c] = i;
        float y = vs->c_buf[c][i];
        vs->c_lp[c] += (y - vs->c_lp[c]) * 0.35f;
        vs->c_buf[c][i] = dry + vs->c_lp[c] * 0.62f;
        tail += y;
    }
    float x = dry + (early * 0.8f + tail * 0.22f) * vs->room;
    x = bq_step(&vs->hp, bq_step(&vs->lp_b, bq_step(&vs->lp_a, x)));
    return pocki_tanhf(x * vs->drive) * vs->out;
}

static inline int16_t to_i16(float s) {
    s = pocki_clampf(s, -1.0f, 1.0f);
    return (int16_t)(s * 32767.0f);
}

static int16_t *alloc_pcm(PockiPcmBank *bank, uint16_t drum_idx, uint8_t var_i, uint32_t len) {
    if (drum_idx > POCKI_NUM_DRUMS || var_i >= 3u) return NULL;
    if (bank->used_samples + len > POCKI_PCM_POOL_SAMPLES) return NULL;
    uint32_t off = bank->used_samples;
    bank->used_samples += len;
    PockiPcmSlot *sl = &bank->slots[drum_idx];
    sl->offset[var_i] = off;
    sl->length[var_i] = len;
    if (var_i + 1u > sl->variant_count) sl->variant_count = var_i + 1u;
    return &bank->pool[off];
}

static inline float end_fade(float t, float dur, float fade_s) {
    float rem = dur - t;
    return (rem < fade_s) ? pocki_clampf(rem / fade_s, 0.0f, 1.0f) : 1.0f;
}

/* Cap PCM synthesis rate at 44.1 kHz so all 16 acoustic drums (~11.40 s,
 * ~502,740 samples) always fit inside POCKI_PCM_POOL_SAMPLES (524,288) at
 * 48/96/192 kHz. voice_drum.c resamples via pcm_step *= pcm_sr / sr. */
static inline float pcm_synth_sr(float sample_rate) {
    return (sample_rate > 44100.0f) ? 44100.0f : sample_rate;
}

/* --------------------------------------------------------------------------
 * Render each of the 16 acoustic break drums into bank->pool
 * -------------------------------------------------------------------------- */
void pocki_pcm_bank_init(PockiPcmBank *bank, float req_sr, float *scratch8k) {
    if (!bank || !scratch8k) return;
    if (bank->magic == POCKI_PCM_MAGIC && bank->sr == req_sr) return;

    pocki_memzero(bank->slots, sizeof(bank->slots));
    bank->used_samples = 0u;
    bank->sr = req_sr;
    const float sr = pcm_synth_sr(req_sr);
    const float dt = 1.0f / sr;
    uint32_t rng = 0x51A7BEEFu;
    VintageState vs;
    MetalBank mb;

    /* 6. kick_funk (0.32s, 1 variant) */
    {
        const float dur = 0.32f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 6u, 0u, N);
        if (dst) {
            vintage_init(&vs, scratch8k, sr, 7000.0f, 0.30f, 1.80f, 0.78f);
            PcmBiquad b_knock, b_box;
            bq_init(&b_knock, 1, 1800.0f, 1.1f, sr);
            bq_init(&b_box,   1, 190.0f,  2.0f, sr);
            float ph1 = 0.0f, ph2 = 0.0f;
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float f = 64.0f + 52.0f * pocki_expf(-t * 38.0f);
                ph1 += POCKI_TWO_PI * f * dt;
                ph2 += POCKI_TWO_PI * f * 1.52f * dt;
                float thud = (pocki_sinf(ph1) + 0.35f * pocki_sinf(ph2) * pocki_expf(-t * 30.0f)) * pocki_expf(-t * 13.0f);
                float box  = bq_step(&b_box, nz) * pocki_expf(-t * 30.0f) * 2.2f;
                float knk  = bq_step(&b_knock, nz) * pocki_expf(-t * 160.0f) * 1.8f;
                float dry  = (thud * 1.1f + box + knk) * pocki_clampf(t * 1250.0f, 0.0f, 1.0f);
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.03f));
            }
        }
    }

    /* 12. snare_funk (0.40s, 3 variants) */
    {
        static const float m_rat[8] = { 1.00f, 1.59f, 2.14f, 2.30f, 2.65f, 2.92f, 3.16f, 3.50f };
        static const float m_amp[8] = { 1.00f, 0.70f, 0.70f, 0.62f, 0.50f, 0.44f, 0.36f, 0.30f };
        static const float m_dec[8] = { 22.0f, 28.0f, 34.0f, 36.0f, 42.0f, 46.0f, 50.0f, 56.0f };
        const float dur = 0.40f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 3u; v++) {
            int16_t *dst = alloc_pcm(bank, 12u, v, N);
            if (!dst) continue;
            vintage_init(&vs, scratch8k, sr, 8500.0f, 0.45f, 1.60f, 0.62f);
            PcmBiquad b_crk, b_w1, b_w2, b_w3;
            bq_init(&b_crk, 1, 1100.0f, 0.7f, sr);
            bq_init(&b_w1,  1, 2600.0f, 0.7f, sr);
            bq_init(&b_w2,  1, 4600.0f, 0.9f, sr);
            bq_init(&b_w3,  0, 3000.0f, 0.5f, sr);
            float ph[8] = {0};
            float env_m[8], mul_m[8];
            for (int k = 0; k < 8; k++) { env_m[k] = m_amp[k]; mul_m[k] = pocki_expf(-m_dec[k] * dt); }
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float f0 = 232.0f * (1.0f + 0.07f * pocki_expf(-t * 45.0f));
                float head = 0.0f;
                for (int k = 0; k < 8; k++) {
                    ph[k] += POCKI_TWO_PI * f0 * m_rat[k] * dt;
                    if (ph[k] > POCKI_TWO_PI) ph[k] -= POCKI_TWO_PI;
                    head += pocki_sinf(ph[k]) * env_m[k];
                    env_m[k] *= mul_m[k];
                }
                head *= 0.55f;
                float crack = bq_step(&b_crk, nz) * pocki_expf(-t * 70.0f) * 3.4f;
                float buzz = 0.55f + 0.45f * pocki_minf(1.0f, pocki_fabsf(head) * 2.0f);
                float wenv = pocki_clampf((t - 0.001f) * 333.3f, 0.0f, 1.0f)
                           * (0.7f * pocki_expf(-t * 17.0f) + 0.3f * pocki_expf(-t * 7.5f));
                float wires = (bq_step(&b_w1, nz) * 1.5f + bq_step(&b_w2, nz) * 0.9f + bq_step(&b_w3, nz) * 0.6f) * wenv * buzz;
                float dry = (head + crack + wires * 1.25f) * pocki_clampf(t * 1666.0f, 0.0f, 1.0f);
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.03f));
            }
        }
    }

    /* 16. hat_acoustic (0.14s, 3 variants) */
    {
        const float dur = 0.14f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 3u; v++) {
            int16_t *dst = alloc_pcm(bank, 16u, v, N);
            if (!dst) continue;
            vintage_init(&vs, scratch8k, sr, 10500.0f, 0.30f, 1.30f, 0.55f);
            /* Same physical hi-hat partials across variants; fresh noise gives organic stick variation */
            metal_init(&mb, 4242u, 28, 2600.0f, 11000.0f, 40.0f, 90.0f, sr);
            PcmBiquad b_bp, b_tip;
            bq_init(&b_bp,  1, 6800.0f, 0.8f, sr);
            bq_init(&b_tip, 1, 3200.0f, 1.2f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float tss = (metal_step(&mb) * 1.6f + bq_step(&b_bp, nz) * 0.55f) * pocki_expf(-t * 42.0f);
                float tip = bq_step(&b_tip, nz) * pocki_expf(-t * 320.0f) * 1.8f;
                float dry = (tss + tip) * pocki_clampf(t * 2000.0f, 0.0f, 1.0f);
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.025f));
            }
        }
    }

    /* 17. hat_half (0.32s, 3 variants) */
    {
        const float dur = 0.32f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 3u; v++) {
            int16_t *dst = alloc_pcm(bank, 17u, v, N);
            if (!dst) continue;
            vintage_init(&vs, scratch8k, sr, 10000.0f, 0.35f, 1.30f, 0.48f);
            metal_init(&mb, 777u, 30, 2400.0f, 10500.0f, 9.0f, 20.0f, sr);
            PcmBiquad b_bp;
            bq_init(&b_bp, 1, 6000.0f, 0.7f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float slosh = 1.0f + 0.35f * pocki_sinf(POCKI_TWO_PI * 26.0f * t) * pocki_expf(-t * 6.0f);
                float wash = (metal_step(&mb) * 1.5f + bq_step(&b_bp, nz) * 0.5f) * slosh;
                float env = pocki_clampf(t * 500.0f, 0.0f, 1.0f)
                          * (0.6f * pocki_expf(-t * 14.0f) + 0.4f * pocki_expf(-t * 6.0f));
                dst[i] = to_i16(vintage_step(&vs, wash * env) * end_fade(t, dur, 0.03f));
            }
        }
    }

    /* 18. hat_pedal (0.10s, 3 variants) */
    {
        const float dur = 0.10f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 3u; v++) {
            int16_t *dst = alloc_pcm(bank, 18u, v, N);
            if (!dst) continue;
            vintage_init(&vs, scratch8k, sr, 9000.0f, 0.30f, 1.20f, 0.75f);
            PcmBiquad b1, b2;
            bq_init(&b1, 1, 1500.0f, 1.0f, sr);
            bq_init(&b2, 1, 5200.0f, 0.9f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float chick = bq_step(&b1, nz) * 1.4f + bq_step(&b2, nz) * 0.7f;
                float dry = chick * pocki_clampf(t * 333.3f, 0.0f, 1.0f) * pocki_expf(-t * 55.0f);
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.02f));
            }
        }
    }

    /* 21. cym_ride_ac (1.00s, 2 variants) */
    {
        const float dur = 1.00f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 2u; v++) {
            int16_t *dst = alloc_pcm(bank, 21u, v, N);
            if (!dst) continue;
            vintage_init(&vs, scratch8k, sr, 8500.0f, 0.40f, 1.25f, 0.55f);
            /* Same physical ride cymbal partials across variants; fresh stick/wash noise per hit */
            metal_init(&mb, 9001u, 46, 2000.0f, 9500.0f, 3.0f, 8.0f, sr);
            PcmBiquad b_tick, b_wash;
            bq_init(&b_tick, 1, 3800.0f, 1.0f, sr);
            bq_init(&b_wash, 1, 5000.0f, 0.5f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float nz = pocki_noise(&rng);
                float cloud = metal_step(&mb) * 1.7f;
                float wash = bq_step(&b_wash, nz) * 0.10f * pocki_expf(-t * 3.5f);
                float tick = bq_step(&b_tick, nz) * pocki_expf(-t * 150.0f) * 1.2f;
                float dry = (cloud + wash + tick) * pocki_clampf(t * 1250.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.12f);
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.03f));
            }
        }
    }

    /* 22. cym_bell (0.80s, 1 variant) */
    {
        static const float b_f[5] = { 812.0f, 1243.0f, 2297.0f, 3412.0f, 4630.0f };
        static const float b_a[5] = { 0.45f, 0.30f, 0.26f, 0.16f, 0.10f };
        static const float b_d[5] = { 3.5f, 4.0f, 4.5f, 5.5f, 7.0f };
        const float dur = 0.80f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 22u, 0u, N);
        if (dst) {
            PcmBiquad hp; bq_init(&hp, 2, 6000.0f, 0.7f, sr);
            float ph[5] = {0}, em[5], mm[5];
            for (int k = 0; k < 5; k++) { em[k] = b_a[k]; mm[k] = pocki_expf(-b_d[k] * dt); }
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float s = 0.0f;
                for (int k = 0; k < 5; k++) {
                    ph[k] += POCKI_TWO_PI * b_f[k] * dt;
                    if (ph[k] > POCKI_TWO_PI) ph[k] -= POCKI_TWO_PI;
                    s += pocki_sinf(ph[k]) * em[k];
                    em[k] *= mm[k];
                }
                s += bq_step(&hp, pocki_noise(&rng)) * 0.25f * pocki_expf(-t * 30.0f);
                float env = pocki_clampf(t * 1666.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.10f);
                dst[i] = to_i16(pocki_clampf(s * env * 0.65f, -0.95f, 0.95f));
            }
        }
    }

    /* 23. cym_crash_ac (1.40s, 1 variant) */
    {
        const float dur = 1.40f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 23u, 0u, N);
        if (dst) {
            vintage_init(&vs, scratch8k, sr, 9000.0f, 0.35f, 1.25f, 0.50f);
            metal_init(&mb, 31337u, 52, 1500.0f, 10000.0f, 2.2f, 5.0f, sr);
            PcmBiquad bp; bq_init(&bp, 1, 5200.0f, 0.6f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float splash = bq_step(&bp, pocki_noise(&rng)) * (0.5f * pocki_expf(-t * 9.0f) + 0.12f * pocki_expf(-t * 2.5f));
                float env = pocki_clampf(t * 333.3f, 0.0f, 1.0f) * end_fade(t, dur, 0.15f);
                float dry = (metal_step(&mb) * 1.6f + splash) * env;
                dst[i] = to_i16(vintage_step(&vs, dry) * end_fade(t, dur, 0.03f));
            }
        }
    }

    /* 28. perc_tamb (0.24s, 3 variants) */
    {
        static const float z_f[4] = { 5230.0f, 6870.0f, 8410.0f, 10120.0f };
        static const float z_a[4] = { 0.10f, 0.09f, 0.08f, 0.06f };
        static const float z_d[4] = { 18.0f, 20.0f, 22.0f, 26.0f };
        const float dur = 0.24f;
        const uint32_t N = (uint32_t)(dur * sr);
        for (uint8_t v = 0; v < 3u; v++) {
            int16_t *dst = alloc_pcm(bank, 28u, v, N);
            if (!dst) continue;
            PcmBiquad bp; bq_init(&bp, 1, 7600.0f, 1.4f, sr);
            float ph[4] = {0}, em[4], mm[4];
            for (int k = 0; k < 4; k++) { em[k] = z_a[k]; mm[k] = pocki_expf(-z_d[k] * dt); }
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float shake = pocki_expf(-t * 16.0f);
                if (t > 0.011f) shake += 0.6f * pocki_expf(-(t - 0.011f) * 30.0f);
                if (t > 0.024f) shake += 0.4f * pocki_expf(-(t - 0.024f) * 34.0f);
                float zp = 0.0f;
                for (int k = 0; k < 4; k++) {
                    ph[k] += POCKI_TWO_PI * z_f[k] * dt;
                    if (ph[k] > POCKI_TWO_PI) ph[k] -= POCKI_TWO_PI;
                    zp += pocki_sinf(ph[k]) * em[k];
                    em[k] *= mm[k];
                }
                float s = (bq_step(&bp, pocki_noise(&rng)) * 1.6f + zp) * shake;
                float env = pocki_clampf(t * 1000.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.03f);
                dst[i] = to_i16(pocki_clampf(s * env * 0.55f, -0.95f, 0.95f));
            }
        }
    }

    /* 29. perc_sidestick (0.12s, 1 variant) */
    {
        const float dur = 0.12f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 29u, 0u, N);
        if (dst) {
            PcmBiquad bp; bq_init(&bp, 1, 1600.0f, 2.5f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float knock = pocki_sinf(POCKI_TWO_PI * 520.0f * t) * pocki_expf(-t * 48.0f) * 0.5f
                            + pocki_sinf(POCKI_TWO_PI * 1140.0f * t) * pocki_expf(-t * 70.0f) * 0.35f;
                float click = bq_step(&bp, pocki_noise(&rng)) * pocki_expf(-t * 120.0f) * 2.0f;
                float env = pocki_clampf(t * 2500.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.02f);
                dst[i] = to_i16(pocki_tanhf((knock + click) * env * 1.4f) * 0.84f);
            }
        }
    }

    /* 32. tom_high (0.36s, f0=196) & 33. tom_low (0.48s, f0=108) */
    {
        static const uint16_t t_idx[2] = { 32u, 33u };
        static const float t_f0[2]  = { 196.0f, 108.0f };
        static const float t_dur[2] = { 0.36f, 0.48f };
        static const float t_dec[2] = { 9.0f, 7.0f };
        for (int m = 0; m < 2; m++) {
            const float dur = t_dur[m];
            const uint32_t N = (uint32_t)(dur * sr);
            int16_t *dst = alloc_pcm(bank, t_idx[m], 0u, N);
            if (!dst) continue;
            PcmBiquad st; bq_init(&st, 1, 2600.0f, 0.8f, sr);
            float p1 = 0.0f, p2 = 0.0f;
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float drop = pocki_expf(-t * 18.0f);
                p1 += POCKI_TWO_PI * t_f0[m] * (1.0f + 0.12f * drop) * dt;
                p2 += POCKI_TWO_PI * t_f0[m] * 1.59f * (1.0f + 0.08f * drop) * dt;
                float skin = pocki_sinf(p1) * pocki_expf(-t * t_dec[m])
                           + pocki_sinf(p2) * 0.30f * pocki_expf(-t * t_dec[m] * 1.8f);
                float hit = bq_step(&st, pocki_noise(&rng)) * pocki_expf(-t * 90.0f) * 1.2f;
                float env = pocki_clampf(t * 1250.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.05f);
                dst[i] = to_i16(pocki_tanhf((skin + hit) * env * 1.3f) * 0.86f);
            }
        }
    }

    /* 34. bongo_high (0.16s, 2 vars) & 35. bongo_low (0.20s, 2 vars) */
    {
        static const uint16_t b_idx[2] = { 34u, 35u };
        static const float b_f0[2]  = { 432.0f, 298.0f };
        static const float b_dur[2] = { 0.16f, 0.20f };
        for (int m = 0; m < 2; m++) {
            const float dur = b_dur[m];
            const uint32_t N = (uint32_t)(dur * sr);
            for (uint8_t v = 0; v < 2u; v++) {
                int16_t *dst = alloc_pcm(bank, b_idx[m], v, N);
                if (!dst) continue;
                PcmBiquad slp; bq_init(&slp, 1, 3200.0f, 1.0f, sr);
                float p = 0.0f;
                for (uint32_t i = 0; i < N; i++) {
                    float t = (float)i * dt;
                    p += POCKI_TWO_PI * b_f0[m] * (1.0f + 0.10f * pocki_expf(-t * 40.0f)) * dt;
                    float skin = (pocki_sinf(p) + 0.25f * pocki_sinf(p * 2.3f) * pocki_expf(-t * 40.0f)) * pocki_expf(-t * 22.0f);
                    float hit = bq_step(&slp, pocki_noise(&rng)) * pocki_expf(-t * 160.0f) * 1.4f;
                    float env = pocki_clampf(t * 1666.0f, 0.0f, 1.0f) * end_fade(t, dur, 0.03f);
                    dst[i] = to_i16(pocki_tanhf((skin + hit) * env * 1.3f) * 0.84f);
                }
            }
        }
    }

    /* 39. fx_revsnare (0.50s, 1 variant) */
    {
        const float dur = 0.50f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 39u, 0u, N);
        if (dst) {
            PcmBiquad bp; bq_init(&bp, 1, 4200.0f, 0.6f, sr);
            for (uint32_t i = 0; i < N; i++) {
                float t = (float)i * dt;
                float r = dur - t;
                float shell = pocki_sinf(POCKI_TWO_PI * 200.0f * r) * pocki_expf(-r * 20.0f) * 0.7f;
                float wire = bq_step(&bp, pocki_noise(&rng)) * (0.7f * pocki_expf(-r * 9.0f) + 0.3f * pocki_expf(-r * 3.5f)) * 2.2f;
                float env = pocki_clampf(t * 50.0f, 0.0f, 1.0f) * pocki_clampf(r * 250.0f, 0.0f, 1.0f);
                dst[i] = to_i16(pocki_tanhf((shell + wire) * env * 1.3f) * 0.84f);
            }
        }
    }

    /* 40. fx_revcym (1.10s, 1 variant) — render metallic phasors forward, store reversed! */
    {
        const float dur = 1.10f;
        const uint32_t N = (uint32_t)(dur * sr);
        int16_t *dst = alloc_pcm(bank, 40u, 0u, N);
        if (dst) {
            metal_init(&mb, 31337u, 52, 1500.0f, 10000.0f, 2.2f, 5.0f, sr);
            PcmBiquad hp; bq_init(&hp, 2, 4200.0f, 0.6f, sr);
            for (uint32_t i = 0; i < N; i++) {
                /* r increases from 0 -> dur; write backwards to dst[N - 1 - i] */
                float r = (float)i * dt;
                float t = dur - r;
                float m = metal_step(&mb) * 1.4f;
                float n = bq_step(&hp, pocki_noise(&rng)) * 0.9f;
                float env = (0.6f * pocki_expf(-r * 4.5f) + 0.4f * pocki_expf(-r * 1.8f))
                          * pocki_clampf(t * 20.0f, 0.0f, 1.0f) * pocki_clampf(r * 166.7f, 0.0f, 1.0f);
                dst[N - 1u - i] = to_i16(pocki_clampf((n + m) * env * 0.85f, -0.95f, 0.95f));
            }
        }
    }

    pocki_memzero(scratch8k, 8192u * sizeof(float));
    bank->magic = POCKI_PCM_MAGIC;
}

#else

void pocki_pcm_bank_init(PockiPcmBank *bank, float sr, float *scratch8k) {
    (void)scratch8k;
    if (!bank) return;
    pocki_memzero(bank->slots, sizeof(bank->slots));
    bank->sr = sr;
    bank->used_samples = 0u;
    bank->magic = POCKI_PCM_MAGIC;
}

#endif /* POCKI_ENABLE_PCM_DRUMS */

/* --------------------------------------------------------------------------
 * The bank as one blob, to keep between launches (rendering it is most of
 * pocki_init: ~0.25 s on a Cortex-A53). The host saves what export gives
 * after a first init and hands it to import on a fresh arena BEFORE
 * pocki_init, which then keeps the bank instead of rendering it again.
 * The blob only goes back into the same library build (the host keys it on
 * the build), so the layout needs no versioning beyond the header; the
 * checksum catches a file cut short by a power-off mid-write.
 * -------------------------------------------------------------------------- */

#define POCKI_PCM_BLOB_MAGIC   0x4B424B50u /* "PKBK" */
#define POCKI_PCM_BLOB_VERSION 1u

typedef struct {
    uint32_t magic;
    uint32_t version;
    float    sr;
    uint32_t used_samples;
    uint32_t slots_bytes;
    uint32_t sum;          /* FNV-1a over the slots and samples that follow */
} PockiPcmBlobHeader;

static uint32_t blob_sum(const uint8_t *p, uint32_t n, uint32_t h) {
    for (uint32_t i = 0; i < n; i++) {
        h ^= p[i];
        h *= 16777619u;
    }
    return h;
}

static void blob_copy(uint8_t *dst, const uint8_t *src, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) dst[i] = src[i];
}

uint32_t pocki_pcm_bank_blob_size(const PockiEngine *eng) {
    if (!eng || !POCKI_ENABLE_PCM_DRUMS || eng->pcm_bank.magic != POCKI_PCM_MAGIC) return 0u;
    return (uint32_t)(sizeof(PockiPcmBlobHeader) + sizeof(eng->pcm_bank.slots)
                      + eng->pcm_bank.used_samples * sizeof(int16_t));
}

uint32_t pocki_pcm_bank_export(const PockiEngine *eng, void *out, uint32_t cap) {
    const uint32_t total = pocki_pcm_bank_blob_size(eng);
    if (total == 0u || !out || cap < total) return 0u;
    const PockiPcmBank *bank = &eng->pcm_bank;
    uint8_t *o = (uint8_t *)out;
    PockiPcmBlobHeader h;
    h.magic        = POCKI_PCM_BLOB_MAGIC;
    h.version      = POCKI_PCM_BLOB_VERSION;
    h.sr           = bank->sr;
    h.used_samples = bank->used_samples;
    h.slots_bytes  = (uint32_t)sizeof(bank->slots);
    h.sum          = 0u;
    uint8_t *slots = o + sizeof(h);
    /* PockiPcmBank is immutable after init (drum_rr_cursor lives on PockiEngine),
     * so copying directly is free of any data race with the render thread. */
    blob_copy(slots, (const uint8_t *)bank->slots, h.slots_bytes);
    const uint32_t pool_bytes = h.used_samples * (uint32_t)sizeof(int16_t);
    blob_copy(slots + h.slots_bytes, (const uint8_t *)bank->pool, pool_bytes);
    h.sum = blob_sum(slots, h.slots_bytes + pool_bytes, 2166136261u);
    blob_copy(o, (const uint8_t *)&h, (uint32_t)sizeof(h));
    return total;
}

int pocki_pcm_bank_import(PockiEngine *eng, const void *blob, uint32_t len, float sample_rate) {
    if (!eng || !blob || !POCKI_ENABLE_PCM_DRUMS || len < sizeof(PockiPcmBlobHeader)) return 0;
    PockiPcmBank *bank = &eng->pcm_bank;
    const uint8_t *b = (const uint8_t *)blob;
    PockiPcmBlobHeader h;
    blob_copy((uint8_t *)&h, b, (uint32_t)sizeof(h));
    if (h.magic != POCKI_PCM_BLOB_MAGIC || h.version != POCKI_PCM_BLOB_VERSION) return 0;
    if (h.sr != sample_rate || h.slots_bytes != (uint32_t)sizeof(bank->slots)) return 0;
    if (h.used_samples > (uint32_t)(sizeof(bank->pool) / sizeof(int16_t))) return 0;
    const uint32_t pool_bytes = h.used_samples * (uint32_t)sizeof(int16_t);
    if (len != (uint32_t)sizeof(h) + h.slots_bytes + pool_bytes) return 0;
    const uint8_t *slots = b + sizeof(h);
    if (blob_sum(slots, h.slots_bytes + pool_bytes, 2166136261u) != h.sum) return 0;
    /* every sample a slot points at must be inside the bank */
    PockiPcmSlot tmp[POCKI_NUM_DRUMS + 1];
    blob_copy((uint8_t *)tmp, slots, h.slots_bytes);
    for (uint32_t i = 0; i <= POCKI_NUM_DRUMS; i++) {
        if (tmp[i].variant_count > 3u) return 0;
        for (uint32_t v = 0; v < tmp[i].variant_count; v++) {
            if (tmp[i].offset[v] > h.used_samples ||
                tmp[i].length[v] > h.used_samples - tmp[i].offset[v]) return 0;
        }
        tmp[i]._reserved = 0u;
    }
    blob_copy((uint8_t *)bank->slots, (const uint8_t *)tmp, h.slots_bytes);
    blob_copy((uint8_t *)bank->pool, slots + h.slots_bytes, pool_bytes);
    pocki_memzero((uint8_t *)bank->pool + pool_bytes, sizeof(bank->pool) - pool_bytes);
    bank->used_samples = h.used_samples;
    bank->sr = sample_rate;
    bank->magic = POCKI_PCM_MAGIC;
    return 1;
}

int pocki_pcm_bank_copy(PockiEngine *dst, const PockiEngine *src, float sample_rate) {
    if (!dst || !src || dst == src || !POCKI_ENABLE_PCM_DRUMS) return 0;
    const PockiPcmBank *sb = &src->pcm_bank;
    if (sb->magic != POCKI_PCM_MAGIC || sb->sr != sample_rate) return 0;
    if (sb->used_samples > (uint32_t)(sizeof(sb->pool) / sizeof(int16_t))) return 0;
    PockiPcmBank *db = &dst->pcm_bank;
    const uint32_t pool_bytes = sb->used_samples * (uint32_t)sizeof(int16_t);
    blob_copy((uint8_t *)db->slots, (const uint8_t *)sb->slots, (uint32_t)sizeof(db->slots));
    blob_copy((uint8_t *)db->pool, (const uint8_t *)sb->pool, pool_bytes);
    pocki_memzero((uint8_t *)db->pool + pool_bytes, sizeof(db->pool) - pool_bytes);
    db->used_samples = sb->used_samples;
    db->sr = sample_rate;
    db->magic = POCKI_PCM_MAGIC;
    return 1;
}
