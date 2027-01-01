#!/bin/bash
#
# auto-update-recovery.sh
#
# Invoked from /boot/config/go on every Unraid boot (in background).
#   - Normal boot (no OS update): exits in <10ms with ZERO flash writes.
#   - After an Unraid OS update:
#       1. Verifies all 5 /boot/bz* files match their .sha256 checksums.
#       2. Extracts the new version's stock etc/rc.d/rc.S from /boot/bzroot
#          and dynamically injects Smart Boot Recovery (preserving upstream changes).
#       3. Appends a tiny root:root zstd-cpio overlay to /boot/bzroot and
#          updates /boot/bzroot.sha256.
#       4. Rebuilds /boot/recovery/unraid-recovery.img (ext4, using Unraid's
#          built-in /sbin/mke2fs -d) with all 5 clean boot files + .sha256 + version.
#       5. Updates /boot/recovery/bzimage, /boot/recovery/bzroot, and ensures
#          /boot/syslinux/syslinux.cfg still has the Recovery Mode entry.
#       6. Sends an Unraid WebGUI notification on completion or warning.
#
# Uses ONLY tools built into stock Unraid (bash, awk, grep, od, dd, zstd, cpio,
# mke2fs, sha256sum, blkid).

set -euo pipefail

BOOT_DIR="${UNRAID_BOOT_DIR:-/boot}"
UNRAID_VER_FILE="${UNRAID_VER_FILE:-/etc/unraid-version}"
NOTIFY_BIN="${UNRAID_NOTIFY_BIN:-/usr/local/emhttp/plugins/dynamix/scripts/notify}"

RECOVERY_DIR="$BOOT_DIR/recovery"
PAYLOAD_FILE="$RECOVERY_DIR/recovery-payload.sh"
REC_VER_FILE="$RECOVERY_DIR/version"
REC_BZROOT_SHA="$RECOVERY_DIR/patched_bzroot.sha256"
REC_IMG="$RECOVERY_DIR/unraid-recovery.img"
REC_IMG_SHA="$RECOVERY_DIR/unraid-recovery.img.sha256"
LOG_FILE="$RECOVERY_DIR/auto-update.log"
LOCK_FILE="/tmp/unraid-smart-boot-update.lock"

log() {
  local TS
  TS="$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot')"
  mkdir -p "$RECOVERY_DIR"
  echo "[$TS] $*" | tee -a "$LOG_FILE" >/dev/null
}

notify_unraid() {
  local LEVEL="$1" SUBJECT="$2" DESC="$3"
  if [[ -x "$NOTIFY_BIN" ]]; then
    "$NOTIFY_BIN" -e "Smart Boot Recovery" -s "$SUBJECT" -d "$DESC" -i "$LEVEL" >/dev/null 2>&1 || true
  fi
}

# Prevent concurrent runs
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  exit 0
fi

# Read currently running Unraid version
if [[ ! -f "$UNRAID_VER_FILE" ]]; then
  exit 0
fi
CURRENT_VER="$(. "$UNRAID_VER_FILE" && echo "${version:-}")"
if [[ -z "$CURRENT_VER" ]]; then
  exit 0
fi

# Fast-path: zero flash writes if version, patched bzroot hash, and recovery image all match
STORED_VER=""
[[ -f "$REC_VER_FILE" ]] && STORED_VER="$(tr -d ' \r\n' < "$REC_VER_FILE")"
CUR_BZROOT_SHA=""
[[ -f "$BOOT_DIR/bzroot.sha256" ]] && CUR_BZROOT_SHA="$(head -c 64 "$BOOT_DIR/bzroot.sha256")"
STORED_BZROOT_SHA=""
[[ -f "$REC_BZROOT_SHA" ]] && STORED_BZROOT_SHA="$(head -c 64 "$REC_BZROOT_SHA")"

if [[ "$STORED_VER" == "$CURRENT_VER" \
   && -n "$CUR_BZROOT_SHA" \
   && "$CUR_BZROOT_SHA" == "$STORED_BZROOT_SHA" \
   && -f "$REC_IMG" \
   && -f "$RECOVERY_DIR/bzimage" \
   && -f "$RECOVERY_DIR/bzroot" ]]; then
  exit 0
fi

log "Update detected (running=$CURRENT_VER, recovery=${STORED_VER:-none}). Starting automatic recovery rebuild..."

if [[ ! -f "$PAYLOAD_FILE" ]]; then
  log "ERROR: Missing $PAYLOAD_FILE; cannot auto-update recovery."
  notify_unraid "warning" "Auto-update skipped" "Missing $PAYLOAD_FILE; Smart Boot Recovery was not updated for Unraid $CURRENT_VER."
  exit 1
fi

# Step 1: Verify all 5 current /boot/bz* files match their .sha256 before touching anything
for F in bzimage bzroot bzroot-gui bzmodules bzfirmware; do
  if [[ ! -f "$BOOT_DIR/$F" || ! -f "$BOOT_DIR/$F.sha256" ]]; then
    log "ERROR: Missing $BOOT_DIR/$F or $BOOT_DIR/$F.sha256; aborting auto-update."
    notify_unraid "warning" "Auto-update aborted" "Missing $F or $F.sha256 on boot drive."
    exit 1
  fi
  ACTUAL="$(sha256sum "$BOOT_DIR/$F" | awk '{print $1}')"
  EXPECTED="$(head -c 64 "$BOOT_DIR/$F.sha256")"
  if [[ "$ACTUAL" != "$EXPECTED" ]]; then
    log "ERROR: Checksum mismatch on $BOOT_DIR/$F ($ACTUAL != $EXPECTED); refusing to back up corrupt files."
    notify_unraid "warning" "Auto-update aborted" "Checksum mismatch on $F; refusing to rebuild recovery image."
    exit 1
  fi
done
log "All 5 boot files verified healthy."

WORK_DIR="$(mktemp -d /tmp/smart-boot-XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

# Step 2: Locate the zstd stream offset inside /boot/bzroot (pure bash/grep/dd/od/awk)
TRAILER_OFF="$(LC_ALL=C grep -m 1 -aob 'TRAILER!!!' "$BOOT_DIR/bzroot" | cut -d: -f1)"
if [[ -z "$TRAILER_OFF" ]]; then
  log "ERROR: Could not locate microcode TRAILER!!! in $BOOT_DIR/bzroot."
  notify_unraid "warning" "Auto-update failed" "Unexpected bzroot format in Unraid $CURRENT_VER."
  exit 1
fi

ZSTD_REL="$(dd if="$BOOT_DIR/bzroot" bs=1 skip=$(( TRAILER_OFF + 10 )) count=2048 status=none \
  | od -An -tx1 -v \
  | awk 'BEGIN{n=0;found=0} { for (i=1; i<=NF; i++) { if (!found && $i != "00") { print n; found=1 } n++ } }')"
if [[ -z "$ZSTD_REL" ]]; then
  log "ERROR: Could not locate zstd initramfs stream after microcode in $BOOT_DIR/bzroot."
  notify_unraid "warning" "Auto-update failed" "Could not locate zstd stream in bzroot."
  exit 1
fi
ZSTD_OFFSET=$(( TRAILER_OFF + 10 + ZSTD_REL ))

# Extract stock etc/rc.d/rc.S from the new version's bzroot
STOCK_RCS="$WORK_DIR/rc.S.stock"
tail -c +$(( ZSTD_OFFSET + 1 )) "$BOOT_DIR/bzroot" \
  | zstd -dc 2>/dev/null \
  | cpio -i --to-stdout etc/rc.d/rc.S ./etc/rc.d/rc.S 2>/dev/null > "$STOCK_RCS" || true

if [[ ! -s "$STOCK_RCS" ]]; then
  log "ERROR: Failed to extract etc/rc.d/rc.S from $BOOT_DIR/bzroot."
  notify_unraid "warning" "Auto-update failed" "Could not extract rc.S from bzroot."
  exit 1
fi

# Step 3: Dynamically patch stock rc.S (preserving any upstream LimeTech changes!)
PATCHED_RCS="$WORK_DIR/rc.S.patched"
if grep -q "bzcheck_and_recover" "$STOCK_RCS"; then
  log "bzroot already contains Smart Boot Recovery rc.S; skipping bzroot re-patch."
  cp "$STOCK_RCS" "$PATCHED_RCS"
  NEED_PATCH_BZROOT=0
else
  NEED_PATCH_BZROOT=1
  awk -v payload="$PAYLOAD_FILE" '
    BEGIN {
      in_bzcheck_fn = 0
      replaced_calls = 0
      a_vers = 0; a_case = 0; a_fn = 0; a_calls = 0
    }
    # Anchor 1a: add RECOVER="", NET_RECOVER="", ROLLBACK_VER="" right after VERS=""
    /^VERS=""/ {
      print
      print "RECOVER=\"\""
      print "NET_RECOVER=\"\""
      print "ROLLBACK_VER=\"\""
      a_vers = 1
      next
    }
    # Anchor 1b: add unraidrecover), unraidnetrecover), unraidrollback=*) right after unraidvers=*) block
    /VERS="\$\{x#unraidvers=\}"/ {
      print
      getline; print
      print "  unraidrecover)"
      print "    RECOVER=\"1\""
      print "    ;;"
      print "  unraidnetrecover)"
      print "    NET_RECOVER=\"1\""
      print "    RECOVER=\"1\""
      print "    ;;"
      print "  unraidrollback=*)"
      print "    ROLLBACK_VER=\"${x#unraidrollback=}\""
      print "    ;;"
      a_case = 1
      next
    }
    # Anchor 2: replace stock bzcheck(){ ... } with recovery-payload.sh
    /^bzcheck\(\)\{/ {
      in_bzcheck_fn = 1
      a_fn = 1
      while ((getline pline < payload) > 0) print pline
      close(payload)
      next
    }
    in_bzcheck_fn {
      if (/^\}/) in_bzcheck_fn = 0
      next
    }
    # Anchor 3: replace the 5 bzcheck "$BRANCH" calls with bzcheck_and_recover
    /^[[:space:]]*bzcheck "\$BRANCH" / {
      if (!replaced_calls) {
        print "  bzcheck_and_recover \"$BRANCH\" \\"
        print "    \"bzimage\" \\"
        print "    \"bzroot\" \\"
        print "    \"bzfirmware\" \\"
        print "    \"bzmodules\" \\"
        print "    \"bzroot-gui\""
        replaced_calls = 1
        a_calls = 1
      }
      next
    }
    { print }
    END {
      if (!(a_vers && a_case && a_fn && a_calls)) {
        print "ANCHOR_MISMATCH" > "/dev/stderr"
        exit 42
      }
    }
  ' "$STOCK_RCS" > "$PATCHED_RCS" 2>"$WORK_DIR/awk.err" || {
    log "ERROR: Upstream rc.S layout changed in Unraid $CURRENT_VER ($(cat "$WORK_DIR/awk.err")); refusing to patch bzroot."
    notify_unraid "warning" "Manual update needed" "Unraid $CURRENT_VER changed rc.S layout; Smart Boot Recovery was not auto-patched."
    exit 1
  }

  if ! bash -n "$PATCHED_RCS"; then
    log "ERROR: Syntax check failed on dynamically patched rc.S; aborting."
    notify_unraid "warning" "Auto-update failed" "Syntax check failed on patched rc.S for Unraid $CURRENT_VER."
    exit 1
  fi
fi

# Step 4: Append root:root zstd-cpio overlay (rc.S + network recovery tools + NIC/Wi-Fi firmware)
if [[ "$NEED_PATCH_BZROOT" -eq 1 ]]; then
  OVERLAY_ROOT="$WORK_DIR/overlay"
  mkdir -p "$OVERLAY_ROOT/etc/rc.d"
  cp "$PATCHED_RCS" "$OVERLAY_ROOT/etc/rc.d/rc.S"
  chmod 0755 "$OVERLAY_ROOT/etc" "$OVERLAY_ROOT/etc/rc.d" "$OVERLAY_ROOT/etc/rc.d/rc.S"

  # Helper to copy a binary and its non-/lib64 shared libraries into /opt/recovery
  bundle_net_bin() {
    local BIN_PATH="$1"
    [[ -x "$BIN_PATH" ]] || return 0
    mkdir -p "$OVERLAY_ROOT/opt/recovery/bin" "$OVERLAY_ROOT/opt/recovery/lib64"
    cp -L "$BIN_PATH" "$OVERLAY_ROOT/opt/recovery/bin/$(basename "$BIN_PATH")"
    chmod 0755 "$OVERLAY_ROOT/opt/recovery/bin/$(basename "$BIN_PATH")"
    if command -v ldd >/dev/null 2>&1; then
      ldd "$BIN_PATH" 2>/dev/null | awk '/=> \// {print $3}' | while read -r LIB; do
        # Only bundle libs from /usr/ (libs in /lib64 are already present in bzroot)
        if [[ "$LIB" == /usr/* && -f "$LIB" ]]; then
          cp -Ln "$LIB" "$OVERLAY_ROOT/opt/recovery/lib64/$(basename "$LIB")" 2>/dev/null || true
        fi
      done
    fi
  }

  # Bundle curl & unzip for early-boot Network Recovery (opt-out via UNRAID_SKIP_NET_BUNDLE=1)
  if [[ "${UNRAID_SKIP_NET_BUNDLE:-0}" != "1" ]]; then
    bundle_net_bin "$(command -v curl 2>/dev/null || true)"
    bundle_net_bin "$(command -v unzip 2>/dev/null || true)"

    # Bundle Wi-Fi tools only if a wireless interface or wpa_supplicant.conf is present
    HAS_WIFI=0
    for WDIR in /sys/class/net/*/wireless; do
      [[ -d "$WDIR" ]] && HAS_WIFI=1
    done
    [[ -f "$BOOT_DIR/config/wpa_supplicant.conf" || -f "$RECOVERY_DIR/wpa_supplicant.conf" ]] && HAS_WIFI=1
    if [[ "$HAS_WIFI" -eq 1 ]]; then
      bundle_net_bin "$(command -v wpa_supplicant 2>/dev/null || true)"
      bundle_net_bin "$(command -v iw 2>/dev/null || true)"
    fi

    # Surgically bundle ONLY the firmware blobs required by this server's actual NIC/Wi-Fi drivers
    if [[ -d /lib/firmware ]] && command -v modinfo >/dev/null 2>&1; then
      FW_COUNT=0
      for DRV_LINK in /sys/class/net/*/device/driver/module; do
        [[ -L "$DRV_LINK" ]] || continue
        MOD_NAME="$(basename "$(readlink -f "$DRV_LINK")")"
        [[ -z "$MOD_NAME" ]] && continue
        while read -r FW_REL; do
          [[ -z "$FW_REL" ]] && continue
          for CAND in "/lib/firmware/$FW_REL" "/lib/firmware/$FW_REL.zst" "/lib/firmware/$FW_REL.xz"; do
            if [[ -f "$CAND" ]]; then
              REL_PATH="${CAND#/lib/firmware/}"
              mkdir -p "$OVERLAY_ROOT/lib/firmware/$(dirname "$REL_PATH")"
              cp -Ln "$CAND" "$OVERLAY_ROOT/lib/firmware/$REL_PATH" 2>/dev/null || true
              FW_COUNT=$(( FW_COUNT + 1 ))
            fi
          done
        done < <(modinfo -F firmware "$MOD_NAME" 2>/dev/null || true)
      done
      [[ "$FW_COUNT" -gt 0 ]] && log "Bundled $FW_COUNT NIC/Wi-Fi firmware blob(s) for early-boot Network Recovery."
    fi
  fi

  OVERLAY_ZST="$WORK_DIR/rcS-overlay.cpio.zst"
  (
    cd "$OVERLAY_ROOT"
    find . -mindepth 1 | sed 's|^\./||' | sort | cpio -o -H newc -R 0:0 --quiet | zstd -19 -q -o "$OVERLAY_ZST"
  )

  BZROOT_NEW="$WORK_DIR/bzroot.new"
  cp "$BOOT_DIR/bzroot" "$BZROOT_NEW"
  BZROOT_SIZE="$(stat -c %s "$BZROOT_NEW")"
  PAD_BYTES=$(( (4 - (BZROOT_SIZE % 4)) % 4 ))
  if [[ "$PAD_BYTES" -gt 0 ]]; then
    dd if=/dev/zero bs=1 count="$PAD_BYTES" status=none >> "$BZROOT_NEW"
  fi
  cat "$OVERLAY_ZST" >> "$BZROOT_NEW"

  NEW_BZROOT_SHA="$(sha256sum "$BZROOT_NEW" | awk '{print $1}')"
  cp "$BZROOT_NEW" "$BOOT_DIR/bzroot.new"
  sync
  VERIFY_SHA="$(sha256sum "$BOOT_DIR/bzroot.new" | awk '{print $1}')"
  if [[ "$VERIFY_SHA" != "$NEW_BZROOT_SHA" ]]; then
    rm -f "$BOOT_DIR/bzroot.new"
    log "ERROR: Write verification failed for patched bzroot."
    notify_unraid "warning" "Auto-update failed" "Write verification failed for patched bzroot."
    exit 1
  fi
  mv -f "$BOOT_DIR/bzroot.new" "$BOOT_DIR/bzroot"
  echo "$NEW_BZROOT_SHA" > "$BOOT_DIR/bzroot.sha256"
  sync
  log "Patched /boot/bzroot for Unraid $CURRENT_VER (sha256=$NEW_BZROOT_SHA)."
else
  NEW_BZROOT_SHA="$(head -c 64 "$BOOT_DIR/bzroot.sha256")"
fi

# Step 5: Rebuild /boot/recovery/unraid-recovery.img (ext4 via built-in mke2fs -d)
# Stage files in /tmp (RAM) or directly reference them to calculate exact image size
IMG_STAGE="$WORK_DIR/img-stage"
mkdir -p "$IMG_STAGE"
TOTAL_BYTES=0
for F in bzimage bzroot bzroot-gui bzmodules bzfirmware; do
  cp "$BOOT_DIR/$F" "$IMG_STAGE/$F"
  cp "$BOOT_DIR/$F.sha256" "$IMG_STAGE/$F.sha256"
  TOTAL_BYTES=$(( TOTAL_BYTES + $(stat -c %s "$IMG_STAGE/$F") + $(stat -c %s "$IMG_STAGE/$F.sha256") ))
done
echo "$CURRENT_VER" > "$IMG_STAGE/version"

# Add 48 MiB overhead for ext4 metadata (no journal)
IMG_SIZE_MB=$(( (TOTAL_BYTES / 1048576) + 48 ))

# Preserve previous OS recovery image as a rollback snapshot if OS version changed and no snapshot exists yet
if [[ -n "$STORED_VER" && "$STORED_VER" != "$CURRENT_VER" && -f "$REC_IMG" ]]; then
  SNAP_FALLBACK="$RECOVERY_DIR/snapshots/$STORED_VER"
  if [[ ! -f "$SNAP_FALLBACK/unraid-rollback.img" ]]; then
    log "Preserving previous Unraid $STORED_VER recovery image as rollback snapshot..."
    mkdir -p "$SNAP_FALLBACK"
    mv -f "$REC_IMG" "$SNAP_FALLBACK/unraid-rollback.img"
    rm -f "$REC_IMG_SHA"
    sha256sum "$SNAP_FALLBACK/unraid-rollback.img" | awk '{print $1}' > "$SNAP_FALLBACK/unraid-rollback.img.sha256"
    printf 'VERSION="%s"\nCREATED="%s"\n' "$STORED_VER" "$(date -u '+%Y-%m-%d %H:%M:%S UTC')" > "$SNAP_FALLBACK/metadata"
  fi
fi

# Check free space on /boot; if tight, remove old recovery image before writing new one
AVAIL_MB="$(df -BM --output=avail "$BOOT_DIR" | tail -n 1 | tr -dc '0-9')"
if [[ -n "$AVAIL_MB" && "$AVAIL_MB" -lt $(( IMG_SIZE_MB + 128 )) ]]; then
  log "Free space on $BOOT_DIR is ${AVAIL_MB}M; removing previous recovery image before rebuilding..."
  rm -f "$REC_IMG" "$REC_IMG_SHA"
  sync
fi

IMG_TMP="$RECOVERY_DIR/unraid-recovery.img.new"
rm -f "$IMG_TMP"
truncate -s "${IMG_SIZE_MB}M" "$IMG_TMP"
/sbin/mke2fs -d "$IMG_STAGE" -t ext4 -O ^has_journal -L UNRAID_REC -m 0 -q -F "$IMG_TMP"
sync

if [[ "$(/sbin/blkid -c /dev/null -s TYPE -o value "$IMG_TMP" 2>/dev/null)" != "ext4" ]]; then
  rm -f "$IMG_TMP"
  log "ERROR: Rebuilt recovery image failed ext4 verification."
  notify_unraid "warning" "Auto-update failed" "Rebuilt recovery image failed verification."
  exit 1
fi

mv -f "$IMG_TMP" "$REC_IMG"
sha256sum "$REC_IMG" | awk '{print $1}' > "$REC_IMG_SHA"

# Step 6: Update fallback Recovery Mode kernel/initrd, syslinux.cfg, and theme persistence
cp -f "$BOOT_DIR/bzimage" "$RECOVERY_DIR/bzimage"
cp -f "$BOOT_DIR/bzroot" "$RECOVERY_DIR/bzroot"

THEME_BACKUP="$RECOVERY_DIR/theme"
if [[ -d "$THEME_BACKUP" ]]; then
  # Only restore Syslinux 6.03 vesamenu.c32 if the boot drive is still running Syslinux 6.03
  if [[ ! -f "$BOOT_DIR/syslinux/vesamenu.c32" && -f "$THEME_BACKUP/bios/vesamenu.c32" ]]; then
    if [[ ! -f "$BOOT_DIR/syslinux/ldlinux.c32" ]] || grep -aq "6\.03" "$BOOT_DIR/syslinux/ldlinux.c32"; then
      cp -f "$THEME_BACKUP/bios/vesamenu.c32" "$BOOT_DIR/syslinux/vesamenu.c32"
      log "Restored /syslinux/vesamenu.c32 from theme backup."
    fi
  fi
  if [[ ! -f "$BOOT_DIR/EFI/boot/vesamenu.c32" && -f "$THEME_BACKUP/efi64/vesamenu.c32" && -d "$BOOT_DIR/EFI/boot" ]]; then
    if [[ ! -f "$BOOT_DIR/EFI/boot/bootx64.efi" ]] || grep -aq "6\.03" "$BOOT_DIR/EFI/boot/bootx64.efi"; then
      cp -f "$THEME_BACKUP/efi64/vesamenu.c32" "$BOOT_DIR/EFI/boot/vesamenu.c32"
      log "Restored /EFI/boot/vesamenu.c32 from theme backup."
    fi
  fi
  if [[ ! -f "$BOOT_DIR/syslinux/unraid-splash.png" && -f "$THEME_BACKUP/unraid-splash.png" ]]; then
    cp -f "$THEME_BACKUP/unraid-splash.png" "$BOOT_DIR/syslinux/unraid-splash.png"
    log "Restored /syslinux/unraid-splash.png from theme backup."
  fi
fi

SYSLINUX_CFG="$BOOT_DIR/syslinux/syslinux.cfg"
if [[ -f "$SYSLINUX_CFG" ]]; then
  # Re-add Recovery Mode & Network Recovery entries if an upgrade overwrote syslinux.cfg
  if ! grep -q "unraidrecover" "$SYSLINUX_CFG"; then
    log "Re-adding Recovery Mode & Network Recovery entries to $SYSLINUX_CFG..."
    awk '
      /^label Memtest86\+/ {
        print "label Unraid OS - Recovery Mode (local + network fallback)"
        print "  menu label Unraid OS - ^Recovery Mode (local + network fallback)"
        print "  kernel /recovery/bzimage"
        print "  append initrd=/recovery/bzroot unraidrecover"
        print "label Unraid OS - Network Recovery (download from Unraid)"
        print "  menu label Unraid OS - ^Network Recovery (download from Unraid)"
        print "  kernel /recovery/bzimage"
        print "  append initrd=/recovery/bzroot unraidnetrecover"
      }
      { print }
    ' "$SYSLINUX_CFG" > "$WORK_DIR/syslinux.cfg.new"
    mv -f "$WORK_DIR/syslinux.cfg.new" "$SYSLINUX_CFG"
  fi
  # Re-apply graphical theme header if syslinux.cfg was reset to plain menu.c32
  if grep -q "^default menu\.c32" "$SYSLINUX_CFG" \
     && [[ -f "$BOOT_DIR/syslinux/vesamenu.c32" && -f "$BOOT_DIR/syslinux/unraid-splash.png" && -f "$THEME_BACKUP/theme-header.cfg" ]]; then
    log "Re-applying Unraid graphical theme header to $SYSLINUX_CFG..."
    {
      cat "$THEME_BACKUP/theme-header.cfg"
      awk 'BEGIN{p=0} /^label /{p=1} p{print}' "$SYSLINUX_CFG"
    } > "$WORK_DIR/syslinux.cfg.themed"
    mv -f "$WORK_DIR/syslinux.cfg.themed" "$SYSLINUX_CFG"
  fi
fi

echo "$CURRENT_VER" > "$REC_VER_FILE"
echo "$NEW_BZROOT_SHA" > "$REC_BZROOT_SHA"
sync

log "SUCCESS: Smart Boot Recovery automatically updated for Unraid $CURRENT_VER (img=${IMG_SIZE_MB}M)."
notify_unraid "normal" "Recovery image updated" "Smart Boot Recovery automatically updated for Unraid $CURRENT_VER."
