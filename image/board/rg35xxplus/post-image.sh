#!/bin/sh
# Files for the POCKIMUSI data partition, then build the SD card image
set -e
BOARD_DIR=$(dirname "$0")
cp "$BOARD_DIR/data/README.txt" "$BINARIES_DIR/README.txt"
exec support/scripts/genimage.sh -c "$BOARD_DIR/genimage.cfg"
