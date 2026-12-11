# Patches

Taken from ROCKNIX (https://github.com/ROCKNIX/distribution, GPL-2.0),
commit 0f1d94dfd7b871a1ba0ca9f3fe3f90e952739558 (2026-12-09), which runs
Linux 7.3.5 and U-Boot v2026.01 on the H700 handhelds.

- `linux/1*`: `projects/ROCKNIX/packages/linux/patches/mainline/` (minus the RTL8733BU Bluetooth patch)
- `linux/2*`: `projects/ROCKNIX/devices/H700/patches/linux/`, minus `0140` (switches the
  buttons to ROCKNIX's out-of-tree joypad driver; the RG35XX Plus has no sticks, so the
  in-tree `gpio-keys` are kept), `0144` (RG35XX H device tree changes that need that joypad) and `0150` (rumble for that joypad)
- `linux/3*`: `projects/ROCKNIX/packages/linux/patches/7.3/99*`
- Dropped since (Step 4.4) because nothing here uses them: `10004` (redirects an `adc-keys`
  code to the ROCKNIX joypad we don't build), `20204` (HDMI sound nodes for ROCKNIX's
  out-of-tree `sunxi-snd-plat-ahub` driver) and `39999` (Rust targets for ROCKNIX's `perf` build)
- `uboot/`: `projects/ROCKNIX/devices/H700/packages/u-boot-DDR4/patches/`

`../linux.config` is ROCKNIX's `devices/H700/linux/linux.aarch64.conf`, `../uboot-lpddr4.config`
is their `u-boot-DDR4/sources/configs/` file, and `../firmware/panels/` comes from their
`linux-firmware/kernel-firmware/extra-firmware/panels/`.
The file prefixes keep ROCKNIX's apply order (mainline, then device, then version patches). Buildroot applies patches with no fuzz, so the ones that needed fuzz were refreshed against 7.3.5 (same changes, new line offsets).

## Our own patches

- `linux/40001-mfd-axp20x-axp717-power-off.patch`: mainline powers the PMIC off through `AXP20X_OFF_CTRL` (0x32), which the AXP717 doesn't have, so the device stayed on after `poweroff`. The AXP717's power-off bit is 0x27 bit 0 (what U-Boot uses).
- `linux/40002-asoc-sun4i-codec-shorten-speaker-power-up-wait.patch`: shortens `sun4i_codec_spk_event()`'s 700 ms speaker power-up sleep to 20 ms so opening audio at boot (and unplugging headphones) doesn't stall for 0.7 s.
- `linux/40003-arm64-dts-rg35xx-2024-keep-cldo1-on-for-the-headphone-jack.patch`: keeps `reg_cldo1` (`vcc-spkr-amp`) always on and drops `allwinner,pa-supply` from `&codec`; turning `cldo1` off with the Speaker path (ROCKNIX `20163`) also silenced the headphone jack and added a 100 ms `SUN4I_CODEC_PA_SETTLE_MS` sleep on open and plug/unplug. The PA GPIO still switches the speaker amplifier.
- `linux/40004-arm64-dts-rg35xx-plus-disable-unused-wifi-bt.patch`: sets `status = "disabled"` on `&mmc1` (RTL8821CS SDIO Wi-Fi) and `&uart1` (Bluetooth) in `rg35xx-plus.dts`, keeping `reg_cldo4` (3.3 V Wi-Fi rail) off and skipping the 200 ms `wifi_pwrseq` delay and SDIO probe at boot.
- `linux/40005-arm64-dts-rg35xx-2024-lower-gpu-min-opp.patch`: adds 216 MHz and 312 MHz OPPs (at the existing 900 mV floor) below 420 MHz in `gpu_opp_table` so Panfrost devfreq can clock down for 640×480 2D rendering.
