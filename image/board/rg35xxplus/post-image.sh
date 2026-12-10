#!/bin/sh
# Files for the POCKIMUSI data partition, then build the SD card image
set -e
BOARD_DIR=$(dirname "$0")
cp "$BOARD_DIR/data/README.txt" "$BINARIES_DIR/README.txt"
# LZ4-compressed kernel (frame format, which U-Boot's booti unpacks): about
# half the bytes for U-Boot to read off the card, and LZ4 unpacks in ~30 ms.
# The plain Image stays on the card as boot.cmd's fallback.
"$HOST_DIR/bin/lz4" -9 -f -q "$BINARIES_DIR/Image" "$BINARIES_DIR/Image.lz4"
exec support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"
