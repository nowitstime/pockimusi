/*
 * native/src/voice_sub.c — Real-Time Subtractive PolyBLEP Synth Voice (Phase N2)
 *
 * Implements the Phase N2 vertical slice & core subtractive topology:
 *   - PolyBLEP Saw / Square / Sine / Stereo Unison-2 / Lush Stereo Unison-4
 *   - Dedicated phase-locked -1 octave Sub oscillator (sine or square)
 *   - True fixed-cent stereo detune across all octaves (never speeds up with pitch)
 *   - Resonant Cytomic ZDF SVF (mono for centered voices, true stereo L/R for unison)
 *   - Independent Amp ADSR, Filter ADSR (with velocity-to-cutoff), Pitch Envelope
 *   - Wobble LFO hook (sine/saw/square/stepped) + subtle analog drift & vibrato
 *   - Gentle warm post-filter saturation
 *
 * Showcase N2 presets (exact 1-based Catalog.PATCHES indices):
 *   1:  bass_saw      — punchy analog saw + square sub + resonant filter snap
 *   5:  bass_reese    — wide stereo detuned Reese over sine sub + wobble-ready SVF
 *   10: lead_saw      — warm dual-saw with brassy filter bloom (Lead & Valves!)
 *   14: pad_warm      — lush 4-saw stereo ensemble with slow-bloom stereo SVF
 * Plus strong musical presets for core siblings (sub, 808, pluck, square, supersaw, pads).
 */

#include "pocki_internal.h"

static void get_sub_preset(uint16_t patch_idx, PockiSubPreset *p) {
    /* Clean musical default (PolyBLEP saw with mild filter snap) */
    p->osc_mode       = SUB_OSC_SAW;
    p->sub_wave       = 0u;
    p->sub_mix        = 0.0f;
    p->detune_cents   = 0.0f;
    p->stereo_width   = 0.15f;
    p->cutoff_base    = 360.0f;
    p->bright_oct     = 5.2f;
    p->fenv_oct       = 2.2f;
    p->fenv_atk       = 0.004f;
    p->fenv_dec       = 0.16f;
    p->fenv_sus       = 0.35f;
    p->res_q          = 1.35f;
    p->vel_to_cut     = 1.2f;
    p->drive          = 1.15f;
    p->pitch_env_semi = 0.0f;
    p->pitch_env_dec  = 0.04f;
    p->amp_atk        = 0.006f;
    p->amp_dec        = 0.18f;
    p->amp_sus        = 0.62f;
    p->amp_rel        = 0.12f;
    p->out_gain       = 0.78f;

    switch (patch_idx) {
    case 1u: /* bass_saw — punchy analog saw + square sub + resonant filter snap */
        p->osc_mode     = SUB_OSC_SAW;
        p->sub_wave     = 2u;     /* square sub -1 octave */
        p->sub_mix      = 0.36f;
        p->stereo_width = 0.08f;
        p->cutoff_base  = 220.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 4.0f;   /* unmistakable resonant analog pluck-to-warm-sustain */
        p->fenv_atk     = 0.002f;
        p->fenv_dec     = 0.14f;
        p->fenv_sus     = 0.24f;
        p->res_q        = 2.35f;
        p->vel_to_cut   = 1.4f;
        p->drive        = 1.45f;
        p->amp_atk      = 0.003f;
        p->amp_dec      = 0.22f;
        p->amp_sus      = 0.64f;
        p->amp_rel      = 0.10f;
        p->out_gain     = 0.86f;
        break;

    case 2u: /* bass_sub — deep round sine + sub octave */
    case 6u: /* bass_dnbsub */
        p->osc_mode     = SUB_OSC_SINE;
        p->sub_wave     = 1u;     /* sine sub */
        p->sub_mix      = 0.32f;
        p->stereo_width = 0.0f;
        p->cutoff_base  = 420.0f;
        p->bright_oct   = 3.5f;
        p->fenv_oct     = 1.5f;
        p->fenv_dec     = 0.10f;
        p->fenv_sus     = 0.30f;
        p->res_q        = 0.85f;
        p->drive        = 1.25f;
        p->amp_atk      = 0.004f;
        p->amp_sus      = 0.72f;
        p->amp_rel      = (patch_idx == 6u) ? 0.06f : 0.12f;
        p->out_gain     = 0.88f;
        break;

    case 3u: /* bass_pluck */
    case 11u: /* lead_pluck */
    case 21u: /* harp */
    case 22u: /* pluck_nylon */
    case 24u: /* pluck_kalimba */
        p->osc_mode     = SUB_OSC_SAW;
        p->sub_wave     = (patch_idx == 3u) ? 1u : 0u;
        p->sub_mix      = (patch_idx == 3u) ? 0.25f : 0.0f;
        p->stereo_width = 0.28f;
        p->cutoff_base  = 240.0f;
        p->bright_oct   = 4.2f;
        p->fenv_oct     = 4.8f;
        p->fenv_atk     = 0.0015f;
        p->fenv_dec     = 0.11f;
        p->fenv_sus     = 0.08f;
        p->res_q        = 1.65f;
        p->vel_to_cut   = 1.6f;
        p->drive        = 1.20f;
        p->amp_atk      = 0.002f;
        p->amp_dec      = 0.28f;
        p->amp_sus      = 0.24f;
        p->amp_rel      = 0.45f;
        p->out_gain     = 0.82f;
        break;

    case 4u: /* bass_808 — booming sine with pitch drop */
        p->osc_mode       = SUB_OSC_SINE;
        p->sub_wave       = 0u;
        p->stereo_width   = 0.0f;
        p->cutoff_base    = 600.0f;
        p->bright_oct     = 3.0f;
        p->fenv_oct       = 1.2f;
        p->fenv_dec       = 0.08f;
        p->res_q          = 0.8f;
        p->drive          = 1.65f;
        p->pitch_env_semi = 14.0f; /* classic 808 pitch drop */
        p->pitch_env_dec  = 0.032f;
        p->amp_atk        = 0.002f;
        p->amp_dec        = 0.45f;
        p->amp_sus        = 0.58f;
        p->amp_rel        = 0.35f;
        p->out_gain       = 0.90f;
        break;

    case 5u: /* bass_reese — wide stereo detuned Reese over tight sine sub */
    case 7u: /* bass_neuro */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->sub_wave     = 1u;     /* solid mono sine sub anchors the low end */
        p->sub_mix      = 0.45f;
        p->detune_cents = (patch_idx == 7u) ? 22.0f : 16.0f;
        p->stereo_width = 0.88f;  /* rich stereo movement in mids/highs */
        p->cutoff_base  = 210.0f;
        p->bright_oct   = 5.6f;   /* wide sweep for Wobble & bright control */
        p->fenv_oct     = 2.6f;
        p->fenv_atk     = 0.005f;
        p->fenv_dec     = 0.20f;
        p->fenv_sus     = 0.42f;
        p->res_q        = (patch_idx == 7u) ? 3.2f : 2.4f;
        p->vel_to_cut   = 1.3f;
        p->drive        = (patch_idx == 7u) ? 1.85f : 1.55f;
        p->amp_atk      = 0.005f;
        p->amp_sus      = 0.65f;
        p->amp_rel      = 0.12f;
        p->out_gain     = 0.86f;
        break;

    case 8u: /* bass_hoover — detuned square/saw with pitch swoop */
        p->osc_mode       = SUB_OSC_UNISON2;
        p->sub_wave       = 2u;
        p->sub_mix        = 0.25f;
        p->detune_cents   = 26.0f;
        p->stereo_width   = 0.72f;
        p->cutoff_base    = 450.0f;
        p->bright_oct     = 4.5f;
        p->fenv_oct       = 2.5f;
        p->res_q          = 2.0f;
        p->drive          = 1.50f;
        p->pitch_env_semi = -3.0f; /* swoops up into pitch */
        p->pitch_env_dec  = 0.09f;
        p->amp_atk        = 0.006f;
        p->amp_sus        = 0.65f;
        p->amp_rel        = 0.18f;
        p->out_gain       = 0.80f;
        break;

    case 9u: /* lead_square */
        p->osc_mode     = SUB_OSC_SQUARE;
        p->stereo_width = 0.20f;
        p->cutoff_base  = 520.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 2.4f;
        p->fenv_atk     = 0.003f;
        p->fenv_dec     = 0.14f;
        p->fenv_sus     = 0.45f;
        p->res_q        = 1.5f;
        p->vel_to_cut   = 1.2f;
        p->drive        = 1.15f;
        p->amp_atk      = 0.005f;
        p->amp_sus      = 0.56f;
        p->amp_rel      = 0.09f;
        p->out_gain     = 0.74f;
        break;

    case 10u: /* lead_saw — expressive dual-saw with warm brassy filter bloom (Lead + Valves) */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->sub_wave     = 0u;
        p->detune_cents = 7.5f;   /* tight analog chorusing, never muddy */
        p->stereo_width = 0.42f;
        p->cutoff_base  = 340.0f;
        p->bright_oct   = 4.8f;
        p->fenv_oct     = 3.4f;   /* brass lip-bloom into bright sustain */
        p->fenv_atk     = 0.024f; /* expressive 24 ms brass swell on attack */
        p->fenv_dec     = 0.26f;
        p->fenv_sus     = 0.54f;
        p->res_q        = 1.75f;
        p->vel_to_cut   = 1.8f;   /* Valves R1 (0.85) blooms clearly brighter than L1 tongue (0.75) */
        p->drive        = 1.32f;
        p->amp_atk      = 0.012f;
        p->amp_sus      = 0.60f;
        p->amp_rel      = 0.11f;
        p->out_gain     = 0.78f;
        break;

    case 13u: /* lead_supersaw */
    case 34u: /* odd_swarm */
        p->osc_mode     = SUB_OSC_UNISON4;
        p->detune_cents = 24.0f;
        p->stereo_width = 0.92f;
        p->cutoff_base  = 460.0f;
        p->bright_oct   = 5.0f;
        p->fenv_oct     = 2.6f;
        p->fenv_atk     = 0.006f;
        p->fenv_dec     = 0.22f;
        p->fenv_sus     = 0.58f;
        p->res_q        = 1.35f;
        p->vel_to_cut   = 1.3f;
        p->drive        = 1.25f;
        p->amp_atk      = 0.008f;
        p->amp_sus      = 0.56f;
        p->amp_rel      = 0.22f;
        p->out_gain     = 0.72f;
        break;

    case 14u: /* pad_warm — lush 4-saw stereo ensemble with velvety slow filter bloom */
    case 15u: /* pad_bell */
    case 16u: /* pad_choir */
    case 17u: /* pad_drone */
    case 18u: /* pad_strings */
    case 19u: /* pad_atmos */
    case 20u: /* pad_vox */
        p->osc_mode     = SUB_OSC_UNISON4;
        p->sub_wave     = (patch_idx == 17u) ? 1u : 0u;
        p->sub_mix      = (patch_idx == 17u) ? 0.30f : 0.0f;
        p->detune_cents = (patch_idx == 18u) ? 16.0f : 13.0f;
        p->stereo_width = 0.90f;
        p->cutoff_base  = (patch_idx == 17u) ? 200.0f : 310.0f;
        p->bright_oct   = 4.8f;
        p->fenv_oct     = 2.2f;
        p->fenv_atk     = 0.30f;  /* gentle warm filter swell */
        p->fenv_dec     = 0.60f;
        p->fenv_sus     = 0.65f;
        p->res_q        = (patch_idx == 16u || patch_idx == 20u) ? 2.2f : 1.15f;
        p->vel_to_cut   = 1.1f;
        p->drive        = 1.12f;
        p->amp_atk      = 0.14f;
        p->amp_sus      = 0.54f;
        p->amp_rel      = 0.85f;
        p->out_gain     = 0.66f;  /* headroom for 4-note chords */
        break;

    default:
        break;
    }
}

void pocki_sub_init_voice(PockiVoice *v, const PockiCmd *c, float sr, uint32_t *rng) {
    PockiSubPreset p;
    get_sub_preset(c->idx, &p);

    v->kind       = VOICE_PITCHED;
    v->patch_idx  = c->idx;
    v->voice_id   = c->voice_id;
    v->osc_mode   = p.osc_mode;
    v->sub_wave   = p.sub_wave;
    v->sub_mix    = p.sub_mix;
    v->detune_cents = p.detune_cents;
    v->stereo_width = p.stereo_width;
    v->cutoff_base  = p.cutoff_base;
    v->bright_oct   = p.bright_oct;
    v->fenv_oct     = p.fenv_oct;
    const float decay_mod = (c->f7 > 0.0f) ? pocki_clampf(c->f7, 0.1f, 4.0f) : 1.0f;
    v->fenv_atk     = pocki_maxf(p.fenv_atk, 0.001f);
    v->fenv_dec     = pocki_maxf(p.fenv_dec * decay_mod, 0.01f);
    v->fenv_sus     = p.fenv_sus;
    v->fenv_val     = 0.0f;
    v->fenv_stage   = 0u;
    v->res_q        = p.res_q;
    v->vel_to_cut   = p.vel_to_cut;
    v->drive        = p.drive;
    v->pitch_env_semi = p.pitch_env_semi;
    v->pitch_env_val  = (p.pitch_env_semi != 0.0f) ? 1.0f : 0.0f;
    v->pitch_env_dec  = pocki_maxf(p.pitch_env_dec, 0.005f);
    v->out_gain       = p.out_gain;

    v->vel = c->f1;

    /* Register shift (relative to C4 = 261.63 Hz) */
    int8_t reg = c->i8_a ? c->i8_a : 4;
    v->reg_shift    = (float)(reg - 4) * 12.0f;
    v->target_semis = c->f0 + v->reg_shift;
    v->cur_semis    = pocki_isnanf(c->f4) ? v->target_semis : (c->f4 + v->reg_shift);
    v->glide_rate   = c->f5 > 0.0f ? c->f5 : 18.0f;

    v->attack_sec  = c->f2 >= 0.0f ? pocki_maxf(c->f2, 0.002f) : p.amp_atk;
    v->decay_sec   = p.amp_dec * decay_mod;
    v->release_sec = c->f3 >= 0.0f ? pocki_maxf(c->f3, 0.01f) : pocki_maxf(p.amp_rel * decay_mod, 0.01f);
    v->sustain_lvl = p.amp_sus;
    v->env_stage   = ENV_ATTACK;
    v->env         = 0.0f;

    if (c->u8_b & 2u) { /* no_attack (legato / sample-accurate impulse) */
        v->env = v->sustain_lvl;
        v->env_stage = ENV_SUSTAIN;
        v->fenv_val = v->fenv_sus;
        v->fenv_stage = 1u;
    }

    v->bright     = c->f6;
    v->bright_now = c->f6;
    v->move       = (float)c->u8_a * (1.0f / 255.0f);
    v->vibrato    = (c->u8_b & 1u) ? 1u : 0u;
    v->drift_phase = (float)(c->voice_id % 17u) * 0.37f;

    /* Free-running staggered unison phases prevent phase-cancellation spikes on note-on */
    if (p.osc_mode == SUB_OSC_UNISON2 || p.osc_mode == SUB_OSC_UNISON4) {
        v->phase  = 0.0f;
        v->phase2 = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
        v->phase3 = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
        v->phase4 = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
    }

    /* Subtle natural stereo pan offset per voice */
    float spread = ((float)((int)(c->voice_id % 5u) - 2)) * (0.09f * p.stereo_width);
    float ang = (spread + 1.0f) * 0.25f * POCKI_PI;
    v->pan_l = pocki_cosf(ang);
    v->pan_r = pocki_sinf(ang);

    float init_fc = p.cutoff_base * pocki_exp2f(v->bright_now * p.bright_oct + v->vel * p.vel_to_cut);
    pocki_svf_init(&v->filter_l, init_fc, p.res_q, sr);
    pocki_svf_init(&v->filter_r, init_fc, p.res_q, sr);
}

static inline float polyblep_fast(float ph, float inc, float inv_inc) {
    if (ph < inc) {
        float t = ph * inv_inc;
        return t + t - t * t - 1.0f;
    } else if (ph > 1.0f - inc) {
        float t = (ph - 1.0f) * inv_inc;
        return t * t + t + t + 1.0f;
    }
    return 0.0f;
}

void pocki_sub_render_voice(PockiVoice *v, float *bl, float *br, uint32_t frames,
                            float sr, float dt, float fx_half_semis) {
    const float span_dt = (float)frames * dt;

    /* 1. Control-rate envelopes & modulation (once per <=64-sample = 1.45 ms span) */
    v->cur_semis  += (v->target_semis - v->cur_semis) * pocki_minf(1.0f, v->glide_rate * span_dt);
    v->bright_now += (v->bright - v->bright_now) * pocki_minf(1.0f, 12.0f * span_dt);

    /* Filter envelope */
    if (v->fenv_stage == 0u) {
        v->fenv_val += span_dt / v->fenv_atk;
        if (v->fenv_val >= 1.0f) {
            v->fenv_val = 1.0f;
            v->fenv_stage = 1u;
        }
    } else {
        float target_f = (v->env_stage == ENV_RELEASE) ? 0.0f : v->fenv_sus;
        float rate_f   = (v->env_stage == ENV_RELEASE) ? pocki_maxf(v->release_sec, 0.04f) : v->fenv_dec;
        v->fenv_val += (target_f - v->fenv_val) * pocki_minf(1.0f, span_dt * 3.0f / rate_f);
    }

    /* Pitch envelope (808 drop / Hoover swoop) */
    float p_env_semis = 0.0f;
    if (v->pitch_env_val > 1e-4f) {
        p_env_semis = v->pitch_env_semi * v->pitch_env_val;
        v->pitch_env_val *= pocki_expf(-span_dt / v->pitch_env_dec);
    }

    /* Wobble LFO */
    if (v->wob_rate_hz > 0.0f) {
        v->wob_phase += v->wob_rate_hz * span_dt;
        if (v->wob_phase >= 1.0f) v->wob_phase -= pocki_floorf(v->wob_phase);
    }

    float mod_semis = fx_half_semis + p_env_semis;
    if (v->vibrato) {
        v->vib_phase += 6.0f * span_dt;
        if (v->vib_phase >= 1.0f) v->vib_phase -= pocki_floorf(v->vib_phase);
        mod_semis += pocki_sinf(v->vib_phase * POCKI_TWO_PI) * 0.35f;
    }
    if (v->move > 0.001f) {
        v->drift_phase += 0.43f * span_dt;
        if (v->drift_phase >= 1.0f) v->drift_phase -= pocki_floorf(v->drift_phase);
        mod_semis += pocki_sinf(v->drift_phase * POCKI_TWO_PI) * v->move * 0.09f;
    }

    /* Resonant SVF cutoff calculation */
    float oct_mod;
    float q = v->res_q;
    if (v->wob_rate_hz > 0.0f && !v->wob_open) {
        float w = 0.5f - 0.5f * pocki_cosf(v->wob_phase * POCKI_TWO_PI);
        if (v->wob_shape == POCKI_WOB_SAW) w = 1.0f - v->wob_phase;
        else if (v->wob_shape == POCKI_WOB_SQUARE) w = v->wob_phase < 0.5f ? 1.0f : 0.0f;
        else if (v->wob_shape == POCKI_WOB_STEPPED) w = pocki_floorf(v->wob_phase * 4.0f) * 0.3333f;
        oct_mod = (0.15f + v->bright_oct * v->wob_depth * w) + v->fenv_val * (v->fenv_oct * 0.35f);
        q = pocki_maxf(q, 2.2f + v->wob_depth * 2.0f);
    } else if (v->wob_open) {
        oct_mod = v->bright_oct + v->fenv_oct;
    } else {
        oct_mod = v->bright_now * v->bright_oct + v->fenv_val * v->fenv_oct + v->vel * v->vel_to_cut;
    }

    const float fc = v->cutoff_base * pocki_exp2f(oct_mod);
    pocki_svf_set(&v->filter_l, fc, q, sr);
    if (v->osc_mode == SUB_OSC_UNISON2 || v->osc_mode == SUB_OSC_UNISON4) {
        pocki_svf_set(&v->filter_r, fc, q, sr);
    }

    const float freq    = pocki_semis_to_hz(v->cur_semis + mod_semis, 261.625565f);
    const float inc     = pocki_clampf(freq * dt, 0.0001f, 0.45f);
    const float inv_inc = 1.0f / inc;
    const float sub_inc = inc * 0.5f;
    const float inv_sub = 1.0f / sub_inc;

    const float a1 = v->filter_l.a1;
    const float a2 = v->filter_l.a2;
    const float a3 = v->filter_l.a3;
    const float gain_l = v->vel * v->out_gain * v->pan_l;
    const float gain_r = v->vel * v->out_gain * v->pan_r;
    const float atk_step = (v->sustain_lvl / v->attack_sec) * dt;
    const float rel_step = (v->release_from / v->release_sec) * dt;
    const float sus_lvl  = v->sustain_lvl;
    const float drv      = v->drive;
    const float sub_mix  = v->sub_mix;
    const uint8_t sub_w  = v->sub_wave;

    float phase = v->phase;
    float sub_p = v->sub_phase;
    float env   = v->env;
    uint8_t stg = v->env_stage;
    float ic1_l = v->filter_l.ic1eq;
    float ic2_l = v->filter_l.ic2eq;

    /* 2. Tight register-resident inner sample loops specialized by osc_mode */
    if (v->osc_mode == SUB_OSC_UNISON4) {
        /* 4-oscillator lush stereo ensemble (pad_warm, lead_supersaw) */
        const float cents = v->detune_cents * (0.65f + 0.70f * v->move);
        const float r1 = pocki_exp2f((-cents) * (1.0f / 1200.0f));
        const float r2 = pocki_exp2f((-cents * 0.36f) * (1.0f / 1200.0f));
        const float r3 = pocki_exp2f((+cents * 0.36f) * (1.0f / 1200.0f));
        const float r4 = pocki_exp2f((+cents) * (1.0f / 1200.0f));
        const float inc1 = pocki_clampf(inc * r1, 0.0001f, 0.45f), inv1 = 1.0f / inc1;
        const float inc2 = pocki_clampf(inc * r2, 0.0001f, 0.45f), inv2 = 1.0f / inc2;
        const float inc3 = pocki_clampf(inc * r3, 0.0001f, 0.45f), inv3 = 1.0f / inc3;
        const float inc4 = pocki_clampf(inc * r4, 0.0001f, 0.45f), inv4 = 1.0f / inc4;

        float ph2 = v->phase2, ph3 = v->phase3, ph4 = v->phase4;
        float ic1_r = v->filter_r.ic1eq;
        float ic2_r = v->filter_r.ic2eq;
        const float w_cross = 0.5f * (1.0f - v->stereo_width);
        const float w_main  = 1.0f - w_cross;

        for (uint32_t n = 0; n < frames; n++) {
            if (stg == ENV_ATTACK) {
                env += atk_step;
                if (env >= sus_lvl) { env = sus_lvl; stg = ENV_SUSTAIN; }
            } else if (stg == ENV_RELEASE) {
                env -= rel_step;
                if (env <= 1e-5f) { v->kind = VOICE_OFF; break; }
            }
            phase += inc1; if (phase >= 1.0f) phase -= 1.0f;
            ph2   += inc2; if (ph2   >= 1.0f) ph2   -= 1.0f;
            ph3   += inc3; if (ph3   >= 1.0f) ph3   -= 1.0f;
            ph4   += inc4; if (ph4   >= 1.0f) ph4   -= 1.0f;

            float s1 = (2.0f * phase - 1.0f) - polyblep_fast(phase, inc1, inv1);
            float s2 = (2.0f * ph2   - 1.0f) - polyblep_fast(ph2,   inc2, inv2);
            float s3 = (2.0f * ph3   - 1.0f) - polyblep_fast(ph3,   inc3, inv3);
            float s4 = (2.0f * ph4   - 1.0f) - polyblep_fast(ph4,   inc4, inv4);

            float raw_l = (s1 + s3) * 0.34f;
            float raw_r = (s4 + s2) * 0.34f;
            float in_l = raw_l * w_main + raw_r * w_cross;
            float in_r = raw_r * w_main + raw_l * w_cross;

            if (sub_w == 1u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                float sub = pocki_sinf(sub_p * POCKI_TWO_PI) * sub_mix;
                in_l += sub; in_r += sub;
            }

            /* True stereo L/R ZDF SVF */
            float v3l = in_l - ic2_l;
            float v1l = a1 * ic1_l + a2 * v3l;
            float v2l = ic2_l + a2 * ic1_l + a3 * v3l;
            ic1_l = 2.0f * v1l - ic1_l;
            ic2_l = 2.0f * v2l - ic2_l;

            float v3r = in_r - ic2_r;
            float v1r = a1 * ic1_r + a2 * v3r;
            float v2r = ic2_r + a2 * ic1_r + a3 * v3r;
            ic1_r = 2.0f * v1r - ic1_r;
            ic2_r = 2.0f * v2r - ic2_r;

            float ol = pocki_tanhf(v2l * drv);
            float or_ = pocki_tanhf(v2r * drv);
            bl[n] += ol  * env * gain_l;
            br[n] += or_ * env * gain_r;
        }
        v->phase2 = ph2; v->phase3 = ph3; v->phase4 = ph4;
        v->filter_r.ic1eq = pocki_flush_zero(ic1_r);
        v->filter_r.ic2eq = pocki_flush_zero(ic2_r);

    } else if (v->osc_mode == SUB_OSC_UNISON2) {
        /* Stereo detuned 2-saw unison + optional centered sub (bass_reese, lead_saw/Valves) */
        const float cents = v->detune_cents * (0.65f + 0.70f * v->move);
        const float r1 = pocki_exp2f((-cents * 0.5f) * (1.0f / 1200.0f));
        const float r2 = pocki_exp2f((+cents * 0.5f) * (1.0f / 1200.0f));
        const float inc1 = pocki_clampf(inc * r1, 0.0001f, 0.45f), inv1 = 1.0f / inc1;
        const float inc2 = pocki_clampf(inc * r2, 0.0001f, 0.45f), inv2 = 1.0f / inc2;

        float ph2 = v->phase2;
        float ic1_r = v->filter_r.ic1eq;
        float ic2_r = v->filter_r.ic2eq;
        const float w_cross = 0.5f * (1.0f - v->stereo_width);
        const float w_main  = 1.0f - w_cross;

        for (uint32_t n = 0; n < frames; n++) {
            if (stg == ENV_ATTACK) {
                env += atk_step;
                if (env >= sus_lvl) { env = sus_lvl; stg = ENV_SUSTAIN; }
            } else if (stg == ENV_RELEASE) {
                env -= rel_step;
                if (env <= 1e-5f) { v->kind = VOICE_OFF; break; }
            }
            phase += inc1; if (phase >= 1.0f) phase -= 1.0f;
            ph2   += inc2; if (ph2   >= 1.0f) ph2   -= 1.0f;

            float s1 = (2.0f * phase - 1.0f) - polyblep_fast(phase, inc1, inv1);
            float s2 = (2.0f * ph2   - 1.0f) - polyblep_fast(ph2,   inc2, inv2);
            float in_l = (s1 * w_main + s2 * w_cross) * 0.62f;
            float in_r = (s2 * w_main + s1 * w_cross) * 0.62f;

            /* True stereo SVF on the detuned saws */
            float v3l = in_l - ic2_l;
            float v1l = a1 * ic1_l + a2 * v3l;
            float v2l = ic2_l + a2 * ic1_l + a3 * v3l;
            ic1_l = 2.0f * v1l - ic1_l;
            ic2_l = 2.0f * v2l - ic2_l;

            float v3r = in_r - ic2_r;
            float v1r = a1 * ic1_r + a2 * v3r;
            float v2r = ic2_r + a2 * ic1_r + a3 * v3r;
            ic1_r = 2.0f * v1r - ic1_r;
            ic2_r = 2.0f * v2r - ic2_r;

            /* Solid mono sub summed cleanly post-filter so low end stays tight & centered */
            float sub = 0.0f;
            if (sub_w == 1u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                sub = pocki_sinf(sub_p * POCKI_TWO_PI) * sub_mix;
            } else if (sub_w == 2u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                float sq = (sub_p < 0.5f ? 1.0f : -1.0f)
                         + polyblep_fast(sub_p, sub_inc, inv_sub)
                         - polyblep_fast(sub_p >= 0.5f ? sub_p - 0.5f : sub_p + 0.5f, sub_inc, inv_sub);
                sub = sq * (sub_mix * 0.7f);
            }

            float ol  = pocki_tanhf((v2l + sub) * drv);
            float or_ = pocki_tanhf((v2r + sub) * drv);
            bl[n] += ol  * env * gain_l;
            br[n] += or_ * env * gain_r;
        }
        v->phase2 = ph2;
        v->filter_r.ic1eq = pocki_flush_zero(ic1_r);
        v->filter_r.ic2eq = pocki_flush_zero(ic2_r);

    } else if (v->osc_mode == SUB_OSC_SINE) {
        /* Sine + optional sub (bass_sub, bass_808, bass_dnbsub) */
        for (uint32_t n = 0; n < frames; n++) {
            if (stg == ENV_ATTACK) {
                env += atk_step;
                if (env >= sus_lvl) { env = sus_lvl; stg = ENV_SUSTAIN; }
            } else if (stg == ENV_RELEASE) {
                env -= rel_step;
                if (env <= 1e-5f) { v->kind = VOICE_OFF; break; }
            }
            phase += inc; if (phase >= 1.0f) phase -= 1.0f;
            float s = pocki_sinf(phase * POCKI_TWO_PI);
            if (sub_w == 1u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                s = s * 0.78f + pocki_sinf(sub_p * POCKI_TWO_PI) * sub_mix;
            }
            float out = pocki_tanhf(s * drv);
            bl[n] += out * env * gain_l;
            br[n] += out * env * gain_r;
        }

    } else if (v->osc_mode == SUB_OSC_SQUARE) {
        /* PolyBLEP Square (lead_square) */
        for (uint32_t n = 0; n < frames; n++) {
            if (stg == ENV_ATTACK) {
                env += atk_step;
                if (env >= sus_lvl) { env = sus_lvl; stg = ENV_SUSTAIN; }
            } else if (stg == ENV_RELEASE) {
                env -= rel_step;
                if (env <= 1e-5f) { v->kind = VOICE_OFF; break; }
            }
            phase += inc; if (phase >= 1.0f) phase -= 1.0f;
            float sq = (phase < 0.5f ? 1.0f : -1.0f)
                     + polyblep_fast(phase, inc, inv_inc)
                     - polyblep_fast(phase >= 0.5f ? phase - 0.5f : phase + 0.5f, inc, inv_inc);
            float v0 = sq * 0.72f;
            float v3 = v0 - ic2_l;
            float v1 = a1 * ic1_l + a2 * v3;
            float v2 = ic2_l + a2 * ic1_l + a3 * v3;
            ic1_l = 2.0f * v1 - ic1_l;
            ic2_l = 2.0f * v2 - ic2_l;
            float out = pocki_tanhf(v2 * drv);
            bl[n] += out * env * gain_l;
            br[n] += out * env * gain_r;
        }

    } else {
        /* PolyBLEP Saw + optional sub (bass_saw, plucks, default) */
        for (uint32_t n = 0; n < frames; n++) {
            if (stg == ENV_ATTACK) {
                env += atk_step;
                if (env >= sus_lvl) { env = sus_lvl; stg = ENV_SUSTAIN; }
            } else if (stg == ENV_RELEASE) {
                env -= rel_step;
                if (env <= 1e-5f) { v->kind = VOICE_OFF; break; }
            }
            phase += inc; if (phase >= 1.0f) phase -= 1.0f;
            float saw = (2.0f * phase - 1.0f) - polyblep_fast(phase, inc, inv_inc);
            float v0 = saw * 0.72f;
            if (sub_w == 2u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                float sq = (sub_p < 0.5f ? 1.0f : -1.0f)
                         + polyblep_fast(sub_p, sub_inc, inv_sub)
                         - polyblep_fast(sub_p >= 0.5f ? sub_p - 0.5f : sub_p + 0.5f, sub_inc, inv_sub);
                v0 += sq * (sub_mix * 0.65f);
            } else if (sub_w == 1u) {
                sub_p += sub_inc; if (sub_p >= 1.0f) sub_p -= 1.0f;
                v0 += pocki_sinf(sub_p * POCKI_TWO_PI) * sub_mix;
            }
            float v3 = v0 - ic2_l;
            float v1 = a1 * ic1_l + a2 * v3;
            float v2 = ic2_l + a2 * ic1_l + a3 * v3;
            ic1_l = 2.0f * v1 - ic1_l;
            ic2_l = 2.0f * v2 - ic2_l;
            float out = pocki_tanhf(v2 * drv);
            bl[n] += out * env * gain_l;
            br[n] += out * env * gain_r;
        }
    }

    v->phase     = phase;
    v->sub_phase = sub_p;
    v->env       = env;
    v->env_stage = stg;
    v->filter_l.ic1eq = pocki_flush_zero(ic1_l);
    v->filter_l.ic2eq = pocki_flush_zero(ic2_l);
}
