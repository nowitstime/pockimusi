# RG35XX Plus inventory (under muOS)

Collected 2026-12-09 with `image/tools/inventory.sh` on the user's device. Raw output (including the live device tree and the first 16 MiB of the card) is kept out of the repo because it contains vendor binaries.

## System

| | |
| :-- | :-- |
| SoC | Allwinner H700 (reports `allwinner,h616` / `sun50iw9p1`), 4× Cortex-A53 up to 1.8 GHz |
| RAM | 1 GB |
| Boot loader | Vendor U-Boot 2018.05 (built 2025-12-25) |
| Kernel | Vendor Linux 4.9.170, `quiet loglevel=3` |
| OS | MustardOS 2606.0 (ANDROMEDA), BusyBox 1.36.1 (its `tar` has no `-z`) |
| Card layout | GPT, Android style: `spare` (exFAT, 8 MiB), `boot-resource` (FAT, 32 MiB, mounted `/mnt/boot`), `env` (16 MiB), `boot` (64 MiB, kernel image), `rootfs` (ext4, 8 GiB), `roms` (exFAT, rest, mounted `/mnt/mmc`) |
| Kernel modules | `mali_kbase`, `8821cs` (Wi-Fi), `rtl_btlpm` (Bluetooth) |

## Boot timing (first look)

- The kernel is done and frees init memory at **1.65 s** after kernel start. The ext4 rootfs is mounted at 1.68 s. The vendor kernel is already fairly quick.
- The dmesg ring buffer had overflowed, so the first 1.5 s of messages are gone. Wi-Fi SDIO retries fill it.
- muOS then starts a lot of services: PipeWire + WirePlumber, Bluetooth (`rtk_hciattach`, `bluetoothd`), Wi-Fi (`wpa_supplicant`, `dhcpcd`), Dropbear, mDNS, a web server, `chronyd`, `haveged`, USB gadget + MTP, and many shell watchers. None of them are needed by Pockimusi.
- Stopwatch (3 runs, all within ~1 s of each other): **logo at 4 s, muOS menu at 23 s, playing at 30 s** (about 1 s of that is pressing through menus at full speed). Pockimusi itself: `loaded in 0.23s`, native init 9.8 ms.
- So roughly: boot ROM + U-Boot + kernel ≈ 4–6 s, muOS start-up ≈ 17–19 s, menus ≈ 6 s, the app < 0.5 s. The `boot timeline` line didn't appear in the copied log, so the exact boot loader / kernel split is still an estimate.
- **Target for the image: ≤ 6 s power-on to playing, stretch 4 s.** That's mainline U-Boot (~1 s) + a trimmed kernel (~1.5–2 s) + one init script + the app (~0.5 s).

## Display and GPU

- **fbdev only, no DRM**: `/dev/fb0`, 640×480 @ 60 Hz, 32 bpp, double height virtual (640×960) for page flipping. `/sys/class/drm` is empty.
- GPU: Mali-G31 through `mali_kbase` + `/dev/mali0`, with an fbdev `libmali.so` providing `libEGL` / `libGLESv2`. SDL 2.28.5.
- Panel: `lcd_driver_name = "fog_fj035fhd05_v1"`, kernel cmdline `lcd_type=old`. This is the **original RG35XX Plus panel**, not the Rev6 (`YLM-LBV0345001H-V2`) panel. Mainline's `nv3052c` driver covers the RG35XX family panels; which compatible matches this unit is to be confirmed in Step 2.
- Panel timing from the vendor DT: dclk 25 MHz, ht 792, hbp 46, hspw 20, vt 526, vbp 16, vspw 4.
- Backlight: PWM channel 0, 50 kHz, inverted polarity, default level 50. No `/sys/class/backlight` device: the vendor display driver handles it.

## Input

| Device | What it is |
| :-- | :-- |
| `event0` `axp2202-pek` | Power button on the PMIC: `KEY_POWER` |
| `event1` `muOS-Input-Source` | The real buttons: `gpio-keys-polled` in the device tree (D-pad as `ABS_HAT0X/Y`, A/B/X/Y as `BTN_SOUTH/EAST/NORTH/WEST`, Start, Select, …). muOS grabs it |
| `event3` `muOS-Keys` | muOS's virtual gamepad that re-exposes the buttons: `BTN_SOUTH/EAST/NORTH/WEST`, `BTN_TL/TR/TL2/TR2`, `BTN_SELECT/START/MODE`, `KEY_VOLUMEUP/DOWN`, `ABS_HAT0X/Y` |

On the image, the buttons come straight from `gpio-keys` (mainline device tree) and the power key from the PMIC driver. No muOS remapping layer is needed.

## Audio

- Card 0 `audiocodec`: the SoC's built-in codec (headphones + speaker). Card 2 is HDMI.
- One mixer control that matters: `Master Playback Volume`, 0–65536 (muOS had it at 41943, about 64 %).
- muOS routes the ALSA default through PipeWire. The image will use plain ALSA.

## Power

- PMIC **AXP2202** (mainline calls this family AXP717) on I²C bus 5: battery (`axp2202-battery`, 3000 mAh design, capacity and voltage readable), USB power, and the power key.
- RTC `pcf8563` on I²C 5. CPU governors: interactive, conservative, ondemand, userspace, powersave, performance, schedutil; 288 MHz–1.8 GHz. muOS idles at `powersave` / 288 MHz.

## Still to collect

1. Optional: the `boot timeline` line, read over SSH while Pockimusi is open, to split boot loader vs kernel time.
2. A `keys` capture that includes the D-pad and shoulder buttons (only Start, Menu, A, B, Select and volume were pressed in the first capture). Low priority: the device tree already lists them.
