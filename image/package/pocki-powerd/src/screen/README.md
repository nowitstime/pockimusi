# pockiscreen: the game without LÖVE (a test)

`host.lua` runs the unmodified game on plain LuaJIT and gives it the `love.*` calls it uses. `libpockiscreen.so` does the work:

- `draw.c` draws with the CPU. Calls are written down, and only the 64x32 tiles whose calls changed since the last frame are drawn again.
- `screen.c` shows the picture through the kernel (DRM/KMS): two 32-bit buffers, swapped at the refresh.
- `system.c` reads the buttons (evdev), writes saves on a thread, and turns SIGTERM into save-and-quit.

LÖVE, SDL, Mesa and the GPU aren't loaded. Sound was already on its own (libpockidsp).

## Turn it on

Put the word `direct` in `POCKIMUSI/conf/screen.txt`, or tick "Screen without LÖVE" on the web updater's Developer tab, and restart the game. Delete the file to go back. If the game can't be reached, hold Select at power-on for USB drive mode and delete the file there.

`pocki-init` starts LÖVE instead when this can't run (exit 75: no 640x480 display, or `audio_v2=0` / `audio_shim=QUEUEABLE`), and on the next start after an error. `logs/pockimusi.txt` starts with `[screen] drawing straight to the screen` when it is on.

It is separate from `lua_jit=1` in `display.txt`, which compiles the game's Lua under LÖVE or here. This does more in Lua than LÖVE does, so it gains more from that switch.

## Limits

- 640x480 only, and only the built-in buttons (no USB pads).
- `love.graphics` as far as the game uses it: no rotation, shaders, images, blend modes or scaled text.
- The panel cache is off; the tiles do its job.
- Small differences from LÖVE's picture: edges have more shades, because coverage is exact where the GPU takes 2 samples.

## Why in this package

CI rebuilds pocki-powerd on every run, while a new package would rebuild the whole base (hours). If this stays, it should get its own.

`Vera.ttf` is Bitstream Vera Sans, the font LÖVE has built in. Its licence is in the file's own name table and allows redistribution. Checked by `tests/test_pockiscreen.py`.
