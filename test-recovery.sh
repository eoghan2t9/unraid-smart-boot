#!/usr/bin/env bash
#
# test-recovery.sh
#
# End-to-end test suite for Smart Boot Recovery:
#   - Verifies the patched bzroot 3-stream initramfs structure & overlay permissions
#   - Exercises the actual recovery functions from rc.S against a real SquashFS
#     recovery image across 7 failure/recovery scenarios.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RCS_FILE="${SCRIPT_DIR}/rc.S"
DIST_DIR="${1:-${SCRIPT_DIR}/dist-7.4.1}"

PASS=0
FAIL=0

pass() { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }

echo "=== 1. Verifying patched bzroot initramfs overlay structure ==="
if [[ -f "$DIST_DIR/bzroot" ]]; then
  python3 - "$DIST_DIR/bzroot" "$RCS_FILE" <<'PY'
import subprocess, sys, hashlib

bzroot_path, rcs_path = sys.argv[1], sys.argv[2]
with open(bzroot_path, "rb") as f:
    data = f.read()

# Find all zstd frame magic headers (28 b5 2f fd) after microcode TRAILER!!!
idx = data.find(b"TRAILER!!!")
assert idx != -1, "Missing microcode TRAILER!!!"
pos = idx + len(b"TRAILER!!!")
while pos < len(data) and data[pos] == 0:
    pos += 1

# Verify first zstd stream starts at pos
magic = b"\x28\xb5\x2f\xfd"
assert data[pos:pos+4] == magic, f"Expected zstd magic at {pos}"

# Find the overlay zstd stream near the end
overlay_pos = data.rfind(magic)
assert overlay_pos > pos, "Overlay zstd stream not found after main rootfs stream"

# Inspect overlay cpio listing and file contents
listing = subprocess.check_output(
    ["bash", "-c", f"tail -c +{overlay_pos+1} '{bzroot_path}' | zstd -dc | cpio -tv 2>/dev/null"],
    text=True
)
print("  Overlay cpio listing:")
for line in listing.strip().splitlines():
    print("   ", line)
assert "root" in listing and "etc/rc.d/rc.S" in listing and "-rwxr-xr-x" in listing, "Overlay permissions/ownership mismatch"

extracted = subprocess.check_output(
    ["bash", "-c", f"tail -c +{overlay_pos+1} '{bzroot_path}' | zstd -dc | cpio -i --to-stdout etc/rc.d/rc.S 2>/dev/null"]
)
expected = open(rcs_path, "rb").read()
assert extracted == expected, "Extracted rc.S does not match patched rc.S!"
PY
  pass "Patched bzroot contains valid root:root 0755 zstd-cpio overlay matching rc.S"
else
  fail "Patched bzroot not found at $DIST_DIR/bzroot"
fi

echo ""
echo "=== 2. Running simulated boot recovery scenarios ==="

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

# Extract the recovery functions from rc.S and adapt only root-only paths for sandbox testing
FUNCS_FILE="$TMP_ROOT/recovery_funcs.sh"
python3 - "$RCS_FILE" "$FUNCS_FILE" <<'PY'
import sys, re
src = open(sys.argv[1]).read()
m = re.search(r'(# check a single boot file.*?)(?=\nbzmount\(\)\{)', src, re.S)
assert m, "Could not extract recovery functions from rc.S"
code = m.group(1)
# Route /boot, /etc/unraid-version, /sbin/mount, /bin/umount, /proc/sys/vm/drop_caches through sandbox helpers
code = code.replace('/etc/unraid-version', '$SANDBOX_ROOT/etc/unraid-version')
code = code.replace('/boot/config/skipbzcheck', '$SANDBOX_ROOT/boot/config/skipbzcheck')
code = code.replace('/$BZDIR/', '$SANDBOX_ROOT/$BZDIR/')
code = code.replace('"/$BZDIR"', '"$SANDBOX_ROOT/$BZDIR"')
code = code.replace('/sbin/mount -r -t squashfs', 'sandbox_mount_squashfs')
code = code.replace('/bin/umount', 'sandbox_umount')
code = code.replace('/proc/sys/vm/drop_caches', '/dev/null')
open(sys.argv[2], "w").write(code + "\n")
PY

run_scenario() {
  local NAME="$1"
  local SETUP_FN="$2"
  local EXPECT_ACTION="$3"

  local SB="$TMP_ROOT/sb_${NAME}"
  rm -rf "$SB"
  mkdir -p "$SB/boot/recovery" "$SB/boot/config" "$SB/etc" "$SB/tmp"
  echo 'version="7.4.1"' > "$SB/etc/unraid-version"

  # Build clean boot files + real SquashFS recovery image
  local STAGE="$SB/img_stage"
  mkdir -p "$STAGE"
  for F in bzimage bzroot bzfirmware bzmodules bzroot-gui; do
    echo "CLEAN_CONTENT_FOR_${F}_7.4.1" > "$SB/boot/$F"
    sha256sum "$SB/boot/$F" | awk '{print $1}' > "$SB/boot/$F.sha256"
    cp "$SB/boot/$F" "$STAGE/$F"
    cp "$SB/boot/$F.sha256" "$STAGE/$F.sha256"
  done
  echo "7.4.1" > "$STAGE/version"
  mksquashfs "$STAGE" "$SB/boot/recovery/unraid-recovery.img" -noD -noI -noF -noX -all-root -noappend -quiet
  rm -rf "$STAGE"

  # Run scenario setup
  "$SETUP_FN" "$SB"

  # Execute recovery logic in subshell
  local OUT_FILE="$SB/outcome"
  local LOG_FILE="$SB/console.log"
  (
    export SANDBOX_ROOT="$SB"
    RECOVERY_DIR="$SB/boot/recovery"
    RECOVERY_IMG="$RECOVERY_DIR/unraid-recovery.img"
    RECOVERY_MNT="$SB/tmp/unraid-recovery"
    RECOVERY_LOG="$RECOVERY_DIR/repair.log"
    RECOVERY_ATTEMPTS="$RECOVERY_DIR/.repair_attempts"
    MAX_REPAIR_ATTEMPTS=2
    RECOVER="${SCENARIO_RECOVER:-}"

    log() { echo "rc.S: $*" >> "$LOG_FILE"; }
    abort() { echo "ABORT:$1" > "$OUT_FILE"; exit 0; }
    recovery_reboot() { echo "REBOOT:$1" > "$OUT_FILE"; exit 0; }
    sandbox_mount_squashfs() {
      local IMG="$1" MNT="$2"
      rm -rf "$MNT"
      unsquashfs -q -f -d "$MNT" "$IMG"
    }
    sandbox_umount() { rm -rf "$1"; return 0; }

    # shellcheck source=/dev/null
    source "$FUNCS_FILE"
    bzcheck_and_recover "boot" bzimage bzroot bzfirmware bzmodules bzroot-gui
    echo "CONTINUE" > "$OUT_FILE"
  )

  local ACTUAL
  ACTUAL="$(cat "$OUT_FILE" 2>/dev/null || echo "NONE")"
  if [[ "$ACTUAL" == "$EXPECT_ACTION"* ]]; then
    pass "$NAME -> $ACTUAL"
  else
    fail "$NAME -> expected '$EXPECT_ACTION*', got '$ACTUAL'"
    sed 's/^/      /' "$LOG_FILE" || true
  fi
}

# Scenario 1: Clean boot clears leftover .repair_attempts
setup_clean() {
  echo "1" > "$1/boot/recovery/.repair_attempts"
}
run_scenario "1_clean_boot" setup_clean "CONTINUE"
[[ ! -f "$TMP_ROOT/sb_1_clean_boot/boot/recovery/.repair_attempts" ]] \
  && pass "1_clean_boot cleared .repair_attempts" \
  || fail "1_clean_boot did not clear .repair_attempts"

# Scenario 2: Corrupted bzmodules -> auto-repair + reboot, then clean 2nd boot
setup_corrupt_bzmodules() {
  echo "CORRUPTED_DATA" > "$1/boot/bzmodules"
}
run_scenario "2_corrupt_bzmodules" setup_corrupt_bzmodules "REBOOT:Auto-repair succeeded for: bzmodules."
[[ "$(cat "$TMP_ROOT/sb_2_corrupt_bzmodules/boot/bzmodules")" == "CLEAN_CONTENT_FOR_bzmodules_7.4.1" ]] \
  && pass "2_corrupt_bzmodules restored exact clean bzmodules" \
  || fail "2_corrupt_bzmodules did not restore clean bzmodules"
[[ -f "$TMP_ROOT/sb_2_corrupt_bzmodules/boot/recovery/repair.log" ]] \
  && pass "2_corrupt_bzmodules recorded entry in repair.log" \
  || fail "2_corrupt_bzmodules missing repair.log"

# Scenario 3: Multiple faulty files repaired in a single pass
setup_multi_fault() {
  rm -f "$1/boot/bzfirmware"
  echo "BAD_MODULES" > "$1/boot/bzmodules"
  rm -f "$1/boot/bzroot-gui.sha256"
}
run_scenario "3_multi_fault" setup_multi_fault "REBOOT:Auto-repair succeeded for: bzfirmware bzmodules bzroot-gui."
for F in bzfirmware bzmodules bzroot-gui; do
  if [[ "$(cat "$TMP_ROOT/sb_3_multi_fault/boot/$F")" != "CLEAN_CONTENT_FOR_${F}_7.4.1" ]]; then
    fail "3_multi_fault did not restore $F"
  fi
done
pass "3_multi_fault restored all 3 files in one pass"

# Scenario 4: Only .sha256 corrupted while bzimage is intact
setup_bad_sha_only() {
  echo "0000000000000000000000000000000000000000000000000000000000000000" > "$1/boot/bzimage.sha256"
}
run_scenario "4_bad_sha_only" setup_bad_sha_only "REBOOT:Auto-repair succeeded for: bzimage."
grep -q "File bzimage is intact; restoring bzimage.sha256 only" "$TMP_ROOT/sb_4_bad_sha_only/console.log" \
  && pass "4_bad_sha_only avoided unnecessary full file rewrite" \
  || fail "4_bad_sha_only rewrote full file unexpectedly"

# Scenario 5: Boot-loop protection triggers abort after MAX_REPAIR_ATTEMPTS
setup_boot_loop() {
  echo "2" > "$1/boot/recovery/.repair_attempts"
  echo "CORRUPT" > "$1/boot/bzmodules"
}
run_scenario "5_boot_loop_guard" setup_boot_loop "ABORT:Auto-repair aborted after 2 attempts"

# Scenario 6: Version mismatch guard refuses mismatched recovery image
setup_version_mismatch() {
  echo 'version="7.5.0"' > "$1/etc/unraid-version"
  echo "CORRUPT" > "$1/boot/bzmodules"
}
run_scenario "6_version_mismatch" setup_version_mismatch "ABORT:bzmodules checksum error"

# Scenario 7: Forced Recovery Mode catches tampered file + matching tampered sha256
setup_forced_recover() {
  echo "TAMPERED_MODULES" > "$1/boot/bzmodules"
  sha256sum "$1/boot/bzmodules" | awk '{print $1}' > "$1/boot/bzmodules.sha256"
}
SCENARIO_RECOVER=1 run_scenario "7_forced_recovery_mode" setup_forced_recover "REBOOT:Auto-repair succeeded for: bzmodules."
[[ "$(cat "$TMP_ROOT/sb_7_forced_recovery_mode/boot/bzmodules")" == "CLEAN_CONTENT_FOR_bzmodules_7.4.1" ]] \
  && pass "7_forced_recovery_mode restored golden bzmodules" \
  || fail "7_forced_recovery_mode did not restore golden bzmodules"

echo ""
echo "=== Summary: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
