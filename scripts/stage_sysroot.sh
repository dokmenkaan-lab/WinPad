#!/bin/bash
set -euo pipefail

# Copies the cached UTM sysroot into Vendor/Sysroot, keeping only ARM64 QEMU
# (qemu-aarch64-softmmu + swtpm.0 + shared frameworks + UEFI firmware).
SRC="${1:?Usage: stage_sysroot.sh <path-to-sysroot-ios-arm64>}"
DST="Vendor/Sysroot"

rm -rf "$DST"
mkdir -p "$DST/Frameworks" "$DST/include" "$DST/lib" "$DST/qemu"

cp -a "$SRC/include/"* "$DST/include/"
cp -a "$SRC/lib/"* "$DST/lib/"
cp -a "$SRC/share/qemu/"* "$DST/qemu/"

for fw in "$SRC/Frameworks/"*.framework; do
  name="$(basename "$fw")"
  case "$name" in
    qemu-aarch64-softmmu.framework)
      cp -a "$fw" "$DST/Frameworks/"
      ;;
    qemu-*.framework)
      # Skip unused guest architectures (x86_64, ppc, riscv, sparc, etc.)
      ;;
    *)
      cp -a "$fw" "$DST/Frameworks/"
      ;;
  esac
done

echo "Staged frameworks:"
ls -1 "$DST/Frameworks"
