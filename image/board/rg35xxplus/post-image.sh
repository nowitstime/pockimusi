#!/bin/sh
# Files for the POCKIMUSI data partition, then build the SD card image
set -e
BOARD_DIR=$(dirname "$0")
cp "$BOARD_DIR/data/README.txt" "$BINARIES_DIR/README.txt"
# U-Boot boot script. Made here rather than by the host-uboot-tools package,
# so a boot.cmd change needs no package rebuild (CI's fast assemble job).
"$HOST_DIR/bin/mkimage" -C none -A arm64 -T script -d "$BOARD_DIR/boot.cmd" "$BINARIES_DIR/boot.scr" > /dev/null
# LZ4-compressed kernel (frame format, which U-Boot's booti unpacks): about
# half the bytes for U-Boot to read off the card, and LZ4 unpacks in ~30 ms.
# The plain Image stays on the card as boot.cmd's fallback.
"$HOST_DIR/bin/lz4" -9 -f -q "$BINARIES_DIR/Image" "$BINARIES_DIR/Image.lz4"
# The direct-boot card's boot loader area: SPL, TF-A and the kernel, no U-Boot
# (an experiment, see direct-boot/README.md)
sh "$BOARD_DIR/direct-boot/mkdirect.sh" "$BINARIES_DIR/direct.bin"
exec support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"
