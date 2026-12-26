/*
 * native/include/pockidsp.h — Public C ABI for Pockimusi Audio Engine v2
 *
 * Portable C99/C11 interface shared by:
 *   - LuaJIT FFI (pockimusi/src/synth/backend_native.lua)
 *   - WebAssembly AudioWorklet (native/src/wasm_exports.c)
 *   - Native C tests & benchmarks (native/tests/)
 *   - Future MCU targets (Daisy Seed / Teensy 4.1)
 *
 * Rules:
 *   - Zero heap allocation inside the DSP core: caller allocates
 *     pocki_mem_size() bytes (16-byte aligned) and passes it to pocki_init().
 *   - All pocki_cmd_* functions are lock-free SPSC producer calls; only
 *     pocki_render() mutates DSP state on the audio thread.
 */

#ifndef POCKIDSP_H
#define POCKIDSP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) || defined(__CYGWIN__)
  #if defined(POCKIDSP_BUILDING_DLL)
    #define POCKI_API __declspec(dllexport)
  #else
    #define POCKI_API
  #endif
#elif defined(__GNUC__) || defined(__clang__)
  #define POCKI_API __attribute__((visibility("default")))
#else
  #define POCKI_API
#endif

/* Master live FX bitmask (pocki_cmd_master.live_fx_mask) */
#define POCKI_LIVE_STUTTER (1u << 0)
#define POCKI_LIVE_HALF    (1u << 1)
#define POCKI_LIVE_LP      (1u << 2)
#define POCKI_LIVE_CRUSH   (1u << 3)
/* pocki_cmd_master live_fx_mask high bits: the playhead's beat inside the
 * 4/4 bar (bits 4-5), valid when bit 7 is set. Lets the GATE pedal's 16-step
 * pattern start on beat 1. Hosts that never set bit 7 keep the old behaviour. */
#define POCKI_MASTER_BAR_VALID (1u << 7)
#define POCKI_MASTER_BAR_SHIFT 4u

/* Track FX IDs (match Catalog.FX_CATALOG 1-based indices; 0 = empty) */
enum {
    POCKI_FX_NONE    = 0,
    POCKI_FX_TONE    = 1,
    POCKI_FX_HPF     = 2,
    POCKI_FX_RADIO   = 3,
    POCKI_FX_DRIVE   = 4,
    POCKI_FX_PUNCH   = 5,
    POCKI_FX_CHORUS  = 6,
    POCKI_FX_FLANGE  = 7,
    POCKI_FX_RING    = 8,
    POCKI_FX_ECHO    = 9,
    POCKI_FX_SPACE   = 10,
    POCKI_FX_CRUSH   = 11,
    POCKI_FX_TAPE    = 12,
    POCKI_FX_PHASER  = 13,
    POCKI_FX_TREM    = 14,
    POCKI_FX_GATE    = 15,
    POCKI_FX_SHIMMER = 16
};

/* Custom synth patch (patch_idx == 43) parameter IDs */
enum {
    POCKI_CP_WAVE      = 0,  /* 0..5: SAW, SQR, TRI, SINE, SUPER, PULSE */
    POCKI_CP_SUB       = 1,  /* 0..1 */
    POCKI_CP_DETUNE    = 2,  /* 0..1 */
    POCKI_CP_CUTOFF    = 3,  /* 0..1 */
    POCKI_CP_RESO      = 4,  /* 0..1 */
    POCKI_CP_ENV_AMT   = 5,  /* 0..1 */
    POCKI_CP_ATTACK    = 6,  /* 0..1 */
    POCKI_CP_DECAY     = 7,  /* 0..1 */
    POCKI_CP_SUSTAIN   = 8,  /* 0..1 */
    POCKI_CP_RELEASE   = 9,  /* 0..1 */
    POCKI_CP_LFO_RATE  = 10, /* 0..1 */
    POCKI_CP_LFO_DEPTH = 11, /* 0..1 */
    POCKI_CP_DRIVE     = 12, /* 0..1 */
    POCKI_CP_COUNT     = 13
};

/* Wobble LFO shapes */
enum {
    POCKI_WOB_SINE    = 0,
    POCKI_WOB_SAW     = 1,
    POCKI_WOB_SQUARE  = 2,
    POCKI_WOB_STEPPED = 3
};

typedef struct PockiEngine PockiEngine;

typedef struct {
    float attack_sec;     /* < 0 = patch default */
    float release_sec;    /* < 0 = patch default */
    float glide_from;     /* NaN = none */
    float glide_rate;     /* 1/sec (<= 0 = default 18.0) */
    float bright;         /* 0..1 */
    float move;           /* 0..1 */
    uint8_t vibrato;      /* 0/1 */
    uint8_t no_attack;    /* 0/1 */
    int8_t  register_oct; /* instrument register (e.g. 3 for Bass, 4 for Lead/Pad) */
    uint8_t voice_budget; /* per-track voice stealing budget (0 = unlimited) */
    float   decay_mod;    /* one-shot length multiplier (<= 0 = 1.0) */
} PockiNoteOpts;

typedef struct {
    float track_rms[4];
    float track_peak[4];
    float master_rms_l;
    float master_rms_r;
    float master_peak_l;
    float master_peak_r;
    float limiter_gr;     /* gain reduction 0..1 (0 = none, 1 = full) */
    float pump_now[4];    /* current sidechain pump gain 0..1 */
    uint64_t sample_pos;  /* authoritative audio clock (rendered frames) */
    uint32_t active_voices;
    uint32_t xruns;       /* audio buffer underruns (diagnostics) */
    uint32_t cmd_drops;   /* dropped commands if SPSC ring or pending queue overflowed */
    uint32_t nan_resets;  /* self-heal resets triggered by any non-finite DSP output */
} PockiTelemetry;

/* Lifecycle & memory (zero malloc inside core) */
POCKI_API size_t   pocki_mem_size(void);
POCKI_API uint32_t pocki_patch_count(void);
POCKI_API uint32_t pocki_drum_count(void);
POCKI_API uint32_t pocki_fx_count(void);
POCKI_API int      pocki_init(PockiEngine *eng, float sample_rate, uint32_t seed);
POCKI_API void     pocki_reset(PockiEngine *eng);

/* The pre-rendered drum bank as one blob, kept between launches so pocki_init
 * needn't render it again (most of its time). After a first pocki_init:
 * pocki_pcm_bank_blob_size() bytes from pocki_pcm_bank_export(). Next launch,
 * on a fresh arena BEFORE pocki_init: pocki_pcm_bank_import() returns 1 if
 * the blob is whole and for this sample rate (pocki_init then keeps it), 0
 * otherwise (pocki_init renders the bank as usual). Only hand a blob back to
 * the same library build that made it. */
POCKI_API uint32_t pocki_pcm_bank_blob_size(const PockiEngine *eng);
POCKI_API uint32_t pocki_pcm_bank_export(const PockiEngine *eng, void *out, uint32_t cap);
POCKI_API int      pocki_pcm_bank_import(PockiEngine *eng, const void *blob, uint32_t len,
                                         float sample_rate);
POCKI_API int      pocki_pcm_bank_copy(PockiEngine *dst, const PockiEngine *src,
                                       float sample_rate);

/* Lock-free command queue (at_sample == 0 means ASAP / next block offset 0).
 * Returns 1 on success, 0 if queue full. */
POCKI_API int pocki_cmd_note_on(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                                uint8_t track, uint16_t patch_idx, float semis, float vel,
                                const PockiNoteOpts *opts);
POCKI_API int pocki_cmd_note_off(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                                 float damp_sec);
POCKI_API int pocki_cmd_voice_resume(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id);
POCKI_API int pocki_cmd_voice_pitch(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                                    float semis, float glide_rate, uint8_t instant);
POCKI_API int pocki_cmd_voice_tone(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                                   float bright, float move);
POCKI_API int pocki_cmd_voice_wobble(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                                     float rate_hz, uint8_t shape, float depth, uint8_t open);
POCKI_API int pocki_cmd_drum(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                             uint16_t drum_idx, float semis, float vel,
                             float decay_mod, float tone);
POCKI_API int pocki_cmd_choke_track(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                                    float fade_sec);
POCKI_API int pocki_cmd_cancel_future(PockiEngine *eng, uint64_t after_sample);

/* Mix, FX & transport state (pushed through the same lock-free queue) */
POCKI_API int pocki_cmd_track_mix(PockiEngine *eng, uint8_t track, float vol, float pan,
                                  uint8_t muted, uint8_t pump_level);
POCKI_API int pocki_cmd_track_fx(PockiEngine *eng, uint8_t track, uint8_t slot,
                                 uint8_t fx_id, uint8_t on, float amount);
POCKI_API int pocki_cmd_track_fx_ex(PockiEngine *eng, uint8_t track, uint8_t slot,
                                    uint8_t fx_id, uint8_t on,
                                    float p0, float p1, float p2);
POCKI_API int pocki_cmd_custom_param(PockiEngine *eng, uint8_t track,
                                     uint8_t param_id, float value);
POCKI_API int pocki_cmd_master(PockiEngine *eng, float vol, float fade, float bpm,
                               uint8_t playing, float beat_phase, uint8_t live_fx_mask);

/* Audio rendering & lock-free seqlock telemetry */
POCKI_API void pocki_render(PockiEngine *eng, float *interleaved_lr, uint32_t frames);
POCKI_API void pocki_render_i16(PockiEngine *eng, int16_t *interleaved_lr, uint32_t frames);
POCKI_API void pocki_read_telemetry(const PockiEngine *eng, PockiTelemetry *out);
POCKI_API void pocki_record_xrun(PockiEngine *eng);

/* A drum hit now, from the button thread: its own queue, so it never shares the
 * single-producer command queue with the app's thread. 0 when it is full. */
POCKI_API int pocki_cmd_drum_live(PockiEngine *eng, uint8_t track, uint16_t drum_idx,
                                  float semis, float vel, float decay_mod, float tone);

/* Button thread (fast_keys.c, Linux with evdev; elsewhere start returns 0).
 * Buttons are in Input.BUTTON_LIST order: UP DOWN LEFT RIGHT, the pads
 * B A Y X, then L1 R1 L2 R2 SELECT START. */
#define POCKI_KEYS_BUTTONS   14
#define POCKI_KEYS_FIRST_PAD 4
#define POCKI_KEYS_PADS      4
typedef struct {
    float    semis, vel, decay, tone;
    uint16_t drum;
    uint8_t  track;
    uint8_t  reserved;
} PockiPadHit;
/* device: the evdev name; index: each button's SDL joystick button (0-based) */
POCKI_API int  pocki_keys_start(PockiEngine *eng, const char *device, const int16_t *index);
/* The same from an open file of input_events (it is closed at the end) */
POCKI_API int  pocki_keys_start_fd(PockiEngine *eng, int fd, const uint16_t *codes);
POCKI_API void pocki_keys_stop(void);
POCKI_API int  pocki_keys_running(void);
/* What the 4 pads play while exactly the other buttons in `others` are down;
 * hits == NULL: nothing, leave every press to the app */
POCKI_API void pocki_keys_arm(uint32_t others, const PockiPadHit *hits);
/* The app saw a press. 1: the thread already played it; 0: the app plays it */
POCKI_API int  pocki_keys_take(int pad);
/* 1 (once): the thread played a tap that was over before the app took it */
POCKI_API int  pocki_keys_take_tap(int pad);
/* Drop presses the app isn't going to take (a page has the buttons) */
POCKI_API void pocki_keys_forget(void);
POCKI_API void pocki_keys_stats(uint32_t *played, uint32_t *declined, uint32_t *worst_us);

/* Worst-case 24-voice + full FX benchmark helpers (run on an isolated engine) */
POCKI_API void pocki_bench_setup(PockiEngine *eng);
POCKI_API void pocki_bench_setup_heavy(PockiEngine *eng);

/* Optional native audio output shim (Shim B: miniaudio.h).
 * Available in desktop/PortMaster shared libs; stubbed out on wasm32/MCU. */
POCKI_API int  pocki_host_start(PockiEngine *eng, float sample_rate, uint32_t period_frames);
/* Open the device on a helper thread and return at once (1: taken). Then
 * pocki_host_start_status(): 0 still opening, 1 running, -1 failed. */
POCKI_API int  pocki_host_start_async(PockiEngine *eng, float sample_rate, uint32_t period_frames);
POCKI_API int  pocki_host_start_status(void);
POCKI_API int  pocki_host_open_ms(void);
POCKI_API void pocki_host_stop(void);
POCKI_API int  pocki_host_is_running(void);
POCKI_API int  pocki_host_poll(void);
POCKI_API const char *pocki_host_backend_name(void);
/* The open sound device: backend, rate, format, periods x frames, buffer ms */
POCKI_API const char *pocki_host_describe(void);

#ifdef __cplusplus
}
#endif

#endif /* POCKIDSP_H */
