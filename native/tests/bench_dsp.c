/*
 * native/tests/bench_dsp.c — Worst-Case DSP CPU Benchmark (Typical + Heavy + Idle)
 *
 * Measures:
 *   1. Startup pocki_init time (ms)
 *   2. IDLE cost (0 active voices, gated FX/reverb/limiter)
 *   3. TYPICAL 24-voice scene (pocki_bench_setup: pad_warm + bass_reese + all 10 FX)
 *   4. HEAVY 24-voice scene (pocki_bench_setup_heavy: odd_just + bass_neuro +
 *      odd_gong + odd_shepard + chorus/punch/flange/space + PUMP)
 *   5. SILENT TAIL cost (after releasing all 24 voices + draining tails)
 */

#define _POSIX_C_SOURCE 199309L
#include "pockidsp.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_sec(void) {
#if defined(CLOCK_MONOTONIC)
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#else
    return (double)clock() / (double)CLOCKS_PER_SEC;
#endif
}

typedef struct {
    double ms_per_sec;
    double cpu_pct;
    double x_rt;
    double silent_ms_per_sec;
    float  silent_peak;
    float  peak_l;
    float  peak_r;
    float  limiter_gr;
    uint32_t active_voices;
    uint32_t nan_resets;
    double checksum;
} BenchMetrics;

static void run_scene(PockiEngine *eng, float *buf, float sr, uint32_t block,
                      double audio_secs, int heavy, BenchMetrics *out) {
    memset(out, 0, sizeof(*out));
    pocki_init(eng, sr, 42u);
    if (heavy) {
        pocki_bench_setup_heavy(eng);
    } else {
        pocki_bench_setup(eng);
    }

    /* Warm up 0.2 s so envelopes, filters, echo & reverb lines are active */
    uint32_t warmup_blocks = (uint32_t)((0.2 * sr) / block);
    for (uint32_t b = 0; b < warmup_blocks; b++) {
        pocki_render(eng, buf, block);
    }

    uint32_t total_blocks = (uint32_t)((audio_secs * sr) / block);
    double actual_audio_secs = ((double)total_blocks * (double)block) / (double)sr;
    uint32_t gong_period = (uint32_t)((1.2 * sr) / block);
    if (gong_period < 1u) gong_period = 1u;

    static const float chord[6] = { 0.0f, 4.0f, 7.0f, 11.0f, 14.0f, 19.0f };
    PockiNoteOpts gopts;
    memset(&gopts, 0, sizeof(gopts));
    gopts.attack_sec = 0.01f;
    gopts.release_sec = 0.5f;
    gopts.glide_from = 0.0f / 0.0f;
    gopts.glide_rate = 18.0f;
    gopts.bright = 0.70f;
    gopts.move = 0.65f;
    gopts.register_oct = 4;

    double t0 = now_sec();
    double checksum = 0.0;
    for (uint32_t b = 0; b < total_blocks; b++) {
        if ((b % 64u) == 0u) {
            pocki_cmd_drum(eng, 0u, 1u, 1u, 0.0f, 0.85f, 1.0f, 1.0f);
        }
        /* Retrigger one-shot odd_gong chord periodically so all 24 heavy voices stay active */
        if (heavy && b > 0u && (b % gong_period) == 0u) {
            for (int n = 0; n < 6; n++) {
                pocki_cmd_note_on(eng, 0u, 13u + (uint32_t)n, 3u, 31u, chord[n], 0.45f, &gopts);
            }
        }
        pocki_render(eng, buf, block);
        checksum += (double)buf[0];
    }
    double elapsed = now_sec() - t0;

    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);

    /* Silent-tail denormal & idle-gate check: release all 24 voices, drain 25s, measure 2s */
    for (uint32_t vid = 1u; vid <= 24u; vid++) {
        pocki_cmd_note_off(eng, 0u, vid, 0.0f);
    }
    uint32_t drain_blocks = (uint32_t)((25.0 * sr) / block);
    for (uint32_t b = 0; b < drain_blocks; b++) pocki_render(eng, buf, block);
    uint32_t silent_blocks = (uint32_t)((2.0 * sr) / block);
    double actual_silent_secs = ((double)silent_blocks * (double)block) / (double)sr;
    double ts0 = now_sec();
    for (uint32_t b = 0; b < silent_blocks; b++) {
        pocki_render(eng, buf, block);
    }
    double silent_elapsed = now_sec() - ts0;
    float silent_peak = 0.0f;
    for (uint32_t i = 0; i < block * 2u; i++) {
        float a = buf[i] < 0.0f ? -buf[i] : buf[i];
        if (a > silent_peak) silent_peak = a;
    }

    out->ms_per_sec        = (elapsed / actual_audio_secs) * 1000.0;
    out->cpu_pct           = (elapsed / actual_audio_secs) * 100.0;
    out->x_rt              = actual_audio_secs / (elapsed > 1e-9 ? elapsed : 1e-9);
    out->silent_ms_per_sec = (silent_elapsed / actual_silent_secs) * 1000.0;
    out->silent_peak       = silent_peak;
    out->peak_l            = t.master_peak_l;
    out->peak_r            = t.master_peak_r;
    out->limiter_gr        = t.limiter_gr;
    out->active_voices     = t.active_voices;
    out->nan_resets        = t.nan_resets;
    out->checksum          = checksum;
}

int main(int argc, char **argv) {
    double audio_secs = 3.0;
    uint32_t block = 256u;
    const float sr = 44100.0f;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--seconds") == 0 && i + 1 < argc) {
            audio_secs = atof(argv[++i]);
        } else if (strcmp(argv[i], "--block") == 0 && i + 1 < argc) {
            block = (uint32_t)atoi(argv[++i]);
        }
    }
    if (audio_secs < 0.5) audio_secs = 0.5;
    if (block < 32u || block > 2048u) block = 256u;

    size_t sz = pocki_mem_size();
    PockiEngine *eng = (PockiEngine *)calloc(1, sz);
    float *buf = (float *)calloc((size_t)block * 2u, sizeof(float));
    if (!eng || !buf) {
        fprintf(stderr, "Failed to allocate PockiEngine (%zu bytes)\n", sz);
        free(buf);
        free(eng);
        return 1;
    }

    double ti0 = now_sec();
    if (!pocki_init(eng, sr, 42u)) {
        fprintf(stderr, "Failed to initialize PockiEngine\n");
        free(buf);
        free(eng);
        return 1;
    }
    double init_ms = (now_sec() - ti0) * 1000.0;

    /* Pure idle cost (0 voices, gated FX/reverb/limiter) */
    uint32_t idle_blocks = (uint32_t)((2.0 * sr) / block);
    double actual_idle_secs = ((double)idle_blocks * (double)block) / (double)sr;
    double tid0 = now_sec();
    for (uint32_t b = 0; b < idle_blocks; b++) pocki_render(eng, buf, block);
    double idle_ms_per_sec = ((now_sec() - tid0) / actual_idle_secs) * 1000.0;

    BenchMetrics typical, heavy;
    run_scene(eng, buf, sr, block, audio_secs, 0, &typical);
    run_scene(eng, buf, sr, block, audio_secs, 1, &heavy);

    int denormal_ok = (typical.silent_ms_per_sec <= typical.ms_per_sec * 1.25 + 2.0) &&
                      (heavy.silent_ms_per_sec   <= heavy.ms_per_sec   * 1.25 + 2.0);
    int pass = (typical.cpu_pct < 35.0 && heavy.cpu_pct < 50.0 && denormal_ok &&
                typical.nan_resets == 0u && heavy.nan_resets == 0u);

    printf("=== pockidsp worst-case benchmark ===\n");
    printf("  arena size:     %zu bytes (%.2f MB)\n", sz, (double)sz / (1024.0 * 1024.0));
    printf("  startup init:   %.2f ms (includes 16 acoustic break PCM pre-render)\n", init_ms);
    printf("  sample rate:    %.0f Hz, block = %u frames (%.2f ms)\n",
           sr, block, (double)block * 1000.0 / (double)sr);
    printf("  pure idle:      %.2f ms / 1.0 s audio  (%.2f%% of 1 core)\n",
           idle_ms_per_sec, idle_ms_per_sec * 0.1);
    printf("  TYPICAL 24v:    %.2f ms / 1.0 s audio  (%.2f%% core, %.1fx RT)  voices=%u  peaks=%.2f/%.2f  gr=%.2f\n",
           typical.ms_per_sec, typical.cpu_pct, typical.x_rt,
           typical.active_voices, typical.peak_l, typical.peak_r, typical.limiter_gr);
    printf("  HEAVY   24v:    %.2f ms / 1.0 s audio  (%.2f%% core, %.1fx RT)  voices=%u  peaks=%.2f/%.2f  gr=%.2f\n",
           heavy.ms_per_sec, heavy.cpu_pct, heavy.x_rt,
           heavy.active_voices, heavy.peak_l, heavy.peak_r, heavy.limiter_gr);
    printf("  silent tail:    typ=%.2f ms/s (pk=%.1e)  heavy=%.2f ms/s (pk=%.1e) -> %s\n",
           typical.silent_ms_per_sec, typical.silent_peak,
           heavy.silent_ms_per_sec, heavy.silent_peak,
           denormal_ok ? "OK" : "DENORMAL SLOWDOWN");
    printf("  nan_resets:     typ=%u  heavy=%u  (chk=%.1f/%.1f)\n",
           typical.nan_resets, heavy.nan_resets, typical.checksum, heavy.checksum);
    printf("  gate (typ<35%%, heavy<50%%): %s\n", pass ? "PASS" : "FAIL");

    free(buf);
    free(eng);
    return pass ? 0 : 1;
}
