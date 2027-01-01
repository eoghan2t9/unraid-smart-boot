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

# Extract an uploaded .zip or .tar.zst into STAGE and locate its config/ root directory
# Handles: (1) config/... at root, (2) <wrapper>/config/..., (3) flat super.dat/network.cfg/ident.cfg at root
extract_config_root() {
  local ARCHIVE="$1"
  local STAGE="$2"
  local LOWER="${ARCHIVE,,}"

  if [[ "$LOWER" == *.zip ]]; then
    unzip -oq "$ARCHIVE" -d "$STAGE"
  elif [[ "$LOWER" == *.tar.zst ]]; then
    zstd -dc "$ARCHIVE" | tar -C "$STAGE" -xf -
  elif [[ "$LOWER" == *.tar.gz || "$LOWER" == *.tgz ]]; then
    tar -C "$STAGE" -xzf "$ARCHIVE"
  else
    echo "ERROR: Unsupported archive format (use .zip, .tar.zst, or .tar.gz)" >&2
    return 1
  fi

  # 1. Standard /boot backup with config/ at top level
  if [[ -d "$STAGE/config" ]]; then
    echo "$STAGE/config"
    return 0
  fi
  # 2. Single wrapper directory containing config/ (e.g. tower-flash-backup-2027/config)
  local FOUND_CFG
  FOUND_CFG="$(find "$STAGE" -maxdepth 2 -type d -name "config" | head -n 1)"
  if [[ -n "$FOUND_CFG" && -d "$FOUND_CFG" ]]; then
    echo "$FOUND_CFG"
    return 0
  fi
  # 3. Flat zip of config/ contents directly
  if [[ -f "$STAGE/super.dat" || -f "$STAGE/network.cfg" || -f "$STAGE/ident.cfg" || -f "$STAGE/disk.cfg" || -d "$STAGE/plugins" ]]; then
    echo "$STAGE"
    return 0
  fi
  # 4. Single wrapper directory containing flat config files
  local FIRST_DIR
  FIRST_DIR="$(find "$STAGE" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  if [[ -n "$FIRST_DIR" ]] && [[ -f "$FIRST_DIR/super.dat" || -f "$FIRST_DIR/network.cfg" || -f "$FIRST_DIR/ident.cfg" || -f "$FIRST_DIR/disk.cfg" ]]; then
    echo "$FIRST_DIR"
    return 0
  fi

  echo "ERROR: Could not locate Unraid config files (super.dat, network.cfg, ident.cfg, etc.) inside archive." >&2
  return 1
}

# Parse an uploaded config archive and output JSON summary for WebGUI preview
inspect_config_archive() {
  local ARCHIVE="$1"
  [[ -f "$ARCHIVE" ]] || { echo "ERROR: Archive not found: $ARCHIVE" >&2; return 1; }

  local STAGE
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' RETURN

  local CFG_ROOT
  CFG_ROOT="$(extract_config_root "$ARCHIVE" "$STAGE")"

  local HAS_SUPER=0 HAS_DISK=0 POOLS_CNT=0 SHARES_CNT=0
  local HAS_NET=0 SERVER_NAME="" HAS_DOCKER=0 DOCKER_TMPLS=0
  local HAS_VM=0 PLUGINS_CNT=0 KEYS_CNT=0

  [[ -f "$CFG_ROOT/super.dat" ]] && HAS_SUPER=1
  [[ -f "$CFG_ROOT/disk.cfg" ]] && HAS_DISK=1
  [[ -d "$CFG_ROOT/pools" ]] && POOLS_CNT="$(find "$CFG_ROOT/pools" -maxdepth 1 -name '*.cfg' 2>/dev/null | wc -l | tr -d ' ')"
  [[ -d "$CFG_ROOT/shares" ]] && SHARES_CNT="$(find "$CFG_ROOT/shares" -maxdepth 1 -name '*.cfg' 2>/dev/null | wc -l | tr -d ' ')"
  [[ -f "$CFG_ROOT/network.cfg" ]] && HAS_NET=1
  if [[ -f "$CFG_ROOT/ident.cfg" ]]; then
    SERVER_NAME="$(grep -m1 '^NAME=' "$CFG_ROOT/ident.cfg" 2>/dev/null | cut -d= -f2- | tr -d '"\r\n' || true)"
  fi
  [[ -f "$CFG_ROOT/docker.cfg" ]] && HAS_DOCKER=1
  if [[ -d "$CFG_ROOT/plugins/dockerMan/templates-user" ]]; then
    DOCKER_TMPLS="$(find "$CFG_ROOT/plugins/dockerMan/templates-user" -maxdepth 1 -name '*.xml' 2>/dev/null | wc -l | tr -d ' ')"
  fi
  [[ -f "$CFG_ROOT/domain.cfg" ]] && HAS_VM=1
  if [[ -d "$CFG_ROOT/plugins" ]]; then
    PLUGINS_CNT="$(find "$CFG_ROOT/plugins" -maxdepth 1 -name '*.plg' 2>/dev/null | wc -l | tr -d ' ')"
  fi
  KEYS_CNT="$(find "$CFG_ROOT" -maxdepth 1 -name '*.key' 2>/dev/null | wc -l | tr -d ' ')"

  printf '{"ok":true,"server_name":"%s","has_super":%d,"has_disk_cfg":%d,"pools":%d,"shares":%d,"has_network":%d,"has_docker_cfg":%d,"docker_templates":%d,"has_vm_cfg":%d,"plugins":%d,"license_keys":%d}\n' \
    "${SERVER_NAME//\"/}" "$HAS_SUPER" "$HAS_DISK" "$POOLS_CNT" "$SHARES_CNT" "$HAS_NET" "$HAS_DOCKER" "$DOCKER_TMPLS" "$HAS_VM" "$PLUGINS_CNT" "$KEYS_CNT"
}

# Selectively restore parsed config categories onto /boot/config/
# Args: <archive_path> <comma_separated_categories>
# Categories: disks,network,docker,vm,plugins,keys
restore_config_archive() {
  local ARCHIVE="$1"
  local CATS="${2:-disks,network,docker,vm,plugins}"
  [[ -f "$ARCHIVE" ]] || { echo "ERROR: Archive not found: $ARCHIVE" >&2; return 1; }

  local STAGE
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' RETURN

  local CFG_ROOT
  CFG_ROOT="$(extract_config_root "$ARCHIVE" "$STAGE")"
  local DST_CFG="$BOOT_DIR/config"
  mkdir -p "$DST_CFG"

  # Take an automatic pre-restore safety snapshot of current /boot/config
  local SNAP_DIR="$BOOT_DIR/recovery"
  mkdir -p "$SNAP_DIR"
  local SNAP_FILE="$SNAP_DIR/pre-restore-config-$(date '+%Y%m%d-%H%M%S').tar.zst"
  log "Creating pre-restore snapshot of current $DST_CFG -> $(basename "$SNAP_FILE")..."
  tar -C "$BOOT_DIR" -cf - config 2>/dev/null | zstd -q -o "$SNAP_FILE" || true

  local RESTORED=()

  # 1. Disk & Array Assignments
  if [[ ",$CATS," == *",disks,"* ]]; then
    for F in super.dat disk.cfg parity-checks.log forcesync; do
      [[ -f "$CFG_ROOT/$F" ]] && cp -a "$CFG_ROOT/$F" "$DST_CFG/$F"
    done
    for F in "$CFG_ROOT"/smart-*.cfg; do
      [[ -f "$F" ]] && cp -a "$F" "$DST_CFG/"
    done
    for D in pools shares; do
      if [[ -d "$CFG_ROOT/$D" ]]; then
        mkdir -p "$DST_CFG/$D"
        cp -a "$CFG_ROOT/$D/." "$DST_CFG/$D/"
      fi
    done
    RESTORED+=("disks")
    log "Restored disk assignments, pools, and share configs."
  fi

  # 2. Network, Identity, Users, SSL/SSH/WireGuard, and go script
  if [[ ",$CATS," == *",network,"* ]]; then
    for F in network.cfg network-rules.cfg ident.cfg smb-extra.conf smb-fruit.conf passwd shadow smbpasswd drift machine-id; do
      [[ -f "$CFG_ROOT/$F" ]] && cp -a "$CFG_ROOT/$F" "$DST_CFG/$F"
    done
    for D in ssl ssh wireguard; do
      if [[ -d "$CFG_ROOT/$D" ]]; then
        mkdir -p "$DST_CFG/$D"
        cp -a "$CFG_ROOT/$D/." "$DST_CFG/$D/"
      fi
    done
    if [[ -f "$CFG_ROOT/go" ]]; then
      cp -a "$CFG_ROOT/go" "$DST_CFG/go"
      # Ensure Smart Boot Recovery auto-update hook stays present in /boot/config/go
      if ! grep -q "auto-update-recovery.sh" "$DST_CFG/go"; then
        cat >> "$DST_CFG/go" <<'GOEOF'

# Smart Boot Recovery: auto-initialize & rebuild recovery image after Unraid OS updates
[ -f /boot/recovery/auto-update-recovery.sh ] && /bin/bash /boot/recovery/auto-update-recovery.sh &
GOEOF
      fi
    fi
    RESTORED+=("network")
    log "Restored network, server identity, credentials, and go script."
  fi

  # 3. Docker Config & User Templates
  if [[ ",$CATS," == *",docker,"* ]]; then
    [[ -f "$CFG_ROOT/docker.cfg" ]] && cp -a "$CFG_ROOT/docker.cfg" "$DST_CFG/docker.cfg"
    if [[ -d "$CFG_ROOT/plugins/dockerMan" ]]; then
      mkdir -p "$DST_CFG/plugins/dockerMan"
      cp -a "$CFG_ROOT/plugins/dockerMan/." "$DST_CFG/plugins/dockerMan/"
    fi
    RESTORED+=("docker")
    log "Restored Docker config and user container templates."
  fi

  # 4. VM Manager Config
  if [[ ",$CATS," == *",vm,"* ]]; then
    [[ -f "$CFG_ROOT/domain.cfg" ]] && cp -a "$CFG_ROOT/domain.cfg" "$DST_CFG/domain.cfg"
    if [[ -d "$CFG_ROOT/plugins/dynamix.vm.manager" ]]; then
      mkdir -p "$DST_CFG/plugins/dynamix.vm.manager"
      cp -a "$CFG_ROOT/plugins/dynamix.vm.manager/." "$DST_CFG/plugins/dynamix.vm.manager/"
    fi
    RESTORED+=("vm")
    log "Restored VM manager config (domain.cfg & VM templates)."
  fi

  # 5. Community Plugins (.plg + plugin configs, without clobbering smart-boot-recovery)
  if [[ ",$CATS," == *",plugins,"* && -d "$CFG_ROOT/plugins" ]]; then
    mkdir -p "$DST_CFG/plugins"
    for ITEM in "$CFG_ROOT/plugins/"*; do
      [[ -e "$ITEM" ]] || continue
      local BNAME
      BNAME="$(basename "$ITEM")"
      [[ "$BNAME" == "smart-boot-recovery" || "$BNAME" == "smart-boot-recovery.plg" ]] && continue
      cp -a "$ITEM" "$DST_CFG/plugins/"
    done
    RESTORED+=("plugins")
    log "Restored community plugins and plugin configs."
  fi

  # 6. License Keys (opt-in only!)
  if [[ ",$CATS," == *",keys,"* ]]; then
    for K in "$CFG_ROOT/"*.key; do
      [[ -f "$K" ]] && cp -a "$K" "$DST_CFG/"
    done
    RESTORED+=("keys")
    log "Restored license *.key file(s) from archive."
  fi

  sync
  log "Config restore complete! Categories restored: ${RESTORED[*]}. Reboot required to bring array, network, Dockers, VMs, and plugins online."
  notify_unraid "normal" "Config Restore Complete" "Restored (${RESTORED[*]}) to $DST_CFG. Reboot to bring server online."
}

CMD="${1:-}"
ARG="${2:-}"
ARG3="${3:-}"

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
  inspect-config) inspect_config_archive "$ARG" ;;
  restore-config)
    exec 8>"$LOCK_FILE"
    if ! flock -n 8; then
      echo "Another backup/restore job is already running." >&2
      exit 1
    fi
    restore_config_archive "$ARG" "$ARG3"
    ;;
  *)
    echo "Usage: $0 <backup|verify|restore|delete|inspect-config|restore-config> <arg>" >&2
    exit 1
    ;;
esac
