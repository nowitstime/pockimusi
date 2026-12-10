#!/bin/sh
# Pack a finished Buildroot output directory into the CI "base" bundle that
# the fast assemble job reuses (.github/workflows/image.yml).
#
#   ci-base-pack.sh <output dir> <bundle.tar.zst>
#
# Keeps host/ (cross toolchain, mksquashfs, genimage, mkimage, fakeroot, lz4),
# target/, staging, images/ and every package's .stamp_* and .files-list*
# files, so `make all` in that directory only redoes target-finalize, the
# rootfs, post-build/post-image and the SD card image: about a minute instead
# of hours. Package build trees (LLVM, Clang, Mesa, Linux... ~20 GB) are left
# out. Must be unpacked at the same absolute path (Buildroot output is not
# relocatable). COMPRESS overrides the compressor (default: zstd).
set -e
OUT=$(cd "$1" && pwd)
case $2 in /*) BUNDLE=$2 ;; *) BUNDLE=$(pwd)/$2 ;; esac   # we cd below
COMPRESS=${COMPRESS:-zstd -T0 -3}
LIST=$(mktemp)
cd "$OUT"
{
  # everything at the top level except build/
  find . -mindepth 1 -maxdepth 1 ! -name build
  # build/: top-level files, Kconfig tools, and each package's dot files
  find build -mindepth 1 -maxdepth 1 -type f
  echo build/buildroot-config
  find build -mindepth 2 -maxdepth 2 -name '.*' ! -path 'build/buildroot-config/*'
} > "$LIST"
# directories in the list are archived recursively, single files as-is
tar -C "$OUT" -I "$COMPRESS" -cf "$BUNDLE" -T "$LIST"
rm -f "$LIST"
ls -la "$BUNDLE"
