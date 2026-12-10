#!/bin/sh
# $1 = target dir. Mount points the init script needs on the read-only rootfs.
set -e
mkdir -p "$1/mnt/POCKIMUSI" "$1/proc" "$1/sys" "$1/dev" "$1/tmp" "$1/run"
