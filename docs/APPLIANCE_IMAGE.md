# Pockimusi appliance image — Working Plan

Part of [FUTURE_PLANS.md](FUTURE_PLANS.md) §10 (Hardware). 🚧 **Started 2026-12-09.** Order agreed with the user: **Track B (mainline) first**, Track A (vendor kernel) only as a fallback if mainline graphics or display won't work. Images are built in CI. Tree and usage notes: [image/README.md](../image/README.md).

**Current plan** (updated 2026-12-10 after the Step 3 review and `pocki-powerd` landing — five steps, each ending in a check on the device):

1. ✅ **Measure and take stock.** Measured ~30 s to playing under muOS (~4–6 s bootloader + kernel, 17–19 s muOS, ~6 s menus, ~0.23 s app). Target: **≤ 6 s, stretch 4 s**. Notes: [image/notes/inventory.md](../image/notes/inventory.md).
2. ✅ **Mainline card that boots.** Buildroot 2026.11 `br2-external` tree in [image/](../image/README.md): TF-A BL31, mainline U-Boot v2026.01 (ROCKNIX LPDDR4 settings + AXP717 charge-only boot), Linux 7.3.5 + ROCKNIX H700 patches + AXP717 power-off fix (`0x27`), LZ4 squashfs rootfs, `/sbin/pocki-init`.
3. ✅ **Pockimusi runs.** Mesa Panfrost (+ persistent shader cache in `POCKIMUSI/cache/mesa`), SDL2 (KMS/DRM + button-only gamepad patch), LÖVE 11.5 (`image/package/love`), ALSA, controller mapping, saves on `POCKIMUSI`, and `pocki-powerd` (`image/package/pocki-powerd`) for power, volume, brightness, and 3 % low-battery shutdown.
4. ✅ **Review fixes, OSD pop-up, fast CI & kernel cleanup.** Fixed runtime edge cases found in the review (Boot 1 ALSA contention, `pocki-powerd` shutdown/unmount handoff & repeat handling, FAT32 `fsck.fat`, SDL2 patch ordering), added the volume/brightness pop-up OSD in Pockimusi, split CI into a cached base bundle + ~1 min assemble stage, and trimmed orphaned kernel/Wi-Fi baggage.
5. 🚧 **Speed pass, USB-C audio & release (`v0.3.0` shipped).** First tagged release (`v0.3.0`) attaches `Pockimusi-RG35XXPlus.img.gz` + GPL `legal-info`; hotplug USB-C headphones + USB volume keys + crash log/auto-restart (PR #81) and live `pockimusi.txt` logging (PR #82) are on `main`. Remaining: verify USB-C EarPods/hotplug, off-state charging, and 4× MSAA frame time on device, and land the `image/audit-fixes-and-perf` boot/battery/unmount hardening pass.

**Goal:** an SD card image for the RG35XX Plus that boots straight into Pockimusi in **≤ 6 s** (stretch **4 s**). Today muOS takes ~30 s plus menus. The device becomes a single-purpose instrument: every button belongs to Pockimusi, and the power button means "save and turn off".

**Why:** pick up and go. Sleep under muOS drains the battery, so the device gets turned off every time and the cold boot is what you wait through. With a ~5 s cold boot and autosave restore (Phase C), turning it off and on feels like sleep, so sleep isn't needed.

**North star:** the app stays as it is — the same `Pockimusi.love`, LÖVE 11.5, and `libpockidsp` from Phase N. The image is just the smallest Linux that can run it. The **PortMaster release stays** the way to run Pockimusi alongside other things (muOS, Knulli…). The image is a second release, not a replacement.

**Rule for every step:** each step ends in a clear yes/no on the device (📱). Keep a **separate SD card** for the image the whole time so going back to muOS is just swapping cards.

---

## 1. What the image is

```text
 Power button
   │
   ▼
 BootROM ─► U-Boot SPL + TF-A BL31 ─► U-Boot (bootdelay=0) ─► Linux 7.3.5
                                                                 │
                                                                 ▼
                                              /sbin/pocki-init (PID 1, BR2_INIT_NONE):
                                                mount proc/sys/dev/tmp/run & POCKIMUSI,
                                                unmute ALSA, start pocki-powerd,
                                                run LÖVE → Pockimusi, clean poweroff on exit
```

SD card layout ([genimage.cfg](../image/board/rg35xxplus/genimage.cfg), MBR with disk signature `0x504f434b` = `"POCK"`):

| Partition | Format | Size | Holds | Why |
| :-- | :-- | :-- | :-- | :-- |
| *(raw @ 8 KiB)* | raw | 1016 KiB | `u-boot-sunxi-with-spl.bin` | Allwinner BootROM loads SPL from 8 KiB |
| 1 `BOOT` | FAT | 64 MiB | `Image`, `sun50i-h700-anbernic-rg35xx-plus.dtb`, `boot.scr` | What U-Boot reads |
| 2 `rootfs` | squashfs (LZ4), **read-only** | auto | BusyBox, Mesa Panfrost, SDL2, LÖVE 11.5, `pocki-powerd`, ALSA, built-in Pockimusi | Fast LZ4 reads, no fsck, pulling power can't corrupt it |
| 3 `POCKIMUSI` | FAT32, **writable** | 512 MiB | `Pockimusi.love` (override), `conf/` saves & `system.txt`, `cache/mesa/`, `logs/` | Opens on any PC: drop a new `.love` to update, copy saves/WAVs off |

On boot, `/sbin/pocki-init` runs `POCKIMUSI/Pockimusi.love` if present; otherwise it runs the copy built into `/usr/share/pockimusi/`.

---

## 2. Decisions

| Topic | Decision | Why |
| :-- | :-- | :-- |
| Build system | **Buildroot 2026.11**, as a `br2-external` tree in [image/](../image/README.md) | Reproducible single-config build (toolchain, kernel, U-Boot, rootfs, SD image) |
| C library | **glibc** (`BR2_TOOLCHAIN_EXTERNAL_BOOTLIN_AARCH64_GLIBC_STABLE`) | `libpockidsp` targets `aarch64-linux-gnu` glibc 2.31 (`native/build.zig`). *Note: Bootlin's external toolchain is `x86_64`-host only, so full builds run in CI (see Step 4.3 for local repacking).* |
| Kernel & GPU | **Track B: mainline U-Boot + Linux 7.3.5 (ROCKNIX H700 patches) + Mesa Panfrost** | Fully open (distributable without vendor blobs) and trimmable for boot speed. Track A (vendor 4.9 kernel + `libmali.so`) stays as a fallback only if Panfrost hits a blocker |
| LÖVE | **Buildroot package** ([image/package/love/](../image/package/love/love.mk)), built from LÖVE 11.5 source against LuaJIT + SDL2 (KMS/DRM, GLES) | Reproducible and avoids copying PortMaster runtime binaries |
| System keys | **`pocki-powerd`** ([image/package/pocki-powerd/](../image/package/pocki-powerd/src/pocki-powerd.c)) | Reads `axp20x-pek`, `gpio-keys-volume`, and `gpio-keys-gamepad` without grabbing them; persists volume/brightness in `conf/system.txt` |
| Init | **`BR2_INIT_NONE` + `/sbin/pocki-init` as PID 1** | Fastest possible path from kernel to app; zero init daemon overhead |
| Audio | **Plain ALSA**, no PulseAudio/PipeWire. Audio v2 plays via `miniaudio` straight to ALSA | Nothing else competes for the audio device |
| Wi-Fi / SSH | **Off in the release image.** Optional **dev variant** adds Wi-Fi + Dropbear SSH | Wi-Fi costs boot time and battery |
| Splash | The app's first frame *is* the splash | Put the boot budget into reaching Pockimusi, not showing a logo |
| Distribution | CI builds `pockimusi-rg35xxplus.img.gz`; flash with Raspberry Pi Imager or balenaEtcher | No Linux build machine needed by end users |

---

## 3. Time budget (target ≤ 6 s, stretch 4 s)

| Stage | Measured (muOS + PortMaster) | Image target | How |
| :-- | :-- | :-- | :-- |
| Boot ROM + SPL + U-Boot | ~2.5–4 s (logo, delays) | ~1 s | `CONFIG_BOOTDELAY=0`, no boot menu, no logo wait |
| Linux kernel | ~1.65 s (vendor 4.9) | 1.5–2.0 s | `quiet loglevel=0`, no initramfs, trimmed H700-only config, multi-core LZ4 squashfs |
| Init → app launched | ~17–19 s (muOS services) + ~6 s menus | < 0.3 s | Single script, background/gated logging |
| LÖVE + app load | ~0.23 s (`native init 9.8 ms`) | < 0.5 s | Unpacked `/usr/share/pockimusi/`, Mesa shader cache, drum bank cache |
| **Total** | **~30 s** | **≤ 6 s (stretch 4 s)** | |

---

## 4. What muOS does today that the image must do itself

- [x] Graphics driver (Mesa Panfrost + persistent shader cache + SDL2 KMS/DRM + GLES)
- [x] Audio driver + mixer level (ALSA `sun4i-codec`: `DAC` 100 %, `Speaker`/`Line Out` unmuted, `pocki-powerd` restores `Line Out` 0–31)
- [x] Controller → SDL mapping (`SDL_GAMECONTROLLERCONFIG` + button-only evdev patch; no `gptokeyb` needed)
- [x] Power button: save, then turn off safely (AXP717 `0x27` patch + `pocki-powerd`; unmount/PID-1 cleanup & short-hold check in Step 4)
- [~] Volume and brightness keys (`pocki-powerd` handles `Vol +/-` and `Menu + Vol +/-` with `conf/system.txt` persistence; OSD pop-up & hold-repeat polish in Step 4)
- [x] Battery level, low-battery shutdown (`pocki-powerd` checks `/sys/class/power_supply/battery` every 30 s, shuts down at ≤ 3 % when not charging)
- [~] Charging while off (U-Boot `0002-sunxi-axp717-charge-only-boot.patch` + `CONFIG_AXP_DISABLE_BOOT_ON_POWERON=y` included; verify on device in Step 5)
- [x] Updating the app (drop `Pockimusi.love` on `POCKIMUSI`; dev SSH variant in Step 5)

---

## 5. Steps

### Step 1 · Measure and take stock ✅

- Collected stopwatch runs (30 s total: logo 4 s, muOS menu 23 s, playing 30 s) and hardware inventory under muOS via [image/tools/inventory.sh](../image/tools/inventory.sh) into [image/notes/inventory.md](../image/notes/inventory.md).
- Confirmed hardware: Allwinner H700 (LPDDR4), original RG35XX Plus panel (`fog_fj035fhd05_v1`, `lcd_type=old`), AXP2202/AXP717 PMIC + PCF8563 RTC on I²C, `gpio-keys` buttons, `audiocodec` sound card.

### Step 2 · Mainline card that boots ✅

- Built Buildroot 2026.11 tree in [image/](../image/README.md) with TF-A BL31, mainline U-Boot v2026.01, Linux 7.3.5 + ROCKNIX H700 patches, panel firmware built into the kernel (`CONFIG_EXTRA_FIRMWARE`), LZ4 squashfs rootfs, and `/sbin/pocki-init`.
- Fixed AXP717 power-off ([40001-mfd-axp20x-axp717-power-off.patch](../image/board/rg35xxplus/patches/linux/40001-mfd-axp20x-axp717-power-off.patch)) so `poweroff -f` cuts PMIC power via register `0x27` bit 0.

### Step 3 · Pockimusi runs ✅

- Added Mesa Panfrost (+ `MESA_SHADER_CACHE_DIR=$DATA/cache/mesa`), SDL2 (KMS/DRM + GLES), ALSA, LÖVE 11.5 package ([image/package/love/](../image/package/love/love.mk)), `SDL_GAMECONTROLLERCONFIG` mapping, button-only gamepad SDL2 patch ([0001-evdev-treat-button-only-gamepads-as-joysticks.patch](../image/patches/sdl2/0001-evdev-treat-button-only-gamepads-as-joysticks.patch)), and `pocki-powerd` ([image/package/pocki-powerd/](../image/package/pocki-powerd/src/pocki-powerd.c)).

### Step 4 · Review fixes, OSD pop-up, fast CI & kernel cleanup ✅

Issues found in the 2026-12-10 implementation review plus on-screen feedback for volume/brightness keys.

Status 2026-12-10: everything except 4.3 (two-stage CI) is in the step5b image, waiting for the device check. Notes on how it was done:
- OSD: `/run/pocki-osd` (`seq`, `kind`, `value`, `max`, `muted`); `src/osd.lua` polls it at 20 Hz only when `POCKIMUSI_OSD_FILE` is set, and ignores the state present at start; pop-up in `src/ui/chrome/osd.lua`, tests in `tests/test_osd.lua`.
- `pocki-powerd` uses `libasound` directly, repeats volume/brightness every 100 ms after 400 ms held (unless the kernel auto-repeats), and needs the power key held 0.5 s.
- `POCKIMUSI` is mounted **without** `flush` (every write waited for the card, suspected cause of the lag); `fsck.fat -a` runs only when the FAT32 dirty flag (boot sector byte 0x41) is set, i.e. after a power cut. `PARTUUID` lookup is not done yet (label only).
- Kernel: own patch `40002` cuts `sun4i-codec`'s 700 ms speaker power-up sleep to 20 ms (it blocked the first audio start, most of "audio 1.02s"); CE TRNG seeds the RNG early; LZ4 kernel with plain fallback (`pocki.kernel=` in `/proc/cmdline`).
- Debugging: `logs/perf.txt` (CPU/GPU freq, temperature, top at 10 s and 30 s after launch) and `strace` in `POCKIMUSI/conf/debug.txt` → `logs/strace.txt`.
- Perf log: `perf` in `POCKIMUSI/conf/debug.txt` (or the Perf log switch on the web updater's Developer tab) also turns on the game's perf log (`src/perflog.lua`, `src/devstats.lua`). Off, it costs nothing. On, the game writes:
  - a line every 5 s in `logs/pockimusi.txt`: fps, worst frame, update/draw/wait ms, app CPU, Lua memory, voices, xruns, average CPU clock (cpufreq `time_in_state`), GPU clock, hottest thermal zone, all-cores busy %, battery % and voltage;
  - a sample a second to `/run/logs/perf-live.txt` (RAM, 120 lines, then `perf-live-prev.txt`), which the updater's Logs tab graphs live;
  - one summary line per session to `logs/perf-sessions.txt` when the game quits (after 30 s awake): frame-time p50/p95/p99, slow %, idle %, CPU %, average clock, heat, xruns, and battery used per hour while awake on battery (sleep and charging left out). The updater's Sessions table compares the lines against a chosen baseline.
  - Battery use comes from the AXP717 fuel gauge (% steps over time) and voltage: the mainline driver's `current_now` reports the charge current only.

#### 4.1 Volume & brightness OSD pop-up
- [x] **Emit atomic OSD state from `pocki-powerd`:** on every volume or brightness key event (including clamped `0` / `max` taps), atomically write `/run/pocki-osd.tmp` → `rename` `/run/pocki-osd` (`seq`, `kind`, `value`, `max`, `muted`). Start at `seq=0` on boot restore so startup doesn't flash a pop-up. Export `POCKIMUSI_OSD_FILE=/run/pocki-osd` in `pocki-init`.
- [x] **Render floating pop-up in Pockimusi (`src/osd.lua` + `src/ui/chrome/osd.lua`):** opt-in via `POCKIMUSI_OSD_FILE` (zero file I/O on Desktop, Web, Android, and muOS/PortMaster). Polls `tmpfs` at 20 Hz, draws a compact floating pill above all pages and menus (speaker/mute or sun icon + segmented bar + readout, 1.5 s hold + 250 ms fade-out). Add `tests/test_osd.lua` and visual screenshots.
- [x] **Polish `pocki-powerd` volume/key handling:** replace `fork`/`exec` of `amixer` with direct `libasound` calls (eliminates audio-thread jitter during key repeat), add a software hold-to-repeat timer in `poll()` if `gpio-keys-volume` doesn't emit `value=2`, and optionally add a short hold (~0.5 s) on `KEY_POWER` to avoid accidental taps.

#### 4.2 Runtime bug fixes
- [x] **Fix Boot 1 ALSA contention (OpenAL vs. `miniaudio`) & unpack the built-in app:** in [post-build.sh](../image/board/rg35xxplus/post-build.sh), unzip `Pockimusi.love` into `/usr/share/pockimusi/`, keeping `libs/linux-aarch64/libpockidsp.so` and `libs/manifest.txt` and stripping the 5 other platforms' native libs (~1.8 MB saved). In [pocki-init](../image/board/rg35xxplus/rootfs-overlay/sbin/pocki-init), `cd /usr/share/pockimusi` when launching the built-in copy so [conf.lua](../pockimusi/conf.lua) finds `./libs/linux-aarch64/libpockidsp.so` on Boot 1 (disabling OpenAL cleanly). **Do not set `POCKIDSP_LIB`**, as that disables [drum_bank_cache.lua](../pockimusi/src/synth/drum_bank_cache.lua).
- [x] **Fix `pocki-powerd` vs. PID 1 shutdown/unmount race:** currently `pocki-powerd` holds `$DATA/logs/powerd.txt` open as stdout/stderr, so its own `umount(data_dir)` gets `EBUSY` and races with PID 1's `sleep 10` / `umount`. Let PID 1 own `sync`, `umount "$DATA"` (with `mount -o remount,ro "$DATA"` fallback), and `poweroff -f`; have `pocki-powerd` save settings, send `SIGTERM` to `love`, and exit so all FDs on `$DATA` close cleanly before unmount.
- [x] **Harden `POCKIMUSI` partition mount & power-cut recovery:** enable target `BR2_PACKAGE_DOSFSTOOLS=y` (`fsck.fat`) in [rg35xxplus_defconfig](../image/configs/rg35xxplus_defconfig); in `pocki-init`, prefer `PARTUUID=504f434b-03` before falling back to `LABEL=POCKIMUSI` (avoids slot-2 SD card collisions), run `fsck.fat -a "$DEV"` before mounting, and show a clear on-screen warning if mount fails instead of silently saving to `/tmp/data` (RAM).
- [x] **Fix SDL2 patch check ordering:** in [0001-evdev-treat-button-only-gamepads-as-joysticks.patch](../image/patches/sdl2/0001-evdev-treat-button-only-gamepads-as-joysticks.patch), move the button-only gamepad block below the `EV_REL` mouse detection block so `!(devclass & SDL_UDEV_DEVICE_MOUSE)` takes effect.

#### 4.3 Fast two-stage CI & local repacking
Done 2026-12-10, simpler than first sketched: one job, two stages. The base is the whole Buildroot output directory packed by [ci-base-pack.sh](../image/tools/ci-base-pack.sh) (host tools, target, images and every package's stamp files; package build trees dropped: ~0.9 GB instead of ~22 GB), cached under a hash of the base inputs. The assemble stage unpacks it at the same path, runs `make pocki-powerd-rebuild all`, and Buildroot only redoes target-finalize, rootfs, post-build/post-image and genimage (19 s locally). `boot.scr` is now made in post-image so `boot.cmd` belongs to the assemble stage. Caveat: a cache saved on a PR is only visible to that PR, so main rebuilds the base once after a base change.
- [x] **Split [.github/workflows/image.yml](../.github/workflows/image.yml) into two stages:**
  1. **Base OS job** — keyed only on `rg35xxplus_defconfig`, `linux.*`, `uboot-*`, `busybox.fragment`, `package/**`, `patches/**`, and `board/*/patches/**` (never `README.md`, `notes/**`, `pocki-init`, or `boot.cmd`). Builds and caches a base bundle (`target/` + `images/{Image,*.dtb,u-boot-sunxi-with-spl.bin}` + packing tools `mksquashfs`, `genimage`, `mkimage`, `mkfs.vfat`, `mtools`), eliminating 3–5 hour `host-llvm`/`host-clang` rebuilds on script/app changes and avoiding 10 GB cache churn.
  2. **Assemble job** (~1–2 min) — overlays `rootfs-overlay`, `Pockimusi.love`, `boot.cmd`, and `data/README.txt` onto the cached base and emits `pockimusi-rg35xxplus.img.gz`.
- [ ] **Optional local repack helper (`image/tools/repack.sh`):** takes a downloaded CI base tarball and repacks `pocki-init`/`pocki-powerd`/`Pockimusi.love` into a flashable `.img.gz` in ~15 s locally.

#### 4.4 Kernel, package & init cleanup
- [x] **Stop missing-firmware Wi-Fi probing & speed up squashfs in [linux.fragment](../image/board/rg35xxplus/linux.fragment):** disable `CONFIG_WLAN`, `CONFIG_RTW88`, `CONFIG_BT`, and `CONFIG_FW_LOADER_USER_HELPER` (currently `CONFIG_RTW88_8821CS=y` probes SDIO Wi-Fi and fails missing firmware on every boot); enable `CONFIG_SQUASHFS_DECOMP_MULTI_PERCPU=y` (4-core decompression); disable `CONFIG_LOGO`, `CONFIG_BTRFS_FS`, `CONFIG_NETFILTER`, and `CONFIG_IPV6`.
- [x] **Remove orphaned ROCKNIX kernel patches:** drop `10004` (dead `rocknix-joypad` `adc-keys` hook), `39999` (`*-rocknix-linux-gnu` `perf` Rust targets), `20204` (out-of-tree `sunxi-snd-plat-ahub*` DT nodes), and optionally `20154` (refreshing `20156`'s 1-line context). Update [patches/README.md](../image/board/rg35xxplus/patches/README.md).
- [x] **Tidy packages & BusyBox:** drop unused `CONFIG_CTTYHACK` from [busybox.fragment](../image/board/rg35xxplus/busybox.fragment); add `depends on BR2_PACKAGE_SDL2_OPENGLES` to [package/love/Config.in](../image/package/love/Config.in) and `--disable-mpg123` to [love.mk](../image/package/love/love.mk).
- [x] **Honest boot timing:** export `POCKIMUSI_UP0=$T0` in `pocki-init` so `boottime.lua` includes init's own cost, and run `boot.txt` collection in the background (or behind a debug flag) instead of blocking launch with `dmesg` + `sync`.

📱 **Done when:** CI assembles a `pocki-init` tweak in < 2 min; a fresh card boots straight into v2 `miniaudio` on Boot 1; volume and brightness buttons show the floating OSD over every page; no Wi-Fi firmware errors in `dmesg`; clean unmount on power-off; and clean `fsck.fat` recovery after a power pull.

### Step 5 · Speed pass, hardware checks & release 🚧

Started 2026-12-10. `[~]` = built into the image, waiting for the device check.

- [ ] **Hardware verification:**
  - [~] Headphone jack & USB-C headphones: `pocki-powerd` watches the "… Headphone Jack" switch and turns the "Speaker" pin off while 3.5 mm headphones are in (kernel patch `40003` keeps `cldo1` on). For USB-C headphones / USB sound cards (PR #81), `pocki-init` sets `POCKIDSP_PREFER_USB=1` so `host_miniaudio.c` switches automatically on plug/unplug (`miniaudio.h` exits cleanly on `-ENODEV` / `DISCONNECTED` instead of spinning the RT thread), and `pocki-powerd` follows USB playback volume at 1.5 dB/step. Check 3.5 mm jack, USB-C EarPods hotplug/unplug, and 4× MSAA frame time on device.
  - [x] Crash log preservation & live logs (PRs #81, #82): `conf.lua` line-buffers `stdout` before first print so `/updater/` copies live `pockimusi.txt`; on a crash `pocki-init` saves `logs/crash.txt` (app log + `dmesg` tail), displays the tail for 5 s, and auto-restarts (3 crashes within 2 minutes power off).
  - Verify off-state USB charging (U-Boot patch `0002`), including charging LED and deeply discharged battery behavior.
  - Test power-button save + clean poweroff 20 times in a row and low-battery shutdown at ≤ 3 %. Shutdown handoff is fixed: `pocki-powerd` saves, stops LÖVE and exits; PID 1 unmounts (`remount,ro` fallback) and powers off.
- [ ] **Speed pass to ≤ 6 s (stretch 4 s):**
  - [~] `boot.cmd`: `quiet loglevel=0` (dmesg is still in `boot.txt`).
  - [~] U-Boot (`board/rg35xxplus/uboot.fragment`): load `boot.scr` directly instead of scanning with `distro_bootcmd` (kept as fallback); no `uboot.env` lookup on FAT.
  - [~] Kernel trim (`board/rg35xxplus/linux-trim.fragment` on top of ROCKNIX's config): `CONFIG_MODULES=n`, `CONFIG_NET=n` (Wi-Fi, BT, netfilter, IPv6 gone), unused filesystems, PCI/MTD/SCSI/media, initrd, swap/zram, tracing; multi-core squashfs decompression. Next: cut further to only the H700/RG35XX Plus drivers once the timings show where the time goes.
  - [~] CPU governor: `performance` while starting, `schedutil` 15 s after launch; one word in `POCKIMUSI/conf/governor.txt` overrides it. Verify 0 xruns on the AUDIO BENCH page.
  - [~] Timing from power-on: `pocki-powerd --since-power-on` reads the arm64 system counter (counts from SoC reset, so it includes SPL/TF-A/U-Boot). `boot.txt` logs it at init start and before launch; `POCKIMUSI_UP0` is now init start. `boot.txt` is written in the background.
  - Re-measure cold boot with the Step 1 stopwatch + `boot timeline` log.
  - [~] The AXP717 power-key "on" time counts in the stopwatch but in no log. Register 26H bits 1:0, 1 s by default; `pocki-powerd --power-on-hold` sets 128 ms (`conf/power_on_hold.txt` overrides). To confirm on device: that it survives power-off.
  - [~] Boot screen (6.4 s) off by default on the handheld; `initcall_blacklist=jent_mod_init nokaslr` in `boot.cmd`; `pocki-init` with fewer forks, log rotation in the background and the libraries prefetched in the order LÖVE opens them.
  - [~] Experiment: [direct boot](../image/board/rg35xxplus/direct-boot/README.md), SPL → TF-A → Linux without U-Boot, as a second card image.
- [ ] **Dev loop & public release:**
  - Optional dev variant: Wi-Fi + Dropbear SSH + `tools/deploy` script to push `Pockimusi.love` and restart without rebooting (needs its own fragment that turns networking back on).
  - [x] [image.yml](../.github/workflows/image.yml) on a `v*` tag: waits for release.yml's `Pockimusi.love`, assembles the image from the cached base bundle, runs `make legal-info`, and attaches `Pockimusi-RG35XXPlus.img.gz` + `pockimusi-rg35xxplus-legal-info.tar` to the release (first shipped with **`v0.3.0`**).
  - Document original vs. Rev6 panel compatibility (or add Rev6 panel support if feasible).

📱 **Done when:** power button, volume/brightness/headphone switching, and low-battery cutoff all pass on device, cold boot is ≤ 6 s, and a tagged release attaches a working downloadable `.img.gz`.

---

## 6. Risks and fallbacks

| Risk | Fallback |
| :-- | :-- |
| Panfrost / mainline display regression on device | Fall back to Track A (vendor 4.9 kernel + `libmali.so` from Step 1) or Mesa `llvmpipe` temporarily |
| CI hits GitHub's 360-minute limit rebuilding Mesa/LLVM | Two-stage CI cache (Step 4.3) isolates `host-llvm`/`mesa3d` so normal runs never rebuild it |
| Local build on 3.8 GiB `aarch64` VM can't run Bootlin `x86_64` toolchain or link `host-llvm` | Keep heavy base builds in CI (`x86_64`); use `repack.sh` locally (~15 s) for fast iteration |
| SD card FAT32 corruption from pulling power | Rootfs is read-only squashfs; power off always unmounts; `fsck.fat -a` runs on boot when the volume is still marked dirty (Step 4.2); saves alternate two slots (Phase C) |
| Other RG35XX Plus units with Rev6 panel show a black screen | Document original-panel requirement on release, or add Rev6 panel firmware/selection before wider distribution |
| Black screen with no debug output | `POCKIMUSI/logs/boot.txt`, `logs/pockimusi.txt`, and `logs/powerd.txt` written on boot; UART pads if needed |

---

## 7. Open facts to verify on device ❓

1. Whether `sun4i-codec`'s `hp-det-gpios` (PI3) mutes the internal speaker automatically on headphone plug-in without PipeWire/WirePlumber, or needs `pocki-powerd` to toggle mixer switches.
2. Whether `gpio-keys-volume` emits Linux evdev `value=2` auto-repeat when held, or needs a repeat timer in `pocki-powerd`'s `poll()` loop.
3. Whether off-state USB charging (U-Boot patch `0002`) lights the charging LED and behaves cleanly when the battery is deeply discharged.
4. Whether switching the CPU governor from `performance` to `schedutil` after launch keeps 0 xruns on the AUDIO BENCH page.
5. Whether Rev6 RG35XX Plus panels need a second `.panel` firmware / DT selection for a public release.
