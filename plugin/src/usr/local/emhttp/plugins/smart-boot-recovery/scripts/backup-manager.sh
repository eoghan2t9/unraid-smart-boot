#!/usr/bin/env bash
#
# backup-manager.sh
#
# Backup, verify, list, prune, and restore utility for Unraid Smart Boot Recovery:
#   - flash  : Full /boot USB flash backup (optionally excluding unraid-recovery.img)
#   - docker : Docker user templates + appdata (with optional graceful container stop/start)
#   - vm     : Libvirt VM XMLs, UEFI NVRAM, domain.cfg (+ optional sparse-aware vDisks)
#   - all    : Runs flash + docker + vm sequentially
#
# Can be invoked from the WebGUI or scheduled via Unraid User Scripts / cron.
#
# Usage:
#   backup-manager.sh backup <flash|docker|vm|all>
#   backup-manager.sh verify <archive_path>
#   backup-manager.sh restore <archive_path>
#   backup-manager.sh delete <archive_path>
#   backup-manager.sh list

set -euo pipefail

CFG_DIR="${SBR_CFG_DIR:-/boot/config/plugins/smart-boot-recovery}"
CFG_FILE="$CFG_DIR/settings.cfg"
LOG_FILE="${SBR_LOG_FILE:-/boot/recovery/backup.log}"
LOCK_FILE="/tmp/sbr-backup.lock"

# Defaults (overridden by settings.cfg)
BACKUP_DIR="/mnt/user/backups/smart-boot-recovery"
APPDATA_DIR="/mnt/user/appdata"
DOMAINS_DIR="/mnt/user/domains"
BOOT_DIR="${SBR_BOOT_DIR:-/boot}"
LIBVIRT_DIR="${SBR_LIBVIRT_DIR:-/etc/libvirt/qemu}"
STOP_DOCKERS="1"
INCLUDE_VDISKS="0"
EXCLUDE_REC_IMG="1"
KEEP_COUNT="5"

if [[ -f "$CFG_FILE" ]]; then
  # shellcheck source=/dev/null
  source "$CFG_FILE"
fi

log() {
  local TS
  TS="$(date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'now')"
  mkdir -p "$(dirname "$LOG_FILE")"
  echo "[$TS] $*" | tee -a "$LOG_FILE"
}

notify_unraid() {
  local LEVEL="$1" SUBJECT="$2" DESC="$3"
  local NOTIFY="/usr/local/emhttp/plugins/dynamix/scripts/notify"
  if [[ -x "$NOTIFY" ]]; then
    "$NOTIFY" -e "Smart Boot Recovery" -s "$SUBJECT" -d "$DESC" -i "$LEVEL" >/dev/null 2>&1 || true
  fi
}

# Ensure archive path is strictly inside BACKUP_DIR to prevent path traversal
validate_archive_path() {
  local TARGET="$1"
  local REAL_BASE REAL_TARGET
  REAL_BASE="$(realpath -m "$BACKUP_DIR")"
  REAL_TARGET="$(realpath -m "$TARGET")"
  if [[ "$REAL_TARGET" != "$REAL_BASE/"* || ! -f "$REAL_TARGET" ]]; then
    echo "ERROR: Invalid or missing archive path: $TARGET" >&2
    exit 1
  fi
}

prune_old_backups() {
  local PREFIX="$1"
  local KEEP="${KEEP_COUNT:-5}"
  [[ "$KEEP" =~ ^[0-9]+$ && "$KEEP" -gt 0 ]] || return 0
  local FILES=()
  while IFS= read -r f; do
    [[ -n "$f" ]] && FILES+=("$f")
  done < <(ls -1t "$BACKUP_DIR/${PREFIX}-"*.tar.zst 2>/dev/null || true)

  local COUNT=${#FILES[@]}
  if (( COUNT > KEEP )); then
    local i
    for (( i = KEEP; i < COUNT; i++ )); do
      log "Pruning old backup: $(basename "${FILES[$i]}")"
      rm -f "${FILES[$i]}" "${FILES[$i]}.sha256"
    done
  fi
}

backup_flash() {
  mkdir -p "$BACKUP_DIR"
  local TS OUT
  TS="$(date '+%Y%m%d-%H%M%S')"
  OUT="$BACKUP_DIR/flash-backup-${TS}.tar.zst"
  log "Starting USB flash backup ($BOOT_DIR -> $OUT)..."

  local EXCLUDES=()
  if [[ "${EXCLUDE_REC_IMG:-1}" == "1" ]]; then
    EXCLUDES+=(--exclude="recovery/unraid-recovery.img" --exclude="recovery/unraid-recovery.img.sha256")
  fi

  tar -C "$BOOT_DIR" "${EXCLUDES[@]}" -cf - . | zstd -T0 -3 -q -o "$OUT"
  sha256sum "$OUT" | awk '{print $1}' > "${OUT}.sha256"
  log "Flash backup complete: $(basename "$OUT") ($(du -h "$OUT" | awk '{print $1}'))"
  prune_old_backups "flash-backup"
  notify_unraid "normal" "Flash Backup Complete" "Created $(basename "$OUT")."
}

backup_docker() {
  mkdir -p "$BACKUP_DIR"
  local TS OUT
  TS="$(date '+%Y%m%d-%H%M%S')"
  OUT="$BACKUP_DIR/docker-backup-${TS}.tar.zst"
  log "Starting Docker backup (templates + $APPDATA_DIR -> $OUT)..."

  local RUNNING_CONTAINERS=()
  if [[ "${STOP_DOCKERS:-1}" == "1" ]] && command -v docker >/dev/null 2>&1; then
    while IFS= read -r cid; do
      [[ -n "$cid" ]] && RUNNING_CONTAINERS+=("$cid")
    done < <(docker ps -q 2>/dev/null || true)

    if (( ${#RUNNING_CONTAINERS[@]} > 0 )); then
      log "Stopping ${#RUNNING_CONTAINERS[@]} running Docker container(s) for consistent backup..."
      docker stop "${RUNNING_CONTAINERS[@]}" >/dev/null 2>&1 || true
    fi
  fi

  local STAGE
  STAGE="$(mktemp -d)"
  # Always restart stopped containers even if tar fails
  cleanup_docker() {
    rm -rf "$STAGE"
    if (( ${#RUNNING_CONTAINERS[@]} > 0 )) && command -v docker >/dev/null 2>&1; then
      log "Restarting ${#RUNNING_CONTAINERS[@]} Docker container(s)..."
      docker start "${RUNNING_CONTAINERS[@]}" >/dev/null 2>&1 || true
    fi
  }
  trap cleanup_docker RETURN

  local TAR_ARGS=()
  local TMPL_DIR="$BOOT_DIR/config/plugins/dockerMan/templates-user"
  if [[ -d "$TMPL_DIR" ]]; then
    mkdir -p "$STAGE/templates-user"
    cp -a "$TMPL_DIR/." "$STAGE/templates-user/" 2>/dev/null || true
    TAR_ARGS+=(-C "$STAGE" "templates-user")
  fi
  if [[ -f "$BOOT_DIR/config/docker.cfg" ]]; then
    cp -a "$BOOT_DIR/config/docker.cfg" "$STAGE/docker.cfg"
    TAR_ARGS+=(-C "$STAGE" "docker.cfg")
  fi
  if [[ -d "$APPDATA_DIR" ]]; then
    TAR_ARGS+=(-C "$(dirname "$APPDATA_DIR")" "$(basename "$APPDATA_DIR")")
  else
    log "WARNING: Appdata directory not found at $APPDATA_DIR; backing up templates only."
  fi

  if (( ${#TAR_ARGS[@]} == 0 )); then
    log "ERROR: Nothing found to back up for Docker."
    return 1
  fi

  tar -S "${TAR_ARGS[@]}" -cf - | zstd -T0 -3 -q -o "$OUT"
  sha256sum "$OUT" | awk '{print $1}' > "${OUT}.sha256"
  log "Docker backup complete: $(basename "$OUT") ($(du -h "$OUT" | awk '{print $1}'))"
  prune_old_backups "docker-backup"
  notify_unraid "normal" "Docker Backup Complete" "Created $(basename "$OUT")."
}

backup_vm() {
  mkdir -p "$BACKUP_DIR"
  local TS OUT
  TS="$(date '+%Y%m%d-%H%M%S')"
  OUT="$BACKUP_DIR/vm-backup-${TS}.tar.zst"
  log "Starting VM backup (XMLs + NVRAM$( [[ "${INCLUDE_VDISKS:-0}" == "1" ]] && echo " + vDisks" ) -> $OUT)..."

  local STAGE
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' RETURN

  local TAR_ARGS=()
  if [[ -d "$LIBVIRT_DIR" ]]; then
    mkdir -p "$STAGE/libvirt-qemu"
    cp -a "$LIBVIRT_DIR/"*.xml "$STAGE/libvirt-qemu/" 2>/dev/null || true
    if [[ -d "$LIBVIRT_DIR/nvram" ]]; then
      cp -a "$LIBVIRT_DIR/nvram" "$STAGE/libvirt-qemu/" 2>/dev/null || true
    fi
    TAR_ARGS+=(-C "$STAGE" "libvirt-qemu")
  fi
  if [[ -f "$BOOT_DIR/config/domain.cfg" ]]; then
    cp -a "$BOOT_DIR/config/domain.cfg" "$STAGE/domain.cfg"
    TAR_ARGS+=(-C "$STAGE" "domain.cfg")
  fi

  if [[ "${INCLUDE_VDISKS:-0}" == "1" ]]; then
    if [[ -d "$DOMAINS_DIR" ]]; then
      TAR_ARGS+=(-C "$(dirname "$DOMAINS_DIR")" "$(basename "$DOMAINS_DIR")")
    else
      log "WARNING: VM domains directory not found at $DOMAINS_DIR."
    fi
  fi

  if (( ${#TAR_ARGS[@]} == 0 )); then
    log "ERROR: Nothing found to back up for VMs."
    return 1
  fi

  tar -S "${TAR_ARGS[@]}" -cf - | zstd -T0 -3 -q -o "$OUT"
  sha256sum "$OUT" | awk '{print $1}' > "${OUT}.sha256"
  log "VM backup complete: $(basename "$OUT") ($(du -h "$OUT" | awk '{print $1}'))"
  prune_old_backups "vm-backup"
  notify_unraid "normal" "VM Backup Complete" "Created $(basename "$OUT")."
}

verify_archive() {
  local ARCHIVE="$1"
  validate_archive_path "$ARCHIVE"
  local SHA_FILE="${ARCHIVE}.sha256"
  if [[ ! -f "$SHA_FILE" ]]; then
    echo "FAIL: Missing checksum file $(basename "$SHA_FILE")"
    return 1
  fi
  local ACT EXP
  ACT="$(sha256sum "$ARCHIVE" | awk '{print $1}')"
  EXP="$(head -c 64 "$SHA_FILE")"
  if [[ "$ACT" != "$EXP" ]]; then
    echo "FAIL: SHA-256 mismatch on $(basename "$ARCHIVE") (expected $EXP, got $ACT)"
    return 1
  fi
  if ! zstd -tq "$ARCHIVE" 2>/dev/null; then
    echo "FAIL: zstd stream integrity check failed on $(basename "$ARCHIVE")"
    return 1
  fi
  echo "OK: $(basename "$ARCHIVE") verified (SHA-256: $ACT)"
}

restore_archive() {
  local ARCHIVE="$1"
  validate_archive_path "$ARCHIVE"
  local BASE
  BASE="$(basename "$ARCHIVE")"

  log "Verifying $BASE before restore..."
  verify_archive "$ARCHIVE"

  case "$BASE" in
    flash-backup-*.tar.zst)
      log "Restoring USB flash backup $BASE to $BOOT_DIR (preserving license *.key files)..."
      zstd -dc "$ARCHIVE" | tar -C "$BOOT_DIR" --exclude="config/*.key" -xf -
      sync
      log "Flash restore complete. Reboot recommended to apply restored boot/config files."
      notify_unraid "normal" "Flash Restore Complete" "Restored $BASE to $BOOT_DIR (reboot recommended)."
      ;;

    docker-backup-*.tar.zst)
      log "Restoring Docker backup $BASE..."
      local RUNNING_CONTAINERS=()
      if command -v docker >/dev/null 2>&1; then
        while IFS= read -r cid; do
          [[ -n "$cid" ]] && RUNNING_CONTAINERS+=("$cid")
        done < <(docker ps -q 2>/dev/null || true)
        if (( ${#RUNNING_CONTAINERS[@]} > 0 )); then
          log "Stopping ${#RUNNING_CONTAINERS[@]} running container(s) before restore..."
          docker stop "${RUNNING_CONTAINERS[@]}" >/dev/null 2>&1 || true
        fi
      fi
      local STAGE
      STAGE="$(mktemp -d)"
      cleanup_docker_restore() {
        rm -rf "$STAGE"
        if (( ${#RUNNING_CONTAINERS[@]} > 0 )) && command -v docker >/dev/null 2>&1; then
          log "Restarting ${#RUNNING_CONTAINERS[@]} Docker container(s)..."
          docker start "${RUNNING_CONTAINERS[@]}" >/dev/null 2>&1 || true
        fi
      }
      trap cleanup_docker_restore RETURN

      zstd -dc "$ARCHIVE" | tar -C "$STAGE" -xf -
      if [[ -d "$STAGE/templates-user" ]]; then
        mkdir -p "$BOOT_DIR/config/plugins/dockerMan/templates-user"
        cp -a "$STAGE/templates-user/." "$BOOT_DIR/config/plugins/dockerMan/templates-user/"
      fi
      if [[ -f "$STAGE/docker.cfg" ]]; then
        cp -a "$STAGE/docker.cfg" "$BOOT_DIR/config/docker.cfg"
      fi
      local APP_BASE
      APP_BASE="$(basename "$APPDATA_DIR")"
      if [[ -d "$STAGE/$APP_BASE" ]]; then
        mkdir -p "$APPDATA_DIR"
        cp -a "$STAGE/$APP_BASE/." "$APPDATA_DIR/"
      fi
      sync
      log "Docker restore complete from $BASE."
      notify_unraid "normal" "Docker Restore Complete" "Restored $BASE."
      ;;

    vm-backup-*.tar.zst)
      log "Restoring VM backup $BASE..."
      local STAGE
      STAGE="$(mktemp -d)"
      trap 'rm -rf "$STAGE"' RETURN
      zstd -dc "$ARCHIVE" | tar -C "$STAGE" -xf -
      if [[ -d "$STAGE/libvirt-qemu" ]]; then
        mkdir -p "$LIBVIRT_DIR"
        cp -a "$STAGE/libvirt-qemu/." "$LIBVIRT_DIR/"
        if command -v virsh >/dev/null 2>&1; then
          for XML in "$STAGE/libvirt-qemu/"*.xml; do
            [[ -f "$XML" ]] && virsh define "$XML" >/dev/null 2>&1 || true
          done
        fi
      fi
      if [[ -f "$STAGE/domain.cfg" ]]; then
        cp -a "$STAGE/domain.cfg" "$BOOT_DIR/config/domain.cfg"
      fi
      local DOM_BASE
      DOM_BASE="$(basename "$DOMAINS_DIR")"
      if [[ -d "$STAGE/$DOM_BASE" ]]; then
        mkdir -p "$DOMAINS_DIR"
        cp -a "$STAGE/$DOM_BASE/." "$DOMAINS_DIR/"
      fi
      sync
      log "VM restore complete from $BASE."
      notify_unraid "normal" "VM Restore Complete" "Restored $BASE."
      ;;

    *)
      echo "ERROR: Unrecognized backup archive type: $BASE" >&2
      return 1
      ;;
  esac
}

delete_archive() {
  local ARCHIVE="$1"
  validate_archive_path "$ARCHIVE"
  rm -f "$ARCHIVE" "${ARCHIVE}.sha256"
  log "Deleted backup archive: $(basename "$ARCHIVE")"
  echo "Deleted $(basename "$ARCHIVE")."
}

CMD="${1:-}"
ARG="${2:-}"

case "$CMD" in
  backup)
    exec 8>"$LOCK_FILE"
    if ! flock -n 8; then
      echo "Another backup/restore job is already running." >&2
      exit 1
    fi
    case "$ARG" in
      flash)  backup_flash ;;
      docker) backup_docker ;;
      vm)     backup_vm ;;
      all)    backup_flash; backup_docker; backup_vm ;;
      *)      echo "Usage: $0 backup <flash|docker|vm|all>" >&2; exit 1 ;;
    esac
    ;;
  verify)  verify_archive "$ARG" ;;
  restore)
    exec 8>"$LOCK_FILE"
    if ! flock -n 8; then
      echo "Another backup/restore job is already running." >&2
      exit 1
    fi
    restore_archive "$ARG"
    ;;
  delete)  delete_archive "$ARG" ;;
  *)
    echo "Usage: $0 <backup|verify|restore|delete> <arg>" >&2
    exit 1
    ;;
esac
