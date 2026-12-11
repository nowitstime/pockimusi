# image/: the Pockimusi appliance image

Work in progress. Full plan and checklist: [docs/APPLIANCE_IMAGE.md](../docs/APPLIANCE_IMAGE.md).

A [Buildroot](https://buildroot.org) `br2-external` tree that builds a standalone SD card image for the Anbernic RG35XX Plus: TF-A BL31, mainline U-Boot v2026.01 + Linux 7.3.5 (with ROCKNIX's H700 patches), Mesa Panfrost, SDL2 (KMS/DRM), LÖVE 11.5, `pocki-powerd`, a read-only LZ4 squashfs rootfs, and a single init script (`/sbin/pocki-init`) that boots straight into Pockimusi.

| Path | What |
| :-- | :-- |
| `configs/rg35xxplus_defconfig` | The Buildroot configuration |
| `board/rg35xxplus/` | Kernel and U-Boot configs + patches (from ROCKNIX + appliance patches, see `patches/README.md`), panel firmware, `boot.cmd`, SD card layout (`genimage.cfg`), `post-build.sh`, `post-image.sh`, `data/README.txt`, and `rootfs-overlay/sbin/pocki-init` |
| `package/love/` | Buildroot package for LÖVE 11.5 (LuaJIT + SDL2 GLES) |
| `package/pocki-powerd/` | Hardware keys & battery daemon (power, volume, brightness, 3 % low-battery shutdown) |
| `patches/sdl2/` | SDL2 evdev patch so button-only `gpio-keys` gamepads work without udev |
| `tools/inventory.sh` | Step 1: takes stock of the device under muOS |
| `notes/inventory.md` | What Step 1 measured and found |

## Build

CI builds the image on changes under `image/` (workflow **Appliance image**, artifact `pockimusi-rg35xxplus-img`).

Locally, on an **`x86_64` Linux** machine (the defconfig uses Bootlin's `x86_64`-hosted external toolchain; full cold builds take ~3–5 hours on a 4-core host because Mesa Panfrost builds `host-llvm`/`host-clang`):

```sh
curl -sSfL https://buildroot.org/downloads/buildroot-2026.11.tar.xz | tar xJ -C /tmp
make -C /tmp/buildroot-2026.11 BR2_EXTERNAL=$PWD/image O=$PWD/image-out rg35xxplus_defconfig
make -C /tmp/buildroot-2026.11 BR2_EXTERNAL=$PWD/image O=$PWD/image-out all
# -> image-out/images/pockimusi-rg35xxplus.img
```

Downloads and target ccache go to `.buildroot-dl/` and `.buildroot-ccache/` at the repo root. *(Splitting CI into a cached base OS build + fast repack step is tracked in Step 4.2 of [docs/APPLIANCE_IMAGE.md](../docs/APPLIANCE_IMAGE.md).)*

## CI

[image.yml](../.github/workflows/image.yml) builds in two stages. The base (toolchain, LLVM/Clang for Mesa, kernel, U-Boot, packages) is built only when its inputs change: the defconfig, kernel/U-Boot/BusyBox configs and fragments, patches, `ci-base-pack.sh`, or packages other than `pocki-powerd/src`. It is then cached as one bundle. Everything else (`pocki-init` and the rest of the overlay, `boot.cmd`, `genimage.cfg`, `post-build.sh`/`post-image.sh`, `pocki-powerd/src`, `pockimusi/Pockimusi.love`) only reassembles the image from that bundle, which takes a few minutes in CI. On a `v*` tag the image and a `legal-info` tarball are attached to the release.

## Flash and boot

Use a **spare** microSD card. Your muOS card stays as it is: going back is just swapping cards.

1. Download `Pockimusi-RG35XXPlus.img.gz` from a tagged release, or `pockimusi-rg35xxplus.img.gz` from the **Appliance image** workflow artifacts (unzip the downloaded GitHub artifact `.zip` once to get the `.img.gz`).
2. Flash it with [Raspberry Pi Imager](https://www.raspberrypi.com/software/) (*Choose OS → Use custom*) or [balenaEtcher](https://etcher.balena.io/). Both take the `.img.gz` directly.
3. Put this card in the RG35XX Plus boot slot (TF1) and press power.
4. The device boots straight into Pockimusi:
   - **Buttons:** mapped by position (bottom/right/top/left = B/A/X/Y on the case), with `patches/sdl2` so the button-only gamepad counts as a joystick without udev.
   - **System keys (`pocki-powerd`):**
     - **Power:** Pockimusi saves, then the device turns off. Quitting from Pockimusi's menu turns it off too.
     - **Volume +/-:** steps `Line Out` (0–31).
     - **Menu + Volume +/-:** screen brightness in 10 % steps (5–100 %).
     - **Low battery (≤ 3 %, not charging):** saves and turns off.
     - **Headphones:** the speaker turns off while headphones are plugged in.
     - Volume and brightness are saved in `POCKIMUSI/conf/system.txt`; daemon log is `POCKIMUSI/logs/powerd.txt`.
   - **Time zone:** put a POSIX TZ string in `POCKIMUSI/conf/timezone.txt`, e.g. `CST6CDT,M3.2.0,M11.1.0` for US Central (no file: UTC). Pockimusi uses it for "saved at" times and per-day stats.
   - **Debugging:** put `perf` in `POCKIMUSI/conf/debug.txt` to enable `POCKIMUSI_PERFLOG=1` and capture CPU/GPU speed, temperature and `top` to `POCKIMUSI/logs/perf.txt` 10 s and 30 s after launch (off by default). With `strace` in `POCKIMUSI/conf/debug.txt`, the app's start is traced to `logs/strace.txt`.
   - **CPU & GPU speed:** `performance` + boost while starting, then `schedutil` 15 s after launch (boost off, 600 MHz / 0.90 V floor, `uclamp` `sched_util_clamp_min_rt_default=256` so `SCHED_FIFO` audio doesn't pin 1.5 GHz, and the `teo` cpuidle governor). The GPU scales from 216 MHz up to 600 MHz (capped like ROCKNIX). To keep full speed, put the word `performance` in `POCKIMUSI/conf/governor.txt`.
   - **Update the app:** copy a newer `Pockimusi.love` to the root of the `POCKIMUSI` drive. It wins over the built-in copy.
   - **USB-drive mode (`pocki-usb`):** hold **Select** while pressing power. The screen says *USB drive mode*; connect the USB-C port to a computer and `POCKIMUSI` opens as a removable drive (USB PID `0x0106`, separate from the web updater's `0x0104` to avoid Windows/macOS driver cache collisions). Copy files, then **eject** it on the computer (or press **Start**) and the device carries on into the game.
   - **Web updater (USB cable):** 3 s after launch (when no USB audio host adapter is attached) the USB-C port also becomes a USB serial device (CDC ACM, VID `0x1d6b` / PID `0x0104`, "Pockimusi"; no driver needed on Windows 10+, macOS or Linux) answered by `pocki-usbd`. Open the updater page (`web/updater/index.html`, on GitHub Pages at `/updater/`) in Chrome or Edge, click **Connect**, and drop in a `Pockimusi.love` or press **Send latest from GitHub**. The file is checked (CRC-32), the game is stopped (it saves on quit), the file goes in, and the game starts again: no reboot. The same page backs up, restores and deletes saves (`conf/love/pockimusi/`). Log: `POCKIMUSI/logs/usb.txt`. With no cable it uses no CPU.
   - **Saves & shader cache:** `POCKIMUSI/conf/love/pockimusi/` (saves) and `POCKIMUSI/cache/mesa/` (Mesa shader cache so boots after the first skip shader compiles).
   - **Logs:** `POCKIMUSI/logs/boot.txt` (system + `dmesg`, plus boot times counted from power-on and from kernel start), `POCKIMUSI/logs/pockimusi.txt` (app output), and `POCKIMUSI/logs/powerd.txt` (system keys daemon). If the app exits with an error, the tail of its log stays on screen for 20 s before powering off.

If the screen stays black: wait 30 s, hold power ~10 s to force off, and check `POCKIMUSI/logs/boot.txt` on a PC.

## Step 1 reference: measuring and taking stock (under muOS)

Already completed for the RG35XX Plus ([notes/inventory.md](notes/inventory.md)). To re-run on another unit:

- **Boot timing:** use a Pockimusi build with `boot timeline` logging (`ports/pockimusi/log.txt`) and time power-on → logo → menu → playable with a stopwatch across 3 runs.
- **Hardware inventory (over SSH, read-only):** copy `image/tools/inventory.sh` to the device and run:

```sh
sh inventory.sh        # parts list, live device tree, boot timing, first 16 MiB of the card
sh inventory.sh keys   # press every button when asked (20 s per input device)
```

Each run writes `inventory-<date>.tar.gz` next to the script. Copy both off the device (scp, or read the card on a PC) and share them with the stopwatch notes. The script only reads: it changes nothing on the device.
