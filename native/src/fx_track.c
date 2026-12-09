/*
 * native/src/fx_track.c — Per-Track 16-FX Rack, Stereo Pan & Audio-Rate Pump
 *
 * Implements all 16 swappable per-track effects (4 slots X/Y/A/B per track,
 * 3 parameters p0/p1/p2 per pedal, unlimited filter stacking):
 *   FILTER:  tone (12 dB resonant SVF LP + sat), hpf (12 dB resonant SVF HP + sat),
 *            radio (BP SVF + asymmetric lo-fi megaphone grit)
 *   GRIT:    drive (2x oversampled asymmetric tanh + tilt tone + parallel mix),
 *            punch (stereo feed-forward bus compressor + atk/rel + auto-makeup),
 *            crush (bit-depth quantizer + fractional S&H rate decimator + mix),
 *            tape  (warm tape saturation + stereo wow/flutter + vintage HF rolloff)
 *   MOD:     chorus (quadrature +/-90 deg stereo modulated delay),
 *            flange (short 0.3-6 ms stereo jet comb delay with feedback),
 *            ring   (60-900 Hz stereo sine ring modulator + warm post-LP),
 *            phaser (4-stage stereo allpass phaser with resonant feedback),
 *            trem   (stereo tremolo & quadrature auto-pan),
 *            gate   (BPM-synced 16-step rhythmic trance gate with edge smoothing)
 *   SPACE:   echo    (BPM-synced stereo ping-pong delay, selectable division),
 *            space   (post-fader stereo send to shared hall reverb),
 *            shimmer (post-fader stereo send to +12st octave shimmer reverb)
 *
 * Also handles click-free smooth volume/mute/pan and per-sample audio-rate
 * sidechain PUMP with automatic 2-beat fallback. Zero malloc / zero libc.
 */

#include "pocki_internal.h"

/* Helper: fractional linear read from power-of-2 ring buffer */
static inline float mod_read_frac(const float *buf, uint32_t mask, uint32_t wp, float delay_samples) {
    uint32_t d_int = (uint32_t)delay_samples;
    float frac = delay_samples - (float)d_int;
    uint32_t i0 = (wp - d_int) & mask;
    uint32_t i1 = (i0 - 1u) & mask;
    return buf[i0] * (1.0f - frac) + buf[i1] * frac;
}

/* Helper: fractional linear read from arbitrary-length echo ring buffer */
static inline float echo_read_frac(const float *buf, uint32_t wp, float delay_samples) {
    uint32_t d_int = (uint32_t)delay_samples;
    float frac = delay_samples - (float)d_int;
    uint32_t i0 = (wp >= d_int) ? (wp - d_int) : (wp + POCKI_ECHO_MAX_SAMPLES - d_int);
    uint32_t i1 = (i0 > 0u) ? (i0 - 1u) : (POCKI_ECHO_MAX_SAMPLES - 1u);
    return buf[i0] * (1.0f - frac) + buf[i1] * frac;
}

/* Helper: asymmetric warm soft-clip for 2x oversampled drive */
static inline float drive_shaper(float x, float gain) {
    float d = x * gain;
    float a = d + 0.08f * d * pocki_fabsf(d);
    return pocki_tanhf(a);
}

/* Helper: first-order allpass stage for stereo phaser */
static inline float ap1_step(float x, float a, float *z) {
    float y = -a * x + (*z);
    *z = pocki_flush_zero(x + a * y);
    return y;
}

/* 5 rhythmic 16-step trance-gate masks (bit 0 = step 0, 4 steps per beat) */
static const uint16_t GATE_MASKS[5] = {
    0x5555u, /* 0: 1/8  (on-off-on-off...) */
    0xAAAAu, /* 1: OFF8 (offbeat 1/8 chop) */
    0xDB6Du, /* 2: TRANCE (1011011011011011 syncopated) */
    0x95D5u, /* 3: SYNC (house/euro rhythmic pattern) */
    0xEEEBu  /* 4: STUT (tight rhythmic stutter) */
};

/* Shared audio-rate sidechain PUMP curves (match Catalog.PUMP_LEVELS) */
static const float PUMP_DEPTHS[5] = { 0.0f, 0.0f, 0.35f, 0.60f, 0.85f };
static const float PUMP_RECOVS[5] = { 1.0f, 1.0f, 0.16f, 0.24f, 0.32f };

void pocki_fx_track_refresh(PockiEngine *eng, PockiTrackBus *b) {
    b->tone_on    = 0u; b->tone_amt    = 0.0f; b->tone_p1    = 0.30f; b->tone_p2    = 0.12f;
    b->hpf_on     = 0u; b->hpf_amt     = 0.0f; b->hpf_p1     = 0.25f; b->hpf_p2     = 0.10f;
    b->radio_on   = 0u; b->radio_amt   = 0.0f; b->radio_p1   = 0.50f; b->radio_p2   = 0.45f;
    b->drive_on   = 0u; b->drive_amt   = 0.0f; b->drive_p1   = 0.55f; b->drive_p2   = 1.00f;
    b->punch_on   = 0u; b->punch_amt   = 0.0f; b->punch_p1   = 0.25f; b->punch_p2   = 0.45f;
    b->chorus_on  = 0u; b->chorus_amt  = 0.0f; b->chorus_p1  = 0.40f; b->chorus_p2  = 0.65f;
    b->flange_on  = 0u; b->flange_amt  = 0.0f; b->flange_p1  = 0.35f; b->flange_p2  = 0.58f;
    b->ring_on    = 0u; b->ring_amt    = 0.0f; b->ring_p1    = 0.65f; b->ring_p2    = 0.70f;
    b->echo_on    = 0u; b->echo_amt    = 0.0f; b->echo_p1    = 0.25f; b->echo_p2    = 0.532f;
    b->space_on   = 0u; b->space_amt   = 0.0f; b->space_p1   = 0.40f; b->space_p2   = 0.55f;
    b->crush_on   = 0u; b->crush_amt   = 0.0f; b->crush_p1   = 0.40f; b->crush_p2   = 0.85f;
    b->tape_on    = 0u; b->tape_amt    = 0.0f; b->tape_p1    = 0.40f; b->tape_p2    = 0.45f;
    b->phaser_on  = 0u; b->phaser_amt  = 0.0f; b->phaser_p1  = 0.65f; b->phaser_p2  = 0.50f;
    b->trem_on    = 0u; b->trem_amt    = 0.0f; b->trem_p1    = 0.50f; b->trem_p2    = 0.50f;
    b->gate_on    = 0u; b->gate_amt    = 0.0f; b->gate_p1    = 0.25f; b->gate_p2    = 0.35f;
    b->shimmer_on = 0u; b->shimmer_amt = 0.0f; b->shimmer_p1 = 0.65f; b->shimmer_p2 = 0.65f;

    for (int s = 0; s < 4; s++) {
        if (!b->fx_on[s]) continue;
        uint8_t id = b->fx_id[s];
        float p0 = pocki_clampf(b->fx_amt[s], 0.0f, 1.0f);
        float p1 = pocki_clampf(b->fx_p1[s],  0.0f, 1.0f);
        float p2 = pocki_clampf(b->fx_p2[s],  0.0f, 1.0f);
        switch (id) {
        case POCKI_FX_TONE:    b->tone_on    = 1u; b->tone_amt    = p0; b->tone_p1    = p1; b->tone_p2    = p2; break;
        case POCKI_FX_HPF:     b->hpf_on     = 1u; b->hpf_amt     = p0; b->hpf_p1     = p1; b->hpf_p2     = p2; break;
        case POCKI_FX_RADIO:   b->radio_on   = 1u; b->radio_amt   = p0; b->radio_p1   = p1; b->radio_p2   = p2; break;
        case POCKI_FX_DRIVE:   b->drive_on   = 1u; b->drive_amt   = p0; b->drive_p1   = p1; b->drive_p2   = p2; break;
        case POCKI_FX_PUNCH:   b->punch_on   = 1u; b->punch_amt   = p0; b->punch_p1   = p1; b->punch_p2   = p2; break;
        case POCKI_FX_CHORUS:  b->chorus_on  = 1u; b->chorus_amt  = p0; b->chorus_p1  = p1; b->chorus_p2  = p2; break;
        case POCKI_FX_FLANGE:  b->flange_on  = 1u; b->flange_amt  = p0; b->flange_p1  = p1; b->flange_p2  = p2; break;
        case POCKI_FX_RING:    b->ring_on    = 1u; b->ring_amt    = p0; b->ring_p1    = p1; b->ring_p2    = p2; break;
        case POCKI_FX_ECHO:    b->echo_on    = 1u; b->echo_amt    = p0; b->echo_p1    = p1; b->echo_p2    = p2; break;
        case POCKI_FX_SPACE:   b->space_on   = 1u; b->space_amt   = p0; b->space_p1   = p1; b->space_p2   = p2; break;
        case POCKI_FX_CRUSH:   b->crush_on   = 1u; b->crush_amt   = p0; b->crush_p1   = p1; b->crush_p2   = p2; break;
        case POCKI_FX_TAPE:    b->tape_on    = 1u; b->tape_amt    = p0; b->tape_p1    = p1; b->tape_p2    = p2; break;
        case POCKI_FX_PHASER:  b->phaser_on  = 1u; b->phaser_amt  = p0; b->phaser_p1  = p1; b->phaser_p2  = p2; break;
        case POCKI_FX_TREM:    b->trem_on    = 1u; b->trem_amt    = p0; b->trem_p1    = p1; b->trem_p2    = p2; break;
        case POCKI_FX_GATE:    b->gate_on    = 1u; b->gate_amt    = p0; b->gate_p1    = p1; b->gate_p2    = p2; break;
        case POCKI_FX_SHIMMER: b->shimmer_on = 1u; b->shimmer_amt = p0; b->shimmer_p1 = p1; b->shimmer_p2 = p2; break;
        default: break;
        }
    }

    const float sr = eng->sample_rate;
    if (b->tone_on) {
        /* 18 kHz -> 200 Hz log sweep + user resonance (p1) */
        float fc = 18000.0f * pocki_exp2f(-b->tone_amt * 6.49f);
        float q  = pocki_clampf(0.68f + b->tone_p1 * 3.60f, 0.65f, 5.5f);
        pocki_svf_set(&b->tone_svf_l, fc, q, sr);
        pocki_svf_set(&b->tone_svf_r, fc, q, sr);
    }
    if (b->hpf_on) {
        /* 30 Hz -> 4 kHz log sweep + user resonance (p1) */
        float fc = 30.0f * pocki_exp2f(b->hpf_amt * 7.06f);
        float q  = pocki_clampf(0.68f + b->hpf_p1 * 3.10f, 0.65f, 5.0f);
        pocki_svf_set(&b->hpf_svf_l, fc, q, sr);
        pocki_svf_set(&b->hpf_svf_r, fc, q, sr);
    }
    if (b->radio_on) {
        /* 350 Hz -> 2.8 kHz resonant band-pass megaphone; p2 = bandwidth (narrow..wide) */
        float fc = 350.0f * pocki_exp2f(b->radio_amt * 3.0f);
        float q  = pocki_clampf(4.2f - b->radio_p2 * 3.0f, 0.9f, 5.0f);
        pocki_svf_set(&b->radio_svf_l, fc, q, sr);
        pocki_svf_set(&b->radio_svf_r, fc, q, sr);
    }
    b->is_idle = 0u;
    b->idle_samples = 0u;
}

void pocki_fx_track_reset_one(PockiEngine *eng, int t) {
    if (t < 0 || t >= POCKI_NUM_TRACKS) return;
    pocki_memzero(&eng->mod[t], sizeof(eng->mod[t]));
    pocki_memzero(&eng->echo[t], sizeof(eng->echo[t]));
    PockiTrackBus *b = &eng->tracks[t];
    b->tone_svf_l.ic1eq  = b->tone_svf_l.ic2eq  = 0.0f;
    b->tone_svf_r.ic1eq  = b->tone_svf_r.ic2eq  = 0.0f;
    b->hpf_svf_l.ic1eq   = b->hpf_svf_l.ic2eq   = 0.0f;
    b->hpf_svf_r.ic1eq   = b->hpf_svf_r.ic2eq   = 0.0f;
    b->radio_svf_l.ic1eq = b->radio_svf_l.ic2eq = 0.0f;
    b->radio_svf_r.ic1eq = b->radio_svf_r.ic2eq = 0.0f;
    b->radio_dc_xl = b->radio_dc_yl = 0.0f;
    b->radio_dc_xr = b->radio_dc_yr = 0.0f;
    b->drive_prev_l = b->drive_prev_r = 0.0f;
    b->drive_lp_l   = b->drive_lp_r   = 0.0f;
    b->comp_env     = 0.0f;
    b->ring_lp_l    = b->ring_lp_r    = 0.0f;
    b->crush_phase  = 0.0f;
    b->crush_hold_l = b->crush_hold_r = 0.0f;
    b->tape_lp_l    = b->tape_lp_r    = 0.0f;
    b->tape_dc_xl   = b->tape_dc_yl   = 0.0f;
    b->tape_dc_xr   = b->tape_dc_yr   = 0.0f;
    for (int k = 0; k < 4; k++) {
        b->phaser_ap_l[k] = 0.0f;
        b->phaser_ap_r[k] = 0.0f;
    }
    b->phaser_fb_l  = b->phaser_fb_r  = 0.0f;
    b->gate_env     = 1.0f;
    b->rms_env      = 0.0f;
    b->peak_env     = 0.0f;
    b->pump_cur     = 1.0f;
    b->kick_age     = 10.0f;
    b->idle_samples = POCKI_ECHO_MAX_SAMPLES + 256u;
    b->is_idle      = 1u;
    /* Pre-seed echo delay cursor so first wet note starts locked to current BPM */
    float bpm = pocki_sanitize(eng->bpm, 115.0f, 30.0f, 300.0f);
    float d_l = pocki_clampf(0.75f * (60.0f / bpm) * eng->sample_rate, 64.0f,
                             (float)(POCKI_ECHO_MAX_SAMPLES - 4u));
    eng->echo[t].delay_l_cur = d_l;
    eng->echo[t].delay_r_cur = pocki_maxf(48.0f, d_l * (2.0f / 3.0f));
}

void pocki_fx_track_reset(PockiEngine *eng) {
    for (int t = 0; t < POCKI_NUM_TRACKS; t++) {
        pocki_fx_track_reset_one(eng, t);
    }
}

void pocki_fx_track_process(PockiEngine *eng, int t,
                            const float *in_l, const float *in_r,
                            float *mix_l, float *mix_r,
                            float *rev_l, float *rev_r,
                            float *shim_l, float *shim_r,
                            uint32_t frames, float sr, float dt,
                            float beat_sec, int pump_fallback) {
    PockiTrackBus  *b  = &eng->tracks[t];
    PockiTrackMod  *md = &eng->mod[t];
    PockiTrackEcho *ec = &eng->echo[t];

    const float span_dt = (float)frames * dt;
    const float inv_n   = 1.0f / (float)frames;
    const float fall    = pocki_maxf(0.0f, 1.0f - span_dt * 6.0f);

    /* Detect active or non-finite track input before entering per-sample FX.
     * Branch-free so it vectorizes: OR of the magnitudes' bits (non-zero means
     * a non-zero sample; -0.0 counts as silent, as before) and of an all-ones
     * exponent (Inf or NaN). */
    uint32_t any_bits = 0u, bad = 0u;
    for (uint32_t n = 0; n < frames; n++) {
        union { float f; uint32_t u; } a = { in_l[n] }, c = { in_r[n] };
        any_bits |= (a.u | c.u) & 0x7fffffffu;
        bad |= ((a.u & 0x7f800000u) == 0x7f800000u) | ((c.u & 0x7f800000u) == 0x7f800000u);
    }
    if (bad) {
        pocki_fx_track_reset_one(eng, t);
        atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
        return;
    }
    const int in_active = (any_bits != 0u);

    const int wipe_pending_top =
        (!(b->chorus_on || b->chorus_wet > 1e-4f) && md->chorus_clean_rem > 0u) ||
        (!(b->flange_on || b->flange_wet > 1e-4f) && md->flange_clean_rem > 0u) ||
        (!(b->tape_on   || b->tape_wet   > 1e-4f) && md->tape_clean_rem   > 0u) ||
        (!(b->echo_on   || b->echo_wet   > 1e-4f) && ec->clean_rem        > 0u);

    if (in_active) {
        b->idle_samples = 0u;
        b->is_idle = 0u;
    } else if (b->is_idle && !wipe_pending_top) {
        /* Fast idle gate: input is 0 and all FX/delay/filter tails have flushed to 0 */
        b->vol_now     = b->vol_target;
        b->mute_gain   = b->muted ? 0.0f : 1.0f;
        b->pan_l       = b->pan_l_target;
        b->pan_r       = b->pan_r_target;
        b->tone_wet    = b->tone_on    ? 1.0f : 0.0f;
        b->hpf_wet     = b->hpf_on     ? 1.0f : 0.0f;
        b->radio_wet   = b->radio_on   ? 1.0f : 0.0f;
        b->drive_wet   = b->drive_on   ? 1.0f : 0.0f;
        b->punch_wet   = b->punch_on   ? 1.0f : 0.0f;
        b->crush_wet   = b->crush_on   ? 1.0f : 0.0f;
        b->tape_wet    = b->tape_on    ? 1.0f : 0.0f;
        b->chorus_wet  = b->chorus_on  ? 1.0f : 0.0f;
        b->flange_wet  = b->flange_on  ? 1.0f : 0.0f;
        b->phaser_wet  = b->phaser_on  ? 1.0f : 0.0f;
        b->ring_wet    = b->ring_on    ? 1.0f : 0.0f;
        b->trem_wet    = b->trem_on    ? 1.0f : 0.0f;
        b->gate_wet    = b->gate_on    ? 1.0f : 0.0f;
        b->echo_wet    = b->echo_on    ? 1.0f : 0.0f;
        b->space_wet   = b->space_on   ? 1.0f : 0.0f;
        b->shimmer_wet = b->shimmer_on ? 1.0f : 0.0f;
        b->kick_age   += span_dt;
        if (b->pump_level >= 2u && b->pump_level <= 4u && (pump_fallback || b->kick_age < 0.5f || b->pump_cur < 0.999f)) {
            float rec = pump_fallback ? pocki_minf(PUMP_RECOVS[b->pump_level], beat_sec * 0.9f) : PUMP_RECOVS[b->pump_level];
            float age = pump_fallback ? (eng->beat_phase * beat_sec) : b->kick_age;
            float x   = pocki_clampf(age / pocki_maxf(rec, 0.001f), 0.0f, 1.0f);
            b->pump_cur = 1.0f - PUMP_DEPTHS[b->pump_level] * (1.0f - x) * (1.0f - x);
        } else {
            b->pump_cur = 1.0f;
        }
        if (b->rms_env  > 0.0f) b->rms_env  = pocki_flush_zero(b->rms_env  * fall);
        if (b->peak_env > 0.0f) b->peak_env = pocki_flush_zero(b->peak_env * fall);
        return;
    }

    const float wet_step = pocki_minf(1.0f, dt * 160.0f); /* ~6 ms click-free bypass ramp */

    /* Active bypass targets */
    const float tone_tgt = b->tone_on    ? 1.0f : 0.0f;
    const float hpf_tgt  = b->hpf_on     ? 1.0f : 0.0f;
    const float rad_tgt  = b->radio_on   ? 1.0f : 0.0f;
    const float drv_tgt  = b->drive_on   ? 1.0f : 0.0f;
    const float pch_tgt  = b->punch_on   ? 1.0f : 0.0f;
    const float crs_tgt  = b->crush_on   ? 1.0f : 0.0f;
    const float tap_tgt  = b->tape_on    ? 1.0f : 0.0f;
    const float cho_tgt  = b->chorus_on  ? 1.0f : 0.0f;
    const float flg_tgt  = b->flange_on  ? 1.0f : 0.0f;
    const float phs_tgt  = b->phaser_on  ? 1.0f : 0.0f;
    const float rng_tgt  = b->ring_on    ? 1.0f : 0.0f;
    const float trm_tgt  = b->trem_on    ? 1.0f : 0.0f;
    const float gat_tgt  = b->gate_on    ? 1.0f : 0.0f;
    const float ech_tgt  = b->echo_on    ? 1.0f : 0.0f;
    const float spc_tgt  = b->space_on   ? 1.0f : 0.0f;
    const float shm_tgt  = b->shimmer_on ? 1.0f : 0.0f;

    const int do_tone    = (b->tone_on    || b->tone_wet    > 1e-4f);
    const int do_hpf     = (b->hpf_on     || b->hpf_wet     > 1e-4f);
    const int do_radio   = (b->radio_on   || b->radio_wet   > 1e-4f);
    const int do_drive   = (b->drive_on   || b->drive_wet   > 1e-4f);
    const int do_punch   = (b->punch_on   || b->punch_wet   > 1e-4f);
    const int do_crush   = (b->crush_on   || b->crush_wet   > 1e-4f);
    const int do_tape    = (b->tape_on    || b->tape_wet    > 1e-4f);
    const int do_chorus  = (b->chorus_on  || b->chorus_wet  > 1e-4f);
    const int do_flange  = (b->flange_on  || b->flange_wet  > 1e-4f);
    const int do_phaser  = (b->phaser_on  || b->phaser_wet  > 1e-4f);
    const int do_ring    = (b->ring_on    || b->ring_wet    > 1e-4f);
    const int do_trem    = (b->trem_on    || b->trem_wet    > 1e-4f);
    const int do_gate    = (b->gate_on    || b->gate_wet    > 1e-4f);
    const int do_echo    = (b->echo_on    || b->echo_wet    > 1e-4f);
    const int do_space   = (b->space_on   || b->space_wet   > 1e-4f);
    const int do_shimmer = (b->shimmer_on || b->shimmer_wet > 1e-4f);

    /* Filter saturation gains */
    const float tone_sat = 1.0f + b->tone_p2 * 2.2f;
    const float hpf_sat  = 1.0f + b->hpf_p2  * 2.0f;
    const float radio_drv = 1.15f + b->radio_p1 * 2.65f;

    /* DRIVE parameters: p0=GAIN, p1=TONE, p2=MIX */
    const float drv_gain = 1.25f + b->drive_amt * 6.50f;
    const float drv_auto = 1.0f / (1.0f + b->drive_amt * 0.42f);
    const float drv_lp_a = 0.22f + b->drive_p1 * 0.74f;
    const float drv_mix  = b->drive_p2;

    /* PUNCH parameters: p0=SQUASH, p1=ATTACK, p2=RELEASE */
    const float comp_thresh = 0.55f - b->punch_amt * 0.41f;
    const float comp_slope  = 1.0f - 1.0f / (2.5f + b->punch_amt * 5.5f);
    const float comp_makeup = 1.0f + b->punch_amt * 0.52f;
    const float comp_atk_s  = 0.0010f + b->punch_p1 * 0.0240f;
    const float comp_rel_s  = 0.0300f + b->punch_p2 * 0.1900f;
    const float comp_atk_c  = 1.0f - pocki_expf(-dt / comp_atk_s);
    const float comp_rel_c  = 1.0f - pocki_expf(-dt / comp_rel_s);

    /* CRUSH parameters: p0=BITS, p1=RATE (S&H decimator), p2=MIX */
    const float crush_bits   = 14.0f - b->crush_amt * 11.5f; /* 14 -> 2.5 bits */
    const float crush_steps  = pocki_exp2f(crush_bits - 1.0f);
    const float crush_inv_st = 1.0f / pocki_maxf(crush_steps, 1.0f);
    const float crush_div    = 1.0f + b->crush_p1 * b->crush_p1 * 22.0f; /* 1x .. 23x S&H */
    const float crush_inc    = 1.0f / crush_div;
    const float crush_mix    = b->crush_p2;

    /* TAPE parameters: p0=WARM (saturation), p1=FLUTTER (wow/flutter), p2=AGE (HF rolloff) */
    const float tape_drv   = 1.15f + b->tape_amt * 3.40f;
    const float tape_auto  = 1.0f / (1.0f + b->tape_amt * 0.45f);
    const float tape_max_d = (float)(POCKI_TAPE_MAX_SAMPLES - 4u);
    const float tape_depth = pocki_minf((0.00025f + b->tape_p1 * 0.0026f) * sr, tape_max_d * 0.35f);
    const float tape_base  = pocki_clampf(0.0045f * sr, tape_depth + 2.0f, tape_max_d - tape_depth);
    const float tape_f_inc = (3.4f + b->tape_p1 * 3.2f) * dt;
    const float tape_w_inc = (0.45f + b->tape_p1 * 0.55f) * dt;
    const float tape_fc    = 16000.0f * pocki_exp2f(-b->tape_p2 * 3.6f); /* 16 kHz -> 1.3 kHz */
    const float tape_lp_c  = 1.0f - pocki_expf(-POCKI_TWO_PI * tape_fc * dt);

    /* CHORUS parameters: p0=DEPTH, p1=RATE, p2=MIX */
    const float cho_inc   = (0.20f + b->chorus_p1 * 3.40f) * dt;
    const float cho_max_d = (float)(POCKI_CHORUS_MAX_SAMPLES - 3u);
    const float cho_depth = pocki_minf((0.0018f + b->chorus_amt * 0.0056f) * sr, cho_max_d * 0.35f);
    const float cho_base  = pocki_clampf(0.0135f * sr, cho_depth + 2.0f, cho_max_d - cho_depth);
    const float cho_fb    = 0.14f + b->chorus_amt * 0.22f;
    const float cho_mix   = 0.12f + b->chorus_p2 * 0.72f;

    /* FLANGE parameters: p0=DEPTH, p1=RATE, p2=FDBK */
    const float flg_inc   = (0.08f + b->flange_p1 * 2.10f) * dt;
    const float flg_max_d = (float)(POCKI_FLANGE_MAX_SAMPLES - 3u);
    const float flg_min   = pocki_clampf(0.00035f * sr, 2.0f, flg_max_d * 0.20f);
    const float flg_span  = pocki_minf((0.0014f + b->flange_amt * 0.0044f) * sr, flg_max_d - flg_min);
    const float flg_fb    = 0.05f + b->flange_p2 * 0.80f;
    const float flg_mix   = 0.36f + b->flange_amt * 0.38f;

    /* PHASER parameters: p0=RATE, p1=DEPTH, p2=FDBK (4-stage stereo allpass) */
    const float phs_inc   = (0.12f + b->phaser_amt * 4.20f) * dt;
    const float phs_depth = 0.25f + b->phaser_p1 * 0.75f;
    const float phs_fb    = b->phaser_p2 * 0.76f;

    /* RING parameters: p0=FREQ, p1=TONE, p2=MIX */
    const float rng_hz    = 60.0f * pocki_exp2f(b->ring_amt * 3.91f);
    const float rng_inc   = pocki_clampf(rng_hz * dt, 0.0001f, 0.45f);
    const float rng_fc    = 900.0f * pocki_exp2f(b->ring_p1 * 3.3f);
    const float rng_lp_c  = 1.0f - pocki_expf(-POCKI_TWO_PI * rng_fc * dt);
    const float rng_mix   = 0.15f + b->ring_p2 * 0.85f;

    /* TREM parameters: p0=DEPTH, p1=RATE, p2=PAN (stereo auto-pan spread) */
    const float trm_depth = b->trem_amt;
    const float trm_hz    = 0.8f * pocki_exp2f(b->trem_p1 * 4.1f); /* 0.8 .. 13.7 Hz */
    const float trm_inc   = trm_hz * dt;
    const float trm_pan   = b->trem_p2;

    /* GATE parameters: p0=DEPTH, p1=PATTERN (0..4), p2=SMOOTH */
    const float gate_depth = b->gate_amt;
    int gate_pat_i = (int)(b->gate_p1 * 4.99f);
    if (gate_pat_i < 0) gate_pat_i = 0;
    if (gate_pat_i > 4) gate_pat_i = 4;
    const uint16_t gate_mask = GATE_MASKS[gate_pat_i];
    const float gate_smooth_s = 0.0018f + b->gate_p2 * 0.028f;
    const float gate_smooth_c = 1.0f - pocki_expf(-dt / gate_smooth_s);

    /* ECHO parameters: p0=MIX, p1=TIME (5 BPM divisions), p2=FDBK */
    static const float echo_divs[5] = { 0.50f, 0.75f, 1.00f, 1.50f, 2.00f };
    int echo_div_i = (int)(b->echo_p1 * 4.99f);
    if (echo_div_i < 0) echo_div_i = 0;
    if (echo_div_i > 4) echo_div_i = 4;
    float echo_tgt_l = pocki_clampf(echo_divs[echo_div_i] * beat_sec * sr, 64.0f,
                                    (float)(POCKI_ECHO_MAX_SAMPLES - 4u));
    float echo_tgt_r = pocki_maxf(48.0f, echo_tgt_l * (2.0f / 3.0f));
    const float echo_fb = 0.12f + b->echo_p2 * 0.72f;
    const float echo_wt = 0.16f + b->echo_amt * 0.62f;
    if (ec->delay_l_cur < 32.0f) {
        ec->delay_l_cur = echo_tgt_l;
        ec->delay_r_cur = echo_tgt_r;
    }

    /* SPACE & SHIMMER send levels */
    const float sp_send  = 0.16f + b->space_amt   * 0.62f;
    const float shm_send = 0.18f + b->shimmer_amt * 0.68f;

    /* Audio-rate sidechain PUMP parameters */
    const uint8_t p_lvl   = (b->pump_level >= 2u && b->pump_level <= 4u) ? b->pump_level : 0u;
    const float   p_depth = PUMP_DEPTHS[p_lvl];
    const float   p_rec   = (p_lvl && pump_fallback)
        ? pocki_minf(PUMP_RECOVS[p_lvl], beat_sec * 0.9f)
        : PUMP_RECOVS[p_lvl];
    const float   p_inv_rec = (p_rec > 0.001f) ? (1.0f / p_rec) : 1.0f;
    const float   p_atk_c   = 1.0f - pocki_expf(-dt / 0.0010f);
    const float   p_rel_c   = 1.0f - pocki_expf(-dt / 0.0060f);

    /* Pull hot state into registers */
    float vol_now    = b->vol_now;
    float mute_gain  = b->mute_gain;
    float pan_l      = b->pan_l;
    float pan_r      = b->pan_r;
    float kick_age   = b->kick_age;
    float pump_cur   = b->pump_cur;
    float beat_age   = eng->beat_phase * beat_sec;
    uint32_t beat_wraps = 0u;   /* beats passed inside this span (bar_beat advances after it) */
    const float inv_beat_sec = (beat_sec > 0.01f) ? (1.0f / beat_sec) : 2.0f;

    float tone_wet   = b->tone_wet;
    float hpf_wet    = b->hpf_wet;
    float rad_wet    = b->radio_wet;
    float drv_wet    = b->drive_wet;
    float pch_wet    = b->punch_wet;
    float crs_wet    = b->crush_wet;
    float tap_wet    = b->tape_wet;
    float cho_wet    = b->chorus_wet;
    float flg_wet    = b->flange_wet;
    float phs_wet    = b->phaser_wet;
    float rng_wet    = b->ring_wet;
    float trm_wet    = b->trem_wet;
    float gat_wet    = b->gate_wet;
    float ech_wet    = b->echo_wet;
    float spc_wet    = b->space_wet;
    float shm_wet    = b->shimmer_wet;

    float drv_pl     = b->drive_prev_l, drv_pr = b->drive_prev_r;
    float drv_lpl    = b->drive_lp_l,   drv_lpr = b->drive_lp_r;
    float comp_env   = b->comp_env;
    float crs_ph     = b->crush_phase;
    float crs_hl     = b->crush_hold_l, crs_hr = b->crush_hold_r;
    float tap_lfo    = b->tape_lfo,     tap_wow = b->tape_wow;
    float tap_lpl    = b->tape_lp_l,    tap_lpr = b->tape_lp_r;
    float cho_ph     = b->chorus_phase;
    float flg_ph     = b->flange_phase;
    float phs_ph     = b->phaser_phase;
    float phs_fbl    = b->phaser_fb_l,  phs_fbr = b->phaser_fb_r;
    float rng_ph     = b->ring_phase;
    float rng_lpl    = b->ring_lp_l,    rng_lpr = b->ring_lp_r;
    float trm_ph     = b->trem_phase;
    float gat_env    = b->gate_env;

    uint32_t cho_wp  = md->chorus_pos;
    uint32_t flg_wp  = md->flange_pos;
    uint32_t tap_wp  = md->tape_pos;
    uint32_t ech_wp  = ec->pos;
    float elp_l      = ec->lp_l,  elp_r  = ec->lp_r;
    float ehp_xl     = ec->hp_xl, ehp_yl = ec->hp_yl;
    float ehp_xr     = ec->hp_xr, ehp_yr = ec->hp_yr;
    float ech_dl     = ec->delay_l_cur, ech_dr = ec->delay_r_cur;

    const float vol_t   = b->vol_target;
    const float mute_t  = b->muted ? 0.0f : 1.0f;
    const float pan_lt  = b->pan_l_target;
    const float pan_rt  = b->pan_r_target;
    const uint32_t cho_mask = POCKI_CHORUS_MAX_SAMPLES - 1u;
    const uint32_t flg_mask = POCKI_FLANGE_MAX_SAMPLES - 1u;
    const uint32_t tap_mask = POCKI_TAPE_MAX_SAMPLES   - 1u;

    float sq = 0.0f, pk = 0.0f;

    for (uint32_t n = 0; n < frames; n++) {
        vol_now   += (vol_t  - vol_now)   * 0.004f;
        mute_gain += (mute_t - mute_gain) * 0.005f;
        pan_l     += (pan_lt - pan_l)     * 0.005f;
        pan_r     += (pan_rt - pan_r)     * 0.005f;

        float xl = in_l[n];
        float xr = in_r[n];

        /* 1A. FILTER: HPF (stackable independently with TONE & RADIO) */
        if (do_hpf) {
            hpf_wet += (hpf_tgt - hpf_wet) * wet_step;
            float fl = xl, fr = xr;
            pocki_svf_step(&b->hpf_svf_l, xl, NULL, NULL, &fl);
            pocki_svf_step(&b->hpf_svf_r, xr, NULL, NULL, &fr);
            if (hpf_sat > 1.02f) {
                fl = pocki_tanhf(fl * hpf_sat) / (0.65f + 0.35f * hpf_sat);
                fr = pocki_tanhf(fr * hpf_sat) / (0.65f + 0.35f * hpf_sat);
            }
            xl += (fl - xl) * hpf_wet;
            xr += (fr - xr) * hpf_wet;
        }

        /* 1B. FILTER: TONE (resonant low-pass + optional analog filter saturation) */
        if (do_tone) {
            tone_wet += (tone_tgt - tone_wet) * wet_step;
            float fl = xl, fr = xr;
            pocki_svf_step(&b->tone_svf_l, xl, &fl, NULL, NULL);
            pocki_svf_step(&b->tone_svf_r, xr, &fr, NULL, NULL);
            if (tone_sat > 1.02f) {
                fl = pocki_tanhf(fl * tone_sat) / (0.65f + 0.35f * tone_sat);
                fr = pocki_tanhf(fr * tone_sat) / (0.65f + 0.35f * tone_sat);
            }
            xl += (fl - xl) * tone_wet;
            xr += (fr - xr) * tone_wet;
        }

        /* 1C. FILTER: RADIO (band-pass megaphone + asymmetric grit + DC block) */
        if (do_radio) {
            rad_wet += (rad_tgt - rad_wet) * wet_step;
            float bpl = xl, bpr = xr;
            pocki_svf_step(&b->radio_svf_l, xl, NULL, &bpl, NULL);
            pocki_svf_step(&b->radio_svf_r, xr, NULL, &bpr, NULL);
            float gl = pocki_tanhf((bpl + 0.14f * bpl * bpl) * radio_drv);
            float gr = pocki_tanhf((bpr + 0.14f * bpr * bpr) * radio_drv);
            float fl = pocki_flush_zero(gl - b->radio_dc_xl + 0.992f * b->radio_dc_yl);
            float fr = pocki_flush_zero(gr - b->radio_dc_xr + 0.992f * b->radio_dc_yr);
            b->radio_dc_xl = gl; b->radio_dc_yl = fl;
            b->radio_dc_xr = gr; b->radio_dc_yr = fr;
            xl += (fl - xl) * rad_wet;
            xr += (fr - xr) * rad_wet;
        }

        /* 2A. GRIT: DRIVE (2x oversampled asymmetric soft-clip + tilt LP + parallel mix) */
        if (do_drive) {
            drv_wet += (drv_tgt - drv_wet) * wet_step;
            float mid_l = 0.5f * (drv_pl + xl);
            float mid_r = 0.5f * (drv_pr + xr);
            drv_pl = xl;
            drv_pr = xr;
            float yl = 0.5f * (drive_shaper(mid_l, drv_gain) + drive_shaper(xl, drv_gain)) * drv_auto;
            float yr = 0.5f * (drive_shaper(mid_r, drv_gain) + drive_shaper(xr, drv_gain)) * drv_auto;
            drv_lpl = pocki_flush_zero(drv_lpl + (yl - drv_lpl) * drv_lp_a);
            drv_lpr = pocki_flush_zero(drv_lpr + (yr - drv_lpr) * drv_lp_a);
            float w = drv_wet * drv_mix;
            xl += (drv_lpl - xl) * w;
            xr += (drv_lpr - xr) * w;
        }

        /* 2B. GRIT: CRUSH (bit-depth quantizer + fractional S&H sample-rate decimator) */
        if (do_crush) {
            crs_wet += (crs_tgt - crs_wet) * wet_step;
            crs_ph += crush_inc;
            if (crs_ph >= 1.0f) {
                crs_ph -= 1.0f;
                crs_hl = pocki_floorf(xl * crush_steps + 0.5f) * crush_inv_st;
                crs_hr = pocki_floorf(xr * crush_steps + 0.5f) * crush_inv_st;
            }
            float w = crs_wet * crush_mix;
            xl += (crs_hl - xl) * w;
            xr += (crs_hr - xr) * w;
        }

        /* 2C. GRIT: TAPE (warm asymmetric tape saturation + stereo wow/flutter + vintage age LP) */
        if (do_tape) {
            tap_wet += (tap_tgt - tap_wet) * wet_step;
            tap_lfo += tape_f_inc; if (tap_lfo >= 1.0f) tap_lfo -= 1.0f;
            tap_wow += tape_w_inc; if (tap_wow >= 1.0f) tap_wow -= 1.0f;
            float mod_l = 0.65f * pocki_sinf(tap_wow * POCKI_TWO_PI) + 0.35f * pocki_sinf(tap_lfo * POCKI_TWO_PI);
            float mod_r = 0.65f * pocki_sinf((tap_wow + 0.06f) * POCKI_TWO_PI) + 0.35f * pocki_cosf(tap_lfo * POCKI_TWO_PI);
            md->tape_l[tap_wp] = b->tape_on ? xl : 0.0f;
            md->tape_r[tap_wp] = b->tape_on ? xr : 0.0f;
            float dl = mod_read_frac(md->tape_l, tap_mask, tap_wp, tape_base + mod_l * tape_depth);
            float dr = mod_read_frac(md->tape_r, tap_mask, tap_wp, tape_base + mod_r * tape_depth);
            tap_wp = (tap_wp + 1u) & tap_mask;
            md->tape_clean_rem = POCKI_TAPE_MAX_SAMPLES;
            /* Warm tape magnetic saturation + DC block + age rolloff */
            float sl = pocki_tanhf((dl + 0.09f * dl * dl) * tape_drv) * tape_auto;
            float sr_ = pocki_tanhf((dr + 0.09f * dr * dr) * tape_drv) * tape_auto;
            float dcl = pocki_flush_zero(sl  - b->tape_dc_xl + 0.994f * b->tape_dc_yl);
            float dcr = pocki_flush_zero(sr_ - b->tape_dc_xr + 0.994f * b->tape_dc_yr);
            b->tape_dc_xl = sl;  b->tape_dc_yl = dcl;
            b->tape_dc_xr = sr_; b->tape_dc_yr = dcr;
            tap_lpl = pocki_flush_zero(tap_lpl + (dcl - tap_lpl) * tape_lp_c);
            tap_lpr = pocki_flush_zero(tap_lpr + (dcr - tap_lpr) * tape_lp_c);
            xl += (tap_lpl - xl) * tap_wet;
            xr += (tap_lpr - xr) * tap_wet;
        } else if (md->tape_clean_rem > 0u) {
            md->tape_l[tap_wp] = 0.0f;
            md->tape_r[tap_wp] = 0.0f;
            tap_wp = (tap_wp + 1u) & tap_mask;
            md->tape_clean_rem--;
        }

        /* 3. GRIT: PUNCH (stereo-linked feed-forward bus compressor + auto-makeup) */
        if (do_punch) {
            pch_wet += (pch_tgt - pch_wet) * wet_step;
            float det = pocki_maxf(pocki_fabsf(xl), pocki_fabsf(xr));
            float cc  = (det > comp_env) ? comp_atk_c : comp_rel_c;
            comp_env  = pocki_flush_zero(comp_env + (det - comp_env) * cc);
            float cg  = comp_makeup;
            if (comp_env > comp_thresh) {
                float ratio_in = comp_env / comp_thresh;
                float gr = pocki_exp2f(-pocki_log2f(ratio_in) * comp_slope);
                cg = gr * comp_makeup;
            }
            xl += (xl * cg - xl) * pch_wet;
            xr += (xr * cg - xr) * pch_wet;
        }

        /* 4A. MOD: CHORUS (quadrature +/-90 deg dual-tap stereo modulated delay) */
        if (do_chorus) {
            cho_wet += (cho_tgt - cho_wet) * wet_step;
            cho_ph += cho_inc;
            if (cho_ph >= 1.0f) cho_ph -= 1.0f;
            float lfo_l = pocki_sinf(cho_ph * POCKI_TWO_PI);
            float lfo_r = pocki_cosf(cho_ph * POCKI_TWO_PI);
            float dl = mod_read_frac(md->chorus_l, cho_mask, cho_wp, cho_base + lfo_l * cho_depth);
            float dr = mod_read_frac(md->chorus_r, cho_mask, cho_wp, cho_base + lfo_r * cho_depth);
            float feed_scale = b->chorus_on ? 1.0f : 0.0f;
            md->chorus_l[cho_wp] = pocki_flush_zero(xl * feed_scale + dr * cho_fb);
            md->chorus_r[cho_wp] = pocki_flush_zero(xr * feed_scale + dl * cho_fb);
            cho_wp = (cho_wp + 1u) & cho_mask;
            md->chorus_clean_rem = POCKI_CHORUS_MAX_SAMPLES;
            float w = cho_mix * cho_wet;
            xl = xl * (1.0f - w * 0.35f) + dl * w;
            xr = xr * (1.0f - w * 0.35f) + dr * w;
        } else if (md->chorus_clean_rem > 0u) {
            md->chorus_l[cho_wp] = 0.0f;
            md->chorus_r[cho_wp] = 0.0f;
            cho_wp = (cho_wp + 1u) & cho_mask;
            md->chorus_clean_rem--;
        }

        /* 4B. MOD: FLANGE (short 0.35-6 ms stereo jet comb delay with resonant feedback) */
        if (do_flange) {
            flg_wet += (flg_tgt - flg_wet) * wet_step;
            flg_ph += flg_inc;
            if (flg_ph >= 1.0f) flg_ph -= 1.0f;
            float s_l = 0.5f + 0.5f * pocki_sinf(flg_ph * POCKI_TWO_PI);
            float s_r = 0.5f + 0.5f * pocki_cosf(flg_ph * POCKI_TWO_PI);
            float dl = mod_read_frac(md->flange_l, flg_mask, flg_wp, flg_min + s_l * flg_span);
            float dr = mod_read_frac(md->flange_r, flg_mask, flg_wp, flg_min + s_r * flg_span);
            float feed_scale = b->flange_on ? 1.0f : 0.0f;
            md->flange_l[flg_wp] = pocki_flush_zero(pocki_clampf(xl * feed_scale + dl * flg_fb, -2.0f, 2.0f));
            md->flange_r[flg_wp] = pocki_flush_zero(pocki_clampf(xr * feed_scale + dr * flg_fb, -2.0f, 2.0f));
            flg_wp = (flg_wp + 1u) & flg_mask;
            md->flange_clean_rem = POCKI_FLANGE_MAX_SAMPLES;
            float w = flg_mix * flg_wet;
            xl = xl * (1.0f - w * 0.30f) + dl * w;
            xr = xr * (1.0f - w * 0.30f) + dr * w;
        } else if (md->flange_clean_rem > 0u) {
            md->flange_l[flg_wp] = 0.0f;
            md->flange_r[flg_wp] = 0.0f;
            flg_wp = (flg_wp + 1u) & flg_mask;
            md->flange_clean_rem--;
        }

        /* 4C. MOD: PHASER (4-stage stereo allpass notch sweep with resonant feedback) */
        if (do_phaser) {
            phs_wet += (phs_tgt - phs_wet) * wet_step;
            phs_ph += phs_inc;
            if (phs_ph >= 1.0f) phs_ph -= 1.0f;
            float lfo_l = 0.5f + 0.5f * pocki_sinf(phs_ph * POCKI_TWO_PI);
            float lfo_r = 0.5f + 0.5f * pocki_cosf(phs_ph * POCKI_TWO_PI);
            float f_l = 220.0f * pocki_exp2f(lfo_l * 4.2f * phs_depth);
            float f_r = 220.0f * pocki_exp2f(lfo_r * 4.2f * phs_depth);
            float w_l = pocki_clampf(POCKI_PI * f_l * dt, 0.005f, 0.9f);
            float w_r = pocki_clampf(POCKI_PI * f_r * dt, 0.005f, 0.9f);
            float a_l = (1.0f - w_l) / (1.0f + w_l);
            float a_r = (1.0f - w_r) / (1.0f + w_r);

            float yl = pocki_clampf(xl + phs_fbl * phs_fb, -2.0f, 2.0f);
            float yr = pocki_clampf(xr + phs_fbr * phs_fb, -2.0f, 2.0f);
            yl = ap1_step(yl, a_l, &b->phaser_ap_l[0]);
            yl = ap1_step(yl, a_l, &b->phaser_ap_l[1]);
            yl = ap1_step(yl, a_l, &b->phaser_ap_l[2]);
            yl = ap1_step(yl, a_l, &b->phaser_ap_l[3]);
            yr = ap1_step(yr, a_r, &b->phaser_ap_r[0]);
            yr = ap1_step(yr, a_r, &b->phaser_ap_r[1]);
            yr = ap1_step(yr, a_r, &b->phaser_ap_r[2]);
            yr = ap1_step(yr, a_r, &b->phaser_ap_r[3]);
            phs_fbl = pocki_flush_zero(yl);
            phs_fbr = pocki_flush_zero(yr);
            float w = 0.55f * phs_wet;
            xl = xl * (1.0f - 0.35f * w) + yl * w;
            xr = xr * (1.0f - 0.35f * w) + yr * w;
        }

        /* 4D. MOD: RING (60-900 Hz stereo sine ring modulator + warm post-LP) */
        if (do_ring) {
            rng_wet += (rng_tgt - rng_wet) * wet_step;
            rng_ph += rng_inc;
            if (rng_ph >= 1.0f) rng_ph -= 1.0f;
            float car_l = pocki_sinf(rng_ph * POCKI_TWO_PI);
            float car_r = pocki_sinf((rng_ph + 0.07f) * POCKI_TWO_PI);
            float rl = xl * car_l * 1.25f;
            float rr = xr * car_r * 1.25f;
            rng_lpl = pocki_flush_zero(rng_lpl + (rl - rng_lpl) * rng_lp_c);
            rng_lpr = pocki_flush_zero(rng_lpr + (rr - rng_lpr) * rng_lp_c);
            float w = rng_mix * rng_wet;
            xl += (rng_lpl - xl) * w;
            xr += (rng_lpr - xr) * w;
        }

        /* 4E. MOD: TREM (stereo tremolo & quadrature auto-pan) */
        if (do_trem) {
            trm_wet += (trm_tgt - trm_wet) * wet_step;
            trm_ph += trm_inc;
            if (trm_ph >= 1.0f) trm_ph -= 1.0f;
            float s_l = 0.5f + 0.5f * pocki_sinf(trm_ph * POCKI_TWO_PI);
            float s_r = 0.5f + 0.5f * pocki_sinf((trm_ph + 0.5f * trm_pan) * POCKI_TWO_PI);
            float g_l = 1.0f - trm_depth * trm_wet * (1.0f - s_l);
            float g_r = 1.0f - trm_depth * trm_wet * (1.0f - s_r);
            xl *= g_l;
            xr *= g_r;
        }

        /* 4F. MOD: GATE (BPM-synced 16-step rhythmic trance gate with smooth edges) */
        if (do_gate) {
            gat_wet += (gat_tgt - gat_wet) * wet_step;
            uint32_t bar_step;
            if (eng->playing) {
                /* Transport-locked: beat in the bar (from the host, plus any
                 * beat passed inside this span) + the 1/16 inside the beat */
                uint32_t beat_i = (eng->bar_beat + beat_wraps) & 3u;
                uint32_t sub    = (uint32_t)(beat_age * inv_beat_sec * 4.0f);
                if (sub > 3u) sub = 3u;
                bar_step = (beat_i * 4u + sub) & 15u;
            } else {
                /* Stopped: free-run from the engine clock */
                bar_step = (uint32_t)(((uint64_t)(eng->sample_pos + n) * 4u) /
                           (uint64_t)pocki_maxf(beat_sec * sr, 1.0f)) & 15u;
            }
            float step_open = ((gate_mask >> bar_step) & 1u) ? 1.0f : 0.0f;
            float tgt_g = 1.0f - gate_depth * (1.0f - step_open);
            gat_env += (tgt_g - gat_env) * gate_smooth_c;
            float g_eff = 1.0f + (gat_env - 1.0f) * gat_wet;
            xl *= g_eff;
            xr *= g_eff;
        }

        /* 5. SPACE: ECHO (BPM-synced stereo ping-pong delay, LP+HP damped feedback) */
        if (do_echo) {
            ech_wet += (ech_tgt - ech_wet) * wet_step;
            ech_dl += (echo_tgt_l - ech_dl) * 0.002f;
            ech_dr += (echo_tgt_r - ech_dr) * 0.002f;
            float dl = echo_read_frac(ec->l, ech_wp, ech_dl);
            float dr = echo_read_frac(ec->r, ech_wp, ech_dr);
            elp_l = pocki_flush_zero(elp_l + (dl - elp_l) * 0.44f);
            elp_r = pocki_flush_zero(elp_r + (dr - elp_r) * 0.44f);
            float hl = pocki_flush_zero(elp_l - ehp_xl + 0.988f * ehp_yl);
            float hr = pocki_flush_zero(elp_r - ehp_xr + 0.988f * ehp_yr);
            ehp_xl = elp_l; ehp_yl = hl;
            ehp_xr = elp_r; ehp_yr = hr;

            float feed_scale = b->echo_on ? 1.0f : 0.0f;
            ec->l[ech_wp] = pocki_flush_zero(xl * feed_scale + hr * echo_fb);
            ec->r[ech_wp] = pocki_flush_zero(xr * feed_scale + hl * echo_fb);
            if (++ech_wp >= POCKI_ECHO_MAX_SAMPLES) ech_wp = 0u;
            ec->clean_rem = POCKI_ECHO_MAX_SAMPLES;
            float w = echo_wt * ech_wet;
            xl += dl * w;
            xr += dr * w;
        } else if (ec->clean_rem > 0u) {
            ec->l[ech_wp] = 0.0f;
            ec->r[ech_wp] = 0.0f;
            if (++ech_wp >= POCKI_ECHO_MAX_SAMPLES) ech_wp = 0u;
            ec->clean_rem--;
        }

        /* 6. Audio-rate Sidechain PUMP + smooth volume, mute & constant-power pan */
        kick_age += dt;
        beat_age += dt;
        if (beat_age >= beat_sec) { beat_age -= beat_sec; beat_wraps++; }
        float pump_tgt = 1.0f;
        if (p_lvl != 0u) {
            float age = pump_fallback ? beat_age : kick_age;
            float x   = pocki_clampf(age * p_inv_rec, 0.0f, 1.0f);
            pump_tgt  = 1.0f - p_depth * (1.0f - x) * (1.0f - x);
        }
        float pc = (pump_tgt < pump_cur) ? p_atk_c : p_rel_c;
        pump_cur += (pump_tgt - pump_cur) * pc;

        float g = vol_now * mute_gain * pump_cur;
        xl *= g * pan_l;
        xr *= g * pan_r;

        /* Self-heal: never let any non-finite FX output poison mix or reverb */
        if (!pocki_isfinite(xl) || !pocki_isfinite(xr)) {
            pocki_fx_track_reset_one(eng, t);
            atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
            return;
        }

        /* 7. SPACE & SHIMMER sends (post-fader, post-pan, post-pump) */
        if (do_space) {
            spc_wet += (spc_tgt - spc_wet) * wet_step;
            float s = sp_send * spc_wet;
            rev_l[n] += xl * s;
            rev_r[n] += xr * s;
        }
        if (do_shimmer) {
            shm_wet += (shm_tgt - shm_wet) * wet_step;
            float s = shm_send * shm_wet;
            shim_l[n] += xl * s;
            shim_r[n] += xr * s;
        }

        float p = pocki_maxf(pocki_fabsf(xl), pocki_fabsf(xr));
        sq += 0.5f * (xl * xl + xr * xr);
        if (p > pk) pk = p;

        mix_l[n] += xl;
        mix_r[n] += xr;
    }

    /* Commit state back to engine structs */
    b->vol_now      = vol_now;
    b->mute_gain    = mute_gain;
    b->pan_l        = pan_l;
    b->pan_r        = pan_r;
    b->kick_age     = kick_age;
    b->pump_cur     = pump_cur;
    b->tone_wet     = pocki_flush_zero(tone_wet);
    b->hpf_wet      = pocki_flush_zero(hpf_wet);
    b->radio_wet    = pocki_flush_zero(rad_wet);
    b->drive_wet    = pocki_flush_zero(drv_wet);
    b->punch_wet    = pocki_flush_zero(pch_wet);
    b->crush_wet    = pocki_flush_zero(crs_wet);
    b->tape_wet     = pocki_flush_zero(tap_wet);
    b->chorus_wet   = pocki_flush_zero(cho_wet);
    b->flange_wet   = pocki_flush_zero(flg_wet);
    b->phaser_wet   = pocki_flush_zero(phs_wet);
    b->ring_wet     = pocki_flush_zero(rng_wet);
    b->trem_wet     = pocki_flush_zero(trm_wet);
    b->gate_wet     = pocki_flush_zero(gat_wet);
    b->echo_wet     = pocki_flush_zero(ech_wet);
    b->space_wet    = pocki_flush_zero(spc_wet);
    b->shimmer_wet  = pocki_flush_zero(shm_wet);
    b->drive_prev_l = pocki_flush_zero(drv_pl);
    b->drive_prev_r = pocki_flush_zero(drv_pr);
    b->drive_lp_l   = pocki_flush_zero(drv_lpl);
    b->drive_lp_r   = pocki_flush_zero(drv_lpr);
    b->comp_env     = pocki_flush_zero(comp_env);
    b->crush_phase  = crs_ph;
    b->crush_hold_l = pocki_flush_zero(crs_hl);
    b->crush_hold_r = pocki_flush_zero(crs_hr);
    b->tape_lfo     = tap_lfo;
    b->tape_wow     = tap_wow;
    b->tape_lp_l    = pocki_flush_zero(tap_lpl);
    b->tape_lp_r    = pocki_flush_zero(tap_lpr);
    b->chorus_phase = cho_ph;
    b->flange_phase = flg_ph;
    b->phaser_phase = phs_ph;
    b->phaser_fb_l  = pocki_flush_zero(phs_fbl);
    b->phaser_fb_r  = pocki_flush_zero(phs_fbr);
    b->ring_phase   = rng_ph;
    b->ring_lp_l    = pocki_flush_zero(rng_lpl);
    b->ring_lp_r    = pocki_flush_zero(rng_lpr);
    b->trem_phase   = trm_ph;
    b->gate_env     = gat_env;
    md->chorus_pos  = cho_wp;
    md->flange_pos  = flg_wp;
    md->tape_pos    = tap_wp;
    ec->pos         = ech_wp;
    ec->lp_l        = elp_l;
    ec->lp_r        = elp_r;
    ec->hp_xl       = ehp_xl; ec->hp_yl = ehp_yl;
    ec->hp_xr       = ehp_xr; ec->hp_yr = ehp_yr;
    ec->delay_l_cur = ech_dl;
    ec->delay_r_cur = ech_dr;

    float rms = pocki_sqrtf(sq * inv_n);
    b->rms_env  = pocki_flush_zero(pocki_maxf(rms, b->rms_env * fall));
    b->peak_env = pocki_flush_zero(pocki_maxf(pk,  b->peak_env * fall));

    const int wipe_pending_end =
        (!do_chorus && md->chorus_clean_rem > 0u) ||
        (!do_flange && md->flange_clean_rem > 0u) ||
        (!do_tape   && md->tape_clean_rem   > 0u) ||
        (!do_echo   && ec->clean_rem        > 0u);

    if (!in_active && pk == 0.0f && !wipe_pending_end) {
        uint32_t max_tail = do_echo ? (POCKI_ECHO_MAX_SAMPLES + 256u)
                          : ((do_chorus || do_flange || do_tape) ? (uint32_t)(sr * 0.15f)
                                                                 : (uint32_t)(sr * 0.05f));
        b->idle_samples += frames;
        if (b->idle_samples >= max_tail) {
            b->is_idle = 1u;
            md->chorus_clean_rem = 0u;
            md->flange_clean_rem = 0u;
            md->tape_clean_rem   = 0u;
            ec->clean_rem        = 0u;
        }
    } else if (pk > 0.0f) {
        b->idle_samples = 0u;
    }
}
