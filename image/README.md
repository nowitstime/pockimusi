# image/: the Pockimusi appliance image

Work in progress. The plan is [docs/APPLIANCE_IMAGE.md](../docs/APPLIANCE_IMAGE.md).

A [Buildroot](https://buildroot.org) `br2-external` tree that builds an SD card image for the RG35XX Plus: mainline U-Boot + Linux 7.3 with ROCKNIX's H700 patches, a read-only squashfs rootfs, and a single init script.

| Path | What |
| :-- | :-- |
| `configs/rg35xxplus_defconfig` | The Buildroot configuration |
| `board/rg35xxplus/` | Kernel and U-Boot config + patches (from ROCKNIX, see `patches/README.md`), panel firmware, boot script, SD card layout (`genimage.cfg`), the init script (`rootfs-overlay/sbin/pocki-init`) |
| `tools/inventory.sh` | Step 1: takes stock of the device under muOS |
| `notes/inventory.md` | What Step 1 found |

## Build

CI builds it on every change under `image/` (workflow **Appliance image**, artifact `pockimusi-rg35xxplus-img`). Locally, on Linux:

```sh
curl -sSfL https://buildroot.org/downloads/buildroot-2026.11.tar.xz | tar xJ -C /tmp
make -C /tmp/buildroot-2026.11 BR2_EXTERNAL=$PWD/image O=$PWD/image-out rg35xxplus_defconfig
make -C /tmp/buildroot-2026.11 BR2_EXTERNAL=$PWD/image O=$PWD/image-out all
# -> image-out/images/pockimusi-rg35xxplus.img
```

The first build takes about an hour; downloads and ccache go to `.buildroot-dl/` and `.buildroot-ccache/` at the repo root.

## Flash and boot (Step 2)

Use a **spare** microSD card. Your muOS card stays as it is: going back is just swapping cards.

1. Download `pockimusi-rg35xxplus.img.gz` (from the workflow run's artifacts: unzip the downloaded zip once to get the `.img.gz`).
2. Flash it with [Raspberry Pi Imager](https://www.raspberrypi.com/software/) (Choose OS → Use custom) or [balenaEtcher](https://etcher.balena.io/). Both take the `.img.gz` directly.
3. Take the muOS card out, put this card in the same slot (the one muOS boots from), and press power.
4. What you should see: kernel messages, then a status screen ("Pockimusi appliance image: Step 2"). The buttons don't do anything yet. **Hold power for about 10 s to turn it off.**
5. Put the card in your PC. Open the `POCKIMUSI` drive and send `logs/boot.txt`.

If the screen stays black: wait 30 s, hold power to turn off, and check the card on a PC anyway. If `logs/boot.txt` is there, the system booted and only the display is missing.

## Step 1: measure the boot and take stock of the device (under muOS)

### A. Time the boot (stopwatch, 3 runs)

Use a Pockimusi build from `main` from PR 69 on (the `latest-build` release has it): it logs a `boot timeline` line to `ports/pockimusi/log.txt`.
Set muOS to start Pockimusi without menus if you can (muOS can auto-launch a content item at boot). If not, go through the menus as fast as you can, and say so in the notes.

For each run, from fully off:

1. Start the stopwatch when you press power.
2. Write down the time when the first logo appears, when the muOS menu appears, and when Pockimusi becomes playable.
3. Copy the `[Pockimusi] boot timeline: ...` line from `ports/pockimusi/log.txt`. It ends with how many seconds after power-on (kernel start, really) the app became playable. `log.txt` is overwritten on every launch, so copy it after each run.

The stopwatch time minus that number is roughly what the boot ROM and boot loader take.

### B. Take stock of the hardware (over SSH, ~1 minute)

Copy `image/tools/inventory.sh` to the device (for example into the SD card's root or `/tmp`), then:

```sh
sh inventory.sh        # parts list, live device tree, boot timing, first 16 MiB of the card
sh inventory.sh keys   # then press every button when asked (20 s per input device)
```

Each run writes `inventory-<date>.tar.gz` next to the script. Copy both off the device (scp, or read the card on a PC) and share them with the stopwatch notes.
The script only reads: it changes nothing on the device.

## Step 3: Pockimusi on the card

The image now boots straight into Pockimusi: Mesa (Panfrost) + SDL2 on KMS/DRM, LÖVE 11.5 (`package/love`), ALSA, and the `Pockimusi.love` from this repo built in.

- **Update the app:** copy a newer `Pockimusi.love` to the root of the `POCKIMUSI` drive. It wins over the built-in one.
- **Saves:** `POCKIMUSI/conf/love/pockimusi/`.
- **Power button:** Pockimusi saves, then the device turns off. Quitting from the app turns it off too.
- **Logs:** `POCKIMUSI/logs/boot.txt` (system) and `POCKIMUSI/logs/pockimusi.txt` (the app's output). If the app crashes, the end of its log stays on screen for 20 s before the device turns off.

## Step 4: system keys and speed

- **Buttons** are mapped by position (bottom/right/top/left = B/A/X/Y on the case), with an SDL patch so the button-only gamepad counts as a joystick without udev (`patches/sdl2`).
- **`pocki-powerd`** (`package/pocki-powerd`) handles the system keys without taking them from the app:
  - Power: Pockimusi saves, then the device turns off.
  - Volume up/down: one step of `Line Out` (0–31).
  - Menu + volume: screen brightness in 10 % steps.
  - Battery at 3 % or less while not charging: saves and turns off.
  - Volume and brightness are kept in `POCKIMUSI/conf/system.txt`. Its log is `POCKIMUSI/logs/powerd.txt`.
- **Shader cache:** Mesa keeps compiled shaders in `POCKIMUSI/cache/mesa`, so boots after the first skip shader compiles.
