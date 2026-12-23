/*
 * native/src/host_miniaudio.c — Shim B: Native OS RT Audio Callback via miniaudio
 *
 * Compiled into native desktop/PortMaster shared libraries only (excluded from
 * wasm32, Android, and MCU builds). Calls pocki_render() directly on the OS
 * real-time audio thread with zero Lua/GC involvement.
 *
 * Handles device stop/reroute/interruption notifications (headphone plug/unplug,
 * PortMaster suspend/resume) by setting an atomic restart flag polled safely
 * from the main thread via pocki_host_poll().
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

#if defined(__linux__) && !defined(__ANDROID__)
#include <sched.h>
#include <stdlib.h>
#include <sys/inotify.h>
#include <unistd.h>
#define POCKI_RT_AUDIO 1
#endif

#if !defined(_WIN32)
#include <pthread.h>
#define POCKI_ASYNC_OPEN 1
#endif

#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

static ma_device g_device;
static _Atomic int g_running = 0;
static _Atomic int g_want_running = 0;
static _Atomic int g_stopping = 0;
static _Atomic int g_need_restart = 0;
static _Atomic(PockiEngine *) g_engine = NULL;
static float g_sample_rate = 44100.0f;
static uint32_t g_period_frames = 256u;
static uint32_t g_retry_countdown = 0u;
static ma_context g_context;
static int g_context_ready = 0;
static char g_describe[192];
/* Real-time priority of the audio thread: -1 not tried yet, 0 normal, >0 FIFO priority */
static _Atomic int g_rt_prio = -1;
/* Opening in the background (pocki_host_start_async): 0 idle, 1 opening,
 * 2 opened, 3 failed. g_open_ms: how long the open took. */
static _Atomic int g_open_state = 0;
static _Atomic int g_open_ms = 0;
/* Callback progress watchdog (detects stalled ALSA poll/dmix after s2idle). */
static _Atomic uint64_t g_cb_ticks = 0;
static uint64_t g_last_cb_ticks = 0;
static ma_timer g_stall_timer;
static int g_stall_timer_ready = 0;

#ifdef POCKI_RT_AUDIO
/* Once per device, from the audio thread itself: ask for SCHED_FIFO so the
 * render callback is never queued behind the UI, Mesa or the kernel's
 * normal threads (pro audio on Linux does the same; muOS runs PipeWire at
 * FIFO 88). schedutil also runs the CPU at full speed while an RT task runs.
 * POCKIDSP_RT_PRIO picks the priority (0: leave it normal). Without the
 * right (not root, no rtprio limit) it just stays normal. */
static void pocki_try_realtime(void) {
    int want = 70;
    const char *env = getenv("POCKIDSP_RT_PRIO");
    if (env && *env) want = atoi(env);
    if (want <= 0) { atomic_store_explicit(&g_rt_prio, 0, memory_order_release); return; }
    int lo = sched_get_priority_min(SCHED_FIFO), hi = sched_get_priority_max(SCHED_FIFO);
    if (want < lo) want = lo;
    if (want > hi) want = hi;
    struct sched_param sp;
    memset(&sp, 0, sizeof sp);
    sp.sched_priority = want;
    int ok = pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp) == 0;
    atomic_store_explicit(&g_rt_prio, ok ? want : 0, memory_order_release);
}
#endif

/* miniaudio's ALSA backend recovers from an underrun by itself and only says
 * so in a debug log line, so count those as xruns (the app logs them) */
static void pocki_ma_log(void *pUserData, ma_uint32 level, const char *pMessage) {
    (void)pUserData;
    if (level != MA_LOG_LEVEL_DEBUG || !pMessage) return;
    if (strstr(pMessage, "EPIPE (write)") || strstr(pMessage, "underrun")) {
        PockiEngine *eng = atomic_load_explicit(&g_engine, memory_order_acquire);
        if (eng) pocki_record_xrun(eng);
    }
}

static ma_context *pocki_context(void) {
    if (!g_context_ready) {
        if (ma_context_init(NULL, 0, NULL, &g_context) != MA_SUCCESS) return NULL;
        ma_log_register_callback(ma_context_get_log(&g_context), ma_log_callback_init(pocki_ma_log, NULL));
        g_context_ready = 1;
    }
    return &g_context;
}

static void pocki_ma_callback(ma_device *pDevice, void *pOutput, const void *pInput, ma_uint32 frameCount) {
    (void)pDevice;
    (void)pInput;
    atomic_fetch_add_explicit(&g_cb_ticks, 1, memory_order_relaxed);
#ifdef POCKI_RT_AUDIO
    if (atomic_load_explicit(&g_rt_prio, memory_order_relaxed) < 0) pocki_try_realtime();
#endif
    PockiEngine *eng = atomic_load_explicit(&g_engine, memory_order_acquire);
    if (eng && pOutput && frameCount > 0) {
        pocki_render(eng, (float *)pOutput, (uint32_t)frameCount);
    }
}

static void pocki_ma_notification(const ma_device_notification *pNotification) {
    if (!pNotification) return;
    if (atomic_load_explicit(&g_stopping, memory_order_acquire)) return;
    switch (pNotification->type) {
    case ma_device_notification_type_stopped:
    case ma_device_notification_type_rerouted:
    case ma_device_notification_type_interruption_ended: {
        PockiEngine *eng = atomic_load_explicit(&g_engine, memory_order_acquire);
        if (eng) pocki_record_xrun(eng);
        atomic_store_explicit(&g_need_restart, 1, memory_order_release);
        break;
    }
    default:
        break;
    }
}

#ifdef POCKI_RT_AUDIO
/* POCKIDSP_PREFER_USB=1 (the handheld image sets it): play through a USB
 * sound card (USB-C headphones or adapter) whenever one is plugged in, and
 * move to it or back while running. Desktops leave the choice to the OS. */
#include <dirent.h>
#include <unistd.h>
static int g_prefer_usb = -1;      /* -1 not read yet */
static char g_card[32];            /* ALSA id of the USB card in use, "" default */
static char g_failed_card[32];     /* USB card that failed open (don't retry every 1 s) */
static uint32_t g_usb_check = 0u;
static int g_snd_inotify_fd = -2;  /* -2 = uninit, -1 = unavailable, >=0 = watching /dev/snd */
static uint32_t g_usb_settle = 0u; /* follow-up frames after /dev/snd change for slow USB DACs */

static void pocki_snd_watch_init(void) {
    if (g_snd_inotify_fd != -2) return;
    int fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (fd < 0) {
        g_snd_inotify_fd = -1;
        return;
    }
    if (inotify_add_watch(fd, "/dev/snd", IN_CREATE | IN_DELETE) < 0) {
        close(fd);
        g_snd_inotify_fd = -1;
        return;
    }
    g_snd_inotify_fd = fd;
}

static void pocki_snd_watch_close(void) {
    if (g_snd_inotify_fd >= 0) close(g_snd_inotify_fd);
    g_snd_inotify_fd = -2;
    g_usb_settle = 0u;
}

static int pocki_snd_watch_ready(void) {
    pocki_snd_watch_init();
    if (g_snd_inotify_fd < 0) {
        /* Fallback when inotify is unavailable: poll ~1 Hz */
        if (++g_usb_check >= 60u) { g_usb_check = 0u; return 1; }
        return 0;
    }
    char buf[512];
    int changed = 0;
    while (read(g_snd_inotify_fd, buf, sizeof buf) > 0) {
        changed = 1;
    }
    if (changed) {
        /* Schedule one follow-up scan ~0.5 s later in case /proc/asound/cardN/pcm*p
         * finishes registering just after /dev/snd/controlCN appears. */
        g_usb_settle = 30u;
        return 1;
    }
    if (g_usb_settle > 0u) {
        if (--g_usb_settle == 0u) return 1;
    }
    return 0;
}

static int pocki_prefer_usb(void) {
    if (g_prefer_usb < 0) {
        const char *env = getenv("POCKIDSP_PREFER_USB");
        g_prefer_usb = env && *env && *env != '0';
    }
    return g_prefer_usb;
}

static int pocki_card_has_playback(int c) {
    char dirpath[64];
    snprintf(dirpath, sizeof dirpath, "/proc/asound/card%d", c);
    DIR *d = opendir(dirpath);
    if (!d) return 0;
    int has_p = 0;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        size_t n = strlen(e->d_name);
        if (n >= 5 && strncmp(e->d_name, "pcm", 3) == 0 && e->d_name[n - 1] == 'p') {
            has_p = 1;
            break;
        }
    }
    closedir(d);
    return has_p;
}

/* ALSA id of the first USB playback sound card, or "" */
static void pocki_usb_card(char *out, size_t len) {
    out[0] = '\0';
    for (int c = 0; c < 8; c++) {
        char path[64];
        snprintf(path, sizeof path, "/proc/asound/card%d/usbid", c);
        if (access(path, F_OK) != 0) continue;
        if (!pocki_card_has_playback(c)) continue;
        snprintf(path, sizeof path, "/proc/asound/card%d/id", c);
        FILE *f = fopen(path, "r");
        if (!f) continue;
        if (fgets(out, (int)len, f)) out[strcspn(out, "\r\n")] = '\0';
        fclose(f);
        if (out[0]) return;
    }
}
#endif

static int pocki_host_open(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    atomic_store_explicit(&g_engine, eng, memory_order_release);
    g_sample_rate = sample_rate > 0.0f ? sample_rate : 44100.0f;
    g_period_frames = period_frames > 0u ? period_frames : 256u;

    ma_device_config cfg = ma_device_config_init(ma_device_type_playback);
    cfg.playback.format      = ma_format_f32;
    cfg.playback.channels    = 2;
    cfg.sampleRate           = (ma_uint32)g_sample_rate;
    cfg.periodSizeInFrames   = g_period_frames;
    cfg.periods              = 2;
    cfg.performanceProfile   = ma_performance_profile_low_latency;
    cfg.dataCallback         = pocki_ma_callback;
    cfg.notificationCallback = pocki_ma_notification;

    atomic_store_explicit(&g_rt_prio, -1, memory_order_release);
    int ok = 0;
#ifdef POCKI_RT_AUDIO
    g_card[0] = '\0';
    g_failed_card[0] = '\0';
    ma_context *ctx = pocki_context();
    if (pocki_prefer_usb() && ctx && ctx->backend == ma_backend_alsa) {
        char card[32];
        pocki_usb_card(card, sizeof card);
        if (card[0]) {
            ma_device_id id;
            memset(&id, 0, sizeof id);
            snprintf(id.alsa, sizeof id.alsa, "default:CARD=%s", card);
            cfg.playback.pDeviceID = &id;
            ok = ma_device_init(ctx, &cfg, &g_device) == MA_SUCCESS;
            cfg.playback.pDeviceID = NULL;
            if (ok) {
                snprintf(g_card, sizeof g_card, "%s", card);
            } else {
                snprintf(g_failed_card, sizeof g_failed_card, "%s", card);
            }
        }
    }
#endif
    if (!ok && ma_device_init(pocki_context(), &cfg, &g_device) != MA_SUCCESS) {
        return 0;
    }
    /* Clear stop/restart flags BEFORE starting so immediate reroute/stop
     * notifications delivered right after start are never dropped. */
    atomic_store_explicit(&g_stopping, 0, memory_order_release);
    atomic_store_explicit(&g_need_restart, 0, memory_order_release);
    if (ma_device_start(&g_device) != MA_SUCCESS) {
        atomic_store_explicit(&g_stopping, 1, memory_order_release);
        ma_device_uninit(&g_device);
        return 0;
    }
    atomic_store_explicit(&g_running, 1, memory_order_release);
    return 1;
}

static int pocki_host_start_now(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    g_retry_countdown = 0u;
    ma_timer timer;
    ma_timer_init(&timer);
    int ok = pocki_host_open(eng, sample_rate, period_frames);
    atomic_store_explicit(&g_open_ms, (int)(ma_timer_get_time_in_seconds(&timer) * 1000.0 + 0.5),
                          memory_order_relaxed);
    if (!ok) {
        atomic_store_explicit(&g_engine, NULL, memory_order_release);
        return 0;
    }
    atomic_store_explicit(&g_want_running, 1, memory_order_release);
    return 1;
}

#ifdef POCKI_ASYNC_OPEN
static pthread_t g_open_thread;
static int g_open_thread_live = 0;   /* main thread only */
static PockiEngine *g_open_eng = NULL;
static float g_open_rate = 44100.0f;
static uint32_t g_open_period = 256u;

static void *pocki_open_main(void *arg) {
    (void)arg;
    int ok = pocki_host_start_now(g_open_eng, g_open_rate, g_open_period);
    atomic_store_explicit(&g_open_state, ok ? 2 : 3, memory_order_release);
    return NULL;
}

/* Main thread: wait for a background open to end, if one is running */
static void pocki_open_join(void) {
    if (g_open_thread_live) {
        pthread_join(g_open_thread, NULL);
        g_open_thread_live = 0;
    }
}
#else
static void pocki_open_join(void) {}
#endif

int pocki_host_start(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    if (!eng) return 0;
    pocki_open_join();
    if (atomic_load_explicit(&g_want_running, memory_order_acquire)
        || atomic_load_explicit(&g_running, memory_order_acquire)) {
        pocki_host_stop();
    }
    int ok = pocki_host_start_now(eng, sample_rate, period_frames);
    atomic_store_explicit(&g_open_state, ok ? 2 : 3, memory_order_release);
    return ok;
}

/* Open the sound device on a helper thread and return at once: some codecs
 * take a few hundred ms to power up (the speaker amplifier), and the app can
 * draw its first frames meanwhile. The engine takes commands from now on; it
 * renders them once the device runs. pocki_host_start_status() tells when it
 * is done. Without threads here it opens straight away. */
int pocki_host_start_async(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    if (!eng) return 0;
#ifdef POCKI_ASYNC_OPEN
    pocki_open_join();
    if (atomic_load_explicit(&g_want_running, memory_order_acquire)
        || atomic_load_explicit(&g_running, memory_order_acquire)) {
        pocki_host_stop();
    }
    g_open_eng = eng;
    g_open_rate = sample_rate;
    g_open_period = period_frames;
    atomic_store_explicit(&g_open_state, 1, memory_order_release);
    if (pthread_create(&g_open_thread, NULL, pocki_open_main, NULL) == 0) {
        g_open_thread_live = 1;
        return 1;
    }
    /* no thread: open here */
#endif
    return pocki_host_start(eng, sample_rate, period_frames);
}

/* 0 still opening, 1 open and running, -1 failed (or never started) */
int pocki_host_start_status(void) {
    int st = atomic_load_explicit(&g_open_state, memory_order_acquire);
    if (st == 1) return 0;
    pocki_open_join();
    return st == 2 ? 1 : -1;
}

/* How long the last open took, in ms (on whichever thread did it) */
int pocki_host_open_ms(void) {
    return atomic_load_explicit(&g_open_ms, memory_order_relaxed);
}

void pocki_host_stop(void) {
    pocki_open_join();               /* a background open finishes first */
    atomic_store_explicit(&g_open_state, 0, memory_order_release);
    atomic_store_explicit(&g_want_running, 0, memory_order_release);
    atomic_store_explicit(&g_stopping, 1, memory_order_release);
    atomic_store_explicit(&g_need_restart, 0, memory_order_release);
    g_retry_countdown = 0u;
    g_stall_timer_ready = 0;
#ifdef POCKI_RT_AUDIO
    pocki_snd_watch_close();
#endif
    if (atomic_exchange(&g_running, 0)) {
        ma_device_uninit(&g_device);
    }
    atomic_store_explicit(&g_engine, NULL, memory_order_release);
}

int pocki_host_is_running(void) {
    return atomic_load_explicit(&g_running, memory_order_acquire);
}

int pocki_host_poll(void) {
    if (!atomic_load_explicit(&g_want_running, memory_order_acquire)) return 0;
    PockiEngine *eng = atomic_load_explicit(&g_engine, memory_order_acquire);
    if (!eng) return 0;

    if (atomic_load_explicit(&g_running, memory_order_acquire)) {
#ifdef POCKI_RT_AUDIO
        /* Event-driven USB playback hotplug via Linux inotify on /dev/snd
         * (zero idle /proc/asound polling on the UI thread; falls back to ~1 Hz
         * if inotify is unavailable). */
        ma_context *ctx = pocki_context();
        if (pocki_prefer_usb() && ctx && ctx->backend == ma_backend_alsa && pocki_snd_watch_ready()) {
            char card[32];
            pocki_usb_card(card, sizeof card);
            if (!card[0]) {
                g_failed_card[0] = '\0';
            }
            if (!(card[0] && strcmp(card, g_failed_card) == 0) && strcmp(card, g_card) != 0) {
                atomic_store_explicit(&g_stopping, 1, memory_order_release);
                ma_device_uninit(&g_device);
                atomic_store_explicit(&g_running, 0, memory_order_release);
                g_retry_countdown = 0u;
                g_stall_timer_ready = 0;
                return pocki_host_open(eng, g_sample_rate, g_period_frames);
            }
        }
#endif
        /* Watchdog: if the OS audio callback stops firing (e.g. ALSA/dmix
         * timer stuck in SNDRV_PCM_STATE_SUSPENDED after s2idle), force a
         * full device teardown and reopen. */
        uint64_t ticks = atomic_load_explicit(&g_cb_ticks, memory_order_relaxed);
        int stalled = 0;
        if (!g_stall_timer_ready || ticks != g_last_cb_ticks) {
            g_last_cb_ticks = ticks;
            ma_timer_init(&g_stall_timer);
            g_stall_timer_ready = 1;
        } else if (ma_timer_get_time_in_seconds(&g_stall_timer) >= 0.75) {
            stalled = 1;
        }

        int need_restart = atomic_exchange(&g_need_restart, 0);
        const int is_alsa = g_device.pContext && g_device.pContext->backend == ma_backend_alsa;
        if (!stalled && ma_device_is_started(&g_device)) {
            if (!need_restart) return 0;
            /* Desktop backends (CoreAudio, WASAPI, PulseAudio...) reroute in
             * place and keep running: leave them be, as before, instead of
             * tearing the device down on every default-device change. */
            if (!is_alsa) return 1;
        }

        /* On ALSA (where s2idle leaves PCM handles in SNDRV_PCM_STATE_SUSPENDED
         * and lightweight ma_device_start() can succeed into a dead poll() loop),
         * or whenever the callback stalled or ma_worker_thread raced its stopped
         * notification ahead of state=stopped, always tear down and reopen. */
        if (!stalled && !is_alsa && !ma_device_is_started(&g_device)) {
            if (ma_device_start(&g_device) == MA_SUCCESS) {
                g_stall_timer_ready = 0;
                return 1;
            }
        }

        atomic_store_explicit(&g_stopping, 1, memory_order_release);
        ma_device_uninit(&g_device);
        atomic_store_explicit(&g_running, 0, memory_order_release);
        g_retry_countdown = 0u;
        g_stall_timer_ready = 0;
    }

    /* Device is down while host wants audio: retry reopen with short backoff
     * so ALSA wake-from-suspend recovery never permanently gives up. */
    if (g_retry_countdown > 0u) {
        g_retry_countdown--;
        return 0;
    }
    if (pocki_host_open(eng, g_sample_rate, g_period_frames)) {
        g_stall_timer_ready = 0;
        return 1;
    }
    g_retry_countdown = 15u;
    return 0;
}

const char *pocki_host_describe(void) {
    if (!atomic_load_explicit(&g_running, memory_order_acquire)) return "stopped";
    ma_uint32 rate = g_device.playback.internalSampleRate;
    ma_uint32 period = g_device.playback.internalPeriodSizeInFrames;
    ma_uint32 periods = g_device.playback.internalPeriods;
    int rt = atomic_load_explicit(&g_rt_prio, memory_order_acquire);
    char rtText[32];
    if (rt > 0) snprintf(rtText, sizeof rtText, "real-time %d", rt);
    else snprintf(rtText, sizeof rtText, "%s", rt == 0 ? "normal priority" : "priority not set yet");
    const char *card = "";
#ifdef POCKI_RT_AUDIO
    card = g_card;
#endif
    snprintf(g_describe, sizeof g_describe, "%s%s%s %u Hz %s, %u x %u frames (%.1f ms), %s",
             ma_get_backend_name(g_device.pContext->backend), card[0] ? " USB " : "", card,
             (unsigned)rate,
             ma_get_format_name(g_device.playback.internalFormat), (unsigned)periods, (unsigned)period,
             rate ? 1000.0 * (double)period * (double)periods / (double)rate : 0.0, rtText);
    return g_describe;
}

const char *pocki_host_backend_name(void) {
    if (!atomic_load_explicit(&g_running, memory_order_acquire)) return "stopped";
    return ma_get_backend_name(g_device.pContext->backend);
}
