/*
 * native/src/host_miniaudio.c — Shim B: Native OS RT Audio Callback via miniaudio
 *
 * Compiled into native desktop/PortMaster shared libraries only (excluded from
 * wasm32 and MCU builds). Calls pocki_render() directly on the OS real-time
 * audio thread with zero Lua/GC involvement.
 */

#include "pockidsp.h"

#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_ENGINE
#define MA_NO_NODE_GRAPH
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_WAV
#define MA_NO_FLAC
#define MA_NO_MP3
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include <stdatomic.h>

static ma_device g_device;
static _Atomic int g_running = 0;
static PockiEngine *g_engine = NULL;

static void pocki_ma_callback(ma_device *pDevice, void *pOutput, const void *pInput, ma_uint32 frameCount) {
    (void)pDevice;
    (void)pInput;
    PockiEngine *eng = g_engine;
    if (eng && pOutput && frameCount > 0) {
        pocki_render(eng, (float *)pOutput, (uint32_t)frameCount);
    }
}

int pocki_host_start(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    if (!eng) return 0;
    if (atomic_load(&g_running)) pocki_host_stop();

    g_engine = eng;
    ma_device_config cfg = ma_device_config_init(ma_device_type_playback);
    cfg.playback.format   = ma_format_f32;
    cfg.playback.channels = 2;
    cfg.sampleRate        = (ma_uint32)(sample_rate > 0.0f ? sample_rate : 44100.0f);
    cfg.periodSizeInFrames = period_frames > 0u ? period_frames : 256u;
    cfg.periods           = 2;
    cfg.performanceProfile = ma_performance_profile_low_latency;
    cfg.dataCallback      = pocki_ma_callback;

    if (ma_device_init(NULL, &cfg, &g_device) != MA_SUCCESS) {
        g_engine = NULL;
        return 0;
    }
    if (ma_device_start(&g_device) != MA_SUCCESS) {
        ma_device_uninit(&g_device);
        g_engine = NULL;
        return 0;
    }
    atomic_store(&g_running, 1);
    return 1;
}

void pocki_host_stop(void) {
    if (!atomic_exchange(&g_running, 0)) return;
    ma_device_uninit(&g_device);
    g_engine = NULL;
}

int pocki_host_is_running(void) {
    return atomic_load(&g_running);
}

const char *pocki_host_backend_name(void) {
    if (!atomic_load(&g_running)) return "stopped";
    return ma_get_backend_name(g_device.pContext->backend);
}
