/*
 * native/tests/test_dsp.c — Native C Unit Tests for Pockimusi DSP Core (Phase N1)
 *
 * Verifies DSP math accuracy, zero-NaN stability, exact sample-offset event
 * scheduling, voice stealing & per-track budget, register-preserving pitch
 * glide, drum/choke/sidechain behavior, brickwall limiter ceiling, track FX +
 * reset tail clearing, seqlock telemetry, and bit-exact determinism.
 */

#define _POSIX_C_SOURCE 199309L
#include "pockidsp.h"
#include "../src/dsp_math.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double test_now_sec(void) {
#if defined(CLOCK_MONOTONIC)
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#else
    return (double)clock() / (double)CLOCKS_PER_SEC;
#endif
}

#define SR 44100.0f
#define LIMITER_LOOKAHEAD 96

static int g_pass = 0;
static int g_fail = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "  FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        return 0; \
    } \
} while (0)

static PockiEngine *alloc_engine(uint32_t seed) {
    size_t sz = pocki_mem_size();
    PockiEngine *eng = (PockiEngine *)calloc(1, sz);
    if (!eng) return NULL;
    if (!pocki_init(eng, SR, seed)) {
        free(eng);
        return NULL;
    }
    return eng;
}

static PockiNoteOpts default_opts(int8_t reg_oct) {
    PockiNoteOpts o;
    memset(&o, 0, sizeof(o));
    o.attack_sec = 0.005f;
    o.release_sec = 0.05f;
    o.glide_from = 0.0f / 0.0f;
    o.glide_rate = 18.0f;
    o.bright = 0.8f;
    o.move = 0.2f;
    o.register_oct = reg_oct;
    return o;
}

static int is_finite_buf(const float *buf, uint32_t frames) {
    for (uint32_t i = 0; i < frames * 2u; i++) {
        if (!isfinite(buf[i])) return 0;
    }
    return 1;
}

static float peak_buf(const float *buf, uint32_t frames) {
    float p = 0.0f;
    for (uint32_t i = 0; i < frames * 2u; i++) {
        float a = fabsf(buf[i]);
        if (a > p) p = a;
    }
    return p;
}

/* 1. Freestanding dsp_math.h accuracy vs libm */
static int test_dsp_math_accuracy(void) {
    for (int i = -100; i <= 100; i++) {
        float x = (float)i * 0.13f;
        CHECK(fabsf(pocki_sinf(x) - sinf(x)) < 1e-4f, "pocki_sinf accuracy");
        CHECK(fabsf(pocki_cosf(x) - cosf(x)) < 1e-4f, "pocki_cosf accuracy");
    }
    for (int i = -48; i <= 48; i++) {
        float semis = (float)i;
        float got = pocki_semis_to_hz(semis, 261.625565f);
        float ref = 261.625565f * exp2f(semis / 12.0f);
        CHECK(fabsf(got - ref) / ref < 1e-4f, "pocki_semis_to_hz accuracy");
    }
    for (int i = 1; i <= 100; i++) {
        float x = (float)i * 0.073f;
        CHECK(fabsf(pocki_sqrtf(x) - sqrtf(x)) < 1e-5f, "pocki_sqrtf accuracy");
    }
    CHECK(pocki_sqrtf(0.0f) == 0.0f && pocki_sqrtf(-1.0f) == 0.0f, "pocki_sqrtf edge cases");
    CHECK(fabsf(pocki_tanhf(0.0f)) < 1e-6f, "pocki_tanhf(0)");
    CHECK(pocki_tanhf(10.0f) == 1.0f && pocki_tanhf(-10.0f) == -1.0f, "pocki_tanhf saturation");
    /* Verify tiny-negative expf precision (multiplied 44100x in decay envelopes) */
    CHECK(fabsf(pocki_expf(0.0f) - 1.0f) < 1e-6f, "pocki_expf(0) exact");
    {
        float dm = pocki_expf(-3.5f / 44100.0f);
        float dm_ref = expf(-3.5f / 44100.0f);
        CHECK(fabsf(dm - dm_ref) < 1e-6f, "pocki_expf tiny negative precision");
        float acc = 1.0f;
        for (int i = 0; i < 44100; i++) acc *= dm;
        CHECK(fabsf(acc - expf(-3.5f)) < 0.005f, "pocki_expf 1s recursive decay drift < 0.005");
    }
    for (int i = 1; i <= 40; i++) {
        float x = (float)i * 0.37f;
        CHECK(fabsf(pocki_log2f(x) - log2f(x)) < 1e-4f, "pocki_log2f accuracy");
    }
    return 1;
}

/* 2. Idle engine produces exact digital silence & advances sample_pos */
static int test_idle_silence(void) {
    PockiEngine *eng = alloc_engine(42u);
    CHECK(eng != NULL, "alloc_engine");
    float buf[512 * 2];
    pocki_render(eng, buf, 512u);
    CHECK(is_finite_buf(buf, 512u), "finite idle");
    CHECK(peak_buf(buf, 512u) == 0.0f, "exact idle silence");

    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.sample_pos == 512u, "sample_pos advanced");
    CHECK(t.active_voices == 0u, "zero active voices");
    CHECK(t.master_peak_l == 0.0f && t.master_peak_r == 0.0f, "zero peak meters");
    free(eng);
    return 1;
}

/* 3. Note-on -> sustain -> note-off -> full release back to silence */
static int test_note_lifecycle(void) {
    PockiEngine *eng = alloc_engine(101u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.attack_sec = 0.005f;
    opts.release_sec = 0.04f;
    CHECK(pocki_cmd_note_on(eng, 0u, 1u, 1u, 10u, 0.0f, 0.9f, &opts), "note_on push");

    float buf[256 * 2];
    float peak_on = 0.0f;
    for (int b = 0; b < 10; b++) {
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "finite during sustain");
        float p = peak_buf(buf, 256u);
        if (p > peak_on) peak_on = p;
    }
    CHECK(peak_on > 0.05f, "audible sustain");

    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 1u, "1 active voice during sustain");
    CHECK(t.track_rms[0] > 0.01f, "track 1 rms active");

    CHECK(pocki_cmd_note_off(eng, 0u, 1u, 0.0f), "note_off push");
    for (int b = 0; b < 25; b++) {
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "finite during release");
    }
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "voice released cleanly");
    CHECK(peak_buf(buf, 256u) < 1e-4f, "silent after release");
    free(eng);
    return 1;
}

/* 4. Sample-accurate timestamp scheduling (exact sample offset) */
static int test_sample_accurate_offset(void) {
    PockiEngine *eng = alloc_engine(7u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    const uint64_t target_sample = 137u;
    CHECK(pocki_cmd_note_on(eng, target_sample, 1u, 1u, 10u, 0.0f, 0.9f, &opts), "scheduled note_on");

    float buf[512 * 2];
    pocki_render(eng, buf, 512u);
    CHECK(is_finite_buf(buf, 512u), "finite");

    uint32_t expected = (uint32_t)target_sample + LIMITER_LOOKAHEAD;
    for (uint32_t i = 0; i < expected; i++) {
        CHECK(buf[i * 2u] == 0.0f && buf[i * 2u + 1u] == 0.0f, "silent before exact scheduled sample");
    }
    float first = fmaxf(fabsf(buf[expected * 2u]), fabsf(buf[expected * 2u + 1u]));
    CHECK(first > 1e-4f, "signal starts at exact target_sample + limiter_lookahead");
    free(eng);
    return 1;
}

/* 5. Out-of-order timestamps + immediate (at_sample == 0) live preemption */
static int test_out_of_order_and_immediate(void) {
    PockiEngine *eng = alloc_engine(9u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;

    /* Push future note at sample 300, THEN earlier note at sample 100 */
    CHECK(pocki_cmd_note_on(eng, 300u, 2u, 2u, 10u, 7.0f, 0.8f, &opts), "push future 300");
    CHECK(pocki_cmd_note_on(eng, 100u, 1u, 1u, 10u, 0.0f, 0.8f, &opts), "push earlier 100");

    float buf[200 * 2];
    pocki_render(eng, buf, 200u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 1u, "only earlier sample-100 voice fired by frame 200");

    /* Now fire an immediate (at_sample = 0) live note before sample 300 arrives */
    CHECK(pocki_cmd_note_on(eng, 0u, 3u, 3u, 10u, 12.0f, 0.8f, &opts), "push immediate live note");
    pocki_render(eng, buf, 50u); /* now at sample 250 */
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 2u, "immediate live note preempted pending sample-300 note");

    pocki_render(eng, buf, 100u); /* now at sample 350 */
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 3u, "pending sample-300 note fired on schedule");
    free(eng);
    return 1;
}

/* 6. Per-track voice budget & voice stealing under polyphonic overload */
static int test_voice_budget_and_stealing(void) {
    PockiEngine *eng = alloc_engine(12u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.voice_budget = 3u;
    for (uint32_t i = 1u; i <= 8u; i++) {
        CHECK(pocki_cmd_note_on(eng, 0u, i, 1u, 14u, (float)i, 0.7f, &opts), "push budgeted note");
    }
    float buf[128 * 2];
    pocki_render(eng, buf, 128u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 3u, "per-track voice budget capped at 3");

    /* Overload all 32 voices on track 2 with unlimited budget */
    opts.voice_budget = 0u;
    for (uint32_t i = 100u; i < 145u; i++) {
        CHECK(pocki_cmd_note_on(eng, 0u, i, 2u, 10u, (float)(i % 12u), 0.7f, &opts), "push overload");
    }
    pocki_render(eng, buf, 128u);
    CHECK(is_finite_buf(buf, 128u), "finite under voice stealing");
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 32u, "voice pool capped cleanly at 32");
    free(eng);
    return 1;
}

/* 7. Pitch glide, instant jump & octave register preservation */
static int test_pitch_glide_and_register(void) {
    PockiEngine *eng = alloc_engine(21u);
    CHECK(eng != NULL, "alloc_engine");
    /* Use sine bass (patch 2, register C3 -> ~130.8 Hz for semis=0) */
    PockiNoteOpts opts = default_opts(3);
    opts.no_attack = 1u;
    opts.bright = 1.0f;
    CHECK(pocki_cmd_note_on(eng, 0u, 1u, 1u, 2u, 0.0f, 0.9f, &opts), "note_on C3");

    /* Measure zero-crossings over 0.25s at C3 (~130.8 Hz -> ~65 crossings) */
    const uint32_t N = 11025u;
    float *buf = (float *)calloc(N * 2u, sizeof(float));
    CHECK(buf != NULL, "alloc buf");
    pocki_render(eng, buf, 256u); /* skip lookahead */
    pocki_render(eng, buf, N);
    int zc_low = 0;
    for (uint32_t i = 1; i < N; i++) {
        if ((buf[(i - 1u) * 2u] <= 0.0f) && (buf[i * 2u] > 0.0f)) zc_low++;
    }
    /* C3 = 130.81 Hz -> 32.7 rising crossings in 0.25s */
    CHECK(zc_low >= 28 && zc_low <= 38, "C3 frequency matches register_oct=3");

    /* Instant jump +12 semis -> C4 (~261.6 Hz -> ~65 rising crossings in 0.25s) */
    CHECK(pocki_cmd_voice_pitch(eng, 0u, 1u, 12.0f, 0.0f, 1u), "instant pitch jump +12");
    pocki_render(eng, buf, 256u);
    pocki_render(eng, buf, N);
    int zc_high = 0;
    for (uint32_t i = 1; i < N; i++) {
        if ((buf[(i - 1u) * 2u] <= 0.0f) && (buf[i * 2u] > 0.0f)) zc_high++;
    }
    CHECK(zc_high >= 58 && zc_high <= 72, "C4 frequency preserved register_oct=3 after pitch command");

    free(buf);
    free(eng);
    return 1;
}

/* 8. Drum trigger, open-hat choke, choke_track & kick sidechain PUMP */
static int test_drums_choke_and_pump(void) {
    PockiEngine *eng = alloc_engine(33u);
    CHECK(eng != NULL, "alloc_engine");
    float buf[256 * 2];

    /* Trigger open hat (idx 15) then choke it with closed hat (idx 13) */
    CHECK(pocki_cmd_drum(eng, 0u, 1u, 15u, 0.0f, 0.9f, 1.0f, 1.0f), "open hat");
    pocki_render(eng, buf, 256u);
    CHECK(pocki_cmd_drum(eng, 0u, 1u, 13u, 0.0f, 0.9f, 1.0f, 1.0f), "closed hat choke");
    for (int i = 0; i < 20; i++) pocki_render(eng, buf, 256u); /* ~116 ms */
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "open hat choked and finished quickly");

    /* Configure HARD pump (level 4) on track 2, fire kick on track 1 */
    CHECK(pocki_cmd_track_mix(eng, 2u, 0.8f, 0.0f, 0u, 4u), "set HARD pump track 2");
    CHECK(pocki_cmd_drum(eng, 0u, 1u, 1u, 0.0f, 1.0f, 1.0f, 1.0f), "kick on track 1");
    pocki_render(eng, buf, 128u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.pump_now[1] < 0.30f, "kick ducked track 2 pump gain");
    CHECK(t.pump_now[0] > 0.99f, "kick did not duck its own track 1");

    /* Choke track 1 immediately */
    CHECK(pocki_cmd_choke_track(eng, 0u, 1u, 0.01f), "choke_track");
    for (int i = 0; i < 6; i++) pocki_render(eng, buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "choke_track killed kick cleanly");
    free(eng);
    return 1;
}

/* 9. Brickwall limiter ceiling under 32 simultaneous loud voices */
static int test_limiter_ceiling(void) {
    PockiEngine *eng = alloc_engine(55u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.bright = 1.0f;
    for (uint32_t i = 1u; i <= 32u; i++) {
        CHECK(pocki_cmd_note_on(eng, 0u, i, (uint8_t)((i % 4u) + 1u), 13u,
                                (float)(i % 12u), 1.0f, &opts), "loud voice");
    }
    CHECK(pocki_cmd_master(eng, 1.0f, 1.0f, 120.0f, 1u, 0.0f, 0u), "master full");

    float buf[256 * 2];
    float max_p = 0.0f;
    for (int b = 0; b < 30; b++) {
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "finite under 32 loud voices");
        float p = peak_buf(buf, 256u);
        if (p > max_p) max_p = p;
    }
    CHECK(max_p > 0.5f && max_p <= 0.97f, "brickwall limiter held ceiling <= 0.97");
    free(eng);
    return 1;
}

/* 10. Track FX (echo + space) tails & pocki_reset clears all tails */
static int test_fx_and_reset(void) {
    PockiEngine *eng = alloc_engine(77u);
    CHECK(eng != NULL, "alloc_engine");
    CHECK(pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_ECHO, 1u, 0.7f), "echo on");
    CHECK(pocki_cmd_track_fx(eng, 1u, 1u, POCKI_FX_SPACE, 1u, 0.8f), "space on");
    CHECK(pocki_cmd_drum(eng, 0u, 1u, 7u, 0.0f, 1.0f, 0.5f, 1.0f), "snare into echo+space");

    float buf[512 * 2];
    for (int b = 0; b < 25; b++) pocki_render(eng, buf, 512u); /* ~290 ms */
    CHECK(peak_buf(buf, 512u) > 0.001f, "reverb/echo tail ringing");

    pocki_reset(eng);
    pocki_render(eng, buf, 512u);
    pocki_render(eng, buf, 512u);
    CHECK(peak_buf(buf, 512u) == 0.0f, "pocki_reset cleared all voices and delay/reverb tails");
    free(eng);
    return 1;
}

/* 11. Xrun counter & telemetry */
static int test_telemetry_xruns(void) {
    PockiEngine *eng = alloc_engine(88u);
    CHECK(eng != NULL, "alloc_engine");
    pocki_record_xrun(eng);
    pocki_record_xrun(eng);
    pocki_record_xrun(eng);
    float buf[64 * 2];
    pocki_render(eng, buf, 64u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.xruns == 3u, "xruns telemetry updated");
    free(eng);
    return 1;
}

/* 12. Bit-exact deterministic rendering across two engines with the same seed */
static int test_determinism(void) {
    PockiEngine *a = alloc_engine(12345u);
    PockiEngine *b = alloc_engine(12345u);
    CHECK(a != NULL && b != NULL, "alloc two engines");

    pocki_bench_setup(a);
    pocki_bench_setup(b);
    pocki_cmd_drum(a, 100u, 1u, 7u, 0.0f, 0.9f, 1.0f, 0.8f);
    pocki_cmd_drum(b, 100u, 1u, 7u, 0.0f, 0.9f, 1.0f, 0.8f);

    float ba[256 * 2], bb[256 * 2];
    for (int i = 0; i < 16; i++) {
        pocki_render(a, ba, 256u);
        pocki_render(b, bb, 256u);
        CHECK(memcmp(ba, bb, sizeof(ba)) == 0, "bit-exact deterministic render");
    }
    free(a);
    free(b);
    return 1;
}

/* 13. pocki_cmd_cancel_future strips queued future events >= cutoff without touching earlier ones */
static int test_cancel_future(void) {
    PockiEngine *eng = alloc_engine(64u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;

    /* Queue two future notes: sample 100 (keep) and sample 400 (cancel) */
    CHECK(pocki_cmd_note_on(eng, 100u, 1u, 1u, 10u, 0.0f, 0.8f, &opts), "queue 100");
    CHECK(pocki_cmd_note_on(eng, 400u, 2u, 2u, 10u, 7.0f, 0.8f, &opts), "queue 400");
    CHECK(pocki_cmd_cancel_future(eng, 250u), "cancel >= 250");

    float buf[512 * 2];
    pocki_render(eng, buf, 512u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 1u, "only sample-100 note fired; sample-400 note was cancelled");
    free(eng);
    return 1;
}

/* 14. pocki_render_i16 produces valid non-silent stereo int16 matching float core */
static int test_render_i16(void) {
    PockiEngine *eng = alloc_engine(71u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(3);
    opts.no_attack = 1u;
    CHECK(pocki_cmd_note_on(eng, 0u, 1u, 1u, 1u, 0.0f, 0.9f, &opts), "note_on bass_saw");

    int16_t buf[256 * 2];
    int peak = 0;
    for (int b = 0; b < 6; b++) {
        pocki_render_i16(eng, buf, 256u);
        for (int i = 0; i < 256 * 2; i++) {
            int a = buf[i] < 0 ? -buf[i] : buf[i];
            if (a > peak) peak = a;
        }
    }
    CHECK(peak > 1000 && peak <= 32767, "render_i16 produced clean stereo PCM");
    free(eng);
    return 1;
}

/* 15. N2 vertical slice: all 6 showcase sounds + true stereo width on reese & pad_warm */
static int test_n2_vertical_slice(void) {
    const uint16_t patches[4] = { 1u, 5u, 10u, 14u }; /* bass_saw, bass_reese, lead_saw, pad_warm */
    const int8_t   regs[4]    = { 3,  3,  4,   4   };
    const int      want_wide[4] = { 0, 1, 1, 1 };

    float buf[256 * 2];
    for (int k = 0; k < 4; k++) {
        PockiEngine *eng = alloc_engine(200u + (uint32_t)k);
        CHECK(eng != NULL, "alloc_engine");
        PockiNoteOpts opts = default_opts(regs[k]);
        opts.bright = 0.7f;
        opts.move = 0.6f;
        CHECK(pocki_cmd_note_on(eng, 0u, 1u, 1u, patches[k], 0.0f, 0.9f, &opts), "slice note_on");

        float pk = 0.0f;
        float lr_diff = 0.0f;
        for (int b = 0; b < 14; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "slice finite");
            float p = peak_buf(buf, 256u);
            if (p > pk) pk = p;
            for (int i = 0; i < 256; i++) {
                float d = fabsf(buf[i * 2] - buf[i * 2 + 1]);
                if (d > lr_diff) lr_diff = d;
            }
        }
        CHECK(pk > 0.04f && pk <= 0.97f, "slice patch audible and bounded");
        if (want_wide[k]) {
            CHECK(lr_diff > 0.01f, "unison slice patch has genuine stereo width (L != R)");
        }
        free(eng);
    }

    /* N2 showcase drums: kick_909 (2), snare_analog (7), hat_closed (13) */
    const uint16_t drums[3] = { 2u, 7u, 13u };
    for (int k = 0; k < 3; k++) {
        PockiEngine *eng = alloc_engine(300u + (uint32_t)k);
        CHECK(eng != NULL, "alloc_engine");
        CHECK(pocki_cmd_drum(eng, 0u, 1u, drums[k], 0.0f, 0.95f, 1.0f, 0.9f), "slice drum");
        float pk = 0.0f;
        for (int b = 0; b < 8; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "slice drum finite");
            float p = peak_buf(buf, 256u);
            if (p > pk) pk = p;
        }
        CHECK(pk > 0.05f && pk <= 0.97f, "slice drum audible and bounded");
        free(eng);
    }
    return 1;
}

/* 16. Denormal protection: 60s silent tail decays to exact 0.0 with zero CPU blow-up */
static int test_denormal_silent_tail(void) {
    PockiEngine *eng = alloc_engine(401u);
    CHECK(eng != NULL, "alloc_engine");
    pocki_bench_setup(eng);

    float buf[256 * 2];
    const uint32_t blocks_2s = (uint32_t)((2.0f * SR) / 256.0f);
    double t0 = test_now_sec();
    for (uint32_t b = 0; b < blocks_2s; b++) pocki_render(eng, buf, 256u);
    double active_per_s = (test_now_sec() - t0) / 2.0;

    /* Release all 24 voices */
    for (uint32_t vid = 1u; vid <= 24u; vid++) {
        CHECK(pocki_cmd_note_off(eng, 0u, vid, 0.0f), "release bench voice");
    }

    /* Render 55s to let reverb/echo tails fully decay, then time final 5s (60s total) */
    const uint32_t blocks_55s = (uint32_t)((55.0f * SR) / 256.0f);
    const uint32_t blocks_5s  = (uint32_t)((5.0f * SR) / 256.0f);
    for (uint32_t b = 0; b < blocks_55s; b++) pocki_render(eng, buf, 256u);

    double t1 = test_now_sec();
    float tail_pk = 0.0f;
    for (uint32_t b = 0; b < blocks_5s; b++) {
        pocki_render(eng, buf, 256u);
        float p = peak_buf(buf, 256u);
        if (p > tail_pk) tail_pk = p;
    }
    double silent_per_s = (test_now_sec() - t1) / 5.0;

    CHECK(tail_pk == 0.0f, "silent tail decayed to exact 0.0 (no lingering subnormals)");
    CHECK(silent_per_s <= active_per_s * 1.25 + 0.002,
          "silent tail cost stayed <= active 24-voice cost (no denormal blow-up)");
    free(eng);
    return 1;
}

/* 17. Pending queue strict FIFO order at equal timestamps + due pending before new immediate */
static int test_pending_fifo_order(void) {
    PockiEngine *eng = alloc_engine(402u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.release_sec = 0.01f;

    /* Case A: note_on then note_off queued at the exact same future sample 128 -> note_off wins cleanly */
    CHECK(pocki_cmd_note_on(eng, 128u, 1u, 1u, 10u, 0.0f, 0.9f, &opts), "on @ 128");
    CHECK(pocki_cmd_note_off(eng, 128u, 1u, 0.005f), "off @ 128");

    /* Case A2: 3 commands A,B,C at identical sample 128 (on, off, on) -> swap-remove would run A,C,B
     * leaving voice 3 OFF; strict FIFO runs A,B,C leaving voice 3 sounding! */
    CHECK(pocki_cmd_note_on(eng, 128u, 3u, 1u, 10u, 4.0f, 0.9f, &opts), "A: on v3 @ 128");
    CHECK(pocki_cmd_note_off(eng, 128u, 3u, 0.005f), "B: off v3 @ 128");
    CHECK(pocki_cmd_note_on(eng, 128u, 3u, 1u, 10u, 4.0f, 0.9f, &opts), "C: on v3 @ 128");

    /* Case B: pending note_on queued for sample 256, then later immediate note_off (at_sample=0)
     * pushed right when sample_pos == 256 -> pending note_on runs FIRST, then immediate note_off! */
    CHECK(pocki_cmd_note_on(eng, 256u, 2u, 2u, 10u, 7.0f, 0.9f, &opts), "pending on @ 256");

    float buf[256 * 2];
    pocki_render(eng, buf, 256u); /* sample_pos is now 256; v1 released @ 128, v3 still active */
    CHECK(pocki_cmd_note_off(eng, 0u, 2u, 0.005f), "immediate off @ sample 256");

    for (int i = 0; i < 6; i++) pocki_render(eng, buf, 256u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 1u, "strict FIFO: v1 & v2 released, v3 (A,B,C) still active");
    CHECK(pocki_cmd_note_off(eng, 0u, 3u, 0.005f), "release v3");
    for (int i = 0; i < 6; i++) pocki_render(eng, buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "v3 released cleanly");
    free(eng);
    return 1;
}

/* 18. Command drop telemetry when SPSC ring overflows */
static int test_cmd_drops_telemetry(void) {
    PockiEngine *eng = alloc_engine(403u);
    CHECK(eng != NULL, "alloc_engine");
    int ok_count = 0, drop_count = 0;
    for (int i = 0; i < 520; i++) {
        if (pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u)) ok_count++;
        else drop_count++;
    }
    CHECK(ok_count == 512 && drop_count == 8, "512 ring capacity and 8 drops reported");
    float buf[64 * 2];
    pocki_render(eng, buf, 64u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.cmd_drops == 8u, "telemetry.cmd_drops recorded 8 dropped commands");
    free(eng);
    return 1;
}

/* 19. Immediate note_off cancels a future pending note_on (no stuck note on stop/mute) */
static int test_note_off_cancels_pending_note_on(void) {
    PockiEngine *eng = alloc_engine(404u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.release_sec = 0.05f;

    /* Schedule pad_warm (patch 19) 900 samples ahead + queued pitch automation, then immediate note_off */
    CHECK(pocki_cmd_note_on(eng, 900u, 11u, 1u, 19u, 0.0f, 0.9f, &opts), "future note_on @ 900");
    CHECK(pocki_cmd_voice_pitch(eng, 950u, 11u, 7.0f, 18.0f, 0u), "future pitch @ 950");

    /* Render 1 block (256 < 900) so the future note_on sits in pending[] */
    float buf[256 * 2];
    pocki_render(eng, buf, 256u);

    /* Now stop / release immediately (at_sample = 0) while note_on is still pending */
    CHECK(pocki_cmd_note_off(eng, 0u, 11u, 0.0f), "immediate note_off");

    /* Also test both pushed in the same block (before draining) */
    CHECK(pocki_cmd_note_on(eng, 1200u, 12u, 1u, 19u, 4.0f, 0.9f, &opts), "same-block future note_on");
    CHECK(pocki_cmd_note_off(eng, 0u, 12u, 0.0f), "same-block immediate note_off");

    /* Render 1 second -> neither voice may ever sound or remain active */
    float max_pk = 0.0f;
    for (int i = 0; i < 180; i++) {
        pocki_render(eng, buf, 256u);
        float p = peak_buf(buf, 256u);
        if (p > max_pk) max_pk = p;
    }
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "zero stuck voices after immediate note_off of pending note_on");
    CHECK(max_pk == 0.0f, "cancelled pending note_ons never produced audio");
    free(eng);
    return 1;
}

/* 20. cancel_future preserves future NOTE_OFF of active/pre-cut voices while dropping NOTE_ON/DRUM */
static int test_cancel_future_preserves_note_offs(void) {
    PockiEngine *eng = alloc_engine(405u);
    CHECK(eng != NULL, "alloc_engine");
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.release_sec = 0.01f;

    /* Voice 1: note_on @ 100 (pre-cut), note_off @ 5000 (post-cut) -> MUST still release! */
    CHECK(pocki_cmd_note_on(eng, 100u, 1u, 1u, 19u, 0.0f, 0.9f, &opts), "v1 on @ 100");
    CHECK(pocki_cmd_note_off(eng, 5000u, 1u, 0.01f), "v1 off @ 5000");

    /* Voice 2: already sounding now, note_off @ 6000 (post-cut) -> MUST still release! */
    CHECK(pocki_cmd_note_on(eng, 0u, 2u, 1u, 10u, 7.0f, 0.9f, &opts), "v2 on @ 0");
    CHECK(pocki_cmd_note_off(eng, 6000u, 2u, 0.01f), "v2 off @ 6000");

    /* Voice 3 & Drum: scheduled AFTER cut (3000) -> MUST be cancelled! */
    CHECK(pocki_cmd_note_on(eng, 3000u, 3u, 2u, 10u, 12.0f, 0.9f, &opts), "v3 on @ 3000");
    CHECK(pocki_cmd_note_off(eng, 8000u, 3u, 0.01f), "v3 off @ 8000");
    CHECK(pocki_cmd_drum(eng, 3500u, 1u, 2u, 0.0f, 0.9f, 1.0f, 1.0f), "drum @ 3500");

    /* Cancel future starts >= 2000 */
    CHECK(pocki_cmd_cancel_future(eng, 2000u), "cancel_future @ 2000");

    /* Render to sample 1024: v1 (started @ 100) and v2 (started @ 0) must both be active */
    float buf[256 * 2];
    for (int i = 0; i < 4; i++) pocki_render(eng, buf, 256u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 2u, "v1 and v2 sounding before cut");

    /* Render past 3500 to sample 4096: v3 (@3000) and drum (@3500) must NOT have started */
    for (int i = 0; i < 12; i++) pocki_render(eng, buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 2u, "v3 and drum after cut were cancelled (still only v1 & v2)");

    /* Render past 6000 + release: v1 (@5000) and v2 (@6000) must BOTH have released cleanly */
    for (int i = 0; i < 32; i++) pocki_render(eng, buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "v1 and v2 released at scheduled NOTE_OFF with zero stuck notes");
    free(eng);
    return 1;
}

/* 21. Phase N3: render all 34 pitched patches across all 5 topologies */
static int test_n3_all_34_patches(void) {
    PockiEngine *eng = alloc_engine(1337u);
    CHECK(eng != NULL, "alloc_engine");
    CHECK(pocki_patch_count() == 43u, "pocki_patch_count reports 43");
    CHECK(pocki_drum_count() == 40u, "pocki_drum_count reports 40");
    CHECK(pocki_fx_count() == 16u, "pocki_fx_count reports 16");
    float buf[256 * 2];
    uint32_t hashes[43];
    for (int i = 0; i < 43; i++) hashes[i] = 0u;

    for (uint16_t pid = 1u; pid <= 42u; pid++) {
        pocki_init(eng, SR, 1337u);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 0u);

        int8_t oct = (pid <= 8u || pid == 29u || pid == 35u || pid == 36u) ? 3 : 4;
        PockiNoteOpts opts = default_opts(oct);
        opts.attack_sec = -1.0f;  /* use preset attack */
        opts.release_sec = 0.08f; /* fast release for clean silence check */
        opts.bright = 0.55f;
        opts.move = 0.35f;

        CHECK(pocki_cmd_note_on(eng, 0u, 100u + (uint32_t)pid, 1u, pid, 0.0f, 0.85f, &opts),
              "n3 patch note_on");

        /* Render 0.90s active (155 blocks * 256 = 39680 frames, covers odd_reverse @ 0.80s) */
        float pk = 0.0f;
        double sq = 0.0;
        uint32_t h = 2166136261u;
        for (int b = 0; b < 155; b++) {
            if (b == 60) {
                /* Sweep bright up mid-note to exercise tone control across all topologies */
                pocki_cmd_voice_tone(eng, 0u, 100u + (uint32_t)pid, 0.85f, 0.45f);
            }
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "n3 patch samples finite");
            float p = peak_buf(buf, 256u);
            if (p > pk) pk = p;
            for (int k = 0; k < 512; k++) {
                sq += (double)buf[k] * (double)buf[k];
                int32_t q = (int32_t)(buf[k] * 32767.0f);
                h ^= (uint32_t)q;
                h *= 16777619u;
            }
        }
        hashes[pid] = h;

        if (pid == 26u) { /* silent patch */
            CHECK(pk == 0.0f, "patch 26 (silent) outputs exact 0.0");
        } else {
            float rms = sqrtf((float)(sq / (double)(155 * 512)));
            CHECK(pk > 0.02f && rms > 0.005f, "n3 non-silent patch audible");
            CHECK(pk <= 0.98f, "n3 patch peak <= 0.98");
            for (uint16_t prev = 1u; prev < pid; prev++) {
                if (prev == 26u) continue;
                CHECK(hashes[prev] != hashes[pid], "every non-silent patch produces a unique waveform");
            }
        }

        /* Release and render 1.2s -> must reach 0 active voices */
        pocki_cmd_note_off(eng, 0u, 100u + (uint32_t)pid, 0.05f);
        for (int b = 0; b < 210; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "n3 patch release finite");
        }
        PockiTelemetry t;
        pocki_read_telemetry(eng, &t);
        CHECK(t.active_voices == 0u, "n3 patch released cleanly to 0 active voices");
    }

    free(eng);
    return 1;
}

/* 22. Phase N3: render all 40 drums (24 RT + 16 acoustic PCM), hat choke, pump, round-robin */
static int test_n3_all_40_drums_choke_pump(void) {
    PockiEngine *eng = alloc_engine(2026u);
    CHECK(eng != NULL, "alloc_engine");
    float buf[256 * 2];

    for (uint16_t did = 1u; did <= 40u; did++) {
        pocki_init(eng, SR, 2026u + (uint32_t)did);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 0u);
        CHECK(pocki_cmd_drum(eng, 0u, 1u, did, 0.0f, 0.90f, 1.0f, 0.85f), "n3 drum cmd");

        float pk = 0.0f;
        /* Render up to 1.6s (276 blocks) covering longest crash (1.40s) + tail */
        for (int b = 0; b < 276; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "n3 drum samples finite");
            float p = peak_buf(buf, 256u);
            if (p > pk) pk = p;
        }
        CHECK(pk > 0.01f, "n3 drum audible");
        CHECK(pk <= 0.98f, "n3 drum peak <= 0.98");
        PockiTelemetry t;
        pocki_read_telemetry(eng, &t);
        CHECK(t.active_voices == 0u, "n3 drum finished cleanly");
    }

    /* Acoustic hat choke: hat_acoustic (16) must choke hat_half (17) within ~25 ms */
    pocki_init(eng, SR, 777u);
    pocki_cmd_drum(eng, 0u, 1u, 17u, 0.0f, 0.95f, 1.0f, 0.85f); /* hat_half (0.32s) */
    for (int b = 0; b < 6; b++) pocki_render(eng, buf, 256u);    /* ~35 ms */
    pocki_cmd_drum(eng, 0u, 1u, 16u, 0.0f, 0.95f, 1.0f, 0.85f); /* hat_acoustic (0.14s) chokes hat_half */
    for (int b = 0; b < 32; b++) pocki_render(eng, buf, 256u);   /* ~185 ms -> both done (hat_half would still be ringing without choke) */
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "hat_acoustic choked hat_half cleanly");

    /* kick_funk (6) must trigger sidechain PUMP on other tracks (level 4 = HARD) */
    pocki_init(eng, SR, 888u);
    pocki_cmd_master(eng, 0.9f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.8f, 0.0f, 0u, 1u);
    pocki_cmd_track_mix(eng, 2u, 0.8f, 0.0f, 0u, 4u); /* HARD pump on track 2 */
    pocki_cmd_drum(eng, 0u, 1u, 6u, 0.0f, 1.0f, 1.0f, 0.85f);
    pocki_render(eng, buf, 128u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.pump_now[1] < 0.30f && t.pump_now[0] > 0.99f,
          "kick_funk triggers sidechain pump ducking on other tracks");

    /* Round-robin variants on snare_funk (12): two consecutive hits must differ */
    pocki_init(eng, SR, 999u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 0u);
    float h1[512 * 2], h2[512 * 2];
    pocki_cmd_drum(eng, 0u, 1u, 12u, 0.0f, 0.9f, 1.0f, 0.85f);
    pocki_render(eng, h1, 512u);
    for (int b = 0; b < 80; b++) pocki_render(eng, buf, 256u);
    pocki_cmd_drum(eng, 0u, 1u, 12u, 0.0f, 0.9f, 1.0f, 0.85f);
    pocki_render(eng, h2, 512u);
    float max_diff = 0.0f;
    for (int i = 0; i < 1024; i++) {
        float d = fabsf(h1[i] - h2[i]);
        if (d > max_diff) max_diff = d;
    }
    CHECK(max_diff > 0.01f, "snare_funk round-robin variants produce distinct hits");

    free(eng);
    return 1;
}

/* 23. Regression: attack_sec (f2) and release_sec (f3) must never be swapped */
static int test_attack_release_opts_not_swapped(void) {
    PockiEngine *eng = alloc_engine(3030u);
    CHECK(eng != NULL, "alloc_engine");
    float buf[256 * 2];

    /* Plucks/strikes with long release_sec (0.40..1.20s) and default attack (-1.0)
     * MUST hit strong attack peak within the first 25 ms (4 blocks), NOT fade in! */
    static const uint16_t plucks[5] = { 3u, 11u, 21u, 24u, 31u }; /* bass_pluck, lead_pluck, harp, kalimba, gong */
    static const float    rels[5]   = { 0.45f, 0.40f, 0.60f, 0.50f, 1.20f };

    for (int i = 0; i < 5; i++) {
        pocki_init(eng, SR, 3030u + (uint32_t)i);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 0u);

        PockiNoteOpts opts = default_opts((plucks[i] == 3u) ? 3 : 4);
        opts.attack_sec  = -1.0f;
        opts.release_sec = rels[i];
        opts.bright      = 0.55f;
        CHECK(pocki_cmd_note_on(eng, 0u, (uint32_t)(i + 1), 1u, plucks[i], 0.0f, 0.85f, &opts),
              "pluck note_on");

        float early_pk = 0.0f;
        for (int b = 0; b < 4; b++) { /* first 23.2 ms */
            pocki_render(eng, buf, 256u);
            float p = peak_buf(buf, 256u);
            if (p > early_pk) early_pk = p;
        }
        CHECK(early_pk > 0.18f, "pluck/strike hits strong transient within first 23 ms");

        /* Also verify explicit short release_sec actually releases quickly */
        pocki_cmd_note_off(eng, 0u, (uint32_t)(i + 1), 0.02f);
        for (int b = 0; b < 12; b++) pocki_render(eng, buf, 256u);
        PockiTelemetry t;
        pocki_read_telemetry(eng, &t);
        CHECK(t.active_voices == 0u, "pluck released cleanly with damp");
    }

    free(eng);
    return 1;
}

/* 24. Phase N4: all 10 per-track FX (filter, grit, mod, tempo-synced echo, stereo hall) */
static int test_n4_all_10_track_fx(void) {
    PockiEngine *eng = alloc_engine(4040u);
    CHECK(eng != NULL, "alloc_engine");
    float dry[256 * 2], wet[256 * 2];

    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.bright = 0.85f;
    opts.move = 0.0f;

    /* Baseline dry saw (patch 1 = bass_saw @ oct 4), render 50 blocks (~290 ms, covers 250 ms echo tap) */
    pocki_init(eng, SR, 4040u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 1u);
    pocki_cmd_note_on(eng, 0u, 1u, 1u, 1u, 0.0f, 0.85f, &opts);
    for (int b = 0; b < 50; b++) pocki_render(eng, dry, 256u);

    /* Sweep every single FX 1..10 individually: finite, <= 0.98, measurably alters output */
    for (uint8_t fx = 1u; fx <= 10u; fx++) {
        pocki_init(eng, SR, 4040u);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 1u);
        pocki_cmd_track_fx(eng, 1u, 0u, fx, 1u, 0.70f);
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 1u, 0.0f, 0.85f, &opts);
        float max_pk = 0.0f;
        for (int b = 0; b < 50; b++) {
            pocki_render(eng, wet, 256u);
            CHECK(is_finite_buf(wet, 256u), "n4 fx samples finite");
            float p = peak_buf(wet, 256u);
            if (p > max_pk) max_pk = p;
        }
        CHECK(max_pk > 0.01f && max_pk <= 0.98f, "n4 fx audible and within limiter ceiling");
        float diff = 0.0f;
        for (int i = 0; i < 512; i++) {
            float d = fabsf(wet[i] - dry[i]);
            if (d > diff) diff = d;
        }
        CHECK(diff > 0.005f, "n4 fx measurably modifies audio signal");
    }

    /* Verify CHORUS and FLANGE create true stereo width (L != R) from strictly mono bass_dnbsub */
    for (int m = 0; m < 2; m++) {
        uint8_t mod_fx = (m == 0) ? POCKI_FX_CHORUS : POCKI_FX_FLANGE;
        pocki_init(eng, SR, 4041u);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 1u);
        pocki_cmd_track_fx(eng, 1u, 0u, mod_fx, 1u, 0.75f);
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 6u, 0.0f, 0.85f, &opts);
        float max_side = 0.0f;
        for (int b = 0; b < 24; b++) {
            pocki_render(eng, wet, 256u);
            for (int n = 0; n < 256; n++) {
                float s = fabsf(wet[n * 2] - wet[n * 2 + 1]);
                if (s > max_side) max_side = s;
            }
        }
        CHECK(max_side > 0.02f, "chorus/flange produces real stereo width from mono input");
    }

    /* Verify PUNCH compressor responds to amount scaling (amt=0.1 vs amt=0.9) */
    float rms_lo = 0.0f, rms_hi = 0.0f;
    for (int k = 0; k < 2; k++) {
        pocki_init(eng, SR, 4042u);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 1u);
        pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_PUNCH, 1u, k == 0 ? 0.1f : 0.9f);
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 6u, 0.0f, 0.25f, &opts);
        double sq = 0.0;
        for (int b = 0; b < 20; b++) {
            pocki_render(eng, wet, 256u);
            if (b >= 10) for (int i = 0; i < 512; i++) sq += (double)wet[i] * (double)wet[i];
        }
        float r = sqrtf((float)(sq / (10.0 * 512.0)));
        if (k == 0) rms_lo = r; else rms_hi = r;
    }
    CHECK(rms_hi > rms_lo * 1.15f, "PUNCH compressor scales measurably with amount");

    /* Verify ECHO locks ping-pong repeat timing to BPM (120 BPM -> R @ 250ms, L @ 375ms) */
    pocki_init(eng, SR, 4043u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.85f, 0.0f, 0u, 1u);
    pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_ECHO, 1u, 0.70f);
    for (int b = 0; b < 6; b++) pocki_render(eng, wet, 256u);
    pocki_cmd_drum(eng, 0u, 1u, 14u, 0.0f, 1.0f, 0.5f, 1.0f);
    float pk_mid_quiet = 0.0f, pk_r_tap = 0.0f, pk_l_tap = 0.0f;
    for (int b = 0; b < 80; b++) {
        pocki_render(eng, wet, 256u);
        float t_ms = (float)(b * 256) * (1000.0f / SR);
        float pl = 0.0f, pr = 0.0f;
        for (int n = 0; n < 256; n++) {
            float al = fabsf(wet[n * 2]), ar = fabsf(wet[n * 2 + 1]);
            if (al > pl) pl = al;
            if (ar > pr) pr = ar;
        }
        if (t_ms > 120.0f && t_ms < 200.0f) {
            if (pl > pk_mid_quiet) pk_mid_quiet = pl;
            if (pr > pk_mid_quiet) pk_mid_quiet = pr;
        }
        if (t_ms >= 235.0f && t_ms <= 280.0f && pr > pk_r_tap) pk_r_tap = pr;
        if (t_ms >= 360.0f && t_ms <= 405.0f && pl > pk_l_tap) pk_l_tap = pl;
    }
    CHECK(pk_mid_quiet < 0.01f && pk_r_tap > 0.05f && pk_l_tap > 0.05f,
          "ECHO produces BPM-synced 3:2 ping-pong taps (R @ 250ms, L @ 375ms @ 120 BPM)");

    /* Verify SPACE produces lush stereo hall tail after short drum hit */
    pocki_init(eng, SR, 4044u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.85f, 0.0f, 0u, 1u);
    pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_SPACE, 1u, 0.80f);
    for (int b = 0; b < 6; b++) pocki_render(eng, wet, 256u);
    pocki_cmd_drum(eng, 0u, 1u, 27u, 0.0f, 1.0f, 1.0f, 1.0f);
    float tail_pk = 0.0f, tail_side = 0.0f;
    for (int b = 0; b < 70; b++) {
        pocki_render(eng, wet, 256u);
        if (b >= 30 && b <= 55) {
            for (int n = 0; n < 256; n++) {
                float al = fabsf(wet[n * 2]), ar = fabsf(wet[n * 2 + 1]);
                float sd = fabsf(wet[n * 2] - wet[n * 2 + 1]);
                if (al > tail_pk) tail_pk = al;
                if (ar > tail_pk) tail_pk = ar;
                if (sd > tail_side) tail_side = sd;
            }
        }
    }
    CHECK(tail_pk > 0.02f && tail_side > 0.005f, "SPACE produces stereo hall reverb tail");

    free(eng);
    return 1;
}

/* 25. Phase N4: smooth stereo pan, pump beat-clock fallback & master live FX (LP/CRUSH/HALF) */
static int test_n4_pan_pump_and_master_live_fx(void) {
    PockiEngine *eng = alloc_engine(5050u);
    CHECK(eng != NULL, "alloc_engine");
    float buf[256 * 2];
    PockiNoteOpts opts = default_opts(4);
    opts.no_attack = 1u;
    opts.bright = 0.9f;

    /* 1. Constant-power stereo pan: hard left (-1.0) vs hard right (+1.0) */
    pocki_init(eng, SR, 5050u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.80f, -1.0f, 0u, 1u);
    pocki_cmd_note_on(eng, 0u, 1u, 1u, 6u, 0.0f, 0.85f, &opts);
    for (int b = 0; b < 24; b++) pocki_render(eng, buf, 256u);
    float l_pk = 0.0f, r_pk = 0.0f;
    for (int n = 0; n < 256; n++) {
        if (fabsf(buf[n * 2]) > l_pk) l_pk = fabsf(buf[n * 2]);
        if (fabsf(buf[n * 2 + 1]) > r_pk) r_pk = fabsf(buf[n * 2 + 1]);
    }
    CHECK(l_pk > 0.15f && r_pk < 0.01f, "pan=-1.0 routes mono track hard left");

    pocki_cmd_track_mix(eng, 1u, 0.80f, 1.0f, 0u, 1u);
    for (int b = 0; b < 24; b++) pocki_render(eng, buf, 256u);
    l_pk = 0.0f; r_pk = 0.0f;
    for (int n = 0; n < 256; n++) {
        if (fabsf(buf[n * 2]) > l_pk) l_pk = fabsf(buf[n * 2]);
        if (fabsf(buf[n * 2 + 1]) > r_pk) r_pk = fabsf(buf[n * 2 + 1]);
    }
    CHECK(r_pk > 0.15f && l_pk < 0.01f, "pan=+1.0 routes mono track hard right");

    /* 2. Beat-clock fallback PUMP when playing with no recent kick */
    pocki_init(eng, SR, 5051u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.02f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 4u);
    pocki_render(eng, buf, 256u);
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.pump_now[0] < 0.35f, "pump beat-clock fallback ducks on downbeat");
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.85f, 0u);
    for (int b = 0; b < 6; b++) pocki_render(eng, buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.pump_now[0] > 0.90f, "pump beat-clock fallback recovers by end of beat");

    /* 3. Master Live FX: LP (R2+LEFT), CRUSH (R2+RIGHT), HALF (R2+DOWN) */
    pocki_init(eng, SR, 5052u);
    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
    pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 1u);
    pocki_cmd_note_on(eng, 0u, 1u, 1u, 10u, 12.0f, 0.9f, &opts);
    for (int b = 0; b < 12; b++) pocki_render(eng, buf, 256u);
    int zc_dry = 0;
    for (int n = 1; n < 256; n++) if (buf[(n - 1) * 2] <= 0.0f && buf[n * 2] > 0.0f) zc_dry++;

    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, POCKI_LIVE_LP);
    for (int b = 0; b < 50; b++) pocki_render(eng, buf, 256u);
    float lp_pk = peak_buf(buf, 256u);
    CHECK(is_finite_buf(buf, 256u) && lp_pk < 0.15f, "master fxLowPass strongly attenuates C5 saw");

    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, POCKI_LIVE_CRUSH);
    for (int b = 0; b < 40; b++) pocki_render(eng, buf, 256u);
    int held_pairs = 0;
    for (int n = 1; n < 256; n++) {
        if (fabsf(buf[n * 2] - buf[(n - 1) * 2]) < 1e-5f) held_pairs++;
    }
    CHECK(held_pairs > 150, "master fxBitcrush produces sample-and-hold decimation steps");

    pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, POCKI_LIVE_HALF);
    for (int b = 0; b < 30; b++) pocki_render(eng, buf, 256u);
    int zc_half = 0;
    for (int n = 1; n < 256; n++) if (buf[(n - 1) * 2] <= 0.0f && buf[n * 2] > 0.0f) zc_half++;
    CHECK(zc_dry >= 2 && zc_half < zc_dry, "master fxHalfSpeed drops pitch by -7 semitones");

    free(eng);
    return 1;
}

/* 26. Phase N4: pocki_reset zeroes all 10 FX, mod lines, echo, reverb & limiter cleanly */
static int test_n4_reset_zeroes_all_fx(void) {
    PockiEngine *eng = alloc_engine(6060u);
    CHECK(eng != NULL, "alloc_engine");
    pocki_bench_setup(eng);
    float buf[256 * 2];
    for (int b = 0; b < 80; b++) pocki_render(eng, buf, 256u);
    CHECK(peak_buf(buf, 256u) > 0.1f, "full 10-FX mix active before reset");

    pocki_reset(eng);
    pocki_render(eng, buf, 256u);
    CHECK(peak_buf(buf, 256u) == 0.0f, "pocki_reset produces immediate exact 0.0 silence");
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 0u, "pocki_reset clears all voices");
    free(eng);
    return 1;
}

/* --------------------------------------------------------------------------
 * Test 27: Non-finite (NaN / +/-Inf / +/-1e9) command hardening & recovery
 * -------------------------------------------------------------------------- */
static int test_non_finite_command_hardening(void) {
    const float bad_vals[5] = {
        0.0f / 0.0f,   /* NaN */
        1.0f / 0.0f,   /* +Inf */
        -1.0f / 0.0f,  /* -Inf */
        1e9f,
        -1e9f
    };
    float buf[256 * 2];

    for (int bi = 0; bi < 5; bi++) {
        float bad = bad_vals[bi];
        PockiEngine *eng = alloc_engine(900u + (uint32_t)bi);
        CHECK(eng != NULL, "alloc");

        /* Fire bad values into EVERY pocki_cmd_* entry point */
        PockiNoteOpts opts;
        memset(&opts, 0, sizeof(opts));
        opts.attack_sec  = bad;
        opts.release_sec = bad;
        opts.glide_from  = bad;
        opts.glide_rate  = bad;
        opts.bright      = bad;
        opts.move        = bad;
        opts.decay_mod   = bad;
        opts.register_oct = 4;

        pocki_cmd_note_on(eng, 0u, 1u, 1u, 14u, bad, 0.8f, &opts);
        pocki_cmd_note_on(eng, 0u, 2u, 1u, 14u, 0.0f, bad, &opts);
        pocki_cmd_voice_pitch(eng, 0u, 2u, bad, bad, 1u);
        pocki_cmd_voice_tone(eng, 0u, 2u, bad, bad);
        pocki_cmd_voice_wobble(eng, 0u, 2u, bad, 0u, bad, 1u);
        pocki_cmd_note_off(eng, 0u, 2u, bad);
        /* Electronic drum AND acoustic PCM drum (idx 6 = kick_funk, 13 = hat_acoustic) */
        pocki_cmd_drum(eng, 0u, 1u, 1u, bad, bad, bad, bad);
        pocki_cmd_drum(eng, 0u, 1u, 6u, bad, 0.9f, bad, bad);
        pocki_cmd_drum(eng, 0u, 1u, 13u, bad, 0.9f, bad, bad);
        pocki_cmd_choke_track(eng, 0u, 1u, bad);
        pocki_cmd_track_mix(eng, 1u, bad, bad, 0u, 99u);
        pocki_cmd_track_fx(eng, 1u, 0u, POCKI_FX_TONE, 1u, bad);
        pocki_cmd_track_fx(eng, 1u, 1u, POCKI_FX_CHORUS, 1u, bad);
        pocki_cmd_track_fx(eng, 1u, 2u, POCKI_FX_ECHO, 1u, bad);
        pocki_cmd_track_fx(eng, 1u, 3u, POCKI_FX_SPACE, 1u, bad);
        pocki_cmd_master(eng, bad, bad, bad, 1u, bad, 0u);

        for (int b = 0; b < 8; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "finite immediately after bad commands");
        }

        /* Now play a normal note + PCM drum and confirm engine is NOT stuck */
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_mix(eng, 1u, 0.85f, 0.0f, 0u, 1u);
        pocki_cmd_note_on(eng, 0u, 99u, 1u, 1u, 0.0f, 0.85f, NULL);
        pocki_cmd_drum(eng, 0u, 1u, 6u, 0.0f, 0.90f, 1.0f, 1.0f);

        float pk = 0.0f;
        for (int b = 0; b < 16; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "finite during normal playback after bad input");
            float p = peak_buf(buf, 256u);
            if (p > pk) pk = p;
        }
        CHECK(pk > 0.05f, "engine still produces normal audio after bad commands");
        CHECK(pk <= 0.967f, "output stays within limiter ceiling after bad commands");
        free(eng);
    }
    return 1;
}

/* --------------------------------------------------------------------------
 * Test 28: Randomized adversarial stress test (realistic + pathological cmds)
 * -------------------------------------------------------------------------- */
static int test_random_adversarial_stress(void) {
    PockiEngine *eng = alloc_engine(7777u);
    CHECK(eng != NULL, "alloc");
    float buf[256 * 2];
    uint32_t s = 0xCAFEBABEu;
    const float specials[6] = { 0.0f / 0.0f, 1.0f / 0.0f, -1.0f / 0.0f, 1e9f, -1e9f, 0.0f };

    for (int blk = 0; blk < 200; blk++) {
        for (int k = 0; k < 6; k++) {
            s = s * 1664525u + 1013904223u;
            uint32_t op = (s >> 24) % 8u;
            s = s * 1664525u + 1013904223u;
            float rval = ((s & 7u) == 0u) ? specials[(s >> 8) % 6u]
                                          : (((float)(int32_t)(s & 0xFFFFu) / 32768.0f) - 1.0f) * 24.0f;
            uint8_t trk = (uint8_t)((s >> 16) % 6u);
            uint32_t vid = ((s >> 4) % 40u) + 1u;

            if (op == 0u) {
                PockiNoteOpts o;
                memset(&o, 0, sizeof(o));
                o.attack_sec = rval * 0.02f;
                o.release_sec = rval * 0.05f;
                o.glide_from = rval;
                o.glide_rate = rval;
                o.bright = rval;
                o.move = rval;
                o.decay_mod = rval;
                o.register_oct = (int8_t)((int)(s % 16u) - 4);
                pocki_cmd_note_on(eng, 0u, vid, trk, (uint16_t)((s % 40u) + 1u), rval, rval, &o);
            } else if (op == 1u) {
                pocki_cmd_drum(eng, 0u, trk, (uint16_t)((s % 45u) + 1u), rval, rval, rval, rval);
            } else if (op == 2u) {
                pocki_cmd_note_off(eng, 0u, vid, rval);
            } else if (op == 3u) {
                pocki_cmd_voice_pitch(eng, 0u, vid, rval, rval, (uint8_t)(s & 1u));
            } else if (op == 4u) {
                pocki_cmd_voice_tone(eng, 0u, vid, rval, rval);
            } else if (op == 5u) {
                pocki_cmd_track_mix(eng, trk, rval, rval, (uint8_t)(s & 1u), (uint8_t)(s % 6u));
            } else if (op == 6u) {
                pocki_cmd_track_fx(eng, trk, (uint8_t)(s % 5u), (uint8_t)(s % 12u), (uint8_t)(s & 1u), rval);
            } else {
                pocki_cmd_master(eng, rval, rval, rval * 10.0f + 120.0f, 1u, rval, (uint8_t)(s & 15u));
            }
        }
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "adversarial stress output stays finite");
        CHECK(peak_buf(buf, 256u) <= 0.967f, "adversarial stress stays within limiter ceiling");
    }
    free(eng);
    return 1;
}

/* --------------------------------------------------------------------------
 * Test 29: Idle gate starts silent, wakes cleanly, preserves tails, re-idles
 * -------------------------------------------------------------------------- */
static int test_idle_gate_wake_and_flush(void) {
    PockiEngine *eng = alloc_engine(5150u);
    CHECK(eng != NULL, "alloc");
    float buf[256 * 2];

    /* Starts idle with exact 0.0 */
    pocki_render(eng, buf, 256u);
    CHECK(peak_buf(buf, 256u) == 0.0f, "fresh engine outputs exact 0.0 while idle");

    /* Enable SPACE reverb + ECHO and play a note -> wakes cleanly */
    pocki_cmd_track_fx(eng, 1u, 2u, POCKI_FX_ECHO,  1u, 0.45f);
    pocki_cmd_track_fx(eng, 1u, 3u, POCKI_FX_SPACE, 1u, 0.60f);
    pocki_cmd_note_on(eng, 0u, 1u, 1u, 14u, 0.0f, 0.85f, NULL);

    float active_pk = 0.0f;
    for (int b = 0; b < 30; b++) {
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "finite while active");
        float p = peak_buf(buf, 256u);
        if (p > active_pk) active_pk = p;
    }
    CHECK(active_pk > 0.10f, "idle engine wakes cleanly to full level");

    /* Release note -> echo/reverb tail must still ring out (not gated early!) */
    pocki_cmd_note_off(eng, 0u, 1u, 0.02f);
    for (int b = 0; b < 45; b++) pocki_render(eng, buf, 256u); /* ~260 ms after release */
    float tail_pk = peak_buf(buf, 256u);
    CHECK(tail_pk > 0.005f, "echo/reverb tail preserved before re-entering idle");

    /* Drain 15 s -> cleanly returns to exact 0.0 idle */
    for (int b = 0; b < 2600; b++) pocki_render(eng, buf, 256u);
    CHECK(peak_buf(buf, 256u) == 0.0f, "returns to exact 0.0 idle after full tail drain");

    free(eng);
    return 1;
}

/* --------------------------------------------------------------------------
 * Test 30: Heavy benchmark scene smoke test
 * -------------------------------------------------------------------------- */
static int test_bench_setup_heavy_smoke(void) {
    PockiEngine *eng = alloc_engine(42u);
    CHECK(eng != NULL, "alloc");
    pocki_bench_setup_heavy(eng);
    float buf[256 * 2];
    float pk = 0.0f;
    for (int b = 0; b < 40; b++) {
        pocki_render(eng, buf, 256u);
        CHECK(is_finite_buf(buf, 256u), "heavy bench output finite");
        float p = peak_buf(buf, 256u);
        if (p > pk) pk = p;
    }
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(pk > 0.20f && pk <= 0.967f, "heavy bench audio level valid & limited");
    CHECK(t.active_voices == 24u, "heavy bench runs all 24 heavy voices");
    CHECK(t.nan_resets == 0u, "heavy bench triggers 0 nan_resets");
    free(eng);
    return 1;
}

static int test_fx_wave2_and_multifilter(void) {
    CHECK(pocki_fx_count() == 16u, "pocki_fx_count == 16");
    CHECK(pocki_patch_count() == 43u, "pocki_patch_count == 43");

    /* Baseline dry render (16384 frames ~= 0.37s = ~3 16th steps @ 120 BPM) */
    float *dry = (float *)calloc(16384u * 2u, sizeof(float));
    float *wet = (float *)calloc(16384u * 2u, sizeof(float));
    CHECK(dry && wet, "alloc dry/wet");
    {
        PockiEngine *eng = alloc_engine(77u);
        CHECK(eng != NULL, "alloc dry");
        PockiNoteOpts o = default_opts(3);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 1u, 0.0f, 0.9f, &o);
        pocki_render(eng, dry, 16384u);
        free(eng);
    }

    /* Verify all 6 new pedals (11..16) are finite, audible, and distinct from dry */
    for (uint8_t fx = POCKI_FX_CRUSH; fx <= POCKI_FX_SHIMMER; fx++) {
        PockiEngine *eng = alloc_engine(77u);
        CHECK(eng != NULL, "alloc fx");
        PockiNoteOpts o = default_opts(3);
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_track_fx_ex(eng, 1u, 0u, fx, 1u, 0.70f, 0.65f, 0.70f);
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 1u, 0.0f, 0.9f, &o);
        pocki_render(eng, wet, 16384u);
        CHECK(is_finite_buf(wet, 16384u), "wave2 fx finite");
        CHECK(peak_buf(wet, 16384u) > 0.02f, "wave2 fx audible");
        float diff = 0.0f;
        for (uint32_t i = 0; i < 16384u * 2u; i++) {
            float d = fabsf(wet[i] - dry[i]);
            if (d > diff) diff = d;
        }
        CHECK(diff > 0.015f, "wave2 fx alters signal");
        PockiTelemetry tm;
        pocki_read_telemetry(eng, &tm);
        CHECK(tm.nan_resets == 0u, "wave2 fx zero nan_resets");
        free(eng);
    }
    free(dry);
    free(wet);

    /* Multi-filter stacking: TONE + HPF active simultaneously vs TONE alone */
    float tone_only[4096 * 2], stacked[4096 * 2];
    {
        PockiEngine *e1 = alloc_engine(88u);
        PockiEngine *e2 = alloc_engine(88u);
        PockiNoteOpts o = default_opts(3);
        pocki_cmd_track_fx_ex(e1, 1u, 0u, POCKI_FX_TONE, 1u, 0.55f, 0.45f, 0.0f);
        pocki_cmd_track_fx_ex(e2, 1u, 0u, POCKI_FX_TONE, 1u, 0.55f, 0.45f, 0.0f);
        pocki_cmd_track_fx_ex(e2, 1u, 1u, POCKI_FX_HPF,  1u, 0.65f, 0.35f, 0.0f);
        pocki_cmd_note_on(e1, 0u, 1u, 1u, 1u, 0.0f, 0.9f, &o);
        pocki_cmd_note_on(e2, 0u, 1u, 1u, 1u, 0.0f, 0.9f, &o);
        pocki_render(e1, tone_only, 4096u);
        pocki_render(e2, stacked, 4096u);
        CHECK(is_finite_buf(stacked, 4096u), "stacked filters finite");
        float diff = 0.0f;
        for (uint32_t i = 0; i < 4096u * 2u; i++) {
            float d = fabsf(stacked[i] - tone_only[i]);
            if (d > diff) diff = d;
        }
        CHECK(diff > 0.05f, "TONE + HPF stack produces distinct bandpass response");
        free(e1);
        free(e2);
    }
    return 1;
}

/* GATE follows the transport's bar: the host says which beat of the 4/4 bar
 * the playhead is on (live_fx_mask high bits), and the 16-step pattern lines
 * up with it instead of with how long the engine has been running. */
static float rms_range(const float *buf, uint32_t from, uint32_t to) {
    double acc = 0.0;
    for (uint32_t i = from * 2u; i < to * 2u; i++) acc += (double)buf[i] * buf[i];
    return (float)sqrt(acc / (double)((to - from) * 2u));
}

static int gate_first_sixteenth(uint8_t bar_beat, int tell_host, float *rms_out) {
    enum { BEAT = 22050u, BAR = 4u * 22050u };   /* 120 BPM at 44.1 kHz */
    static float buf[BAR * 2u];
    PockiEngine *e = alloc_engine(7u);
    if (!e) return 0;
    uint8_t mask = tell_host ? (uint8_t)(POCKI_MASTER_BAR_VALID | (bar_beat << POCKI_MASTER_BAR_SHIFT)) : 0u;
    pocki_cmd_master(e, 0.85f, 1.0f, 120.0f, 1u, 0.0f, mask);
    pocki_cmd_track_fx_ex(e, 1u, 0u, POCKI_FX_GATE, 1u, 1.0f, 0.5f, 0.0f); /* full depth, TRANCE */
    PockiNoteOpts o = default_opts(0);
    o.attack_sec = 0.002f;
    pocki_cmd_note_on(e, 0u, 1u, 1u, 17u, 0.0f, 0.9f, &o);                 /* sustained drone */
    pocki_render(e, buf, BAR);            /* one whole bar: back on the same beat */
    pocki_render(e, buf, BEAT / 4u);      /* the first 1/16 of that beat */
    *rms_out = rms_range(buf, 900u, BEAT / 4u - 200u);
    free(e);
    return 1;
}

static int test_gate_follows_bar(void) {
    float on_beat1 = 0.0f, on_beat2 = 0.0f, again = 0.0f, untold = 0.0f;
    CHECK(gate_first_sixteenth(0u, 1, &on_beat1), "alloc gate engine (beat 1)");
    CHECK(gate_first_sixteenth(1u, 1, &on_beat2), "alloc gate engine (beat 2)");
    CHECK(gate_first_sixteenth(0u, 1, &again), "alloc gate engine (repeat)");
    CHECK(gate_first_sixteenth(0u, 0, &untold), "alloc gate engine (old host)");
    /* TRANCE: step 0 open, step 4 closed */
    CHECK(on_beat1 > 0.01f, "gate open on the first 1/16 of beat 1");
    CHECK(on_beat2 < on_beat1 * 0.25f, "gate closed on the first 1/16 of beat 2");
    CHECK(fabsf(again - on_beat1) < 1e-6f, "same bar position renders identically");
    CHECK(fabsf(untold - on_beat1) < 1e-6f, "a host without bar bits starts on beat 1");
    return 1;
}

static int test_custom_synth_patch(void) {
    float a[4096 * 2], b[4096 * 2];
    PockiEngine *e1 = alloc_engine(99u);
    PockiEngine *e2 = alloc_engine(99u);
    CHECK(e1 && e2, "alloc custom engines");

    /* Engine 1: default SAW custom patch */
    PockiNoteOpts o = default_opts(4);
    pocki_cmd_note_on(e1, 0u, 1u, 1u, 43u, 0.0f, 0.9f, &o);
    pocki_render(e1, a, 4096u);
    CHECK(is_finite_buf(a, 4096u), "custom default finite");
    CHECK(peak_buf(a, 4096u) > 0.05f, "custom default audible");

    /* Engine 2: sculpted TRI + high reso + slow LFO + drive */
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_WAVE, 2.0f);      /* TRI */
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_SUB, 0.8f);
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_CUTOFF, 0.25f);
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_RESO, 0.80f);
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_LFO_RATE, 0.70f);
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_LFO_DEPTH, 0.65f);
    pocki_cmd_custom_param(e2, 1u, POCKI_CP_DRIVE, 0.75f);
    pocki_cmd_note_on(e2, 0u, 1u, 1u, 43u, 0.0f, 0.9f, &o);
    pocki_render(e2, b, 4096u);
    CHECK(is_finite_buf(b, 4096u), "custom sculpted finite");
    CHECK(peak_buf(b, 4096u) > 0.05f, "custom sculpted audible");

    float diff = 0.0f;
    for (uint32_t i = 0; i < 4096u * 2u; i++) {
        float d = fabsf(a[i] - b[i]);
        if (d > diff) diff = d;
    }
    CHECK(diff > 0.05f, "custom params measurably shape waveform");
    free(e1);
    free(e2);
    return 1;
}

/* Drum bank cache: export -> import into a fresh arena before init gives the
 * exact same engine (same bytes, same sound); damaged blobs are refused. */
static int render_drum_run(PockiEngine *eng, float *out, uint32_t blocks) {
    for (uint32_t b = 0; b < blocks; b++) {
        if (b % 3u == 0u) {
            uint8_t d = (uint8_t)(1u + (b / 3u) % 15u);
            if (!pocki_cmd_drum(eng, 0u, (uint8_t)(1u + b % 4u), d, 0.0f, 0.9f, 1.0f, 1.0f)) return 0;
        }
        pocki_render(eng, out + (size_t)b * 256u * 2u, 256u);
    }
    return 1;
}

static int test_pcm_bank_blob_roundtrip(void) {
    size_t sz = pocki_mem_size();
    PockiEngine *a = alloc_engine(77u);
    CHECK(a != NULL, "alloc a");
    uint32_t n = pocki_pcm_bank_blob_size(a);
    CHECK(n > 64u * 1024u, "bank blob has a real size");
    uint8_t *blob = (uint8_t *)malloc((size_t)n + 1u);
    CHECK(blob != NULL, "blob alloc");
    CHECK(pocki_pcm_bank_export(a, blob, n - 1u) == 0u, "export refuses a short buffer");
    /* odd offset: the blob must not need alignment */
    uint8_t *odd = (uint8_t *)malloc((size_t)n + 1u);
    CHECK(odd != NULL, "odd alloc");
    CHECK(pocki_pcm_bank_export(a, odd + 1, n) == n, "export to unaligned buffer");
    CHECK(pocki_pcm_bank_export(a, blob, n) == n, "export");
    CHECK(memcmp(blob, odd + 1, n) == 0, "export is the same at any alignment");

    PockiEngine *b = (PockiEngine *)calloc(1, sz);
    CHECK(b != NULL, "alloc b");
    CHECK(pocki_pcm_bank_import(b, odd + 1, n, SR) == 1, "import from unaligned blob");
    CHECK(pocki_init(b, SR, 77u), "init b on imported bank");
    CHECK(memcmp(a, b, sz) == 0, "imported engine is byte-identical to a generated one");

    /* the same sound, bit for bit, through the round-robin variants */
    uint32_t blocks = 180u; /* ~1 s */
    float *oa = (float *)malloc((size_t)blocks * 256u * 2u * sizeof(float));
    float *ob = (float *)malloc((size_t)blocks * 256u * 2u * sizeof(float));
    CHECK(oa && ob, "render alloc");
    CHECK(render_drum_run(a, oa, blocks) && render_drum_run(b, ob, blocks), "drum run");
    CHECK(peak_buf(oa, blocks * 256u) > 0.05f, "drums are audible");
    CHECK(memcmp(oa, ob, (size_t)blocks * 256u * 2u * sizeof(float)) == 0, "renders match exactly");
    /* a played engine exports the same blob (cursors are not part of it) */
    CHECK(pocki_pcm_bank_export(a, odd, n) == n && memcmp(odd, blob, n) == 0,
          "export after playing is unchanged");

    /* damaged blobs are refused and leave the arena untouched */
    PockiEngine *c = (PockiEngine *)calloc(1, sz);
    CHECK(c != NULL, "alloc c");
    uint8_t *zero = (uint8_t *)calloc(1, sz);
    CHECK(zero != NULL, "zero alloc");
    CHECK(pocki_pcm_bank_import(c, blob, n - 1u, SR) == 0, "truncated blob refused");
    CHECK(pocki_pcm_bank_import(c, blob, n, 48000.0f) == 0, "other sample rate refused");
    CHECK(pocki_pcm_bank_import(c, blob, 16u, SR) == 0, "header-only blob refused");
    CHECK(pocki_pcm_bank_import(c, NULL, n, SR) == 0, "null blob refused");
    blob[n / 2u] ^= 0x10u;
    CHECK(pocki_pcm_bank_import(c, blob, n, SR) == 0, "flipped sample bit refused");
    blob[n / 2u] ^= 0x10u;
    blob[0] ^= 0x01u;
    CHECK(pocki_pcm_bank_import(c, blob, n, SR) == 0, "bad magic refused");
    blob[0] ^= 0x01u;
    CHECK(memcmp(c, zero, sz) == 0, "refused imports wrote nothing");
    CHECK(pocki_pcm_bank_import(c, blob, n, SR) == 1, "repaired blob accepted again");

    free(zero); free(c); free(oa); free(ob); free(b); free(odd); free(blob); free(a);
    return 1;
}

static int test_pcm_bank_copy(void) {
    size_t sz = pocki_mem_size();
    PockiEngine *src = (PockiEngine *)calloc(1, sz);
    PockiEngine *dst = (PockiEngine *)calloc(1, sz);
    CHECK(src && dst, "alloc src/dst");
    CHECK(pocki_init(src, SR, 1337u) == 1, "init src");
    CHECK(pocki_pcm_bank_copy(dst, src, 48000.0f) == 0, "wrong SR refused");
    CHECK(pocki_pcm_bank_copy(src, src, SR) == 0, "self-copy refused");
    CHECK(pocki_pcm_bank_copy(dst, NULL, SR) == 0, "null src refused");
    CHECK(pocki_pcm_bank_copy(dst, src, SR) == 1, "copy succeeded");
    CHECK(pocki_init(dst, SR, 1337u) == 1, "init dst keeps copied bank");

    const uint32_t blocks = 12u;
    float *oa = (float *)malloc((size_t)blocks * 256u * 2u * sizeof(float));
    float *ob = (float *)malloc((size_t)blocks * 256u * 2u * sizeof(float));
    CHECK(oa && ob, "render alloc");
    CHECK(render_drum_run(src, oa, blocks) && render_drum_run(dst, ob, blocks), "drum run");
    CHECK(peak_buf(oa, blocks * 256u) > 0.05f, "copied bank audible");
    CHECK(memcmp(oa, ob, (size_t)blocks * 256u * 2u * sizeof(float)) == 0, "copied bank matches bit-for-bit");

    free(oa); free(ob); free(dst); free(src);
    return 1;
}

static int test_shimmer_short_hit_and_idle(void) {
    PockiEngine *eng = alloc_engine(1337u);
    CHECK(eng != NULL, "alloc engine");
    pocki_cmd_track_fx_ex(eng, 1, 0, POCKI_FX_SHIMMER, 1, 0.90f, 0.70f, 0.70f);
    pocki_cmd_drum(eng, 0, 1, 14, 0.0f, 1.0f, 0.15f, 1.0f); /* short ~9 ms hat_tick */

    float buf[256 * 2];
    float tail_pk = 0.0f;
    for (int b = 0; b < 40; b++) {
        pocki_render(eng, buf, 256u);
        if (b >= 6) {
            float p = peak_buf(buf, 256u);
            if (p > tail_pk) tail_pk = p;
        }
    }
    CHECK(tail_pk > 0.002f, "short hit shimmer tail is not swallowed");

    /* Let shimmer + reverb fully drain to idle */
    for (int b = 0; b < 600; b++) {
        pocki_render(eng, buf, 256u);
    }
    CHECK(peak_buf(buf, 256u) < 1e-5f, "shimmer drained to silence");

    /* Quiet wake-up hit must not release a loud ghost burst from frozen buffers */
    pocki_cmd_drum(eng, 0, 1, 14, 0.0f, 0.001f, 0.15f, 1.0f);
    float wake_pk = 0.0f;
    for (int b = 0; b < 16; b++) {
        pocki_render(eng, buf, 256u);
        float p = peak_buf(buf, 256u);
        if (p > wake_pk) wake_pk = p;
    }
    CHECK(wake_pk < 0.004f, "no ghost burst from frozen shimmer buffer");
    free(eng);
    return 1;
}

static int test_organ_leslie_continuous(void) {
    PockiEngine *eng = alloc_engine(1337u);
    CHECK(eng != NULL, "alloc engine");
    PockiNoteOpts opts = default_opts(4);
    opts.bright = 0.5f;
    opts.move = 0.0f;
    pocki_cmd_note_on(eng, 0, 1u, 1, 41, 0.0f, 0.8f, &opts);

    float buf[256 * 2];
    for (int b = 0; b < 16; b++) pocki_render(eng, buf, 256u);
    float prev_l = buf[255 * 2];
    float prev_r = buf[255 * 2 + 1];

    /* Abruptly step Leslie rotor speed from slow to fast */
    pocki_cmd_voice_tone(eng, 0, 1u, 0.5f, 1.0f);
    pocki_render(eng, buf, 256u);
    float jump_l = fabsf(buf[0] - prev_l);
    float jump_r = fabsf(buf[1] - prev_r);
    CHECK(jump_l < 0.12f && jump_r < 0.12f, "organ Leslie rotor step is phase-continuous");
    free(eng);
    return 1;
}

/* H8: PCM drum bank does not overflow at 48 kHz or 96 kHz (fx_revcym stays rising, not fx_zap) */
static int test_pcm_drums_high_sample_rates(void) {
    static const float rates[2] = { 48000.0f, 96000.0f };
    size_t sz = pocki_mem_size();
    float buf[256 * 2];

    for (int ri = 0; ri < 2; ri++) {
        float sr = rates[ri];
        PockiEngine *eng = (PockiEngine *)calloc(1, sz);
        CHECK(eng != NULL, "alloc high-sr engine");
        CHECK(pocki_init(eng, sr, 4242u) == 1, "init high-sr engine");

        /* Trigger fx_revcym (index 40 — the last allocated PCM drum, ~0.85 s rising tail).
         * If PCM pool overflowed, index 40 falls through to fx_zap which peaks in the first
         * 50 ms and decays to silence before 0.5 s. */
        pocki_cmd_drum(eng, 0, 1, 40, 0.0f, 0.9f, 1.0f, 1.0f);
        uint32_t early_blocks = (uint32_t)((0.15f * sr) / 256.0f);
        uint32_t late_blocks  = (uint32_t)((0.65f * sr) / 256.0f);
        float early_pk = 0.0f, late_pk = 0.0f;
        for (uint32_t b = 0; b < early_blocks + late_blocks; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "high-sr fx_revcym finite");
            float p = peak_buf(buf, 256u);
            if (b < early_blocks) {
                if (p > early_pk) early_pk = p;
            } else {
                if (p > late_pk) late_pk = p;
            }
        }
        CHECK(late_pk > 0.05f && late_pk > early_pk, "high-sr fx_revcym swells (not truncated to fx_zap)");
        free(eng);
    }
    return 1;
}

/* H12: CMD_NOTE_OFF and CMD_CHOKE_TRACK shorten voices already in ENV_RELEASE */
static int test_choke_and_kill_releasing_voice(void) {
    float buf[256 * 2];

    /* 1. Shorten already-releasing pad_warm via CMD_NOTE_OFF(fade=0.01s) */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc engine 1");
        PockiNoteOpts opts = default_opts(4);
        opts.release_sec = 0.90f;
        pocki_cmd_note_on(eng, 0, 10u, 4, 14, 0.0f, 0.85f, &opts);
        for (int b = 0; b < 30; b++) pocki_render(eng, buf, 256u);
        CHECK(peak_buf(buf, 256u) > 0.02f, "pad_warm sounding");

        pocki_cmd_note_off(eng, 0, 10u, -1.0f);  /* enters 0.90s release */
        for (int b = 0; b < 4; b++) pocki_render(eng, buf, 256u);
        pocki_cmd_note_off(eng, 0, 10u, 0.01f);  /* damp/kill must tighten release to 10 ms */
        for (int b = 0; b < 16; b++) pocki_render(eng, buf, 256u); /* ~93 ms */
        CHECK(peak_buf(buf, 256u) < 1e-4f, "CMD_NOTE_OFF shortened already-releasing voice");
        free(eng);
    }

    /* 2. Shorten already-releasing pad_warm via CMD_CHOKE_TRACK(fade=0.01s) */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc engine 2");
        PockiNoteOpts opts = default_opts(4);
        opts.release_sec = 0.90f;
        pocki_cmd_note_on(eng, 0, 11u, 4, 14, 0.0f, 0.85f, &opts);
        for (int b = 0; b < 30; b++) pocki_render(eng, buf, 256u);
        pocki_cmd_note_off(eng, 0, 11u, -1.0f);  /* enters 0.90s release */
        for (int b = 0; b < 4; b++) pocki_render(eng, buf, 256u);
        pocki_cmd_choke_track(eng, 0, 4, 0.01f); /* choke must tighten release to 10 ms */
        for (int b = 0; b < 16; b++) pocki_render(eng, buf, 256u);
        CHECK(peak_buf(buf, 256u) < 1e-4f, "CMD_CHOKE_TRACK shortened already-releasing voice");
        free(eng);
    }
    return 1;
}

/* Medium/Low: CMD_VOICE_RESUME restores decayed envelope toward sustain_lvl and
 * cancels stale pending CMD_NOTE_OFFs while preserving later ones */
static int test_voice_resume_envelope_and_pending_noteoff(void) {
    PockiEngine *eng = alloc_engine(1337u);
    CHECK(eng != NULL, "alloc engine");
    float buf[256 * 2];
    PockiNoteOpts opts = default_opts(3);
    opts.attack_sec = 0.005f;
    opts.release_sec = 0.20f;
    pocki_cmd_note_on(eng, 0u, 77u, 1u, 1u, 0.0f, 0.85f, &opts); /* bass_saw */
    for (int b = 0; b < 25; b++) pocki_render(eng, buf, 256u);
    float sus_pk = peak_buf(buf, 256u);
    CHECK(sus_pk > 0.10f, "bass_saw sustaining before release");

    /* Release and let envelope decay ~140 ms (~70% down) */
    pocki_cmd_note_off(eng, 0u, 77u, 0.20f);
    for (int b = 0; b < 24; b++) pocki_render(eng, buf, 256u);
    float decayed_pk = peak_buf(buf, 256u);
    CHECK(decayed_pk < sus_pk * 0.55f, "envelope decayed during release");

    /* Queue stale future note_off (@ +512) BEFORE resume (@ +256): resume must
     * cancel the stale note_off and smoothly restore envelope toward sustain_lvl */
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    uint64_t now = t.sample_pos;
    pocki_cmd_note_off(eng, now + 512u, 77u, 0.01f);
    pocki_cmd_voice_resume(eng, now + 256u, 77u);
    for (int b = 0; b < 20; b++) pocki_render(eng, buf, 256u);
    float resumed_pk = peak_buf(buf, 256u);
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices == 1u, "stale pending note_off cancelled by CMD_VOICE_RESUME");
    CHECK(resumed_pk > sus_pk * 0.75f, "resumed legato voice recovered toward sustain level");

    free(eng);
    return 1;
}

/* Medium: timestamped CMD_CHOKE_TRACK preserves same-sample & future queued starts */
static int test_choke_track_preserves_future_starts(void) {
    PockiEngine *eng = alloc_engine(1337u);
    CHECK(eng != NULL, "alloc engine");
    float buf[256 * 2];
    PockiNoteOpts opts = default_opts(4);
    opts.attack_sec = 0.002f;
    opts.release_sec = 0.30f;

    /* Earlier note active before choke, then timestamped choke @ 1024 followed
     * immediately by a new note @ 1024 and drum @ 1536 on the same track */
    pocki_cmd_note_on(eng, 0u, 1u, 1u, 10u, 0.0f, 0.85f, &opts);
    pocki_cmd_choke_track(eng, 1024u, 1u, 0.01f);
    pocki_cmd_note_on(eng, 1024u, 2u, 1u, 10u, 12.0f, 0.85f, &opts);
    pocki_cmd_drum(eng, 1536u, 1u, 1u, 0.0f, 0.90f, 1.0f, 1.0f);

    for (int b = 0; b < 12; b++) pocki_render(eng, buf, 256u); /* render past 3072 */
    PockiTelemetry t;
    pocki_read_telemetry(eng, &t);
    CHECK(t.active_voices >= 2u, "same-sample note_on and future drum survived timestamped choke");
    CHECK(peak_buf(buf, 256u) > 0.05f, "post-choke voices audible");
    free(eng);
    return 1;
}

/* Medium: track mute & master fade-to-0 do not freeze ghost audio in delay/reverb buffers */
static int test_idle_gate_no_ghost_on_mute_and_fade(void) {
    float buf[256 * 2];

    /* 1. Track mute with ECHO ringing */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc engine 1");
        pocki_cmd_track_fx_ex(eng, 1u, 2u, POCKI_FX_ECHO, 1u, 0.80f, 0.50f, 0.70f);
        pocki_cmd_drum(eng, 0u, 1u, 7u, 0.0f, 1.0f, 1.0f, 1.0f);
        for (int b = 0; b < 30; b++) pocki_render(eng, buf, 256u);
        /* Mute track 1 and let echo decay & go idle (~16 s) */
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 1u, 0u);
        for (int b = 0; b < 2800; b++) pocki_render(eng, buf, 256u);
        /* Unmute and trigger an ultra-quiet hit -> must not blast frozen echo */
        pocki_cmd_track_mix(eng, 1u, 0.80f, 0.0f, 0u, 0u);
        pocki_cmd_drum(eng, 0u, 1u, 14u, 0.0f, 0.0005f, 0.2f, 1.0f);
        float wake_pk = 0.0f;
        for (int b = 0; b < 120; b++) {
            pocki_render(eng, buf, 256u);
            float p = peak_buf(buf, 256u);
            if (p > wake_pk) wake_pk = p;
        }
        CHECK(wake_pk < 0.005f, "no ghost echo burst after unmuting track");
        free(eng);
    }

    /* 2. Master fade to 0 with Hall SPACE reverb ringing */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc engine 2");
        pocki_cmd_track_fx_ex(eng, 1u, 3u, POCKI_FX_SPACE, 1u, 0.90f, 0.30f, 0.80f);
        pocki_cmd_drum(eng, 0u, 1u, 7u, 0.0f, 1.0f, 1.0f, 1.0f);
        for (int b = 0; b < 30; b++) pocki_render(eng, buf, 256u);
        /* Fade master to 0 and let hall reverb decay & go idle (~12 s) */
        pocki_cmd_master(eng, 0.85f, 0.0f, 120.0f, 1u, 0.0f, 0u);
        for (int b = 0; b < 2200; b++) pocki_render(eng, buf, 256u);
        /* Fade back in and wake with quiet hit -> must not blast frozen hall tail */
        pocki_cmd_master(eng, 0.85f, 1.0f, 120.0f, 1u, 0.0f, 0u);
        pocki_cmd_drum(eng, 0u, 1u, 14u, 0.0f, 0.0005f, 0.2f, 1.0f);
        float wake_pk = 0.0f;
        for (int b = 0; b < 60; b++) {
            pocki_render(eng, buf, 256u);
            float p = peak_buf(buf, 256u);
            if (p > wake_pk) wake_pk = p;
        }
        CHECK(wake_pk < 0.005f, "no ghost hall reverb burst after fading master back in");
        free(eng);
    }
    return 1;
}

/* Low: explicit attack_sec=0, KS low note @ 96kHz + custom attack, odd_wave SVF
 * crossfade continuity, and electronic kick / perc_wood drum_tone low-pass */
static int test_dsp_parameter_edge_cases(void) {
    float buf[256 * 2];

    /* 1. attack_sec = 0.0f overrides pad_warm's slow 0.35s preset attack */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc");
        PockiNoteOpts o = default_opts(4);
        o.attack_sec = 0.0f;
        pocki_cmd_note_on(eng, 0u, 1u, 1u, 14u, 0.0f, 0.9f, &o); /* pad_warm */
        pocki_render(eng, buf, 256u);
        CHECK(peak_buf(buf, 256u) > 0.04f, "explicit attack_sec=0.0f starts immediately on pad_warm");
        free(eng);
    }

    /* 2. KS at 96 kHz plays low C2 (-24 semis, period ~1468 > 1024) and honors custom attack */
    {
        size_t sz = pocki_mem_size();
        PockiEngine *eng = (PockiEngine *)calloc(1, sz);
        CHECK(eng && pocki_init(eng, 96000.0f, 1337u) == 1, "init 96kHz");
        PockiNoteOpts o = default_opts(4);
        o.attack_sec = 0.05f;
        pocki_cmd_note_on(eng, 0u, 2u, 1u, 22u, -24.0f, 0.9f, &o);
        pocki_render(eng, buf, 256u); /* first 2.6 ms of 50 ms attack */
        float early = peak_buf(buf, 256u);
        float late = 0.0f;
        for (int b = 0; b < 30; b++) {
            pocki_render(eng, buf, 256u);
            CHECK(is_finite_buf(buf, 256u), "96kHz low KS finite");
            float p = peak_buf(buf, 256u);
            if (p > late) late = p;
        }
        CHECK(late > 0.05f && late > early * 2.0f, "KS honors custom attack_sec and renders low note at 96kHz");
        free(eng);
    }

    /* 3. odd_wave tone sweep across 0.45 stays continuous (no hard SVF pop) */
    {
        PockiEngine *eng = alloc_engine(1337u);
        CHECK(eng != NULL, "alloc");
        PockiNoteOpts o = default_opts(4);
        o.bright = 0.55f;
        pocki_cmd_note_on(eng, 0u, 3u, 1u, 30u, 0.0f, 0.85f, &o);
        for (int b = 0; b < 10; b++) pocki_render(eng, buf, 256u);
        float prev = buf[255 * 2];
        float max_jump = 0.0f;
        for (int s = 0; s < 10; s++) {
            pocki_cmd_voice_tone(eng, 0u, 3u, 0.55f - 0.02f * (float)s, 0.0f);
            pocki_render(eng, buf, 256u);
            float j = fabsf(buf[0] - prev);
            if (j > max_jump) max_jump = j;
            prev = buf[255 * 2];
        }
        CHECK(max_jump < 0.20f, "odd_wave tone sweep across 0.45 is smooth");
        free(eng);
    }

    /* 4. kick_808 and perc_wood respond to drum_tone < 0.80 */
    for (int k = 0; k < 2; k++) {
        uint16_t did = (k == 0) ? 1u : 27u; /* kick_808, perc_wood */
        PockiEngine *e1 = alloc_engine(99u);
        PockiEngine *e2 = alloc_engine(99u);
        float b1[256 * 2], b2[256 * 2];
        pocki_cmd_drum(e1, 0u, 1u, did, 0.0f, 0.9f, 1.0f, 1.0f);
        pocki_cmd_drum(e2, 0u, 1u, did, 0.0f, 0.9f, 1.0f, 0.25f);
        float diff = 0.0f;
        for (int blk = 0; blk < 6; blk++) {
            pocki_render(e1, b1, 256u);
            pocki_render(e2, b2, 256u);
            for (int i = 0; i < 512; i++) {
                float d = fabsf(b1[i] - b2[i]);
                if (d > diff) diff = d;
            }
        }
        CHECK(diff > 0.01f, "drum_tone low-pass measurably shapes kick_808 and perc_wood");
        free(e1);
        free(e2);
    }
    return 1;
}

/* Every echo division keeps time down to the slowest tempo (60 BPM: 1/2 = 2 s) */
static int test_echo_in_time_at_slow_tempos(void) {
    static const float bpms[3] = { 60.0f, 90.0f, 115.0f };
    static const float beats[5] = { 0.5f, 0.75f, 1.0f, 1.5f, 2.0f };
    static float buf[512 * 2];
    for (int t = 0; t < 3; t++) {
        for (int d = 0; d < 5; d++) {
            PockiEngine *eng = alloc_engine(7u);
            CHECK(eng != NULL, "alloc_engine");
            pocki_cmd_master(eng, 0.8f, 1.0f, bpms[t], 0u, 0.0f, 0u);
            pocki_cmd_track_fx_ex(eng, 1u, 0u, POCKI_FX_ECHO, 1u, 1.0f, (float)d * 0.25f, 0.0f);
            for (int i = 0; i < 100; i++) pocki_render(eng, buf, 512u);   /* delay settles */
            PockiTelemetry tm;
            pocki_read_telemetry(eng, &tm);
            uint32_t want = (uint32_t)(beats[d] * 60.0f / bpms[t] * SR);
            pocki_cmd_drum(eng, tm.sample_pos, 1u, 7u, 0.0f, 1.0f, 0.3f, 1.0f);
            /* the loudest sample after the dry hit is over: the first repeat */
            uint32_t at = 0u, pos = 0u;
            float best = 0.0f;
            while (pos < want + 8820u) {
                pocki_render(eng, buf, 512u);
                for (uint32_t n = 0; n < 512u; n++, pos++) {
                    float a = fabsf(buf[n * 2u]);
                    if (pos > 8820u && a > best) { best = a; at = pos; }
                }
            }
            free(eng);
            CHECK(best > 0.01f, "echo repeat is audible");
            CHECK(fabsf((float)at - (float)want) < 0.03f * SR, "echo repeat lands on its division");
        }
    }
    return 1;
}

static void run_test(const char *name, int (*fn)(void)) {
    if (fn()) {
        printf("  PASS  %s\n", name);
        g_pass++;
    } else {
        printf("  FAIL  %s\n", name);
        g_fail++;
    }
}

int main(void) {
    printf("=== pockidsp C unit tests (arena = %zu bytes) ===\n", pocki_mem_size());
    run_test("dsp_math_accuracy",           test_dsp_math_accuracy);
    run_test("idle_silence",                test_idle_silence);
    run_test("note_lifecycle",              test_note_lifecycle);
    run_test("sample_accurate_offset",      test_sample_accurate_offset);
    run_test("out_of_order_and_immediate",  test_out_of_order_and_immediate);
    run_test("voice_budget_and_stealing",   test_voice_budget_and_stealing);
    run_test("pitch_glide_and_register",    test_pitch_glide_and_register);
    run_test("drums_choke_and_pump",        test_drums_choke_and_pump);
    run_test("limiter_ceiling",             test_limiter_ceiling);
    run_test("fx_and_reset",                test_fx_and_reset);
    run_test("telemetry_xruns",             test_telemetry_xruns);
    run_test("determinism",                 test_determinism);
    run_test("cancel_future",               test_cancel_future);
    run_test("render_i16",                  test_render_i16);
    run_test("n2_vertical_slice",           test_n2_vertical_slice);
    run_test("denormal_silent_tail",        test_denormal_silent_tail);
    run_test("pending_fifo_order",          test_pending_fifo_order);
    run_test("cmd_drops_telemetry",         test_cmd_drops_telemetry);
    run_test("note_off_cancels_pending",    test_note_off_cancels_pending_note_on);
    run_test("cancel_future_keeps_offs",    test_cancel_future_preserves_note_offs);
    run_test("n3_all_34_patches",           test_n3_all_34_patches);
    run_test("n3_all_40_drums_choke_pump",  test_n3_all_40_drums_choke_pump);
    run_test("attack_release_not_swapped",  test_attack_release_opts_not_swapped);
    run_test("n4_all_10_track_fx",          test_n4_all_10_track_fx);
    run_test("n4_pan_pump_master_live_fx",  test_n4_pan_pump_and_master_live_fx);
    run_test("n4_reset_zeroes_all_fx",      test_n4_reset_zeroes_all_fx);
    run_test("non_finite_command_hardening", test_non_finite_command_hardening);
    run_test("random_adversarial_stress",   test_random_adversarial_stress);
    run_test("idle_gate_wake_and_flush",    test_idle_gate_wake_and_flush);
    run_test("bench_setup_heavy_smoke",     test_bench_setup_heavy_smoke);
    run_test("fx_wave2_and_multifilter",    test_fx_wave2_and_multifilter);
    run_test("custom_synth_patch",          test_custom_synth_patch);
    run_test("gate_follows_bar",            test_gate_follows_bar);
    run_test("pcm_bank_blob_roundtrip",     test_pcm_bank_blob_roundtrip);
    run_test("pcm_bank_copy",               test_pcm_bank_copy);
    run_test("shimmer_short_hit_and_idle",  test_shimmer_short_hit_and_idle);
    run_test("organ_leslie_continuous",     test_organ_leslie_continuous);
    run_test("pcm_drums_high_sample_rates", test_pcm_drums_high_sample_rates);
    run_test("choke_and_kill_releasing",    test_choke_and_kill_releasing_voice);
    run_test("voice_resume_env_and_noteoff",test_voice_resume_envelope_and_pending_noteoff);
    run_test("choke_preserves_future",      test_choke_track_preserves_future_starts);
    run_test("idle_gate_no_ghost_mute_fade",test_idle_gate_no_ghost_on_mute_and_fade);
    run_test("dsp_parameter_edge_cases",    test_dsp_parameter_edge_cases);
    run_test("echo_in_time_slow_tempos",    test_echo_in_time_at_slow_tempos);
    printf("Result: %d passed, %d failed\n", g_pass, g_fail);
    return g_fail ? 1 : 0;
}
