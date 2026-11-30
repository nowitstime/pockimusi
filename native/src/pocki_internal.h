/*
 * native/src/pocki_internal.h — Internal DSP Core Structures & Voice Modules
 *
 * Shared across engine.c, voice_sub.c (and Phase N3/N4 voice/FX modules).
 * Zero external headers beyond freestanding stdint/stddef/stdatomic.
 */

#ifndef POCKI_INTERNAL_H
#define POCKI_INTERNAL_H

#include "pockidsp.h"
#include "dsp_math.h"

#include <stdatomic.h>

/* --------------------------------------------------------------------------
 * Compile-time profiles (shrinkable for SRAM-constrained MCUs in §10)
 * -------------------------------------------------------------------------- */
#ifndef POCKI_MAX_VOICES
  #define POCKI_MAX_VOICES 32
#endif
#ifndef POCKI_NUM_TRACKS
  #define POCKI_NUM_TRACKS 4
#endif
#ifndef POCKI_CMD_QUEUE_SIZE
  #define POCKI_CMD_QUEUE_SIZE 512 /* power of 2 */
#endif
#ifndef POCKI_PENDING_MAX
  #define POCKI_PENDING_MAX 256
#endif
#ifndef POCKI_ECHO_MAX_SAMPLES
  #define POCKI_ECHO_MAX_SAMPLES 44100 /* ~1.0s stereo delay per track */
#endif
#ifndef POCKI_LIMITER_LOOKAHEAD
  #define POCKI_LIMITER_LOOKAHEAD 96 /* ~2.18 ms @ 44.1 kHz */
#endif

#define POCKI_CMD_MASK (POCKI_CMD_QUEUE_SIZE - 1u)
#define POCKI_NUM_BUSES (POCKI_NUM_TRACKS + 1) /* 0..3 = tracks 1..4, 4 = aux/click */

/* Freeverb-style stereo reverb comb/allpass delay lengths @ 44.1 kHz */
#define REV_C0 1116
#define REV_C1 1188
#define REV_C2 1277
#define REV_C3 1356
#define REV_A0 556
#define REV_A1 441
#define REV_SPREAD 23

/* --------------------------------------------------------------------------
 * Lock-free SPSC Command Packet
 * -------------------------------------------------------------------------- */
enum {
    CMD_NONE = 0,
    CMD_RESET,
    CMD_NOTE_ON,
    CMD_NOTE_OFF,
    CMD_VOICE_RESUME,
    CMD_VOICE_PITCH,
    CMD_VOICE_TONE,
    CMD_VOICE_WOBBLE,
    CMD_DRUM,
    CMD_CHOKE_TRACK,
    CMD_CANCEL_FUTURE,
    CMD_TRACK_MIX,
    CMD_TRACK_FX,
    CMD_MASTER
};

typedef struct {
    uint64_t at_sample;
    uint64_t seq;          /* render-thread arrival order for strict FIFO at equal at_sample */
    uint32_t voice_id;
    uint16_t idx;          /* patch_idx or drum_idx */
    uint8_t  type;
    uint8_t  track;        /* 1..4, 0/5 = aux */
    uint8_t  u8_a;         /* slot / instant / shape / muted / fx_id / playing */
    uint8_t  u8_b;         /* fx_id / on / pump_level / open / vibrato / live_fx_mask */
    uint8_t  u8_c;         /* no_attack / voice_budget */
    int8_t   i8_a;         /* register_oct */
    float    f0;
    float    f1;
    float    f2;
    float    f3;
    float    f4;
    float    f5;
    float    f6;
    float    f7;           /* decay_mod */
} PockiCmd;

/* --------------------------------------------------------------------------
 * Voice & Subtractive Preset Types
 * -------------------------------------------------------------------------- */
enum {
    VOICE_OFF = 0,
    VOICE_PITCHED = 1,
    VOICE_DRUM = 2
};

enum {
    ENV_ATTACK = 0,
    ENV_SUSTAIN = 1,
    ENV_RELEASE = 2
};

enum {
    SUB_OSC_SAW = 0,
    SUB_OSC_SQUARE = 1,
    SUB_OSC_SINE = 2,
    SUB_OSC_UNISON2 = 3,   /* stereo pair (+/- detune) + optional sub */
    SUB_OSC_UNISON4 = 4    /* lush 4-saw stereo ensemble (pad_warm / supersaw) */
};

typedef struct {
    uint8_t osc_mode;       /* SUB_OSC_* */
    uint8_t sub_wave;       /* 0=none, 1=sine -1oct, 2=square -1oct */
    float   sub_mix;        /* 0..1 */
    float   detune_cents;   /* fixed-cent stereo detune */
    float   stereo_width;   /* 0..1 */
    float   cutoff_base;    /* base cutoff Hz when bright=0, fenv=0 */
    float   bright_oct;     /* octaves swept by bright (0..1) */
    float   fenv_oct;       /* octaves swept by filter envelope */
    float   fenv_atk;       /* filter envelope attack sec */
    float   fenv_dec;       /* filter envelope decay sec */
    float   fenv_sus;       /* filter envelope sustain level (0..1) */
    float   res_q;          /* filter resonance Q */
    float   vel_to_cut;     /* velocity -> extra cutoff octaves */
    float   drive;          /* gentle post-filter saturation (1.0 = clean) */
    float   pitch_env_semi; /* initial pitch drop semitones (e.g. +14 for 808) */
    float   pitch_env_dec;  /* pitch envelope decay sec */
    float   amp_atk;        /* default amp attack sec */
    float   amp_dec;        /* amp decay to sustain (0 = none) */
    float   amp_sus;        /* amp sustain level (0..1) */
    float   amp_rel;        /* default amp release sec */
    float   out_gain;       /* output level normalization */
} PockiSubPreset;

typedef struct {
    uint8_t  kind;         /* VOICE_OFF / VOICE_PITCHED / VOICE_DRUM */
    uint8_t  track_bus;    /* 0..3 = tracks 1..4, 4 = aux */
    uint8_t  env_stage;
    uint8_t  osc_mode;     /* SUB_OSC_* */
    uint8_t  sub_wave;     /* 0=none, 1=sine, 2=square */
    uint8_t  vibrato;
    uint8_t  wob_shape;
    uint8_t  wob_open;
    uint8_t  drum_cat;     /* 0=kick, 1=snare, 2=hat, 3=perc */
    uint16_t patch_idx;
    uint16_t drum_idx;
    uint32_t voice_id;
    uint64_t born_sample;

    float phase;
    float phase2;
    float phase3;
    float phase4;
    float sub_phase;
    float vib_phase;
    float drift_phase;
    float wob_phase;

    float cur_semis;
    float target_semis;
    float reg_shift;
    float glide_rate;
    float vel;
    float env;
    float attack_sec;
    float decay_sec;
    float release_sec;
    float release_from;
    float sustain_lvl;
    float bright;
    float bright_now;
    float move;
    float wob_rate_hz;
    float wob_depth;
    float pan_l;
    float pan_r;

    /* Subtractive voice parameters & envelopes (voice_sub.c) */
    float sub_mix;
    float detune_cents;
    float stereo_width;
    float cutoff_base;
    float bright_oct;
    float fenv_oct;
    float fenv_atk;
    float fenv_dec;
    float fenv_sus;
    float fenv_val;
    uint8_t fenv_stage; /* 0=atk, 1=dec/sus */
    float res_q;
    float vel_to_cut;
    float drive;
    float pitch_env_semi;
    float pitch_env_val;
    float pitch_env_dec;
    float out_gain;

    /* Drum one-shot state (incl. 6-osc metallic hat bank) */
    float drum_age;
    float drum_dur;
    float drum_f0;
    float drum_f1;
    float drum_sweep_k;
    float drum_decay_k;
    float drum_tone;
    float hat_p[6];

    /* True stereo ZDF SVF pair */
    PockiSVF filter_l;
    PockiSVF filter_r;
} PockiVoice;

typedef struct {
    float   vol_target;
    float   vol_now;
    float   pan_target;
    float   pan_l;
    float   pan_r;
    uint8_t muted;
    float   mute_gain;
    uint8_t pump_level;
    float   kick_age;

    /* 4 swappable FX slots */
    uint8_t fx_id[4];
    uint8_t fx_on[4];
    float   fx_amt[4];

    /* Active filter SVFs (L/R) */
    PockiSVF svf_l;
    PockiSVF svf_r;
    uint8_t  filter_mode; /* 0=off, 1=tone(LP), 2=hpf, 3=radio(BP) */
    float    filter_amt;

    /* Per-track FX flags & amounts (echo delay buffers live in PockiTrackEcho) */
    float    echo_amt;
    uint8_t  echo_on;
    float    space_amt;
    uint8_t  space_on;
    float    drive_amt;
    uint8_t  drive_on;

    /* Per-track meter accumulators (decayed per block) */
    float    rms_env;
    float    peak_env;
} PockiTrackBus;

typedef struct {
    uint32_t pos;
    float    l[POCKI_ECHO_MAX_SAMPLES];
    float    r[POCKI_ECHO_MAX_SAMPLES];
    float    lp_l;
    float    lp_r;
} PockiTrackEcho;

typedef struct {
    float c0_l[REV_C0], c0_r[REV_C0 + REV_SPREAD];
    float c1_l[REV_C1], c1_r[REV_C1 + REV_SPREAD];
    float c2_l[REV_C2], c2_r[REV_C2 + REV_SPREAD];
    float c3_l[REV_C3], c3_r[REV_C3 + REV_SPREAD];
    float a0_l[REV_A0], a0_r[REV_A0 + REV_SPREAD];
    float a1_l[REV_A1], a1_r[REV_A1 + REV_SPREAD];
    uint32_t ic0_l, ic0_r, ic1_l, ic1_r, ic2_l, ic2_r, ic3_l, ic3_r;
    uint32_t ia0_l, ia0_r, ia1_l, ia1_r;
    float lp0_l, lp0_r, lp1_l, lp1_r, lp2_l, lp2_r, lp3_l, lp3_r;
} PockiReverb;

typedef struct {
    float buf_l[POCKI_LIMITER_LOOKAHEAD];
    float buf_r[POCKI_LIMITER_LOOKAHEAD];
    uint32_t pos;
    float env;
    float last_gr;
} PockiLimiter;

struct PockiEngine {
    float    sample_rate;
    float    inv_sr;
    uint32_t rng;
    uint64_t sample_pos;

    /* Lock-free C11 SPSC command ringbuffer */
    _Atomic uint_least32_t cmd_head;
    _Atomic uint_least32_t cmd_tail;
    PockiCmd cmd_ring[POCKI_CMD_QUEUE_SIZE];

    /* Render-thread-only sorted pending queue for future-timestamped events */
    PockiCmd pending[POCKI_PENDING_MAX];
    uint32_t pending_count;
    uint64_t cmd_seq;

    /* Lock-free seqlock telemetry */
    _Atomic uint_least32_t telem_seq;
    PockiTelemetry telem_buf;
    _Atomic uint_least32_t xruns;
    _Atomic uint_least32_t cmd_drops;

    /* Master & transport state */
    float   master_vol_target;
    float   master_vol_now;
    float   fade_target;
    float   fade_now;
    float   bpm;
    uint8_t playing;
    float   beat_phase;
    uint8_t live_fx_mask;
    float   lp_env;
    float   last_kick_age;

    /* Master live FX DSP state */
    PockiSVF master_lp_l;
    PockiSVF master_lp_r;
    uint32_t crush_counter;
    float    crush_hold_l;
    float    crush_hold_r;

    float master_rms_l, master_rms_r;
    float master_peak_l, master_peak_r;

    PockiVoice     voices[POCKI_MAX_VOICES];
    PockiTrackBus  tracks[POCKI_NUM_BUSES];
    PockiTrackEcho echo[POCKI_NUM_TRACKS];
    PockiReverb    reverb;
    PockiLimiter   limiter;
};

/* Subtractive voice module (native/src/voice_sub.c) */
void pocki_sub_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng);
void pocki_sub_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                            float sr, float dt, float fx_half_semis);

#endif /* POCKI_INTERNAL_H */
