/*
 * native/tests/bench_dsp.c — Worst-Case DSP CPU Benchmark (Phase N1 Gate)
 *
 * Renders 24 simultaneous stereo unison voices across 4 tracks with per-track
 * SVF filter, drive, stereo ping-pong echo, shared hall reverb, sidechain pump,
 * and lookahead brickwall limiter at 44.1 kHz.
 *
 * Phase N1 gate on RG35XX Plus (Allwinner H700 Cortex-A53):
 *   < 35% of 1 CPU core (< 350 ms to render 1.0 s of stereo audio).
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

int main(int argc, char **argv) {
    double audio_secs = 5.0;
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
    if (!eng || !pocki_init(eng, sr, 42u)) {
        fprintf(stderr, "Failed to initialize PockiEngine (%zu bytes)\n", sz);
        free(eng);
        return 1;
    }
    pocki_bench_setup(eng);

    float *buf = (float *)calloc((size_t)block * 2u, sizeof(float));
    if (!buf) {
        free(eng);
        return 1;
    }

    /* Warm up 0.2 s so envelopes, filters, echo & reverb lines are active */
    uint32_t warmup_blocks = (uint32_t)((0.2 * sr) / block);
    for (uint32_t b = 0; b < warmup_blocks; b++) {
        pocki_render(eng, buf, block);
    }

    uint32_t total_blocks = (uint32_t)((audio_secs * sr) / block);
    double actual_audio_secs = ((double)total_blocks * (double)block) / (double)sr;

    double t0 = now_sec();
    double checksum = 0.0;
    for (uint32_t b = 0; b < total_blocks; b++) {
        /* Periodically trigger a kick so sidechain pump & drums also exercise */
        if ((b % 64u) == 0u) {
            pocki_cmd_drum(eng, 0u, 1u, 1u, 0.0f, 0.85f, 1.0f, 1.0f);
        }
        pocki_render(eng, buf, block);
        checksum += (double)buf[0];
    }
    double elapsed = now_sec() - t0;

    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);

    double ms_per_sec = (elapsed / actual_audio_secs) * 1000.0;
    double cpu_pct = (elapsed / actual_audio_secs) * 100.0;
    double x_rt = actual_audio_secs / (elapsed > 1e-9 ? elapsed : 1e-9);

    /* Silent-tail denormal check: release all 24 voices, drain 25s, measure 2s */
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
    double silent_ms_per_sec = (silent_elapsed / actual_silent_secs) * 1000.0;
    int denormal_ok = (silent_ms_per_sec <= ms_per_sec * 1.25 + 2.0);

    printf("=== pockidsp worst-case benchmark ===\n");
    printf("  arena size:     %zu bytes (%.2f MB)\n", sz, (double)sz / (1024.0 * 1024.0));
    printf("  sample rate:    %.0f Hz, block = %u frames (%.2f ms)\n",
           sr, block, (double)block * 1000.0 / (double)sr);
    printf("  active voices:  %u (24 stereo unison + kicks + 4x SVF/drive/echo/space + limiter)\n",
           t.active_voices);
    printf("  rendered:       %.2f s in %.3f s wall\n", actual_audio_secs, elapsed);
    printf("  active cost:    %.2f ms / 1.0 s audio  (%.2f%% of 1 core, %.1fx realtime)\n",
           ms_per_sec, cpu_pct, x_rt);
    printf("  silent tail:    %.2f ms / 1.0 s audio  (peak=%.2e) -> %s\n",
           silent_ms_per_sec, silent_peak, denormal_ok ? "OK" : "DENORMAL SLOWDOWN");
    printf("  master peaks:   L=%.3f  R=%.3f  limiter_gr=%.3f  (chk=%.2f)\n",
           t.master_peak_l, t.master_peak_r, t.limiter_gr, checksum);
    printf("  N1 gate (<35%%): %s\n", (cpu_pct < 35.0 && denormal_ok) ? "PASS" : "FAIL");

    free(buf);
    free(eng);
    return (cpu_pct < 35.0 && denormal_ok) ? 0 : 1;
}
