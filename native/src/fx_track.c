/*
 * native/src/fx_track.c — Per-Track 10-FX Rack, Stereo Pan & Audio-Rate Pump (Phase N4)
 *
 * Implements all 10 swappable per-track effects (4 slots X/Y/A/B per track):
 *   FILTER:  tone (12 dB resonant SVF LP), hpf (12 dB resonant SVF HP),
 *            radio (BP SVF + asymmetric lo-fi grit)
 *   GRIT:    drive (2x oversampled asymmetric tanh + tilt tone + auto-gain),
 *            punch (stereo feed-forward bus compressor + auto-makeup)
 *   MOD:     chorus (quadrature +/-90 deg stereo modulated delay),
 *            flange (short 0.3-6 ms stereo jet comb delay with feedback),
 *            ring (60-900 Hz stereo sine ring modulator + warm post-LP)
 *   SPACE:   echo (BPM-synced stereo ping-pong delay, LP+HP damped feedback),
 *            space (post-fader stereo send to shared hall reverb in bus_master.c)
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
    /* Subtle even-harmonic asymmetry for tube/tape warmth, DC-centered around 0 */
    float a = d + 0.08f * d * pocki_fabsf(d);
    return pocki_tanhf(a);
}

void pocki_fx_track_refresh(PockiEngine *eng, PockiTrackBus *b) {
    b->filter_mode = 0u; b->filter_amt = 0.0f;
    b->drive_on    = 0u; b->drive_amt  = 0.0f;
    b->punch_on    = 0u; b->punch_amt  = 0.0f;
    b->chorus_on   = 0u; b->chorus_amt = 0.0f;
    b->flange_on   = 0u; b->flange_amt = 0.0f;
    b->ring_on     = 0u; b->ring_amt   = 0.0f;
    b->echo_on     = 0u; b->echo_amt   = 0.0f;
    b->space_on    = 0u; b->space_amt  = 0.0f;

    for (int s = 0; s < 4; s++) {
        if (!b->fx_on[s]) continue;
        uint8_t id = b->fx_id[s];
        float amt  = pocki_clampf(b->fx_amt[s], 0.0f, 1.0f);
        switch (id) {
        case POCKI_FX_TONE:
        case POCKI_FX_HPF:
        case POCKI_FX_RADIO:
            b->filter_mode      = id;
            b->last_filter_mode = id;
            b->filter_amt       = amt;
            break;
        case POCKI_FX_DRIVE:  b->drive_on  = 1u; b->drive_amt  = amt; break;
        case POCKI_FX_PUNCH:  b->punch_on  = 1u; b->punch_amt  = amt; break;
        case POCKI_FX_CHORUS: b->chorus_on = 1u; b->chorus_amt = amt; break;
        case POCKI_FX_FLANGE: b->flange_on = 1u; b->flange_amt = amt; break;
        case POCKI_FX_RING:   b->ring_on   = 1u; b->ring_amt   = amt; break;
        case POCKI_FX_ECHO:   b->echo_on   = 1u; b->echo_amt   = amt; break;
        case POCKI_FX_SPACE:  b->space_on  = 1u; b->space_amt  = amt; break;
        default: break;
        }
    }

    const float sr = eng->sample_rate;
    if (b->filter_mode == POCKI_FX_TONE) {
        /* 18 kHz -> 200 Hz log sweep + musical resonance */
        float fc = 18000.0f * pocki_exp2f(-b->filter_amt * 6.49f);
        float q  = 0.85f + b->filter_amt * 1.15f;
        pocki_svf_set(&b->svf_l, fc, q, sr);
        pocki_svf_set(&b->svf_r, fc, q, sr);
    } else if (b->filter_mode == POCKI_FX_HPF) {
        /* 30 Hz -> 4 kHz log sweep + tight low-end bump */
        float fc = 30.0f * pocki_exp2f(b->filter_amt * 7.06f);
        float q  = 0.85f + b->filter_amt * 0.65f;
        pocki_svf_set(&b->svf_l, fc, q, sr);
        pocki_svf_set(&b->svf_r, fc, q, sr);
    } else if (b->filter_mode == POCKI_FX_RADIO) {
        /* 350 Hz -> 2.8 kHz resonant band-pass megaphone */
        float fc = 350.0f * pocki_exp2f(b->filter_amt * 3.0f);
        float q  = 1.80f + b->filter_amt * 1.40f;
        pocki_svf_set(&b->svf_l, fc, q, sr);
        pocki_svf_set(&b->svf_r, fc, q, sr);
    }
    b->is_idle = 0u;
    b->idle_samples = 0u;
}

void pocki_fx_track_reset_one(PockiEngine *eng, int t) {
    if (t < 0 || t >= POCKI_NUM_TRACKS) return;
    pocki_memzero(&eng->mod[t], sizeof(eng->mod[t]));
    pocki_memzero(&eng->echo[t], sizeof(eng->echo[t]));
    PockiTrackBus *b = &eng->tracks[t];
    b->svf_l.ic1eq = b->svf_l.ic2eq = 0.0f;
    b->svf_r.ic1eq = b->svf_r.ic2eq = 0.0f;
    b->radio_dc_xl = b->radio_dc_yl = 0.0f;
    b->radio_dc_xr = b->radio_dc_yr = 0.0f;
    b->drive_prev_l = b->drive_prev_r = 0.0f;
    b->drive_lp_l   = b->drive_lp_r   = 0.0f;
    b->comp_env     = 0.0f;
    b->ring_lp_l    = b->ring_lp_r    = 0.0f;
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
                            uint32_t frames, float sr, float dt,
                            float beat_sec, int pump_fallback) {
    PockiTrackBus  *b  = &eng->tracks[t];
    PockiTrackMod  *md = &eng->mod[t];
    PockiTrackEcho *ec = &eng->echo[t];

    const float span_dt = (float)frames * dt;
    const float inv_n   = 1.0f / (float)frames;
    const float fall    = pocki_maxf(0.0f, 1.0f - span_dt * 6.0f);

    /* Detect active or non-finite track input before entering per-sample FX */
    int in_active = 0;
    for (uint32_t n = 0; n < frames; n++) {
        float l = in_l[n], r = in_r[n];
        if (!pocki_isfinite(l) || !pocki_isfinite(r)) {
            pocki_fx_track_reset_one(eng, t);
            atomic_fetch_add_explicit(&eng->nan_resets, 1u, memory_order_relaxed);
            return;
        }
        if (l != 0.0f || r != 0.0f) in_active = 1;
    }

    const int wipe_pending_top =
        (!(b->chorus_on || b->chorus_wet > 1e-4f) && md->chorus_clean_rem > 0u) ||
        (!(b->flange_on || b->flange_wet > 1e-4f) && md->flange_clean_rem > 0u) ||
        (!(b->echo_on   || b->echo_wet   > 1e-4f) && ec->clean_rem        > 0u);

    if (in_active) {
        b->idle_samples = 0u;
        b->is_idle = 0u;
    } else if (b->is_idle && !wipe_pending_top) {
        /* Fast idle gate: input is 0 and all FX/delay/filter tails have flushed to 0 */
        b->vol_now    = b->vol_target;
        b->mute_gain  = b->muted ? 0.0f : 1.0f;
        b->pan_l      = b->pan_l_target;
        b->pan_r      = b->pan_r_target;
        b->filter_wet = (b->filter_mode != 0u) ? 1.0f : 0.0f;
        b->drive_wet  = b->drive_on  ? 1.0f : 0.0f;
        b->punch_wet  = b->punch_on  ? 1.0f : 0.0f;
        b->chorus_wet = b->chorus_on ? 1.0f : 0.0f;
        b->flange_wet = b->flange_on ? 1.0f : 0.0f;
        b->ring_wet   = b->ring_on   ? 1.0f : 0.0f;
        b->echo_wet   = b->echo_on   ? 1.0f : 0.0f;
        b->space_wet  = b->space_on  ? 1.0f : 0.0f;
        b->kick_age  += span_dt;
        if (b->pump_level >= 2u && b->pump_level <= 4u && (pump_fallback || b->kick_age < 0.5f || b->pump_cur < 0.999f)) {
            static const float p_depths[5] = { 0.0f, 0.0f, 0.35f, 0.60f, 0.85f };
            static const float p_recovs[5] = { 1.0f, 1.0f, 0.16f, 0.24f, 0.32f };
            float rec = pump_fallback ? pocki_minf(p_recovs[b->pump_level], beat_sec * 0.9f) : p_recovs[b->pump_level];
            float age = pump_fallback ? (eng->beat_phase * beat_sec) : b->kick_age;
            float x   = pocki_clampf(age / pocki_maxf(rec, 0.001f), 0.0f, 1.0f);
            b->pump_cur = 1.0f - p_depths[b->pump_level] * (1.0f - x) * (1.0f - x);
        } else {
            b->pump_cur = 1.0f;
        }
        if (b->rms_env  > 0.0f) b->rms_env  = pocki_flush_zero(b->rms_env  * fall);
        if (b->peak_env > 0.0f) b->peak_env = pocki_flush_zero(b->peak_env * fall);
        return;
    }

    const float wet_step = pocki_minf(1.0f, dt * 160.0f); /* ~6 ms click-free bypass ramp */

    /* Active bypass targets */
    const float filt_tgt = (b->filter_mode != 0u) ? 1.0f : 0.0f;
    const float drv_tgt  = b->drive_on  ? 1.0f : 0.0f;
    const float pch_tgt  = b->punch_on  ? 1.0f : 0.0f;
    const float cho_tgt  = b->chorus_on ? 1.0f : 0.0f;
    const float flg_tgt  = b->flange_on ? 1.0f : 0.0f;
    const float rng_tgt  = b->ring_on   ? 1.0f : 0.0f;
    const float ech_tgt  = b->echo_on   ? 1.0f : 0.0f;
    const float spc_tgt  = b->space_on  ? 1.0f : 0.0f;

    const int do_filter = (b->filter_mode != 0u || b->filter_wet > 1e-4f);
    const int do_drive  = (b->drive_on  || b->drive_wet  > 1e-4f);
    const int do_punch  = (b->punch_on  || b->punch_wet  > 1e-4f);
    const int do_chorus = (b->chorus_on || b->chorus_wet > 1e-4f);
    const int do_flange = (b->flange_on || b->flange_wet > 1e-4f);
    const int do_ring   = (b->ring_on   || b->ring_wet   > 1e-4f);
    const int do_echo   = (b->echo_on   || b->echo_wet   > 1e-4f);
    const int do_space  = (b->space_on  || b->space_wet  > 1e-4f);

    /* Precompute FX parameters for this <=64-sample span */
    const uint8_t fmode      = (b->filter_mode != 0u) ? b->filter_mode : b->last_filter_mode;
    const float   radio_drv  = 1.45f + b->filter_amt * 1.55f;
    const float   drv_gain   = 1.25f + b->drive_amt * 6.25f;
    const float   drv_auto   = 1.0f / (1.0f + b->drive_amt * 0.42f);
    const float   drv_lp_a   = 0.72f - b->drive_amt * 0.34f; /* warmer tilt as drive rises */

    /* PUNCH feed-forward stereo compressor parameters */
    const float comp_thresh  = 0.55f - b->punch_amt * 0.41f; /* 0.55 -> 0.14 */
    const float comp_slope   = 1.0f - 1.0f / (2.5f + b->punch_amt * 5.5f); /* 2.5:1 -> 8:1 */
    const float comp_makeup  = 1.0f + b->punch_amt * 0.52f;
    const float comp_atk_c   = 1.0f - pocki_expf(-dt / 0.0035f); /* 3.5 ms attack */
    const float comp_rel_c   = 1.0f - pocki_expf(-dt / (0.065f + b->punch_amt * 0.060f));

    /* CHORUS parameters (quadrature +/-90 deg stereo modulated delay) */
    const float cho_inc      = (0.55f + b->chorus_amt * 1.65f) * dt;
    const float cho_max_d    = (float)(POCKI_CHORUS_MAX_SAMPLES - 3u);
    const float cho_depth    = pocki_minf((0.0022f + b->chorus_amt * 0.0048f) * sr, cho_max_d * 0.35f);
    const float cho_base     = pocki_clampf(0.0135f * sr, cho_depth + 2.0f, cho_max_d - cho_depth);
    const float cho_fb       = 0.14f + b->chorus_amt * 0.20f;
    const float cho_mix      = 0.28f + b->chorus_amt * 0.44f;

    /* FLANGE parameters (0.35..6.0 ms stereo jet comb sweep) */
    const float flg_inc      = (0.18f + b->flange_amt * 0.92f) * dt;
    const float flg_max_d    = (float)(POCKI_FLANGE_MAX_SAMPLES - 3u);
    const float flg_min      = pocki_clampf(0.00035f * sr, 2.0f, flg_max_d * 0.20f);
    const float flg_span     = pocki_minf((0.0018f + b->flange_amt * 0.0038f) * sr, flg_max_d - flg_min);
    const float flg_fb       = 0.25f + b->flange_amt * 0.50f;
    const float flg_mix      = 0.40f + b->flange_amt * 0.34f;

    /* RING modulator parameters (60..900 Hz log sweep + post-LP) */
    const float rng_hz       = 60.0f * pocki_exp2f(b->ring_amt * 3.91f);
    const float rng_inc      = pocki_clampf(rng_hz * dt, 0.0001f, 0.45f);
    const float rng_mix      = 0.35f + b->ring_amt * 0.65f;
    const float rng_lp_c     = 1.0f - pocki_expf(-POCKI_TWO_PI * (4200.0f - b->ring_amt * 1600.0f) * dt);

    /* ECHO tempo-synced stereo ping-pong delay (dotted 1/8 L, 1/8 R = 3:2) */
    float echo_tgt_l = pocki_clampf(0.75f * beat_sec * sr, 64.0f,
                                    (float)(POCKI_ECHO_MAX_SAMPLES - 4u));
    float echo_tgt_r = pocki_maxf(48.0f, echo_tgt_l * (2.0f / 3.0f));
    const float echo_fb = 0.24f + b->echo_amt * 0.48f;
    const float echo_wt = 0.22f + b->echo_amt * 0.48f;
    if (ec->delay_l_cur < 32.0f) {
        ec->delay_l_cur = echo_tgt_l;
        ec->delay_r_cur = echo_tgt_r;
    }

    /* SPACE hall reverb send level */
    const float sp_send = 0.18f + b->space_amt * 0.58f;

    /* Audio-rate sidechain PUMP parameters */
    static const float pump_depths[5] = { 0.0f, 0.0f, 0.35f, 0.60f, 0.85f };
    static const float pump_recovs[5] = { 1.0f, 1.0f, 0.16f, 0.24f, 0.32f };
    const uint8_t p_lvl   = (b->pump_level >= 2u && b->pump_level <= 4u) ? b->pump_level : 0u;
    const float   p_depth = pump_depths[p_lvl];
    const float   p_rec   = (p_lvl && pump_fallback)
        ? pocki_minf(pump_recovs[p_lvl], beat_sec * 0.9f)
        : pump_recovs[p_lvl];
    const float   p_inv_rec = (p_rec > 0.001f) ? (1.0f / p_rec) : 1.0f;
    const float   p_atk_c   = 1.0f - pocki_expf(-dt / 0.0010f); /* 1.0 ms tight click-free duck attack */
    const float   p_rel_c   = 1.0f - pocki_expf(-dt / 0.0060f);

    /* Pull hot state into registers */
    float vol_now    = b->vol_now;
    float mute_gain  = b->mute_gain;
    float pan_l      = b->pan_l;
    float pan_r      = b->pan_r;
    float kick_age   = b->kick_age;
    float pump_cur   = b->pump_cur;
    float beat_age   = eng->beat_phase * beat_sec;

    float filt_wet   = b->filter_wet;
    float drv_wet    = b->drive_wet;
    float pch_wet    = b->punch_wet;
    float cho_wet    = b->chorus_wet;
    float flg_wet    = b->flange_wet;
    float rng_wet    = b->ring_wet;
    float ech_wet    = b->echo_wet;
    float spc_wet    = b->space_wet;

    float drv_pl     = b->drive_prev_l, drv_pr = b->drive_prev_r;
    float drv_lpl    = b->drive_lp_l,   drv_lpr = b->drive_lp_r;
    float comp_env   = b->comp_env;
    float cho_ph     = b->chorus_phase;
    float flg_ph     = b->flange_phase;
    float rng_ph     = b->ring_phase;
    float rng_lpl    = b->ring_lp_l,    rng_lpr = b->ring_lp_r;
    uint32_t cho_wp  = md->chorus_pos;
    uint32_t flg_wp  = md->flange_pos;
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

    float sq = 0.0f, pk = 0.0f;

    for (uint32_t n = 0; n < frames; n++) {
        vol_now   += (vol_t  - vol_now)   * 0.004f;
        mute_gain += (mute_t - mute_gain) * 0.005f;
        pan_l     += (pan_lt - pan_l)     * 0.005f;
        pan_r     += (pan_rt - pan_r)     * 0.005f;

        float xl = in_l[n];
        float xr = in_r[n];

        /* 1. FILTER: TONE (LP) / HPF / RADIO (BP + asymmetric megaphone grit) */
        if (do_filter) {
            filt_wet += (filt_tgt - filt_wet) * wet_step;
            float fl = xl, fr = xr;
            if (fmode == POCKI_FX_TONE) {
                pocki_svf_step(&b->svf_l, xl, &fl, NULL, NULL);
                pocki_svf_step(&b->svf_r, xr, &fr, NULL, NULL);
            } else if (fmode == POCKI_FX_HPF) {
                pocki_svf_step(&b->svf_l, xl, NULL, NULL, &fl);
                pocki_svf_step(&b->svf_r, xr, NULL, NULL, &fr);
            } else if (fmode == POCKI_FX_RADIO) {
                float bpl, bpr;
                pocki_svf_step(&b->svf_l, xl, NULL, &bpl, NULL);
                pocki_svf_step(&b->svf_r, xr, NULL, &bpr, NULL);
                /* Asymmetric telephone saturation + DC blocker */
                float gl = pocki_tanhf((bpl + 0.14f * bpl * bpl) * radio_drv);
                float gr = pocki_tanhf((bpr + 0.14f * bpr * bpr) * radio_drv);
                fl = pocki_flush_zero(gl - b->radio_dc_xl + 0.992f * b->radio_dc_yl);
                fr = pocki_flush_zero(gr - b->radio_dc_xr + 0.992f * b->radio_dc_yr);
                b->radio_dc_xl = gl; b->radio_dc_yl = fl;
                b->radio_dc_xr = gr; b->radio_dc_yr = fr;
            }
            xl += (fl - xl) * filt_wet;
            xr += (fr - xr) * filt_wet;
        }

        /* 2. GRIT: DRIVE (2x oversampled asymmetric soft-clip + tilt LP + auto-gain) */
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
            xl += (drv_lpl - xl) * drv_wet;
            xr += (drv_lpr - xr) * drv_wet;
        }

        /* 3. GRIT: PUNCH (stereo-linked feed-forward bus compressor + auto-makeup) */
        if (do_punch) {
            pch_wet += (pch_tgt - pch_wet) * wet_step;
            float det = pocki_maxf(pocki_fabsf(xl), pocki_fabsf(xr));
            float cc  = (det > comp_env) ? comp_atk_c : comp_rel_c;
            comp_env  = pocki_flush_zero(comp_env + (det - comp_env) * cc);
            float cg  = comp_makeup;
            if (comp_env > comp_thresh) {
                /* Smooth soft-knee gain reduction: (thresh / env)^slope */
                float ratio_in = comp_env / comp_thresh;
                float gr = pocki_exp2f(-pocki_log2f(ratio_in) * comp_slope);
                cg = gr * comp_makeup;
            }
            float pl = xl * cg;
            float pr = xr * cg;
            xl += (pl - xl) * pch_wet;
            xr += (pr - xr) * pch_wet;
        }

        /* 4. MOD: CHORUS (quadrature +/-90 deg dual-tap stereo modulated delay) */
        if (do_chorus) {
            cho_wet += (cho_tgt - cho_wet) * wet_step;
            cho_ph += cho_inc;
            if (cho_ph >= 1.0f) cho_ph -= 1.0f;
            float lfo_l = pocki_sinf(cho_ph * POCKI_TWO_PI);
            float lfo_r = pocki_cosf(cho_ph * POCKI_TWO_PI); /* exact +90 deg quadrature */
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

        /* 5. MOD: FLANGE (short 0.35-6 ms stereo jet comb delay with resonant feedback) */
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

        /* 6. MOD: RING (60-900 Hz stereo sine ring modulator + warm post-LP) */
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

        /* 7. SPACE: ECHO (BPM-synced stereo ping-pong delay, LP+HP damped feedback) */
        if (do_echo) {
            ech_wet += (ech_tgt - ech_wet) * wet_step;
            ech_dl += (echo_tgt_l - ech_dl) * 0.002f;
            ech_dr += (echo_tgt_r - ech_dr) * 0.002f;
            float dl = echo_read_frac(ec->l, ech_wp, ech_dl);
            float dr = echo_read_frac(ec->r, ech_wp, ech_dr);
            /* Warm tape LP damping + subtle 80 Hz HPF to keep ping-pong tails clean */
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
            /* Amortized O(1) wipe while bypassed so re-enabling echo starts spotless */
            ec->l[ech_wp] = 0.0f;
            ec->r[ech_wp] = 0.0f;
            if (++ech_wp >= POCKI_ECHO_MAX_SAMPLES) ech_wp = 0u;
            ec->clean_rem--;
        }

        /* 8. Audio-rate Sidechain PUMP + smooth volume, mute & constant-power pan */
        kick_age += dt;
        beat_age += dt;
        if (beat_age >= beat_sec) beat_age -= beat_sec;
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

        /* 9. SPACE: Shared stereo hall reverb send (post-fader, post-pan, post-pump) */
        if (do_space) {
            spc_wet += (spc_tgt - spc_wet) * wet_step;
            float s = sp_send * spc_wet;
            rev_l[n] += xl * s;
            rev_r[n] += xr * s;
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
    b->filter_wet   = pocki_flush_zero(filt_wet);
    b->drive_wet    = pocki_flush_zero(drv_wet);
    b->punch_wet    = pocki_flush_zero(pch_wet);
    b->chorus_wet   = pocki_flush_zero(cho_wet);
    b->flange_wet   = pocki_flush_zero(flg_wet);
    b->ring_wet     = pocki_flush_zero(rng_wet);
    b->echo_wet     = pocki_flush_zero(ech_wet);
    b->space_wet    = pocki_flush_zero(spc_wet);
    b->drive_prev_l = pocki_flush_zero(drv_pl);
    b->drive_prev_r = pocki_flush_zero(drv_pr);
    b->drive_lp_l   = pocki_flush_zero(drv_lpl);
    b->drive_lp_r   = pocki_flush_zero(drv_lpr);
    b->comp_env     = pocki_flush_zero(comp_env);
    b->chorus_phase = cho_ph;
    b->flange_phase = flg_ph;
    b->ring_phase   = rng_ph;
    b->ring_lp_l    = pocki_flush_zero(rng_lpl);
    b->ring_lp_r    = pocki_flush_zero(rng_lpr);
    md->chorus_pos  = cho_wp;
    md->flange_pos  = flg_wp;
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
        (!do_echo   && ec->clean_rem        > 0u);

    if (!in_active && pk == 0.0f && !wipe_pending_end) {
        uint32_t max_tail = do_echo ? (POCKI_ECHO_MAX_SAMPLES + 256u)
                          : ((do_chorus || do_flange) ? (uint32_t)(sr * 0.15f)
                                                      : (uint32_t)(sr * 0.05f));
        b->idle_samples += frames;
        if (b->idle_samples >= max_tail) {
            b->is_idle = 1u;
            md->chorus_clean_rem = 0u;
            md->flange_clean_rem = 0u;
            ec->clean_rem        = 0u;
        }
    } else if (pk > 0.0f) {
        b->idle_samples = 0u;
    }
}
