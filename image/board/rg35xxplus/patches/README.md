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
- `linux/40005-drm-panel-mipi-power-up-in-the-background.patch`: the panel's two 120 ms waits (sleep exit, backlight) no longer hold up the rest of the boot.
