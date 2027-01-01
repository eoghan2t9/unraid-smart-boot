#!/usr/bin/env bash
#
# pre-upgrade-snapshot.sh
#
# Hooks into Unraid's stock OS updater (via event/stopping_svcs on reboot)
# to detect staged Unraid OS updates and automatically save a rollback snapshot
# of the current OS + /boot/config before the new OS boots.
#
# Commands:
#   pre-upgrade-snapshot.sh check-and-snapshot   (called by event/stopping_svcs)
#   pre-upgrade-snapshot.sh create-now           (manual snapshot of current OS)
#   pre-upgrade-snapshot.sh rollback <ver> [0|1] (restore OS [+ optional config])
#   pre-upgrade-snapshot.sh delete <ver>         (delete snapshot & boot entry)

set -euo pipefail

BOOT_DIR="${SBR_BOOT_DIR:-/boot}"
UNRAID_VER_FILE="${UNRAID_VER_FILE:-/etc/unraid-version}"
RECOVERY_DIR="$BOOT_DIR/recovery"
SNAP_BASE="$RECOVERY_DIR/snapshots"
LOG_FILE="${SBR_LOG_FILE:-$RECOVERY_DIR/auto-update.log}"

log() {
  local TS
  TS="$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'now')"
  mkdir -p "$RECOVERY_DIR"
  echo "[$TS] [snapshot] $*" | tee -a "$LOG_FILE"
}

notify_unraid() {
  local LEVEL="$1" SUBJECT="$2" DESC="$3"
  local NOTIFY="/usr/local/emhttp/plugins/dynamix/scripts/notify"
  if [[ -x "$NOTIFY" ]]; then
    "$NOTIFY" -e "Smart Boot Recovery" -s "$SUBJECT" -d "$DESC" -i "$LEVEL" >/dev/null 2>&1 || true
  fi
}

update_syslinux_rollback_entry() {
  local VER="$1"
  local CFG="$BOOT_DIR/syslinux/syslinux.cfg"
  [[ -f "$CFG" ]] || return 0

  local TMP
  TMP="$(mktemp)"
  # Strip any previous Rollback stanza first
  awk '
    /^label Unraid OS - Rollback to / { skip=1; next }
    skip && /^label / { skip=0 }
    !skip { print }
  ' "$CFG" > "$TMP"

  if [[ -n "$VER" ]]; then
    local TMP2
    TMP2="$(mktemp)"
    awk -v ver="$VER" '
      /^label Memtest86\+/ {
        print "label Unraid OS - Rollback to " ver
        print "  menu label Unraid OS - Roll^back to " ver " (pre-upgrade snapshot)"
        print "  kernel /recovery/bzimage"
        print "  append initrd=/recovery/bzroot unraidrollback=" ver
        print "  text help"
        print "    Restores pre-upgrade Unraid " ver " OS files from /boot/recovery/snapshots/" ver
        print "    and automatically reboots into Unraid " ver "."
        print "  endtext"
        print ""
      }
      { print }
    ' "$TMP" > "$TMP2"
    mv -f "$TMP2" "$CFG"
  else
    mv -f "$TMP" "$CFG"
  fi
  rm -f "$TMP"
}

create_snapshot() {
  local VER="$1"
  local MOVE_IMG="${2:-0}"
  [[ -n "$VER" ]] || { echo "ERROR: Empty OS version" >&2; return 1; }

  local SNAP_DIR="$SNAP_BASE/$VER"
  if [[ -f "$SNAP_DIR/unraid-rollback.img" && -f "$SNAP_DIR/config-snapshot.tar.zst" ]]; then
    log "Snapshot for Unraid $VER already exists; skipping duplicate."
    update_syslinux_rollback_entry "$VER"
    return 0
  fi

  # Prune older snapshots (keep space free for the new rollback image)
  if [[ -d "$SNAP_BASE" ]]; then
    for OLD in "$SNAP_BASE/"*; do
      [[ -d "$OLD" && "$(basename "$OLD")" != "$VER" ]] || continue
      log "Pruning older rollback snapshot: $(basename "$OLD")"
      rm -rf "$OLD"
    done
  fi

  mkdir -p "$SNAP_DIR"

  # 1. Save pre-upgrade /boot/config snapshot
  log "Saving pre-upgrade /boot/config snapshot for Unraid $VER..."
  tar -C "$BOOT_DIR" -cf - config 2>/dev/null | zstd -q -o "$SNAP_DIR/config-snapshot.tar.zst"

  # 2. Preserve current OS recovery image as rollback image
  local SRC_IMG="$RECOVERY_DIR/unraid-recovery.img"
  if [[ -f "$SRC_IMG" ]]; then
    local IMG_MB AVAIL_MB
    IMG_MB=$(( $(stat -c %s "$SRC_IMG") / 1048576 ))
    AVAIL_MB="$(df -BM --output=avail "$BOOT_DIR" | tail -n 1 | tr -dc '0-9')"
    if [[ "$MOVE_IMG" == "1" ]] || [[ -n "$AVAIL_MB" && "$AVAIL_MB" -lt $(( IMG_MB + 128 )) ]]; then
      log "Moving $SRC_IMG -> $SNAP_DIR/unraid-rollback.img (zero extra USB space)..."
      mv -f "$SRC_IMG" "$SNAP_DIR/unraid-rollback.img"
      rm -f "$RECOVERY_DIR/unraid-recovery.img.sha256"
    else
      log "Copying $SRC_IMG -> $SNAP_DIR/unraid-rollback.img..."
      cp -f "$SRC_IMG" "$SNAP_DIR/unraid-rollback.img"
    fi
    sha256sum "$SNAP_DIR/unraid-rollback.img" | awk '{print $1}' > "$SNAP_DIR/unraid-rollback.img.sha256"
  else
    log "WARNING: No existing $SRC_IMG found; saved config snapshot only for $VER."
  fi

  cat > "$SNAP_DIR/metadata" <<EOF
VERSION="$VER"
CREATED="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
EOF

  if [[ -f "$SNAP_DIR/unraid-rollback.img" ]]; then
    update_syslinux_rollback_entry "$VER"
  fi
  sync
  log "Pre-upgrade rollback snapshot ready for Unraid $VER."
  notify_unraid "normal" "Pre-Upgrade Snapshot Saved" "Saved rollback snapshot for Unraid $VER before OS upgrade."
}

check_and_snapshot() {
  [[ -f "$UNRAID_VER_FILE" ]] || exit 0
  local RUNNING_VER
  RUNNING_VER="$(. "$UNRAID_VER_FILE" && echo "${version:-}")"
  [[ -n "$RUNNING_VER" ]] || exit 0

  # Detect whether stock Unraid Update OS has staged a NEW bzimage on /boot/
  # (different from our saved /boot/recovery/bzimage)
  if [[ -f "$BOOT_DIR/bzimage" && -f "$RECOVERY_DIR/bzimage" ]]; then
    local CUR_IMG_SHA REC_IMG_SHA
    CUR_IMG_SHA="$(sha256sum "$BOOT_DIR/bzimage" | awk '{print $1}')"
    REC_IMG_SHA="$(sha256sum "$RECOVERY_DIR/bzimage" | awk '{print $1}')"
    if [[ "$CUR_IMG_SHA" != "$REC_IMG_SHA" ]]; then
      log "Staged Unraid OS update detected before reboot (current running=$RUNNING_VER)!"
      create_snapshot "$RUNNING_VER" "1"
      return 0
    fi
  fi
  # Fast-path: no staged OS update -> zero writes
  return 0
}

rollback_snapshot() {
  local VER="$1"
  local RESTORE_CFG="${2:-0}"
  [[ "$VER" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "ERROR: Invalid version: $VER" >&2; exit 1; }

  local SNAP_DIR="$SNAP_BASE/$VER"
  local SNAP_IMG="$SNAP_DIR/unraid-rollback.img"
  [[ -f "$SNAP_IMG" ]] || { echo "ERROR: Rollback image not found: $SNAP_IMG" >&2; exit 1; }

  log "Starting live WebGUI rollback to Unraid $VER (restore_config=$RESTORE_CFG)..."
  local MNT
  MNT="$(mktemp -d)"
  trap 'umount "$MNT" 2>/dev/null || true; rm -rf "$MNT"' RETURN

  local IMG_FS
  IMG_FS="$(/sbin/blkid -c /dev/null -s TYPE -o value "$SNAP_IMG" 2>/dev/null || true)"
  if [[ "$IMG_FS" == "ext4" ]]; then
    if ! mount -r -t ext4 -o loop,ro,noload "$SNAP_IMG" "$MNT" 2>/dev/null; then
      # Fallback for non-root/container environments via debugfs
      for F in bzimage bzimage.sha256 bzroot bzroot.sha256 bzfirmware bzfirmware.sha256 bzmodules bzmodules.sha256 bzroot-gui bzroot-gui.sha256; do
        /sbin/debugfs -R "dump $F $MNT/$F" "$SNAP_IMG" >/dev/null 2>&1 || true
      done
    fi
  else
    if ! mount -r -t squashfs "$SNAP_IMG" "$MNT" 2>/dev/null; then
      unsquashfs -q -f -d "$MNT" "$SNAP_IMG"
    fi
  fi

  # Verify all 5 files inside snapshot before touching /boot
  for F in bzimage bzroot bzfirmware bzmodules bzroot-gui; do
    [[ -f "$MNT/$F" && -f "$MNT/$F.sha256" ]] || { echo "ERROR: Missing $F in snapshot" >&2; exit 1; }
    local ACT EXP
    ACT="$(sha256sum "$MNT/$F" | awk '{print $1}')"
    EXP="$(head -c 64 "$MNT/$F.sha256")"
    if [[ "$ACT" != "$EXP" ]]; then
      echo "ERROR: Checksum mismatch for $F inside snapshot $VER" >&2
      exit 1
    fi
  done

  # Restore all 5 OS files + .sha256 atomically
  for F in bzimage bzroot bzfirmware bzmodules bzroot-gui; do
    cp -f "$MNT/$F" "$BOOT_DIR/$F.rollback"
    sync
    mv -f "$BOOT_DIR/$F.rollback" "$BOOT_DIR/$F"
    cp -f "$MNT/$F.sha256" "$BOOT_DIR/$F.sha256"
  done

  # Restore pre-upgrade /boot/config if requested (preserving *.key license files!)
  if [[ "$RESTORE_CFG" == "1" && -f "$SNAP_DIR/config-snapshot.tar.zst" ]]; then
    log "Restoring pre-upgrade /boot/config from $VER snapshot (preserving *.key)..."
    zstd -dc "$SNAP_DIR/config-snapshot.tar.zst" | tar -C "$BOOT_DIR" --exclude="config/*.key" -xf -
  fi

  sync
  log "Rollback to Unraid $VER staged on $BOOT_DIR. Reboot required to boot Unraid $VER."
  notify_unraid "normal" "Rollback to $VER Ready" "Restored Unraid $VER boot files. Reboot to complete rollback."
  echo "SUCCESS: Rollback to Unraid $VER staged! Reboot now to boot Unraid $VER."
}

delete_snapshot() {
  local VER="$1"
  [[ "$VER" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "ERROR: Invalid version: $VER" >&2; exit 1; }
  rm -rf "$SNAP_BASE/$VER"
  update_syslinux_rollback_entry ""
  log "Deleted rollback snapshot for Unraid $VER."
  echo "Deleted snapshot for Unraid $VER."
}

CMD="${1:-}"
case "$CMD" in
  check-and-snapshot) check_and_snapshot ;;
  create-now)
    VER="$(. "$UNRAID_VER_FILE" && echo "${version:-}")"
    create_snapshot "$VER" "0"
    ;;
  rollback) rollback_snapshot "${2:-}" "${3:-0}" ;;
  delete)   delete_snapshot "${2:-}" ;;
  *) echo "Usage: $0 <check-and-snapshot|create-now|rollback <ver> [0|1]|delete <ver>>" >&2; exit 1 ;;
esac
