/* Direct boot: unpack the LZ4 kernel where arm64 wants it and hand over.
 * Runs in place of U-Boot proper, between TF-A and Linux. */
#include <stdint.h>
#include <stddef.h>

typedef uint8_t u8;
typedef uint32_t u32;
typedef uint64_t u64;

void mmu_on(u64 *table);
void mmu_off(void);

static u64 table[512] __attribute__((aligned(4096)));

static u32 rd32(const u8 *p) { return p[0] | p[1] << 8 | p[2] << 16 | (u32)p[3] << 24; }

/* -mstrict-align: safe with unaligned pointers, no libc */
void *memcpy(void *d, const void *s, size_t n)
{
	u8 *a = d; const u8 *b = s;
	while (n--) *a++ = *b++;
	return d;
}

static inline void copy8(u8 *d, const u8 *s)
{
	/* unaligned 8-byte load and store: fine on cached memory */
	u64 t;
	asm volatile("ldr %0, %1" : "=r"(t) : "Q"(*(const u8 (*)[8])s));
	asm volatile("str %1, %0" : "=Q"(*(u8 (*)[8])d) : "r"(t));
}

/* One LZ4 block. Returns the new end of the output, or 0 if it is damaged. */
static u8 *lz4_block(const u8 *s, const u8 *send, u8 *base, u8 *d, u8 *dend)
{
	while (s < send) {
		u32 tok = *s++, len = tok >> 4, off, c;
		const u8 *m;

		if (len == 15)
			do { if (s >= send) return 0; c = *s++; len += c; } while (c == 255);
		if (len > (size_t)(send - s) || len > (size_t)(dend - d))
			return 0;
		if ((size_t)(send - s) >= len + 8 && (size_t)(dend - d) >= len + 8) {
			u8 *e = d + len;
			for (; d < e; d += 8, s += 8) copy8(d, s);
			s -= d - e;
			d = e;
		} else {
			while (len--) *d++ = *s++;
		}
		if (s == send)
			return d;               /* the last sequence is literals only */
		if (send - s < 2)
			return 0;
		off = s[0] | s[1] << 8;
		s += 2;
		if (!off || off > (size_t)(d - base))
			return 0;
		len = tok & 15;
		if (len == 15)
			do { if (s >= send) return 0; c = *s++; len += c; } while (c == 255);
		len += 4;
		if (len > (size_t)(dend - d))
			return 0;
		m = d - off;
		if (off >= 8 && (size_t)(dend - d) >= len + 8) {
			u8 *e = d + len;
			for (; d < e; d += 8, m += 8) copy8(d, m);
			d = e;
		} else {
			while (len--) *d++ = *m++;
		}
	}
	return 0;
}

/* LZ4 frame, as the lz4 tool writes Image.lz4. Returns the size, or 0. */
static size_t lz4_frame(const u8 *s, size_t n, u8 *out, u8 *dend)
{
	const u8 *send = s + n;
	u8 *d = out, flg;

	if (n < 15 || rd32(s) != 0x184d2204)
		return 0;
	flg = s[4];
	s += 7 + (flg & 8 ? 8 : 0) + (flg & 1 ? 4 : 0);
	while (send - s >= 4) {
		u32 sz = rd32(s), raw = sz >> 31;

		s += 4;
		sz &= 0x7fffffff;
		if (!sz)
			return d - out;
		if (sz > (size_t)(send - s))
			return 0;
		if (raw) {
			if (sz > (size_t)(dend - d)) return 0;
			memcpy(d, s, sz);
			d += sz;
		} else {
			d = lz4_block(s, s + sz, out, d, dend);
			if (!d) return 0;
		}
		s += sz + (flg & 16 ? 4 : 0);
	}
	return 0;
}

static void clean(u64 a, u64 e)
{
	for (a &= ~63ul; a < e; a += 64)
		asm volatile("dc civac, %0" : : "r"(a));
	asm volatile("dsb sy");
}

u64 direct_main(u64 base, const u8 *lz4, size_t lz4_size, const u8 *dtb)
{
	u8 *kernel = (u8 *)KERNEL_ADDR;
	size_t size;
	u64 i;

	/* identity map: 1 GB device (registers), then 3 GB of memory */
	table[0] = 0x0 | 0x401 | (1 << 2) | (1ul << 54);
	for (i = 1; i < 4; i++)
		table[i] = i << 30 | 0x701;
	clean((u64)table, (u64)table + sizeof(table));
	mmu_on(table);
	size = lz4_frame(lz4, lz4_size, kernel, (u8 *)base);
	clean(KERNEL_ADDR, KERNEL_ADDR + size);
	/* everything of ours that went through the cache, stack included */
	clean(base, (u64)dtb + 0x10000);
	clean(STACK_TOP - 4096, STACK_TOP);
	mmu_off();
	/* "ARM\x64" in the image header says it unpacked into a kernel */
	if (!size || rd32(kernel + 0x38) != 0x644d5241)
		for (;;) asm volatile("wfi");
	return KERNEL_ADDR;
}
