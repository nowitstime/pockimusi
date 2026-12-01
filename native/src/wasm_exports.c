/*
 * native/src/wasm_exports.c — Zero-Import wasm32-freestanding AudioWorklet Exports (Phase N6)
 *
 * Exposes a static PockiEngine instance + linear-memory command batch buffer +
 * planar stereo L/R output buffers + flat Float32 telemetry array so
 * web/pockidsp-worklet.js runs the full Audio Engine v2 (all 34 patches, 40
 * hybrid drums, 10 per-track FX, stereo hall reverb, audio-rate pump, and
 * lookahead limiter) inside AudioWorkletGlobalScope with zero WASI/JS imports
 * and zero SharedArrayBuffer/COOP-COEP requirements.
 */

#include "pocki_internal.h"

/* Exact compile-time BSS engine arena (0 bytes in .wasm binary) */
static _Alignas(16) PockiEngine g_wasm_eng;

/* Packed 32-bit word command batch buffer (16 KB = 4096 words) */
#define WASM_CMD_CAP 4096u
static uint32_t g_wasm_cmd_words[WASM_CMD_CAP];

/* Output audio buffers (max 512 frames per call; AudioWorklet uses 128) */
static float g_wasm_interleaved[512 * 2];
static float g_wasm_out_l[512];
static float g_wasm_out_r[512];

/* Telemetry: raw struct + flat 24-float array for zero-copy Float32Array reads */
static PockiTelemetry g_wasm_telem;
static float g_wasm_telem_f32[24];

/* Packed command opcodes (must match web/pockidsp-bridge.js) */
enum {
    WOP_RESET         = 1u,  /* 0 extra words */
    WOP_NOTE_ON       = 2u,  /* 14 extra words */
    WOP_NOTE_OFF      = 3u,  /* 4 extra words */
    WOP_VOICE_RESUME  = 4u,  /* 3 extra words */
    WOP_VOICE_PITCH   = 5u,  /* 6 extra words */
    WOP_VOICE_TONE    = 6u,  /* 5 extra words */
    WOP_VOICE_WOBBLE  = 7u,  /* 6 extra words */
    WOP_DRUM          = 8u,  /* 7 extra words */
    WOP_CHOKE_TRACK   = 9u,  /* 4 extra words */
    WOP_CANCEL_FUTURE = 10u, /* 2 extra words */
    WOP_TRACK_MIX     = 11u, /* 3 extra words */
    WOP_TRACK_FX      = 12u, /* 2 extra words */
    WOP_MASTER        = 13u, /* 5 extra words */
    WOP_BENCH_SETUP   = 14u, /* 1 extra word (0=typical, 1=heavy) */
    WOP_TRACK_FX_EX   = 15u, /* 4 extra words */
    WOP_CUSTOM_PARAM  = 16u  /* 2 extra words */
};

static inline float u32_to_f32(uint32_t u) {
    union { uint32_t u; float f; } v = { u };
    return v.f;
}

static inline uint64_t u64_from_pair(uint32_t lo, uint32_t hi) {
    return ((uint64_t)hi << 32) | (uint64_t)lo;
}

POCKI_API size_t wasm_mem_size(void) {
    return pocki_mem_size();
}

POCKI_API uint32_t wasm_patch_count(void) {
    return pocki_patch_count();
}

POCKI_API uint32_t wasm_drum_count(void) {
    return pocki_drum_count();
}

POCKI_API uint32_t wasm_fx_count(void) {
    return pocki_fx_count();
}

POCKI_API int wasm_init(float sample_rate, uint32_t seed) {
    return pocki_init(&g_wasm_eng, sample_rate, seed);
}

POCKI_API void wasm_reset(void) {
    pocki_reset(&g_wasm_eng);
}

POCKI_API uint32_t *wasm_cmd_buf_ptr(void) {
    return g_wasm_cmd_words;
}

POCKI_API uint32_t wasm_cmd_buf_cap(void) {
    return WASM_CMD_CAP;
}

POCKI_API uint32_t wasm_push_cmds(uint32_t word_count) {
    if (word_count > WASM_CMD_CAP) word_count = WASM_CMD_CAP;
    uint32_t p = 0u;
    uint32_t count = 0u;

    while (p < word_count) {
        uint32_t op = g_wasm_cmd_words[p++];
        switch (op) {
        case WOP_RESET:
            pocki_reset(&g_wasm_eng);
            count++;
            break;

        case WOP_NOTE_ON: {
            if (p + 14u > word_count) return count;
            uint64_t at       = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid      = g_wasm_cmd_words[p + 2u];
            uint32_t trk_pat  = g_wasm_cmd_words[p + 3u];
            uint8_t  track    = (uint8_t)(trk_pat & 0xFFu);
            uint16_t patch    = (uint16_t)((trk_pat >> 8) & 0xFFFFu);
            float    semis    = u32_to_f32(g_wasm_cmd_words[p + 4u]);
            float    vel      = u32_to_f32(g_wasm_cmd_words[p + 5u]);
            PockiNoteOpts opts;
            pocki_memzero(&opts, sizeof(opts));
            opts.attack_sec   = u32_to_f32(g_wasm_cmd_words[p + 6u]);
            opts.release_sec  = u32_to_f32(g_wasm_cmd_words[p + 7u]);
            opts.glide_from   = u32_to_f32(g_wasm_cmd_words[p + 8u]);
            opts.glide_rate   = u32_to_f32(g_wasm_cmd_words[p + 9u]);
            opts.bright       = u32_to_f32(g_wasm_cmd_words[p + 10u]);
            opts.move         = u32_to_f32(g_wasm_cmd_words[p + 11u]);
            uint32_t packed   = g_wasm_cmd_words[p + 12u];
            opts.vibrato      = (uint8_t)((packed & 1u) ? 1u : 0u);
            opts.no_attack    = (uint8_t)((packed & 2u) ? 1u : 0u);
            opts.voice_budget = (uint8_t)((packed >> 8) & 0xFFu);
            opts.register_oct = (int8_t)((packed >> 16) & 0xFFu);
            opts.decay_mod    = u32_to_f32(g_wasm_cmd_words[p + 13u]);
            p += 14u;
            pocki_cmd_note_on(&g_wasm_eng, at, vid, track, patch, semis, vel, &opts);
            count++;
            break;
        }

        case WOP_NOTE_OFF: {
            if (p + 4u > word_count) return count;
            uint64_t at   = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid  = g_wasm_cmd_words[p + 2u];
            float    damp = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            p += 4u;
            pocki_cmd_note_off(&g_wasm_eng, at, vid, damp);
            count++;
            break;
        }

        case WOP_VOICE_RESUME: {
            if (p + 3u > word_count) return count;
            uint64_t at  = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid = g_wasm_cmd_words[p + 2u];
            p += 3u;
            pocki_cmd_voice_resume(&g_wasm_eng, at, vid);
            count++;
            break;
        }

        case WOP_VOICE_PITCH: {
            if (p + 6u > word_count) return count;
            uint64_t at      = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid     = g_wasm_cmd_words[p + 2u];
            float    semis   = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            float    grate   = u32_to_f32(g_wasm_cmd_words[p + 4u]);
            uint8_t  instant = (uint8_t)(g_wasm_cmd_words[p + 5u] & 1u);
            p += 6u;
            pocki_cmd_voice_pitch(&g_wasm_eng, at, vid, semis, grate, instant);
            count++;
            break;
        }

        case WOP_VOICE_TONE: {
            if (p + 5u > word_count) return count;
            uint64_t at  = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid = g_wasm_cmd_words[p + 2u];
            float    br  = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            float    mv  = u32_to_f32(g_wasm_cmd_words[p + 4u]);
            p += 5u;
            pocki_cmd_voice_tone(&g_wasm_eng, at, vid, br, mv);
            count++;
            break;
        }

        case WOP_VOICE_WOBBLE: {
            if (p + 6u > word_count) return count;
            uint64_t at     = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t vid    = g_wasm_cmd_words[p + 2u];
            float    rate   = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            float    depth  = u32_to_f32(g_wasm_cmd_words[p + 4u]);
            uint32_t packed = g_wasm_cmd_words[p + 5u];
            uint8_t  shape  = (uint8_t)(packed & 0xFFu);
            uint8_t  open   = (uint8_t)((packed >> 8) & 1u);
            p += 6u;
            pocki_cmd_voice_wobble(&g_wasm_eng, at, vid, rate, shape, depth, open);
            count++;
            break;
        }

        case WOP_DRUM: {
            if (p + 7u > word_count) return count;
            uint64_t at     = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint32_t packed = g_wasm_cmd_words[p + 2u];
            uint8_t  track  = (uint8_t)(packed & 0xFFu);
            uint16_t didx   = (uint16_t)((packed >> 8) & 0xFFFFu);
            float    semis  = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            float    vel    = u32_to_f32(g_wasm_cmd_words[p + 4u]);
            float    dec    = u32_to_f32(g_wasm_cmd_words[p + 5u]);
            float    tone   = u32_to_f32(g_wasm_cmd_words[p + 6u]);
            p += 7u;
            pocki_cmd_drum(&g_wasm_eng, at, track, didx, semis, vel, dec, tone);
            count++;
            break;
        }

        case WOP_CHOKE_TRACK: {
            if (p + 4u > word_count) return count;
            uint64_t at    = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            uint8_t  track = (uint8_t)(g_wasm_cmd_words[p + 2u] & 0xFFu);
            float    fade  = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            p += 4u;
            pocki_cmd_choke_track(&g_wasm_eng, at, track, fade);
            count++;
            break;
        }

        case WOP_CANCEL_FUTURE: {
            if (p + 2u > word_count) return count;
            uint64_t after = u64_from_pair(g_wasm_cmd_words[p], g_wasm_cmd_words[p + 1u]);
            p += 2u;
            pocki_cmd_cancel_future(&g_wasm_eng, after);
            count++;
            break;
        }

        case WOP_TRACK_MIX: {
            if (p + 3u > word_count) return count;
            uint32_t packed = g_wasm_cmd_words[p];
            uint8_t  track  = (uint8_t)(packed & 0xFFu);
            uint8_t  muted  = (uint8_t)((packed >> 8) & 1u);
            uint8_t  pump   = (uint8_t)((packed >> 16) & 0xFFu);
            float    vol    = u32_to_f32(g_wasm_cmd_words[p + 1u]);
            float    pan    = u32_to_f32(g_wasm_cmd_words[p + 2u]);
            p += 3u;
            pocki_cmd_track_mix(&g_wasm_eng, track, vol, pan, muted, pump);
            count++;
            break;
        }

        case WOP_TRACK_FX: {
            if (p + 2u > word_count) return count;
            uint32_t packed = g_wasm_cmd_words[p];
            uint8_t  track  = (uint8_t)(packed & 0xFFu);
            uint8_t  slot   = (uint8_t)((packed >> 8) & 0xFFu);
            uint8_t  fx_id  = (uint8_t)((packed >> 16) & 0xFFu);
            uint8_t  on     = (uint8_t)((packed >> 24) & 1u);
            float    amt    = u32_to_f32(g_wasm_cmd_words[p + 1u]);
            p += 2u;
            pocki_cmd_track_fx(&g_wasm_eng, track, slot, fx_id, on, amt);
            count++;
            break;
        }

        case WOP_MASTER: {
            if (p + 5u > word_count) return count;
            float    vol    = u32_to_f32(g_wasm_cmd_words[p]);
            float    fade   = u32_to_f32(g_wasm_cmd_words[p + 1u]);
            float    bpm    = u32_to_f32(g_wasm_cmd_words[p + 2u]);
            float    bph    = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            uint32_t packed = g_wasm_cmd_words[p + 4u];
            uint8_t  play   = (uint8_t)(packed & 1u);
            uint8_t  mask   = (uint8_t)((packed >> 8) & 0xFFu);
            p += 5u;
            pocki_cmd_master(&g_wasm_eng, vol, fade, bpm, play, bph, mask);
            count++;
            break;
        }

        case WOP_BENCH_SETUP: {
            if (p + 1u > word_count) return count;
            uint32_t heavy = g_wasm_cmd_words[p++];
            if (heavy) pocki_bench_setup_heavy(&g_wasm_eng);
            else       pocki_bench_setup(&g_wasm_eng);
            count++;
            break;
        }

        case WOP_TRACK_FX_EX: {
            if (p + 4u > word_count) return count;
            uint32_t packed = g_wasm_cmd_words[p];
            uint8_t  track  = (uint8_t)(packed & 0xFFu);
            uint8_t  slot   = (uint8_t)((packed >> 8) & 0xFFu);
            uint8_t  fx_id  = (uint8_t)((packed >> 16) & 0xFFu);
            uint8_t  on     = (uint8_t)((packed >> 24) & 1u);
            float    p0     = u32_to_f32(g_wasm_cmd_words[p + 1u]);
            float    p1     = u32_to_f32(g_wasm_cmd_words[p + 2u]);
            float    p2     = u32_to_f32(g_wasm_cmd_words[p + 3u]);
            p += 4u;
            pocki_cmd_track_fx_ex(&g_wasm_eng, track, slot, fx_id, on, p0, p1, p2);
            count++;
            break;
        }

        case WOP_CUSTOM_PARAM: {
            if (p + 2u > word_count) return count;
            uint32_t packed   = g_wasm_cmd_words[p];
            uint8_t  track    = (uint8_t)(packed & 0xFFu);
            uint8_t  param_id = (uint8_t)((packed >> 8) & 0xFFu);
            float    val      = u32_to_f32(g_wasm_cmd_words[p + 1u]);
            p += 2u;
            pocki_cmd_custom_param(&g_wasm_eng, track, param_id, val);
            count++;
            break;
        }

        default:
            /* Unknown opcode: stop parsing to avoid desync */
            return count;
        }
    }
    return count;
}

POCKI_API float *wasm_out_l_ptr(void) {
    return g_wasm_out_l;
}

POCKI_API float *wasm_out_r_ptr(void) {
    return g_wasm_out_r;
}

POCKI_API void wasm_render_planar(uint32_t frames) {
    if (frames > 512u) frames = 512u;
    pocki_render(&g_wasm_eng, g_wasm_interleaved, frames);
    for (uint32_t i = 0u; i < frames; i++) {
        g_wasm_out_l[i] = g_wasm_interleaved[i * 2u];
        g_wasm_out_r[i] = g_wasm_interleaved[i * 2u + 1u];
    }
}

POCKI_API float *wasm_render(uint32_t frames) {
    if (frames > 512u) frames = 512u;
    pocki_render(&g_wasm_eng, g_wasm_interleaved, frames);
    return g_wasm_interleaved;
}

POCKI_API PockiTelemetry *wasm_telemetry(void) {
    pocki_read_telemetry(&g_wasm_eng, &g_wasm_telem);
    return &g_wasm_telem;
}

/* Flat 24-float telemetry view for zero-overhead Float32Array reads in JS:
 *   [0..3]   track_rms[0..3]
 *   [4..7]   track_peak[0..3]
 *   [8..11]  master_rms_l, master_rms_r, master_peak_l, master_peak_r
 *   [12]     limiter_gr
 *   [13..16] pump_now[0..3]
 *   [17..18] sample_pos_lo24, sample_pos_hi24 (exact 48-bit integer sample clock)
 *   [19..23] active_voices, xruns, cmd_drops, nan_resets, sample_rate */
POCKI_API float *wasm_telemetry_f32_ptr(void) {
    pocki_read_telemetry(&g_wasm_eng, &g_wasm_telem);
    for (int t = 0; t < 4; t++) {
        g_wasm_telem_f32[t]      = g_wasm_telem.track_rms[t];
        g_wasm_telem_f32[4 + t]  = g_wasm_telem.track_peak[t];
        g_wasm_telem_f32[13 + t] = g_wasm_telem.pump_now[t];
    }
    g_wasm_telem_f32[8]  = g_wasm_telem.master_rms_l;
    g_wasm_telem_f32[9]  = g_wasm_telem.master_rms_r;
    g_wasm_telem_f32[10] = g_wasm_telem.master_peak_l;
    g_wasm_telem_f32[11] = g_wasm_telem.master_peak_r;
    g_wasm_telem_f32[12] = g_wasm_telem.limiter_gr;
    uint64_t sp = g_wasm_telem.sample_pos;
    g_wasm_telem_f32[17] = (float)(sp & 0xFFFFFFull);
    g_wasm_telem_f32[18] = (float)((sp >> 24) & 0xFFFFFFull);
    g_wasm_telem_f32[19] = (float)g_wasm_telem.active_voices;
    g_wasm_telem_f32[20] = (float)g_wasm_telem.xruns;
    g_wasm_telem_f32[21] = (float)g_wasm_telem.cmd_drops;
    g_wasm_telem_f32[22] = (float)g_wasm_telem.nan_resets;
    g_wasm_telem_f32[23] = g_wasm_eng.sample_rate;
    return g_wasm_telem_f32;
}

POCKI_API void wasm_bench_setup(void) {
    pocki_bench_setup(&g_wasm_eng);
}

POCKI_API void wasm_bench_setup_heavy(void) {
    pocki_bench_setup_heavy(&g_wasm_eng);
}
