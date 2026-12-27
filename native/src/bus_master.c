/*
 * native/src/bus_master.c — Shared Stereo Hall Reverb, Master Live FX & Limiter (Phase N4)
 *
 * Implements:
 *   - Shared stereo hall reverb send (18 ms pre-delay, 110 Hz input HPF,
 *     stereo cross-coupled 4+4 damped combs, 3+3 allpass diffusers, portable FTZ)
 *   - Master Live FX:
 *       • fxLowPass  (R2+LEFT):  smooth resonant SVF LP sweep (18 kHz -> 220 Hz)
 *       • fxBitcrush (R2+RIGHT): true stereo S&H decimation + 5-bit quantization
 *                                with click-free wet crossfade
 *       • fxHalfSpeed (R2+DOWN): smooth pitch glide state updated in engine.c
 *   - Master volume x Song fadeGain (click-free smoothed) + gentle bus saturation
 *   - True 2.18 ms lookahead brickwall limiter (-0.3 dBFS = 0.966 ceiling)
 *   - True RMS + peak master meters
 *
 * Zero malloc / zero libc / portable denormal protection.
 */

#include "pocki_internal.h"

/* The four damped combs of one channel, run side by side in one 4-lane vector
 * (each comb's own feedback is serial, so one comb at a time leaves the CPU
 * waiting on every sample). Lane k does the same operations in the same order
 * as a scalar comb would, and out = ((y0 + y1) + y2) + y3, so the output is
 * bit-identical to running them one after another. */
typedef float   PockiV4  __attribute__((vector_size(16)));
typedef int32_t PockiV4i __attribute__((vector_size(16)));

static inline PockiV4 v4_load(const float *p) {
    PockiV4 v;
    __builtin_memcpy(&v, p, sizeof v);
    return v;
}
static inline void v4_store(float *p, PockiV4 v) { __builtin_memcpy(p, &v, sizeof v); }

/* pocki_flush_zero, per lane: |x| < 1e-15 becomes 0, NaN stays NaN */
static inline PockiV4 v4_flush_zero(PockiV4 x) {
    const PockiV4i absmask = { 0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff };
    const PockiV4  tiny    = { 1e-15f, 1e-15f, 1e-15f, 1e-15f };
    PockiV4i small = (PockiV4)((PockiV4i)x & absmask) < tiny;
    return (PockiV4)((PockiV4i)x & ~small);
}

#define V4_TRANSPOSE(a, b, c, d) do {                              \
    PockiV4 ab_lo = __builtin_shufflevector(a, b, 0, 4, 1, 5);     \
    PockiV4 ab_hi = __builtin_shufflevector(a, b, 2, 6, 3, 7);     \
    PockiV4 cd_lo = __builtin_shufflevector(c, d, 0, 4, 1, 5);     \
    PockiV4 cd_hi = __builtin_shufflevector(c, d, 2, 6, 3, 7);     \
    a = __builtin_shufflevector(ab_lo, cd_lo, 0, 1, 4, 5);         \
    b = __builtin_shufflevector(ab_lo, cd_lo, 2, 3, 6, 7);         \
    c = __builtin_shufflevector(ab_hi, cd_hi, 0, 1, 4, 5);         \
    d = __builtin_shufflevector(ab_hi, cd_hi, 2, 3, 6, 7);         \
} while (0)

static void comb_bank4(float *const buf[4], const uint32_t len[4],
                       uint32_t *const idx_io[4], float *const lp_io[4],
                       const float *feed, float *out, uint32_t frames,
                       float fb, float damp) {
    uint32_t i0 = *idx_io[0], i1 = *idx_io[1], i2 = *idx_io[2], i3 = *idx_io[3];
    PockiV4 lpv = { *lp_io[0], *lp_io[1], *lp_io[2], *lp_io[3] };
    const float one_m_damp = 1.0f - damp;
    uint32_t n = 0;
    while (n < frames) {
        /* up to where the first of the four buffers wraps */
        uint32_t run = frames - n;
        if (len[0] - i0 < run) run = len[0] - i0;
        if (len[1] - i1 < run) run = len[1] - i1;
        if (len[2] - i2 < run) run = len[2] - i2;
        if (len[3] - i3 < run) run = len[3] - i3;
        float *b0 = buf[0] + i0, *b1 = buf[1] + i1, *b2 = buf[2] + i2, *b3 = buf[3] + i3;
        uint32_t k = 0;
        for (; k + 4u <= run; k += 4u) {
            PockiV4 y0 = v4_load(b0 + k), y1 = v4_load(b1 + k);
            PockiV4 y2 = v4_load(b2 + k), y3 = v4_load(b3 + k);
            v4_store(out + n + k, ((y0 + y1) + y2) + y3);
            V4_TRANSPOSE(y0, y1, y2, y3);       /* now y0 = sample 0 of each comb */
            const float *f = feed + n + k;
            lpv = v4_flush_zero(y0 * one_m_damp + lpv * damp);
            y0  = v4_flush_zero(f[0] + lpv * fb);
            lpv = v4_flush_zero(y1 * one_m_damp + lpv * damp);
            y1  = v4_flush_zero(f[1] + lpv * fb);
            lpv = v4_flush_zero(y2 * one_m_damp + lpv * damp);
            y2  = v4_flush_zero(f[2] + lpv * fb);
            lpv = v4_flush_zero(y3 * one_m_damp + lpv * damp);
            y3  = v4_flush_zero(f[3] + lpv * fb);
            V4_TRANSPOSE(y0, y1, y2, y3);
            v4_store(b0 + k, y0);
            v4_store(b1 + k, y1);
            v4_store(b2 + k, y2);
            v4_store(b3 + k, y3);
        }
        for (; k < run; k++) {
            PockiV4 y = { b0[k], b1[k], b2[k], b3[k] };
            out[n + k] = ((y[0] + y[1]) + y[2]) + y[3];
            lpv = v4_flush_zero(y * one_m_damp + lpv * damp);
            y   = v4_flush_zero(feed[n + k] + lpv * fb);
            b0[k] = y[0]; b1[k] = y[1]; b2[k] = y[2]; b3[k] = y[3];
        }
        n += run;
        if ((i0 += run) >= len[0]) i0 = 0u;
        if ((i1 += run) >= len[1]) i1 = 0u;
        if ((i2 += run) >= len[2]) i2 = 0u;
        if ((i3 += run) >= len[3]) i3 = 0u;
    }
    *idx_io[0] = i0; *idx_io[1] = i1; *idx_io[2] = i2; *idx_io[3] = i3;
    *lp_io[0] = lpv[0]; *lp_io[1] = lpv[1]; *lp_io[2] = lpv[2]; *lp_io[3] = lpv[3];
}

/* The delay is far longer than a span (<=64), so between wraps nothing read here
 * was written here: split at the wrap and the inner loop vectorizes. */
static void allpass_block(float *restrict buf, uint32_t len, uint32_t *idx_io,
                          float *restrict io, uint32_t frames) {
    uint32_t i = *idx_io;
    for (uint32_t n = 0; n < frames; ) {
        uint32_t run = frames - n;
        if (len - i < run) run = len - i;
        float *restrict b = buf + i;
        float *restrict x = io + n;
        for (uint32_t k = 0; k < run; k++) {
            float in = x[k];
            float d  = b[k];
            x[k] = -in + d;
            b[k] = pocki_flush_zero(in + d * 0.5f);
        }
        n += run;
        i += run;
        if (i >= len) i = 0u;
    }
    *idx_io = i;
}

/* Block-outer stereo hall reverb: runs each comb and allpass tightly across all
 * <=64 samples in registers & L1D, preserving exact left-to-right arithmetic. */
static float reverb_process_block(PockiReverb *r, const float *in_l, const float *in_r,
                                  float *out_l, float *out_r, uint32_t frames,
                                  float fb, float damp) {
    float feed_l[64], feed_r[64];
    float hp_xl = r->hp_xl, hp_yl = r->hp_yl;
    float hp_xr = r->hp_xr, hp_yr = r->hp_yr;
    uint32_t ip = r->ipre;

    for (uint32_t n = 0; n < frames; n++) {
        float il = in_l[n], ir = in_r[n];
        float hl = pocki_flush_zero(il - hp_xl + 0.984f * hp_yl);
        float hr = pocki_flush_zero(ir - hp_xr + 0.984f * hp_yr);
        hp_xl = il; hp_yl = hl;
        hp_xr = ir; hp_yr = hr;

        float pl = r->pre_l[ip];
        float pr = r->pre_r[ip];
        r->pre_l[ip] = hl;
        r->pre_r[ip] = hr;
        if (++ip >= REV_PREDELAY) ip = 0u;

        feed_l[n] = pl * 0.16f + pr * 0.06f;
        feed_r[n] = pr * 0.16f + pl * 0.06f;
    }
    r->hp_xl = hp_xl; r->hp_yl = hp_yl;
    r->hp_xr = hp_xr; r->hp_yr = hp_yr;
    r->ipre  = ip;

    {
        float *const    buf_l[4] = { r->c0_l, r->c1_l, r->c2_l, r->c3_l };
        float *const    buf_r[4] = { r->c0_r, r->c1_r, r->c2_r, r->c3_r };
        uint32_t *const idx_l[4] = { &r->ic0_l, &r->ic1_l, &r->ic2_l, &r->ic3_l };
        uint32_t *const idx_r[4] = { &r->ic0_r, &r->ic1_r, &r->ic2_r, &r->ic3_r };
        float *const    lp_l[4]  = { &r->lp0_l, &r->lp1_l, &r->lp2_l, &r->lp3_l };
        float *const    lp_r[4]  = { &r->lp0_r, &r->lp1_r, &r->lp2_r, &r->lp3_r };
        static const uint32_t len_l[4] = { REV_C0, REV_C1, REV_C2, REV_C3 };
        static const uint32_t len_r[4] = { REV_C0 + REV_SPREAD, REV_C1 + REV_SPREAD,
                                           REV_C2 + REV_SPREAD, REV_C3 + REV_SPREAD };
        comb_bank4(buf_l, len_l, idx_l, lp_l, feed_l, out_l, frames, fb, damp);
        comb_bank4(buf_r, len_r, idx_r, lp_r, feed_r, out_r, frames, fb, damp);
    }

    allpass_block(r->a0_l, REV_A0, &r->ia0_l, out_l, frames);
    allpass_block(r->a1_l, REV_A1, &r->ia1_l, out_l, frames);
    allpass_block(r->a2_l, REV_A2, &r->ia2_l, out_l, frames);

    allpass_block(r->a0_r, REV_A0 + REV_SPREAD, &r->ia0_r, out_r, frames);
    allpass_block(r->a1_r, REV_A1 + REV_SPREAD, &r->ia1_r, out_r, frames);
    allpass_block(r->a2_r, REV_A2 + REV_SPREAD, &r->ia2_r, out_r, frames);

    float rev_pk = 0.0f;
    for (uint32_t n = 0; n < frames; n++) {
        float ol = out_l[n] * 0.42f;
        float or_ = out_r[n] * 0.42f;
        out_l[n] = ol;
        out_r[n] = or_;
        float a = pocki_maxf(pocki_fabsf(ol), pocki_fabsf(or_));
        if (a > rev_pk) rev_pk = a;
    }
    return rev_pk;
}

static inline float shim_read_frac(const float *buf, uint32_t wp, float delay_samples) {
    const uint32_t mask = POCKI_SHIMMER_LEN - 1u;
    uint32_t d_int = (uint32_t)delay_samples;
    float frac = delay_samples - (float)d_int;
    uint32_t i0 = (wp - d_int) & mask;
    uint32_t i1 = (i0 - 1u) & mask;
    return buf[i0] * (1.0f - frac) + buf[i1] * frac;
}

static void shimmer_step(PockiReverb *r, float in_l, float in_r,
                         float oct_mix, float fb_amt,
                         float *out_l, float *out_r) {
    /* Dual-grain +12st octave-up pitch shifter (read speed = 2x write speed) */
    const uint32_t mask = POCKI_SHIMMER_LEN - 1u;
    const float span = (float)(POCKI_SHIMMER_LEN - 64u);
    uint32_t wp = r->shim_wp;
    r->shim_l[wp] = pocki_flush_zero(in_l + r->shim_fb_l * fb_amt);
    r->shim_r[wp] = pocki_flush_zero(in_r + r->shim_fb_r * fb_amt);

    /* Phase decreases delay at 1 sample/sample -> effective 2.0x pitch (+1 octave) */
    float ph1 = r->shim_ph;
    float ph2 = ph1 + 0.5f;
    if (ph2 >= 1.0f) ph2 -= 1.0f;

    float d1 = 16.0f + (1.0f - ph1) * span;
    float d2 = 16.0f + (1.0f - ph2) * span;
    /* Smooth raised-cosine (Hann) crossfade windows; ph2 = ph1 + 0.5 => w2 = 1 - w1 */
    float w1 = 0.5f - 0.5f * pocki_cosf(ph1 * POCKI_TWO_PI);
    float w2 = 1.0f - w1;

    float sl = shim_read_frac(r->shim_l, wp, d1) * w1 + shim_read_frac(r->shim_l, wp, d2) * w2;
    float sr = shim_read_frac(r->shim_r, wp, d1) * w1 + shim_read_frac(r->shim_r, wp, d2) * w2;

    /* Gentle silky low-pass so octave shimmer glows without harsh aliasing */
    r->shim_lp_l = pocki_flush_zero(r->shim_lp_l + (sl - r->shim_lp_l) * 0.34f);
    r->shim_lp_r = pocki_flush_zero(r->shim_lp_r + (sr - r->shim_lp_r) * 0.34f);
    r->shim_fb_l = r->shim_lp_r; /* stereo ping-pong shimmer cloud */
    r->shim_fb_r = r->shim_lp_l;

    r->shim_wp = (wp + 1u) & mask;
    r->shim_ph = ph1 + (1.0f / span);
    if (r->shim_ph >= 1.0f) r->shim_ph -= 1.0f;

    /* Blend input + +12st octave shimmer into hall reverb feed */
    *out_l = in_l * (1.0f - oct_mix * 0.35f) + r->shim_lp_l * (0.55f + oct_mix * 0.85f);
    *out_r = in_r * (1.0f - oct_mix * 0.35f) + r->shim_lp_r * (0.55f + oct_mix * 0.85f);
}

static void limiter_step(PockiLimiter *lim, float in_l, float in_r,
                         float *out_l, float *out_r, float *win_max_io) {
    const float ceiling = 0.966f; /* -0.3 dBFS brickwall */
    uint32_t pos = lim->pos;
    float dl = lim->buf_l[pos];
    float dr = lim->buf_r[pos];
    float old_p = lim->peak_buf[pos];

    float in_p = pocki_maxf(pocki_fabsf(in_l), pocki_fabsf(in_r));
    lim->buf_l[pos]    = in_l;
    lim->buf_r[pos]    = in_r;
    lim->peak_buf[pos] = in_p;
    if (++pos >= POCKI_LIMITER_LOOKAHEAD) pos = 0u;
    lim->pos = pos;

    /* Amortized O(1) exact 96-sample (2.18 ms) sliding lookahead peak window */
    float wmax = *win_max_io;
    if (in_p >= wmax) {
        wmax = in_p;
    } else if (old_p >= wmax) {
        wmax = 0.0f;
        for (uint32_t i = 0u; i < POCKI_LIMITER_LOOKAHEAD; i++) {
            if (lim->peak_buf[i] > wmax) wmax = lim->peak_buf[i];
        }
    }
    *win_max_io = wmax;

    float target_gain = (wmax > ceiling) ? (ceiling / wmax) : 1.0f;
    if (target_gain < lim->env) {
        /* Smooth 2 ms anticipatory attack ramp over the lookahead window */
        lim->env += (target_gain - lim->env) * 0.055f;
    } else {
        /* Musical ~60 ms release @ 44.1 kHz */
        lim->env += (target_gain - lim->env) * 0.0004f;
        if (pocki_fabsf(1.0f - lim->env) < 1e-7f) lim->env = 1.0f;
    }

    /* Hard brickwall guarantee at output sample */
    float dl_p = pocki_maxf(pocki_fabsf(dl), pocki_fabsf(dr));
    if (dl_p * lim->env > ceiling && dl_p > 1e-9f) {
        lim->env = ceiling / dl_p;
    }

    lim->last_gr = 1.0f - lim->env;
    *out_l = pocki_flush_zero(pocki_clampf(dl * lim->env, -ceiling, ceiling));
    *out_r = pocki_flush_zero(pocki_clampf(dr * lim->env, -ceiling, ceiling));
}

void pocki_bus_master_init(PockiEngine *eng, float sr) {
    pocki_svf_init(&eng->master_lp_l, 18000.0f, 1.45f, sr);
    pocki_svf_init(&eng->master_lp_r, 18000.0f, 1.45f, sr);
    pocki_bus_master_reset(eng);
}

void pocki_bus_master_reset(PockiEngine *eng) {
    pocki_memzero(&eng->reverb, sizeof(eng->reverb));
    eng->reverb.idle      = 1u;
    eng->reverb.shim_idle = 1u;
    pocki_memzero(&eng->limiter, sizeof(eng->limiter));
    eng->limiter.env = 1.0f;
    eng->master_lp_l.ic1eq = eng->master_lp_l.ic2eq = 0.0f;
    eng->master_lp_r.ic1eq = eng->master_lp_r.ic2eq = 0.0f;
    eng->lp_env         = 0.0f;
    eng->half_semis_now = 0.0f;
    eng->crush_wet      = 0.0f;
    eng->crush_counter  = 0u;
    eng->crush_hold_l   = 0.0f;
    eng->crush_hold_r   = 0.0f;
    eng->master_rms_l   = eng->master_rms_r  = 0.0f;
    eng->master_peak_l  = eng->master_peak_r = 0.0f;
    eng->master_idle_samples = (uint32_t)(eng->sample_rate * 0.25f);
    eng->master_is_idle      = 1u;
}

void pocki_bus_master_process(PockiEngine *eng,
                              const float *mix_l, const float *mix_r,
                              const float *rev_l, const float *rev_r,
                              const float *shim_l, const float *shim_r,
                              float *out_lr, uint32_t frames,
                              float sr, float dt) {
    const float span_dt  = (float)frames * dt;
    const float inv_n    = 1.0f / (float)frames;
    const float fall     = pocki_maxf(0.0f, 1.0f - span_dt * 6.0f);
    const int   fx_lp    = (eng->live_fx_mask & POCKI_LIVE_LP)    ? 1 : 0;
    const int   fx_crush = (eng->live_fx_mask & POCKI_LIVE_CRUSH) ? 1 : 0;

    /* Detect active or non-finite master/reverb/shimmer inputs. Branch-free
     * so it vectorizes (see fx_track.c): magnitude bits for "non-zero", an
     * all-ones exponent for Inf/NaN. */
    uint32_t mix_bits = 0u, rev_bits = 0u, shim_bits = 0u, bad = 0u;
    for (uint32_t n = 0; n < frames; n++) {
        union { float f; uint32_t u; } a = { mix_l[n] }, b = { mix_r[n] }, c = { rev_l[n] },
                                       d = { rev_r[n] }, e = { shim_l[n] }, g = { shim_r[n] };
        mix_bits  |= (a.u | b.u) & 0x7fffffffu;
        rev_bits  |= (c.u | d.u) & 0x7fffffffu;
        shim_bits |= (e.u | g.u) & 0x7fffffffu;
        bad |= ((a.u & 0x7f800000u) == 0x7f800000u) | ((b.u & 0x7f800000u) == 0x7f800000u)
             | ((c.u & 0x7f800000u) == 0x7f800000u) | ((d.u & 0x7f800000u) == 0x7f800000u)
             | ((e.u & 0x7f800000u) == 0x7f800000u) | ((g.u & 0x7f800000u) == 0x7f800000u);
    }
    if (bad) {
        for (uint32_t k = 0; k < frames * 2u; k++) out_lr[k] = 0.0f;
        pocki_bus_master_reset(eng);
        atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
        return;
    }
    const int in_active = ((mix_bits | rev_bits | shim_bits) != 0u);
    const int shim_in   = (shim_bits != 0u);
    if (shim_in) {
        eng->reverb.shim_idle         = 0u;
        eng->reverb.shim_idle_samples = 0u;
    }
    const int shim_active = !eng->reverb.shim_idle;

    if (in_active || shim_active) {
        eng->master_idle_samples = 0u;
        eng->master_is_idle      = 0u;
    } else if (eng->master_is_idle) {
        /* Fast idle gate: all sends silent and hall reverb + limiter have flushed to 0 */
        eng->master_vol_now  = eng->master_vol_target;
        eng->fade_now        = eng->fade_target;
        eng->lp_env          = fx_lp ? 1.0f : 0.0f;
        eng->crush_wet       = fx_crush ? 1.0f : 0.0f;
        eng->limiter.env     = 1.0f;
        eng->limiter.last_gr = 0.0f;
        eng->limiter.win_max = 0.0f;
        for (uint32_t k = 0; k < frames * 2u; k++) out_lr[k] = 0.0f;
        if (eng->master_rms_l  > 0.0f) eng->master_rms_l  = pocki_flush_zero(eng->master_rms_l  * fall);
        if (eng->master_rms_r  > 0.0f) eng->master_rms_r  = pocki_flush_zero(eng->master_rms_r  * fall);
        if (eng->master_peak_l > 0.0f) eng->master_peak_l = pocki_flush_zero(eng->master_peak_l * fall);
        if (eng->master_peak_r > 0.0f) eng->master_peak_r = pocki_flush_zero(eng->master_peak_r * fall);
        return;
    }

    /* Resolve shared reverb damp/size & shimmer octave/decay from active tracks */
    float rev_fb = 0.82f, rev_damp = 0.36f;
    float sp_w = 0.0f, sp_damp_acc = 0.0f, sp_size_acc = 0.0f;
    float sh_w = 0.0f, sh_oct_acc = 0.0f, sh_dec_acc = 0.0f;
    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        const PockiTrackBus *tb = &eng->tracks[t];
        if (tb->space_on) {
            float w = 0.1f + tb->space_amt;
            sp_w += w;
            sp_damp_acc += tb->space_p1 * w;
            sp_size_acc += tb->space_p2 * w;
        }
        if (tb->shimmer_on) {
            float w = 0.1f + tb->shimmer_amt;
            sh_w += w;
            sh_oct_acc += tb->shimmer_p1 * w;
            sh_dec_acc += tb->shimmer_p2 * w;
        }
    }
    if (sp_w > 0.0f) {
        float dp = sp_damp_acc / sp_w;
        float sz = sp_size_acc / sp_w;
        rev_damp = 0.12f + dp * 0.60f;      /* at dp=0.40 -> 0.36 exact */
        rev_fb   = 0.68f + sz * 0.254545f;  /* at sz=0.55 -> 0.82 exact */
    }
    float shim_oct = (sh_w > 0.0f) ? (sh_oct_acc / sh_w) : 0.65f;
    float shim_dec = (sh_w > 0.0f) ? (sh_dec_acc / sh_w) : 0.65f;
    if (sh_w > 0.0f) {
        float sh_fb = 0.78f + shim_dec * 0.16f;
        if (sh_fb > rev_fb) rev_fb = sh_fb;
    }
    const float shim_fb = 0.18f + shim_dec * 0.34f;

    /* R2+LEFT: smooth resonant master SVF LP sweep (18 kHz -> 220 Hz) */
    if (fx_lp) {
        eng->lp_env = pocki_minf(1.0f, eng->lp_env + 4.5f * span_dt);
    } else {
        eng->lp_env = pocki_maxf(0.0f, eng->lp_env - 3.4f * span_dt);
    }
    const int use_lp = (eng->lp_env > 0.001f);
    if (use_lp) {
        float mfc = 18000.0f * pocki_exp2f(-eng->lp_env * 6.35f); /* 18 kHz -> ~220 Hz */
        float mq  = 1.05f + eng->lp_env * 0.55f;
        pocki_svf_set(&eng->master_lp_l, mfc, mq, sr);
        pocki_svf_copy_coeff(&eng->master_lp_r, &eng->master_lp_l);
    }

    /* R2+RIGHT: click-free bitcrush wet envelope */
    const float crush_tgt  = fx_crush ? 1.0f : 0.0f;
    const float crush_step = pocki_minf(1.0f, dt * 180.0f);
    float crush_wet        = eng->crush_wet;
    const int use_crush    = (fx_crush || crush_wet > 1e-4f);

    /* Carry exact limiter sliding window max across spans (amortized O(1)) */
    float win_max = eng->limiter.win_max;

    float m_sq_l = 0.0f, m_sq_r = 0.0f;
    float m_pk_l = 0.0f, m_pk_r = 0.0f;
    float pre_pk = 0.0f;
    float mvol   = eng->master_vol_now;
    float mfade  = eng->fade_now;
    const float mvol_t  = eng->master_vol_target;
    const float mfade_t = eng->fade_target;

    /* The hall runs while anything is sent to it or its tail still sounds */
    const int rev_in = (rev_bits != 0u) || shim_active;
    if (rev_in) { eng->reverb.idle = 0u; eng->reverb.idle_samples = 0u; }
    const int run_rev = !eng->reverb.idle;
    float rev_pk = 0.0f;
    float shim_pk = 0.0f;
    float rv_l_buf[64], rv_r_buf[64];
    if (run_rev) {
        const float *rin_l_ptr = rev_l;
        const float *rin_r_ptr = rev_r;
        float rin_l_tmp[64], rin_r_tmp[64];
        if (shim_active) {
            for (uint32_t n = 0; n < frames; n++) {
                float shl, shr;
                shimmer_step(&eng->reverb, shim_l[n], shim_r[n], shim_oct, shim_fb, &shl, &shr);
                float sa = pocki_maxf(pocki_fabsf(shl), pocki_fabsf(shr));
                if (sa > shim_pk) shim_pk = sa;
                rin_l_tmp[n] = rev_l[n] + shl;
                rin_r_tmp[n] = rev_r[n] + shr;
            }
            rin_l_ptr = rin_l_tmp;
            rin_r_ptr = rin_r_tmp;
        }
        rev_pk = reverb_process_block(&eng->reverb, rin_l_ptr, rin_r_ptr,
                                      rv_l_buf, rv_r_buf, frames, rev_fb, rev_damp);
    }

    for (uint32_t n = 0; n < frames; n++) {
        float sum_l = run_rev ? (mix_l[n] + rv_l_buf[n]) : mix_l[n];
        float sum_r = run_rev ? (mix_r[n] + rv_r_buf[n]) : mix_r[n];

        if (use_lp) {
            float ol, or_;
            pocki_svf_step(&eng->master_lp_l, sum_l, &ol, NULL, NULL);
            pocki_svf_step(&eng->master_lp_r, sum_r, &or_, NULL, NULL);
            sum_l = ol; sum_r = or_;
        }

        if (use_crush) {
            crush_wet += (crush_tgt - crush_wet) * crush_step;
            /* True stereo 6x sample-and-hold decimation + 5-bit quantization */
            if ((eng->crush_counter++ % 6u) == 0u) {
                eng->crush_hold_l = pocki_floorf(sum_l * 16.0f + 0.5f) * (1.0f / 16.0f);
                eng->crush_hold_r = pocki_floorf(sum_r * 16.0f + 0.5f) * (1.0f / 16.0f);
            }
            sum_l += (eng->crush_hold_l - sum_l) * crush_wet;
            sum_r += (eng->crush_hold_r - sum_r) * crush_wet;
        }

        float pre_a = pocki_maxf(pocki_fabsf(sum_l), pocki_fabsf(sum_r));
        if (pre_a > pre_pk) pre_pk = pre_a;

        mvol  += (mvol_t  - mvol)  * 0.004f;
        mfade += (mfade_t - mfade) * 0.004f;
        float mg = mvol * mfade;

        /* Gentle bus soft-saturation into 2 ms lookahead brickwall limiter */
        sum_l = pocki_tanhf(sum_l * mg);
        sum_r = pocki_tanhf(sum_r * mg);

        float ol, or_;
        limiter_step(&eng->limiter, sum_l, sum_r, &ol, &or_, &win_max);
        if (!pocki_isfinite(ol) || !pocki_isfinite(or_)) {
            for (uint32_t k = n * 2u; k < frames * 2u; k++) out_lr[k] = 0.0f;
            pocki_bus_master_reset(eng);
            atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
            return;
        }
        out_lr[n * 2u]      = ol;
        out_lr[n * 2u + 1u] = or_;

        m_sq_l += ol * ol;
        m_sq_r += or_ * or_;
        float al = pocki_fabsf(ol), ar = pocki_fabsf(or_);
        if (al > m_pk_l) m_pk_l = al;
        if (ar > m_pk_r) m_pk_r = ar;
    }

    eng->limiter.win_max = win_max;

    /* Shimmer idle gate: require >= 4096 silent samples (> 2048-sample grain
     * line) before clearing shim_l/shim_r so short hits never trap ghost audio */
    if (shim_active && !shim_in) {
        if (shim_pk < 1e-6f && pocki_fabsf(eng->reverb.shim_fb_l) < 1e-6f
            && pocki_fabsf(eng->reverb.shim_fb_r) < 1e-6f) {
            eng->reverb.shim_idle_samples += frames;
            if (eng->reverb.shim_idle_samples >= 4096u) {
                pocki_memzero(eng->reverb.shim_l, sizeof(eng->reverb.shim_l));
                pocki_memzero(eng->reverb.shim_r, sizeof(eng->reverb.shim_r));
                eng->reverb.shim_wp   = 0u;
                eng->reverb.shim_ph   = 0.0f;
                eng->reverb.shim_lp_l = 0.0f;
                eng->reverb.shim_lp_r = 0.0f;
                eng->reverb.shim_fb_l = 0.0f;
                eng->reverb.shim_fb_r = 0.0f;
                eng->reverb.shim_idle = 1u;
            }
        } else {
            eng->reverb.shim_idle_samples = 0u;
        }
    }

    if (run_rev && !rev_in) {
        if (rev_pk < 1e-7f) {
            eng->reverb.idle_samples += frames;
            if (eng->reverb.idle_samples >= 4096u) {
                /* tail below -140 dBFS: clear the hall (not the shimmer, which
                 * keeps its own state) and stop running it until a send */
                pocki_memzero(&eng->reverb, offsetof(PockiReverb, shim_l));
                eng->reverb.idle = 1u;
            }
        } else {
            eng->reverb.idle_samples = 0u;
        }
    }
    eng->master_vol_now = mvol;
    eng->fade_now       = mfade;
    eng->crush_wet      = pocki_flush_zero(crush_wet);

    float ml = pocki_sqrtf(m_sq_l * inv_n);
    float mr = pocki_sqrtf(m_sq_r * inv_n);
    eng->master_rms_l  = pocki_flush_zero(pocki_maxf(ml, eng->master_rms_l * fall));
    eng->master_rms_r  = pocki_flush_zero(pocki_maxf(mr, eng->master_rms_r * fall));
    eng->master_peak_l = pocki_flush_zero(pocki_maxf(m_pk_l, eng->master_peak_l * fall));
    eng->master_peak_r = pocki_flush_zero(pocki_maxf(m_pk_r, eng->master_peak_r * fall));

    if (!in_active && eng->reverb.idle && eng->reverb.shim_idle &&
        pre_pk < 1e-6f && m_pk_l < 1e-6f && m_pk_r < 1e-6f) {
        eng->master_idle_samples += frames;
        if (eng->master_idle_samples >= (uint32_t)(sr * 0.25f)) {
            eng->master_is_idle    = 1u;
            pocki_memzero(&eng->limiter, sizeof(eng->limiter));
            eng->limiter.env       = 1.0f;
            eng->master_lp_l.ic1eq = 0.0f; eng->master_lp_l.ic2eq = 0.0f;
            eng->master_lp_r.ic1eq = 0.0f; eng->master_lp_r.ic2eq = 0.0f;
            eng->crush_hold_l      = 0.0f;
            eng->crush_hold_r      = 0.0f;
        }
    } else if (pre_pk >= 1e-6f || m_pk_l >= 1e-6f || m_pk_r >= 1e-6f ||
               !eng->reverb.idle || !eng->reverb.shim_idle) {
        eng->master_idle_samples = 0u;
    }
}
