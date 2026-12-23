/*
 * native/src/dsp_math.h — Freestanding float32 DSP Math & Filter Primitives
 *
 * Zero <math.h> / libm dependency so the DSP core compiles identically for
 * linux-aarch64, linux-x86_64, windows-x64, macos, wasm32-freestanding, and
 * Cortex-M7 MCUs (compiled with -ffp-contract=off, never -ffast-math).
 */

#ifndef POCKIDSP_MATH_H
#define POCKIDSP_MATH_H

#include <stdint.h>

#define POCKI_PI      3.14159265358979323846f
#define POCKI_TWO_PI  6.28318530717958647692f
#define POCKI_HALF_PI 1.57079632679489661923f
#define POCKI_INV_TWO_PI 0.15915494309189533577f
#define POCKI_LOG2_E  1.44269504088896340736f

static inline float pocki_minf(float a, float b) { return a < b ? a : b; }
static inline float pocki_maxf(float a, float b) { return a > b ? a : b; }
static inline float pocki_clampf(float x, float lo, float hi) {
    return x < lo ? lo : (x > hi ? hi : x);
}
static inline float pocki_fabsf(float x) {
#if defined(__clang__) || defined(__GNUC__)
    return __builtin_fabsf(x);
#else
    union { float f; uint32_t u; } v = { x };
    v.u &= 0x7fffffffu;
    return v.f;
#endif
}
/* Portable flush-to-zero for recursive DSP states (prevents x86_64/WASM
 * subnormal CPU blow-up during silent tails without arch-specific FPU flags). */
static inline float pocki_flush_zero(float x) {
    return (pocki_fabsf(x) < 1e-15f) ? 0.0f : x;
}
static inline int pocki_isnanf(float x) {
    return x != x;
}
static inline int pocki_isfinite(float x) {
    union { float f; uint32_t u; } v = { x };
    return (v.u & 0x7f800000u) != 0x7f800000u;
}
static inline float pocki_sanitize(float x, float def, float lo, float hi) {
    if (!pocki_isfinite(x)) return def;
    return pocki_clampf(x, lo, hi);
}
static inline float pocki_floorf(float x) {
    if (!pocki_isfinite(x)) return 0.0f;
#if (defined(__clang__) || defined(__GNUC__)) && (defined(__aarch64__) || defined(__wasm__))
    return __builtin_floorf(x);
#else
    if (x >= 2147483520.0f || x <= -2147483648.0f) return x;
    int32_t i = (int32_t)x;
    return (float)(x < (float)i ? i - 1 : i);
#endif
}

static inline float pocki_sqrtf_nr(float x) {
    if (x <= 0.0f) return 0.0f;
    union { float f; uint32_t u; } v = { x };
    v.u = 0x1fbd1df5u + (v.u >> 1);
    float y = v.f;
    y = 0.5f * (y + x / y);
    y = 0.5f * (y + x / y);
    y = 0.5f * (y + x / y);
    y = 0.5f * (y + x / y);
    return y;
}

static inline float pocki_sqrtf(float x) {
    if (x <= 0.0f) return 0.0f;
#if (defined(__clang__) || defined(__GNUC__)) && (defined(__aarch64__) || defined(__wasm__) || defined(__SSE__))
    return __builtin_sqrtf(x);
#else
    return pocki_sqrtf_nr(x);
#endif
}

/* Fast sine: range-reduced 9th-order polynomial (< 3e-7 max error) */
static inline float pocki_sinf(float x) {
    float k = pocki_floorf(x * POCKI_INV_TWO_PI + 0.5f);
    x -= k * POCKI_TWO_PI;
    if (x > POCKI_HALF_PI) {
        x = POCKI_PI - x;
    } else if (x < -POCKI_HALF_PI) {
        x = -POCKI_PI - x;
    }
    float x2 = x * x;
    return x * (1.0f + x2 * (-0.16666667f + x2 * (0.0083333310f +
                x2 * (-0.00019840874f + x2 * 0.0000027525562f))));
}

static inline float pocki_cosf(float x) {
    return pocki_sinf(x + POCKI_HALF_PI);
}

/* Safe tangent for SVF cutoff ratios (x clamped below pi/2) */
static inline float pocki_tanf(float x) {
    x = pocki_clampf(x, -1.50f, 1.50f);
    float c = pocki_cosf(x);
    return pocki_sinf(x) / (pocki_fabsf(c) < 1e-6f ? 1e-6f : c);
}

/* Fast 2^x via centered IEEE-754 exponent + 6th-order polynomial (~1.2e-7 rel error, exact at x=0) */
static inline float pocki_exp2f(float x) {
    if (x < -126.0f) return 0.0f;
    if (x > 126.5f)  x = 126.5f;
    float kf = pocki_floorf(x + 0.5f);
    int32_t k = (int32_t)kf;
    float f = x - kf; /* f in [-0.5, 0.5] -> zero discontinuity at x = 0 */
    float p = 1.0f + f * (0.69314718f + f * (0.24022651f + f * (0.05550411f +
              f * (0.00961813f + f * (0.00133336f + f * 0.00015404f)))));
    union { uint32_t u; float f; } scale;
    scale.u = (uint32_t)(k + 127) << 23;
    return p * scale.f;
}

static inline float pocki_expf(float x) {
    return pocki_exp2f(x * POCKI_LOG2_E);
}

/* Fast log2(x) for x > 0 via IEEE-754 exponent + atanh series on [1, 2) (< 2e-5 abs error) */
static inline float pocki_log2f(float x) {
    if (x <= 0.0f) return -126.0f;
    union { float f; uint32_t u; } v = { x };
    float e = (float)((int32_t)((v.u >> 23) & 0xFFu) - 127);
    v.u = (v.u & 0x007FFFFFu) | 0x3F800000u; /* m in [1, 2) */
    float u = (v.f - 1.0f) / (v.f + 1.0f);   /* u in [0, 1/3) */
    float u2 = u * u;
    float ln_m = 2.0f * u * (1.0f + u2 * (0.33333334f + u2 * (0.20000000f + u2 * 0.14285715f)));
    return e + ln_m * POCKI_LOG2_E;
}

/* Zeroing helper (64-bit word loop; no libc memset dependency for wasm32 / freestanding Android) */
static inline void pocki_memzero(void *ptr, size_t bytes) {
    uint8_t *p = (uint8_t *)ptr;
    while (bytes > 0u && ((uintptr_t)p & 7u) != 0u) {
        *p++ = 0u;
        bytes--;
    }
    if (bytes >= 8u) {
        uint64_t *w = (uint64_t *)p;
        size_t words = bytes >> 3;
        for (size_t i = 0; i < words; i++) w[i] = 0ull;
        p += words << 3;
        bytes &= 7u;
    }
    for (size_t i = 0; i < bytes; i++) p[i] = 0u;
}

static inline float pocki_semis_to_hz(float semis, float base_hz) {
    return base_hz * pocki_exp2f(semis * (1.0f / 12.0f));
}

/* Smooth branchless Padé tanh approximation (matches Config.tanh_approx in Lua;
 * bit-exact at +/-3.0: +/-3*(27+9)/(27+81) = +/-1.0 and auto-vectorizes cleanly) */
static inline float pocki_tanhf(float x) {
    x = pocki_clampf(x, -3.0f, 3.0f);
    float x2 = x * x;
    return x * (27.0f + x2) / (27.0f + 9.0f * x2);
}

/* 2nd-order PolyBLEP residual for band-limited saw / square oscillators */
static inline float pocki_polyblep(float t, float dt) {
    if (t < dt) {
        t /= dt;
        return t + t - t * t - 1.0f;
    } else if (t > 1.0f - dt) {
        t = (t - 1.0f) / dt;
        return t * t + t + t + 1.0f;
    }
    return 0.0f;
}

/* Deterministic xorshift32 PRNG */
static inline uint32_t pocki_xorshift32(uint32_t *state) {
    uint32_t x = *state;
    if (x == 0u) x = 0x6d2b79f5u;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *state = x;
    return x;
}

static inline float pocki_noise(uint32_t *state) {
    uint32_t u = pocki_xorshift32(state);
    return ((float)(int32_t)u) * 4.656612873e-10f; /* [-1, 1) */
}

/* Cytomic / Simper trapezoidal Zero-Delay-Feedback State Variable Filter */
typedef struct {
    float ic1eq;
    float ic2eq;
    float g;
    float k;
    float a1;
    float a2;
    float a3;
} PockiSVF;

static inline void pocki_svf_reset(PockiSVF *f) {
    f->ic1eq = 0.0f;
    f->ic2eq = 0.0f;
}

static inline void pocki_svf_set(PockiSVF *f, float cutoff_hz, float q, float sr) {
    float fc = pocki_clampf(cutoff_hz, 20.0f, sr * 0.45f);
    float qv = pocki_clampf(q, 0.5f, 12.0f);
    float g = pocki_tanf(POCKI_PI * fc / sr);
    float k = 1.0f / qv;
    float a1 = 1.0f / (1.0f + g * (g + k));
    f->g = g;
    f->k = k;
    f->a1 = a1;
    f->a2 = g * a1;
    f->a3 = g * f->a2;
}

static inline void pocki_svf_copy_coeff(PockiSVF *dst, const PockiSVF *src) {
    dst->g  = src->g;
    dst->k  = src->k;
    dst->a1 = src->a1;
    dst->a2 = src->a2;
    dst->a3 = src->a3;
}

static inline void pocki_svf_init(PockiSVF *f, float cutoff_hz, float q, float sr) {
    pocki_svf_reset(f);
    pocki_svf_set(f, cutoff_hz, q, sr);
}

static inline void pocki_svf_step(PockiSVF *f, float v0,
                                  float *out_lp, float *out_bp, float *out_hp) {
    float v3 = v0 - f->ic2eq;
    float v1 = f->a1 * f->ic1eq + f->a2 * v3;
    float v2 = f->ic2eq + f->a2 * f->ic1eq + f->a3 * v3;
    f->ic1eq = pocki_flush_zero(2.0f * v1 - f->ic1eq);
    f->ic2eq = pocki_flush_zero(2.0f * v2 - f->ic2eq);
    if (out_lp) *out_lp = v2;
    if (out_bp) *out_bp = v1;
    if (out_hp) *out_hp = v0 - f->k * v1 - v2;
}

#endif /* POCKIDSP_MATH_H */
