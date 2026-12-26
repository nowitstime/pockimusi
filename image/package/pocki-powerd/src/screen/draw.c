/* draw.c: the picture, drawn by the CPU without LÖVE or the GPU.
 *
 * Draw calls are only written down (Cmd). When the frame is done (pg_present)
 * every 64x32 tile gets a hash of the calls that touch it, and only tiles
 * whose hash differs from the last frame's are drawn again. A still screen
 * costs the hashing and nothing else.
 *
 * Shapes are filled by exact area coverage (the accumulation method of
 * font-rs / stb_truetype 2): "edge" adds each edge's signed area to a row of
 * floats, "resolve" sums along the row and blends. Curves are cut into the
 * same number of segments as LÖVE 11.5 uses, and lines are joined the same
 * way, so the shapes land where LÖVE puts them. Text uses FreeType with
 * LÖVE's hinting mode. Colours are premultiplied ARGB in memory. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include "pockiscreen.h"
#define TW TILE_W
#define TH TILE_H
#define MAXTILES 1024
#define NSURF 64
#define NFONT 64
#define NGLYPH 0x3000
typedef struct {
	uint8_t type, op;
	int16_t cx0, cy0, cx1, cy1;
	int16_t bx0, by0, bx1, by1;
	float r, g, b, a;
	uint32_t off, n;
	int32_t ref;
	float x, y;
} Cmd;
enum { PATH, GLYPHS, SURF, RECT };
/* A picture and the calls waiting to be drawn on it. S[0] is the screen. */
typedef struct {
	int w, h;
	uint32_t *px;
	Cmd *c;
	int nc, cc;
	uint8_t *ar;
	uint32_t na, ca;
	uint64_t *prev;
	uint32_t ver;
	int used, dead;
} Surf;
static Surf S[NSURF];
static int cur;
static int stats_tiles;
static float col[4] = {1, 1, 1, 1};
static float ox, oy, sx = 1, sy = 1;
static int clip[4], hasclip;
static float lw = 1;
static int bevel;

static void *must(void *p)
{
	if (!p) {
		fprintf(stderr, "[screen] out of memory\n");
		abort();
	}
	return p;
}

/* n bytes that live until the surface is next drawn (points, glyph lists).
 * The memory can move: take the pointer again after another call. */
static void *arena(Surf *s, uint32_t n, uint32_t *off)
{
	n = (n + 7) & ~7u;
	if (s->na + n > s->ca) {
		s->ca = (s->ca + n) * 2;
		s->ar = must(realloc(s->ar, s->ca));
	}
	*off = s->na;
	s->na += n;
	return s->ar + *off;
}

/* Write down one call that covers x0,y0..x1,y1. Null if nothing would show. */
static Cmd *cmd(int type, float x0, float y0, float x1, float y1)
{
	Surf *s = &S[cur];
	int c0 = 0, c1 = 0, c2 = s->w, c3 = s->h;
	if (hasclip) {
		if (clip[0] > c0)
			c0 = clip[0];
		if (clip[1] > c1)
			c1 = clip[1];
		if (clip[0] + clip[2] < c2)
			c2 = clip[0] + clip[2];
		if (clip[1] + clip[3] < c3)
			c3 = clip[1] + clip[3];
	}
	int a = x0 < c0 ? c0 : (x0 > c2 ? c2 : (int)floorf(x0)),
	    b = y0 < c1 ? c1 : (y0 > c3 ? c3 : (int)floorf(y0)),
	    c = x1 > c2 ? c2 : (x1 < c0 ? c0 : (int)ceilf(x1)),
	    d = y1 > c3 ? c3 : (y1 < c1 ? c1 : (int)ceilf(y1));
	if (!(x0 <= x1 && y0 <= y1))
		return 0; /* not a number */
	if (s->nc >= 0xffff)
		return 0; /* the tile lists hold 16-bit call numbers */
	if (a >= c || b >= d || (col[3] <= 0 && type != SURF))
		return 0;
	if (s->nc == s->cc) {
		s->cc = s->cc * 2 + 256;
		s->c = must(realloc(s->c, s->cc * sizeof(Cmd)));
	}
	Cmd *k = &s->c[s->nc++];
	memset(k, 0, sizeof *k);
	k->type = type;
	k->cx0 = c0;
	k->cy0 = c1;
	k->cx1 = c2;
	k->cy1 = c3;
	k->bx0 = a;
	k->by0 = b;
	k->bx1 = c;
	k->by1 = d;
	k->r = col[0];
	k->g = col[1];
	k->b = col[2];
	k->a = col[3];
	return k;
}

/* ---- raster (one tile at a time, in tile coordinates) ---- */
static float acc[TH][TW + 2];
static uint64_t mask[TH];
static inline void put(int y, int i, float v)
{
	if (i < TW) {
		acc[y][i] += v;
		mask[y] |= 1ull << i;
	}
}

static void edge(float x0, float y0, float x1, float y1)
{
	if (y0 == y1)
		return;
	float dir = 1;
	if (y0 > y1) {
		float t = x0;
		x0 = x1;
		x1 = t;
		t = y0;
		y0 = y1;
		y1 = t;
		dir = -1;
	}
	if (y1 <= 0 || y0 >= TH)
		return;
	float m = (x1 - x0) / (y1 - y0);
	if (y0 < 0) {
		x0 -= y0 * m;
		y0 = 0;
	}
	if (y1 > TH) {
		x1 = x0 + (TH - y0) * m;
		y1 = TH;
	}
	if (x0 >= TW && x1 >= TW)
		return;
	if (x0 <= 0 && x1 <= 0) {
		x0 = x1 = 0;
		m = 0;
	} else if ((x0 < 0) != (x1 < 0) && (x0 < 0 || x1 < 0)) {
		float yc = y0 - x0 / m;
		if (yc > y0 && yc < y1) {
			if (x0 < 0) {
				if (dir > 0)
					edge(0, y0, 0, yc);
				else
					edge(0, yc, 0, y0);
				x0 = 0;
				y0 = yc;
			} else {
				if (dir > 0)
					edge(0, yc, 0, y1);
				else
					edge(0, y1, 0, yc);
				x1 = 0;
				y1 = yc;
			}
		}
		if (x0 < 0)
			x0 = 0;
		if (x1 < 0)
			x1 = 0;
	}
	if (y1 <= y0)
		return;
	int iy = (int)y0;
	float x = x0;
	for (; iy < TH && iy < y1; iy++) {
		float t = y0 > iy ? y0 : iy, b = y1 < iy + 1 ? y1 : iy + 1, dy = b - t;
		if (dy <= 0)
			continue;
		float xn = x + m * dy, d = dy * dir;
		float a = x < xn ? x : xn, c = x < xn ? xn : x;
		x = xn;
		if (a < 0)
			a = 0;
		if (c < 0)
			c = 0;
		if (a >= TW)
			continue;
		int i0 = (int)a, i1 = (int)ceilf(c);
		if (i1 <= i0 + 1) {
			float xm = .5f * (a + c) - i0;
			put(iy, i0, d * (1 - xm));
			put(iy, i0 + 1, d * xm);
		} else {
			float s = 1 / (c - a), f0 = a - i0, a0 = .5f * s * (1 - f0) * (1 - f0),
			      f1 = c - i1 + 1, am = .5f * s * f1 * f1;
			put(iy, i0, d * a0);
			if (i1 == i0 + 2)
				put(iy, i0 + 1, d * (1 - a0 - am));
			else {
				float a1 = s * (1.5f - f0);
				put(iy, i0 + 1, d * (a1 - a0));
				for (int i = i0 + 2; i < i1 - 1; i++)
					put(iy, i, d * s);
				float a2 = a1 + (i1 - i0 - 3) * s;
				put(iy, i1 - 1, d * (1 - a2 - am));
			}
			put(iy, i1, d * am);
		}
	}
}
static inline uint32_t over(uint32_t d, uint32_t s, uint32_t ia)
{
	uint32_t rb = (d & 0xff00ff) * ia + 0x800080,
		 ag = ((d >> 8) & 0xff00ff) * ia + 0x800080;
	rb = ((rb + ((rb >> 8) & 0xff00ff)) >> 8) & 0xff00ff;
	ag = (ag + ((ag >> 8) & 0xff00ff)) & 0xff00ff00;
	return s + (rb | ag);
}
static inline uint32_t pre(const Cmd *k, float cov)
{
	float a = k->a * cov * 255;
	int A = (int)(a + .5f), R = (int)(k->r * a + .5f), G = (int)(k->g * a + .5f),
	    B = (int)(k->b * a + .5f);
	return (uint32_t)A << 24 | (uint32_t)R << 16 | (uint32_t)G << 8 | B;
}
static void span(uint32_t *restrict p, int n, uint32_t s)
{
	uint32_t a = s >> 24;
	if (a == 255) {
		for (int i = 0; i < n; i++)
			p[i] = s;
		return;
	}
	if (!a)
		return;
	a = 255 - a;
	for (int i = 0; i < n; i++)
		p[i] = over(p[i], s, a);
}
static void resolve(const Cmd *k, uint32_t *px, int stride, int x0, int y0, int x1, int y1,
		    uint32_t full)
{
	for (int y = 0; y < TH; y++) {
		uint64_t m = mask[y];
		if (!m)
			continue;
		mask[y] = 0;
		uint32_t *p = px + y * stride;
		float *a = acc[y];
		int in = y >= y0 && y < y1;
		float c = 0;
		int pos = 0;
		while (m) {
			int b = __builtin_ctzll(m);
			m &= m - 1;
			if (in && b > pos) {
				float v = fabsf(c);
				if (v > .004f) {
					int s = pos < x0 ? x0 : pos, e = b > x1 ? x1 : b;
					if (e > s)
						span(p + s, e - s,
						     v > .996f ? full : pre(k, v));
				}
			}
			c += a[b];
			a[b] = 0;
			if (in && b >= x0 && b < x1) {
				float v = fabsf(c);
				if (v > .004f) {
					if (v > .996f) {
						if (full >> 24 == 255)
							p[b] = full;
						else
							p[b] = over(p[b], full,
								    255 - (full >> 24));
					} else {
						uint32_t s = pre(k, v);
						p[b] = over(p[b], s, 255 - (s >> 24));
					}
				}
			}
			pos = b + 1;
		}
		if (in && pos < x1) {
			float v = fabsf(c);
			if (v > .004f) {
				int s = pos < x0 ? x0 : pos;
				if (x1 > s)
					span(p + s, x1 - s, v > .996f ? full : pre(k, v));
			}
		}
	}
}
/* ---- fonts ---- */
typedef struct {
	int adv, w, h, l, t;
	uint8_t *bm;
	int ok;
} Gl;
typedef struct {
	FT_Face f;
	int asc, desc, height;
	Gl g[NGLYPH];
	int kern;
	int8_t (*kt)[128];
} Font;
static FT_Library ft;
static Font *F[NFONT];
static int nf;
API int pg_font(const char *path, int size)
{
	if (nf >= NFONT || size < 1 || (!ft && FT_Init_FreeType(&ft)))
		return -1;
	Font *f = must(calloc(1, sizeof *f));
	if (FT_New_Face(ft, path, 0, &f->f)) {
		free(f);
		return -1;
	}
	FT_Set_Pixel_Sizes(f->f, size, size);
	FT_Size_Metrics m = f->f->size->metrics;
	f->asc = m.ascender >> 6;
	f->desc = m.descender >> 6;
	f->height = m.height >> 6;
	f->kern = FT_HAS_KERNING(f->f);
	if (f->kern) {
		f->kt = must(malloc(128 * 128));
		memset(f->kt, 127, 128 * 128);
	}
	F[nf] = f;
	return nf++;
}
static Gl *glyph(Font *f, uint32_t c)
{
	if (c >= NGLYPH)
		c = '?';
	Gl *g = &f->g[c];
	if (g->ok)
		return g;
	g->ok = 1;
	if (FT_Load_Char(f->f, c, FT_LOAD_DEFAULT | FT_LOAD_TARGET_NORMAL | FT_LOAD_RENDER) ||
	    f->f->glyph->bitmap.pixel_mode != FT_PIXEL_MODE_GRAY)
		return g; /* nothing to draw, no width */
	FT_GlyphSlot s = f->f->glyph;
	g->adv = (int)(s->advance.x >> 6);
	g->w = s->bitmap.width;
	g->h = s->bitmap.rows;
	g->l = s->bitmap_left;
	g->t = s->bitmap_top;
	g->bm = must(malloc(g->w * g->h + 1));
	for (int y = 0; y < g->h; y++)
		memcpy(g->bm + y * g->w, s->bitmap.buffer + y * s->bitmap.pitch, g->w);
	return g;
}
static int kern(Font *f, uint32_t a, uint32_t b)
{
	if (!f->kern || !a || a > 127 || b > 127)
		return 0;
	int8_t *k = &f->kt[a][b];
	if (*k == 127) {
		FT_Vector v = {0};
		FT_Get_Kerning(f->f, FT_Get_Char_Index(f->f, a), FT_Get_Char_Index(f->f, b),
			       FT_KERNING_DEFAULT, &v);
		*k = v.x >> 6;
	}
	return *k;
}
static uint32_t u8(const uint8_t **p, const uint8_t *e)
{
	uint32_t c = *(*p)++;
	if (c < 0x80)
		return c;
	int n = c >= 0xf0 ? 3 : c >= 0xe0 ? 2 : 1;
	c &= 0x3f >> n;
	while (n-- && *p < e)
		c = c << 6 | (*(*p)++ & 0x3f);
	return c;
}
API int pg_width(int fi, const char *s, int n)
{
	Font *f = F[fi];
	const uint8_t *p = (void *)s, *e = p + n;
	int w = 0, mx = 0;
	uint32_t pv = 0;
	while (p < e) {
		uint32_t c = u8(&p, e);
		if (c == '\n') {
			if (w > mx)
				mx = w;
			w = 0;
			pv = 0;
			continue;
		}
		w += glyph(f, c)->adv + kern(f, pv, c);
		pv = c;
	}
	return w > mx ? w : mx;
}
API int pg_metric(int fi, int k)
{
	Font *f = F[fi];
	return k == 0 ? f->height : k == 1 ? f->asc : k == 2 ? f->desc : glyph(f, 'H')->t;
}
typedef struct {
	int16_t x, y;
	uint16_t c;
} GP;
API void pg_print(int fi, const char *s, int n, float x, float y)
{
	Font *f = F[fi];
	const uint8_t *p = (void *)s, *e = p + n;
	Surf *t = &S[cur];
	uint32_t off;
	int m = 0;
	float X = ox + x * sx, Y = oy + y * sy;
	if (n <= 0 || !(fabsf(X) < 16000 && fabsf(Y) < 16000))
		return;
	GP *g = arena(t, n * sizeof(GP), &off);
	int px = (int)floorf(X + .5f), py = (int)floorf(Y + .5f) + f->asc, x0 = px;
	uint32_t pv = 0;
	int bx0 = 9999, by0 = 9999, bx1 = -9999, by1 = -9999;
	while (p < e) {
		uint32_t c = u8(&p, e);
		if (c == '\n') {
			py += f->height;
			px = x0;
			pv = 0;
			continue;
		}
		Gl *q = glyph(f, c);
		px += kern(f, pv, c);
		if (q->w && px < 16000 && py < 16000) {
			int a = px + q->l, b = py - q->t;
			g[m++] = (GP){a, b, c >= NGLYPH ? '?' : c};
			if (a < bx0)
				bx0 = a;
			if (b < by0)
				by0 = b;
			if (a + q->w > bx1)
				bx1 = a + q->w;
			if (b + q->h > by1)
				by1 = b + q->h;
		}
		px += q->adv;
		pv = c;
	}
	if (!m)
		return;
	Cmd *k = cmd(GLYPHS, bx0, by0, bx1, by1);
	if (k) {
		k->off = off;
		k->n = m;
		k->ref = fi;
	}
}
/* ---- shapes ---- */
#define MAXP 1024                  /* PG_MAXPOINTS + room to close a shape */
static float P[(MAXP + 8) * 2]; /* the shape being built; pg_buf */

static void path(const float *p, int n, const float *q, int nq)
{ /* one closed outline, or two (a ring) */
	float x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
	for (int i = 0; i < n; i++) {
		float x = p[2 * i], y = p[2 * i + 1];
		if (x < x0)
			x0 = x;
		if (x > x1)
			x1 = x;
		if (y < y0)
			y0 = y;
		if (y > y1)
			y1 = y;
	}
	for (int i = 0; i < nq; i++) {
		float x = q[2 * i], y = q[2 * i + 1];
		if (x < x0)
			x0 = x;
		if (x > x1)
			x1 = x;
		if (y < y0)
			y0 = y;
		if (y > y1)
			y1 = y;
	}
	Cmd *k = cmd(PATH, x0, y0, x1, y1);
	if (!k)
		return;
	Surf *t = &S[cur];
	uint32_t off;
	float *d = arena(t, (n + nq) * 8, &off);
	memcpy(d, p, n * 8);
	if (nq)
		memcpy(d + 2 * n, q, nq * 8);
	k = &t->c[t->nc - 1];
	k->off = off;
	k->n = n;
	k->ref = nq;
}

/* A line of width lw along c (layout units); closed when it ends where it starts */
static void stroke(const float *c, int n)
{
	static float L[(MAXP + 8) * 8], R[(MAXP + 8) * 4]; /* 2 points a corner, R onto L */
	int nl = 0, nr = 0;
	float hw = lw * .5f;
	if (n < 2)
		return;
	int loop = c[0] == c[2 * n - 2] && c[1] == c[2 * n - 1];
	float sgx, sgy;
	if (!loop) {
		sgx = c[2] - c[0];
		sgy = c[3] - c[1];
	} else {
		sgx = c[0] - c[2 * n - 4];
		sgy = c[1] - c[2 * n - 3];
	}
	float sl = sqrtf(sgx * sgx + sgy * sgy);
	if (sl == 0)
		sl = 1;
	float nx = -sgy * hw / sl, ny = sgx * hw / sl;
	int last = loop ? n - 1 : n;
	for (int i = 0; i < last; i++) {
		float ax = c[2 * i], ay = c[2 * i + 1], bx, by;
		if (i + 1 < n) {
			bx = c[2 * i + 2];
			by = c[2 * i + 3];
		} else {
			bx = ax + sgx;
			by = ay + sgy;
		}
		float tx = bx - ax, ty = by - ay, tl = sqrtf(tx * tx + ty * ty);
		if (tl == 0)
			continue;
		float mx = -ty * hw / tl, my = tx * hw / tl, det = sgx * ty - sgy * tx;
#define PL(x, y) (L[2 * nl] = ox + (x) * sx, L[2 * nl + 1] = oy + (y) * sy, nl++)
#define PR(x, y) (R[2 * nr] = ox + (x) * sx, R[2 * nr + 1] = oy + (y) * sy, nr++)
		if (fabsf(det) / (sl * tl) < .05f) {
			PL(ax + nx, ay + ny);
			PR(ax - nx, ay - ny);
			if (sgx * tx + sgy * ty < 0) {
				PL(ax - nx, ay - ny);
				PR(ax + nx, ay + ny);
			}
		} else {
			float la = ((mx - nx) * ty - (my - ny) * tx) / det, dx = nx + sgx * la,
			      dy = ny + sgy * la;
			if (!bevel) {
				PL(ax + dx, ay + dy);
				PR(ax - dx, ay - dy);
			} else if (det > 0) {
				PL(ax + dx, ay + dy);
				PR(ax - nx, ay - ny);
				PR(ax - mx, ay - my);
			} else {
				PL(ax + nx, ay + ny);
				PL(ax + mx, ay + my);
				PR(ax - dx, ay - dy);
			}
		}
		sgx = tx;
		sgy = ty;
		sl = tl;
		nx = mx;
		ny = my;
	}
	if (nl < 2)
		return;
	if (loop) {
		for (int i = 0; i < nr / 2; i++) {
			float a = R[2 * i], b = R[2 * i + 1];
			R[2 * i] = R[2 * (nr - 1 - i)];
			R[2 * i + 1] = R[2 * (nr - 1 - i) + 1];
			R[2 * (nr - 1 - i)] = a;
			R[2 * (nr - 1 - i) + 1] = b;
		}
		path(L, nl, R, nr);
	} else {
		for (int i = nr - 1; i >= 0; i--) {
			L[2 * nl] = R[2 * i];
			L[2 * nl + 1] = R[2 * i + 1];
			nl++;
		}
		path(L, nl, 0, 0);
	}
}
static void fill(float *c, int n)
{
	for (int i = 0; i < n; i++) {
		c[2 * i] = ox + c[2 * i] * sx;
		c[2 * i + 1] = oy + c[2 * i + 1] * sy;
	}
	path(c, n, 0, 0);
}
API void pg_rect(int line, float x, float y, float w, float h, float rx, float ry)
{
	int n = 0;
	if (rx <= 0 || ry <= 0) {
		if (!line) {
			float a = ox + x * sx, b = oy + y * sy, c = a + w * sx, d = b + h * sy;
			if (a > c) {
				float t = a;
				a = c;
				c = t;
			}
			if (b > d) {
				float t = b;
				b = d;
				d = t;
			}
			if (a == floorf(a) && b == floorf(b) && c == floorf(c) &&
			    d == floorf(d)) {
				cmd(RECT, a, b, c, d);
				return;
			}
		}
		float p[] = {x, y, x, y + h, x + w, y + h, x + w, y, x, y};
		memcpy(P, p, sizeof p);
		if (line)
			stroke(P, 5);
		else
			fill(P, 4);
		return;
	}
	float mrx = fminf(rx, fabsf(w / 2)), mry = fminf(ry, fabsf(h / 2));
	int pts = (int)sqrtf((mrx + mry) * .5f * 20 * sx);
	if (pts < 8)
		pts = 8;
	if (w >= .02f)
		rx = fminf(rx, w / 2 - .01f);
	if (h >= .02f)
		ry = fminf(ry, h / 2 - .01f);
	pts /= 4;
	if (pts < 1)
		pts = 1;
	static float cs[64][64][2];
	static uint8_t have[64];
	if (pts > 60)
		pts = 60;
	int m = pts + 2;
	if (!have[pts]) {
		have[pts] = 1;
		for (int i = 0; i < m; i++) {
			float f = 1.57079633f * i / (pts + 1);
			cs[pts][i][0] = cosf(f);
			cs[pts][i][1] = sinf(f);
		}
	}
	for (int i = 0; i < m; i++) {
		P[2 * n] = x + rx * (1 - cs[pts][i][0]);
		P[2 * n + 1] = y + ry * (1 - cs[pts][i][1]);
		n++;
	}
	for (int i = 0; i < m; i++) {
		P[2 * n] = x + w - rx * (1 - cs[pts][m - 1 - i][0]);
		P[2 * n + 1] = y + ry * (1 - cs[pts][m - 1 - i][1]);
		n++;
	}
	for (int i = 0; i < m; i++) {
		P[2 * n] = x + w - rx * (1 - cs[pts][i][0]);
		P[2 * n + 1] = y + h - ry * (1 - cs[pts][i][1]);
		n++;
	}
	for (int i = 0; i < m; i++) {
		P[2 * n] = x + rx * (1 - cs[pts][m - 1 - i][0]);
		P[2 * n + 1] = y + h - ry * (1 - cs[pts][m - 1 - i][1]);
		n++;
	}
	if (line) {
		P[2 * n] = P[0];
		P[2 * n + 1] = P[1];
		stroke(P, n + 1);
	} else
		fill(P, n);
}
API void pg_ellipse(int line, float x, float y, float a, float b, int seg)
{
	static float *T[513];
	if (seg <= 0) {
		seg = (int)sqrtf((a + b) * .5f * 20 * sx);
		if (seg < 8)
			seg = 8;
	}
	if (seg > 512)
		seg = 512;
	if (!T[seg]) {
		T[seg] = must(malloc(seg * 8));
		for (int i = 0; i < seg; i++) {
			T[seg][2 * i] = cosf(6.2831853f * i / seg);
			T[seg][2 * i + 1] = sinf(6.2831853f * i / seg);
		}
	}
	float *t = T[seg];
	for (int i = 0; i < seg; i++) {
		P[2 * i] = x + a * t[2 * i];
		P[2 * i + 1] = y + b * t[2 * i + 1];
	}
	if (line) {
		P[2 * seg] = P[0];
		P[2 * seg + 1] = P[1];
		stroke(P, seg + 1);
	} else
		fill(P, seg);
}
API void pg_arc(int line, int mode, float x, float y, float r, float a1, float a2, int seg)
{
	float an = fabsf(a1 - a2);
	if (an >= 6.2831853f) {
		pg_ellipse(line, x, y, r, r, seg);
		return;
	}
	if (seg <= 0) {
		float p = (int)sqrtf(r * 20 * sx);
		if (p < 8)
			p = 8;
		seg = (int)(p * an / 6.2831853f + .5f);
	}
	if (seg > 512)
		seg = 512;
	if (seg <= 0 || a1 == a2)
		return;
	int n = 0;
	if (mode == 0) {
		P[0] = x;
		P[1] = y;
		n = 1;
	}
	for (int i = 0; i <= seg; i++, n++) {
		float f = a1 + (a2 - a1) * i / seg;
		P[2 * n] = x + r * cosf(f);
		P[2 * n + 1] = y + r * sinf(f);
	}
	if (line) {
		if (mode != 2) {
			P[2 * n] = P[0];
			P[2 * n + 1] = P[1];
			n++;
		}
		stroke(P, n);
	} else
		fill(P, n);
}
API float *pg_buf(void)
{
	return P;
}
API void pg_poly(int line, int n)
{
	if (n > MAXP)
		n = MAXP;
	if (line) {
		P[2 * n] = P[0];
		P[2 * n + 1] = P[1];
		stroke(P, n + 1);
	} else
		fill(P, n);
}
API void pg_line(int n)
{
	stroke(P, n > MAXP ? MAXP : n);
}
API void pg_seg(float a, float b, float c, float d)
{
	P[0] = a;
	P[1] = b;
	P[2] = c;
	P[3] = d;
	stroke(P, 2);
}
API void pg_quad(int line, int n, float a, float b, float c, float d, float e, float f, float g,
		 float h)
{
	float p[] = {a, b, c, d, e, f, g, h};
	memcpy(P, p, sizeof p);
	pg_poly(line, n);
}
static float unit(float v)
{
	return v > 0 ? (v < 1 ? v : 1) : 0;
}
API void pg_color(float r, float g, float b, float a)
{
	col[0] = unit(r);
	col[1] = unit(g);
	col[2] = unit(b);
	col[3] = unit(a);
}
API void pg_xf(float a, float b, float c, float d)
{
	ox = a;
	oy = b;
	sx = c;
	sy = d;
}
API void pg_lw(float w)
{
	lw = w;
}
API void pg_join(int b)
{
	bevel = b;
}
API void pg_clip(int on, int x, int y, int w, int h)
{
	hasclip = on;
	clip[0] = x;
	clip[1] = y;
	clip[2] = w;
	clip[3] = h;
}

/* ---- surfaces ---- */
static int fits(int w, int h)
{
	return (long)((w + TW - 1) / TW) * ((h + TH - 1) / TH) <= MAXTILES;
}
API int pg_surf(int w, int h)
{
	if (w < 1 || h < 1 || !fits(w, h))
		return -1;
	for (int i = 1; i < NSURF; i++)
		if (!S[i].used) {
			Surf *s = &S[i];
			s->used = 1;
			s->w = w;
			s->h = h;
			s->px = must(calloc(w * h, 4));
			s->nc = 0;
			s->na = 0;
			s->ver++;
			return i;
		}
	return -1;
}
/* Freed once the frame is drawn: calls written down earlier may still use it */
API void pg_free(int i)
{
	if (i < 1 || i >= NSURF || !S[i].used)
		return;
	S[i].dead = 1;
}

static void bury(void)
{
	for (int i = 1; i < NSURF; i++)
		if (S[i].dead && i != cur) {
			free(S[i].px);
			S[i].px = 0;
			S[i].used = S[i].dead = 0;
		}
}

/* Set up the screen picture; 0 if it is too big for the tile tables */
API int pg_init(int w, int h)
{
	if (w < 1 || h < 1 || !fits(w, h))
		return 0;
	Surf *s = &S[0];
	s->used = 1;
	s->w = w;
	s->h = h;
	s->px = must(calloc(w * h, 4));
	s->prev = must(calloc(MAXTILES, 8));
	return 1;
}
API const uint32_t *pg_pixels(int i)
{
	return S[i].px;
}
API int pg_tiles(void)
{
	return stats_tiles;
}
static inline uint64_t load64(const void *p)
{
	uint64_t v;
	memcpy(&v, p, 8);
	return v;
}
static inline uint64_t mix(uint64_t h, uint64_t v)
{
	h = (h ^ v) * 0x9E3779B97F4A7C15ull;
	return h ^ (h >> 29);
}

static void tile(Surf *s, int tx, int ty, const uint16_t *l, int n)
{
	int X = tx * TW, Y = ty * TH;
	uint32_t *px = s->px + Y * s->w + X;
	int x1 = X + TW > s->w ? s->w : X + TW, y1 = Y + TH > s->h ? s->h : Y + TH;
	int st = 0;
	for (int i = n - 1; i >= 0; i--) {
		Cmd *k = &s->c[l[i]];
		if (k->type == RECT && k->a >= 1 && k->bx0 <= X && k->by0 <= Y &&
		    k->bx1 >= x1 && k->by1 >= y1) {
			st = i;
			break;
		}
	}
	for (int i = st; i < n; i++) {
		Cmd *k = &s->c[l[i]];
		int ax = (k->bx0 > X ? k->bx0 : X) - X, ay = (k->by0 > Y ? k->by0 : Y) - Y,
		    bx = (k->bx1 < x1 ? k->bx1 : x1) - X, by = (k->by1 < y1 ? k->by1 : y1) - Y;
		if (ax >= bx || ay >= by)
			continue;
		uint32_t full = pre(k, 1);
		if (k->type == RECT) {
			if (k->op) {
				for (int y = ay; y < by; y++)
					for (int x = ax; x < bx; x++)
						px[y * s->w + x] = full;
			} else
				for (int y = ay; y < by; y++)
					span(px + y * s->w + ax, bx - ax, full);
		} else if (k->type == PATH) {
			const float *p = (void *)(s->ar + k->off);
			for (int c = 0; c < 2; c++) {
				int m = c ? k->ref : (int)k->n;
				if (m < 2)
					continue;
				float qx = p[2 * m - 2] - X, qy = p[2 * m - 1] - Y;
				for (int j = 0; j < m; j++) {
					float a = p[2 * j] - X, b = p[2 * j + 1] - Y;
					edge(qx, qy, a, b);
					qx = a;
					qy = b;
				}
				p += 2 * m;
			}
			resolve(k, px, s->w, ax, ay, bx, by, full);
		} else if (k->type == GLYPHS) {
			GP *g = (void *)(s->ar + k->off);
			Font *f = F[k->ref];
			uint32_t A = full >> 24;
			for (uint32_t j = 0; j < k->n; j++) {
				Gl *q = &f->g[g[j].c];
				int gx = g[j].x - X, gy = g[j].y - Y;
				int u0 = gx < ax ? ax : gx,
				    u1 = gx + q->w > bx ? bx : gx + q->w,
				    v0 = gy < ay ? ay : gy,
				    v1 = gy + q->h > by ? by : gy + q->h;
				for (int y = v0; y < v1; y++) {
					uint8_t *b = q->bm + (y - gy) * q->w - gx;
					uint32_t *d = px + y * s->w;
					for (int x = u0; x < u1; x++) {
						uint32_t c = b[x];
						if (!c)
							continue;
						if (c == 255) {
							d[x] = A == 255
								   ? full
								   : over(d[x], full, 255 - A);
							continue;
						}
						uint32_t t = over(full, 0, c);
						d[x] = over(d[x], t, 255 - (t >> 24));
					}
				}
			}
		} else {
			Surf *q = &S[k->ref];
			int gx = (int)k->x - X, gy = (int)k->y - Y;
			uint32_t al = (uint32_t)(k->a * 255 + .5f);
			for (int y = ay; y < by; y++) {
				uint32_t *restrict d = px + y * s->w;
				const uint32_t *restrict b = q->px + (y - gy) * q->w - gx;
				if (al == 255) {
					for (int x = ax; x < bx; x++) {
						uint32_t v = b[x];
						uint32_t a = 255 - (v >> 24);
						d[x] = over(d[x], v, a);
					}
				} else
					for (int x = ax; x < bx; x++) {
						uint32_t v = over(b[x], 0, al);
						d[x] = over(d[x], v, 255 - (v >> 24));
					}
			}
		}
	}
}

/* Draw what is waiting on a surface. cached (the screen): only tiles whose
 * calls differ from last time, noting them in changed[]. */
static uint8_t changed[MAXTILES];
static void flush(Surf *s, int cached)
{
	static uint16_t *ls;
	static int cl;
	int tw = (s->w + TW - 1) / TW, th = (s->h + TH - 1) / TH, nt = tw * th;
	static uint64_t h[MAXTILES];
	static int cnt[MAXTILES + 1], pos[MAXTILES + 1];
	memset(cnt, 0, sizeof(int) * (nt + 1));
	for (int i = 0; i < nt; i++)
		h[i] = 1469598103934665603ull;
	for (int i = 0; i < s->nc; i++) {
		Cmd *k = &s->c[i];
		int a = k->bx0 / TW, b = k->by0 / TH, c = (k->bx1 - 1) / TW,
		    d = (k->by1 - 1) / TH;
		if (cached) {
			uint64_t v = k->type;
			v = mix(v, load64(&k->bx0));
			v = mix(v, load64(&k->r));
			v = mix(v, load64(&k->b));
			if (k->type == SURF)
				v = mix(mix(v, load64(&k->x)),
					(uint64_t)S[k->ref].ver << 8 | k->ref);
			else if (k->type != RECT) {
				v = mix(v, (uint64_t)k->n << 32 | (uint32_t)k->ref);
				int nb = k->type == PATH ? (k->n + k->ref)
							 : (k->n * sizeof(GP) + 7) / 8;
				if (k->type == GLYPHS && k->n * sizeof(GP) % 8) {
					memset(s->ar + k->off + k->n * sizeof(GP), 0,
					       8 - k->n * sizeof(GP) % 8);
				}
				const uint8_t *q = s->ar + k->off;
				for (int j = 0; j < nb; j++)
					v = mix(v, load64(q + 8 * j));
			}
			for (int y = b; y <= d; y++)
				for (int x = a; x <= c; x++)
					h[y * tw + x] = mix(h[y * tw + x], v);
		}
		for (int y = b; y <= d; y++)
			for (int x = a; x <= c; x++)
				cnt[y * tw + x]++;
	}
	int tot = 0;
	for (int i = 0; i < nt; i++) {
		pos[i] = tot;
		tot += cnt[i];
	}
	if (tot > cl) {
		cl = tot * 2;
		ls = must(realloc(ls, cl * sizeof(*ls)));
	}
	for (int i = 0; i < s->nc; i++) {
		Cmd *k = &s->c[i];
		int a = k->bx0 / TW, b = k->by0 / TH, c = (k->bx1 - 1) / TW,
		    d = (k->by1 - 1) / TH;
		for (int y = b; y <= d; y++)
			for (int x = a; x <= c; x++)
				ls[pos[y * tw + x]++] = i;
	}
	stats_tiles = 0;
	for (int i = 0; i < nt; i++) {
		if (!cnt[i] || (cached && h[i] == s->prev[i]))
			continue;
		if (cached) {
			s->prev[i] = h[i];
			changed[i] = 1;
			stats_tiles++;
		}
		tile(s, i % tw, i / tw, ls + pos[i] - cnt[i], cnt[i]);
	}
	if (!cached)
		s->ver++;
	s->nc = 0;
	s->na = 0;
}
API void pg_target(int t)
{
	if (cur != t) {
		if (cur)
			flush(&S[cur], 0);
		cur = t;
	}
}
API void pg_clear(float r, float g, float b, float a)
{
	float o[4];
	memcpy(o, col, 16);
	int hc = hasclip;
	hasclip = 0;
	S[cur].nc = 0;
	S[cur].na = 0;
	col[0] = r;
	col[1] = g;
	col[2] = b;
	col[3] = 1;
	Cmd *k = cmd(RECT, 0, 0, S[cur].w, S[cur].h);
	k->op = 1; /* replace, not blend */
	k->a = a;
	hasclip = hc;
	memcpy(col, o, 16);
}
API void pg_draw(int t, float x, float y)
{
	if (t < 1 || t >= NSURF || !S[t].used || t == cur)
		return;
	if (S[t].nc)
		flush(&S[t], 0);
	float X = floorf(ox + x * sx + .5f), Y = floorf(oy + y * sy + .5f);
	Cmd *k = cmd(SURF, X, Y, X + S[t].w, Y + S[t].h);
	if (k) {
		k->ref = t;
		k->x = X;
		k->y = Y;
	}
}

/* The frame is done: draw it and hand the changed tiles to the screen */
API int pg_present(void)
{
	memset(changed, 0, sizeof(changed));
	flush(&S[0], 1);
	bury();
	return screen_show(S[0].px, S[0].w, S[0].h, changed, stats_tiles);
}
