/* shot.c: what's on the screen right now, as a PNG */
#ifndef POCKI_SHOT_H
#define POCKI_SHOT_H
#include <stddef.h>

/* Returns a malloc'ed PNG and its size, or NULL with a reason in err */
unsigned char *shot_png(size_t *len, char *err, size_t err_len);

#endif
