/*
 * native/src/freestanding_rt.c — Minimal freestanding libc intrinsics
 *
 * Used for the libc-free Android aarch64 shared library (-nostdlib -fPIC) so
 * compiler-emitted struct copy/zero calls never pull in external libc symbols.
 */

#include <stddef.h>
#include <stdint.h>

void *memcpy(void *restrict dst, const void *restrict src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
        uint64_t *dw = (uint64_t *)d;
        const uint64_t *sw = (const uint64_t *)s;
        size_t words = n >> 3;
        for (size_t i = 0; i < words; i++) dw[i] = sw[i];
        d += words << 3;
        s += words << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void *memmove(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (d < s) {
        if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0u) {
            uint64_t *dw = (uint64_t *)d;
            const uint64_t *sw = (const uint64_t *)s;
            size_t words = n >> 3;
            for (size_t i = 0; i < words; i++) dw[i] = sw[i];
            d += words << 3;
            s += words << 3;
            n &= 7u;
        }
        for (size_t i = 0; i < n; i++) d[i] = s[i];
    } else if (d > s) {
        for (size_t i = n; i > 0; i--) d[i - 1] = s[i - 1];
    }
    return dst;
}

void *memset(void *dst, int c, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    uint8_t v = (uint8_t)c;
    while (n > 0 && ((uintptr_t)d & 7u) != 0u) {
        *d++ = v;
        n--;
    }
    if (n >= 8u) {
        uint64_t w = (uint64_t)v * 0x0101010101010101ull;
        uint64_t *dw = (uint64_t *)d;
        size_t words = n >> 3;
        for (size_t i = 0; i < words; i++) dw[i] = w;
        d += words << 3;
        n &= 7u;
    }
    for (size_t i = 0; i < n; i++) d[i] = v;
    return dst;
}
