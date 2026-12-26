/*
 * native/src/fast_keys.c — Button thread: drum pads that skip the screen frame
 *
 * The app looks at the buttons once per screen frame (up to 16.7 ms after a
 * press). On the handheld image this thread reads the built-in buttons from
 * the kernel itself and queues the drum hit at once. Lua stays in charge: each
 * frame it says what every pad would play and which other buttons it assumed
 * were held (pocki_keys_arm). A press that doesn't fit is left to Lua.
 *
 * Both sides see every press, in either order, so a small state per pad
 * settles who plays it:
 *   thread first:  IDLE -> PLAYED or DECLINED; Lua's take puts it back to IDLE
 *   Lua first:     IDLE -> TAKEN (Lua plays); the thread puts it back to IDLE
 *   PLAYED_UP:     played, and let go before Lua took it: a tap shorter than
 *                  a frame, which Lua's own polling can miss
 */
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1                    /* pipe2, O_CLOEXEC */
#endif
#include "pockidsp.h"

#if defined(__linux__) && !defined(__ANDROID__)

#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

enum { ST_IDLE, ST_PLAYED, ST_DECLINED, ST_TAKEN, ST_PLAYED_UP };

#define KEYS_PRIO 72                    /* just above the audio thread (70) */
#define PAD_BITS  (((1u << POCKI_KEYS_PADS) - 1u) << POCKI_KEYS_FIRST_PAD)
#define BITS_LONG (8 * sizeof(unsigned long))
#define TEST_BIT(b, a) (((a)[(b) / BITS_LONG] >> ((b) % BITS_LONG)) & 1ul)

static pthread_t g_thread;
static int g_live = 0;                  /* main thread only: g_thread needs a join */
static int g_fd = -1;
static int g_stop[2] = { -1, -1 };
static PockiEngine *g_eng;
static uint16_t g_code[POCKI_KEYS_BUTTONS];
static uint32_t g_down;                 /* button thread only */
static _Atomic int g_alive;
static _Atomic int g_state[POCKI_KEYS_PADS];
static _Atomic uint32_t g_played, g_declined, g_worst_us;

/* What the pads play now: written by Lua's thread, seqlock like the telemetry */
typedef struct {
    uint32_t armed, others;
    PockiPadHit hit[POCKI_KEYS_PADS];
} Plan;
static _Atomic uint32_t g_plan_seq;
static Plan g_plan;

static void plan_write(const Plan *p) {
    uint32_t s = atomic_load_explicit(&g_plan_seq, memory_order_relaxed);
    atomic_store_explicit(&g_plan_seq, s + 1u, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    g_plan = *p;
    atomic_store_explicit(&g_plan_seq, s + 2u, memory_order_release);
}

/* Bounded: this thread outranks the writer and must never spin on it */
static int plan_read(Plan *out) {
    for (int i = 0; i < 4; i++) {
        uint32_t a = atomic_load_explicit(&g_plan_seq, memory_order_acquire);
        if (a & 1u) continue;
        *out = g_plan;
        atomic_thread_fence(memory_order_acquire);
        if (a == atomic_load_explicit(&g_plan_seq, memory_order_relaxed)) return 1;
    }
    return 0;
}

static void note_delay(const struct input_event *ev) {
    struct timespec now;
    if (ev->time.tv_sec == 0 || clock_gettime(CLOCK_MONOTONIC, &now) != 0) return;
    long long us = ((long long)now.tv_sec - ev->time.tv_sec) * 1000000ll
                 + now.tv_nsec / 1000 - ev->time.tv_usec;
    if (us > 0 && us < 1000000 && (uint32_t)us > atomic_load(&g_worst_us)) atomic_store(&g_worst_us, (uint32_t)us);
}

static void pad_down(int pad, const struct input_event *ev) {
    Plan p;
    int fits = plan_read(&p) && p.armed && p.others == (g_down & ~PAD_BITS);
    int s = atomic_load(&g_state[pad]);
    for (;;) {
        if (s == ST_TAKEN) {            /* Lua got here first and plays it */
            if (atomic_compare_exchange_weak(&g_state[pad], &s, ST_IDLE)) return;
        } else if (atomic_compare_exchange_weak(&g_state[pad], &s, fits ? ST_PLAYED : ST_DECLINED)) {
            break;
        }
    }
    if (!fits) { atomic_fetch_add(&g_declined, 1u); return; }
    const PockiPadHit *h = &p.hit[pad];
    pocki_cmd_drum_live(g_eng, h->track, h->drum, h->semis, h->vel, h->decay, h->tone);
    atomic_fetch_add(&g_played, 1u);
    note_delay(ev);
}

static void pad_up(int pad) {
    int s = ST_PLAYED;
    if (atomic_compare_exchange_strong(&g_state[pad], &s, ST_PLAYED_UP)) return;
    /* TAKEN here is left over from a press this thread never saw */
    s = ST_TAKEN;
    atomic_compare_exchange_strong(&g_state[pad], &s, ST_IDLE);
}

/* Which buttons are down now (at the start, and after the kernel dropped events) */
static void resync(void) {
    unsigned long keys[KEY_CNT / BITS_LONG + 1];
    memset(keys, 0, sizeof keys);
    g_down = 0u;
    if (ioctl(g_fd, EVIOCGKEY(sizeof keys), keys) >= 0) {
        for (int i = 0; i < POCKI_KEYS_BUTTONS; i++)
            if (g_code[i] && TEST_BIT(g_code[i], keys)) g_down |= 1u << i;
    }
    for (int i = 0; i < POCKI_KEYS_PADS; i++) atomic_store(&g_state[i], ST_IDLE);
}

static void on_event(const struct input_event *ev) {
    if (ev->type == EV_SYN && ev->code == SYN_DROPPED) { resync(); return; }
    if (ev->type != EV_KEY || ev->value > 1) return;
    for (int i = 0; i < POCKI_KEYS_BUTTONS; i++) {
        if (g_code[i] != ev->code) continue;
        int pad = i - POCKI_KEYS_FIRST_PAD, is_pad = pad >= 0 && pad < POCKI_KEYS_PADS;
        if (ev->value) {
            g_down |= 1u << i;
            if (is_pad) pad_down(pad, ev);
        } else {
            g_down &= ~(1u << i);
            if (is_pad) pad_up(pad);
        }
        return;
    }
}

static void *keys_main(void *arg) {
    (void)arg;
    struct sched_param sp;
    memset(&sp, 0, sizeof sp);
    sp.sched_priority = KEYS_PRIO;
    pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp);   /* not allowed: stays normal */
    struct pollfd pf[2] = { { .fd = g_fd, .events = POLLIN }, { .fd = g_stop[0], .events = POLLIN } };
    for (;;) {
        if (poll(pf, 2, -1) < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pf[1].revents) break;
        struct input_event ev[16];
        ssize_t n = read(g_fd, ev, sizeof ev);
        if (n < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (n < (ssize_t)sizeof ev[0]) break;                 /* the device went away */
        for (size_t i = 0; i < (size_t)n / sizeof ev[0]; i++) on_event(&ev[i]);
    }
    atomic_store(&g_alive, 0);
    return NULL;
}

int pocki_keys_start_fd(PockiEngine *eng, int fd, const uint16_t *codes) {
    pocki_keys_stop();
    if (!eng || fd < 0 || !codes || pipe2(g_stop, O_CLOEXEC) != 0) {
        if (fd >= 0) close(fd);
        return 0;
    }
    g_eng = eng;
    g_fd = fd;
    memcpy(g_code, codes, sizeof g_code);
    Plan none;
    memset(&none, 0, sizeof none);
    plan_write(&none);
    atomic_store(&g_played, 0u);
    atomic_store(&g_declined, 0u);
    atomic_store(&g_worst_us, 0u);
    int clk = CLOCK_MONOTONIC;
    (void)ioctl(fd, EVIOCSCLOCKID, &clk);
    resync();
    atomic_store(&g_alive, 1);
    if (pthread_create(&g_thread, NULL, keys_main, NULL) != 0) {
        atomic_store(&g_alive, 0);
        g_live = 1;                     /* so stop closes the files, without a join */
        g_eng = NULL;
        pocki_keys_stop();
        return 0;
    }
    g_live = 1;
    return 1;
}

/* `index`: each button's number in SDL's joystick (0-based). SDL numbers a
 * Linux joystick's buttons in the order of their key codes: from BTN_JOYSTICK
 * up, then the ones below it. */
int pocki_keys_start(PockiEngine *eng, const char *device, const int16_t *index) {
    if (!eng || !device || !index) return 0;
    for (int n = 0; n < 32; n++) {
        char path[32], name[128] = "";
        snprintf(path, sizeof path, "/dev/input/event%d", n);
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0) continue;
        unsigned long has[KEY_CNT / BITS_LONG + 1];
        memset(has, 0, sizeof has);
        if (ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0 || strcmp(name, device) != 0
            || ioctl(fd, EVIOCGBIT(EV_KEY, sizeof has), has) < 0) {
            close(fd);
            continue;
        }
        uint16_t codes[POCKI_KEYS_BUTTONS];
        memset(codes, 0, sizeof codes);
        int found = 0, k = 0;
        for (int j = 0; j < KEY_MAX; j++) {
            int code = (j + BTN_JOYSTICK) % KEY_MAX;
            if (!TEST_BIT(code, has)) continue;
            for (int i = 0; i < POCKI_KEYS_BUTTONS; i++)
                if (index[i] == k) { codes[i] = (uint16_t)code; found++; }
            k++;
        }
        if (found != POCKI_KEYS_BUTTONS) { close(fd); return 0; }
        return pocki_keys_start_fd(eng, fd, codes);
    }
    return 0;
}

void pocki_keys_stop(void) {
    if (g_live && g_eng) {
        char c = 0;
        while (write(g_stop[1], &c, 1) < 0 && errno == EINTR) {}
        pthread_join(g_thread, NULL);
    }
    g_live = 0;
    g_eng = NULL;
    if (g_fd >= 0) close(g_fd);
    for (int i = 0; i < 2; i++) {
        if (g_stop[i] >= 0) close(g_stop[i]);
        g_stop[i] = -1;
    }
    g_fd = -1;
    atomic_store(&g_alive, 0);
}

int pocki_keys_running(void) { return atomic_load(&g_alive); }

void pocki_keys_arm(uint32_t others, const PockiPadHit *hits) {
    Plan p;
    memset(&p, 0, sizeof p);
    if (hits) {
        p.armed = 1u;
        p.others = others & ~PAD_BITS;
        memcpy(p.hit, hits, sizeof p.hit);
    }
    plan_write(&p);
}

int pocki_keys_take(int pad) {
    if (pad < 0 || pad >= POCKI_KEYS_PADS || !atomic_load(&g_alive)) return 0;
    int s = atomic_load(&g_state[pad]), next;
    do {
        next = (s == ST_IDLE || s == ST_TAKEN) ? ST_TAKEN : ST_IDLE;
    } while (!atomic_compare_exchange_weak(&g_state[pad], &s, next));
    return s == ST_PLAYED || s == ST_PLAYED_UP;
}

int pocki_keys_take_tap(int pad) {
    if (pad < 0 || pad >= POCKI_KEYS_PADS) return 0;
    int s = ST_PLAYED_UP;
    return atomic_compare_exchange_strong(&g_state[pad], &s, ST_IDLE);
}

void pocki_keys_forget(void) {
    for (int i = 0; i < POCKI_KEYS_PADS; i++) {
        int s = atomic_load(&g_state[i]);
        while (s != ST_IDLE && s != ST_TAKEN && !atomic_compare_exchange_weak(&g_state[i], &s, ST_IDLE)) {}
    }
}

void pocki_keys_stats(uint32_t *played, uint32_t *declined, uint32_t *worst_us) {
    if (played) *played = atomic_load(&g_played);
    if (declined) *declined = atomic_load(&g_declined);
    if (worst_us) *worst_us = atomic_load(&g_worst_us);
}

#else  /* no evdev here: Lua plays every press, as before */

int  pocki_keys_start(PockiEngine *eng, const char *device, const int16_t *index) { (void)eng; (void)device; (void)index; return 0; }
int  pocki_keys_start_fd(PockiEngine *eng, int fd, const uint16_t *codes) { (void)eng; (void)fd; (void)codes; return 0; }
void pocki_keys_stop(void) {}
int  pocki_keys_running(void) { return 0; }
void pocki_keys_arm(uint32_t others, const PockiPadHit *hits) { (void)others; (void)hits; }
int  pocki_keys_take(int pad) { (void)pad; return 0; }
int  pocki_keys_take_tap(int pad) { (void)pad; return 0; }
void pocki_keys_forget(void) {}
void pocki_keys_stats(uint32_t *played, uint32_t *declined, uint32_t *worst_us) {
    if (played) *played = 0u;
    if (declined) *declined = 0u;
    if (worst_us) *worst_us = 0u;
}

#endif
