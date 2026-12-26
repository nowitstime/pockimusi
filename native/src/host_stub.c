/*
 * native/src/host_stub.c — Fallback stubs when miniaudio host shim is disabled
 * (e.g. cross-compiling macOS dylibs from Linux without Apple SDK).
 */

#include "pockidsp.h"

int pocki_host_start(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    (void)eng;
    (void)sample_rate;
    (void)period_frames;
    return 0;
}

int pocki_host_start_async(PockiEngine *eng, float sample_rate, uint32_t period_frames) {
    return pocki_host_start(eng, sample_rate, period_frames);
}

int pocki_host_start_status(void) {
    return -1;
}

int pocki_host_open_ms(void) {
    return 0;
}

void pocki_host_stop(void) {}

int pocki_host_is_running(void) {
    return 0;
}

int pocki_host_poll(void) {
    return 0;
}

const char *pocki_host_describe(void) {
    return "none";
}

const char *pocki_host_backend_name(void) {
    return "unavailable";
}

/* Button thread (fast_keys.c): not here, the app plays every press */
int pocki_keys_start(PockiEngine *eng, const char *device, const int16_t *index) {
    (void)eng; (void)device; (void)index;
    return 0;
}

int pocki_keys_start_fd(PockiEngine *eng, int fd, const uint16_t *codes) {
    (void)eng; (void)fd; (void)codes;
    return 0;
}

void pocki_keys_stop(void) {}

int pocki_keys_running(void) {
    return 0;
}

void pocki_keys_arm(uint32_t others, const PockiPadHit *hits) {
    (void)others; (void)hits;
}

int pocki_keys_take(int pad) {
    (void)pad;
    return 0;
}

int pocki_keys_take_tap(int pad) {
    (void)pad;
    return 0;
}

void pocki_keys_forget(void) {}

void pocki_keys_stats(uint32_t *played, uint32_t *declined, uint32_t *worst_us) {
    if (played) *played = 0u;
    if (declined) *declined = 0u;
    if (worst_us) *worst_us = 0u;
}
