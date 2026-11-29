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

/* --------------------------------------------------------------------------
 * Zeroing helper (no libc memset dependency for wasm32-freestanding)
 * -------------------------------------------------------------------------- */
static void pocki_memzero(void *ptr, size_t bytes) {
    uint8_t *p = (uint8_t *)ptr;
    for (size_t i = 0; i < bytes; i++) p[i] = 0u;
}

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

static void pocki_init_dsp_state(PockiEngine *eng) {
    eng->pending_count = 0u;
    eng->master_vol_target = 0.85f;
    eng->master_vol_now = 0.85f;
    eng->fade_target = 1.0f;
    eng->fade_now = 1.0f;
    eng->bpm = 115.0f;
    eng->playing = 0u;
    eng->beat_phase = 0.0f;
    eng->live_fx_mask = 0u;
    eng->lp_env = 0.0f;
    eng->last_kick_age = 100.0f;
    eng->crush_counter = 0u;
    eng->crush_hold_l = 0.0f;
    eng->crush_hold_r = 0.0f;
    eng->master_rms_l = 0.0f;
    eng->master_rms_r = 0.0f;
    eng->master_peak_l = 0.0f;
    eng->master_peak_r = 0.0f;

    pocki_svf_init(&eng->master_lp_l, 18000.0f, 0.75f, eng->sample_rate);
    pocki_svf_init(&eng->master_lp_r, 18000.0f, 0.75f, eng->sample_rate);
    pocki_memzero(eng->voices, sizeof(eng->voices));
    pocki_memzero(eng->echo, sizeof(eng->echo));
    pocki_memzero(&eng->reverb, sizeof(eng->reverb));
    pocki_memzero(&eng->limiter, sizeof(eng->limiter));
    eng->limiter.env = 1.0f;

    for (int t = 0; t < POCKI_NUM_BUSES; t++) {
        PockiTrackBus *b = &eng->tracks[t];
        pocki_memzero(b, sizeof(*b));
        b->vol_target = (t < POCKI_NUM_TRACKS) ? 0.80f : 1.0f;
        b->vol_now = b->vol_target;
        b->pan_target = 0.0f;
        b->pan_l = 0.70710678f;
        b->pan_r = 0.70710678f;
        b->muted = 0u;
        b->mute_gain = 1.0f;
        b->pump_level = 1u;
        b->kick_age = 100.0f;
        pocki_svf_init(&b->svf_l, 18000.0f, 0.707f, eng->sample_rate);
        pocki_svf_init(&b->svf_r, 18000.0f, 0.707f, eng->sample_rate);
    }
}

static void pocki_publish_telemetry(PockiEngine *eng) {
    PockiTelemetry snap;
    pocki_memzero(&snap, sizeof(snap));
    uint32_t active = 0u;
    for (int i = 0; i < POCKI_MAX_VOICES; i++) {
        if (eng->voices[i].kind != VOICE_OFF) active++;
    }
    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        snap.track_rms[t] = eng->tracks[t].rms_env;
        snap.track_peak[t] = eng->tracks[t].peak_env;
        /* Pump gain cached for telemetry */
        float g = 1.0f;
        uint8_t pl = eng->tracks[t].pump_level;
        if (pl >= 2u && pl <= 4u) {
            static const float depths[5] = { 0.0f, 0.0f, 0.35f, 0.60f, 0.85f };
            static const float recovs[5] = { 1.0f, 1.0f, 0.16f, 0.24f, 0.32f };
            float x = pocki_clampf(eng->tracks[t].kick_age / recovs[pl], 0.0f, 1.0f);
            g = 1.0f - depths[pl] * (1.0f - x) * (1.0f - x);
        }
        snap.pump_now[t] = g;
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

    uint32_t seq = atomic_load_explicit(&eng->telem_seq, memory_order_relaxed);
    atomic_store_explicit(&eng->telem_seq, seq + 1u, memory_order_release);
    atomic_thread_fence(memory_order_release);
    eng->telem_buf = snap;
    atomic_store_explicit(&eng->telem_seq, seq + 2u, memory_order_release);
}

int pocki_init(PockiEngine *eng, float sample_rate, uint32_t seed) {
    if (!eng) return 0;
    if (sample_rate < 8000.0f || sample_rate > 192000.0f) sample_rate = 44100.0f;
    pocki_memzero(eng, sizeof(*eng));
    eng->sample_rate = sample_rate;
    eng->inv_sr = 1.0f / sample_rate;
    eng->rng = seed ? seed : 1337u;
    eng->sample_pos = 0u;
    atomic_init(&eng->cmd_head, 0u);
    atomic_init(&eng->cmd_tail, 0u);
    atomic_init(&eng->telem_seq, 0u);
    atomic_init(&eng->xruns, 0u);
    atomic_init(&eng->cmd_drops, 0u);
    eng->cmd_seq = 0u;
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
 * Public Lock-Free Producer Command Functions
 * -------------------------------------------------------------------------- */
int pocki_cmd_note_on(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                      uint8_t track, uint16_t patch_idx, float semis, float vel,
                      const PockiNoteOpts *opts) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_NOTE_ON;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    cmd.track = track;
    cmd.idx = patch_idx;
    cmd.f0 = semis;
    cmd.f1 = pocki_clampf(vel, 0.0f, 1.0f);
    if (opts) {
        cmd.f2 = opts->attack_sec;
        cmd.f3 = opts->release_sec;
        cmd.f4 = opts->glide_from;
        cmd.f5 = opts->glide_rate;
        cmd.f6 = pocki_clampf(opts->bright, 0.0f, 1.0f);
        cmd.f7 = opts->decay_mod > 0.0f ? opts->decay_mod : 1.0f;
        /* Pack move into u8_a (0..255) to keep PockiCmd compact */
        cmd.u8_a = (uint8_t)(pocki_clampf(opts->move, 0.0f, 1.0f) * 255.0f + 0.5f);
        cmd.u8_b = (uint8_t)((opts->vibrato ? 1u : 0u) | (opts->no_attack ? 2u : 0u));
        cmd.u8_c = opts->voice_budget;
        cmd.i8_a = opts->register_oct;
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
    cmd.f0 = damp_sec;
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
    cmd.f0 = semis;
    cmd.f1 = glide_rate;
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
    cmd.f0 = bright;
    cmd.f1 = move;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_voice_wobble(PockiEngine *eng, uint64_t at_sample, uint32_t voice_id,
                           float rate_hz, uint8_t shape, float depth, uint8_t open) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_VOICE_WOBBLE;
    cmd.at_sample = at_sample;
    cmd.voice_id = voice_id;
    cmd.f0 = rate_hz;
    cmd.f1 = pocki_clampf(depth, 0.0f, 1.0f);
    cmd.u8_a = shape;
    cmd.u8_b = open ? 1u : 0u;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_drum(PockiEngine *eng, uint64_t at_sample, uint8_t track,
                   uint16_t drum_idx, float semis, float vel,
                   float decay_mod, float tone) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_DRUM;
    cmd.at_sample = at_sample;
    cmd.track = track;
    cmd.idx = drum_idx;
    cmd.f0 = semis;
    cmd.f1 = pocki_clampf(vel, 0.0f, 1.0f);
    cmd.f2 = decay_mod > 0.0f ? decay_mod : 1.0f;
    cmd.f3 = pocki_clampf(tone > 0.0f ? tone : 1.0f, 0.05f, 1.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_choke_track(PockiEngine *eng, uint64_t at_sample, uint8_t track, float fade_sec) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_CHOKE_TRACK;
    cmd.at_sample = at_sample;
    cmd.track = track;
    cmd.f0 = fade_sec > 0.001f ? fade_sec : 0.02f;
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
    cmd.f0 = pocki_clampf(vol, 0.0f, 1.5f);
    cmd.f1 = pocki_clampf(pan, -1.0f, 1.0f);
    cmd.u8_a = muted ? 1u : 0u;
    cmd.u8_b = pump_level;
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_track_fx(PockiEngine *eng, uint8_t track, uint8_t slot,
                       uint8_t fx_id, uint8_t on, float amount) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_TRACK_FX;
    cmd.at_sample = 0u;
    cmd.track = track;
    cmd.u8_a = slot;
    cmd.u8_b = fx_id;
    cmd.u8_c = on ? 1u : 0u;
    cmd.f0 = pocki_clampf(amount, 0.0f, 1.0f);
    return pocki_push_cmd(eng, &cmd);
}

int pocki_cmd_master(PockiEngine *eng, float vol, float fade, float bpm,
                     uint8_t playing, float beat_phase, uint8_t live_fx_mask) {
    PockiCmd cmd;
    pocki_memzero(&cmd, sizeof(cmd));
    cmd.type = CMD_MASTER;
    cmd.at_sample = 0u;
    cmd.f0 = pocki_clampf(vol, 0.0f, 1.0f);
    cmd.f1 = pocki_clampf(fade, 0.0f, 1.0f);
    cmd.f2 = pocki_clampf(bpm, 30.0f, 300.0f);
    cmd.f3 = pocki_clampf(beat_phase, 0.0f, 1.0f);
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

static void refresh_track_fx_cache(PockiEngine *eng, PockiTrackBus *b) {
    b->filter_mode = 0u;
    b->filter_amt = 0.0f;
    b->echo_on = 0u;
    b->echo_amt = 0.0f;
    b->space_on = 0u;
    b->space_amt = 0.0f;
    b->drive_on = 0u;
    b->drive_amt = 0.0f;

    for (int s = 0; s < 4; s++) {
        if (!b->fx_on[s]) continue;
        uint8_t id = b->fx_id[s];
        float amt = b->fx_amt[s];
        if (id == POCKI_FX_TONE || id == POCKI_FX_HPF || id == POCKI_FX_RADIO) {
            b->filter_mode = id;
            b->filter_amt = amt;
        } else if (id == POCKI_FX_ECHO) {
            b->echo_on = 1u;
            b->echo_amt = amt;
        } else if (id == POCKI_FX_SPACE) {
            b->space_on = 1u;
            b->space_amt = amt;
        } else if (id == POCKI_FX_DRIVE) {
            b->drive_on = 1u;
            b->drive_amt = amt;
        }
    }

    if (b->filter_mode == POCKI_FX_TONE) {
        float fc = 18000.0f * pocki_exp2f(-b->filter_amt * 6.2f); /* 18 kHz -> ~245 Hz */
        pocki_svf_set(&b->svf_l, fc, 1.15f, eng->sample_rate);
        pocki_svf_set(&b->svf_r, fc, 1.15f, eng->sample_rate);
    } else if (b->filter_mode == POCKI_FX_HPF) {
        float fc = 30.0f * pocki_exp2f(b->filter_amt * 7.0f); /* 30 Hz -> ~3.8 kHz */
        pocki_svf_set(&b->svf_l, fc, 0.9f, eng->sample_rate);
        pocki_svf_set(&b->svf_r, fc, 0.9f, eng->sample_rate);
    } else if (b->filter_mode == POCKI_FX_RADIO) {
        float fc = 450.0f + b->filter_amt * 1600.0f;
        pocki_svf_set(&b->svf_l, fc, 2.2f, eng->sample_rate);
        pocki_svf_set(&b->svf_r, fc, 2.2f, eng->sample_rate);
    }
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
        pocki_memzero(eng->echo, sizeof(eng->echo));
        pocki_memzero(&eng->reverb, sizeof(eng->reverb));
        pocki_memzero(&eng->limiter, sizeof(eng->limiter));
        eng->limiter.env = 1.0f;
        eng->pending_count = 0u;
        for (int t = 0; t < POCKI_NUM_BUSES; t++) {
            pocki_svf_reset(&eng->tracks[t].svf_l);
            pocki_svf_reset(&eng->tracks[t].svf_r);
        }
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
        pocki_sub_init_voice(v, c, eng->sample_rate, &eng->rng);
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
        v->kind = VOICE_DRUM;
        v->track_bus = bus;
        v->drum_idx = c->idx;
        v->born_sample = eng->sample_pos;
        v->vel = c->f1;
        v->drum_tone = c->f3;
        v->pan_l = 0.70710678f;
        v->pan_r = 0.70710678f;

        /* N2 upgraded electronic drum categories by Catalog index:
         * 1..6 = KICK (808/909/lofi/acoustic/gabber/funk),
         * 7..12 = SNARE, 13..18 = HAT (6-osc metallic + HPF), rest = PERC */
        float pitch_scale = pocki_exp2f(c->f0 * (1.0f / 12.0f));
        if (c->idx >= 1u && c->idx <= 6u) {
            v->drum_cat = 0u;
            if (c->idx == 1u) { /* kick_808 */
                v->drum_dur = 0.42f * c->f2;
                v->drum_f0 = 135.0f * pitch_scale;
                v->drum_f1 = 38.0f * pitch_scale;
                v->drum_sweep_k = 38.5f;
                v->drum_decay_k = 6.8f;
            } else if (c->idx == 2u) { /* kick_909 (N2 showcase punch!) */
                v->drum_dur = 0.30f * c->f2;
                v->drum_f0 = 215.0f * pitch_scale;
                v->drum_f1 = 50.0f * pitch_scale;
                v->drum_sweep_k = 71.0f; /* 14 ms fast punchy sweep */
                v->drum_decay_k = 11.2f;
            } else if (c->idx == 5u) { /* kick_gabber */
                v->drum_dur = 0.32f * c->f2;
                v->drum_f0 = 268.0f * pitch_scale;
                v->drum_f1 = 48.0f * pitch_scale;
                v->drum_sweep_k = 45.0f;
                v->drum_decay_k = 9.0f;
            } else { /* lofi / acoustic / funk */
                v->drum_dur = 0.28f * c->f2;
                v->drum_f0 = 165.0f * pitch_scale;
                v->drum_f1 = 48.0f * pitch_scale;
                v->drum_sweep_k = 55.0f;
                v->drum_decay_k = 12.5f;
            }
            /* Trigger sidechain PUMP on all OTHER tracks */
            if (bus < POCKI_NUM_TRACKS) {
                for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
                    if (t != (int)bus) eng->tracks[t].kick_age = 0.0f;
                }
                eng->last_kick_age = 0.0f;
            }
            pocki_svf_init(&v->filter_l, 1400.0f + v->drum_tone * 6000.0f, 0.8f, eng->sample_rate);
        } else if (c->idx >= 7u && c->idx <= 12u) {
            v->drum_cat = 1u; /* snare_analog + siblings: triangle body + resonant wire SVF */
            v->drum_dur = ((c->idx == 8u) ? 0.18f : 0.25f) * c->f2;
            v->drum_f0 = ((c->idx == 8u) ? 285.0f : 185.0f) * pitch_scale;
            v->drum_f1 = ((c->idx == 8u) ? 165.0f : 112.0f) * pitch_scale;
            v->drum_sweep_k = 30.0f;
            v->drum_decay_k = (c->idx == 8u) ? 28.0f : 17.5f;
            float wire_fc = 1400.0f + (0.4f + 0.6f * v->drum_tone) * 3200.0f;
            pocki_svf_init(&v->filter_l, wire_fc, 1.15f, eng->sample_rate);
            pocki_svf_init(&v->filter_r, wire_fc * 1.12f, 1.05f, eng->sample_rate);
        } else if (c->idx >= 13u && c->idx <= 18u) {
            v->drum_cat = 2u; /* 6-osc metallic square hat bank + resonant HPF */
            int is_open = (c->idx == 15u || c->idx == 17u);
            v->drum_dur = (is_open ? 0.34f : ((c->idx == 14u) ? 0.06f : 0.11f)) * c->f2;
            v->drum_f0 = pitch_scale;
            v->drum_decay_k = is_open ? 9.5f : ((c->idx == 14u) ? 62.0f : 38.0f);
            for (int k = 0; k < 6; k++) {
                v->hat_p[k] = (float)(pocki_xorshift32(&eng->rng) & 0xFFFFu) * (1.0f / 65536.0f);
            }
            float hp_fc = 5200.0f + v->drum_tone * 4200.0f;
            pocki_svf_init(&v->filter_l, hp_fc, 1.55f, eng->sample_rate);
            if (!is_open) {
                for (int i = 0; i < POCKI_MAX_VOICES; i++) {
                    PockiVoice *o = &eng->voices[i];
                    if (o != v && o->kind == VOICE_DRUM && (o->drum_idx == 15u || o->drum_idx == 17u)) {
                        o->drum_dur = pocki_minf(o->drum_dur, o->drum_age + 0.025f);
                    }
                }
            }
        } else {
            v->drum_cat = 3u;
            v->drum_dur = 0.16f * c->f2;
            v->drum_f0 = 760.0f * pitch_scale;
            v->drum_f1 = 520.0f * pitch_scale;
            v->drum_sweep_k = 20.0f;
            v->drum_decay_k = 26.0f;
            pocki_svf_init(&v->filter_l, 800.0f + v->drum_tone * 12000.0f, 0.8f, eng->sample_rate);
        }
        break;
    }
    case CMD_CHOKE_TRACK: {
        uint8_t bus = track_to_bus(c->track);
        for (int i = 0; i < POCKI_MAX_VOICES; i++) {
            PockiVoice *v = &eng->voices[i];
            if (v->kind == VOICE_PITCHED && v->track_bus == bus && v->env_stage != ENV_RELEASE) {
                v->env_stage = ENV_RELEASE;
                v->release_from = v->env;
                v->release_sec = pocki_minf(v->release_sec, c->f0);
            } else if (v->kind == VOICE_DRUM && v->track_bus == bus) {
                v->drum_dur = pocki_minf(v->drum_dur, v->drum_age + c->f0);
            }
        }
        cancel_pending_starts(eng, 0u, 1, bus);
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
        b->pan_l = pocki_cosf(ang);
        b->pan_r = pocki_sinf(ang);
        b->muted = c->u8_a;
        b->pump_level = c->u8_b;
        break;
    }
    case CMD_TRACK_FX: {
        uint8_t bus = track_to_bus(c->track);
        if (bus < POCKI_NUM_TRACKS && c->u8_a < 4u) {
            PockiTrackBus *b = &eng->tracks[bus];
            b->fx_id[c->u8_a] = c->u8_b;
            b->fx_on[c->u8_a] = c->u8_c;
            b->fx_amt[c->u8_a] = c->f0;
            refresh_track_fx_cache(eng, b);
        }
        break;
    }
    case CMD_MASTER: {
        eng->master_vol_target = c->f0;
        eng->fade_target = c->f1;
        eng->bpm = c->f2;
        eng->playing = c->u8_a;
        eng->beat_phase = c->f3;
        eng->live_fx_mask = c->u8_b;
        break;
    }
    default:
        break;
    }
}

/* --------------------------------------------------------------------------
 * Reverb & Limiter Helpers
 * -------------------------------------------------------------------------- */
static inline float comb_step(float *buf, uint32_t len, uint32_t *idx, float *lp,
                              float in, float fb, float damp) {
    uint32_t i = *idx;
    float y = buf[i];
    float lpv = pocki_flush_zero(y * (1.0f - damp) + (*lp) * damp);
    *lp = lpv;
    buf[i] = pocki_flush_zero(in + lpv * fb);
    if (++i >= len) i = 0u;
    *idx = i;
    return y;
}

static inline float allpass_step(float *buf, uint32_t len, uint32_t *idx, float in) {
    uint32_t i = *idx;
    float d = buf[i];
    float y = -in + d;
    buf[i] = pocki_flush_zero(in + d * 0.5f);
    if (++i >= len) i = 0u;
    *idx = i;
    return y;
}

static void reverb_step(PockiReverb *r, float in_l, float in_r, float *out_l, float *out_r) {
    float mono = (in_l + in_r) * 0.15f;
    const float fb = 0.80f;
    const float damp = 0.35f;

    float sl = comb_step(r->c0_l, REV_C0, &r->ic0_l, &r->lp0_l, mono, fb, damp)
             + comb_step(r->c1_l, REV_C1, &r->ic1_l, &r->lp1_l, mono, fb, damp)
             + comb_step(r->c2_l, REV_C2, &r->ic2_l, &r->lp2_l, mono, fb, damp)
             + comb_step(r->c3_l, REV_C3, &r->ic3_l, &r->lp3_l, mono, fb, damp);

    float sr = comb_step(r->c0_r, REV_C0 + REV_SPREAD, &r->ic0_r, &r->lp0_r, mono, fb, damp)
             + comb_step(r->c1_r, REV_C1 + REV_SPREAD, &r->ic1_r, &r->lp1_r, mono, fb, damp)
             + comb_step(r->c2_r, REV_C2 + REV_SPREAD, &r->ic2_r, &r->lp2_r, mono, fb, damp)
             + comb_step(r->c3_r, REV_C3 + REV_SPREAD, &r->ic3_r, &r->lp3_r, mono, fb, damp);

    sl = allpass_step(r->a0_l, REV_A0, &r->ia0_l, sl);
    sl = allpass_step(r->a1_l, REV_A1, &r->ia1_l, sl);
    sr = allpass_step(r->a0_r, REV_A0 + REV_SPREAD, &r->ia0_r, sr);
    sr = allpass_step(r->a1_r, REV_A1 + REV_SPREAD, &r->ia1_r, sr);

    *out_l = sl * 0.45f;
    *out_r = sr * 0.45f;
}

static void limiter_step(PockiLimiter *lim, float in_l, float in_r, float *out_l, float *out_r) {
    const float ceiling = 0.966f; /* -0.3 dBFS */
    uint32_t pos = lim->pos;
    float dl = lim->buf_l[pos];
    float dr = lim->buf_r[pos];
    lim->buf_l[pos] = in_l;
    lim->buf_r[pos] = in_r;
    if (++pos >= POCKI_LIMITER_LOOKAHEAD) pos = 0u;
    lim->pos = pos;

    float peak = pocki_maxf(pocki_fabsf(in_l), pocki_fabsf(in_r));
    float dl_peak = pocki_maxf(pocki_fabsf(dl), pocki_fabsf(dr));
    if (dl_peak > peak) peak = dl_peak;

    float target_gain = peak > ceiling ? (ceiling / peak) : 1.0f;
    if (target_gain < lim->env) {
        lim->env = target_gain; /* instant attack */
    } else {
        lim->env += (target_gain - lim->env) * 0.0004f; /* ~60 ms release @ 44.1 kHz */
        if (pocki_fabsf(1.0f - lim->env) < 1e-7f) lim->env = 1.0f;
    }
    lim->last_gr = 1.0f - lim->env;
    *out_l = pocki_flush_zero(pocki_clampf(dl * lim->env, -ceiling, ceiling));
    *out_r = pocki_flush_zero(pocki_clampf(dr * lim->env, -ceiling, ceiling));
}

/* --------------------------------------------------------------------------
 * Render Sub-Block (block-oriented voice-outer / track-outer inner DSP loop)
 * frames is always <= 64 (<= 1.45 ms @ 44.1 kHz).
 * -------------------------------------------------------------------------- */
static void render_span(PockiEngine *eng, float *out_lr, uint32_t frames) {
    const float sr = eng->sample_rate;
    const float dt = eng->inv_sr;
    const float span_dt = (float)frames * dt;
    const float fx_half_semis = (eng->live_fx_mask & POCKI_LIVE_HALF) ? -7.0f : 0.0f;
    const int fx_lp = (eng->live_fx_mask & POCKI_LIVE_LP) ? 1 : 0;
    const int fx_crush = (eng->live_fx_mask & POCKI_LIVE_CRUSH) ? 1 : 0;

    /* Synced echo delay length (dotted 1/8 = 0.75 beats) */
    uint32_t echo_d_l = (uint32_t)(0.75f * (60.0f / eng->bpm) * sr);
    if (echo_d_l < 64u) echo_d_l = 64u;
    if (echo_d_l >= POCKI_ECHO_MAX_SAMPLES - 1u) echo_d_l = POCKI_ECHO_MAX_SAMPLES - 2u;
    uint32_t echo_d_r = (echo_d_l * 2u) / 3u;
    if (echo_d_r < 48u) echo_d_r = 48u;

    /* L1-resident stack buffers for this <=64-frame sub-block */
    float bus_l[POCKI_NUM_BUSES][64];
    float bus_r[POCKI_NUM_BUSES][64];
    for (int b = 0; b < POCKI_NUM_BUSES; b++) {
        for (uint32_t n = 0; n < frames; n++) {
            bus_l[b][n] = 0.0f;
            bus_r[b][n] = 0.0f;
        }
    }

    /* ----------------------------------------------------------------------
     * 1. Voice-outer loop: keeps oscillator, envelope & SVF state in registers
     *    and runs pitch/vibrato/drift/cutoff math once per <=64-sample span.
     * ---------------------------------------------------------------------- */
    for (int vi = 0; vi < POCKI_MAX_VOICES; vi++) {
        PockiVoice *v = &eng->voices[vi];
        if (v->kind == VOICE_OFF) continue;

        float *bl = bus_l[v->track_bus];
        float *br = bus_r[v->track_bus];

        if (v->kind == VOICE_PITCHED) {
            pocki_sub_render_voice(v, bl, br, frames, sr, dt, fx_half_semis);
        } else {
            /* VOICE_DRUM — N2 upgraded 909 kick / analog stereo snare / 6-osc metallic hat */
            static const float hat_freqs[6] = { 3100.0f, 3950.0f, 4820.0f, 5610.0f, 6480.0f, 7400.0f };
            float t = v->drum_age;
            const float dur = v->drum_dur;
            const float vel_l = v->vel * v->pan_l;
            const float vel_r = v->vel * v->pan_r;
            float phase = v->phase;
            float decay_env = pocki_expf(-t * v->drum_decay_k);
            const float decay_mul = pocki_expf(-dt * v->drum_decay_k);
            float sweep_env = pocki_expf(-t * v->drum_sweep_k);
            const float sweep_mul = pocki_expf(-dt * v->drum_sweep_k);
            float h2_env = (v->drum_cat == 0u) ? pocki_expf(-t * 35.0f) : 0.0f;
            const float h2_mul = (v->drum_cat == 0u) ? pocki_expf(-dt * 35.0f) : 1.0f;
            float body_env = (v->drum_cat == 1u) ? pocki_expf(-t * 22.0f) : 0.0f;
            const float body_mul = (v->drum_cat == 1u) ? pocki_expf(-dt * 22.0f) : 1.0f;
            const float tone_boost = 0.5f + 0.5f * v->drum_tone;

            for (uint32_t n = 0; n < frames; n++) {
                t += dt;
                if (t >= dur) {
                    v->kind = VOICE_OFF;
                    break;
                }
                decay_env *= decay_mul;
                sweep_env *= sweep_mul;
                float sl = 0.0f, sr_ = 0.0f;
                float fade = (dur - t) < 0.012f ? ((dur - t) * (1.0f / 0.012f)) : 1.0f;

                if (v->drum_cat == 0u) {
                    /* 909 / 808 / gabber punch kick */
                    h2_env *= h2_mul;
                    float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * sweep_env;
                    phase += pocki_clampf(f * dt, 0.0001f, 0.45f);
                    if (phase >= 1.0f) phase -= 1.0f;
                    float ph2 = phase * 2.0f;
                    if (ph2 >= 1.0f) ph2 -= 1.0f;
                    float body = (pocki_sinf(phase * POCKI_TWO_PI)
                                + 0.24f * pocki_sinf(ph2 * POCKI_TWO_PI) * h2_env) * decay_env;
                    float click = 0.0f;
                    if (t < 0.0038f) {
                        float env_c = 1.0f - t * (1.0f / 0.0038f);
                        click = (pocki_sinf(t * (POCKI_TWO_PI * 2400.0f)) * 0.65f
                              + pocki_noise(&eng->rng) * 0.45f) * env_c * tone_boost;
                    }
                    float drive = (v->drum_idx == 5u) ? 2.6f : 1.32f;
                    float s = pocki_tanhf((body * 1.55f + click) * drive) * 0.92f;
                    sl = s; sr_ = s;
                } else if (v->drum_cat == 1u) {
                    /* Analog snare: triangle body + stereo SVF snare wire + crisp stick transient */
                    body_env *= body_mul;
                    float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * sweep_env;
                    phase += pocki_clampf(f * dt, 0.0001f, 0.45f);
                    if (phase >= 1.0f) phase -= 1.0f;
                    float tri = 4.0f * pocki_fabsf(phase - 0.5f) - 1.0f;
                    float body = tri * body_env * 0.68f;
                    float nzl = pocki_noise(&eng->rng);
                    float nzr = pocki_noise(&eng->rng);
                    float bpl = 0.0f, hpl = 0.0f, bpr = 0.0f, hpr = 0.0f;
                    pocki_svf_step(&v->filter_l, nzl, NULL, &bpl, &hpl);
                    pocki_svf_step(&v->filter_r, nzr, NULL, &bpr, &hpr);
                    float wire_l = (bpl * 0.72f + hpl * 0.45f) * decay_env * (0.78f * tone_boost);
                    float wire_r = (bpr * 0.72f + hpr * 0.45f) * decay_env * (0.78f * tone_boost);
                    float snap = (t < 0.002f) ? (nzl * 0.45f) : 0.0f;
                    sl  = pocki_tanhf((body + wire_l + snap) * 1.35f) * 0.88f;
                    sr_ = pocki_tanhf((body + wire_r + snap) * 1.35f) * 0.88f;
                } else if (v->drum_cat == 2u) {
                    /* Metallic 6-oscillator square hat bank + noise -> resonant HPF SVF */
                    float sq_sum = 0.0f;
                    float ps = v->drum_f0 * dt;
                    for (int k = 0; k < 6; k++) {
                        float hp = v->hat_p[k] + hat_freqs[k] * ps;
                        if (hp >= 1.0f) hp -= pocki_floorf(hp);
                        v->hat_p[k] = hp;
                        sq_sum += (hp < 0.5f ? 1.0f : -1.0f);
                    }
                    float metal = sq_sum * (1.0f / 6.0f) * 0.72f + pocki_noise(&eng->rng) * 0.42f;
                    float hp_out = 0.0f;
                    pocki_svf_step(&v->filter_l, metal, NULL, NULL, &hp_out);
                    float s = pocki_tanhf(hp_out * 1.4f) * decay_env * 0.82f;
                    sl = s; sr_ = s;
                } else {
                    float f = v->drum_f1 + (v->drum_f0 - v->drum_f1) * sweep_env;
                    phase += pocki_clampf(f * dt, 0.0001f, 0.45f);
                    if (phase >= 1.0f) phase -= 1.0f;
                    float s = pocki_sinf(phase * POCKI_TWO_PI) * decay_env * 0.75f;
                    sl = s; sr_ = s;
                }
                bl[n] += sl  * fade * vel_l;
                br[n] += sr_ * fade * vel_r;
            }
            v->drum_age = t;
            v->phase = phase;
        }
    }

    /* ----------------------------------------------------------------------
     * 2. Track-outer bus FX, pan, pump, reverb send, and sum into master
     * ---------------------------------------------------------------------- */
    float mix_l[64], mix_r[64];
    float rev_l[64], rev_r[64];
    for (uint32_t n = 0; n < frames; n++) {
        mix_l[n] = bus_l[POCKI_NUM_TRACKS][n];
        mix_r[n] = bus_r[POCKI_NUM_TRACKS][n];
        rev_l[n] = 0.0f;
        rev_r[n] = 0.0f;
    }

    eng->last_kick_age += span_dt;
    const float beat_sec = 60.0f / eng->bpm;
    const int pump_fallback = (eng->last_kick_age > pocki_maxf(0.5f, beat_sec * 2.0f)) && eng->playing;
    const float inv_n = 1.0f / (float)frames;
    const float fall = pocki_maxf(0.0f, 1.0f - span_dt * 6.0f);

    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        PockiTrackBus *b = &eng->tracks[t];
        b->kick_age += span_dt;

        /* Control-rate sidechain pump gain (1.45 ms resolution) */
        float pump_g = 1.0f;
        if (b->pump_level >= 2u && b->pump_level <= 4u) {
            static const float depths[5] = { 0.0f, 0.0f, 0.35f, 0.60f, 0.85f };
            static const float recovs[5] = { 1.0f, 1.0f, 0.16f, 0.24f, 0.32f };
            float age = pump_fallback ? (eng->beat_phase * beat_sec) : b->kick_age;
            float rec = pump_fallback ? pocki_minf(recovs[b->pump_level], beat_sec * 0.9f)
                                      : recovs[b->pump_level];
            float x = pocki_clampf(age / rec, 0.0f, 1.0f);
            pump_g = 1.0f - depths[b->pump_level] * (1.0f - x) * (1.0f - x);
        }

        const uint8_t fmode   = b->filter_mode;
        const uint8_t drv_on  = b->drive_on;
        const float   drv     = 1.0f + b->drive_amt * 5.0f;
        const uint8_t echo_on = b->echo_on;
        const float   echo_fb = 0.25f + b->echo_amt * 0.45f;
        const float   echo_wt = 0.20f + b->echo_amt * 0.45f;
        const uint8_t sp_on   = b->space_on;
        const float   sp_send = 0.18f + b->space_amt * 0.55f;
        const float   mute_t  = b->muted ? 0.0f : 1.0f;
        const float   vol_t   = b->vol_target;
        const float   pan_l   = b->pan_l;
        const float   pan_r   = b->pan_r;

        float vol_now   = b->vol_now;
        float mute_gain = b->mute_gain;
        PockiTrackEcho *ec = &eng->echo[t];
        uint32_t wp = ec->pos;
        float elp_l = ec->lp_l;
        float elp_r = ec->lp_r;

        float sq = 0.0f, pk = 0.0f;
        const float *in_l = bus_l[t];
        const float *in_r = bus_r[t];

        for (uint32_t n = 0; n < frames; n++) {
            vol_now   += (vol_t - vol_now) * 0.004f;
            mute_gain += (mute_t - mute_gain) * 0.005f;
            float xl = in_l[n];
            float xr = in_r[n];

            if (fmode == POCKI_FX_TONE) {
                float ol, or_;
                pocki_svf_step(&b->svf_l, xl, &ol, NULL, NULL);
                pocki_svf_step(&b->svf_r, xr, &or_, NULL, NULL);
                xl = ol; xr = or_;
            } else if (fmode == POCKI_FX_HPF) {
                float ol, or_;
                pocki_svf_step(&b->svf_l, xl, NULL, NULL, &ol);
                pocki_svf_step(&b->svf_r, xr, NULL, NULL, &or_);
                xl = ol; xr = or_;
            } else if (fmode == POCKI_FX_RADIO) {
                float ol, or_;
                pocki_svf_step(&b->svf_l, xl, NULL, &ol, NULL);
                pocki_svf_step(&b->svf_r, xr, NULL, &or_, NULL);
                xl = pocki_tanhf(ol * 1.8f); xr = pocki_tanhf(or_ * 1.8f);
            }

            if (drv_on) {
                xl = pocki_tanhf(xl * drv);
                xr = pocki_tanhf(xr * drv);
            }

            if (echo_on) {
                uint32_t rpl = (wp >= echo_d_l) ? (wp - echo_d_l) : (wp + POCKI_ECHO_MAX_SAMPLES - echo_d_l);
                uint32_t rpr = (wp >= echo_d_r) ? (wp - echo_d_r) : (wp + POCKI_ECHO_MAX_SAMPLES - echo_d_r);
                float dl = ec->l[rpl];
                float dr = ec->r[rpr];
                elp_l = pocki_flush_zero(elp_l + (dl - elp_l) * 0.45f);
                elp_r = pocki_flush_zero(elp_r + (dr - elp_r) * 0.45f);
                ec->l[wp] = pocki_flush_zero(xl + elp_r * echo_fb);
                ec->r[wp] = pocki_flush_zero(xr + elp_l * echo_fb);
                if (++wp >= POCKI_ECHO_MAX_SAMPLES) wp = 0u;
                xl += dl * echo_wt;
                xr += dr * echo_wt;
            }

            float g = vol_now * mute_gain * pump_g;
            xl *= g * pan_l;
            xr *= g * pan_r;

            if (sp_on) {
                rev_l[n] += xl * sp_send;
                rev_r[n] += xr * sp_send;
            }

            float p = pocki_maxf(pocki_fabsf(xl), pocki_fabsf(xr));
            sq += 0.5f * (xl * xl + xr * xr);
            if (p > pk) pk = p;

            mix_l[n] += xl;
            mix_r[n] += xr;
        }

        b->vol_now   = vol_now;
        b->mute_gain = mute_gain;
        ec->pos  = wp;
        ec->lp_l = elp_l;
        ec->lp_r = elp_r;

        float rms = pocki_sqrtf(sq * inv_n);
        b->rms_env  = pocki_flush_zero(pocki_maxf(rms, b->rms_env * fall));
        b->peak_env = pocki_flush_zero(pocki_maxf(pk, b->peak_env * fall));
    }

    /* ----------------------------------------------------------------------
     * 3. Shared reverb return, master live FX, soft saturation & limiter
     * ---------------------------------------------------------------------- */
    if (fx_lp) {
        eng->lp_env = pocki_minf(1.0f, eng->lp_env + 4.5f * span_dt);
    } else {
        eng->lp_env = pocki_maxf(0.0f, eng->lp_env - 3.2f * span_dt);
    }
    const int use_lp = (eng->lp_env > 0.001f);
    if (use_lp) {
        float mfc = 18000.0f * pocki_exp2f(-eng->lp_env * 6.3f);
        pocki_svf_set(&eng->master_lp_l, mfc, 1.4f, sr);
        pocki_svf_set(&eng->master_lp_r, mfc, 1.4f, sr);
    }

    float m_sq_l = 0.0f, m_sq_r = 0.0f;
    float m_pk_l = 0.0f, m_pk_r = 0.0f;
    float mvol = eng->master_vol_now;
    float mfade = eng->fade_now;
    const float mvol_t = eng->master_vol_target;
    const float mfade_t = eng->fade_target;

    for (uint32_t n = 0; n < frames; n++) {
        float rv_l, rv_r;
        reverb_step(&eng->reverb, rev_l[n], rev_r[n], &rv_l, &rv_r);
        float sum_l = mix_l[n] + rv_l;
        float sum_r = mix_r[n] + rv_r;

        if (use_lp) {
            float ol, or_;
            pocki_svf_step(&eng->master_lp_l, sum_l, &ol, NULL, NULL);
            pocki_svf_step(&eng->master_lp_r, sum_r, &or_, NULL, NULL);
            sum_l = ol; sum_r = or_;
        }

        if (fx_crush) {
            if ((eng->crush_counter++ & 7u) == 0u) {
                eng->crush_hold_l = pocki_floorf(sum_l * 16.0f + 0.5f) * (1.0f / 16.0f);
                eng->crush_hold_r = pocki_floorf(sum_r * 16.0f + 0.5f) * (1.0f / 16.0f);
            }
            sum_l = eng->crush_hold_l;
            sum_r = eng->crush_hold_r;
        }

        mvol  += (mvol_t - mvol) * 0.004f;
        mfade += (mfade_t - mfade) * 0.004f;
        float mg = mvol * mfade;
        sum_l = pocki_tanhf(sum_l * mg);
        sum_r = pocki_tanhf(sum_r * mg);

        float ol, or_;
        limiter_step(&eng->limiter, sum_l, sum_r, &ol, &or_);
        out_lr[n * 2u]      = ol;
        out_lr[n * 2u + 1u] = or_;

        m_sq_l += ol * ol;
        m_sq_r += or_ * or_;
        float al = pocki_fabsf(ol), ar = pocki_fabsf(or_);
        if (al > m_pk_l) m_pk_l = al;
        if (ar > m_pk_r) m_pk_r = ar;
    }

    eng->master_vol_now = mvol;
    eng->fade_now = mfade;
    float ml = pocki_sqrtf(m_sq_l * inv_n);
    float mr = pocki_sqrtf(m_sq_r * inv_n);
    eng->master_rms_l  = pocki_flush_zero(pocki_maxf(ml, eng->master_rms_l * fall));
    eng->master_rms_r  = pocki_flush_zero(pocki_maxf(mr, eng->master_rms_r * fall));
    eng->master_peak_l = pocki_flush_zero(pocki_maxf(m_pk_l, eng->master_peak_l * fall));
    eng->master_peak_r = pocki_flush_zero(pocki_maxf(m_pk_r, eng->master_peak_r * fall));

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
void pocki_render(PockiEngine *eng, float *interleaved_lr, uint32_t frames) {
    if (!eng || !interleaved_lr || frames == 0u) return;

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

    /* 3. Render block, slicing at exact timestamps of sorted pending[] */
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

    /* 4. Publish seqlock telemetry snapshot */
    pocki_publish_telemetry(eng);
}

void pocki_render_i16(PockiEngine *eng, int16_t *interleaved_lr, uint32_t frames) {
    if (!eng || !interleaved_lr || frames == 0u) return;
    float tmp[64 * 2];
    uint32_t done = 0u;
    while (done < frames) {
        uint32_t n = frames - done;
        if (n > 64u) n = 64u;
        pocki_render(eng, tmp, n);
        int16_t *dst = interleaved_lr + done * 2u;
        for (uint32_t i = 0u; i < n * 2u; i++) {
            float s = pocki_clampf(tmp[i], -1.0f, 1.0f);
            dst[i] = (int16_t)(s * 32767.0f);
        }
        done += n;
    }
}

/* --------------------------------------------------------------------------
 * Worst-Case Benchmark Setup (24 stereo voices + 4× SVF + Echo + Reverb + Limiter)
 * -------------------------------------------------------------------------- */
void pocki_bench_setup(PockiEngine *eng) {
    if (!eng) return;
    pocki_cmd_master(eng, 0.85f, 1.0f, 174.0f, 1u, 0.0f, 0u);
    for (uint8_t t = 1u; t <= 4u; t++) {
        float pan = -0.45f + 0.3f * (float)(t - 1u);
        pocki_cmd_track_mix(eng, t, 0.75f, pan, 0u, (t == 1u) ? 1u : 3u);
        pocki_cmd_track_fx(eng, t, 0u, POCKI_FX_TONE,  1u, 0.35f);
        pocki_cmd_track_fx(eng, t, 1u, POCKI_FX_DRIVE, 1u, 0.30f);
        pocki_cmd_track_fx(eng, t, 2u, POCKI_FX_ECHO,  1u, 0.45f);
        pocki_cmd_track_fx(eng, t, 3u, POCKI_FX_SPACE, 1u, 0.50f);
    }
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
