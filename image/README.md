# image/: the Pockimusi appliance image

Work in progress. Full plan and checklist: [docs/APPLIANCE_IMAGE.md](../docs/APPLIANCE_IMAGE.md).

A [Buildroot](https://buildroot.org) `br2-external` tree that builds a standalone SD card image for the Anbernic RG35XX Plus: TF-A BL31, mainline U-Boot v2026.01 + Linux 7.3.5 (with ROCKNIX's H700 patches), Mesa Panfrost, SDL2 (KMS/DRM), LÖVE 11.5, `pocki-powerd`, a read-only LZ4 squashfs rootfs, and a single init script (`/sbin/pocki-init`) that boots straight into Pockimusi.

| Path | What |
| :-- | :-- |
| `configs/rg35xxplus_defconfig` | The Buildroot configuration |
| `board/rg35xxplus/` | Kernel and U-Boot configs + patches (from ROCKNIX + AXP717 power-off fix, see `patches/README.md`), panel firmware, `boot.cmd`, SD card layout (`genimage.cfg`), `post-build.sh`, `post-image.sh`, `data/README.txt`, and `rootfs-overlay/sbin/pocki-init` |
| `board/rg35xxplus/direct-boot/` | Experiment: a second card image that starts Linux without U-Boot ([README](board/rg35xxplus/direct-boot/README.md)) |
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

Downloads and target ccache go to `.buildroot-dl/` and `.buildroot-ccache/` at the repo root.

## CI

[image.yml](../.github/workflows/image.yml) builds in two stages. The base (toolchain, LLVM/Clang for Mesa, kernel, U-Boot, packages) is built only when its inputs change: the defconfig, kernel/U-Boot/BusyBox configs and fragments, patches or packages other than `pocki-powerd`. It is then cached as one bundle. Everything else (`pocki-init` and the rest of the overlay, `boot.cmd`, `genimage.cfg`, `post-build.sh`/`post-image.sh`, `pocki-powerd`, `pockimusi/Pockimusi.love`) only reassembles the image from that bundle, which takes a few minutes in CI. On a `v*` tag the image and a `legal-info` tarball are attached to the release.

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
     - **Headphones:** the speaker turns off while 3.5 mm headphones are plugged in; USB-C headphones / USB sound cards switch automatically on plug/unplug (`POCKIDSP_PREFER_USB=1`) and follow the hardware volume keys (1.5 dB steps).
     - **Volume per output:** the speaker, the 3.5 mm jack and each USB sound card (by USB vendor and product ID, up to 16) keep their own volume, and plugging in or out pops up the new level. Headphones with no saved level start at 12/31 (39 %). The jack only reports in/out, so all 3.5 mm headphones share one level.
     - Volume and brightness are saved in `POCKIMUSI/conf/system.txt` (`volume=` speaker, `volume_headphones=`, `volume_usb_<vid>_<pid>=`, `brightness=`); daemon log is `POCKIMUSI/logs/powerd.txt`.
   - **Time zone:** put a POSIX TZ string in `POCKIMUSI/conf/timezone.txt`, e.g. `CST6CDT,M3.2.0,M11.1.0` for US Central (no file: UTC). Pockimusi uses it for "saved at" times and per-day stats.
   - **Debugging:** `POCKIMUSI/logs/perf.txt` has CPU/GPU speed, temperature and `top` 10 s and 30 s after launch. With the word `strace` in `POCKIMUSI/conf/debug.txt`, the app's start is traced to `logs/strace.txt`.
   - **CPU speed:** full speed while starting, then the `schedutil` governor 15 s after launch, with a floor of about 1 GHz. The GPU is capped at 600 MHz, as ROCKNIX does. To keep full speed, put the word `performance` in `POCKIMUSI/conf/governor.txt`.
   - **Power-on hold:** the image tells the power chip (AXP717) to start after 128 ms on the power key instead of its usual 1 s. The chip remembers this, also when switched off and with another card in, until the battery is disconnected. For another length put `512`, `1000` or `2000` in `POCKIMUSI/conf/power_on_hold.txt` and start twice. `logs/boot.txt` shows the old and new setting.
   - **Update the app:** copy a newer `Pockimusi.love` to the root of the `POCKIMUSI` drive. It wins over the built-in copy.
   - **USB-drive mode (`pocki-usb`):** hold **Select** while pressing power. The screen says *USB drive mode*; connect the USB-C port to a computer and `POCKIMUSI` opens as a removable drive. Copy files, then **eject** it on the computer (or press **Start**) and the device carries on into the game.
   - **Web updater (USB cable):** 3 s after launch the USB-C port also becomes a USB serial device (CDC ACM, "Pockimusi"; no driver needed on Windows 10+, macOS or Linux) answered by `pocki-usbd`. Open the updater page (`web/updater/index.html`, on GitHub Pages at `/updater/`) in Chrome or Edge, click **Connect**, and drop in a `Pockimusi.love` or press **Send latest from GitHub**. The file is checked (CRC-32), the game is stopped (it saves on quit), the file goes in, and the game starts again: no reboot. The page has five tabs: **Game** (install latest, a file, or reinstall a recent build), **Saves** (A–Z patterns with a browser library, backups kept in the browser with compare/restore, recordings, stats), **Logs** (health check, viewer with filter and follow), **Device** (restart or turn off, set the clock, screenshot, button tester, battery history) and **Developer** (install any branch, PR, release or commit's `Pockimusi.love` from GitHub, game flags in `display.txt`, `conf/` settings, cache clearing, a file browser). Every write waits in one changes bar and goes in with a single restart. `/updater/?mock` runs the page against a pretend device (`web/updater/mock-device.js`). Log: `POCKIMUSI/logs/usb.txt`. With no cable it uses no CPU.
   - **From a script (USB cable):** `tools/pocki_usb.py` (Python and `pyserial`, on Windows, macOS or Linux) talks to the same port: `shot screen.png`, `press L1+A`, `watch`, `set-clock`, `install`, `get logs/pockimusi.txt`, `reboot`, and `run "press START; wait 300; shot menu.png"` for several in a row. Disconnect the web updater first: one program at a time. The commands are described at the top of `pocki-usbd.c`. Button presses go in at the input devices, so the game can't tell them from a finger.
   - **Clock:** set it from the updater's Device tab or `pocki_usb.py set-clock`. It's stored in the PCF8563 RTC, which the kernel reads at power-on.
   - **Battery history:** `pocki-powerd` adds a line to `POCKIMUSI/logs/battery.csv` every 5 minutes, at every change of charge or status, and at power-on, sleep, wake and power-off: `time,uptime,percent,mV,mA,status,event`. Above 128 KB the older half goes.
   - **Saves & shader cache:** `POCKIMUSI/conf/love/pockimusi/` (saves) and `POCKIMUSI/cache/mesa/` (Mesa shader cache so boots after the first skip shader compiles).
   - **Logs & crash recovery:** `POCKIMUSI/logs/boot.txt` (system + `dmesg`, plus boot times counted from power-on and from kernel start), `POCKIMUSI/logs/pockimusi.txt` (app output, line-buffered live so `/updater/` can copy it while running), and `POCKIMUSI/logs/powerd.txt` (system keys daemon). After a crash, `pocki-init` saves `POCKIMUSI/logs/crash.txt` (app log + `dmesg` tail), shows the tail on screen for 5 s, and restarts Pockimusi (3 crashes within 2 minutes hold the message for 20 s and power off).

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
