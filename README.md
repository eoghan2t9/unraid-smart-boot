<p align="center">
  <img src="docs/readme-banner.svg" alt="Smart Boot Recovery Banner" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/STATUS-ALPHA%20RELEASE-F15A2C?style=for-the-badge&labelColor=141821" alt="Alpha Release">
  <img src="https://img.shields.io/badge/PLUGIN-v2027.01.04-FF8C2F?style=for-the-badge&labelColor=141821" alt="Plugin Version">
  <img src="https://img.shields.io/badge/UNRAID-7.x-E22828?style=for-the-badge&labelColor=141821" alt="Unraid 7.x">
  <img src="https://img.shields.io/badge/LICENSE-MIT-2E7D32?style=for-the-badge&labelColor=141821" alt="MIT License">
</p>

<p align="center">
  <a href="#-1-click-plugin-installation"><strong>Install</strong></a> &nbsp;•&nbsp;
  <a href="#-feature-overview"><strong>Features</strong></a> &nbsp;•&nbsp;
  <a href="#-pre-upgrade-os-rollback"><strong>OS Rollback</strong></a> &nbsp;•&nbsp;
  <a href="#-backup--restore-manager"><strong>Backup &amp; Restore</strong></a> &nbsp;•&nbsp;
  <a href="#-fresh-rebuild-config-upload"><strong>Fresh Rebuild</strong></a> &nbsp;•&nbsp;
  <a href="#-cryptographic-verification"><strong>Verify Integrity</strong></a> &nbsp;•&nbsp;
  <a href="#-changelog"><strong>Changelog</strong></a>
</p>

> [!WARNING]
> **Alpha Release (`v2027.01.04`):** This project is currently in **alpha** and is still undergoing full real-hardware testing. Always take a full flash drive backup (**Main → Boot Device → Flash Backup**) before installing or testing.

> [!NOTE]
> **100% EULA-Compliant & Open Source:** This repository contains **zero Unraid binaries**. On installation, your server builds `/boot/recovery/unraid-recovery.img` and patches `/boot/bzroot` locally from your own official Unraid files.

<p align="center">
  <img src="docs/boot-menu-preview.png" alt="Full-Screen Smart Boot Manager Preview" width="90%">
</p>

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🚀 1-Click Plugin Installation

On any running **Unraid 7.x** server, open **Plugins → Install Plugin**, paste the URL below, and click **Install**:

```text
https://raw.githubusercontent.com/eoghan2t9/unraid-smart-boot/main/plugin/smart-boot-recovery.plg
```

After installation, open **Settings → Utilities → Smart Boot Recovery** to view live status, create OS rollback snapshots, back up/restore Flash, Docker, and VMs, upload a config archive on a fresh rebuild, toggle boot options, and inspect logs.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## ⚡ Feature Overview

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>🛡️ Self-Healing Early Boot (<code>rc.S</code>)</h3>
      <ul>
        <li><strong>Multi-core parallel SHA-256:</strong> Audits all 5 OS files (<code>bzimage</code>, <code>bzroot</code>, <code>bzfirmware</code>, <code>bzmodules</code>, <code>bzroot-gui</code>) concurrently across CPU threads.</li>
        <li><strong>Targeted extraction:</strong> Mounts <code>/boot/recovery/unraid-recovery.img</code> (SquashFS or <code>ext4</code>) read-only and copies out <em>only</em> faulty file(s) — or just the 65-byte <code>.sha256</code> if the file is intact.</li>
        <li><strong>Flash read-back check:</strong> Drops kernel page cache (<code>/proc/sys/vm/drop_caches</code>) and re-verifies SHA-256 from flash before moving into place.</li>
        <li><strong>Safety guards:</strong> 2-attempt boot-loop guard, OS version mismatch guard, FAT32 &amp; ZFS clean auto-reboot, and <code>/boot/config/</code> is 100% untouched.</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>🌐 Hybrid Local + Network Recovery</h3>
      <ul>
        <li><strong>Two-tier fallback:</strong> Uses <code>unraid-recovery.img</code> first (offline, instant) and automatically falls back to <code>releases.unraid.net</code> if local recovery fails (or flip priority with <code>netrecoverfirst</code>).</li>
        <li><strong>Stable &amp; Beta/RC aware:</strong> Probes <code>releases.unraid.net/json</code> (exact/latest stable) or <code>branch=next</code> (beta/RC), downloads into a 2 GB RAM <code>tmpfs</code>, verifies ZIP SHA-256, repairs, and auto-reboots.</li>
        <li><strong>Surgical NIC &amp; Wi-Fi bundling:</strong> Auto-detects your server's active NIC/Wi-Fi drivers and bundles <em>only</em> your required firmware + <code>curl</code>/<code>unzip</code>/<code>wpa_supplicant</code> (~3–6 MB).</li>
        <li><strong>Boot menu entries:</strong> Includes both <strong>Recovery Mode</strong> (<code>unraidrecover</code>) and <strong>Network Recovery</strong> (<code>unraidnetrecover</code>).</li>
      </ul>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>⏪ Automatic Pre-Upgrade OS Rollback</h3>
      <ul>
        <li><strong>Stock Update OS hook:</strong> Unraid's <code>stopping_svcs</code> event detects staged OS updates right before reboot and saves your previous OS + <code>/boot/config</code> snapshot with zero extra USB space.</li>
        <li><strong>Boot-menu rollback:</strong> Adds <strong>Unraid OS - Rollback to &lt;ver&gt;</strong> (<code>unraidrollback=&lt;ver&gt;</code>) before the new OS ever boots once.</li>
        <li><strong>WebGUI 1-click rollback:</strong> Roll back OS files (or OS + pre-upgrade config, preserving <code>*.key</code>) and reboot directly from the dashboard.</li>
      </ul>
    </td>
    <td width="50%" valign="top">
      <h3>🎨 Full-Screen Boot Theme &amp; Auto-Update</h3>
      <ul>
        <li><strong>Resolution-adaptive 1080p theme:</strong> Official Syslinux 6.03 <code>vesamenu.c32</code> (BIOS + UEFI) with a <code>1920×1080</code> dark-slate &amp; orange splash and dynamic horizontal centering across any monitor or IPMI/KVM.</li>
        <li><strong>Zero-wear auto-updater:</strong> Runs from <code>/boot/config/go</code> (FAT32-safe), exits in <code>&lt;10 ms</code> on normal boots, and automatically re-patches <code>rc.S</code> + rebuilds <code>unraid-recovery.img</code> after OS upgrades.</li>
      </ul>
    </td>
  </tr>
</table>

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## ⏪ Pre-Upgrade OS Rollback

Whenever you update Unraid via **Tools → Update OS** and click **Reboot**:
1. Our `event/stopping_svcs` hook detects the newly staged `/boot/bzimage` before shutdown.
2. It snapshots your current OS + pre-upgrade `/boot/config/` into `/boot/recovery/snapshots/<old_ver>/` and inserts an **"Unraid OS - Rollback to `<old_ver>`"** entry into `/boot/syslinux/syslinux.cfg`.
3. If the new release fails to boot, pick **Rollback** at the boot menu to restore your previous OS automatically. If it boots fine but you hit a bug later, use **Settings → Utilities → Smart Boot Recovery → Rollback OS & Reboot**.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 💾 Backup & Restore Manager

Manage full backups directly from **Settings → Utilities → Smart Boot Recovery** (or schedule via Unraid User Scripts / cron):

| Target | What's Backed Up | Safety Features |
| --- | --- | --- |
| **USB Flash (`/boot`)** | Full `/boot` contents (excludes `unraid-recovery.img` by default) | `zstd -T0` + `.sha256`; restore **preserves `*.key` license files** |
| **Docker** | User templates (`templates-user`), `docker.cfg`, and `/mnt/user/appdata` | Optional graceful container stop → archive → restart |
| **Virtual Machines** | Libvirt XMLs, UEFI OVMF NVRAM, `domain.cfg` (+ optional sparse vDisks) | Sparse-aware `tar -S`; re-runs `virsh define` on restore |

```bash
# Optional: schedule nightly backups via Unraid User Scripts / cron
/usr/local/emhttp/plugins/smart-boot-recovery/scripts/backup-manager.sh backup all
```

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🔄 Fresh Rebuild Config Upload

Rebuilding on a brand-new USB flash drive? Boot a fresh Unraid 7.x install, install this plugin, and upload any **Unraid Flash Backup `.zip`**, zipped `config/` folder (standard, flat, or nested), or `flash-backup-*.tar.zst` archive:
- **Parsed preview before writing:** Displays detected server name, `super.dat`, pools, shares, `network.cfg`, Docker templates count, VM config, plugins count, and license keys.
- **Selective category checkboxes:** Restore Disks/Array, Network/Identity, Docker, VMs, and Community Plugins in one click — leaving `*.key` unchecked by default so a new USB GUID isn't overwritten.
- **Automatic safety snapshot + 1-click reboot:** Saves a pre-restore snapshot of `/boot/config/`, preserves the `/boot/config/go` hook, and reboots straight back into your full server configuration.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🔐 Cryptographic Verification

Because this plugin **never unpacks or repacks Unraid's rootfs**—it only appends a tiny `zstd`-`cpio` overlay to the end of `bzroot`—anyone can mathematically prove **zero original Unraid bytes were altered**:

```bash
# Verify all /boot/bz* hashes, untouched bzroot prefix hash, and Syslinux 6.03 binaries
/bin/bash /boot/recovery/verify-integrity.sh /boot

# Inspect the exact line-by-line diff against stock LimeTech rc.S
/bin/bash /boot/recovery/verify-integrity.sh /boot --diff
```

<details>
<summary><strong>Official Syslinux 6.03 <code>vesamenu.c32</code> SHA-256 Checksums (kernel.org)</strong></summary>

| Binary | SHA-256 |
| --- | --- |
| `syslinux/vesamenu.c32` (32-bit BIOS) | `3c10fff4d9553c93e35f58b820100fe533dbec6ef48e0757f717ccb3b1c26a26` |
| `EFI/boot/vesamenu.c32` (64-bit UEFI) | `147cf966d3d27e525f5e2cc40e05439f97655601f3947dfe4f51a36c3680e58e` |

</details>

<details>
<summary><strong>Logs &amp; Optional Flags Reference</strong></summary>

| File on `/boot` | Purpose |
| --- | --- |
| `/boot/recovery/repair.log` | Timestamped log of every boot-time auto-repair &amp; OS rollback |
| `/boot/recovery/auto-update.log` | Log of initial setup, pre-upgrade snapshots &amp; post-upgrade rebuilds |
| `/boot/recovery/backup.log` | Log of WebGUI / CLI Flash, Docker, VM backups &amp; restores |
| `/boot/recovery/.repair_attempts` | Consecutive repair counter (auto-deleted on clean boot) |
| `/boot/config/serialbzcheck` | *(Optional)* Force sequential SHA-256 checking on slow USB 2.0 drives |
| `/boot/config/netrecoverfirst` | *(Optional)* Try Network Recovery (`releases.unraid.net`) before local image |
| `/boot/recovery/wpa_supplicant.conf` | *(Optional)* Wi-Fi credentials for early-boot Network Recovery over wireless |

</details>

<details>
<summary><strong>How to Uninstall / Revert to Stock</strong></summary>

1. Uninstall **Smart Boot Recovery** from Unraid's **Plugins** page (removes the WebGUI plugin, event hook, and `/boot/config/go` entry).
2. *(Optional full revert)* Delete `/boot/recovery/`, `/boot/syslinux/vesamenu.c32`, `/boot/syslinux/unraid-splash.png`, and `/boot/EFI/boot/vesamenu.c32`, restore `default menu.c32` in `/boot/syslinux/syslinux.cfg`, and replace `/boot/bzroot` + `/boot/bzroot.sha256` with the stock copies from your Unraid release ZIP.

</details>

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 📋 Changelog

- **`v2027.01.04`** — Automatic pre-upgrade OS rollback snapshots (`event/stopping_svcs` hook + boot-menu `unraidrollback=<ver>` + WebGUI 1-click Rollback OS / OS+Config &amp; Reboot).
- **`v2027.01.03`** — Disaster Recovery Config Archive Upload (`.zip`, `.tar.zst`, `.tar.gz`), parsed preview, selective category restore, automatic pre-restore snapshot, and 1-click Restore &amp; Reboot.
- **`v2027.01.02`** — WebGUI Backup &amp; Restore Manager (Flash, Docker appdata + templates, VM XML/NVRAM + sparse vDisks), retention pruning, and standalone `backup-manager.sh` CLI.
- **`v2027.01.01`** — Initial alpha release: self-healing `rc.S`, multi-core parallel SHA-256, hybrid Local + Network Recovery (`releases.unraid.net`), surgical NIC/Wi-Fi firmware bundling, auto post-update regeneration, and full-screen `1920×1080` Syslinux 6.03 theme.

---

<p align="center">
  <sub>Unofficial community project (Alpha) • Always keep a current flash backup before modifying boot files • MIT License</sub>
</p>
