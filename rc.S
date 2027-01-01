#!/bin/bash
#
# script: rc.S
#
# System initialization script.
# Mostly written by: Patrick J. Volkerding, <volkerdi@slackware.com>
#
# LimeTech - modified for Unraid OS
# Bergware - modified for Unraid OS, October 2023
# Smart Boot Recovery - self-healing checksum verification & auto-repair

# functions to echo command to console and dmesg and then run it
log() {
  echo "rc.S: $@" | tee >/dev/kmsg
}
run(){
  log "$@"
  "$@" &>/dev/null
}

# Set the path.
PATH=/usr/local/sbin:/usr/sbin:/sbin:/usr/local/bin:/usr/bin:/bin

# Mount /dev on a devtmpfs
/bin/mkdir -p /dev
/sbin/mount -n -t devtmpfs devtmpfs /dev

# Mount /proc if it is not already mounted:
if [[ ! -d /proc/sys ]]; then
  /sbin/mount -v proc /proc -n -t proc 2>/dev/null
fi

# Mount /sys if it is not already mounted:
if [[ ! -d /sys/kernel ]]; then
  /sbin/mount -v sysfs /sys -n -t sysfs 2>/dev/null
fi

# The efivarfs filesystem is used for reading and writing EFI variables, such
# as the boot menu entries. By default efivarfs will be mounted read-write on
# the /sys/firmware/efi/efivars directory. To modify this behavior, edit the
# file: /etc/default/efivarfs
# Only try to mount if this directory exists (so the kernel supports efivarfs):
if [[ -d /sys/firmware/efi/efivars ]]; then
  # Only try to mount if efivarfs is not already mounted:
  if ! /sbin/mount | /bin/grep -wq efivarfs; then
    # Mount according to /etc/default/efivarfs:
    if [[ -r /etc/default/efivarfs ]]; then
      . /etc/default/efivarfs
    else # default
      EFIVARFS="rw"
    fi
    case "$EFIVARFS" in
    'rw')
      /sbin/mount -o rw -t efivarfs none /sys/firmware/efi/efivars
      ;;
    'ro')
      /sbin/mount -o ro -t efivarfs none /sys/firmware/efi/efivars
      ;;
    esac
  fi
fi

# If /run exists, mount a tmpfs on it (unless the
# initrd has already done so):
if [[ -d /run ]]; then
  if ! /bin/grep -wq "tmpfs /run tmpfs" /proc/mounts; then
    /sbin/mount -v -n -t tmpfs tmpfs /run -o mode=0755,size=128M,nodev,nosuid,noexec
  fi
fi

# LimeTech - mount debugfs
/sbin/mount -v -t debugfs none /sys/kernel/debug

# function to terminate the boot sequence
abort() {
  /bin/umount -a
  read -p "$1 - press ENTER key to reboot..."
  echo
  /sbin/reboot -fd
}

# LimeTech - check for unraid-specific parameters passed on kernel command line
TIMEOUT="30"
LABEL="UNRAID"
UUID=""
ROOT=""
VERS=""
RECOVER=""
NET_RECOVER=""
ROLLBACK_VER=""
UNRAIDBOOT="" # this is deprecated
set -- $(/bin/cat /proc/cmdline)
for x in "$@"; do
  case "$x" in
  unraidtimeout=*)
    TIMEOUT="${x#unraidtimeout=}"
    ;;
  unraidlabel=*)
    LABEL="${x#unraidlabel=}"
    ;;
  unraiduuid=*)
    UUID="${x#unraiduuid=}"
    ;;
  unraidvers=*)
    VERS="${x#unraidvers=}"
    ;;
  unraidrecover)
    RECOVER="1"
    ;;
  unraidnetrecover)
    NET_RECOVER="1"
    RECOVER="1"
    ;;
  unraidrollback=*)
    ROLLBACK_VER="${x#unraidrollback=}"
    ;;
  unraidboot=*)
    UNRAIDBOOT="${x#unraidboot=}"
    ;;
  root=*)
    ROOT="${x#root=}"
    ;;
  esac
done

# find which device/partition has the label LABEL or uuid UUID 
DEVICE=""
FSTYPE=""

find_device() {
  # wait for at least one device to come online
  for (( ; TIMEOUT > 0; TIMEOUT-- )); do
    if [[ -n "$UNRAIDBOOT" ]]; then
      DEVICE=$(/sbin/blkid -c /dev/null -L "$UNRAIDBOOT")
    elif [[ -n "$UUID" ]]; then
      DEVICE=$(/sbin/blkid -c /dev/null -U "$UUID")
    else
      DEVICE=$(/sbin/blkid -c /dev/null -L "$LABEL")
    fi
    if [[ -n $DEVICE ]]; then
      FSTYPE=$(/sbin/blkid -c /dev/null -s TYPE -o value "$DEVICE")
      if [[ "$FSTYPE" == "zfs_member" ]]; then
        # create list of all zfs members of this pool UUID
        ALL_DEVS=$(/sbin/blkid -c /dev/null -t UUID="$UUID" -o device)
        DEVICE=""
        for DEV in $ALL_DEVS; do
          log "found $FSTYPE $DEV with uuid $UUID"
          if [[ -z $DEVICE ]]; then
            DEVICE="$DEV"
          else
            DEVICE="$DEVICE $DEV"
          fi
        done
	# check for resizing boot partitions
	/sbin/resize_boot $DEVICE
        # import the pool, if all devices are present pool will be 'healthy'
      	TIME0=$SECONDS
        if ! /sbin/zpool import -d ${DEVICE// / -d } -N "$UUID" ; then
          log "zpool import failed"
          return 1
        fi
        POOL=$(/sbin/zpool list -H -o name)
        if POOL_HEALTH=$(/sbin/zpool get -H -o value health "$POOL") && [[ "$POOL_HEALTH" == "ONLINE" ]]; then
          log "pool is healthy"
          # check for resizing the pool (only if healthy)
          /sbin/zpool online -e "$POOL" $DEVICE
          return 0
        fi
        # a device is missing, maybe wait for it to come online
     	TIMEOUT=$(( TIMEOUT - (SECONDS - TIME0) ))
        if (( TIMEOUT < 2 )); then
          log "pool is degraded"
          return 0
        fi
        /sbin/zpool export "$POOL"
      else
        # non-ZFS case
        log "found $DEVICE"
        return 0
      fi
    fi
    echo "Timeout in $TIMEOUT"
    /bin/sleep 1
  done
  # timeout - no device found
  return 1
}  

# we're going to need this
/sbin/modprobe zfs

# LimeTech - poll for boot device(s)
# this serves to synchronize this script with kernel device discovery
log "waiting up to $TIMEOUT sec for boot device(s) to come online ... "
find_device || abort "not found"

# mount detected device(s) on /boot
if [[ "$FSTYPE" = "zfs_member" ]]; then
  run /sbin/zfs set -u mountpoint=/boot "$POOL/boot"
  run /sbin/zfs mount "$POOL/boot" || abort "mount failure"

elif [[ "$FSTYPE" = "vfat" ]]; then
  log "Checking $DEVICE ..."
  FSCK=$(/sbin/fsck.fat -a -w $DEVICE 2>/dev/null)
  if [[ "$FSCK" == *"differences between boot sector and its backup"* ]] ; then
    /sbin/fsck.fat -w $DEVICE 2>/dev/null <<< "1"
  else
    log "$FSCK"
  fi
  /sbin/mount -v -t vfat -o auto,rw,flush,noatime,nodiratime,dmask=77,fmask=177,shortname=mixed $DEVICE /boot || abort "mount failure"

else
  abort "unsupported file system $FSTYPE"
fi

# Smart Boot Recovery configuration
RECOVERY_DIR="/boot/recovery"
RECOVERY_IMG="$RECOVERY_DIR/unraid-recovery.img"
RECOVERY_MNT="/tmp/unraid-recovery"
RECOVERY_LOG="$RECOVERY_DIR/repair.log"
RECOVERY_ATTEMPTS="$RECOVERY_DIR/.repair_attempts"
MAX_REPAIR_ATTEMPTS=2
NET_REC_BIN="/opt/recovery/bin"
NET_REC_LIB="/opt/recovery/lib64"

# clean reboot helper after successful recovery
recovery_reboot() {
  local MSG="$1"
  log "$MSG"
  /bin/sync
  if /bin/mountpoint -q "$RECOVERY_MNT" 2>/dev/null; then
    /bin/umount "$RECOVERY_MNT" 2>/dev/null
  fi
  if /bin/mountpoint -q /tmp/net-recovery 2>/dev/null; then
    /bin/umount /tmp/net-recovery 2>/dev/null
  fi
  if [[ "$FSTYPE" = "zfs_member" && -n "$POOL" ]]; then
    /sbin/zfs umount "$POOL/boot" 2>/dev/null
    /sbin/zpool export "$POOL" 2>/dev/null
  else
    /bin/umount /boot 2>/dev/null
  fi
  /bin/umount -a 2>/dev/null
  echo "$MSG"
  echo "Rebooting automatically in 3 seconds..."
  /bin/sleep 3
  /sbin/reboot -fd
}

# check a single boot file; returns 0 if healthy, 1 if missing or checksum mismatch
bzcheck_one() {
  local BZDIR="$1"
  local BZFILE="$2"
  log "Verifying $BZDIR/$BZFILE checksum ..."
  if [[ ! -f "/$BZDIR/$BZFILE" ]]; then
    log "ERROR: /$BZDIR/$BZFILE is missing"
    return 1
  fi
  local BZFILECHK="$BZFILE.sha256"
  if [[ ! -f "/$BZDIR/$BZFILECHK" ]]; then
    log "ERROR: /$BZDIR/$BZFILECHK is missing"
    return 1
  fi
  local HASH1=$(/bin/sha256sum "/$BZDIR/$BZFILE" 2>/dev/null)
  local HASH2=$(/bin/cat "/$BZDIR/$BZFILECHK" 2>/dev/null)
  if [[ -z "$HASH1" || -z "$HASH2" || "${HASH1:0:64}" != "${HASH2:0:64}" ]]; then
    log "ERROR: $BZFILE checksum mismatch (expected ${HASH2:0:16}..., got ${HASH1:0:16}...)"
    return 1
  fi
  return 0
}

# mount recovery image (supports both squashfs and ext4) and verify OS version match
mount_recovery_img() {
  if [[ ! -f "$RECOVERY_IMG" ]]; then
    log "Recovery image not found at $RECOVERY_IMG"
    return 1
  fi
  /bin/mkdir -p "$RECOVERY_MNT"
  local IMG_FS=$(/sbin/blkid -c /dev/null -s TYPE -o value "$RECOVERY_IMG" 2>/dev/null)
  if [[ "$IMG_FS" == "ext4" ]]; then
    /sbin/modprobe ext4 2>/dev/null || true
    if ! /sbin/mount -r -t ext4 -o loop,ro,noload "$RECOVERY_IMG" "$RECOVERY_MNT"; then
      log "Failed to mount ext4 recovery image $RECOVERY_IMG"
      return 1
    fi
  elif [[ "$IMG_FS" == "squashfs" || -z "$IMG_FS" ]]; then
    if ! /sbin/mount -r -t squashfs "$RECOVERY_IMG" "$RECOVERY_MNT"; then
      log "Failed to mount squashfs recovery image $RECOVERY_IMG"
      return 1
    fi
  else
    log "Unsupported recovery image filesystem: $IMG_FS"
    return 1
  fi
  local CURRENT_VER=""
  if [[ -f /etc/unraid-version ]]; then
    CURRENT_VER=$(. /etc/unraid-version && echo "$version")
  fi
  local IMG_VER=""
  if [[ -f "$RECOVERY_MNT/version" ]]; then
    IMG_VER=$(/bin/cat "$RECOVERY_MNT/version" | /bin/tr -d ' \r\n')
  fi
  if [[ -n "$CURRENT_VER" && "$IMG_VER" != "$CURRENT_VER" ]]; then
    log "ERROR: Recovery image version ($IMG_VER) does not match OS version ($CURRENT_VER)"
    /bin/umount "$RECOVERY_MNT" 2>/dev/null
    return 1
  fi
  return 0
}

# repair a single faulty file from a source directory (mounted recovery image or extracted zip)
repair_one_file() {
  local BZDIR="$1"
  local BZFILE="$2"
  local SRC_DIR="${3:-$RECOVERY_MNT}"
  local SRC="$SRC_DIR/$BZFILE"
  local SRC_CHK="$SRC_DIR/$BZFILE.sha256"
  local DST="/$BZDIR/$BZFILE"
  local DST_CHK="/$BZDIR/$BZFILE.sha256"

  if [[ ! -f "$SRC" || ! -f "$SRC_CHK" ]]; then
    log "ERROR: $BZFILE or $BZFILE.sha256 not found in $SRC_DIR"
    return 1
  fi

  local GOLDEN_HASH=$(/bin/cat "$SRC_CHK" 2>/dev/null)
  GOLDEN_HASH="${GOLDEN_HASH:0:64}"
  if [[ ${#GOLDEN_HASH} -ne 64 ]]; then
    log "ERROR: Invalid golden checksum for $BZFILE in $SRC_DIR"
    return 1
  fi

  # Verify the backup copy itself before restoring
  local SRC_HASH=$(/bin/sha256sum "$SRC" 2>/dev/null)
  if [[ "${SRC_HASH:0:64}" != "$GOLDEN_HASH" ]]; then
    log "ERROR: Source copy of $BZFILE in $SRC_DIR is corrupted"
    return 1
  fi

  # If the boot file itself actually matches the golden hash, only restore .sha256
  if [[ -f "$DST" ]]; then
    local CUR_HASH=$(/bin/sha256sum "$DST" 2>/dev/null)
    if [[ "${CUR_HASH:0:64}" == "$GOLDEN_HASH" ]]; then
      log "File $BZFILE is intact; restoring $BZFILE.sha256 only ..."
      /bin/cp -f "$SRC_CHK" "$DST_CHK" || return 1
      /bin/sync
      return 0
    fi
  fi

  # Check available space on /$BZDIR to decide atomic temp-file swap vs in-place replace
  local SRC_SIZE=$(/bin/stat -c %s "$SRC" 2>/dev/null || echo 0)
  local AVAIL_BYTES=$(/bin/df -B1 --output=avail "/$BZDIR" 2>/dev/null | /bin/tail -n 1 | /bin/tr -d ' ')
  local TARGET_TMP="$DST.repair"

  log "Restoring $BZFILE ($SRC_SIZE bytes) ..."
  if [[ -n "$AVAIL_BYTES" && "$AVAIL_BYTES" -gt $(( SRC_SIZE + 16777216 )) ]]; then
    /bin/rm -f "$TARGET_TMP"
    /bin/cp "$SRC" "$TARGET_TMP" || { /bin/rm -f "$TARGET_TMP"; return 1; }
    /bin/sync
    # Drop page cache so read-back verification actually reads from flash media
    echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
    local VERIFY_HASH=$(/bin/sha256sum "$TARGET_TMP" 2>/dev/null)
    if [[ "${VERIFY_HASH:0:64}" != "$GOLDEN_HASH" ]]; then
      log "ERROR: Flash read-back verification failed for $BZFILE"
      /bin/rm -f "$TARGET_TMP"
      return 1
    fi
    /bin/mv -f "$TARGET_TMP" "$DST" || return 1
  else
    log "Low free space on /$BZDIR ($AVAIL_BYTES bytes); replacing $BZFILE in-place ..."
    /bin/rm -f "$DST"
    /bin/cp "$SRC" "$DST" || return 1
    /bin/sync
    echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
    local VERIFY_HASH=$(/bin/sha256sum "$DST" 2>/dev/null)
    if [[ "${VERIFY_HASH:0:64}" != "$GOLDEN_HASH" ]]; then
      log "ERROR: Flash read-back verification failed for $BZFILE"
      return 1
    fi
  fi

  /bin/cp -f "$SRC_CHK" "$DST_CHK" || return 1
  /bin/sync
  log "Successfully repaired and verified $BZFILE"
  return 0
}

# run bundled curl/unzip from /opt/recovery/bin (falls back to PATH if available)
rec_curl() {
  if [[ -x "$NET_REC_BIN/curl" ]]; then
    LD_LIBRARY_PATH="$NET_REC_LIB:/lib64:/usr/lib64" "$NET_REC_BIN/curl" --cacert /etc/ssl/certs/ca-certificates.crt "$@" 2>/dev/null \
      || LD_LIBRARY_PATH="$NET_REC_LIB:/lib64:/usr/lib64" "$NET_REC_BIN/curl" --capath /etc/ssl/certs "$@"
  else
    curl "$@"
  fi
}

rec_unzip() {
  if [[ -x "$NET_REC_BIN/unzip" ]]; then
    LD_LIBRARY_PATH="$NET_REC_LIB:/lib64:/usr/lib64" "$NET_REC_BIN/unzip" "$@"
  else
    unzip "$@"
  fi
}

# bring up wired Ethernet (and Wi-Fi if configured) during early boot
net_bring_up() {
  log "Initializing early-boot networking (udev + NIC/Wi-Fi drivers) ..."
  /sbin/ip link set lo up 2>/dev/null || true

  # Trigger udev to load wired NIC and Wi-Fi kernel modules + bundled /lib/firmware
  if [[ -x /sbin/udevd ]]; then
    /sbin/udevd --daemon 2>/dev/null || true
    /sbin/udevadm trigger --action=add --subsystem-match=net 2>/dev/null || true
    /sbin/udevadm trigger --action=add --subsystem-match=pci 2>/dev/null || true
    /sbin/udevadm settle --timeout=10 2>/dev/null || true
  fi

  # Read Unraid's /boot/config/network.cfg (read-only) for DHCP vs static IP
  local USE_DHCP="yes" IPADDR="" NETMASK="" GATEWAY="" DNS_SERVER1=""
  if [[ -f /boot/config/network.cfg ]]; then
    eval "$(/bin/grep -E '^(USE_DHCP|IPADDR|NETMASK|GATEWAY|DNS_SERVER1)=' /boot/config/network.cfg | /bin/tr -d '\r')" 2>/dev/null || true
  fi

  # Bring up all non-loopback interfaces and collect wired vs wireless lists
  local WIRED_IFACES=() WIFI_IFACES=() IFACE
  for P in /sys/class/net/*; do
    IFACE="${P##*/}"
    [[ "$IFACE" == "lo" ]] && continue
    /sbin/ip link set "$IFACE" up 2>/dev/null || true
    if [[ -d "/sys/class/net/$IFACE/wireless" ]]; then
      WIFI_IFACES+=("$IFACE")
    else
      WIRED_IFACES+=("$IFACE")
    fi
  done
  /bin/sleep 2

  # Try static IP on first wired interface with carrier if USE_DHCP=no
  if [[ "$USE_DHCP" == "no" && -n "$IPADDR" && -n "$GATEWAY" ]]; then
    for IFACE in "${WIRED_IFACES[@]}"; do
      if [[ "$(/bin/cat /sys/class/net/$IFACE/carrier 2>/dev/null)" == "1" ]]; then
        log "Configuring static IP $IPADDR on $IFACE (gw $GATEWAY) ..."
        /sbin/ip addr flush dev "$IFACE" 2>/dev/null || true
        /sbin/ip addr add "$IPADDR/${NETMASK:-24}" dev "$IFACE" 2>/dev/null || true
        /sbin/ip route replace default via "$GATEWAY" dev "$IFACE" 2>/dev/null || true
        {
          [[ -n "$DNS_SERVER1" ]] && echo "nameserver $DNS_SERVER1"
          echo "nameserver 1.1.1.1"
          echo "nameserver 8.8.8.8"
        } > /etc/resolv.conf
        if rec_curl -fsSI --connect-timeout 8 "https://releases.unraid.net/json" >/dev/null 2>&1; then
          log "Network online via static IP on $IFACE"
          return 0
        fi
      fi
    done
  fi

  # Try DHCP on wired Ethernet interfaces with carrier
  for IFACE in "${WIRED_IFACES[@]}"; do
    if [[ "$(/bin/cat /sys/class/net/$IFACE/carrier 2>/dev/null)" == "1" ]]; then
      log "Requesting DHCP lease on $IFACE ..."
      /sbin/dhcpcd -4 -t 15 "$IFACE" >/dev/null 2>&1 || true
      [[ ! -s /etc/resolv.conf ]] && printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
      if rec_curl -fsSI --connect-timeout 8 "https://releases.unraid.net/json" >/dev/null 2>&1; then
        log "Network online via DHCP on $IFACE"
        return 0
      fi
    fi
  done

  # Fallback to Wi-Fi if wireless interface + wpa_supplicant + config exist
  local WPA_CONF=""
  [[ -f /boot/config/wpa_supplicant.conf ]] && WPA_CONF="/boot/config/wpa_supplicant.conf"
  [[ -z "$WPA_CONF" && -f /boot/recovery/wpa_supplicant.conf ]] && WPA_CONF="/boot/recovery/wpa_supplicant.conf"
  if [[ ${#WIFI_IFACES[@]} -gt 0 && -n "$WPA_CONF" && -x "$NET_REC_BIN/wpa_supplicant" ]]; then
    for IFACE in "${WIFI_IFACES[@]}"; do
      log "Connecting Wi-Fi on $IFACE using $WPA_CONF ..."
      LD_LIBRARY_PATH="$NET_REC_LIB:/lib64:/usr/lib64" "$NET_REC_BIN/wpa_supplicant" -B -i "$IFACE" -c "$WPA_CONF" >/dev/null 2>&1 || true
      /bin/sleep 4
      /sbin/dhcpcd -4 -t 15 "$IFACE" >/dev/null 2>&1 || true
      [[ ! -s /etc/resolv.conf ]] && printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf
      if rec_curl -fsSI --connect-timeout 8 "https://releases.unraid.net/json" >/dev/null 2>&1; then
        log "Network online via Wi-Fi on $IFACE"
        return 0
      fi
    done
  fi

  log "ERROR: Unable to reach releases.unraid.net over wired or Wi-Fi network"
  return 1
}

# query releases.unraid.net for matching/latest stable or beta/RC (next) release
# sets: NET_VER, NET_URL, NET_SHA
net_probe_release() {
  local CURRENT_VER="$1"
  NET_VER="" NET_URL="" NET_SHA=""

  if [[ "$CURRENT_VER" =~ -(beta|rc) ]]; then
    log "Detected prerelease OS ($CURRENT_VER); probing Unraid 'next' channel ..."
    local JSON
    JSON="$(rec_curl -fsSL --connect-timeout 15 "https://releases.unraid.net/os?branch=next&current_version=7.0.0")" || return 1
    NET_VER="$(echo "$JSON" | /bin/awk -F'"' '/"version"[[:space:]]*:/ {print $4; exit}')"
    NET_SHA="$(echo "$JSON" | /bin/awk -F'"' '/"sha256"[[:space:]]*:/ {print $4; exit}')"
    local CLOG
    CLOG="$(echo "$JSON" | /bin/awk -F'"' '/"changelog"[[:space:]]*:/ {print $4; exit}')"
    if [[ -n "$CLOG" ]]; then
      NET_URL="${CLOG/\/dl\/changelog\//\/dl\/}"
      NET_URL="${NET_URL%.txt}.zip"
    fi
  else
    log "Probing Unraid 'stable' channel (preferring $CURRENT_VER, else latest stable) ..."
    local JSON
    JSON="$(rec_curl -fsSL --connect-timeout 15 "https://releases.unraid.net/json")" || return 1
    # Pure awk parser: finds exact CURRENT_VER match or falls back to first (latest) stable entry
    local PARSED
    PARSED="$(echo "$JSON" | /bin/awk -v want="$CURRENT_VER" '
      BEGIN { first_v=""; first_u=""; first_s=""; v=""; u=""; s="" }
      /"version"[[:space:]]*:/ { gsub(/.*"version"[[:space:]]*:[[:space:]]*"|".*/, ""); v=$0 }
      /"url"[[:space:]]*:/     { gsub(/.*"url"[[:space:]]*:[[:space:]]*"|".*/, ""); u=$0 }
      /"sha256"[[:space:]]*:/  {
        gsub(/.*"sha256"[[:space:]]*:[[:space:]]*"|".*/, ""); s=$0
        if (first_v == "" && v != "" && u != "" && s != "") {
          first_v=v; first_u=u; first_s=s
        }
        if (v == want && u != "" && s != "") {
          print v "\t" u "\t" s
          found=1
          exit
        }
        v=""; u=""; s=""
      }
      END {
        if (!found && first_v != "") {
          print first_v "\t" first_u "\t" first_s
        }
      }
    ')"
    NET_VER="$(echo "$PARSED" | /bin/cut -f1)"
    NET_URL="$(echo "$PARSED" | /bin/cut -f2)"
    NET_SHA="$(echo "$PARSED" | /bin/cut -f3)"
  fi

  if [[ -z "$NET_VER" || -z "$NET_URL" || ${#NET_SHA} -ne 64 ]]; then
    log "ERROR: Failed to resolve release URL/SHA256 from releases.unraid.net"
    return 1
  fi
  log "Resolved Unraid $NET_VER (sha256=${NET_SHA:0:16}...)"
  return 0
}

# download official Unraid ZIP into RAM tmpfs, verify SHA-256, and repair faulty files
net_recover_from_unraid() {
  local BZDIR="$1"
  shift
  local TARGET_FILES=("$@")

  if [[ ! -x "$NET_REC_BIN/curl" && ! -x /usr/bin/curl ]] || [[ ! -x "$NET_REC_BIN/unzip" && ! -x /usr/bin/unzip ]]; then
    log "ERROR: Network recovery tools (curl/unzip) not bundled in bzroot"
    return 1
  fi

  local CURRENT_VER=""
  [[ -f /etc/unraid-version ]] && CURRENT_VER=$(. /etc/unraid-version && echo "$version")

  net_bring_up || return 1
  net_probe_release "$CURRENT_VER" || return 1

  # Mount a RAM workspace for the ~1.2 GB official ZIP + extracted bz* files
  /bin/mkdir -p /tmp/net-recovery
  if ! /bin/mountpoint -q /tmp/net-recovery 2>/dev/null; then
    /sbin/mount -t tmpfs -o size=2048M,mode=0755 tmpfs /tmp/net-recovery || return 1
  fi

  local ZIP_FILE="/tmp/net-recovery/unraid.zip"
  local EXT_DIR="/tmp/net-recovery/extracted"
  /bin/mkdir -p "$EXT_DIR"

  log "Downloading official Unraid $NET_VER from releases.unraid.net ..."
  if ! rec_curl -fSL --retry 3 --connect-timeout 20 -o "$ZIP_FILE" "$NET_URL"; then
    log "ERROR: Failed to download $NET_URL"
    return 1
  fi

  log "Verifying downloaded ZIP SHA-256 ..."
  local DL_SHA=$(/bin/sha256sum "$ZIP_FILE" 2>/dev/null)
  if [[ "${DL_SHA:0:64}" != "$NET_SHA" ]]; then
    log "ERROR: Downloaded ZIP SHA-256 mismatch (expected ${NET_SHA:0:16}..., got ${DL_SHA:0:16}...)"
    /bin/rm -f "$ZIP_FILE"
    return 1
  fi
  log "Downloaded Unraid $NET_VER ZIP verified authentic!"

  # If downloaded version differs from installed version, replace ALL 5 OS files together
  # so kernel/modules/rootfs never mix across versions (never touching /boot/config/)
  local FILES_TO_RESTORE=("${TARGET_FILES[@]}")
  if [[ "$NET_VER" != "$CURRENT_VER" || -n "$NET_RECOVER" ]]; then
    log "Replacing all 5 OS boot files from Unraid $NET_VER (leaving /boot/config untouched) ..."
    FILES_TO_RESTORE=(bzimage bzroot bzfirmware bzmodules bzroot-gui)
  fi

  # Extract only the required bz* and bz*.sha256 files from the ZIP
  local EXTRACT_ARGS=()
  local F
  for F in "${FILES_TO_RESTORE[@]}"; do
    EXTRACT_ARGS+=("$F" "$F.sha256")
  done
  if ! rec_unzip -oq "$ZIP_FILE" "${EXTRACT_ARGS[@]}" -d "$EXT_DIR"; then
    log "ERROR: Failed to extract boot files from downloaded ZIP"
    return 1
  fi
  /bin/rm -f "$ZIP_FILE"

  for F in "${FILES_TO_RESTORE[@]}"; do
    if ! repair_one_file "$BZDIR" "$F" "$EXT_DIR"; then
      return 1
    fi
  done

  return 0
}

# rollback all 5 OS boot files from a saved pre-upgrade snapshot (/boot/recovery/snapshots/<ver>/unraid-rollback.img)
rollback_from_snapshot() {
  local BZDIR="$1"
  local SNAP_VER="$2"
  shift 2
  local FILES=("$@")
  local SNAP_IMG="$RECOVERY_DIR/snapshots/$SNAP_VER/unraid-rollback.img"

  log "OS Rollback requested for version $SNAP_VER ($SNAP_IMG) ..."
  if [[ ! -f "$SNAP_IMG" ]]; then
    abort "Rollback snapshot not found: $SNAP_IMG"
  fi

  /bin/mkdir -p "$RECOVERY_MNT"
  local IMG_FS=$(/sbin/blkid -c /dev/null -s TYPE -o value "$SNAP_IMG" 2>/dev/null)
  if [[ "$IMG_FS" == "ext4" ]]; then
    /sbin/modprobe ext4 2>/dev/null || true
    /sbin/mount -r -t ext4 -o loop,ro,noload "$SNAP_IMG" "$RECOVERY_MNT" || abort "Failed to mount rollback snapshot $SNAP_IMG"
  else
    /sbin/mount -r -t squashfs "$SNAP_IMG" "$RECOVERY_MNT" || abort "Failed to mount rollback snapshot $SNAP_IMG"
  fi

  local F
  for F in "${FILES[@]}"; do
    if ! repair_one_file "$BZDIR" "$F" "$RECOVERY_MNT"; then
      /bin/umount "$RECOVERY_MNT" 2>/dev/null || true
      abort "Rollback failed while restoring $F from $SNAP_VER"
    fi
  done

  /bin/umount "$RECOVERY_MNT" 2>/dev/null || true
  /bin/rm -f "$RECOVERY_ATTEMPTS"
  echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') rollback: restored Unraid $SNAP_VER (${FILES[*]})" >> "$RECOVERY_LOG"
  recovery_reboot "Rollback to Unraid $SNAP_VER succeeded."
}

# verify all boot files, auto-repairing via local recovery image with network fallback
bzcheck_and_recover() {
  local BZDIR="$1"
  shift
  local FILES=("$@")

  # Explicit boot-menu OS Rollback to a pre-upgrade snapshot
  if [[ -n "${ROLLBACK_VER:-}" ]]; then
    rollback_from_snapshot "$BZDIR" "$ROLLBACK_VER" "${FILES[@]}"
  fi

  if [[ -f /boot/config/skipbzcheck && -z "$RECOVER" && -z "$NET_RECOVER" ]]; then
    log "Skipping boot file checksum verification (skipbzcheck present)"
    return 0
  fi

  # Forced Network Recovery Mode from boot menu
  if [[ -n "$NET_RECOVER" ]]; then
    log "Network Recovery Mode active: downloading official Unraid OS files ..."
    if net_recover_from_unraid "$BZDIR" "${FILES[@]}"; then
      /bin/mkdir -p "$RECOVERY_DIR"
      echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') net-recovery repaired: ${FILES[*]} (ver=$NET_VER)" >> "$RECOVERY_LOG"
      recovery_reboot "Network Recovery succeeded (Unraid $NET_VER)."
    else
      log "Network Recovery failed; falling back to local recovery image ..."
    fi
  fi

  local BAD_FILES=()
  local F
  local CORES=$(/bin/nproc 2>/dev/null || echo 1)
  if [[ -f /boot/config/serialbzcheck || "$CORES" -le 1 ]]; then
    for F in "${FILES[@]}"; do
      if ! bzcheck_one "$BZDIR" "$F"; then
        BAD_FILES+=("$F")
      fi
    done
  else
    log "Verifying ${#FILES[@]} boot files in parallel across $CORES CPU threads ..."
    local CHK_DIR="/tmp/bzcheck.$$"
    /bin/rm -rf "$CHK_DIR"
    /bin/mkdir -p "$CHK_DIR"
    for F in "${FILES[@]}"; do
      (
        if bzcheck_one "$BZDIR" "$F"; then
          echo "0" > "$CHK_DIR/$F.rc"
        else
          echo "1" > "$CHK_DIR/$F.rc"
        fi
      ) &
    done
    wait
    for F in "${FILES[@]}"; do
      if [[ "$(/bin/cat "$CHK_DIR/$F.rc" 2>/dev/null)" != "0" ]]; then
        BAD_FILES+=("$F")
      fi
    done
    /bin/rm -rf "$CHK_DIR"
  fi

  # In forced Recovery Mode, also audit against golden hashes inside the recovery image
  local IMG_MOUNTED=0
  if [[ -n "$RECOVER" && -z "$NET_RECOVER" ]]; then
    log "Recovery Mode active: auditing all boot files against recovery image ..."
    if mount_recovery_img; then
      IMG_MOUNTED=1
      for F in "${FILES[@]}"; do
        local ALREADY=0
        local BF
        for BF in "${BAD_FILES[@]}"; do
          [[ "$BF" == "$F" ]] && ALREADY=1
        done
        [[ "$ALREADY" -eq 1 ]] && continue
        local GH=$(/bin/cat "$RECOVERY_MNT/$F.sha256" 2>/dev/null)
        local CH=$(/bin/sha256sum "/$BZDIR/$F" 2>/dev/null)
        if [[ "${CH:0:64}" != "${GH:0:64}" ]]; then
          log "ERROR: $F does not match golden recovery checksum"
          BAD_FILES+=("$F")
        fi
      done
    else
      log "Local recovery image unavailable; attempting Network Recovery fallback ..."
      if net_recover_from_unraid "$BZDIR" "${FILES[@]}"; then
        /bin/mkdir -p "$RECOVERY_DIR"
        echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') net-fallback repaired: ${FILES[*]} (ver=$NET_VER)" >> "$RECOVERY_LOG"
        recovery_reboot "Network Recovery fallback succeeded (Unraid $NET_VER)."
      fi
      abort "Recovery Mode failed: neither local recovery image nor network recovery succeeded"
    fi
  fi

  # All files healthy
  if [[ ${#BAD_FILES[@]} -eq 0 ]]; then
    if [[ -f "$RECOVERY_ATTEMPTS" ]]; then
      /bin/rm -f "$RECOVERY_ATTEMPTS"
      /bin/sync
    fi
    if [[ -n "$RECOVER" ]]; then
      recovery_reboot "Recovery Mode: all boot files verified healthy."
    fi
    return 0
  fi

  log "Faulty boot file(s) detected: ${BAD_FILES[*]}"

  # Boot-loop protection (skipped only if user explicitly selected Recovery Mode)
  local ATTEMPTS=0
  if [[ -f "$RECOVERY_ATTEMPTS" ]]; then
    ATTEMPTS=$(/bin/cat "$RECOVERY_ATTEMPTS" 2>/dev/null | /bin/tr -dc '0-9')
    [[ -z "$ATTEMPTS" ]] && ATTEMPTS=0
  fi
  if [[ -z "$RECOVER" && "$ATTEMPTS" -ge "$MAX_REPAIR_ATTEMPTS" ]]; then
    abort "Auto-repair aborted after $ATTEMPTS attempts (${BAD_FILES[*]}) - boot drive may be failing"
  fi

  # Record attempt before writing repairs
  ATTEMPTS=$(( ATTEMPTS + 1 ))
  /bin/mkdir -p "$RECOVERY_DIR"
  echo "$ATTEMPTS" > "$RECOVERY_ATTEMPTS"
  /bin/sync

  # Optional network-first mode via /boot/config/netrecoverfirst
  if [[ -f /boot/config/netrecoverfirst ]]; then
    log "netrecoverfirst enabled: attempting Network Recovery before local image ..."
    if net_recover_from_unraid "$BZDIR" "${BAD_FILES[@]}"; then
      echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') attempt=$ATTEMPTS net-repaired: ${BAD_FILES[*]} (ver=$NET_VER)" >> "$RECOVERY_LOG"
      recovery_reboot "Network auto-repair succeeded for: ${BAD_FILES[*]}."
    fi
    log "Network Recovery failed; falling back to local recovery image ..."
  fi

  # Tier 1: Local recovery image repair
  local LOCAL_OK=1
  if [[ "$IMG_MOUNTED" -eq 0 ]]; then
    if mount_recovery_img; then
      IMG_MOUNTED=1
    else
      LOCAL_OK=0
    fi
  fi

  if [[ "$LOCAL_OK" -eq 1 ]]; then
    local REPAIRED=()
    for F in "${BAD_FILES[@]}"; do
      if ! repair_one_file "$BZDIR" "$F" "$RECOVERY_MNT"; then
        LOCAL_OK=0
        break
      fi
      REPAIRED+=("$F")
    done
    if [[ "$LOCAL_OK" -eq 1 ]]; then
      echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') attempt=$ATTEMPTS repaired: ${REPAIRED[*]}" >> "$RECOVERY_LOG"
      recovery_reboot "Auto-repair succeeded for: ${REPAIRED[*]}."
    fi
    /bin/umount "$RECOVERY_MNT" 2>/dev/null || true
    IMG_MOUNTED=0
  fi

  # Tier 2: Automatic Network Recovery fallback if local recovery image failed or was missing
  if [[ ! -f /boot/config/netrecoverfirst ]]; then
    log "Local recovery image unavailable or failed; attempting Network Recovery fallback ..."
    if net_recover_from_unraid "$BZDIR" "${BAD_FILES[@]}"; then
      echo "$(/bin/date -u '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || echo 'boot') attempt=$ATTEMPTS net-fallback repaired: ${BAD_FILES[*]} (ver=$NET_VER)" >> "$RECOVERY_LOG"
      recovery_reboot "Network auto-repair fallback succeeded for: ${BAD_FILES[*]}."
    fi
  fi

  abort "${BAD_FILES[0]} checksum error (both local and network recovery failed)"
}

bzmount(){
  local BZDIR="$1"
  local BZFILE="$2"
  local MNTDIR="$3"
  /sbin/mount -v -r -t squashfs /$BZDIR/$BZFILE /$MNTDIR || abort "cannot mount /$BZDIR/$BZFILE"
  # setup an overlayfs
  /bin/mkdir -p /var/local/overlay/$MNTDIR
  /bin/mkdir -p /var/local/overlay-work/$MNTDIR
  /sbin/mount -v -t overlay overlay -o lowerdir=/$MNTDIR,upperdir=/var/local/overlay/$MNTDIR,workdir=/var/local/overlay-work/$MNTDIR /$MNTDIR
}

# if unraidvers set, use that previous version
echo "booting $VERS"
[[ -z "$VERS" ]] && BRANCH="boot" || BRANCH="boot/vers/$VERS"

if [[ $ROOT == "" ]]; then
  # verify checksums (with automatic recovery from /boot/recovery/unraid-recovery.img)
  bzcheck_and_recover "$BRANCH" \
    "bzimage" \
    "bzroot" \
    "bzfirmware" \
    "bzmodules" \
    "bzroot-gui"

  # mount squashfs file systems
  if [[ -f /boot/config/fastusr ]]; then
    /bin/cp /$BRANCH/bzmodules /usr
    bzmount "usr" "bzmodules" "usr"
  else
    bzmount "$BRANCH" "bzmodules" "usr"
  fi
  bzmount "$BRANCH" "bzfirmware" "lib/firmware"

  # make /etc/rc.d a symlink
  /bin/rm -rf /etc/rc.d
  /bin/ln -sf /usr/local/etc/rc.d /etc

  # move /var/log to a tmpfs
  /bin/mv -f /var/log/* /var/empty
  /sbin/mount -t tmpfs -o size=128m,mode=0755 tmpfs /var/log
  /bin/mv -f /var/empty/* /var/log

else
  log "Checking root filesystem"
  /sbin/fsck -C -a $ROOT
  RETVAL=$?
  [[ $RETVAL -ge 2 ]] && abort "fsck failed with return value $RETVAL"
  # Remount the root filesystem in read-write mode
  log "Remounting $ROOT with read-write enabled."
  /sbin/mount -w -v -n -o remount /
  RETVAL=$?
  [[ $RETVAL -gt 0 ]] && abort "failed to remount $ROOT r/w with return value $RETVAL"
  [[ ! -f /etc/rc.d/rc.S.cont ]] && abort "unable to continue - you must remove 'root=$ROOT' from syslinux.cfg"
fi

. /etc/unraid-version
# log all PHP warnings (for beta|rc releases)
if [[ -f /etc/php.d/errors-php.ini && $version =~ -(beta|rc) ]]; then
  sed -i 's/^error_reporting=.*/error_reporting=E_ALL/' /etc/php.d/errors-php.ini
fi
# invoke testing hook (for -(beta|rc).x.y releases)
if [[ -f /boot/config/rc.S.extra && $version =~ -(beta|rc)\.[0-9]+\.[0-9]+$ ]]; then
  . /boot/config/rc.S.extra
fi
# and continue in separate script
. /etc/rc.d/rc.S.cont
