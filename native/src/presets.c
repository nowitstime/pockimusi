/*
 * native/src/presets.c — Declarative Preset Table for All 42 Pitched Patches
 *                        & Shared Pitched-Voice Control Helpers (Phase N3 + Wave 1)
 *
 * Maps 1-based Catalog.PATCHES indices (1..42) to the 5 synthesis topologies:
 *   TOPO_SUB     (19): bass_saw/sub/pluck/808/reese/dnbsub/hoover/acid,
 *                      lead_square/saw/pluck/supersaw/brass/flute,
 *                      pad_warm/drone/strings/atmos, odd_swarm
 *   TOPO_FM       (8): lead_keys, pad_bell, harp, pluck_rhodes,
 *                      pluck_kalimba, odd_gong, odd_reverse, bass_fm
 *   TOPO_FORMANT (11): bass_neuro, pad_choir, pad_vox, pad_shimmer,
 *                      lead_muted, lead_organ, odd_talk, odd_throat,
 *                      pluck_stab, odd_shepard, odd_just
 *   TOPO_KS       (2): pluck_nylon, pluck_guitar
 *   TOPO_WAVE     (1): odd_wave
 *   (index 26 = silent -> handled as no-op in engine.c)
 */

#include "pocki_internal.h"

uint8_t pocki_patch_topology(uint16_t patch_idx) {
    switch (patch_idx) {
    case 12u: /* lead_keys */
    case 15u: /* pad_bell */
    case 21u: /* harp */
    case 23u: /* pluck_rhodes */
    case 24u: /* pluck_kalimba */
    case 31u: /* odd_gong */
    case 32u: /* odd_reverse */
    case 36u: /* bass_fm */
        return TOPO_FM;

    case 7u:  /* bass_neuro */
    case 16u: /* pad_choir */
    case 20u: /* pad_vox */
    case 25u: /* pluck_stab */
    case 27u: /* odd_shepard */
    case 28u: /* odd_just */
    case 29u: /* odd_throat */
    case 33u: /* odd_talk */
    case 37u: /* pad_shimmer */
    case 39u: /* lead_muted */
    case 41u: /* lead_organ */
        return TOPO_FORMANT;

    case 22u: /* pluck_nylon */
    case 40u: /* pluck_guitar */
        return TOPO_KS;

    case 30u: /* odd_wave */
        return TOPO_WAVE;

    default:
        return TOPO_SUB;
    }
}

/* --------------------------------------------------------------------------
 * Shared Pitched-Voice Lifecycle & Control-Rate Pitch / Wobble Helper
 * -------------------------------------------------------------------------- */
void pocki_voice_init_common(PockiVoice *v, const PockiCmd *c, uint32_t *rng,
                             float amp_atk, float amp_dec, float amp_sus, float amp_rel,
                             uint8_t one_shot, float pitch_semi, float pitch_dec) {
    v->kind        = VOICE_PITCHED;
    v->patch_idx   = c->idx;
    v->voice_id    = c->voice_id;
    v->vel         = c->f1;
    v->one_shot    = one_shot;
    v->ks_slot     = -1;

    float reg_shift = (float)((int)c->i8_a - 4) * 12.0f;
    v->reg_shift    = reg_shift;
    v->target_semis = c->f0 + reg_shift;
    if (!pocki_isnanf(c->f4)) {
        v->cur_semis = c->f4 + reg_shift;
    } else {
        v->cur_semis = v->target_semis;
    }
    v->glide_rate  = c->f5 > 0.0f ? c->f5 : 18.0f;
    v->bright      = c->f6;
    v->bright_now  = c->f6;
    v->move        = (float)c->u8_a * (1.0f / 255.0f);
    v->vibrato     = (c->u8_b & 1u) ? 1u : 0u;

    float decay_mod = c->f7 > 0.0f ? pocki_clampf(c->f7, 0.15f, 4.0f) : 1.0f;
    if (c->u8_b & 2u) {
        v->attack_sec = 0.0f;
    } else {
        /* cmd.f2 = opts->attack_sec, cmd.f3 = opts->release_sec */
        v->attack_sec = (c->f2 >= 0.0f) ? c->f2 : amp_atk;
    }
    v->decay_sec    = amp_dec * decay_mod;
    v->sustain_lvl  = one_shot ? 0.0f : amp_sus;
    v->release_sec  = (c->f3 > 0.0f) ? c->f3 : (amp_rel * decay_mod);
    if (v->release_sec < 0.005f) v->release_sec = 0.005f;

    v->env_stage = (v->attack_sec <= 0.001f) ? ENV_SUSTAIN : ENV_ATTACK;
    v->env       = (v->env_stage == ENV_SUSTAIN) ? 1.0f : 0.0f;
    v->age       = 0.0f;

    v->pitch_env_semi = pitch_semi;
    v->pitch_env_val  = (pitch_semi != 0.0f) ? 1.0f : 0.0f;
    v->pitch_env_dec  = pitch_dec > 0.001f ? pitch_dec : 0.04f;

    v->drift_phase = (float)(pocki_xorshift32(rng) & 0xFFFFu) * (1.0f / 65536.0f);
    v->pan_l = 1.0f;
    v->pan_r = 1.0f;
}

float pocki_voice_ctrl_freq(PockiVoice *v, float span_dt, float fx_half_semis,
                            float *out_wob_mod) {
    /* Smooth portamento glide */
    float diff = v->target_semis - v->cur_semis;
    if (pocki_fabsf(diff) > 1e-4f) {
        float step = 1.0f - pocki_expf(-v->glide_rate * span_dt);
        v->cur_semis += diff * step;
    } else {
        v->cur_semis = v->target_semis;
    }

    /* Smooth bright modulation */
    v->bright_now += (v->bright - v->bright_now) * pocki_minf(1.0f, span_dt * 42.0f);

    /* Pitch envelope (808 drop / hoover upward swoop) */
    float penv_semi = 0.0f;
    if (v->pitch_env_val > 1e-4f) {
        penv_semi = v->pitch_env_semi * v->pitch_env_val;
        v->pitch_env_val *= pocki_expf(-span_dt / v->pitch_env_dec);
        if (v->pitch_env_val < 1e-4f) v->pitch_env_val = 0.0f;
    }

    /* Subtle analog drift + optional vibrato */
    float semis = v->cur_semis + penv_semi + fx_half_semis;
    if (v->vibrato) {
        v->vib_phase += 5.5f * span_dt;
        if (v->vib_phase >= 1.0f) v->vib_phase -= 1.0f;
        semis += pocki_sinf(v->vib_phase * POCKI_TWO_PI) * 0.14f;
    }
    if (v->move > 0.01f) {
        v->drift_phase += 0.42f * span_dt;
        if (v->drift_phase >= 1.0f) v->drift_phase -= 1.0f;
        semis += pocki_sinf(v->drift_phase * POCKI_TWO_PI) * (0.09f * v->move);
    }

    /* Wobble LFO modulation (returned in 0..1 depth range) */
    float wob_mod = 0.0f;
    if (v->wob_depth > 0.001f && v->wob_rate_hz > 0.01f) {
        v->wob_phase += v->wob_rate_hz * span_dt;
        if (v->wob_phase >= 1.0f) v->wob_phase -= pocki_floorf(v->wob_phase);
        float w = 0.0f;
        if (v->wob_shape == 0u)      w = 0.5f - 0.5f * pocki_cosf(v->wob_phase * POCKI_TWO_PI);
        else if (v->wob_shape == 1u) w = 1.0f - v->wob_phase;
        else if (v->wob_shape == 2u) w = (v->wob_phase < 0.5f) ? 1.0f : 0.0f;
        else                         w = pocki_floorf(v->wob_phase * 4.0f) * (1.0f / 3.0f);
        wob_mod = (v->wob_open ? (1.0f - w) : w) * v->wob_depth;
    }
    if (out_wob_mod) *out_wob_mod = wob_mod;

    /* 0 semitones = C4 (261.6256 Hz); octave shift applied via reg_shift */
    return 261.625565f * pocki_exp2f(semis * (1.0f / 12.0f));
}

/* --------------------------------------------------------------------------
 * 1. Subtractive / Unison Presets (16 patches -> voice_sub.c)
 * -------------------------------------------------------------------------- */
void pocki_get_sub_preset(uint16_t patch_idx, PockiSubPreset *p) {
    pocki_memzero(p, sizeof(*p));
    p->osc_mode       = SUB_OSC_SAW;
    p->pulse_width    = 0.50f;
    p->stereo_width   = 0.15f;
    p->cutoff_base    = 360.0f;
    p->bright_oct     = 5.0f;
    p->fenv_oct       = 2.2f;
    p->fenv_atk       = 0.004f;
    p->fenv_dec       = 0.16f;
    p->fenv_sus       = 0.35f;
    p->res_q          = 1.35f;
    p->vel_to_cut     = 1.2f;
    p->drive          = 1.15f;
    p->pitch_env_dec  = 0.04f;
    p->amp_atk        = 0.006f;
    p->amp_dec        = 0.18f;
    p->amp_sus        = 0.62f;
    p->amp_rel        = 0.12f;
    p->out_gain       = 0.72f;

    switch (patch_idx) {
    case 1u: /* bass_saw — N2 slice: punchy analog saw + square sub + resonant snap */
        p->osc_mode     = SUB_OSC_SAW;
        p->sub_wave     = 2u;
        p->sub_mix      = 0.36f;
        p->stereo_width = 0.08f;
        p->cutoff_base  = 220.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 4.0f;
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
        p->out_gain     = 0.80f;
        break;

    case 2u: /* bass_sub — deep round sine + soft octave-down sub + crisp 4x knock */
        p->osc_mode     = SUB_OSC_SINE;
        p->sub_wave     = 1u;
        p->sub_mix      = 0.36f;
        p->click_mix    = 0.22f;
        p->stereo_width = 0.0f;
        p->cutoff_base  = 820.0f;
        p->bright_oct   = 3.0f;
        p->fenv_oct     = 1.2f;
        p->fenv_dec     = 0.08f;
        p->fenv_sus     = 0.45f;
        p->res_q        = 0.72f;
        p->drive        = 1.32f;
        p->amp_atk      = 0.004f;
        p->amp_dec      = 0.22f;
        p->amp_sus      = 0.70f;
        p->amp_rel      = 0.12f;
        p->out_gain     = 0.78f;
        break;

    case 3u: /* bass_pluck — sharp bright pick snapping closed fast over warm hollow body */
        p->osc_mode     = SUB_OSC_SAW;
        p->sub_wave     = 1u;
        p->sub_mix      = 0.20f;
        p->click_mix    = 0.26f;
        p->stereo_width = 0.22f;
        p->cutoff_base  = 210.0f;
        p->bright_oct   = 3.8f;
        p->fenv_oct     = 5.6f;
        p->fenv_atk     = 0.001f;
        p->fenv_dec     = 0.055f;
        p->fenv_sus     = 0.04f;
        p->res_q        = 1.40f;
        p->vel_to_cut   = 1.6f;
        p->drive        = 1.45f;
        p->amp_atk      = 0.0015f;
        p->amp_dec      = 0.14f;
        p->amp_sus      = 0.25f;
        p->amp_rel      = 0.45f;
        p->out_gain     = 1.22f;
        break;

    case 4u: /* bass_808 — booming driven sub with iconic 2.5x->1x (+15.8st) 50 ms pitch drop */
        p->osc_mode       = SUB_OSC_SINE;
        p->click_mix      = 0.18f;
        p->stereo_width   = 0.0f;
        p->cutoff_base    = 920.0f;
        p->bright_oct     = 2.8f;
        p->fenv_oct       = 1.2f;
        p->fenv_dec       = 0.06f;
        p->fenv_sus       = 0.55f;
        p->res_q          = 0.72f;
        p->drive          = 1.68f;
        p->pitch_env_semi = 15.86f; /* exact 2.5x -> 1.0x pitch drop */
        p->pitch_env_dec  = 0.025f; /* exp(-t * 40) matching v1 */
        p->amp_atk        = 0.002f;
        p->amp_dec        = 0.45f;
        p->amp_sus        = 0.54f;
        p->amp_rel        = 0.35f;
        p->out_gain       = 0.88f;
        break;

    case 5u: /* bass_reese — N2 slice: wide stereo detuned Reese over tight sine sub */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->sub_wave     = 1u;
        p->sub_mix      = 0.45f;
        p->detune_cents = 16.0f;
        p->stereo_width = 0.88f;
        p->cutoff_base  = 210.0f;
        p->bright_oct   = 5.6f;
        p->fenv_oct     = 2.6f;
        p->fenv_atk     = 0.005f;
        p->fenv_dec     = 0.20f;
        p->fenv_sus     = 0.42f;
        p->res_q        = 2.40f;
        p->vel_to_cut   = 1.3f;
        p->drive        = 1.55f;
        p->amp_atk      = 0.005f;
        p->amp_dec      = 0.20f;
        p->amp_sus      = 0.65f;
        p->amp_rel      = 0.12f;
        p->out_gain     = 0.80f;
        break;

    case 6u: /* bass_dnbsub — punchy distorted harmonic DnB sub (cuts through small speakers) */
        p->osc_mode       = SUB_OSC_SINE;
        p->click_mix      = 0.28f;
        p->stereo_width   = 0.0f;
        p->cutoff_base    = 520.0f;
        p->bright_oct     = 3.2f;
        p->fenv_oct       = 2.2f;
        p->fenv_atk       = 0.001f;
        p->fenv_dec       = 0.055f;
        p->fenv_sus       = 0.42f;
        p->res_q          = 1.25f;
        p->drive          = 2.25f;
        p->pitch_env_semi = 4.5f;
        p->pitch_env_dec  = 0.018f;
        p->amp_atk        = 0.0008f;
        p->amp_dec        = 0.12f;
        p->amp_sus        = 0.76f;
        p->amp_rel        = 0.06f;
        p->out_gain       = 0.70f;
        break;

    case 8u: /* bass_hoover — 3 detuned 30%-width pulses + classic upward rave pitch swoop */
        p->osc_mode       = SUB_OSC_HOOVER3;
        p->pulse_width    = 0.30f;
        p->sub_wave       = 1u;
        p->sub_mix        = 0.18f;
        p->detune_cents   = 22.0f;
        p->stereo_width   = 0.78f;
        p->cutoff_base    = 680.0f;
        p->bright_oct     = 4.4f;
        p->fenv_oct       = 2.2f;
        p->fenv_atk       = 0.003f;
        p->fenv_dec       = 0.16f;
        p->fenv_sus       = 0.65f;
        p->res_q          = 1.85f;
        p->drive          = 1.48f;
        p->pitch_env_semi = -3.0f;
        p->pitch_env_dec  = 0.056f;
        p->amp_atk        = 0.004f;
        p->amp_dec        = 0.18f;
        p->amp_sus        = 0.66f;
        p->amp_rel        = 0.18f;
        p->out_gain       = 0.46f;
        break;

    case 9u: /* lead_square — classic hollow 50% PolyBLEP square (warm vintage top) */
        p->osc_mode     = SUB_OSC_SQUARE;
        p->pulse_width  = 0.50f;
        p->stereo_width = 0.22f;
        p->cutoff_base  = 300.0f;
        p->bright_oct   = 3.6f;
        p->fenv_oct     = 1.4f;
        p->fenv_atk     = 0.003f;
        p->fenv_dec     = 0.12f;
        p->fenv_sus     = 0.45f;
        p->res_q        = 1.10f;
        p->vel_to_cut   = 1.0f;
        p->drive        = 1.12f;
        p->amp_atk      = 0.004f;
        p->amp_dec      = 0.14f;
        p->amp_sus      = 0.58f;
        p->amp_rel      = 0.09f;
        p->out_gain     = 0.34f;
        break;

    case 10u: /* lead_saw — N2 slice: warm dual-saw brass bloom (Lead & Valves) */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->detune_cents = 8.0f;
        p->stereo_width = 0.46f;
        p->cutoff_base  = 420.0f;
        p->bright_oct   = 4.8f;
        p->fenv_oct     = 3.2f;
        p->fenv_atk     = 0.018f;
        p->fenv_dec     = 0.22f;
        p->fenv_sus     = 0.52f;
        p->res_q        = 1.55f;
        p->vel_to_cut   = 1.8f;
        p->drive        = 1.35f;
        p->amp_atk      = 0.007f;
        p->amp_dec      = 0.16f;
        p->amp_sus      = 0.62f;
        p->amp_rel      = 0.10f;
        p->out_gain     = 0.45f;
        break;

    case 11u: /* lead_pluck — sharp sparkling pick closing fast over clean hollow ringing body */
        p->osc_mode     = SUB_OSC_SAW;
        p->click_mix    = 0.28f;
        p->stereo_width = 0.34f;
        p->cutoff_base  = 280.0f;
        p->bright_oct   = 3.6f;
        p->fenv_oct     = 5.8f;
        p->fenv_atk     = 0.001f;
        p->fenv_dec     = 0.050f;
        p->fenv_sus     = 0.05f;
        p->res_q        = 1.35f;
        p->vel_to_cut   = 1.6f;
        p->drive        = 1.15f;
        p->amp_atk      = 0.0015f;
        p->amp_dec      = 0.13f;
        p->amp_sus      = 0.22f;
        p->amp_rel      = 0.40f;
        p->out_gain     = 1.12f;
        break;

    case 13u: /* lead_supersaw — 5 wide detuned saws (trance / EDM lead) */
        p->osc_mode     = SUB_OSC_SUPERSAW5;
        p->detune_cents = 24.0f;
        p->stereo_width = 0.90f;
        p->cutoff_base  = 860.0f;
        p->bright_oct   = 4.2f;
        p->fenv_oct     = 1.8f;
        p->fenv_atk     = 0.004f;
        p->fenv_dec     = 0.16f;
        p->fenv_sus     = 0.65f;
        p->res_q        = 1.30f;
        p->vel_to_cut   = 1.1f;
        p->drive        = 1.28f;
        p->amp_atk      = 0.005f;
        p->amp_dec      = 0.14f;
        p->amp_sus      = 0.62f;
        p->amp_rel      = 0.22f;
        p->out_gain     = 0.45f;
        break;

    case 14u: /* pad_warm — N2 slice: lush 4-saw stereo ensemble + slow bloom */
        p->osc_mode     = SUB_OSC_UNISON4;
        p->sub_wave     = 1u;
        p->sub_mix      = 0.24f;
        p->detune_cents = 14.0f;
        p->stereo_width = 0.92f;
        p->cutoff_base  = 310.0f;
        p->bright_oct   = 5.4f;
        p->fenv_oct     = 1.9f;
        p->fenv_atk     = 0.22f;
        p->fenv_dec     = 0.60f;
        p->fenv_sus     = 0.65f;
        p->res_q        = 1.55f;
        p->vel_to_cut   = 1.1f;
        p->drive        = 1.18f;
        p->amp_atk      = 0.14f;
        p->amp_dec      = 0.30f;
        p->amp_sus      = 0.68f;
        p->amp_rel      = 0.90f;
        p->out_gain     = 0.70f;
        break;

    case 17u: /* pad_drone — dark sub-heavy driven drone; bright adds buzz */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->sub_wave     = 1u;
        p->sub_mix      = 0.58f;
        p->detune_cents = 10.0f;
        p->stereo_width = 0.72f;
        p->cutoff_base  = 150.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 1.2f;
        p->fenv_atk     = 0.25f;
        p->fenv_dec     = 0.70f;
        p->fenv_sus     = 0.60f;
        p->res_q        = 1.65f;
        p->vel_to_cut   = 0.8f;
        p->drive        = 1.90f;
        p->amp_atk      = 0.18f;
        p->amp_dec      = 0.35f;
        p->amp_sus      = 0.72f;
        p->amp_rel      = 0.90f;
        p->out_gain     = 0.43f;
        break;

    case 18u: /* pad_strings — silky bowed string ensemble; bright adds bow edge */
        p->osc_mode     = SUB_OSC_UNISON4;
        p->detune_cents = 14.0f;
        p->stereo_width = 0.92f;
        p->cutoff_base  = 250.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 1.3f;
        p->fenv_atk     = 0.28f;
        p->fenv_dec     = 0.50f;
        p->fenv_sus     = 0.75f;
        p->res_q        = 1.05f;
        p->vel_to_cut   = 0.9f;
        p->drive        = 1.08f;
        p->amp_atk      = 0.20f;
        p->amp_dec      = 0.25f;
        p->amp_sus      = 0.70f;
        p->amp_rel      = 0.90f;
        p->out_gain     = 0.78f;
        break;

    case 19u: /* pad_atmos — airy, shimmering, evolving ambient bed (wide wind + octave halo) */
        p->osc_mode     = SUB_OSC_UNISON2;
        p->detune_cents = 18.0f;
        p->stereo_width = 0.98f;
        p->air_mix      = 0.56f;
        p->cutoff_base  = 340.0f;
        p->bright_oct   = 4.6f;
        p->fenv_oct     = 1.6f;
        p->fenv_atk     = 0.55f;
        p->fenv_dec     = 0.80f;
        p->fenv_sus     = 0.76f;
        p->res_q        = 1.25f;
        p->vel_to_cut   = 0.8f;
        p->drive        = 1.04f;
        p->amp_atk      = 0.38f;
        p->amp_dec      = 0.40f;
        p->amp_sus      = 0.70f;
        p->amp_rel      = 1.30f;
        p->out_gain     = 0.42f;
        break;

    case 34u: /* odd_swarm — chaotic microtonal drifting swarm (asymmetric wandering saws) */
        p->osc_mode     = SUB_OSC_SWARM3;
        p->detune_cents = 34.0f;
        p->stereo_width = 0.98f;
        p->cutoff_base  = 640.0f;
        p->bright_oct   = 4.8f;
        p->fenv_oct     = 2.0f;
        p->fenv_atk     = 0.025f;
        p->fenv_dec     = 0.30f;
        p->fenv_sus     = 0.65f;
        p->res_q        = 2.35f;
        p->vel_to_cut   = 1.1f;
        p->drive        = 1.48f;
        p->amp_atk      = 0.015f;
        p->amp_dec      = 0.22f;
        p->amp_sus      = 0.66f;
        p->amp_rel      = 0.35f;
        p->out_gain     = 0.38f;
        break;

    case 35u: /* bass_acid — proper TB-303 squelchy resonant acid bass (accented cutoff + drive) */
        p->osc_mode     = SUB_OSC_SAW;
        p->stereo_width = 0.04f;
        p->cutoff_base  = 92.0f;
        p->bright_oct   = 2.6f;
        p->fenv_oct     = 3.7f;
        p->fenv_atk     = 0.001f;
        p->fenv_dec     = 0.110f;
        p->fenv_sus     = 0.00f;
        p->res_q        = 4.60f;
        p->vel_to_cut   = 1.40f;
        p->drive        = 2.35f;
        p->amp_atk      = 0.002f;
        p->amp_dec      = 0.24f;
        p->amp_sus      = 0.68f;
        p->amp_rel      = 0.07f;
        p->out_gain     = 0.72f;
        break;

    case 38u: /* lead_brass — velocity-sensitive horn / synth brass with lip-scoop & swell */
        p->osc_mode       = SUB_OSC_UNISON2;
        p->detune_cents   = 9.0f;
        p->stereo_width   = 0.42f;
        p->air_mix        = 0.08f;
        p->cutoff_base    = 185.0f;
        p->bright_oct     = 3.8f;
        p->fenv_oct       = 4.2f;
        p->fenv_atk       = 0.055f;
        p->fenv_dec       = 0.22f;
        p->fenv_sus       = 0.58f;
        p->res_q          = 2.05f;
        p->vel_to_cut     = 2.10f;
        p->drive          = 1.60f;
        p->pitch_env_semi = -0.45f; /* subtle horn lip-scoop into the pitch */
        p->pitch_env_dec  = 0.032f;
        p->amp_atk        = 0.022f;
        p->amp_dec        = 0.18f;
        p->amp_sus        = 0.74f;
        p->amp_rel        = 0.12f;
        p->out_gain       = 0.58f;
        break;

    case 42u: /* lead_flute — singing breathy flute (embouchure chiff + delayed vibrato + air) */
        p->osc_mode     = SUB_OSC_SINE;
        p->stereo_width = 0.28f;
        p->air_mix      = 0.38f;
        p->cutoff_base  = 2100.0f;
        p->bright_oct   = 2.4f;
        p->fenv_oct     = 0.9f;
        p->fenv_atk     = 0.022f;
        p->fenv_dec     = 0.14f;
        p->fenv_sus     = 0.72f;
        p->res_q        = 0.90f;
        p->vel_to_cut   = 0.9f;
        p->drive        = 1.05f;
        p->amp_atk      = 0.036f;
        p->amp_dec      = 0.16f;
        p->amp_sus      = 0.78f;
        p->amp_rel      = 0.16f;
        p->out_gain     = 0.56f;
        break;

    default:
        break;
    }
}

/* --------------------------------------------------------------------------
 * 2. FM & Modal Presets (8 patches -> voice_fm.c)
 * -------------------------------------------------------------------------- */
void pocki_get_fm_preset(uint16_t patch_idx, PockiFmPreset *p) {
    pocki_memzero(p, sizeof(*p));
    p->fm_mode       = FM_MODE_DUAL;
    p->carrier_ratio = 1.0f;
    p->mod1_ratio    = 2.0f;
    p->mod1_index    = 2.0f;
    p->mod1_sus      = 0.25f;
    p->mod1_dec      = 8.0f;
    p->stereo_width  = 0.40f;
    p->amp_atk       = 0.002f;
    p->amp_dec       = 0.40f;
    p->amp_sus       = 0.25f;
    p->amp_rel       = 0.50f;
    p->out_gain      = 0.68f;

    switch (patch_idx) {
    case 12u: /* lead_keys — bright, glassy DX7 / Wurlitzer FM bark (crisp 7x tine sparkle) */
        p->fm_mode      = FM_MODE_DUAL;
        p->mod1_ratio   = 2.0f;
        p->mod1_index   = 3.8f;
        p->mod1_sus     = 0.42f;
        p->mod1_dec     = 12.0f;
        p->mod2_ratio   = 7.0f;
        p->mod2_index   = 1.15f;
        p->mod2_dec     = 22.0f;
        p->feedback     = 0.16f;
        p->stereo_width = 0.46f;
        p->amp_atk      = 0.0012f;
        p->amp_dec      = 0.24f;
        p->amp_sus      = 0.24f;
        p->amp_rel      = 0.45f;
        p->out_gain     = 0.74f;
        break;

    case 15u: /* pad_bell — glassy C5 bell pad with FM chime strike + crystal sustain */
        p->fm_mode       = FM_MODE_DUAL;
        p->carrier_ratio = 2.0f; /* C5 at 0 semis, matching v1 pad_bell */
        p->mod1_ratio    = 3.5f;
        p->mod1_index    = 2.0f;
        p->mod1_sus      = 0.16f;
        p->mod1_dec      = 10.5f;
        p->mod2_ratio    = 2.0f;
        p->mod2_index    = 0.42f;
        p->mod2_dec      = 2.2f;
        p->stereo_width  = 0.80f;
        p->amp_atk       = 0.012f;
        p->amp_dec       = 0.45f;
        p->amp_sus       = 0.55f;
        p->amp_rel       = 0.90f;
        p->out_gain      = 0.30f;
        break;

    case 21u: /* harp — Starlight FM pluck with instant chime + 3x shimmer & -1 oct sub warmth */
        p->fm_mode      = FM_MODE_DUAL;
        p->one_shot     = 1u;
        p->mod1_ratio   = 2.0f;
        p->mod1_index   = 2.85f;
        p->mod1_sus     = 0.22f;
        p->mod1_dec     = 14.0f;
        p->mod2_ratio   = 3.0f;
        p->mod2_index   = 0.62f;
        p->mod2_dec     = 22.0f;
        p->sub_mix      = 0.18f;
        p->stereo_width = 0.46f;
        p->amp_atk      = 0.0025f;
        p->amp_dec      = 0.52f;
        p->amp_sus      = 0.0f;
        p->amp_rel      = 0.60f;
        p->out_gain     = 0.70f;
        break;

    case 23u: /* pluck_rhodes — warm 1:1 FM bark + bright 14x metallic tine */
        p->fm_mode      = FM_MODE_DUAL;
        p->mod1_ratio   = 1.0f;
        p->mod1_index   = 1.85f;
        p->mod1_sus     = 0.25f;
        p->mod1_dec     = 6.0f;
        p->mod2_ratio   = 14.0f;
        p->mod2_index   = 0.40f;
        p->mod2_dec     = 26.0f;
        p->feedback     = 0.14f;
        p->stereo_width = 0.42f;
        p->amp_atk      = 0.002f;
        p->amp_dec      = 0.48f;
        p->amp_sus      = 0.20f;
        p->amp_rel      = 0.45f;
        p->out_gain     = 0.65f;
        break;

    case 24u: /* pluck_kalimba — thumb piano inharmonic tines + crisp thumbnail tick */
        p->fm_mode      = FM_MODE_MODAL;
        p->one_shot     = 1u;
        p->stereo_width = 0.36f;
        p->amp_atk      = 0.001f;
        p->amp_dec      = 0.90f;
        p->amp_rel      = 0.50f;
        p->out_gain     = 0.68f;
        break;

    case 31u: /* odd_gong — struck inharmonic metal with immediate strike shimmer + bloom */
        p->fm_mode      = FM_MODE_MODAL;
        p->one_shot     = 1u;
        p->stereo_width = 0.84f;
        p->amp_atk      = 0.002f;
        p->amp_dec      = 2.60f;
        p->amp_rel      = 1.20f;
        p->out_gain     = 0.46f;
        break;

    case 32u: /* odd_reverse — reverse FM pluck swelling into sharp cliff stop at 0.80 s */
        p->fm_mode      = FM_MODE_REVERSE;
        p->one_shot     = 1u;
        p->mod1_ratio   = 2.0f;
        p->mod1_index   = 2.9f;
        p->mod1_sus     = 0.22f;
        p->mod1_dec     = 11.0f;
        p->stereo_width = 0.38f;
        p->amp_atk      = 0.02f;
        p->amp_dec      = 0.80f; /* reverse window duration */
        p->amp_rel      = 0.15f;
        p->out_gain     = 0.72f;
        break;

    case 36u: /* bass_fm — iconic DX7 / "Lately" punchy woody rubbery house & garage FM bass */
        p->fm_mode      = FM_MODE_DUAL;
        p->mod1_ratio   = 1.0f;
        p->mod1_index   = 3.90f;
        p->mod1_sus     = 0.22f;
        p->mod1_dec     = 15.0f;
        p->mod2_ratio   = 3.0f;
        p->mod2_index   = 1.55f;
        p->mod2_dec     = 28.0f;
        p->feedback     = 0.28f;
        p->sub_mix      = 0.22f;
        p->stereo_width = 0.16f;
        p->amp_atk      = 0.0012f;
        p->amp_dec      = 0.22f;
        p->amp_sus      = 0.46f;
        p->amp_rel      = 0.09f;
        p->out_gain     = 0.84f;
        break;

    default:
        break;
    }
}

/* --------------------------------------------------------------------------
 * 3. Formant & Additive Presets (11 patches -> voice_formant.c)
 * -------------------------------------------------------------------------- */
void pocki_get_formant_preset(uint16_t patch_idx, PockiFormantPreset *p) {
    pocki_memzero(p, sizeof(*p));
    p->fmt_mode     = FORMANT_MODE_VOWEL;
    p->f1_dark      = 360.0f; p->f2_dark   = 800.0f;  p->f3_dark   = 2400.0f;
    p->f1_bright    = 740.0f; p->f2_bright = 1250.0f; p->f3_bright = 2750.0f;
    p->q1           = 4.5f;   p->q2        = 5.5f;    p->q3        = 4.5f;
    p->detune_cents = 10.0f;
    p->stereo_width = 0.72f;
    p->drive        = 1.35f;
    p->amp_atk      = 0.06f;
    p->amp_dec      = 0.25f;
    p->amp_sus      = 0.68f;
    p->amp_rel      = 0.40f;
    p->out_gain     = 0.70f;

    switch (patch_idx) {
    case 7u: /* bass_neuro — FM growl + talking "yoi" vowel formants + mono sine sub */
        p->fmt_mode     = FORMANT_MODE_VOWEL;
        p->exc_type     = 1u; /* FM growl excitation */
        p->f1_dark      = 280.0f; p->f2_dark   = 620.0f;  p->f3_dark   = 1400.0f;
        p->f1_bright    = 650.0f; p->f2_bright = 1280.0f; p->f3_bright = 2600.0f;
        p->q1           = 3.8f;   p->q2        = 4.8f;    p->q3        = 3.2f;
        p->sub_mix      = 0.44f;
        p->detune_cents = 14.0f;
        p->stereo_width = 0.62f;
        p->drive        = 1.85f;
        p->amp_atk      = 0.005f;
        p->amp_dec      = 0.20f;
        p->amp_sus      = 0.70f;
        p->amp_rel      = 0.10f;
        p->out_gain     = 0.48f;
        break;

    case 16u: /* pad_choir — lush, dark, wide cathedral ensemble "ooh" -> "aah" swell */
        p->fmt_mode     = FORMANT_MODE_VOWEL;
        p->exc_type     = 0u;
        p->f1_dark      = 260.0f; p->f2_dark   = 580.0f;  p->f3_dark   = 2250.0f;
        p->f1_bright    = 640.0f; p->f2_bright = 1080.0f; p->f3_bright = 2620.0f;
        p->q1           = 5.2f;   p->q2        = 6.0f;    p->q3        = 4.2f;
        p->breath_mix   = 0.08f;
        p->detune_cents = 18.0f;
        p->stereo_width = 0.95f;
        p->drive        = 1.12f;
        p->amp_atk      = 0.30f;
        p->amp_dec      = 0.35f;
        p->amp_sus      = 0.72f;
        p->amp_rel      = 1.15f;
        p->out_gain     = 0.38f;
        break;

    case 20u: /* pad_vox — bright, forward solo/synth vocal "ah" -> "ee/eh" formant */
        p->fmt_mode     = FORMANT_MODE_VOWEL;
        p->exc_type     = 0u;
        p->f1_dark      = 520.0f; p->f2_dark   = 1050.0f; p->f3_dark   = 2650.0f;
        p->f1_bright    = 720.0f; p->f2_bright = 2150.0f; p->f3_bright = 3100.0f;
        p->q1           = 6.2f;   p->q2        = 7.4f;    p->q3        = 5.2f;
        p->breath_mix   = 0.24f;
        p->detune_cents = 9.0f;
        p->stereo_width = 0.74f;
        p->drive        = 1.28f;
        p->amp_atk      = 0.065f;
        p->amp_dec      = 0.25f;
        p->amp_sus      = 0.70f;
        p->amp_rel      = 0.75f;
        p->out_gain     = 0.36f;
        break;

    case 25u: /* pluck_stab — 90s rave organ drawbar stab + key click */
        p->fmt_mode     = FORMANT_MODE_ADDITIVE;
        p->one_shot     = 1u;
        p->detune_cents = 6.0f;
        p->stereo_width = 0.56f;
        p->drive        = 1.55f;
        p->amp_atk      = 0.0015f;
        p->amp_dec      = 0.22f;
        p->amp_sus      = 0.0f;
        p->amp_rel      = 0.25f;
        p->out_gain     = 0.82f;
        break;

    case 27u: /* odd_shepard — balanced pure octaves, bright adds upper shimmer */
        p->fmt_mode     = FORMANT_MODE_ADDITIVE;
        p->detune_cents = 4.0f;
        p->stereo_width = 0.66f;
        p->drive        = 1.05f;
        p->amp_atk      = 0.04f;
        p->amp_dec      = 0.20f;
        p->amp_sus      = 0.65f;
        p->amp_rel      = 0.50f;
        p->out_gain     = 0.78f;
        break;

    case 28u: /* odd_just — pure-tuned harmonic 4:5:6:7 barbershop chord */
        p->fmt_mode     = FORMANT_MODE_ADDITIVE;
        p->detune_cents = 3.0f;
        p->stereo_width = 0.70f;
        p->drive        = 1.08f;
        p->amp_atk      = 0.03f;
        p->amp_dec      = 0.20f;
        p->amp_sus      = 0.64f;
        p->amp_rel      = 0.40f;
        p->out_gain     = 0.86f;
        break;

    case 29u: /* odd_throat — buzzing drone + narrow whistling 8th->12th overtone */
        p->fmt_mode     = FORMANT_MODE_VOWEL;
        p->exc_type     = 2u; /* throat buzzing pulse + whistling harmonic SVF */
        p->q1           = 14.0f; p->q2 = 3.2f; p->q3 = 2.0f;
        p->detune_cents = 4.0f;
        p->stereo_width = 0.50f;
        p->drive        = 1.30f;
        p->amp_atk      = 0.06f;
        p->amp_dec      = 0.25f;
        p->amp_sus      = 0.68f;
        p->amp_rel      = 0.40f;
        p->out_gain     = 0.34f;
        break;

    case 33u: /* odd_talk — unmistakable "oo" -> "ah" wah attack sweep */
        p->fmt_mode      = FORMANT_MODE_VOWEL;
        p->exc_type      = 0u;
        p->f1_dark       = 310.0f; p->f2_dark   = 780.0f;  p->f3_dark   = 2200.0f;
        p->f1_bright     = 760.0f; p->f2_bright = 1260.0f; p->f3_bright = 2750.0f;
        p->q1            = 4.2f;   p->q2        = 5.0f;    p->q3        = 3.6f;
        p->env_open_rate = 11.0f;
        p->detune_cents  = 6.0f;
        p->stereo_width  = 0.52f;
        p->drive         = 1.25f;
        p->amp_atk       = 0.006f;
        p->amp_dec       = 0.18f;
        p->amp_sus       = 0.68f;
        p->amp_rel       = 0.18f;
        p->out_gain      = 0.42f;
        break;

    case 37u: /* pad_shimmer — crystalline detuned octave-bloom ambient pad (+12/+19/+24st halo) */
        p->fmt_mode     = FORMANT_MODE_ADDITIVE;
        p->breath_mix   = 0.24f;
        p->detune_cents = 12.0f;
        p->stereo_width = 0.98f;
        p->drive        = 1.04f;
        p->amp_atk      = 0.32f;
        p->amp_dec      = 0.35f;
        p->amp_sus      = 0.74f;
        p->amp_rel      = 1.35f;
        p->out_gain     = 1.05f;
        break;

    case 39u: /* lead_muted — Harmon-mute nasal jazz/lofi trumpet */
        p->fmt_mode      = FORMANT_MODE_VOWEL;
        p->exc_type      = 0u;
        p->f1_dark       = 900.0f;  p->f2_dark   = 1850.0f; p->f3_dark   = 3100.0f;
        p->f1_bright     = 1250.0f; p->f2_bright = 2500.0f; p->f3_bright = 3900.0f;
        p->q1            = 6.8f;    p->q2        = 7.5f;    p->q3        = 5.5f;
        p->env_open_rate = 18.0f;
        p->breath_mix    = 0.07f;
        p->detune_cents  = 4.0f;
        p->stereo_width  = 0.36f;
        p->drive         = 1.40f;
        p->amp_atk       = 0.014f;
        p->amp_dec       = 0.16f;
        p->amp_sus       = 0.70f;
        p->amp_rel       = 0.10f;
        p->out_gain      = 0.44f;
        break;

    case 41u: /* lead_organ — sustaining Hammond B3 drawbar organ + 3rd-harm key click + rotary */
        p->fmt_mode     = FORMANT_MODE_ADDITIVE;
        p->detune_cents = 5.0f;
        p->stereo_width = 0.80f;
        p->drive        = 1.58f;
        p->amp_atk      = 0.002f;
        p->amp_dec      = 0.10f;
        p->amp_sus      = 0.80f;
        p->amp_rel      = 0.055f;
        p->out_gain     = 0.72f;
        break;

    default:
        break;
    }
}

/* --------------------------------------------------------------------------
 * Custom Synth Patch (patch_idx == 43): 13 user-sculptable parameters
 * -------------------------------------------------------------------------- */
void pocki_custom_patch_init(PockiCustomPatch *cp) {
    if (!cp) return;
    cp->p[POCKI_CP_WAVE]      = 0.0f;  /* 0=SAW, 1=SQR, 2=TRI, 3=SINE, 4=SUPER, 5=PULSE */
    cp->p[POCKI_CP_SUB]       = 0.25f;
    cp->p[POCKI_CP_DETUNE]    = 0.20f;
    cp->p[POCKI_CP_CUTOFF]    = 0.65f;
    cp->p[POCKI_CP_RESO]      = 0.25f;
    cp->p[POCKI_CP_ENV_AMT]   = 0.45f;
    cp->p[POCKI_CP_ATTACK]    = 0.05f;
    cp->p[POCKI_CP_DECAY]     = 0.35f;
    cp->p[POCKI_CP_SUSTAIN]   = 0.65f;
    cp->p[POCKI_CP_RELEASE]   = 0.30f;
    cp->p[POCKI_CP_LFO_RATE]  = 0.35f;
    cp->p[POCKI_CP_LFO_DEPTH] = 0.00f;
    cp->p[POCKI_CP_DRIVE]     = 0.15f;
}

void pocki_get_custom_sub_preset(const PockiCustomPatch *cp, PockiSubPreset *p,
                                 float *out_lfo_hz, float *out_lfo_depth) {
    pocki_memzero(p, sizeof(*p));
    float wave_f   = cp ? pocki_clampf(cp->p[POCKI_CP_WAVE], 0.0f, 5.0f) : 0.0f;
    int   wave_i   = (int)(wave_f + 0.5f);
    float sub      = cp ? pocki_clampf(cp->p[POCKI_CP_SUB], 0.0f, 1.0f) : 0.25f;
    float detune   = cp ? pocki_clampf(cp->p[POCKI_CP_DETUNE], 0.0f, 1.0f) : 0.20f;
    float cutoff   = cp ? pocki_clampf(cp->p[POCKI_CP_CUTOFF], 0.0f, 1.0f) : 0.65f;
    float reso     = cp ? pocki_clampf(cp->p[POCKI_CP_RESO], 0.0f, 1.0f) : 0.25f;
    float env_amt  = cp ? pocki_clampf(cp->p[POCKI_CP_ENV_AMT], 0.0f, 1.0f) : 0.45f;
    float atk      = cp ? pocki_clampf(cp->p[POCKI_CP_ATTACK], 0.0f, 1.0f) : 0.05f;
    float dec      = cp ? pocki_clampf(cp->p[POCKI_CP_DECAY], 0.0f, 1.0f) : 0.35f;
    float sus      = cp ? pocki_clampf(cp->p[POCKI_CP_SUSTAIN], 0.0f, 1.0f) : 0.65f;
    float rel      = cp ? pocki_clampf(cp->p[POCKI_CP_RELEASE], 0.0f, 1.0f) : 0.30f;
    float lfo_rate = cp ? pocki_clampf(cp->p[POCKI_CP_LFO_RATE], 0.0f, 1.0f) : 0.35f;
    float lfo_dep  = cp ? pocki_clampf(cp->p[POCKI_CP_LFO_DEPTH], 0.0f, 1.0f) : 0.0f;
    float drive    = cp ? pocki_clampf(cp->p[POCKI_CP_DRIVE], 0.0f, 1.0f) : 0.15f;

    /* Oscillator topology selection + stereo unison when detune > 0 */
    p->pulse_width = 0.50f;
    if (wave_i == 0) {
        p->osc_mode = (detune > 0.04f) ? SUB_OSC_UNISON2 : SUB_OSC_SAW;
    } else if (wave_i == 1) {
        p->osc_mode = (detune > 0.04f) ? SUB_OSC_HOOVER3 : SUB_OSC_SQUARE;
        p->pulse_width = 0.50f;
    } else if (wave_i == 2) {
        p->osc_mode = SUB_OSC_TRI;
    } else if (wave_i == 3) {
        p->osc_mode = SUB_OSC_SINE;
    } else if (wave_i == 4) {
        p->osc_mode = SUB_OSC_SUPERSAW5;
    } else {
        p->osc_mode = (detune > 0.04f) ? SUB_OSC_HOOVER3 : SUB_OSC_SQUARE;
        p->pulse_width = 0.24f;
    }

    p->sub_wave     = (sub > 0.02f) ? ((wave_i == 1 || wave_i == 5) ? 2u : 1u) : 0u;
    p->sub_mix      = sub * 0.72f;
    p->detune_cents = 1.5f + detune * 34.0f;
    p->stereo_width = (p->osc_mode == SUB_OSC_SUPERSAW5) ? (0.45f + detune * 0.50f) : (detune * 0.85f);

    /* Filter: 90 Hz -> 14.5 kHz log sweep + musical resonance + envelope depth */
    p->cutoff_base  = 90.0f * pocki_exp2f(cutoff * 7.33f);
    p->bright_oct   = 2.2f;
    p->fenv_oct     = env_amt * 5.2f;
    p->fenv_atk     = 0.002f + atk * atk * 0.65f;
    p->fenv_dec     = 0.045f + dec * dec * 1.85f;
    p->fenv_sus     = 0.08f + sus * 0.55f;
    p->res_q        = 0.72f + reso * reso * 5.2f;
    p->vel_to_cut   = 0.9f;

    /* Amp ADSR: responsive exponential curves */
    p->amp_atk      = 0.002f + atk * atk * 1.40f;
    p->amp_dec      = 0.040f + dec * dec * 2.20f;
    p->amp_sus      = 0.05f + sus * 0.95f;
    p->amp_rel      = 0.025f + rel * rel * 2.40f;
    p->one_shot     = 0u;

    /* Character saturation + normalized gain */
    p->drive        = 1.0f + drive * drive * 4.2f;
    p->out_gain     = 0.56f / (1.0f + drive * 0.30f);

    if (out_lfo_hz)    *out_lfo_hz    = 0.30f * pocki_exp2f(lfo_rate * 5.4f); /* 0.3..12.7 Hz */
    if (out_lfo_depth) *out_lfo_depth = lfo_dep;
}
