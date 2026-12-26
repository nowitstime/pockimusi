/* pockiscreen: the screen, the buttons and saving for Pockimusi without LÖVE,
 * SDL or the GPU (a test; pocki-init runs it for conf/screen.txt = direct).
 * host.lua gives the unmodified game the love.* calls it uses, on top of this. */
#ifndef POCKISCREEN_H
#define POCKISCREEN_H
#include <stdint.h>

#define API __attribute__((visibility("default")))

#define TILE_W 64
#define TILE_H 32

/* screen.c. Copy the changed tiles to the hidden buffer, show it at the next
 * refresh and return once it's visible. 0 if the screen is gone. */
int screen_show(const uint32_t *px, int w, int h, const uint8_t *changed, int nchanged);

#endif
