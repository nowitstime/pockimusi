/*
 * shot.c: a screenshot for pocki-usbd (SHOT), as a PNG.
 *
 * Reads the framebuffer the display is scanning out through DRM/KMS, so it
 * shows whatever is really on the screen (LÖVE, or the console) without any
 * help from the game: GETPLANE gives the framebuffer, GETFB2 (root only) a
 * handle to its memory, and that gets mapped and copied. The backlight level
 * isn't part of it.
 *
 * The game flips between buffers 60 times a second and draws into the ones
 * that aren't on screen, so the copy starts right after a flip and is redone
 * if the display had moved on by the time it finished.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <zlib.h>

#include "shot.h"

#define MAX_PLANES 32
#define FLIP_WAIT_MS 50     /* a screen that isn't flipping is copied as it is */
#define TRIES 4

static int xioctl(int fd, unsigned long req, void *arg)
{
	int r;
	do
		r = ioctl(fd, req, arg);
	while (r < 0 && (errno == EINTR || errno == EAGAIN));
	return r;
}

/* The framebuffer on a plane, 0 if the plane is off */
static uint32_t plane_fb(int fd, uint32_t plane)
{
	struct drm_mode_get_plane p = { .plane_id = plane };
	if (xioctl(fd, DRM_IOCTL_MODE_GETPLANE, &p) < 0 || !p.crtc_id)
		return 0;
	return p.fb_id;
}

/* The plane showing the largest framebuffer (the game; there is only one) */
static uint32_t find_plane(int fd)
{
	struct drm_set_client_cap cap = { DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1 };
	uint32_t ids[MAX_PLANES], best = 0;
	struct drm_mode_get_plane_res res = { .plane_id_ptr = (uintptr_t)ids,
					      .count_planes = MAX_PLANES };
	uint64_t best_area = 0;
	uint32_t i;
	xioctl(fd, DRM_IOCTL_SET_CLIENT_CAP, &cap);   /* lists the primary plane too */
	if (xioctl(fd, DRM_IOCTL_MODE_GETPLANERESOURCES, &res) < 0)
		return 0;
	for (i = 0; i < res.count_planes && i < MAX_PLANES; i++) {
		struct drm_mode_fb_cmd fb = { .fb_id = plane_fb(fd, ids[i]) };
		struct drm_gem_close gem = { 0 };
		if (!fb.fb_id || xioctl(fd, DRM_IOCTL_MODE_GETFB, &fb) < 0)
			continue;
		if (fb.handle) {
			gem.handle = fb.handle;
			xioctl(fd, DRM_IOCTL_GEM_CLOSE, &gem);
		}
		if ((uint64_t)fb.width * fb.height > best_area) {
			best_area = (uint64_t)fb.width * fb.height;
			best = ids[i];
		}
	}
	return best;
}

/* Copy one framebuffer out. 0, or -1 with a reason in err */
static int copy_fb(int fd, uint32_t fb_id, unsigned char **buf, size_t *buf_len,
		   struct drm_mode_fb_cmd2 *fb, char *err, size_t err_len)
{
	struct drm_mode_map_dumb map = { 0 };
	struct drm_gem_close gem = { 0 };
	struct dma_buf_sync sync = { DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ };
	unsigned char *mem = MAP_FAILED;
	int prime = -1, ret = -1;
	size_t len;

	memset(fb, 0, sizeof(*fb));
	fb->fb_id = fb_id;
	if (xioctl(fd, DRM_IOCTL_MODE_GETFB2, fb) < 0 || !fb->handles[0]) {
		snprintf(err, err_len, "can't read the framebuffer");
		return -1;
	}
	gem.handle = fb->handles[0];
	if ((fb->flags & DRM_MODE_FB_MODIFIERS) && fb->modifier[0] != DRM_FORMAT_MOD_LINEAR &&
	    fb->modifier[0] != DRM_FORMAT_MOD_INVALID) {
		snprintf(err, err_len, "framebuffer isn't linear (modifier %llx)",
			 (unsigned long long)fb->modifier[0]);
		goto out;
	}
	len = fb->offsets[0] + (size_t)fb->pitches[0] * fb->height;

	/* Mesa allocates scanout buffers as the display driver's dumb buffers;
	 * one that was imported from the GPU instead only maps as a dma-buf */
	map.handle = fb->handles[0];
	if (xioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map) == 0)
		mem = mmap(NULL, len, PROT_READ, MAP_SHARED, fd, (off_t)map.offset);
	if (mem == MAP_FAILED) {
		struct drm_prime_handle p = { .handle = fb->handles[0], .flags = DRM_CLOEXEC, .fd = -1 };
		if (xioctl(fd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &p) == 0) {
			prime = p.fd;
			mem = mmap(NULL, len, PROT_READ, MAP_SHARED, prime, 0);
		}
	}
	if (mem == MAP_FAILED) {
		snprintf(err, err_len, "can't map the framebuffer: %s", strerror(errno));
		goto out;
	}
	if (*buf_len != len) {
		free(*buf);
		*buf = malloc(len);
		*buf_len = *buf ? len : 0;
	}
	if (*buf) {
		if (prime >= 0)
			xioctl(prime, DMA_BUF_IOCTL_SYNC, &sync);
		memcpy(*buf, mem, len);
		if (prime >= 0) {
			sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
			xioctl(prime, DMA_BUF_IOCTL_SYNC, &sync);
		}
		ret = 0;
	} else {
		snprintf(err, err_len, "out of memory");
	}
	munmap(mem, len);
out:
	if (prime >= 0)
		close(prime);
	xioctl(fd, DRM_IOCTL_GEM_CLOSE, &gem);
	return ret;
}

/* One row to RGB; 0 for a pixel format we don't know */
static int row_rgb(uint32_t format, const unsigned char *in, unsigned char *out, uint32_t width)
{
	uint32_t x;
	switch (format) {
	case DRM_FORMAT_XRGB8888:
	case DRM_FORMAT_ARGB8888:
		for (x = 0; x < width; x++, in += 4, out += 3) {
			out[0] = in[2];
			out[1] = in[1];
			out[2] = in[0];
		}
		return 1;
	case DRM_FORMAT_XBGR8888:
	case DRM_FORMAT_ABGR8888:
		for (x = 0; x < width; x++, in += 4, out += 3)
			memcpy(out, in, 3);
		return 1;
	case DRM_FORMAT_RGB565:
		for (x = 0; x < width; x++, in += 2, out += 3) {
			unsigned v = in[0] | in[1] << 8;
			unsigned r = v >> 11, g = (v >> 5) & 63, b = v & 31;
			out[0] = (unsigned char)(r << 3 | r >> 2);
			out[1] = (unsigned char)(g << 2 | g >> 4);
			out[2] = (unsigned char)(b << 3 | b >> 2);
		}
		return 1;
	}
	return 0;
}

static void be32(unsigned char *p, uint32_t v)
{
	p[0] = (unsigned char)(v >> 24);
	p[1] = (unsigned char)(v >> 16);
	p[2] = (unsigned char)(v >> 8);
	p[3] = (unsigned char)v;
}

/* Finish a chunk whose type and data are already at p + 4; returns its end */
static unsigned char *end_chunk(unsigned char *p, uint32_t len)
{
	be32(p, len);
	be32(p + 8 + len, (uint32_t)crc32(0, p + 4, len + 4));
	return p + 12 + len;
}

static unsigned char *encode_png(const unsigned char *pix, const struct drm_mode_fb_cmd2 *fb,
				 size_t *out_len, char *err, size_t err_len)
{
	size_t stride = (size_t)fb->width * 3, x;
	unsigned char *rows = calloc(2, stride), *line = malloc(stride + 1), *out = NULL, *p;
	unsigned char *cur = rows, *prev = rows ? rows + stride : NULL, *t;
	z_stream z = { 0 };
	uint32_t y;
	uLong bound;
	int zr = Z_OK;

	if (!rows || !line || deflateInit(&z, 1) != Z_OK) {
		snprintf(err, err_len, "out of memory");
		goto out;
	}
	bound = deflateBound(&z, (uLong)((stride + 1) * fb->height));
	out = malloc(bound + 128);
	if (!out) {
		snprintf(err, err_len, "out of memory");
		goto out_z;
	}
	p = out;
	memcpy(p, "\x89PNG\r\n\x1a\n", 8);
	p += 8;
	memcpy(p + 4, "IHDR", 4);
	be32(p + 8, fb->width);
	be32(p + 12, fb->height);
	memcpy(p + 16, "\x08\x02\0\0\0", 5);   /* 8 bits, RGB */
	p = end_chunk(p, 13);

	memcpy(p + 4, "IDAT", 4);
	z.next_out = p + 8;
	z.avail_out = (uInt)bound;
	for (y = 0; y < fb->height; y++) {
		if (!row_rgb(fb->pixel_format, pix + fb->offsets[0] + (size_t)y * fb->pitches[0],
			     cur, fb->width)) {
			snprintf(err, err_len, "unknown pixel format %.4s", (const char *)&fb->pixel_format);
			free(out);
			out = NULL;
			goto out_z;
		}
		line[0] = 2;   /* filter "up": the difference to the row above */
		for (x = 0; x < stride; x++)
			line[x + 1] = (unsigned char)(cur[x] - prev[x]);
		t = prev;
		prev = cur;
		cur = t;
		z.next_in = line;
		z.avail_in = (uInt)(stride + 1);
		zr = deflate(&z, y + 1 == fb->height ? Z_FINISH : Z_NO_FLUSH);
	}
	if (zr != Z_STREAM_END) {
		snprintf(err, err_len, "couldn't compress the picture");
		free(out);
		out = NULL;
		goto out_z;
	}
	p = end_chunk(p, (uint32_t)z.total_out);
	memcpy(p + 4, "IEND", 4);
	p = end_chunk(p, 0);
	*out_len = (size_t)(p - out);
out_z:
	deflateEnd(&z);
out:
	free(rows);
	free(line);
	return out;
}

/* The display's /dev/dri/cardN: the one with a plane that is showing something
 * (the GPU has a card node too, without planes) */
static int open_display(uint32_t *plane)
{
	DIR *d = opendir("/dev/dri");
	struct dirent *e;
	int found = -1;
	while (d && found < 0 && (e = readdir(d))) {
		char path[300];
		int fd;
		if (strncmp(e->d_name, "card", 4) != 0)
			continue;
		snprintf(path, sizeof(path), "/dev/dri/%s", e->d_name);
		fd = open(path, O_RDWR | O_CLOEXEC);
		if (fd < 0)
			continue;
		/* The first to open a card becomes its master; if the game isn't
		 * running that would be us, and its start would then fail */
		ioctl(fd, DRM_IOCTL_DROP_MASTER, 0);
		*plane = find_plane(fd);
		if (*plane)
			found = fd;
		else
			close(fd);
	}
	if (d)
		closedir(d);
	return found;
}

unsigned char *shot_png(size_t *len, char *err, size_t err_len)
{
	struct drm_mode_fb_cmd2 fb;
	unsigned char *pix = NULL, *png = NULL;
	size_t pix_len = 0;
	uint32_t plane = 0, before, now;
	int fd = open_display(&plane), i, ms, ok = 0;

	if (fd < 0) {
		snprintf(err, err_len, "nothing on the screen");
		return NULL;
	}
	for (i = 0; i < TRIES; i++) {
		before = now = plane_fb(fd, plane);
		for (ms = 0; ms < FLIP_WAIT_MS && now == before; ms++) {
			usleep(1000);
			now = plane_fb(fd, plane);
		}
		if (!now || copy_fb(fd, now, &pix, &pix_len, &fb, err, err_len) != 0) {
			/* the game may have just quit or freed that buffer: look again */
			if (!now)
				snprintf(err, err_len, "nothing on the screen");
			ok = 0;
			continue;
		}
		ok = 1;
		if (plane_fb(fd, plane) == now)
			break;
	}
	close(fd);
	if (ok)
		png = encode_png(pix, &fb, len, err, err_len);
	free(pix);
	return png;
}
