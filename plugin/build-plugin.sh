#!/usr/bin/env bash
#
# build-plugin.sh
#
# Builds the Slackware .txz package and Unraid smart-boot-recovery.plg manifest.
# Usage:
#   ./build-plugin.sh [github_raw_base_url]
# Example:
#   ./build-plugin.sh "https://raw.githubusercontent.com/eoghan2t9/unraid-smart-boot/main/plugin"

set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$PLUGIN_DIR")"
VERSION="2027.01.04"
NAME="smart-boot-recovery"
PKG_NAME="${NAME}-${VERSION}-x86_64-1.txz"
RAW_BASE="${1:-https://raw.githubusercontent.com/eoghan2t9/unraid-smart-boot/main/plugin}"

OUT_DIR="${PLUGIN_DIR}/release"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p "$OUT_DIR"
WEBGUI_DST="$STAGE_DIR/usr/local/emhttp/plugins/${NAME}"
KIT_DST="$WEBGUI_DST/kit"

mkdir -p "$WEBGUI_DST/include" "$WEBGUI_DST/scripts" "$WEBGUI_DST/event" "$KIT_DST/theme/bios" "$KIT_DST/theme/efi64"

# Copy WebGUI files, backup/rollback CLIs, and Unraid event hooks
cp "$PLUGIN_DIR/src/usr/local/emhttp/plugins/${NAME}/SmartBootRecovery.page" "$WEBGUI_DST/"
cp "$PLUGIN_DIR/src/usr/local/emhttp/plugins/${NAME}/include/actions.php" "$WEBGUI_DST/include/"
cp "$PLUGIN_DIR/src/usr/local/emhttp/plugins/${NAME}/scripts/backup-manager.sh" "$WEBGUI_DST/scripts/"
cp "$PLUGIN_DIR/src/usr/local/emhttp/plugins/${NAME}/scripts/pre-upgrade-snapshot.sh" "$WEBGUI_DST/scripts/"
cp "$PLUGIN_DIR/src/usr/local/emhttp/plugins/${NAME}/event/stopping_svcs" "$WEBGUI_DST/event/"
cp "$ROOT_DIR/FORUM-POST-README.md" "$WEBGUI_DST/README.md"

# Copy recovery kit scripts & theme assets
cp "$ROOT_DIR/auto-update-recovery.sh" "$KIT_DST/"
cp "$ROOT_DIR/recovery-payload.sh" "$KIT_DST/"
cp "$ROOT_DIR/verify-integrity.sh" "$KIT_DST/"
cp "$ROOT_DIR/theme/bios/vesamenu.c32" "$KIT_DST/theme/bios/"
cp "$ROOT_DIR/theme/efi64/vesamenu.c32" "$KIT_DST/theme/efi64/"
cp "$ROOT_DIR/theme/unraid-splash.png" "$KIT_DST/theme/"
cp "$ROOT_DIR/theme/generate-splash.py" "$KIT_DST/theme/"
awk '/^label /{exit} {print}' "$ROOT_DIR/syslinux.cfg" > "$KIT_DST/theme/theme-header.cfg"

chmod 0755 "$KIT_DST/auto-update-recovery.sh" "$KIT_DST/verify-integrity.sh" \
           "$WEBGUI_DST/scripts/backup-manager.sh" "$WEBGUI_DST/scripts/pre-upgrade-snapshot.sh" \
           "$WEBGUI_DST/event/stopping_svcs"
chmod 0644 "$WEBGUI_DST/SmartBootRecovery.page" "$WEBGUI_DST/include/actions.php" "$WEBGUI_DST/README.md"

# Build Slackware .txz package (root:root ownership)
(
  cd "$STAGE_DIR"
  tar --owner=0 --group=0 -cJf "$OUT_DIR/$PKG_NAME" .
)

PKG_MD5="$(md5sum "$OUT_DIR/$PKG_NAME" | awk '{print $1}')"
PKG_SHA256="$(sha256sum "$OUT_DIR/$PKG_NAME" | awk '{print $1}')"

# Generate smart-boot-recovery.plg
cat > "$OUT_DIR/${NAME}.plg" <<EOF
<?xml version='1.0' standalone='yes'?>
<!DOCTYPE PLUGIN [
<!ENTITY name      "${NAME}">
<!ENTITY author    "Community">
<!ENTITY version   "${VERSION}">
<!ENTITY launch    "Settings/SmartBootRecovery">
<!ENTITY pluginURL "${RAW_BASE}/${NAME}.plg">
<!ENTITY pkgURL    "${RAW_BASE}/${PKG_NAME}">
<!ENTITY md5       "${PKG_MD5}">
]>

<PLUGIN name="&name;"
        author="&author;"
        version="&version;"
        launch="&launch;"
        pluginURL="&pluginURL;"
        min="7.0.0"
        icon="shield">

<CHANGES>
###2027.01.04
- Added automatic stock Unraid Update OS hook (event/stopping_svcs) that detects staged OS updates before reboot and saves a pre-upgrade OS + /boot/config rollback snapshot
- Added boot-menu OS Rollback support (unraidrollback=&lt;ver&gt;) in rc.S and automatic "Unraid OS - Rollback to &lt;ver&gt;" syslinux.cfg menu entry
- Added WebGUI OS Upgrade Snapshots &amp; Rollback card (1-click Rollback OS or Rollback OS + Config &amp; Reboot, plus manual snapshot creation)

###2027.01.03
- Added Disaster Recovery Config Upload &amp; Restore for fresh Unraid rebuilds (.zip, .tar.zst, .tar.gz)
- Automatically parses and previews detected disk assignments (super.dat, pools, shares), network/identity, Docker templates, VM config, plugins, and license keys before restoring
- Selective category checkboxes, automatic pre-restore safety snapshot, USB license .key protection, /boot/config/go hook preservation, and 1-click Restore &amp; Reboot

###2027.01.02
- Added WebGUI Backup &amp; Restore Manager (Flash boot device, Docker appdata + templates, VM XML/NVRAM + optional sparse vDisks)
- Added SHA-256 verification, 1-click Verify/Restore/Delete archive table, retention pruning, and live backup log polling
- Added standalone backup-manager.sh CLI (can also be scheduled via cron / User Scripts)

###2027.01.01
- Initial release of Smart Boot Recovery Unraid plugin
- Self-healing early-boot SHA-256 verification (multi-core parallel)
- Hybrid Local Recovery Image + Network Recovery (releases.unraid.net stable &amp; beta/RC)
- Surgical per-server NIC/Wi-Fi firmware and curl/unzip overlay bundling
- Automatic post-OS-upgrade recovery regeneration
- Full-screen resolution-adaptive Smart Boot graphical Syslinux 6.03 theme
- WebGUI page under Settings -&gt; Utilities -&gt; Smart Boot Recovery
</CHANGES>

<FILE Name="/boot/config/plugins/&name;/${PKG_NAME}" Run="upgradepkg --install-new">
<URL>&pkgURL;</URL>
<MD5>&md5;</MD5>
</FILE>

<FILE Run="/bin/bash">
<INLINE>
echo "+======================================================================"
echo "| Installing Smart Boot Recovery (&version;) ..."
echo "+======================================================================"

KIT_SRC="/usr/local/emhttp/plugins/&name;/kit"
REC_DIR="/boot/recovery"

mkdir -p "\$REC_DIR/theme/bios" "\$REC_DIR/theme/efi64"
cp -f "\$KIT_SRC/auto-update-recovery.sh" "\$REC_DIR/"
cp -f "\$KIT_SRC/recovery-payload.sh" "\$REC_DIR/"
cp -f "\$KIT_SRC/verify-integrity.sh" "\$REC_DIR/"
cp -f "\$KIT_SRC/theme/bios/vesamenu.c32" "\$REC_DIR/theme/bios/"
cp -f "\$KIT_SRC/theme/efi64/vesamenu.c32" "\$REC_DIR/theme/efi64/"
cp -f "\$KIT_SRC/theme/unraid-splash.png" "\$REC_DIR/theme/"
cp -f "\$KIT_SRC/theme/theme-header.cfg" "\$REC_DIR/theme/"
cp -f "\$KIT_SRC/theme/generate-splash.py" "\$REC_DIR/theme/"

# Add FAT32-safe background hook to /boot/config/go if not already present
if [[ -f /boot/config/go ]] &amp;&amp; ! grep -q "auto-update-recovery.sh" /boot/config/go; then
  cat &gt;&gt; /boot/config/go &lt;&lt;'GOEOF'

# Smart Boot Recovery: auto-initialize &amp; rebuild recovery image after Unraid OS updates
[ -f /boot/recovery/auto-update-recovery.sh ] &amp;&amp; /bin/bash /boot/recovery/auto-update-recovery.sh &amp;
GOEOF
fi

echo "Starting initial recovery image build in background..."
echo "(Check Settings -&gt; Smart Boot Recovery or /boot/recovery/auto-update.log for progress.)"
/bin/bash "\$REC_DIR/auto-update-recovery.sh" &amp;

echo "Smart Boot Recovery installed successfully."
</INLINE>
</FILE>

<FILE Run="/bin/bash" Method="remove">
<INLINE>
echo "Removing Smart Boot Recovery plugin..."
removepkg ${NAME} &gt;/dev/null 2&gt;&amp;1 || true
rm -rf /usr/local/emhttp/plugins/&name;
rm -rf /boot/config/plugins/&name;

# Remove the auto-update hook from /boot/config/go
if [[ -f /boot/config/go ]]; then
  sed -i '/# Smart Boot Recovery:/d; /auto-update-recovery\.sh/d' /boot/config/go
fi

echo "Plugin removed. Note: /boot/recovery/ and your patched /boot/bzroot remain bootable."
echo "To fully revert to stock boot files, delete /boot/recovery/ and restore stock bzroot/syslinux.cfg."
</INLINE>
</FILE>

</PLUGIN>
EOF

echo "Built plugin package:"
echo "  PLG:    $OUT_DIR/${NAME}.plg"
echo "  TXZ:    $OUT_DIR/${PKG_NAME} ($(du -h "$OUT_DIR/$PKG_NAME" | awk '{print $1}'))"
echo "  MD5:    $PKG_MD5"
echo "  SHA256: $PKG_SHA256"
