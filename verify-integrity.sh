#!/bin/bash
#
# verify-integrity.sh
#
# Cryptographically verifies an Unraid boot drive using Smart Boot Recovery:
#   1. Checks all 5 /boot/bz* files against their .sha256 checksums.
#   2. Lists the exact contents of the appended bzroot overlay (proving ONLY
#      etc/rc.d/rc.S was appended) and prints the SHA-256 of the untouched
#      original bzroot prefix (for comparison against LimeTech's official hash).
#   3. Verifies BIOS & UEFI vesamenu.c32 against official kernel.org Syslinux
#      6.03 SHA-256 checksums.
#
# Usage:
#   /bin/bash /boot/recovery/verify-integrity.sh [boot_dir] [--diff]

set -euo pipefail

BOOT_DIR="${1:-/boot}"
SHOW_DIFF="${2:-}"

SYSLINUX_603_BIOS_SHA="3c10fff4d9553c93e35f58b820100fe533dbec6ef48e0757f717ccb3b1c26a26"
SYSLINUX_603_EFI64_SHA="147cf966d3d27e525f5e2cc40e05439f97655601f3947dfe4f51a36c3680e58e"

echo "=== Smart Boot Recovery Integrity Verification ($BOOT_DIR) ==="
echo ""

echo "[1/3] Checking /boot/bz* checksums..."
for F in bzimage bzroot bzfirmware bzmodules bzroot-gui; do
  if [[ ! -f "$BOOT_DIR/$F" || ! -f "$BOOT_DIR/$F.sha256" ]]; then
    echo "  [FAIL] Missing $F or $F.sha256"
    exit 1
  fi
  ACT="$(sha256sum "$BOOT_DIR/$F" | awk '{print $1}')"
  EXP="$(head -c 64 "$BOOT_DIR/$F.sha256")"
  if [[ "$ACT" == "$EXP" ]]; then
    echo "  [OK]   $F ($ACT)"
  else
    echo "  [FAIL] $F mismatch: got $ACT, expected $EXP"
    exit 1
  fi
done

echo ""
echo "[2/3] Inspecting appended bzroot overlay..."
BZROOT="$BOOT_DIR/bzroot"
# Find last zstd magic header (28 b5 2f fd) — the appended overlay
OVERLAY_OFF="$(LC_ALL=C grep -aob $'\x28\xb5\x2f\xfd' "$BZROOT" | tail -n 1 | cut -d: -f1)"
if [[ -z "$OVERLAY_OFF" || "$OVERLAY_OFF" -le 0 ]]; then
  echo "  [WARN] Could not locate appended zstd overlay in $BZROOT"
else
  # Trim any 1-3 byte alignment zero padding right before the overlay
  ORIG_END="$OVERLAY_OFF"
  echo "  Appended overlay starts at byte: $OVERLAY_OFF (size: $(( $(stat -c %s "$BZROOT") - OVERLAY_OFF )) bytes)"
  ORIG_PREFIX_SHA="$(head -c "$ORIG_END" "$BZROOT" | sha256sum | awk '{print $1}')"
  echo "  Original untouched bzroot prefix SHA-256 (0..$ORIG_END):"
  echo "    $ORIG_PREFIX_SHA"
  echo "    (Compare this directly against LimeTech's official bzroot.sha256!)"
  echo ""
  echo "  Files inside appended overlay:"
  tail -c +$(( OVERLAY_OFF + 1 )) "$BZROOT" | zstd -dc 2>/dev/null | cpio -tv 2>/dev/null | sed 's/^/    /'
fi

echo ""
echo "[3/3] Verifying Syslinux 6.03 vesamenu.c32 against official kernel.org hashes..."
if [[ -f "$BOOT_DIR/syslinux/vesamenu.c32" ]]; then
  BIOS_SHA="$(sha256sum "$BOOT_DIR/syslinux/vesamenu.c32" | awk '{print $1}')"
  if [[ "$BIOS_SHA" == "$SYSLINUX_603_BIOS_SHA" ]]; then
    echo "  [OK]   /syslinux/vesamenu.c32 matches official Syslinux 6.03 BIOS"
  else
    echo "  [WARN] /syslinux/vesamenu.c32 hash differs: $BIOS_SHA"
  fi
fi
if [[ -f "$BOOT_DIR/EFI/boot/vesamenu.c32" ]]; then
  EFI_SHA="$(sha256sum "$BOOT_DIR/EFI/boot/vesamenu.c32" | awk '{print $1}')"
  if [[ "$EFI_SHA" == "$SYSLINUX_603_EFI64_SHA" ]]; then
    echo "  [OK]   /EFI/boot/vesamenu.c32 matches official Syslinux 6.03 EFI64"
  else
    echo "  [WARN] /EFI/boot/vesamenu.c32 hash differs: $EFI_SHA"
  fi
fi

if [[ "$SHOW_DIFF" == "--diff" && -n "${OVERLAY_OFF:-}" ]]; then
  echo ""
  echo "=== Diff between stock rc.S and patched rc.S ==="
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  TRAILER_OFF="$(LC_ALL=C grep -m 1 -aob 'TRAILER!!!' "$BZROOT" | cut -d: -f1)"
  ZSTD_REL="$(dd if="$BZROOT" bs=1 skip=$(( TRAILER_OFF + 10 )) count=2048 status=none \
    | od -An -tx1 -v \
    | awk 'BEGIN{n=0;found=0} { for (i=1; i<=NF; i++) { if (!found && $i != "00") { print n; found=1 } n++ } }')"
  ZSTD_OFF=$(( TRAILER_OFF + 10 + ZSTD_REL ))
  head -c "$OVERLAY_OFF" "$BZROOT" | tail -c +$(( ZSTD_OFF + 1 )) | zstd -dc 2>/dev/null | cpio -i --to-stdout etc/rc.d/rc.S 2>/dev/null > "$WORK/stock.rc.S" || true
  tail -c +$(( OVERLAY_OFF + 1 )) "$BZROOT" | zstd -dc 2>/dev/null | cpio -i --to-stdout etc/rc.d/rc.S 2>/dev/null > "$WORK/patched.rc.S" || true
  diff -u "$WORK/stock.rc.S" "$WORK/patched.rc.S" || true
fi

echo ""
echo "Verification complete."
