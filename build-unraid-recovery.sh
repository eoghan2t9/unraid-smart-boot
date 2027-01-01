#!/usr/bin/env bash
#
# build-unraid-recovery.sh
#
# Patches an official Unraid release ZIP with Smart Boot Recovery:
#   1. Appends a tiny root:root zstd-cpio overlay for /etc/rc.d/rc.S onto bzroot
#      (zero modification to original permissions, setuid bits, or /dev nodes).
#   2. Updates bzroot.sha256 to match the patched bzroot.
#   3. Builds /recovery/unraid-recovery.img (SquashFS) containing clean copies of
#      all boot files, their .sha256 files, and the OS version stamp.
#   4. Copies /recovery/bzimage and /recovery/bzroot and adds a "Recovery Mode"
#      entry to syslinux/syslinux.cfg for severe kernel/initramfs corruption.
#
# Usage:
#   ./build-unraid-recovery.sh <unRAIDServer-X.Y.Z-x86_64.zip> [output_dir]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCHED_RCS="${SCRIPT_DIR}/rc.S"
PATCHED_SYSLINUX="${SCRIPT_DIR}/syslinux.cfg"

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <unRAIDServer-X.Y.Z-x86_64.zip> [output_dir]" >&2
  exit 1
fi

INPUT_ZIP="$(realpath "$1")"
OUTPUT_DIR="${2:-${SCRIPT_DIR}/dist}"

for cmd in unzip zstd cpio mksquashfs unsquashfs sha256sum python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required tool '$cmd' not found in PATH." >&2
    exit 1
  fi
done

if [[ ! -f "$INPUT_ZIP" ]]; then
  echo "ERROR: Input ZIP not found: $INPUT_ZIP" >&2
  exit 1
fi

if [[ ! -f "$PATCHED_RCS" ]]; then
  echo "ERROR: Patched rc.S not found at: $PATCHED_RCS" >&2
  exit 1
fi

bash -n "$PATCHED_RCS"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "==> [1/6] Extracting $(basename "$INPUT_ZIP")..."
rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
unzip -q "$INPUT_ZIP" -d "$OUTPUT_DIR"

echo "==> [2/6] Detecting Unraid version from bzroot..."
UNRAID_VER="$(python3 - "$OUTPUT_DIR/bzroot" <<'PY'
import subprocess, sys, re
p = sys.argv[1]
with open(p, "rb") as f:
    data = f.read()
idx = data.find(b"TRAILER!!!")
pos = idx + len(b"TRAILER!!!")
while pos < len(data) and data[pos] == 0:
    pos += 1
proc = subprocess.run(
    ["bash", "-c", f"tail -c +{pos+1} '{p}' | zstd -dc | cpio -i --to-stdout etc/unraid-version 2>/dev/null"],
    capture_output=True, text=True
)
m = re.search(r'version="([^"]+)"', proc.stdout)
print(m.group(1) if m else "")
PY
)"
if [[ -z "$UNRAID_VER" ]]; then
  echo "ERROR: Could not detect Unraid version from bzroot." >&2
  exit 1
fi
echo "    Detected Unraid version: $UNRAID_VER"

echo "==> [3/6] Building root:root cpio+zstd overlay for /etc/rc.d/rc.S..."
OVERLAY_ROOT="$WORK_DIR/overlay"
mkdir -p "$OVERLAY_ROOT/etc/rc.d"
cp "$PATCHED_RCS" "$OVERLAY_ROOT/etc/rc.d/rc.S"
chmod 0755 "$OVERLAY_ROOT/etc" "$OVERLAY_ROOT/etc/rc.d" "$OVERLAY_ROOT/etc/rc.d/rc.S"

OVERLAY_ZST="$WORK_DIR/rcS-overlay.cpio.zst"
(
  cd "$OVERLAY_ROOT"
  printf 'etc\netc/rc.d\netc/rc.d/rc.S\n' | cpio -o -H newc -R 0:0 --quiet | zstd -19 -q -o "$OVERLAY_ZST"
)

# Pad original bzroot to a 4-byte boundary (if needed) and append the overlay stream
BZROOT_SIZE="$(stat -c %s "$OUTPUT_DIR/bzroot")"
PAD_BYTES=$(( (4 - (BZROOT_SIZE % 4)) % 4 ))
if [[ "$PAD_BYTES" -gt 0 ]]; then
  dd if=/dev/zero bs=1 count="$PAD_BYTES" status=none >> "$OUTPUT_DIR/bzroot"
fi
cat "$OVERLAY_ZST" >> "$OUTPUT_DIR/bzroot"

# Update bzroot.sha256 (Unraid format: 64-char hash + newline)
sha256sum "$OUTPUT_DIR/bzroot" | awk '{print $1}' > "$OUTPUT_DIR/bzroot.sha256"
echo "    Patched bzroot SHA256: $(cat "$OUTPUT_DIR/bzroot.sha256")"

echo "==> [4/6] Building /recovery/unraid-recovery.img (SquashFS)..."
IMG_STAGE="$WORK_DIR/img-stage"
mkdir -p "$IMG_STAGE" "$OUTPUT_DIR/recovery"

for F in bzimage bzroot bzroot-gui bzmodules bzfirmware; do
  cp "$OUTPUT_DIR/$F" "$IMG_STAGE/$F"
  cp "$OUTPUT_DIR/$F.sha256" "$IMG_STAGE/$F.sha256"
done
echo "$UNRAID_VER" > "$IMG_STAGE/version"

# -noD -noI -noF -noX skips redundant recompression of already-compressed bz* files
mksquashfs "$IMG_STAGE" "$OUTPUT_DIR/recovery/unraid-recovery.img" \
  -noD -noI -noF -noX -all-root -noappend -quiet

sha256sum "$OUTPUT_DIR/recovery/unraid-recovery.img" | awk '{print $1}' > "$OUTPUT_DIR/recovery/unraid-recovery.img.sha256"
echo "    Recovery image size: $(du -h "$OUTPUT_DIR/recovery/unraid-recovery.img" | awk '{print $1}')"

echo "==> [5/6] Installing fallback Recovery Mode kernel/initrd, auto-updater, and syslinux.cfg..."
cp "$OUTPUT_DIR/bzimage" "$OUTPUT_DIR/recovery/bzimage"
cp "$OUTPUT_DIR/bzroot" "$OUTPUT_DIR/recovery/bzroot"
echo "$UNRAID_VER" > "$OUTPUT_DIR/recovery/version"
cp "$OUTPUT_DIR/bzroot.sha256" "$OUTPUT_DIR/recovery/patched_bzroot.sha256"

if [[ -f "${SCRIPT_DIR}/auto-update-recovery.sh" && -f "${SCRIPT_DIR}/recovery-payload.sh" ]]; then
  cp "${SCRIPT_DIR}/auto-update-recovery.sh" "$OUTPUT_DIR/recovery/auto-update-recovery.sh"
  cp "${SCRIPT_DIR}/recovery-payload.sh" "$OUTPUT_DIR/recovery/recovery-payload.sh"
  chmod 0755 "$OUTPUT_DIR/recovery/auto-update-recovery.sh"
fi

if [[ -f "$OUTPUT_DIR/config/go" ]] && ! grep -q "auto-update-recovery.sh" "$OUTPUT_DIR/config/go"; then
  cat >> "$OUTPUT_DIR/config/go" <<'EOF'

# Smart Boot Recovery: auto-rebuild recovery image after Unraid OS updates
[ -f /boot/recovery/auto-update-recovery.sh ] && /bin/bash /boot/recovery/auto-update-recovery.sh &
EOF
fi

if [[ -f "$PATCHED_SYSLINUX" ]]; then
  cp "$PATCHED_SYSLINUX" "$OUTPUT_DIR/syslinux/syslinux.cfg"
fi

if [[ -f "${SCRIPT_DIR}/theme/bios/vesamenu.c32" ]]; then
  mkdir -p "$OUTPUT_DIR/recovery/theme/bios"
  cp "${SCRIPT_DIR}/theme/bios/vesamenu.c32" "$OUTPUT_DIR/syslinux/vesamenu.c32"
  cp "${SCRIPT_DIR}/theme/bios/vesamenu.c32" "$OUTPUT_DIR/recovery/theme/bios/vesamenu.c32"
fi
if [[ -f "${SCRIPT_DIR}/theme/efi64/vesamenu.c32" ]]; then
  mkdir -p "$OUTPUT_DIR/recovery/theme/efi64"
  cp "${SCRIPT_DIR}/theme/efi64/vesamenu.c32" "$OUTPUT_DIR/EFI/boot/vesamenu.c32"
  cp "${SCRIPT_DIR}/theme/efi64/vesamenu.c32" "$OUTPUT_DIR/recovery/theme/efi64/vesamenu.c32"
fi
if [[ -f "${SCRIPT_DIR}/theme/unraid-splash.png" ]]; then
  mkdir -p "$OUTPUT_DIR/recovery/theme"
  cp "${SCRIPT_DIR}/theme/unraid-splash.png" "$OUTPUT_DIR/syslinux/unraid-splash.png"
  cp "${SCRIPT_DIR}/theme/unraid-splash.png" "$OUTPUT_DIR/recovery/theme/unraid-splash.png"
fi
if [[ -f "$PATCHED_SYSLINUX" ]]; then
  mkdir -p "$OUTPUT_DIR/recovery/theme"
  awk '/^label /{exit} {print}' "$PATCHED_SYSLINUX" > "$OUTPUT_DIR/recovery/theme/theme-header.cfg"
fi

echo "==> [6/6] Verifying all boot file checksums and recovery image..."
for F in bzimage bzroot bzroot-gui bzmodules bzfirmware; do
  ACTUAL="$(sha256sum "$OUTPUT_DIR/$F" | awk '{print $1}')"
  EXPECTED="$(cat "$OUTPUT_DIR/$F.sha256" | tr -d ' \r\n')"
  if [[ "$ACTUAL" != "$EXPECTED" ]]; then
    echo "ERROR: Checksum verification failed for $F!" >&2
    exit 1
  fi
done

# Verify recovery image lists all expected files
IMG_CONTENTS="$(unsquashfs -ls "$OUTPUT_DIR/recovery/unraid-recovery.img")"
for F in version bzimage bzimage.sha256 bzroot bzroot.sha256 bzroot-gui bzroot-gui.sha256 bzmodules bzmodules.sha256 bzfirmware bzfirmware.sha256; do
  if ! grep -q "squashfs-root/$F$" <<< "$IMG_CONTENTS"; then
    echo "ERROR: Missing $F inside unraid-recovery.img!" >&2
    exit 1
  fi
done

echo ""
echo "SUCCESS! Smart Boot Recovery build complete for Unraid $UNRAID_VER."
echo "Output directory: $OUTPUT_DIR"
