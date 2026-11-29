/*
 * native/src/wasm_exports.c — Thin wasm32-freestanding entry points
 *
 * Compiled in N1 to prove the C99/C11 DSP core builds cleanly to a tiny,
 * zero-import WebAssembly binary (wired to AudioWorklet in Phase N6).
 */

#include "pockidsp.h"

/* Static engine arena (2 MB cap covers current PockiEngine cleanly) */
static _Alignas(16) uint8_t g_wasm_arena[2 * 1024 * 1024];
static float g_wasm_out[512 * 2];
static PockiTelemetry g_wasm_telem;

static PockiEngine *wasm_eng(void) {
    return (PockiEngine *)(void *)g_wasm_arena;
}

POCKI_API size_t wasm_mem_size(void) {
    return pocki_mem_size();
}

POCKI_API int wasm_init(float sample_rate, uint32_t seed) {
    if (pocki_mem_size() > sizeof(g_wasm_arena)) return 0;
    return pocki_init(wasm_eng(), sample_rate, seed);
}

POCKI_API float *wasm_render(uint32_t frames) {
    if (frames > 512u) frames = 512u;
    pocki_render(wasm_eng(), g_wasm_out, frames);
    return g_wasm_out;
}

POCKI_API PockiTelemetry *wasm_telemetry(void) {
    pocki_read_telemetry(wasm_eng(), &g_wasm_telem);
    return &g_wasm_telem;
}

POCKI_API void wasm_bench_setup(void) {
    pocki_bench_setup(wasm_eng());
}
