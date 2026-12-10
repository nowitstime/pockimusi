# Pockimusi appliance image — Working Plan

Part of [FUTURE_PLANS.md](FUTURE_PLANS.md) §10 (Hardware). 🚧 **Started 2026-12-09.** Order agreed with the user: **Track B (mainline) first**, Track A (vendor kernel) only as the fallback if mainline graphics or display won't work. Images are built in the cloud and in CI. Boot-time targets get set from the Step 0/1 measurements; the 5 s below is the starting guess. Step 1 tools: [image/README.md](../image/README.md).

**Agreed plan (2026-12-09)**, four steps, each ending in a check on the device. Sections 1–8 below are the original detailed plan and still hold for the details.

1. ✅ **Measure and take stock** (old Steps 0–1). Result: 30 s to playing today, about 4 to 6 s of it boot loader + kernel, the rest muOS and menus. Target: **≤ 6 s, stretch 4 s**. Notes: [image/notes/inventory.md](../image/notes/inventory.md).
2. 🚧 **Mainline card that boots to a shell** (old Step 2, on Track B). Buildroot tree in [image/](../image/README.md): mainline U-Boot v2026.01 (ROCKNIX's LPDDR4 settings) + Linux 7.3.5 with ROCKNIX's H700 patches, squashfs rootfs, `pocki-init`. Check: status screen on the display, `logs/boot.txt` on the `POCKIMUSI` partition.
3. **Pockimusi runs** (old Steps 3–4): Mesa Panfrost, SDL2 (KMSDRM), LÖVE 11.5, controller mapping, ALSA. Check: 15-minute jam, pull power, loop comes back. Fall back to Track A here if Panfrost or the display won't work.
4. **Power keys, speed pass, release** (old Steps 5–7). Check: power button saves and turns off, volume/brightness keys, battery cutoff, ≤ 6 s boot, CI attaches the image to releases.

**Goal:** an SD card image for the RG35XX Plus that boots straight into Pockimusi. Press the power button and be playing in about **5 seconds**. Today it takes about 30 seconds to the muOS logo and more on top, plus menus. The device becomes a single-purpose instrument: Pockimusi's splash, every button belongs to Pockimusi, and the power button means "save and turn off".

**Why:** pick up and go. Sleep under muOS drains the battery, so the device gets turned off every time and the cold boot is what you wait through. With a ~5 s cold boot and the autosave restore (Phase C), turning it off and on feels like sleep, so sleep isn't needed.

**North star:** the app stays exactly as it is: the same `Pockimusi.love`, LÖVE 11.5 and `libpockidsp` from Phase N. The image is just the smallest Linux that can run it. The **PortMaster release stays** the way to run Pockimusi alongside other things (muOS, Knulli…). The image is a second release, not a replacement.

**Rule for every step:** each step ends in a clear yes/no on the device (📱). Keep a **separate SD card** for the image the whole time. The muOS card stays as it is, so going back is just swapping cards.

---

## 1. What the image is

```text
 Power button
   │
   ▼
 BootROM ─► boot0/SPL ─► U-Boot (no menu, no delay) ─► Linux kernel (quiet)
                                                          │
                                                          ▼
                                       /sbin/init (BusyBox), ~10 lines of shell:
                                         mount data partition, set CPU governor,
                                         start powerd, exec LÖVE → Pockimusi
```

SD card layout:

| Partition | Format | Holds | Why |
| :-- | :-- | :-- | :-- |
| 1 `boot` | FAT | boot loader files, kernel, device tree, boot config | What the boot ROM and U-Boot read |
| 2 `rootfs` | squashfs, **read-only** | BusyBox, SDL2, LÖVE, drivers, libs (~30–60 MB) | Nothing to check (fsck) or repair at boot, and pulling power can't corrupt it |
| 3 `POCKIMUSI` | FAT, **writable** | `Pockimusi.love`, saves, logs, `libs/` | Opens on any PC: drop a new `.love` on it to update, copy saves off it |

On boot, the launcher runs `POCKIMUSI/Pockimusi.love` if there is one. Otherwise it runs the copy built into the rootfs.

## 2. Decisions

| Topic | Decision | Why |
| :-- | :-- | :-- |
| Build system | **Buildroot**, as a `br2-external` tree in this repo (`image/`) | Builds the whole image (toolchain, kernel, rootfs, SD image) from one config. Closer to configuring Arch than to writing drivers. Small images boot fast |
| C library | **glibc ≥ 2.31** | `libpockidsp` is built for `aarch64-linux-gnu` glibc 2.31 (`native/build.zig`). PortMaster's LÖVE runtime expects glibc too |
| Kernel & GPU, fallback | **Track A: Anbernic's kernel + Mali driver**, taken from the stock firmware (the same base muOS runs) | LÖVE already runs on this combination today. That removes the biggest risk (graphics) from the first working image |
| Kernel & GPU, first | **Track B: mainline U-Boot + Linux, Panfrost/Mesa** (ROCKNIX is the reference) | Fully open, so the image can be shared publicly without redistributing a vendor kernel binary or a closed GPU driver. The kernel can be trimmed for speed. Only needed for a public release, or if Track A can't reach the time budget |
| LÖVE | First **PortMaster's `love_11.5` runtime** copied in; later a Buildroot package built from source | Reuse what already works on this device, then make it reproducible |
| Init | **BusyBox init + one shell script**, no systemd | Fastest possible path from kernel to app |
| Audio | ALSA only, no PulseAudio/PipeWire. v2 plays through `miniaudio` straight to ALSA (Phase N1 measured ~10 % CPU, 0 xruns) | Nothing else on the system competes for the audio thread, so latency and jitter can only get better |
| Wi-Fi / SSH | **Off in the release image.** A **dev variant** adds Wi-Fi + Dropbear SSH | Wi-Fi costs boot time and battery. The dev variant gives the push-and-relaunch loop |
| Splash | The app's first frame *is* the splash. Optional: a static image drawn by U-Boot or early in init | Aim the boot time at showing Pockimusi, not at showing a logo |
| Distribution | CI (GitHub Actions) builds `Pockimusi-RG35XXPlus.img.gz` as a release asset. Flash it with Raspberry Pi Imager or balenaEtcher | Same idea as the current release zips. No one needs a Linux machine to get it |

## 3. Time budget (target ≈ 5 s to playing)

Estimates. Step 0 replaces them with measured numbers.

| Stage | Today (muOS + PortMaster) | Image target | How |
| :-- | :-- | :-- | :-- |
| Boot ROM + boot0 + U-Boot | ? (logo, delays) | ~1 s | `bootdelay=0`, no boot menu, no logo wait |
| Kernel | ? | 1.5–2.5 s | `quiet`, no initramfs. On Track B, only the drivers this device uses |
| Startup → app launched | most of the 30 s (muOS scripts, services, frontend) + menus | < 0.3 s | One script, nothing else starts |
| LÖVE start + load the app | PortMaster setup + LÖVE | ~0.5 s | Run from an unpacked folder, not a zip. Library copied ahead of time |
| Pockimusi to first frame | sound generation (~750,000 samples) | < 0.5 s | **Phase N** does this: pitched patches become real-time synths, and the 16 PCM drum hits render in C |

Phase N removes most of the app's own boot cost by itself, which is one more reason to do the image after it.

## 4. What muOS does today that the image must do itself

- [ ] Graphics driver (GLES for LÖVE)
- [ ] Audio driver + mixer level
- [ ] Controller → SDL mapping (today PortMaster's `SDL_GAMECONTROLLERCONFIG`). No gptokeyb needed: Pockimusi reads the controller itself
- [ ] Power button: save, then turn off safely
- [ ] Volume and brightness keys
- [ ] Battery level, low-battery shutdown
- [ ] Charging while off (usually handled by the PMIC/boot loader; check)
- [ ] Updating the app (data partition / dev SSH)

---

## 5. Steps

### Step 0 · Measure and get ready (~½ session)

- Add `echo "uptime at launch: $(cut -d' ' -f1 /proc/uptime)"` to `Pockimusi.sh`. Time power-on → first frame with a stopwatch. Run `dmesg | grep -i "run /sbin/init"` over SSH.
- Split today's 30 s into bootloader / kernel / muOS / PortMaster / Pockimusi (§3, first column).
- Get a spare microSD card and a USB card reader.
- Build machine: WSL2 on the Windows desktop (build in the Linux home folder, not `/mnt/c`), a cloud session, or CI. The first Buildroot build takes about an hour. Later builds take minutes.
- Find out how to see boot messages if the screen stays black: UART pads on the board ❓, or the init script writing `dmesg` to `POCKIMUSI/logs/` on every boot.

📱 **Done when:** we know where the 30 s goes.

### Step 1 · Take stock of the device under muOS (~1 session)

A parts list, collected over SSH into a `image/notes/inventory.md`:

- `uname -a`, `cat /proc/device-tree/model`, `lsmod`, full `dmesg`
- Display: `/dev/fb0`, `/dev/dri/*`, which `libmali` / `libEGL` / `libGLESv2` LÖVE uses (`ldd` on PortMaster's LÖVE binary)
- Input: `/dev/input/event*` names, and an `evtest` capture of every button, the D-pad, sticks, volume and power
- Audio: `aplay -l`, `amixer` controls and the levels muOS sets
- `/sys/class/backlight/*`, `/sys/class/power_supply/*`, the CPU frequency governors
- Copy the stock firmware's boot partition (kernel, device tree, boot files) and the Mali libraries

📱 **Done when:** the inventory is written down and the stock boot files and driver libraries are saved.

### Step 2 · First boot to a shell (Track A, ~1–3 sessions)

- `image/` br2-external tree: glibc aarch64 toolchain, BusyBox, the SD image layout from §1.
- Boot partition: the stock boot loader, kernel and device tree from Step 1. Rootfs: a Buildroot squashfs.
- Init script: mount `POCKIMUSI`, write `dmesg` + uptime to `POCKIMUSI/logs/boot.txt`, open a shell on the screen console.

📱 **Done when:** the card boots to a text console on the screen, and `boot.txt` shows up when the card is read on a PC.

### Step 3 · Graphics (~1–3 sessions) — the step with the most risk

- Add the Mali libraries from Step 1, SDL2, and a tiny SDL/GLES test (spinning square).
- If the Mali route fights back, fall back to Mesa **llvmpipe** (software OpenGL). It's slower, but enough to keep going and decide later.

📱 **Done when:** the test draws smoothly at 640×480, full screen.

### Step 4 · Pockimusi runs (~2–3 sessions)

- Copy in PortMaster's `love_11.5` runtime, or package LÖVE 11.5 in Buildroot (SDL2, LuaJIT, OpenAL-soft, FreeType, libvorbis, libtheora, libmodplug, mpg123: all already in Buildroot).
- Controller: write an SDL mapping from the Step 1 `evtest` capture and set `SDL_GAMECONTROLLERCONFIG` in the launcher.
- Saves: `XDG_DATA_HOME=/mnt/POCKIMUSI/conf`, like the PortMaster launcher does.
- Audio v1 (OpenAL → ALSA) first, then v2 (`libpockidsp` + `miniaudio`).

📱 **Done when:** jam for 15 minutes with every instrument, then pull power and boot again: the autosave brings the loop back.

### Step 5 · Power and hardware keys (~1–2 sessions)

- `powerd`, a small C or shell program reading evdev:
  - **Power press:** send `SIGTERM` to LÖVE (SDL turns it into a quit, so Pockimusi's save-on-quit runs), wait for it to exit, `sync`, `poweroff`.
  - **Volume keys:** ALSA mixer level. **Brightness** (e.g. Menu + volume): `/sys/class/backlight`.
  - **Battery:** poll `power_supply`. Save and shut down below a threshold. Optionally expose the level to the app (top bar icon).
- Check that charging while off still works.

📱 **Done when:** the power button always saves and turns off cleanly (test 20 times in a row), the volume and brightness keys work, and a nearly flat battery shuts down without losing the loop.

### Step 6 · Speed pass to ~5 s (~1–2 sessions)

- U-Boot `bootdelay=0`, no logo wait. Kernel `quiet loglevel=0`.
- Run the app from an unpacked folder. Put `libpockidsp` where `backend_native.lua` finds it without copying.
- `performance` CPU governor during boot, switched to `schedutil` once playing (check the audio xrun counter on the AUDIO BENCH page).
- Measure again with the Step 0 method. If the vendor kernel or boot loader takes too much of the budget, that's the case for Track B.

📱 **Done when:** power-on to playing is ≤ 5 s (or the remaining time is pinned on the kernel/boot loader, which only Track B can fix).

### Step 7 · Updates, dev loop, CI (~1–2 sessions)

- Release image: update by dropping `Pockimusi.love` onto the `POCKIMUSI` partition from a PC.
- Dev image: Wi-Fi + Dropbear, plus a `tools/deploy` script: copy the `.love` over, restart the app. No reboot.
- GitHub Actions builds both images with Buildroot's download/ccache cached, and attaches the release image to releases.
- README: how to flash it, and how to go back to muOS.

📱 **Done when:** a commit produces a downloadable image, and the dev loop updates the device in seconds.

### Step 8 · Track B: mainline (optional, ~3–6+ sessions)

Needed for a public release (fully open, no vendor binaries), or if Step 6 shows the vendor kernel is too slow.

- Mainline U-Boot (H700 support) + mainline Linux with the RG35XX Plus device tree. Take ROCKNIX's kernel config and patches as the reference for what's upstream and what still needs patches ❓
- Mesa with Panfrost (Mali-G31) replaces the Mali libraries. Re-run the Step 3 test, then Steps 4–6.
- Trim the kernel to only the drivers this device uses.

📱 **Done when:** every check from Steps 3–6 passes on Track B.

---

## 6. Risks and fallbacks

| Risk | Fallback |
| :-- | :-- |
| Mali driver won't work outside the stock/muOS rootfs | Match the stock rootfs's library versions more closely; or llvmpipe; or go to Track B (Panfrost) early |
| Black screen, no way to see why | Boot logs on the `POCKIMUSI` partition; UART adapter if the board has pads ❓; boot the stock kernel with our rootfs to narrow it down |
| Controller buttons show up as a keyboard or several devices | Map in the SDL mapping, or have `powerd` merge them through `uinput` |
| Vendor kernel can't be trimmed (binary only) | Accept its time and win everywhere else; Track B if the budget isn't met |
| Redistributing Anbernic's kernel binary / Mali driver | Track A stays personal (build your own card). Public release waits for Track B |
| SD card wear or corruption from pulling power | Rootfs is read-only. Saves already alternate two slots (Phase C). `sync` after each autosave |

## 7. Facts to check before relying on them ❓

1. How much of the RG35XX Plus mainline support is upstream (display engine and panel, audio codec, PMIC, Wi-Fi), and what ROCKNIX still patches.
2. Whether the board has reachable UART pads.
3. Whether Anbernic publishes the source for their H700 kernel.
4. Whether charging while powered off works without the stock userspace.
5. The exact input device names and button codes (Step 1).

## 8. Rough size

Track A to a daily-use card (Steps 0–7): about **8–15 working sessions**, mostly spent flashing, booting and reading logs. Track B is a separate project of similar size, and only needed for a public release.
