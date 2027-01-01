#!/usr/bin/env bash
#
# test-auto-update.sh
#
# Simulates an Unraid OS upgrade (7.4.1 -> 7.4.2) to verify auto-update-recovery.sh:
#   1. Fast-path exits with zero writes when version & patched bzroot already match.
#   2. Detects OS upgrade when stock bzroot replaces patched bzroot and version changes.
#   3. Dynamically patches stock rc.S, appends root:root zstd-cpio overlay, updates bzroot.sha256.
#   4. Rebuilds ext4 unraid-recovery.img via /sbin/mke2fs -d and verifies contents via debugfs.
#   5. Re-adds Recovery Mode to syslinux.cfg if overwritten by upgrade.
#   6. Emits Unraid WebGUI notification.
#   7. Second boot on 7.4.2 hits fast-path with zero writes.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUTO_UPDATE="${SCRIPT_DIR}/auto-update-recovery.sh"
PAYLOAD="${SCRIPT_DIR}/recovery-payload.sh"
STOCK_RCS="/home/antigravity/unraid-work/bzroot-fs/etc/rc.d/rc.S"

PASS=0
FAIL=0
pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

SB_BOOT="$TMP_ROOT/boot"
mkdir -p "$SB_BOOT/recovery" "$SB_BOOT/syslinux" "$SB_BOOT/config"
cp "$AUTO_UPDATE" "$SB_BOOT/recovery/auto-update-recovery.sh"
cp "$PAYLOAD" "$SB_BOOT/recovery/recovery-payload.sh"
chmod +x "$SB_BOOT/recovery/auto-update-recovery.sh"

# Mock Unraid notify script
NOTIFY_LOG="$TMP_ROOT/notify.log"
MOCK_NOTIFY="$TMP_ROOT/notify"
cat > "$MOCK_NOTIFY" <<EOF
#!/bin/bash
echo "\$*" >> "$NOTIFY_LOG"
EOF
chmod +x "$MOCK_NOTIFY"

# Build a miniature realistic stock bzroot (microcode cpio + zstd-compressed cpio with REAL stock rc.S)
build_mini_stock_bzroot() {
  local OUT="$1"
  local VER="$2"
  local MICRO="$TMP_ROOT/micro_stage"
  local ROOTFS="$TMP_ROOT/rootfs_stage"
  rm -rf "$MICRO" "$ROOTFS"
  mkdir -p "$MICRO/kernel/x86/microcode" "$ROOTFS/etc/rc.d"
  echo "MICROCODE_DATA" > "$MICRO/kernel/x86/microcode/AuthenticAMD.bin"
  cp "$STOCK_RCS" "$ROOTFS/etc/rc.d/rc.S"
  chmod 0755 "$ROOTFS/etc/rc.d/rc.S"
  echo "version=\"$VER\"" > "$ROOTFS/etc/unraid-version"

  (cd "$MICRO" && find . | cpio -o -H newc -R 0:0 --quiet) > "$OUT"
  # Align microcode cpio to 512 bytes like Unraid
  local SZ
  SZ="$(stat -c %s "$OUT")"
  local PAD=$(( (512 - (SZ % 512)) % 512 ))
  [[ "$PAD" -gt 0 ]] && dd if=/dev/zero bs=1 count="$PAD" status=none >> "$OUT"
  (cd "$ROOTFS" && find . | cpio -o -H newc -R 0:0 --quiet | zstd -q) >> "$OUT"
}

echo "=== 1. Setting up simulated Unraid 7.4.1 -> 7.4.2 upgrade ==="
build_mini_stock_bzroot "$SB_BOOT/bzroot" "7.4.2"
for F in bzimage bzroot-gui bzmodules bzfirmware; do
  echo "UNRAID_7.4.2_${F}" > "$SB_BOOT/$F"
done
for F in bzimage bzroot bzroot-gui bzmodules bzfirmware; do
  sha256sum "$SB_BOOT/$F" | awk '{print $1}' > "$SB_BOOT/$F.sha256"
done

# Stock syslinux.cfg without Recovery Mode (simulating syslinux overwrite)
cat > "$SB_BOOT/syslinux/syslinux.cfg" <<'EOF'
default menu.c32
label Unraid OS
  menu default
  kernel /bzimage
  append initrd=/bzroot
label Memtest86+
  kernel /memtest
EOF

# Existing recovery state is still 7.4.1
echo "7.4.1" > "$SB_BOOT/recovery/version"
echo "0000000000000000000000000000000000000000000000000000000000000000" > "$SB_BOOT/recovery/patched_bzroot.sha256"
echo 'version="7.4.2"' > "$TMP_ROOT/unraid-version"

ORIG_SHA="$(cat "$SB_BOOT/bzroot.sha256")"

echo "=== 2. Running auto-update-recovery.sh on first 7.4.2 boot ==="
UNRAID_BOOT_DIR="$SB_BOOT" \
UNRAID_VER_FILE="$TMP_ROOT/unraid-version" \
UNRAID_NOTIFY_BIN="$MOCK_NOTIFY" \
  "$SB_BOOT/recovery/auto-update-recovery.sh" || {
    echo "auto-update.log:"
    cat "$SB_BOOT/recovery/auto-update.log" 2>/dev/null || true
    exit 1
  }

NEW_SHA="$(cat "$SB_BOOT/bzroot.sha256")"
[[ "$NEW_SHA" != "$ORIG_SHA" ]] \
  && pass "bzroot was patched and bzroot.sha256 updated" \
  || fail "bzroot.sha256 did not change"

ACTUAL_SHA="$(sha256sum "$SB_BOOT/bzroot" | awk '{print $1}')"
[[ "$ACTUAL_SHA" == "$NEW_SHA" ]] \
  && pass "Patched bzroot matches updated bzroot.sha256" \
  || fail "Patched bzroot does not match bzroot.sha256"

# Verify appended overlay inside patched bzroot contains valid patched rc.S
python3 - "$SB_BOOT/bzroot" <<'PY'
import subprocess, sys
p = sys.argv[1]
data = open(p, "rb").read()
magic = b"\x28\xb5\x2f\xfd"
pos = data.rfind(magic)
assert pos > 0
out = subprocess.check_output(
    ["bash", "-c", f"tail -c +{pos+1} '{p}' | zstd -dc | cpio -i --to-stdout etc/rc.d/rc.S 2>/dev/null"],
    text=True
)
assert "bzcheck_and_recover" in out and "unraidrecover)" in out
PY
pass "Appended bzroot overlay contains dynamically patched rc.S"

# Verify ext4 recovery image contents via debugfs
IMG_FS="$(/sbin/blkid -c /dev/null -s TYPE -o value "$SB_BOOT/recovery/unraid-recovery.img")"
[[ "$IMG_FS" == "ext4" ]] \
  && pass "Rebuilt unraid-recovery.img is valid ext4" \
  || fail "Expected ext4, got '$IMG_FS'"

IMG_VER="$(/sbin/debugfs -R "cat version" "$SB_BOOT/recovery/unraid-recovery.img" 2>/dev/null | tr -d ' \r\n')"
[[ "$IMG_VER" == "7.4.2" ]] \
  && pass "Recovery image version stamp updated to 7.4.2" \
  || fail "Expected version 7.4.2, got '$IMG_VER'"

IMG_LS="$(/sbin/debugfs -R "ls -l" "$SB_BOOT/recovery/unraid-recovery.img" 2>/dev/null)"
for F in bzimage bzimage.sha256 bzroot bzroot.sha256 bzroot-gui bzroot-gui.sha256 bzmodules bzmodules.sha256 bzfirmware bzfirmware.sha256; do
  grep -qw "$F" <<< "$IMG_LS" || fail "Missing $F in ext4 recovery image"
done
pass "All 10 boot + sha256 files verified inside rebuilt ext4 unraid-recovery.img"

grep -q "unraidrecover" "$SB_BOOT/syslinux/syslinux.cfg" \
  && pass "Recovery Mode entry automatically restored in syslinux.cfg" \
  || fail "Recovery Mode entry missing from syslinux.cfg"

grep -q "Unraid 7.4.2" "$NOTIFY_LOG" \
  && pass "WebGUI notification sent for Unraid 7.4.2" \
  || fail "WebGUI notification not sent"

echo "=== 3. Running auto-update-recovery.sh on second 7.4.2 boot (fast-path check) ==="
MTIME_BEFORE="$(stat -c %Y.%N "$SB_BOOT/recovery/unraid-recovery.img")"
LOG_LINES_BEFORE="$(wc -l < "$SB_BOOT/recovery/auto-update.log")"

UNRAID_BOOT_DIR="$SB_BOOT" \
UNRAID_VER_FILE="$TMP_ROOT/unraid-version" \
UNRAID_NOTIFY_BIN="$MOCK_NOTIFY" \
  "$SB_BOOT/recovery/auto-update-recovery.sh"

MTIME_AFTER="$(stat -c %Y.%N "$SB_BOOT/recovery/unraid-recovery.img")"
LOG_LINES_AFTER="$(wc -l < "$SB_BOOT/recovery/auto-update.log")"
[[ "$MTIME_BEFORE" == "$MTIME_AFTER" && "$LOG_LINES_BEFORE" == "$LOG_LINES_AFTER" ]] \
  && pass "Second boot took fast-path with zero writes" \
  || fail "Second boot unexpectedly rewrote files"

echo ""
echo "=== Auto-Update Summary: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
