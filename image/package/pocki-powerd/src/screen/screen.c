/* screen.c: put the picture on the screen through the kernel's own display
 * interface (DRM/KMS), with two plain buffers that swap at the refresh.
 *
 * The ioctls are called directly, so there is no libdrm to load. The buffers
 * are 32-bit linear, which is what pocki-usbd's screenshots read. */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include "pockiscreen.h"

#define GAME_W 640
#define GAME_H 480
#define MAXTILES ((GAME_W / TILE_W) * (GAME_H / TILE_H))
#define REFRESH_NS 16666667ll

static int fd = -1;
static uint32_t crtc, connector;
static int crtc_index;
static struct drm_mode_modeinfo mode;
static struct {
	uint32_t fb, pitch;
	uint8_t *map;
	uint8_t stale[MAXTILES]; /* tiles that changed since this buffer was last shown */
} buf[2];
static int back; /* the hidden one */
static long long last_ns;

static int xioctl(unsigned long req, void *arg)
{
	int r;
	do {
		r = ioctl(fd, req, arg);
	} while (r < 0 && (errno == EINTR || errno == EAGAIN));
	return r;
}

static long long now_ns(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000000000ll + t.tv_nsec;
}

/* Keep time without the screen's help */
static void wait_a_refresh(void)
{
	long long left = last_ns + REFRESH_NS - now_ns();
	if (left > 0 && left <= REFRESH_NS) {
		struct timespec t = {0, left};
		nanosleep(&t, NULL);
	}
}

/* Find a connected display on this card: its connector, mode and a CRTC */
static int find_output(void)
{
	struct drm_mode_card_res res = {0};
	uint32_t crtcs[16], conns[16], encs[16];
	uint32_t i, j;

	if (xioctl(DRM_IOCTL_MODE_GETRESOURCES, &res) || !res.count_crtcs || !res.count_connectors)
		return 0;
	if (res.count_crtcs > 16 || res.count_connectors > 16)
		return 0;
	res.count_fbs = res.count_encoders = 0;
	res.crtc_id_ptr = (uintptr_t)crtcs;
	res.connector_id_ptr = (uintptr_t)conns;
	if (xioctl(DRM_IOCTL_MODE_GETRESOURCES, &res) || res.count_crtcs > 16 ||
	    res.count_connectors > 16)
		return 0;
	for (i = 0; i < res.count_connectors; i++) {
		struct drm_mode_get_connector c = {.connector_id = conns[i]};
		struct drm_mode_modeinfo *modes;
		uint32_t nmodes, m, best = 0;

		if (xioctl(DRM_IOCTL_MODE_GETCONNECTOR, &c) || c.connection != 1 || !c.count_modes)
			continue;
		if (c.count_encoders > 16)
			continue;
		nmodes = c.count_modes;
		modes = calloc(nmodes, sizeof(*modes));
		if (!modes)
			return 0;
		c.modes_ptr = (uintptr_t)modes;
		c.encoders_ptr = (uintptr_t)encs;
		c.count_props = 0;
		if (xioctl(DRM_IOCTL_MODE_GETCONNECTOR, &c) || !c.count_modes ||
		    c.count_modes > nmodes || c.count_encoders > 16) {
			free(modes);
			continue;
		}
		for (m = 0; m < c.count_modes; m++)
			if (modes[m].hdisplay == GAME_W && modes[m].vdisplay == GAME_H) {
				best = m; /* the game's own size: the panel, or a TV's VGA mode */
				break;
			} else if (modes[m].type & DRM_MODE_TYPE_PREFERRED) {
				best = m;
			}
		mode = modes[best];
		free(modes);
		connector = c.connector_id;
		for (j = 0; j < c.count_encoders; j++) {
			struct drm_mode_get_encoder e = {.encoder_id = encs[j]};
			uint32_t k;
			if (xioctl(DRM_IOCTL_MODE_GETENCODER, &e))
				continue;
			for (k = 0; k < res.count_crtcs; k++)
				if (e.possible_crtcs & (1u << k)) {
					crtc = crtcs[k];
					crtc_index = k;
					return 1;
				}
		}
	}
	return 0;
}

static int make_buffer(int i)
{
	struct drm_mode_create_dumb d = {
	    .width = mode.hdisplay, .height = mode.vdisplay, .bpp = 32};
	struct drm_mode_fb_cmd2 f = {0};
	struct drm_mode_map_dumb m = {0};
	void *p;

	if (xioctl(DRM_IOCTL_MODE_CREATE_DUMB, &d))
		return 0;
	f.width = mode.hdisplay;
	f.height = mode.vdisplay;
	f.pixel_format = DRM_FORMAT_XRGB8888;
	f.handles[0] = d.handle;
	f.pitches[0] = d.pitch;
	if (xioctl(DRM_IOCTL_MODE_ADDFB2, &f))
		return 0;
	m.handle = d.handle;
	if (xioctl(DRM_IOCTL_MODE_MAP_DUMB, &m))
		return 0;
	p = mmap(NULL, d.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, m.offset);
	if (p == MAP_FAILED)
		return 0;
	memset(p, 0, d.size);
	memset(buf[i].stale, 1, MAXTILES);
	buf[i].map = p;
	buf[i].fb = f.fb_id;
	buf[i].pitch = d.pitch;
	return 1;
}

static int set_mode(int i)
{
	struct drm_mode_crtc c = {0};
	c.crtc_id = crtc;
	c.fb_id = buf[i].fb;
	c.set_connectors_ptr = (uintptr_t)&connector;
	c.count_connectors = 1;
	c.mode = mode;
	c.mode_valid = 1;
	return xioctl(DRM_IOCTL_MODE_SETCRTC, &c) == 0;
}

/* Take the first card with a display on it. 0 (and why, in the log) if none. */
API int ps_open(void)
{
	int i;
	for (i = 0; i < 8; i++) {
		char path[32];
		snprintf(path, sizeof(path), "/dev/dri/card%d", i);
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0)
			continue;
		if (find_output())
			break; /* the display's card, not the GPU's */
		close(fd);
		fd = -1;
	}
	if (fd < 0) {
		fprintf(stderr, "[screen] no display found\n");
		return 0;
	}
	if (mode.hdisplay != GAME_W || mode.vdisplay != GAME_H) {
		fprintf(stderr, "[screen] this display is %dx%d, only %dx%d works\n",
			mode.hdisplay, mode.vdisplay, GAME_W, GAME_H);
		close(fd);
		fd = -1;
		return 0;
	}
	if (!make_buffer(0) || !make_buffer(1) || !set_mode(0)) {
		fprintf(stderr, "[screen] can't use the display: %s\n", strerror(errno));
		close(fd); /* frees the buffers and gives the console back */
		fd = -1;
		return 0;
	}
	back = 1;
	return 1;
}

/* Wait until the swap asked for has happened (the panel may be off: give up
 * after a while, the next frame tries again) */
static void wait_for_swap(void)
{
	long long until = now_ns() + 100000000ll;
	for (;;) {
		struct pollfd p = {.fd = fd, .events = POLLIN};
		int left = (int)((until - now_ns()) / 1000000);
		char ev[256];
		ssize_t n, at;

		if (left <= 0 || (poll(&p, 1, left) < 0 && errno != EINTR))
			return;
		if (!(p.revents & POLLIN))
			continue;
		n = read(fd, ev, sizeof(ev));
		for (at = 0; at + (ssize_t)sizeof(struct drm_event) <= n;) {
			struct drm_event e;
			memcpy(&e, ev + at, sizeof(e));
			if (e.type == DRM_EVENT_FLIP_COMPLETE)
				return;
			if (e.length < sizeof(e))
				break;
			at += e.length;
		}
	}
}

int screen_show(const uint32_t *px, int w, int h, const uint8_t *changed, int nchanged)
{
	int tw = (w + TILE_W - 1) / TILE_W, nt = tw * ((h + TILE_H - 1) / TILE_H), i, y;
	struct drm_mode_crtc_page_flip f = {0};

	if (fd < 0)
		return 1; /* tests without a display */
	if (!nchanged) {
		/* The same picture: nothing to copy or swap, only keep time */
		union drm_wait_vblank v = {0};
		v.request.type = _DRM_VBLANK_RELATIVE |
				 ((crtc_index << _DRM_VBLANK_HIGH_CRTC_SHIFT) &
				  _DRM_VBLANK_HIGH_CRTC_MASK);
		v.request.sequence = 1;
		if (xioctl(DRM_IOCTL_WAIT_VBLANK, &v))
			wait_a_refresh();
		last_ns = now_ns();
		return 1;
	}
	for (i = 0; i < nt; i++)
		if (changed[i])
			buf[0].stale[i] = buf[1].stale[i] = 1;
	for (i = 0; i < nt; i++) {
		int x0 = i % tw * TILE_W, y0 = i / tw * TILE_H;
		int n = (x0 + TILE_W > w ? w - x0 : TILE_W) * 4;
		if (!buf[back].stale[i])
			continue;
		buf[back].stale[i] = 0;
		for (y = y0; y < y0 + TILE_H && y < h; y++)
			memcpy(buf[back].map + y * buf[back].pitch + x0 * 4, px + y * w + x0, n);
	}
	f.crtc_id = crtc;
	f.fb_id = buf[back].fb;
	f.flags = DRM_MODE_PAGE_FLIP_EVENT;
	if (xioctl(DRM_IOCTL_MODE_PAGE_FLIP, &f) == 0) {
		wait_for_swap();
	} else if (errno == EBUSY) {
		/* The last swap never reported back: wait for it, then retry once */
		wait_for_swap();
		if (xioctl(DRM_IOCTL_MODE_PAGE_FLIP, &f) == 0)
			wait_for_swap();
		else if (!set_mode(back))
			return 0;
	} else if (!set_mode(back)) {
		if (errno == ENODEV)
			return 0;
		wait_a_refresh(); /* off for now, e.g. while going to sleep */
	}
	last_ns = now_ns();
	back ^= 1;
	return 1;
}
