/*
 * native/src/engine.c — Portable C99/C11 Real-Time DSP Core (Phase N1)
 *
 * Design invariants:
 *   - Caller-owned fixed memory arena (pocki_mem_size() / pocki_init()).
 *   - Zero malloc/free, zero libc/libm calls, zero OS calls.
 *   - C11 <stdatomic.h> (freestanding) SPSC ringbuffer for all commands;
 *     only pocki_render() mutates DSP state.
 *   - Seqlock telemetry snapshot so 32-bit targets (wasm32, Cortex-M7) never
 *     read torn 64-bit sample_pos or meters.
 *   - Built with -ffp-contract=off (never -ffast-math) for deterministic math.
 */

#include "pocki_internal.h"

static uint8_t track_to_bus(uint8_t track) {
    if (track >= 1u && track <= (uint8_t)POCKI_NUM_TRACKS) return (uint8_t)(track - 1u);
    return (uint8_t)POCKI_NUM_TRACKS; /* aux / click bus */
}

/* --------------------------------------------------------------------------
 * Lock-free SPSC push (producer thread)
 * -------------------------------------------------------------------------- */
static int pocki_push_cmd(PockiEngine *eng, const PockiCmd *cmd) {
    if (!eng) return 0;
    uint32_t head = atomic_load_explicit(&eng->cmd_head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&eng->cmd_tail, memory_order_acquire);
    if ((head - tail) >= POCKI_CMD_QUEUE_SIZE) {
        atomic_fetch_add_explicit(&eng->cmd_drops, 1u, memory_order_relaxed);
        return 0;
    }
    eng->cmd_ring[head & POCKI_CMD_MASK] = *cmd;
    atomic_store_explicit(&eng->cmd_head, head + 1u, memory_order_release);
    return 1;
}

/* --------------------------------------------------------------------------
 * Public Lifecycle
 * -------------------------------------------------------------------------- */
size_t pocki_mem_size(void) {
    return sizeof(PockiEngine);
}

uint32_t pocki_patch_count(void) {
    return (uint32_t)POCKI_NUM_PATCHES;
}

uint32_t pocki_drum_count(void) {
    return (uint32_t)POCKI_NUM_DRUMS;
}

uint32_t pocki_fx_count(void) {
    return (uint32_t)POCKI_NUM_FX;
}

static void pocki_init_dsp_state(PockiEngine *eng) {
    eng->pending_count = 0u;
    eng->master_vol_target = 0.85f;
    eng->master_vol_now = 0.85f;
    eng->fade_target = 1.0f;
    eng->fade_now = 1.0f;
    eng->bpm = 115.0f;
    eng->playing = 0u;
    eng->beat_phase = 0.0f;
    eng->bar_beat = 0u;
    eng->live_fx_mask = 0u;
    eng->last_kick_age = 100.0f;

    pocki_memzero(eng->voices, sizeof(eng->voices));
    pocki_memzero(eng->ks_pool, sizeof(eng->ks_pool));
    pocki_memzero(eng->drum_rr_cursor, sizeof(eng->drum_rr_cursor));

    for (int t = 0; t < POCKI_NUM_BUSES; t++) {
        pocki_custom_patch_init(&eng->custom_patch[t]);
        PockiTrackBus *b = &eng->tracks[t];
        pocki_memzero(b, sizeof(*b));
        b->vol_target   = (t < POCKI_NUM_TRACKS) ? 0.80f : 1.0f;
        b->vol_now      = b->vol_target;
        b->pan_target   = 0.0f;
        b->pan_l_target = 1.0f;
        b->pan_r_target = 1.0f;
        b->pan_l        = 1.0f;
        b->pan_r        = 1.0f;
        b->muted        = 0u;
        b->mute_gain    = 1.0f;
        b->pump_level   = 1u;
        b->kick_age     = 100.0f;
        b->pump_cur     = 1.0f;
        for (int s = 0; s < 4; s++) {
            b->fx_p1[s] = 0.5f;
            b->fx_p2[s] = 0.5f;
        }
        pocki_svf_init(&b->tone_svf_l,  18000.0f, 0.707f, eng->sample_rate);
        pocki_svf_init(&b->tone_svf_r,  18000.0f, 0.707f, eng->sample_rate);
        pocki_svf_init(&b->hpf_svf_l,      30.0f, 0.707f, eng->sample_rate);
        pocki_svf_init(&b->hpf_svf_r,      30.0f, 0.707f, eng->sample_rate);
        pocki_svf_init(&b->radio_svf_l,  1000.0f, 2.200f, eng->sample_rate);
        pocki_svf_init(&b->radio_svf_r,  1000.0f, 2.200f, eng->sample_rate);
    }
    pocki_fx_track_reset(eng);
    pocki_bus_master_init(eng, eng->sample_rate);
}

static void pocki_publish_telemetry(PockiEngine *eng) {
    PockiTelemetry snap;
    pocki_memzero(&snap, sizeof(snap));
    uint32_t active = 0u;
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind != VOICE_OFF) active++;
    }
    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        snap.track_rms[t]  = eng->tracks[t].rms_env;
        snap.track_peak[t] = eng->tracks[t].peak_env;
        snap.pump_now[t]   = eng->tracks[t].pump_cur;
    }
    snap.master_rms_l = eng->master_rms_l;
    snap.master_rms_r = eng->master_rms_r;
    snap.master_peak_l = eng->master_peak_l;
    snap.master_peak_r = eng->master_peak_r;
    snap.limiter_gr = eng->limiter.last_gr;
    snap.sample_pos = eng->sample_pos;
    snap.active_voices = active;
    snap.xruns = atomic_load_explicit(&eng->xruns, memory_order_relaxed);
    snap.cmd_drops = atomic_load_explicit(&eng->cmd_drops, memory_order_relaxed);
    snap.nan_resets = atomic_load_explicit(&eng->nan_resets, memory_order_relaxed);

    uint32_t seq = atomic_load_explicit(&eng->telem_seq, memory_order_relaxed);
    atomic_store_explicit(&eng->telem_seq, seq + 1u, memory_order_release);
    atomic_thread_fence(memory_order_release);
    eng->telem_buf = snap;
    atomic_store_explicit(&eng->telem_seq, seq + 2u, memory_order_release);
}

int pocki_init(PockiEngine *eng, float sample_rate, uint32_t seed) {
    if (!eng) return 0;
    if (!pocki_isfinite(sample_rate) || sample_rate < 8000.0f || sample_rate > 192000.0f) sample_rate = 44100.0f;
    int keep_pcm = (eng->pcm_bank.magic == POCKI_PCM_MAGIC && eng->pcm_bank.sr == sample_rate);
    pocki_memzero(eng, offsetof(PockiEngine, pcm_bank));
    eng->sample_rate = sample_rate;
    eng->inv_sr = 1.0f / sample_rate;
    eng->pump_atk_c = 1.0f - pocki_expf(-eng->inv_sr / 0.0010f);
    eng->pump_rel_c = 1.0f - pocki_expf(-eng->inv_sr / 0.0060f);
    eng->rng = seed ? seed : 1337u;
    eng->sample_pos = 0u;
    atomic_init(&eng->cmd_head, 0u);
    atomic_init(&eng->cmd_tail, 0u);
    atomic_init(&eng->live_head, 0u);
    atomic_init(&eng->live_tail, 0u);
    atomic_init(&eng->telem_seq, 0u);
    atomic_init(&eng->xruns, 0u);
    atomic_init(&eng->cmd_drops, 0u);
    atomic_init(&eng->nan_resets, 0u);
    eng->cmd_seq = 0u;
    if (!keep_pcm) {
        pocki_pcm_bank_init(&eng->pcm_bank, sample_rate, eng->echo[0].l);
    }
    pocki_init_dsp_state(eng);
    pocki_publish_telemetry(eng);
    return 1;
}

void pocki_reset(PockiEngine *eng) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_RESET;
    cmd.at_sample = 0u;
    pocki_push_cmd(eng, &cmd);
}

void pocki_record_xrun(PockiEngine *eng) {
    if (!eng) return;
    atomic_fetch_add_explicit(&eng->xruns, 1u, memory_order_relaxed);
}

void pocki_read_telemetry(const PockiEngine *eng, PockiTelemetry *out) {
    if (!eng || !out) return;
    for (;;) {
        uint32_t s1 = atomic_load_explicit(&eng->telem_seq, memory_order_acquire);
        if (s1 & 1u) continue;
        PockiTelemetry copy = eng->telem_buf;
        atomic_thread_fence(memory_order_acquire);
        uint32_t s2 = atomic_load_explicit(&eng->telem_seq, memory_order_acquire);
        if (s1 == s2) {
            *out = copy;
            return;
        }
    }
}

/* --------------------------------------------------------------------------
 * Public Lock-Free Producer Command Functions (validated against NaN / Inf)
 * -------------------------------------------------------------------------- */
int pocki_cmd_note_on(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                      uint8_t track, uint16_t patch_idx, float semis, float vel,
                      const PockiNoteOpts *opts) {
    if (!pocki_isfinite(semis)) return 0;
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_NOTE_ON;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    cmd.track = track;
    cmd.idx = patch_idx;
    cmd.f0 = pocki_clampf(semis, -96.0f, 96.0f);
    cmd.f1 = pocki_sanitize(vel, 0.0f, 0.0f, 1.0f);
    if (opts) {
        cmd.f2 = (!pocki_isfinite(opts->attack_sec) || opts->attack_sec < 0.0f)
               ? -1.0f : pocki_clampf(opts->attack_sec, 0.0f, 10.0f);
        cmd.f3 = (!pocki_isfinite(opts->release_sec) || opts->release_sec < 0.0f)
               ? -1.0f : pocki_clampf(opts->release_sec, 0.0f, 20.0f);
        /* glide_from: non-finite (NaN or Inf) means "no glide" */
        cmd.f4 = pocki_isfinite(opts->glide_from)
               ? pocki_clampf(opts->glide_from, -96.0f, 96.0f) : (0.0f / 0.0f);
        cmd.f5 = (!pocki_isfinite(opts->glide_rate) || opts->glide_rate <= 0.0f)
               ? 18.0f : pocki_clampf(opts->glide_rate, 0.01f, 500.0f);
        cmd.f6 = pocki_sanitize(opts->bright, 0.5f, 0.0f, 1.0f);
        cmd.f7 = (!pocki_isfinite(opts->decay_mod) || opts->decay_mod <= 0.0f)
               ? 1.0f : pocki_clampf(opts->decay_mod, 0.05f, 8.0f);
        /* Pack move into u8_a (0..255) to keep PockiCmd compact */
        cmd.u8_a = (uint8_t)(pocki_sanitize(opts->move, 0.0f, 0.0f, 1.0f) * 255.0f + 0.5f);
        cmd.u8_b = (uint8_t)((opts->vibrato ? 1u : 0u) | (opts->no_attack ? 2u : 0u));
        cmd.u8_c = opts->voice_budget;
        int8_t roct = opts->register_oct;
        if (roct < -2) roct = -2;
        if (roct > 9)  roct = 9;
        cmd.i8_a = roct;
    } else {
        cmd.f2 = -1.0f;
        cmd.f3 = -1.0f;
        cmd.f4 = 0.0f / 0.0f; /* NaN = no glide */
        cmd.f5 = 18.0f;
        cmd.f6 = 0.5f;
        cmd.f7 = 1.0f;
        cmd.u8_a = 0u;
        cmd.u8_b = 0u;
        cmd.u8_c = 0u;
        cmd.i8_a = 4;
    }
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_note_off(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id, float damp_sec) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_NOTE_OFF;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    cmd.f0 = pocki_sanitize(damp_sec, 0.0f, 0.0f, 20.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_voice_resume(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_VOICE_RESUME;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_voice_pitch(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                          float semis, float glide_rate, uint8_t instant) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_VOICE_PITCH;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    /* Non-finite semis (NaN or Inf) leaves pitch unchanged */
    cmd.f0 = pocki_isfinite(semis) ? pocki_clampf(semis, -96.0f, 96.0f) : (0.0f / 0.0f);
    cmd.f1 = (!pocki_isfinite(glide_rate) || glide_rate <= 0.0f)
           ? 0.0f : pocki_clampf(glide_rate, 0.01f, 500.0f);
    cmd.u8_a = instant ? 1u : 0u;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_voice_tone(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                         float bright, float move) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_VOICE_TONE;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    /* Non-finite bright/move (NaN or Inf) leaves that parameter unchanged */
    cmd.f0 = pocki_isfinite(bright) ? pocki_clampf(bright, 0.0f, 1.0f) : (0.0f / 0.0f);
    cmd.f1 = pocki_isfinite(move)   ? pocki_clampf(move,   0.0f, 1.0f) : (0.0f / 0.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_voice_wobble(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                           float rate_hz, uint8_t shape, float depth, uint8_t open) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_VOICE_WOBBLE;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    cmd.f0 = pocki_sanitize(rate_hz, 0.0f, 0.0f, 40.0f);
    cmd.f1 = pocki_sanitize(depth, 0.0f, 0.0f, 1.0f);
    cmd.u8_a = shape;
    cmd.u8_b = open ? 1u : 0u;
    return pocki_push_cmd(eng, &cmd);
}

static int make_drum_cmd(PockiCmd *cmd, uint64_t at_sample, uint8_t track,
                         uint16_t drum_idx, float semis, float vel,
                         float decay_mod, float tone) {
    if (!pocki_isfinite(semis)) return 0;
    pocki_memzero(cmd, sizeof(*cmd));
    cmd->type = CMD_DRUM;
    cmd->at_sample = at_sample;
    cmd->track = track;
    cmd->idx = drum_idx;
    cmd->f0 = pocki_clampf(semis, -96.0f, 96.0f);
    cmd->f1 = pocki_sanitize(vel, 0.0f, 0.0f, 1.0f);
    cmd->f2 = (!pocki_isfinite(decay_mod) || decay_mod <= 0.0f)
            ? 1.0f : pocki_clampf(decay_mod, 0.05f, 8.0f);
    cmd->f3 = (!pocki_isfinite(tone) || tone <= 0.0f)
            ? 1.0f : pocki_clampf(tone, 0.05f, 1.0f);
    return 1;
}

int pocki_cmd_drum(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                   uint16_t drum_idx, float semis, float vel,
                   float decay_mod, float tone) {
    PockiCmd cmd;
    if (!make_drum_cmd(&cmd, at_sample, track, drum_idx, semis, vel, decay_mod, tone)) return 0;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_drum_live(PockiEngine *eng, uint8_t track, uint16_t drum_idx,
                        float semis, float vel, float decay_mod, float tone) {
    PockiCmd cmd;
    if (!eng || !make_drum_cmd(&cmd, 0u, track, drum_idx, semis, vel, decay_mod, tone)) return 0;
    uint32_t head = atomic_load_explicit(&eng->live_head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&eng->live_tail, memory_order_acquire);
    if ((head - tail) >= POCKI_LIVE_QUEUE_SIZE) {
        atomic_fetch_add_explicit(&eng->cmd_drops, 1u, memory_order_relaxed);
        return 0;
    }
    eng->live_ring[head & (POCKI_LIVE_QUEUE_SIZE - 1u)] = cmd;
    atomic_store_explicit(&eng->live_head, head + 1u, memory_order_release);
    return 1;
}

int pocki_cmd_choke_track(PockiEngine *eng, uint64_t at_sample, uint8_t track, float fade_sec) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_CHOKE_TRACK;
    cmd.at_sample = at_sample;
    cmd.track = track;
    cmd.f0 = (!pocki_isfinite(fade_sec) || fade_sec <= 0.001f)
           ? 0.02f : pocki_clampf(fade_sec, 0.001f, 5.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_cancel_future(PockiEngine *eng, uint64_t after_sample) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_CANCEL_FUTURE;
    cmd.at_sample = after_sample;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_track_mix(PockiEngine *eng, uint8_t track, float vol, float pan,
                        uint8_t muted, uint8_t pump_level) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_TRACK_MIX;
    cmd.at_sample = 0u;
    cmd.track = track;
    cmd.f0 = pocki_sanitize(vol, 0.8f, 0.0f, 1.5f);
    cmd.f1 = pocki_sanitize(pan, 0.0f, -1.0f, 1.0f);
    cmd.u8_a = muted ? 1u : 0u;
    cmd.u8_b = (pump_level >= 1u && pump_level <= 4u) ? pump_level : 1u;
    return pocki_push_cmd(eng, &cmd);
}

static void fx_default_p12(uint8_t fx_id, float *p1, float *p2) {
    switch (fx_id) {
    case POCKI_FX_TONE:    *p1 = 0.30f; *p2 = 0.12f; break;
    case POCKI_FX_HPF:     *p1 = 0.25f; *p2 = 0.10f; break;
    case POCKI_FX_RADIO:   *p1 = 0.50f; *p2 = 0.45f; break;
    case POCKI_FX_DRIVE:   *p1 = 0.55f; *p2 = 1.00f; break;
    case POCKI_FX_PUNCH:   *p1 = 0.25f; *p2 = 0.45f; break;
    case POCKI_FX_CHORUS:  *p1 = 0.40f; *p2 = 0.65f; break;
    case POCKI_FX_FLANGE:  *p1 = 0.35f; *p2 = 0.58f; break;
    case POCKI_FX_RING:    *p1 = 0.65f; *p2 = 0.70f; break;
    case POCKI_FX_ECHO:    *p1 = 0.25f; *p2 = 0.532f; break;
    case POCKI_FX_SPACE:   *p1 = 0.40f; *p2 = 0.55f; break;
    case POCKI_FX_CRUSH:   *p1 = 0.40f; *p2 = 0.85f; break;
    case POCKI_FX_TAPE:    *p1 = 0.40f; *p2 = 0.45f; break;
    case POCKI_FX_PHASER:  *p1 = 0.65f; *p2 = 0.50f; break;
    case POCKI_FX_TREM:    *p1 = 0.50f; *p2 = 0.50f; break;
    case POCKI_FX_GATE:    *p1 = 0.25f; *p2 = 0.35f; break;
    case POCKI_FX_SHIMMER: *p1 = 0.65f; *p2 = 0.65f; break;
    default:               *p1 = 0.50f; *p2 = 0.50f; break;
    }
}

int pocki_cmd_track_fx_ex(PockiEngine *eng, uint8_t track, uint8_t slot,
                          uint8_t fx_id, uint8_t on,
                          float p0, float p1, float p2) {
    if (slot >= 4u) return 0;
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_TRACK_FX;
    cmd.at_sample = 0u;
    cmd.track = track;
    cmd.u8_a = slot;
    cmd.u8_b = fx_id;
    cmd.u8_c = on ? 1u : 0u;
    cmd.f0 = pocki_sanitize(p0, 0.5f, 0.0f, 1.0f);
    cmd.f1 = pocki_sanitize(p1, 0.5f, 0.0f, 1.0f);
    cmd.f2 = pocki_sanitize(p2, 0.5f, 0.0f, 1.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_track_fx(PockiEngine *eng, uint8_t track, uint8_t slot,
                       uint8_t fx_id, uint8_t on, float amount) {
    float p1 = 0.5f, p2 = 0.5f;
    fx_default_p12(fx_id, &p1, &p2);
    return pocki_cmd_track_fx_ex(eng, track, slot, fx_id, on, amount, p1, p2);
}

int pocki_cmd_custom_param(PockiEngine *eng, uint8_t track,
                           uint8_t param_id, float value) {
    if (param_id >= (uint8_t)POCKI_CP_COUNT) return 0;
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_CUSTOM_PARAM;
    cmd.at_sample = 0u;
    cmd.track = track;
    cmd.u8_a = param_id;
    float hi = (param_id == (uint8_t)POCKI_CP_WAVE) ? 5.0f : 1.0f;
    cmd.f0 = pocki_sanitize(value, 0.0f, 0.0f, hi);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_master(PockiEngine *eng, float vol, float fade, float bpm,
                     uint8_t playing, float beat_phase, uint8_t live_fx_mask) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_MASTER;
    cmd.at_sample = 0u;
    cmd.f0 = pocki_sanitize(vol, 0.85f, 0.0f, 1.0f);
    cmd.f1 = pocki_sanitize(fade, 1.0f, 0.0f, 1.0f);
    cmd.f2 = pocki_sanitize(bpm, 115.0f, 30.0f, 300.0f);
    cmd.f3 = pocki_sanitize(beat_phase, 0.0f, 0.0f, 1.0f);
    cmd.u8_a = playing ? 1u : 0u;
    cmd.u8_b = live_fx_mask;
    return pocki_push_cmd(eng, &cmd);
}

/* --------------------------------------------------------------------------
 * Render-thread Voice Allocation & Command Execution
 * -------------------------------------------------------------------------- */
static PockiVoice *alloc_voice(PockiEngine *eng, uint8_t bus, uint8_t budget) {
    /* 1. Enforce per-track voice budget if set */
    if (budget > 0u) {
        uint8_t mine = 0u;
        PockiVoice *oldest_mine = NULL;
        for (int i = 0; i < POCKI_MAX_VOICES; i++) {
            PockiVoice *v = &eng->voices[i];
            if (v->kind != VOICE_OFF && v->track_bus == bus) {
                mine++;
                if (!oldest_mine || v->born_sample < oldest_mine->born_sample) {
                    oldest_mine = v;
                }
            }
        }
        if (mine >= budget && oldest_mine) return oldest_mine;
    }

    /* 2. Free slot */
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind == VOICE_OFF) return &eng->voices[i];
    }

    /* 3. Steal oldest releasing voice, else oldest active voice */
    PockiVoice *oldest_rel = NULL;
    PockiVoice *oldest = &eng->voices[0];
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        PockiVoice *v = &eng->voices[i];
        if (v->born_sample < oldest->born_sample) oldest = v;
        if (v->env_stage == ENV_RELEASE) {
            if (!oldest_rel || v->born_sample < oldest_rel->born_sample) oldest_rel = v;
        }
    }
    return oldest_rel ? oldest_rel : oldest;
}

static PockiVoice *find_voice(PockiEngine *eng, uint32_t voice_id) {
    if (voice_id == 0u) return NULL;
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind != VOICE_OFF && eng->voices[i].voice_id == voice_id) {
            return &eng->voices[i];
        }
    }
    return NULL;
}

static int is_voice_cmd(uint8_t type) {
    return type == CMD_NOTE_ON || type == CMD_NOTE_OFF || type == CMD_VOICE_RESUME ||
           type == CMD_VOICE_PITCH || type == CMD_VOICE_TONE || type == CMD_VOICE_WOBBLE;
}

static void cancel_pending_voice(PockiEngine *eng, uint32_t voice_id) {
    if (voice_id == 0u) return;
    uint32_t out_i = 0u;
    for (uint32_t i = 0u; i < eng->pending_count; i++) {
        const PockiCmd *p = &eng->pending[i];
        if (is_voice_cmd(p->type) && p->voice_id == voice_id) continue;
        eng->pending[out_i++] = *p;
    }
    eng->pending_count = out_i;
}

static void cancel_pending_note_offs(PockiEngine *eng, uint32_t voice_id, uint64_t before_seq) {
    if (voice_id == 0u) return;
    uint32_t out_i = 0u;
    for (uint32_t i = 0u; i < eng->pending_count; i++) {
        const PockiCmd *p = &eng->pending[i];
        if (p->type == CMD_NOTE_OFF && p->voice_id == voice_id && p->seq < before_seq) continue;
        eng->pending[out_i++] = *p;
    }
    eng->pending_count = out_i;
}

/* Cancel pending sound-starting commands (NOTE_ON, DRUM) at/after `cut`
 * (optionally restricted to `bus`), plus any per-voice commands targeting a
 * voice whose NOTE_ON was just cancelled. Preserves NOTE_OFF / CHOKE /
 * automation for already-sounding or pre-cut voices so gates never hang. */
static void cancel_pending_starts(PockiEngine *eng, uint64_t cut, int filter_bus, uint8_t bus) {
    uint32_t cancelled_ids[POCKI_PENDING_MAX];
    uint32_t cancelled_n = 0u;
    for (uint32_t i = 0u; i < eng->pending_count; i++) {
        const PockiCmd *p = &eng->pending[i];
        if (p->at_sample >= cut && p->type == CMD_NOTE_ON && p->voice_id != 0u &&
            (!filter_bus || track_to_bus(p->track) == bus)) {
            cancelled_ids[cancelled_n++] = p->voice_id;
        }
    }
    uint32_t out_i = 0u;
    for (uint32_t i = 0u; i < eng->pending_count; i++) {
        const PockiCmd *p = &eng->pending[i];
        int drop = 0;
        if (p->at_sample >= cut) {
            if ((p->type == CMD_NOTE_ON || p->type == CMD_DRUM) &&
                (!filter_bus || track_to_bus(p->track) == bus)) {
                drop = 1;
            } else if (is_voice_cmd(p->type) && p->voice_id != 0u) {
                for (uint32_t k = 0u; k < cancelled_n; k++) {
                    if (cancelled_ids[k] == p->voice_id) {
                        drop = 1;
                        break;
                    }
                }
            }
        }
        if (!drop) eng->pending[out_i++] = *p;
    }
    eng->pending_count = out_i;
}

static void exec_cmd(PockiEngine *eng, const PockiCmd *c) {
    switch (c->type) {
    case CMD_RESET: {
        pocki_memzero(eng->voices, sizeof(eng->voices));
        pocki_memzero(eng->ks_pool, sizeof(eng->ks_pool));
        eng->pending_count = 0u;
        pocki_fx_track_reset(eng);
        pocki_bus_master_reset(eng);
        break;
    }
    case CMD_NOTE_ON: {
        /* Patch 26 = silent */
        if (c->idx == 26u) break;
        uint8_t bus = track_to_bus(c->track);
        PockiVoice *v = alloc_voice(eng, bus, c->u8_c);
        pocki_memzero(v, sizeof(*v));
        v->track_bus   = bus;
        v->born_sample = eng->sample_pos;
        uint8_t topo = pocki_patch_topology(c->idx);
        if (topo == TOPO_FM) {
            pocki_fm_init_voice(v, c, eng->sample_rate, &eng->rng);
        } else if (topo == TOPO_FORMANT) {
            pocki_formant_init_voice(v, c, eng->sample_rate, &eng->rng);
        } else if (topo == TOPO_KS) {
            pocki_ks_init_voice(eng, v, c, eng->sample_rate);
        } else if (topo == TOPO_WAVE) {
            pocki_wave_init_voice(v, c, eng->sample_rate, &eng->rng);
        } else {
            pocki_sub_init_voice(eng, v, c, eng->sample_rate, &eng->rng);
        }
        break;
    }
    case CMD_NOTE_OFF: {
        PockiVoice *v = find_voice(eng, c->voice_id);
        if (v) {
            if (v->env_stage != ENV_RELEASE) {
                v->env_stage = ENV_RELEASE;
                v->release_from = v->env;
                if (c->f0 > 0.0f && c->f0 < v->release_sec) {
                    v->release_sec = pocki_maxf(c->f0, 0.005f);
                }
            } else if (c->f0 > 0.0f) {
                /* Already releasing: allow kill()/damp() to shorten remaining
                 * release tail without lengthening or jumping amplitude. */
                float want = pocki_maxf(c->f0, 0.005f);
                float rem = (v->release_from > 1e-6f)
                    ? (v->release_sec * (v->env / v->release_from))
                    : 0.0f;
                if (want < rem) {
                    v->release_from = v->env;
                    v->release_sec = want;
                }
            }
        } else if (c->voice_id != 0u) {
            /* Voice hasn't started yet (pending future NOTE_ON): cancel it and
             * its queued per-voice automation so stopping/muting never leaves
             * a stuck note. */
            cancel_pending_voice(eng, c->voice_id);
        }
        break;
    }
    case CMD_VOICE_RESUME: {
        cancel_pending_note_offs(eng, c->voice_id, c->seq);
        PockiVoice *v = find_voice(eng, c->voice_id);
        if (v && v->env_stage == ENV_RELEASE) {
            v->env_stage = ENV_SUSTAIN;
        }
        break;
    }
    case CMD_VOICE_PITCH: {
        PockiVoice *v = find_voice(eng, c->voice_id);
        if (v) {
            if (c->f1 > 0.0f) v->glide_rate = c->f1;
            if (!pocki_isnanf(c->f0)) {
                float target = c->f0 + v->reg_shift;
                v->target_semis = target;
                if (c->u8_a) v->cur_semis = target;
            }
        }
        break;
    }
    case CMD_VOICE_TONE: {
        PockiVoice *v = find_voice(eng, c->voice_id);
        if (v) {
            if (!pocki_isnanf(c->f0)) v->bright = pocki_clampf(c->f0, 0.0f, 1.0f);
            if (!pocki_isnanf(c->f1)) v->move = pocki_clampf(c->f1, 0.0f, 1.0f);
        }
        break;
    }
    case CMD_VOICE_WOBBLE: {
        PockiVoice *v = find_voice(eng, c->voice_id);
        if (v) {
            v->wob_rate_hz = c->f0;
            v->wob_depth = c->f1;
            v->wob_shape = c->u8_a;
            v->wob_open = c->u8_b;
        }
        break;
    }
    case CMD_DRUM: {
        uint8_t bus = track_to_bus(c->track);
        PockiVoice *v = alloc_voice(eng, bus, 0u);
        pocki_memzero(v, sizeof(*v));
        v->track_bus = bus;
        pocki_drum_init_voice(eng, v, c, eng->sample_rate);
        break;
    }
    case CMD_CHOKE_TRACK: {
        uint8_t bus = track_to_bus(c->track);
        float want = pocki_maxf(c->f0, 0.005f);
        for (int i = 0; i < POCKI_MAX_VOICES; i++) {
            PockiVoice *v = &eng->voices[i];
            if (v->kind == VOICE_PITCHED && v->track_bus == bus) {
                if (v->env_stage != ENV_RELEASE) {
                    v->env_stage = ENV_RELEASE;
                    v->release_from = v->env;
                    v->release_sec = pocki_minf(v->release_sec, want);
                } else {
                    float rem = (v->release_from > 1e-6f)
                        ? (v->release_sec * (v->env / v->release_from))
                        : 0.0f;
                    if (want < rem) {
                        v->release_from = v->env;
                        v->release_sec = want;
                    }
                }
            } else if (v->kind == VOICE_DRUM && v->track_bus == bus) {
                v->drum_dur = pocki_minf(v->drum_dur, v->drum_age + c->f0);
            }
        }
        /* An immediate choke (at_sample == 0, e.g. mute/stop/clear) also cancels
         * pre-queued starts on that bus; a timestamped choke (e.g. Breaks slice
         * trigger at at_sample > 0) preserves same-sample and future starts. */
        if (c->at_sample == 0u) {
            cancel_pending_starts(eng, 0u, 1, bus);
        }
        break;
    }
    case CMD_CANCEL_FUTURE: {
        cancel_pending_starts(eng, c->at_sample, 0, 0u);
        break;
    }
    case CMD_TRACK_MIX: {
        uint8_t bus = track_to_bus(c->track);
        PockiTrackBus *b = &eng->tracks[bus];
        b->vol_target = c->f0;
        b->pan_target = c->f1;
        float ang = (b->pan_target + 1.0f) * 0.25f * POCKI_PI;
        b->pan_l_target = pocki_cosf(ang) * 1.41421356f;
        b->pan_r_target = pocki_sinf(ang) * 1.41421356f;
        b->muted = c->u8_a;
        b->pump_level = c->u8_b;
        break;
    }
    case CMD_TRACK_FX: {
        uint8_t bus = track_to_bus(c->track);
        if (bus < POCKI_NUM_TRACKS && c->u8_a < 4u) {
            PockiTrackBus *b = &eng->tracks[bus];
            b->fx_id[c->u8_a]  = c->u8_b;
            b->fx_on[c->u8_a]  = c->u8_c;
            b->fx_amt[c->u8_a] = c->f0;
            b->fx_p1[c->u8_a]  = c->f1;
            b->fx_p2[c->u8_a]  = c->f2;
            pocki_fx_track_refresh(eng, b);
        }
        break;
    }
    case CMD_CUSTOM_PARAM: {
        uint8_t bus = track_to_bus(c->track);
        if (bus < POCKI_NUM_BUSES && c->u8_a < (uint8_t)POCKI_CP_COUNT) {
            eng->custom_patch[bus].p[c->u8_a] = c->f0;
        }
        break;
    }
    case CMD_MASTER: {
        eng->master_vol_target = c->f0;
        eng->fade_target = c->f1;
        eng->bpm = c->f2;
        if (c->u8_a && !eng->playing) eng->bar_beat = 0u; /* transport starts on beat 1 */
        eng->playing = c->u8_a;
        eng->beat_phase = c->f3;
        if (c->u8_b & POCKI_MASTER_BAR_VALID) {
            eng->bar_beat = (uint8_t)((c->u8_b >> POCKI_MASTER_BAR_SHIFT) & 3u);
        }
        eng->live_fx_mask = (uint8_t)(c->u8_b & 0x0Fu);
        break;
    }
    default:
        break;
    }
}

/* --------------------------------------------------------------------------
 * Render Sub-Block (block-oriented voice-outer / track-outer inner DSP loop)
 * frames is always <= 64 (<= 1.45 ms @ 44.1 kHz).
 * -------------------------------------------------------------------------- */
static void render_span(PockiEngine *eng, float *out_lr, uint32_t frames) {
    const float sr = eng->sample_rate;
    const float dt = eng->inv_sr;
    const float span_dt = (float)frames * dt;

    /* Smooth R2+DOWN half-speed tape pitch glide (-7 semitones); skip expf when settled */
    const float half_tgt = (eng->live_fx_mask & POCKI_LIVE_HALF) ? -7.0f : 0.0f;
    if (eng->half_semis_now != half_tgt) {
        eng->half_semis_now += (half_tgt - eng->half_semis_now) * (1.0f - pocki_expf(-span_dt / 0.014f));
        if (pocki_fabsf(half_tgt - eng->half_semis_now) < 1e-4f) eng->half_semis_now = half_tgt;
    }
    const float fx_half_semis = eng->half_semis_now;

    /* L1-resident stack buffers for this <=64-frame sub-block; zeroed lazily per dirty bus */
    float bus_l[POCKI_NUM_BUSES][64];
    float bus_r[POCKI_NUM_BUSES][64];
    uint32_t bus_dirty = 0u;

    /* ----------------------------------------------------------------------
     * 1. Voice-outer loop: keeps oscillator, envelope & SVF state in registers
     *    and runs pitch/vibrato/drift/cutoff math once per <=64-sample span.
     * ---------------------------------------------------------------------- */
    for (int vi = 0; vi < POCKI_MAX_VOICES; vi++) {
        PockiVoice *v = &eng->voices[vi];
        if (v->kind == VOICE_OFF) continue;

        uint8_t tb = v->track_bus;
        float *bl = bus_l[tb];
        float *br = bus_r[tb];
        if ((bus_dirty & (1u << tb)) == 0u) {
            bus_dirty |= (1u << tb);
            for (uint32_t n = 0; n < frames; n++) {
                bl[n] = 0.0f;
                br[n] = 0.0f;
            }
        }

        if (v->kind == VOICE_PITCHED) {
            if (v->topo == TOPO_FM) {
                pocki_fm_render_voice(v, bl, br, frames, sr, dt, fx_half_semis, &eng->rng);
            } else if (v->topo == TOPO_FORMANT) {
                pocki_formant_render_voice(v, bl, br, frames, sr, dt, fx_half_semis, &eng->rng);
            } else if (v->topo == TOPO_KS) {
                pocki_ks_render_voice(eng, v, bl, br, frames, sr, dt, fx_half_semis);
            } else if (v->topo == TOPO_WAVE) {
                pocki_wave_render_voice(v, bl, br, frames, sr, dt, fx_half_semis);
            } else {
                pocki_sub_render_voice(v, bl, br, frames, sr, dt, fx_half_semis, &eng->rng);
            }
        } else {
            pocki_drum_render_voice(eng, v, bl, br, frames, sr, dt);
        }
    }

    /* ----------------------------------------------------------------------
     * 2. Track-outer 16-FX rack, stereo pan, audio-rate pump & reverb/shimmer sends
     * ---------------------------------------------------------------------- */
    float mix_l[64], mix_r[64];
    float rev_l[64], rev_r[64];
    float shim_l[64], shim_r[64];
    if (bus_dirty & (1u << POCKI_NUM_TRACKS)) {
        for (uint32_t n = 0; n < frames; n++) {
            float al = bus_l[POCKI_NUM_TRACKS][n];
            float ar = bus_r[POCKI_NUM_TRACKS][n];
            if (!pocki_isfinite(al) || !pocki_isfinite(ar)) {
                al = 0.0f; ar = 0.0f;
                atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
            }
            mix_l[n] = al;
            mix_r[n] = ar;
            rev_l[n] = 0.0f;
            rev_r[n] = 0.0f;
            shim_l[n] = 0.0f;
            shim_r[n] = 0.0f;
        }
    } else {
        for (uint32_t n = 0; n < frames; n++) {
            mix_l[n] = 0.0f; mix_r[n] = 0.0f;
            rev_l[n] = 0.0f; rev_r[n] = 0.0f;
            shim_l[n] = 0.0f; shim_r[n] = 0.0f;
        }
    }

    eng->last_kick_age += span_dt;
    const float beat_sec = 60.0f / eng->bpm;
    const int pump_fallback = (eng->last_kick_age > pocki_maxf(0.5f, beat_sec * 2.0f)) && eng->playing;

    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        const float *in_l = (bus_dirty & (1u << t)) ? bus_l[t] : NULL;
        const float *in_r = (bus_dirty & (1u << t)) ? bus_r[t] : NULL;
        pocki_fx_track_process(eng, t, in_l, in_r,
                               mix_l, mix_r, rev_l, rev_r, shim_l, shim_r,
                               frames, sr, dt, beat_sec, pump_fallback);
    }

    if (eng->playing && beat_sec > 0.01f) {
        eng->beat_phase += span_dt / beat_sec;
        if (eng->beat_phase >= 1.0f) {
            float whole = pocki_floorf(eng->beat_phase);
            eng->beat_phase -= whole;
            eng->bar_beat = (uint8_t)((eng->bar_beat + (uint32_t)whole) & 3u);
        }
    }

    /* ----------------------------------------------------------------------
     * 3. Shared stereo hall reverb, shimmer, master live FX, saturation & limiter
     * ---------------------------------------------------------------------- */
    pocki_bus_master_process(eng, mix_l, mix_r, rev_l, rev_r, shim_l, shim_r, out_lr, frames, sr, dt);

    eng->sample_pos += frames;
}

/* Insert command into sorted pending[] ordered by (at_sample ASC, seq ASC).
 * Guarantees strict FIFO among commands due at the same sample. */
static void pending_insert(PockiEngine *eng, const PockiCmd *cmd) {
    if (eng->pending_count >= POCKI_PENDING_MAX) {
        atomic_fetch_add_explicit(&eng->cmd_drops, 1u, memory_order_relaxed);
        /* Never drop an already-due immediate command (e.g. note_off) */
        if (cmd->at_sample <= eng->sample_pos) {
            exec_cmd(eng, cmd);
        }
        return;
    }
    uint32_t pos = eng->pending_count++;
    while (pos > 0u) {
        const PockiCmd *prev = &eng->pending[pos - 1u];
        if (prev->at_sample < cmd->at_sample ||
            (prev->at_sample == cmd->at_sample && prev->seq <= cmd->seq)) {
            break;
        }
        eng->pending[pos] = *prev;
        pos--;
    }
    eng->pending[pos] = *cmd;
}

static void exec_due_pending(PockiEngine *eng) {
    /* Pop pending[0] BEFORE calling exec_cmd so commands that mutate pending[]
     * (CMD_RESET, CMD_NOTE_OFF cancelling a future NOTE_ON, CMD_CANCEL_FUTURE,
     * CMD_CHOKE_TRACK) always see a consistent sorted queue. */
    while (eng->pending_count > 0u &&
           eng->pending[0].at_sample <= eng->sample_pos) {
        PockiCmd due = eng->pending[0];
        uint32_t rem = --eng->pending_count;
        for (uint32_t i = 0u; i < rem; i++) {
            eng->pending[i] = eng->pending[i + 1u];
        }
        exec_cmd(eng, &due);
    }
}

/* --------------------------------------------------------------------------
 * Public Audio Render Entry Point (Sample-Accurate FIFO Dispatcher)
 * -------------------------------------------------------------------------- */
static void pocki_drain_commands(PockiEngine *eng) {
    /* 1. Execute already-due pending commands BEFORE newly drained immediate
     *    ones so an earlier-scheduled note_on always precedes a later note_off. */
    exec_due_pending(eng);

    /* 2. Drain lock-free SPSC queue: since step 1 already executed all earlier-due
     *    pending commands, any newly drained immediate/past command executes now in
     *    strict FIFO order without consuming pending[] slots; strictly future
     *    commands insert into sorted pending[] by (at_sample, seq). */
    uint32_t head = atomic_load_explicit(&eng->cmd_head, memory_order_acquire);
    uint32_t tail = atomic_load_explicit(&eng->cmd_tail, memory_order_relaxed);
    while (tail != head) {
        PockiCmd c = eng->cmd_ring[tail & POCKI_CMD_MASK];
        tail++;
        c.seq = ++eng->cmd_seq;
        if (c.type == CMD_CANCEL_FUTURE || c.type == CMD_RESET ||
            c.at_sample == 0u || c.at_sample <= eng->sample_pos) {
            exec_cmd(eng, &c);
        } else {
            pending_insert(eng, &c);
        }
    }
    atomic_store_explicit(&eng->cmd_tail, tail, memory_order_release);

    /* 3. Pad hits from the button thread: always due now */
    head = atomic_load_explicit(&eng->live_head, memory_order_acquire);
    tail = atomic_load_explicit(&eng->live_tail, memory_order_relaxed);
    while (tail != head) {
        PockiCmd c = eng->live_ring[tail & (POCKI_LIVE_QUEUE_SIZE - 1u)];
        tail++;
        c.seq = ++eng->cmd_seq;
        exec_cmd(eng, &c);
    }
    atomic_store_explicit(&eng->live_tail, tail, memory_order_release);
}

static void pocki_render_slices(PockiEngine *eng, float *interleaved_lr, uint32_t frames) {
    uint64_t block_end = eng->sample_pos + frames;
    uint32_t rendered = 0u;
    while (rendered < frames) {
        exec_due_pending(eng);

        /* pending[0] is always the earliest future timestamp */
        uint64_t next_stop = block_end;
        if (eng->pending_count > 0u && eng->pending[0].at_sample < next_stop) {
            next_stop = eng->pending[0].at_sample;
        }

        uint32_t span = (uint32_t)(next_stop - eng->sample_pos);
        if (span == 0u) continue;
        if (span > 64u) span = 64u; /* cap control-rate sub-block to <= 1.45 ms */
        render_span(eng, interleaved_lr + rendered * 2u, span);
        rendered += span;
    }
}

void pocki_render(PockiEngine *eng, float *interleaved_lr, uint32_t frames) {
    if (!eng || !interleaved_lr || frames == 0u) return;
    pocki_drain_commands(eng);
    pocki_render_slices(eng, interleaved_lr, frames);
    pocki_publish_telemetry(eng);
}

void pocki_render_i16(PockiEngine *eng, int16_t *interleaved_lr, uint32_t frames) {
    if (!eng || !interleaved_lr || frames == 0u) return;
    pocki_drain_commands(eng);
    float tmp[64 * 2];
    uint32_t done = 0u;
    while (done < frames) {
        uint32_t n = frames - done;
        if (n > 64u) n = 64u;
        pocki_render_slices(eng, tmp, n);
        int16_t *dst = interleaved_lr + done * 2u;
        for (uint32_t i = 0u; i < n * 2u; i++) {
            float s = pocki_clampf(tmp[i], -1.0f, 1.0f);
            dst[i] = (int16_t)(s * 32767.0f);
        }
        done += n;
    }
    pocki_publish_telemetry(eng);
}

/* --------------------------------------------------------------------------
 * Worst-Case Benchmark Setup (24 stereo voices + all 16 FX + Reverb + Limiter)
 * -------------------------------------------------------------------------- */
void pocki_bench_setup(PockiEngine *eng) {
    if (!eng) return;
    pocki_cmd_master(eng, 0.85f, 1.0f, 174.0f, 1u, 0.0f, 0u);
    /* Exercise all 10 FX across the 4 tracks (4 active slots per track = worst-case N4 load) */
    pocki_cmd_track_mix(eng, 1u, 0.75f, -0.45f, 0u, 1u);
    pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_TONE,   1u, 0.35f);
    pocki_cmd_track_fx(eng, 1u, 1u, POCKI_FX_DRIVE,  1u, 0.35f);
    pocki_cmd_track_fx(eng, 1u, 2u, POCKI_FX_CHORUS, 1u, 0.50f);
    pocki_cmd_track_fx(eng, 1u, 3u, POCKI_FX_SPACE,  1u, 0.50f);

    pocki_cmd_track_mix(eng, 2u, 0.75f, -0.15f, 0u, 3u);
    pocki_cmd_track_fx(eng, 2u, 0u, POCKI_FX_HPF,    1u, 0.25f);
    pocki_cmd_track_fx(eng, 2u, 1u, POCKI_FX_PUNCH,  1u, 0.60f);
    pocki_cmd_track_fx(eng, 2u, 2u, POCKI_FX_ECHO,   1u, 0.45f);
    pocki_cmd_track_fx(eng, 2u, 3u, POCKI_FX_SPACE,  1u, 0.45f);

    pocki_cmd_track_mix(eng, 3u, 0.75f,  0.15f, 0u, 4u);
    pocki_cmd_track_fx(eng, 3u, 0u, POCKI_FX_RADIO,  1u, 0.40f);
    pocki_cmd_track_fx(eng, 3u, 1u, POCKI_FX_FLANGE, 1u, 0.50f);
    pocki_cmd_track_fx(eng, 3u, 2u, POCKI_FX_ECHO,   1u, 0.40f);
    pocki_cmd_track_fx(eng, 3u, 3u, POCKI_FX_SPACE,  1u, 0.40f);

    pocki_cmd_track_mix(eng, 4u, 0.75f,  0.45f, 0u, 3u);
    pocki_cmd_track_fx(eng, 4u, 0u, POCKI_FX_TONE,   1u, 0.30f);
    pocki_cmd_track_fx(eng, 4u, 1u, POCKI_FX_RING,   1u, 0.45f);
    pocki_cmd_track_fx(eng, 4u, 2u, POCKI_FX_ECHO,   1u, 0.45f);
    pocki_cmd_track_fx(eng, 4u, 3u, POCKI_FX_SPACE,  1u, 0.50f);
    /* 24 simultaneous stereo unison voices across all 4 tracks */
    static const float chord[6] = { 0.0f, 4.0f, 7.0f, 11.0f, 14.0f, 19.0f };
    PockiNoteOpts opts;
    pocki_memzero(&opts, sizeof(opts));
    opts.attack_sec = 0.01f;
    opts.release_sec = 0.5f;
    opts.glide_from = 0.0f / 0.0f;
    opts.glide_rate = 18.0f;
    opts.bright = 0.65f;
    opts.move = 0.60f;
    opts.vibrato = 1u;
    opts.register_oct = 4;

    uint32_t vid = 1u;
    for (uint8_t t = 1u; t <= 4u; t++) {
        uint16_t patch = (t == 3u) ? 5u : 14u; /* reese / pad_warm (unison saw) */
        opts.register_oct = (t == 3u) ? 3 : 4;
        for (int n = 0; n < 6; n++) {
            pocki_cmd_note_on(eng, 0u, vid++, t, patch, chord[n], 0.45f, &opts);
        }
    }
}

/* Heavy worst-case scene (review item #2): 4 tracks x 6-voice chords on the
 * heaviest patches (odd_just, bass_neuro, odd_gong, odd_shepard), all 4 FX
 * slots active with chorus/punch/flange/space + PUMP on. */
void pocki_bench_setup_heavy(PockiEngine *eng) {
    if (!eng) return;
    pocki_cmd_master(eng, 0.85f, 1.0f, 140.0f, 1u, 0.0f, 0u);

    pocki_cmd_track_mix(eng, 1u, 0.75f, -0.45f, 0u, 4u);
    pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_PUNCH,  1u, 0.65f);
    pocki_cmd_track_fx(eng, 1u, 1u, POCKI_FX_CHORUS, 1u, 0.55f);
    pocki_cmd_track_fx(eng, 1u, 2u, POCKI_FX_FLANGE, 1u, 0.45f);
    pocki_cmd_track_fx(eng, 1u, 3u, POCKI_FX_SPACE,  1u, 0.50f);

    pocki_cmd_track_mix(eng, 2u, 0.75f, -0.15f, 0u, 3u);
    pocki_cmd_track_fx(eng, 2u, 0u, POCKI_FX_PUNCH,  1u, 0.65f);
    pocki_cmd_track_fx(eng, 2u, 1u, POCKI_FX_CHORUS, 1u, 0.55f);
    pocki_cmd_track_fx(eng, 2u, 2u, POCKI_FX_FLANGE, 1u, 0.45f);
    pocki_cmd_track_fx(eng, 2u, 3u, POCKI_FX_SPACE,  1u, 0.50f);

    pocki_cmd_track_mix(eng, 3u, 0.75f,  0.15f, 0u, 4u);
    pocki_cmd_track_fx(eng, 3u, 0u, POCKI_FX_PUNCH,  1u, 0.65f);
    pocki_cmd_track_fx(eng, 3u, 1u, POCKI_FX_CHORUS, 1u, 0.55f);
    pocki_cmd_track_fx(eng, 3u, 2u, POCKI_FX_FLANGE, 1u, 0.45f);
    pocki_cmd_track_fx(eng, 3u, 3u, POCKI_FX_SPACE,  1u, 0.50f);

    pocki_cmd_track_mix(eng, 4u, 0.75f,  0.45f, 0u, 3u);
    pocki_cmd_track_fx(eng, 4u, 0u, POCKI_FX_PUNCH,  1u, 0.65f);
    pocki_cmd_track_fx(eng, 4u, 1u, POCKI_FX_CHORUS, 1u, 0.55f);
    pocki_cmd_track_fx(eng, 4u, 2u, POCKI_FX_FLANGE, 1u, 0.45f);
    pocki_cmd_track_fx(eng, 4u, 3u, POCKI_FX_SPACE,  1u, 0.50f);

    static const float chord[6] = { 0.0f, 4.0f, 7.0f, 11.0f, 14.0f, 19.0f };
    static const uint16_t heavy_patches[4] = { 28u, 7u, 31u, 27u }; /* odd_just, bass_neuro, odd_gong, odd_shepard */
    PockiNoteOpts opts;
    pocki_memzero(&opts, sizeof(opts));
    opts.attack_sec = 0.01f;
    opts.release_sec = 0.5f;
    opts.glide_from = 0.0f / 0.0f;
    opts.glide_rate = 18.0f;
    opts.bright = 0.70f;
    opts.move = 0.65f;
    opts.vibrato = 1u;

    uint32_t vid = 1u;
    for (uint8_t t = 1u; t <= 4u; t++) {
        opts.register_oct = (t == 2u) ? 3 : 4;
        for (int n = 0; n < 6; n++) {
            pocki_cmd_note_on(eng, 0u, vid++, t, heavy_patches[t - 1u], chord[n], 0.45f, &opts);
        }
    }
}
