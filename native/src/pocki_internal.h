/*
 * native/src/pocki_internal.h — Internal DSP Core Structures & Voice Modules
 *
 * Shared across engine.c, presets.c, voice_sub.c, voice_fm.c, voice_formant.c,
 * voice_ks.c, voice_wave.c, voice_drum.c, drum_pcm_gen.c, fx_track.c, and
 * bus_master.c (Phase N4).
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
#ifndef POCKI_CHORUS_MAX_SAMPLES
  #define POCKI_CHORUS_MAX_SAMPLES 2048 /* power of 2: ~46.4 ms @ 44.1 kHz */
#endif
#ifndef POCKI_FLANGE_MAX_SAMPLES
  #define POCKI_FLANGE_MAX_SAMPLES 512  /* power of 2: ~11.6 ms @ 44.1 kHz */
#endif
#ifndef POCKI_TAPE_MAX_SAMPLES
  #define POCKI_TAPE_MAX_SAMPLES 512    /* power of 2: ~11.6 ms @ 44.1 kHz */
#endif
#ifndef POCKI_SHIMMER_LEN
  #define POCKI_SHIMMER_LEN 2048        /* power of 2: ~46.4 ms stereo octave grain */
#endif
#ifndef POCKI_LIMITER_LOOKAHEAD
  #define POCKI_LIMITER_LOOKAHEAD 96 /* ~2.18 ms @ 44.1 kHz */
#endif
#ifndef POCKI_KS_SLOTS
  #define POCKI_KS_SLOTS 12
#endif
#ifndef POCKI_KS_MAX_LEN
  #define POCKI_KS_MAX_LEN 2048 /* down to ~47 Hz @ 96 kHz, ~21.5 Hz @ 44.1 kHz */
#endif
#ifndef POCKI_ENABLE_PCM_DRUMS
  #define POCKI_ENABLE_PCM_DRUMS 1
#endif
#ifndef POCKI_PCM_POOL_SAMPLES
  #define POCKI_PCM_POOL_SAMPLES 524288 /* ~11.88 s mono int16_t (~1.0 MB) */
#endif

#define POCKI_CMD_MASK (POCKI_CMD_QUEUE_SIZE - 1u)
#define POCKI_LIVE_QUEUE_SIZE 32u /* power of 2: hits from the button thread */
#define POCKI_NUM_BUSES (POCKI_NUM_TRACKS + 1) /* 0..3 = tracks 1..4, 4 = aux/click */
#define POCKI_PCM_MAGIC 0x50434D31u /* "PCM1" */
#define POCKI_NUM_PATCHES 43
#define POCKI_PATCH_CUSTOM 43u
#define POCKI_NUM_DRUMS 40
#define POCKI_NUM_FX 16

/* Canonical 1-based patch & drum indices (must match pockimusi/src/synth/catalog.lua) */
enum {
    POCKI_PATCH_BASS_SAW = 1,      POCKI_PATCH_BASS_SUB = 2,      POCKI_PATCH_BASS_PLUCK = 3,
    POCKI_PATCH_BASS_808 = 4,      POCKI_PATCH_BASS_REESE = 5,    POCKI_PATCH_BASS_DNBSUB = 6,
    POCKI_PATCH_BASS_NEURO = 7,    POCKI_PATCH_BASS_HOOVER = 8,   POCKI_PATCH_LEAD_SQUARE = 9,
    POCKI_PATCH_LEAD_SAW = 10,     POCKI_PATCH_LEAD_PLUCK = 11,   POCKI_PATCH_LEAD_KEYS = 12,
    POCKI_PATCH_LEAD_SUPERSAW = 13,POCKI_PATCH_PAD_WARM = 14,     POCKI_PATCH_PAD_BELL = 15,
    POCKI_PATCH_PAD_CHOIR = 16,    POCKI_PATCH_PAD_DRONE = 17,    POCKI_PATCH_PAD_STRINGS = 18,
    POCKI_PATCH_PAD_ATMOS = 19,    POCKI_PATCH_PAD_VOX = 20,      POCKI_PATCH_HARP = 21,
    POCKI_PATCH_PLUCK_NYLON = 22,  POCKI_PATCH_PLUCK_RHODES = 23, POCKI_PATCH_PLUCK_KALIMBA = 24,
    POCKI_PATCH_PLUCK_STAB = 25,   POCKI_PATCH_SILENT = 26,       POCKI_PATCH_ODD_SHEPARD = 27,
    POCKI_PATCH_ODD_JUST = 28,     POCKI_PATCH_ODD_THROAT = 29,   POCKI_PATCH_ODD_WAVE = 30,
    POCKI_PATCH_ODD_GONG = 31,     POCKI_PATCH_ODD_REVERSE = 32,  POCKI_PATCH_ODD_TALK = 33,
    POCKI_PATCH_ODD_SWARM = 34,    POCKI_PATCH_BASS_ACID = 35,    POCKI_PATCH_BASS_FM = 36,
    POCKI_PATCH_PAD_SHIMMER = 37,  POCKI_PATCH_LEAD_BRASS = 38,   POCKI_PATCH_LEAD_MUTED = 39,
    POCKI_PATCH_PLUCK_GUITAR = 40, POCKI_PATCH_LEAD_ORGAN = 41,   POCKI_PATCH_LEAD_FLUTE = 42,
    POCKI_PATCH_CUSTOM_1 = 43
};

enum {
    POCKI_DRUM_KICK_808 = 1,       POCKI_DRUM_KICK_909 = 2,       POCKI_DRUM_KICK_LOFI = 3,
    POCKI_DRUM_KICK_ACOUSTIC = 4,  POCKI_DRUM_KICK_GABBER = 5,    POCKI_DRUM_KICK_FUNK = 6,
    POCKI_DRUM_SNARE_ANALOG = 7,   POCKI_DRUM_SNARE_TIGHT = 8,    POCKI_DRUM_SNARE_LOFI = 9,
    POCKI_DRUM_SNARE_GATED = 10,   POCKI_DRUM_SNARE_BRUSH = 11,   POCKI_DRUM_SNARE_FUNK = 12,
    POCKI_DRUM_HAT_CLOSED = 13,    POCKI_DRUM_HAT_TICK = 14,      POCKI_DRUM_HAT_OPEN = 15,
    POCKI_DRUM_HAT_ACOUSTIC = 16,  POCKI_DRUM_HAT_HALF = 17,      POCKI_DRUM_HAT_PEDAL = 18,
    POCKI_DRUM_CYM_RIDE = 19,      POCKI_DRUM_CYM_CRASH = 20,     POCKI_DRUM_CYM_RIDE_AC = 21,
    POCKI_DRUM_CYM_BELL = 22,      POCKI_DRUM_CYM_CRASH_AC = 23,  POCKI_DRUM_CLAP_STUDIO = 24,
    POCKI_DRUM_PERC_SNAP = 25,     POCKI_DRUM_PERC_SHAKER = 26,   POCKI_DRUM_PERC_WOOD = 27,
    POCKI_DRUM_PERC_TAMB = 28,     POCKI_DRUM_PERC_SIDESTICK = 29,POCKI_DRUM_PERC_TOM = 30,
    POCKI_DRUM_PERC_CONGA = 31,    POCKI_DRUM_TOM_HIGH = 32,      POCKI_DRUM_TOM_LOW = 33,
    POCKI_DRUM_BONGO_HIGH = 34,    POCKI_DRUM_BONGO_LOW = 35,     POCKI_DRUM_PERC_COWBELL = 36,
    POCKI_DRUM_PERC_AGOGO = 37,    POCKI_DRUM_FX_ZAP = 38,        POCKI_DRUM_FX_REVSNARE = 39,
    POCKI_DRUM_FX_REVCYM = 40
};

/* Stereo Hall Reverb delay lengths @ 44.1 kHz (pre-delay + 4 combs + 3 diffusers) */
#define REV_PREDELAY 794
#define REV_C0 1116
#define REV_C1 1188
#define REV_C2 1277
#define REV_C3 1356
#define REV_A0 556
#define REV_A1 441
#define REV_A2 225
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
    CMD_CUSTOM_PARAM,
    CMD_MASTER
};

typedef struct {
    uint64_t at_sample;
    uint64_t seq;          /* render-thread arrival order for strict FIFO at equal at_sample */
    uint32_t voice_id;
    uint16_t idx;          /* patch_idx (1..34) or drum_idx (1..40) */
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
 * Voice Topologies & Preset Structs (Phase N3: all 5 pitched + 40 drums)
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
    TOPO_SUB = 0,
    TOPO_FM = 1,
    TOPO_FORMANT = 2,
    TOPO_KS = 3,
    TOPO_WAVE = 4
};

enum {
    SUB_OSC_SAW = 0,
    SUB_OSC_SQUARE = 1,
    SUB_OSC_SINE = 2,
    SUB_OSC_UNISON2 = 3,   /* stereo pair (+/- detune) + optional sub */
    SUB_OSC_UNISON4 = 4,   /* lush 4-saw stereo ensemble */
    SUB_OSC_HOOVER3 = 5,   /* 3 detuned 30%-width pulses (bass_hoover) */
    SUB_OSC_SUPERSAW5 = 6, /* 5 wide detuned saws (lead_supersaw) */
    SUB_OSC_SWARM3 = 7,    /* 3 tight beating saws (odd_swarm) */
    SUB_OSC_TRI = 8        /* clean triangle wave (custom synth) */
};

enum {
    FM_MODE_DUAL = 0,      /* carrier + mod1 + mod2 (keys, bell, harp, rhodes) */
    FM_MODE_MODAL = 1,     /* multi-partial inharmonic modal (kalimba, gong) */
    FM_MODE_REVERSE = 2    /* reverse FM pluck r = dur - t (odd_reverse) */
};

enum {
    FORMANT_MODE_VOWEL = 0,    /* saw/FM excitation -> parallel F1/F2/F3 SVFs + air */
    FORMANT_MODE_ADDITIVE = 1  /* drawbar / harmonic ratio additive bank (stab/shepard/just) */
};

typedef struct {
    uint8_t osc_mode;       /* SUB_OSC_* */
    uint8_t sub_wave;       /* 0=none, 1=sine -1oct, 2=square -1oct */
    uint8_t one_shot;       /* 1 if decays naturally without held loop */
    float   sub_mix;        /* 0..1 */
    float   detune_cents;   /* fixed-cent stereo detune */
    float   stereo_width;   /* 0..1 */
    float   pulse_width;    /* 0.1..0.9 for square/pulse modes */
    float   air_mix;        /* filtered breath/noise mix (pad_atmos) */
    float   click_mix;      /* short transient click (bass_sub / bass_dnbsub) */
    float   cutoff_base;    /* base cutoff Hz when bright=0, fenv=0 */
    float   bright_oct;     /* octaves swept by bright (0..1) */
    float   fenv_oct;       /* octaves swept by filter envelope */
    float   fenv_atk;       /* filter envelope attack sec */
    float   fenv_dec;       /* filter envelope decay sec */
    float   fenv_sus;       /* filter envelope sustain level (0..1) */
    float   res_q;          /* filter resonance Q */
    float   vel_to_cut;     /* velocity -> extra cutoff octaves */
    float   drive;          /* gentle post-filter saturation (1.0 = clean) */
    float   pitch_env_semi; /* initial pitch drop/dip semitones */
    float   pitch_env_dec;  /* pitch envelope decay sec */
    float   amp_atk;        /* default amp attack sec */
    float   amp_dec;        /* amp decay to sustain (0 = none) */
    float   amp_sus;        /* amp sustain level (0..1) */
    float   amp_rel;        /* default amp release sec */
    float   out_gain;       /* output level normalization */
} PockiSubPreset;

typedef struct {
    uint8_t fm_mode;        /* FM_MODE_* */
    uint8_t one_shot;       /* 1 for harp/kalimba/gong/reverse */
    float   carrier_ratio;  /* 1.0 (or 2.0 for C5 glass bell) */
    float   mod1_ratio;
    float   mod1_index;
    float   mod1_sus;       /* sustained residual index */
    float   mod1_dec;       /* decay rate (1/s) */
    float   mod2_ratio;
    float   mod2_index;
    float   mod2_dec;       /* decay rate (1/s) */
    float   feedback;       /* carrier/mod self-feedback */
    float   sub_mix;        /* optional -1 oct sine warmth (harp) */
    float   stereo_width;
    float   amp_atk;
    float   amp_dec;        /* sec (or total dur for reverse) */
    float   amp_sus;
    float   amp_rel;
    float   out_gain;
} PockiFmPreset;

typedef struct {
    uint8_t fmt_mode;       /* FORMANT_MODE_* */
    uint8_t one_shot;       /* 1 for pluck_stab */
    uint8_t exc_type;       /* 0=saw, 1=FM growl (neuro), 2=harmonic pulse (throat) */
    float   f1_dark, f2_dark, f3_dark;
    float   f1_bright, f2_bright, f3_bright;
    float   q1, q2, q3;
    float   env_open_rate;  /* attack formant sweep speed (odd_talk: oo->ah) */
    float   breath_mix;     /* filtered breath air (pad_vox/choir) */
    float   sub_mix;        /* -1 oct sine sub anchor (bass_neuro) */
    float   detune_cents;
    float   stereo_width;
    float   drive;
    float   amp_atk;
    float   amp_dec;
    float   amp_sus;
    float   amp_rel;
    float   out_gain;
} PockiFormantPreset;

typedef struct {
    uint8_t  kind;         /* VOICE_OFF / VOICE_PITCHED / VOICE_DRUM */
    uint8_t  topo;         /* TOPO_* for pitched voices */
    uint8_t  track_bus;    /* 0..3 = tracks 1..4, 4 = aux */
    uint8_t  env_stage;
    uint8_t  osc_mode;     /* SUB_OSC_* / FM_MODE_* / FORMANT_MODE_* */
    uint8_t  sub_wave;     /* 0=none, 1=sine, 2=square */
    uint8_t  one_shot;     /* 1 = decays to VOICE_OFF automatically */
    uint8_t  vibrato;
    uint8_t  wob_shape;
    uint8_t  wob_open;
    uint8_t  drum_cat;     /* 0=kick, 1=snare, 2=hat, 3=cym/perc, 4=pcm */
    uint8_t  mode_b;       /* extra topology/drum flag */
    int8_t   ks_slot;      /* 0..POCKI_KS_SLOTS-1 for TOPO_KS, else -1 */
    uint16_t patch_idx;
    uint16_t drum_idx;
    uint32_t voice_id;
    uint64_t born_sample;

    float phase[8];        /* multi-osc / FM / modal / hat phases */
    float sub_phase;
    float vib_phase;
    float drift_phase;
    float wob_phase;

    float cur_semis;
    float target_semis;
    float reg_shift;
    float glide_rate;
    float vel;
    float age;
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
    float out_gain;

    /* Pitch envelope & shared filter envelope */
    float pitch_env_semi;
    float pitch_env_val;
    float pitch_env_dec;
    float fenv_oct;
    float fenv_atk;
    float fenv_dec;
    float fenv_sus;
    float fenv_val;
    uint8_t fenv_stage;

    /* Subtractive / topology parameters */
    float sub_mix;
    float detune_cents;
    float stereo_width;
    float cutoff_base;
    float bright_oct;
    float res_q;
    float vel_to_cut;
    float drive;
    float fparam[12];      /* topology-specific runtime state & params */

    /* Drum one-shot / PCM state */
    float    drum_age;
    float    drum_dur;
    float    drum_f0;
    float    drum_f1;
    float    drum_sweep_k;
    float    drum_decay_k;
    float    drum_tone;
    uint32_t pcm_offset;
    uint32_t pcm_length;
    float    pcm_pos;
    float    pcm_step;

    /* True stereo SVF pair + 3rd SVF (for 3-formant parallel bank / air HPF) */
    PockiSVF filter_l;
    PockiSVF filter_r;
    PockiSVF filter_c;
} PockiVoice;

/* Karplus-Strong plucked string delay pool (voice_ks.c) */
typedef struct {
    float    buf[POCKI_KS_MAX_LEN];
    uint32_t write_pos;
    float    lp_state;
    float    dc_x;
    float    dc_y;
    uint8_t  in_use;
} PockiKsLine;

/* C-pre-rendered acoustic break PCM bank (drum_pcm_gen.c) — immutable after init */
typedef struct {
    uint32_t offset[3];
    uint32_t length[3];
    uint8_t  variant_count;
    uint8_t  _reserved;
} PockiPcmSlot;

typedef struct {
    uint32_t     magic;
    float        sr;
    uint32_t     used_samples;
    PockiPcmSlot slots[POCKI_NUM_DRUMS + 1]; /* indexed 1..40 by Catalog drum_idx */
#if POCKI_ENABLE_PCM_DRUMS
    int16_t      pool[POCKI_PCM_POOL_SAMPLES];
#else
    int16_t      pool[1];
#endif
} PockiPcmBank;

typedef struct {
    float p[POCKI_CP_COUNT];
} PockiCustomPatch;

typedef struct {
    float   vol_target;
    float   vol_now;
    float   pan_target;
    float   pan_l_target;
    float   pan_r_target;
    float   pan_l;
    float   pan_r;
    uint8_t muted;
    float   mute_gain;
    uint8_t pump_level;
    float   kick_age;
    float   pump_cur;      /* audio-rate smoothed sidechain pump gain (click-free) */

    /* 4 swappable FX slots (each with 3 params: amt=p0, p1, p2) */
    uint8_t fx_id[4];
    uint8_t fx_on[4];
    float   fx_amt[4];
    float   fx_p1[4];
    float   fx_p2[4];

    /* Independent stereo SVF pairs so TONE, HPF & RADIO can stack freely */
    PockiSVF tone_svf_l,  tone_svf_r;
    PockiSVF hpf_svf_l,   hpf_svf_r;
    PockiSVF radio_svf_l, radio_svf_r;
    uint8_t  tone_on;   float tone_amt,   tone_p1,   tone_p2,   tone_wet;
    uint8_t  hpf_on;    float hpf_amt,    hpf_p1,    hpf_p2,    hpf_wet;
    uint8_t  radio_on;  float radio_amt,  radio_p1,  radio_p2,  radio_wet;
    float    radio_dc_xl, radio_dc_yl;
    float    radio_dc_xr, radio_dc_yr;

    /* Per-track FX flags, 3 params & click-free bypass ramps across all 16 FX */
    uint8_t  drive_on;   float drive_amt,   drive_p1,   drive_p2,   drive_wet;
    uint8_t  punch_on;   float punch_amt,   punch_p1,   punch_p2,   punch_wet;
    uint8_t  chorus_on;  float chorus_amt,  chorus_p1,  chorus_p2,  chorus_wet;
    uint8_t  flange_on;  float flange_amt,  flange_p1,  flange_p2,  flange_wet;
    uint8_t  ring_on;    float ring_amt,    ring_p1,    ring_p2,    ring_wet;
    uint8_t  echo_on;    float echo_amt,    echo_p1,    echo_p2,    echo_wet;
    uint8_t  space_on;   float space_amt,   space_p1,   space_p2,   space_wet;
    uint8_t  crush_on;   float crush_amt,   crush_p1,   crush_p2,   crush_wet;
    uint8_t  tape_on;    float tape_amt,    tape_p1,    tape_p2,    tape_wet;
    uint8_t  phaser_on;  float phaser_amt,  phaser_p1,  phaser_p2,  phaser_wet;
    uint8_t  trem_on;    float trem_amt,    trem_p1,    trem_p2,    trem_wet;
    uint8_t  gate_on;    float gate_amt,    gate_p1,    gate_p2,    gate_wet;
    uint8_t  shimmer_on; float shimmer_amt, shimmer_p1, shimmer_p2, shimmer_wet;

    /* Per-track FX DSP state (zero-alloc, portable FTZ) */
    float    drive_prev_l, drive_prev_r; /* 2x oversampling previous sample */
    float    drive_lp_l,   drive_lp_r;   /* tilt tone warmth post-saturation */
    float    comp_env;                   /* stereo-linked feed-forward compressor detector */
    float    chorus_phase;               /* quadrature LFO phase (0..1) */
    float    flange_phase;               /* sweeping comb LFO phase (0..1) */
    float    ring_phase;                 /* sine carrier phase (0..1) */
    float    ring_lp_l, ring_lp_r;       /* post-ringmod warmth LP */
    float    crush_phase;                /* fractional S&H decimator accumulator */
    float    crush_hold_l, crush_hold_r; /* held quantized stereo samples */
    float    tape_lfo;                   /* tape flutter LFO phase */
    float    tape_wow;                   /* slow tape wow LFO phase */
    float    tape_lp_l, tape_lp_r;       /* tape age high-frequency rolloff */
    float    tape_dc_xl, tape_dc_yl;     /* tape asymmetric saturation DC block */
    float    tape_dc_xr, tape_dc_yr;
    float    phaser_phase;               /* 4-stage allpass phaser LFO */
    float    phaser_ap_l[4];
    float    phaser_ap_r[4];
    float    phaser_fb_l, phaser_fb_r;
    float    trem_phase;                 /* tremolo / auto-pan LFO */
    float    gate_env;                   /* smoothed rhythmic trance gate gain */

    /* Per-track meter accumulators (decayed per block) */
    float    rms_env;
    float    peak_env;

    /* Idle / silent-tail gating */
    uint32_t idle_samples;
    uint8_t  is_idle;
} PockiTrackBus;

typedef struct {
    uint32_t chorus_pos;
    uint32_t chorus_clean_rem;
    float    chorus_l[POCKI_CHORUS_MAX_SAMPLES];
    float    chorus_r[POCKI_CHORUS_MAX_SAMPLES];
    uint32_t flange_pos;
    uint32_t flange_clean_rem;
    float    flange_l[POCKI_FLANGE_MAX_SAMPLES];
    float    flange_r[POCKI_FLANGE_MAX_SAMPLES];
    uint32_t tape_pos;
    uint32_t tape_clean_rem;
    float    tape_l[POCKI_TAPE_MAX_SAMPLES];
    float    tape_r[POCKI_TAPE_MAX_SAMPLES];
} PockiTrackMod;

typedef struct {
    uint32_t pos;
    uint32_t clean_rem; /* amortized wipe counter after echo bypass */
    float    l[POCKI_ECHO_MAX_SAMPLES];
    float    r[POCKI_ECHO_MAX_SAMPLES];
    float    lp_l;
    float    lp_r;
    float    hp_xl, hp_yl;
    float    hp_xr, hp_yr;
    float    delay_l_cur;
    float    delay_r_cur;
} PockiTrackEcho;

typedef struct {
    float pre_l[REV_PREDELAY], pre_r[REV_PREDELAY];
    float c0_l[REV_C0], c0_r[REV_C0 + REV_SPREAD];
    float c1_l[REV_C1], c1_r[REV_C1 + REV_SPREAD];
    float c2_l[REV_C2], c2_r[REV_C2 + REV_SPREAD];
    float c3_l[REV_C3], c3_r[REV_C3 + REV_SPREAD];
    float a0_l[REV_A0], a0_r[REV_A0 + REV_SPREAD];
    float a1_l[REV_A1], a1_r[REV_A1 + REV_SPREAD];
    float a2_l[REV_A2], a2_r[REV_A2 + REV_SPREAD];
    uint32_t ipre;
    uint32_t ic0_l, ic0_r, ic1_l, ic1_r, ic2_l, ic2_r, ic3_l, ic3_r;
    uint32_t ia0_l, ia0_r, ia1_l, ia1_r, ia2_l, ia2_r;
    float lp0_l, lp0_r, lp1_l, lp1_r, lp2_l, lp2_r, lp3_l, lp3_r;
    float hp_xl, hp_yl, hp_xr, hp_yr; /* gentle hall input HPF (keeps bass clean) */
    /* Shared octave-up shimmer grain shifter feeding hall reverb */
    float    shim_l[POCKI_SHIMMER_LEN];
    float    shim_r[POCKI_SHIMMER_LEN];
    uint32_t shim_wp;
    float    shim_ph;
    float    shim_lp_l, shim_lp_r;
    float    shim_fb_l, shim_fb_r;
    uint32_t shim_idle_samples;
    uint8_t  shim_idle;
    /* Idle gate: with no send and a tail below -140 dBFS for 4096 samples
     * (longer than any path through the hall), it is cleared and skipped */
    uint32_t idle_samples;
    uint8_t  idle;
} PockiReverb;

typedef struct {
    float buf_l[POCKI_LIMITER_LOOKAHEAD];
    float buf_r[POCKI_LIMITER_LOOKAHEAD];
    float peak_buf[POCKI_LIMITER_LOOKAHEAD];
    uint32_t pos;
    float env;
    float last_gr;
    float win_max;
} PockiLimiter;

struct PockiEngine {
    float    sample_rate;
    float    inv_sr;
    float    pump_atk_c;
    float    pump_rel_c;
    uint32_t rng;
    uint64_t sample_pos;

    /* Lock-free C11 SPSC command ringbuffer */
    _Atomic uint_least32_t cmd_head;
    _Atomic uint_least32_t cmd_tail;
    PockiCmd cmd_ring[POCKI_CMD_QUEUE_SIZE];

    /* The button thread's own SPSC queue (pocki_cmd_drum_live) */
    _Atomic uint_least32_t live_head;
    _Atomic uint_least32_t live_tail;
    PockiCmd live_ring[POCKI_LIVE_QUEUE_SIZE];

    /* Render-thread-only sorted pending queue for future-timestamped events */
    PockiCmd pending[POCKI_PENDING_MAX];
    uint32_t pending_count;
    uint64_t cmd_seq;

    /* Lock-free seqlock telemetry */
    _Atomic uint_least32_t telem_seq;
    PockiTelemetry telem_buf;
    _Atomic uint_least32_t xruns;
    _Atomic uint_least32_t cmd_drops;
    _Atomic uint_least32_t nan_resets;

    /* Master & transport state */
    float   master_vol_target;
    float   master_vol_now;
    float   fade_target;
    float   fade_now;
    float   bpm;
    uint8_t playing;
    float   beat_phase;
    uint8_t bar_beat;       /* beat inside the 4/4 bar (0..3), for GATE */
    uint8_t live_fx_mask;
    float   lp_env;
    float   half_semis_now; /* smoothed R2+DOWN tape pitch slowdown */
    float   crush_wet;      /* click-free R2+RIGHT bitcrush crossfade */
    float   last_kick_age;

    /* Master live FX DSP state */
    PockiSVF master_lp_l;
    PockiSVF master_lp_r;
    uint32_t crush_counter;
    float    crush_hold_l;
    float    crush_hold_r;

    float master_rms_l, master_rms_r;
    float master_peak_l, master_peak_r;
    uint32_t master_idle_samples;
    uint8_t  master_is_idle;

    PockiVoice       voices[POCKI_MAX_VOICES];
    PockiKsLine      ks_pool[POCKI_KS_SLOTS];
    PockiCustomPatch custom_patch[POCKI_NUM_BUSES];
    PockiTrackBus    tracks[POCKI_NUM_BUSES];
    PockiTrackMod    mod[POCKI_NUM_TRACKS];
    PockiTrackEcho   echo[POCKI_NUM_TRACKS];
    PockiReverb      reverb;
    PockiLimiter     limiter;
    uint8_t          drum_rr_cursor[POCKI_NUM_DRUMS + 1];

    /* Keep pcm_bank LAST so pocki_init can preserve pre-rendered PCM across resets */
    PockiPcmBank   pcm_bank;
};

/* --------------------------------------------------------------------------
 * Shared Voice Helper & Module Declarations (Phase N3)
 * -------------------------------------------------------------------------- */
uint8_t pocki_patch_topology(uint16_t patch_idx);
void    pocki_get_sub_preset(uint16_t patch_idx, PockiSubPreset *p);
void    pocki_custom_patch_init(PockiCustomPatch *cp);
void    pocki_get_custom_sub_preset(const PockiCustomPatch *cp, PockiSubPreset *p,
                                    float *out_lfo_hz, float *out_lfo_depth);
void    pocki_get_fm_preset(uint16_t patch_idx, PockiFmPreset *p);
void    pocki_get_formant_preset(uint16_t patch_idx, PockiFormantPreset *p);

/* Common control-rate pitch/envelope helper used by pitched topologies */
void pocki_voice_init_common(PockiVoice *v, const PockiCmd *c, uint32_t *rng,
                             float amp_atk, float amp_dec, float amp_sus, float amp_rel,
                             uint8_t one_shot, float pitch_semi, float pitch_dec);
float pocki_voice_ctrl_freq(PockiVoice *v, float span_dt, float fx_half_semis,
                            float *out_wob_mod);

/* 5 pitched topologies */
void pocki_sub_init_voice(const PockiEngine *eng, PockiVoice *v, const PockiCmd *c,
                          float sr, uint32_t *rng);
void pocki_sub_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                            float sr, float dt, float fx_half_semis, uint32_t *rng);

void pocki_fm_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng);
void pocki_fm_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                           float sr, float dt, float fx_half_semis, uint32_t *rng);

void pocki_formant_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng);
void pocki_formant_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                                float sr, float dt, float fx_half_semis, uint32_t *rng);

void pocki_ks_init_voice(PockiEngine *eng, PockiVoice *v, const PockiCmd *c, float sr);
void pocki_ks_render_voice(PockiEngine *eng, PockiVoice *v, float *bl, float *br,
                           uint32_t frames, float sr, float dt, float fx_half_semis);

void pocki_wave_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng);
void pocki_wave_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                             float sr, float dt, float fx_half_semis);

/* Hybrid drums: 24 real-time electronic + 16 C-pre-rendered acoustic PCM */
void pocki_pcm_bank_init(PockiPcmBank *bank, float sr, float *scratch8k);
int  pocki_drum_is_kick(uint16_t drum_idx);
int  pocki_drum_is_hat_choker(uint16_t drum_idx);
int  pocki_drum_is_hat_chokeable(uint16_t drum_idx);
void pocki_drum_init_voice(PockiEngine *eng, PockiVoice *v, const PockiCmd *c, float sr);
void pocki_drum_render_voice(PockiEngine *eng, PockiVoice *v, float *bl, float *br,
                             uint32_t frames, float sr, float dt);

/* Per-track 16-FX rack, stereo pan & audio-rate sidechain pump (fx_track.c) */
void pocki_fx_track_refresh(PockiEngine *eng, PockiTrackBus *b);
void pocki_fx_track_reset_one(PockiEngine *eng, int t);
void pocki_fx_track_reset(PockiEngine *eng);
void pocki_fx_track_process(PockiEngine *eng, int t,
                            const float *in_l, const float *in_r,
                            float *mix_l, float *mix_r,
                            float *rev_l, float *rev_r,
                            float *shim_l, float *shim_r,
                            uint32_t frames, float sr, float dt,
                            float beat_sec, int pump_fallback);

/* Shared stereo hall reverb, shimmer, master live FX & lookahead limiter (bus_master.c) */
void pocki_bus_master_init(PockiEngine *eng, float sr);
void pocki_bus_master_reset(PockiEngine *eng);
void pocki_bus_master_process(PockiEngine *eng,
                              const float *mix_l, const float *mix_r,
                              const float *rev_l, const float *rev_r,
                              const float *shim_l, const float *shim_r,
                              float *out_lr, uint32_t frames,
                              float sr, float dt);

#endif /* POCKI_INTERNAL_H */
