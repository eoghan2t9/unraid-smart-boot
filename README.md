<p align="center">
  <img src="docs/readme-banner.svg" alt="Smart Boot Recovery Banner" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/STATUS-ALPHA-F15A2C?style=for-the-badge&labelColor=141821" alt="Alpha Release">
  <img src="https://img.shields.io/badge/PLUGIN-v2027.01.04-FF8C2F?style=for-the-badge&labelColor=141821" alt="Plugin Version">
  <img src="https://img.shields.io/badge/UNRAID-7.x-E22828?style=for-the-badge&labelColor=141821" alt="Unraid 7.x">
  <img src="https://img.shields.io/badge/LICENSE-MIT-2E7D32?style=for-the-badge&labelColor=141821" alt="MIT License">
</p>

<p align="center">
  <a href="https://github.com/eoghan2t9/unraid-smart-boot/stargazers">
    <img src="https://img.shields.io/github/stars/eoghan2t9/unraid-smart-boot?style=flat-square&color=F15A2C&labelColor=141821" alt="GitHub Stars">
  </a>
  <a href="https://github.com/eoghan2t9/unraid-smart-boot/commits/main">
    <img src="https://img.shields.io/github/last-commit/eoghan2t9/unraid-smart-boot?style=flat-square&color=FF8C2F&labelColor=141821" alt="Last Commit">
  </a>
  <a href="https://github.com/eoghan2t9/unraid-smart-boot/issues">
    <img src="https://img.shields.io/github/issues/eoghan2t9/unraid-smart-boot?style=flat-square&color=E22828&labelColor=141821" alt="Open Issues">
  </a>
</p>

<p align="center">
  <a href="#-1-click-plugin-installation"><strong>Install</strong></a> •
  <a href="#-how-self-healing-boot-works"><strong>How It Works</strong></a> •
  <a href="#-features"><strong>Features</strong></a> •
  <a href="#-pre-upgrade-os-rollback"><strong>OS Rollback</strong></a> •
  <a href="#-backup--restore-manager"><strong>Backups</strong></a> •
  <a href="#-fresh-rebuild-config-upload"><strong>Fresh Rebuild</strong></a> •
  <a href="#-cryptographic-verification"><strong>Verify</strong></a>
</p>

> [!WARNING]
> **Alpha Release (`v2027.01.04`):** This project is currently in **alpha** and is still undergoing full real-hardware testing. Always take a full flash drive backup (**Main → Boot Device → Flash Backup**) before installing or testing.

> [!NOTE]
> **100% EULA-Compliant & Open Source:** This repository contains **zero Unraid binaries**. On installation, your server builds `/boot/recovery/unraid-recovery.img` and patches `/boot/bzroot` locally from your own official Unraid files.

<p align="center">
  <img src="docs/boot-menu-preview.png" alt="Full-Screen Smart Boot Manager Preview" width="100%">
</p>

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🚀 1-Click Plugin Installation

On any running **Unraid 7.x** server, open **Plugins → Install Plugin**, paste the URL below, and click **Install**:

```text
https://raw.githubusercontent.com/eoghan2t9/unraid-smart-boot/main/plugin/smart-boot-recovery.plg
```

After installation, open **Settings → Utilities → Smart Boot Recovery** to manage your recovery image, OS rollback snapshots, Flash/Docker/VM backups, disaster-recovery config restores, boot options, and logs.

<p align="center">
  <img src="docs/webui-preview.svg" alt="Smart Boot Recovery WebGUI Control Panel Preview" width="100%">
</p>

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🧠 How Self-Healing Boot Works

```mermaid
flowchart TD
    A["🔌 Power On — Full-Screen Smart Boot Menu"] --> B["⚡ Multi-Core Parallel SHA-256 Audit<br/>bzimage • bzroot • bzfirmware • bzmodules • bzroot-gui"]
    B --> C{"All 5 Checksums Valid?"}
    C -- "Yes (Clean Boot)" --> D["✅ Clear Retry Counter & Boot Unraid OS"]
    C -- "No (Corruption Detected)" --> E{"Local Recovery Image<br/>unraid-recovery.img OK?"}
    E -- "Yes (Tier 1: Offline)" --> F["🛠️ Extract Only Faulty File(s)<br/>Sync + Drop Cache + Read-Back SHA-256"]
    E -- "Missing / Corrupt (Tier 2: Online)" --> G["🌐 Bring Up Wired NIC / Wi-Fi<br/>Probe releases.unraid.net (Stable or Beta/RC)"]
    G --> H["📦 Download ZIP to RAM tmpfs<br/>Verify Full ZIP SHA-256 & Repair /boot/bz*"]
    F --> I["🔁 Log Repair & Auto-Reboot into Healthy Unraid"]
    H --> I
    style A fill:#181d27,stroke:#f15a2c,stroke-width:2px,color:#f4f6fa
    style B fill:#181d27,stroke:#ff8c2f,stroke-width:2px,color:#f4f6fa
    style D fill:#14261c,stroke:#4caf50,stroke-width:2px,color:#d4f5dc
    style F fill:#241818,stroke:#f15a2c,stroke-width:2px,color:#ffd6c4
    style G fill:#182230,stroke:#3b82f6,stroke-width:2px,color:#dbeafe
    style H fill:#182230,stroke:#3b82f6,stroke-width:2px,color:#dbeafe
    style I fill:#241818,stroke:#ff8c2f,stroke-width:2px,color:#ffffff
```

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## ⚡ Features

### 🛡️ Self-Healing Early Boot (`rc.S`)
- **Multi-core parallel SHA-256:** Audits all 5 OS files (`bzimage`, `bzroot`, `bzfirmware`, `bzmodules`, `bzroot-gui`) concurrently across CPU threads *(optional `/boot/config/serialbzcheck` opt-out for slow USB 2.0 sticks)*.
- **Targeted extraction:** Mounts `/boot/recovery/unraid-recovery.img` (SquashFS or `ext4`) read-only and copies out *only* faulty file(s) — or just the 65-byte `.sha256` if the main file is intact.
- **Flash read-back verification:** Drops kernel page cache (`/proc/sys/vm/drop_caches`) and re-verifies SHA-256 directly from flash before moving replacements into place.
- **Safety guards:** 2-attempt boot-loop guard (`.repair_attempts`), OS version mismatch guard, FAT32 & ZFS clean auto-reboot, and `/boot/config/` is **100% untouched**.

### 🌐 Hybrid Local + Network Recovery (`releases.unraid.net`)
- **Automatic two-tier fallback:** Uses `unraid-recovery.img` first (offline, instant) and automatically falls back to `releases.unraid.net` if local recovery fails *(or enable `/boot/config/netrecoverfirst` to try Network first and keep the local image as fallback)*.
- **Stable & Beta/RC aware:** Probes `releases.unraid.net/json` (exact/latest stable) or `branch=next` (beta/RC), downloads into a 2 GB RAM `tmpfs`, verifies full ZIP SHA-256, repairs `/boot/bz*`, and auto-reboots.
- **Hardware-tailored NIC & Wi-Fi bundling:** Auto-detects your server's active NIC/Wi-Fi drivers (`/sys/class/net/*/device/driver` + `modinfo -F firmware`) and bundles *only* your required firmware + `curl`, `unzip`, and (if Wi-Fi is present) `wpa_supplicant`/`iw` (~3–6 MB).
- **Dedicated boot menu entries:** Includes both **Recovery Mode** (`unraidrecover`) and **Network Recovery** (`unraidnetrecover`).

### 🎨 Full-Screen Boot Theme & Auto-Update
- **Resolution-adaptive 1080p theme:** Official Syslinux 6.03 `vesamenu.c32` (BIOS + UEFI) with a `1920×1080` dark-slate & orange splash and dynamic horizontal centering across any monitor or IPMI/KVM (`800×600` to `1920×1080+`).
- **Zero-wear auto-updater:** Runs in the background from `/boot/config/go` (FAT32 `fmask=177` safe), exits in `<10 ms` on normal boots, and automatically re-patches `rc.S` + rebuilds `unraid-recovery.img` after OS upgrades while preserving custom kernel `append` options.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## ⏪ Pre-Upgrade OS Rollback

Whenever you update Unraid via **Tools → Update OS** and click **Reboot**:
1. Our `event/stopping_svcs` hook detects the newly staged `/boot/bzimage` before shutdown (zero writes on normal reboots).
2. It snapshots your current OS + pre-upgrade `/boot/config/` into `/boot/recovery/snapshots/<old_ver>/` (moving the existing recovery image for zero extra USB space during the upgrade) and inserts **"Unraid OS - Rollback to `<old_ver>`"** into `/boot/syslinux/syslinux.cfg`.
3. If the new release fails to boot, pick **Rollback** at the boot menu (`unraidrollback=<ver>`) to restore your previous OS automatically. If it boots fine but you hit a bug later, use **Settings → Utilities → Smart Boot Recovery → Rollback OS & Reboot** *(preserving your license `*.key`)*.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 💾 Backup & Restore Manager

Manage full backups from **Settings → Utilities → Smart Boot Recovery** (with `zstd -T0` compression, `.sha256` verification, retention pruning, and live log polling):

- **USB Flash (`/boot`):** Full flash backup (excludes `unraid-recovery.img` by default to stay compact; restore automatically **preserves `*.key` license files**).
- **Docker:** User templates (`templates-user`), `docker.cfg`, and `/mnt/user/appdata`, with optional graceful container stop → archive → restart.
- **Virtual Machines:** Libvirt XMLs, UEFI OVMF NVRAM, `domain.cfg`, plus an optional toggle for sparse-aware VM vDisks (`/mnt/user/domains`).

```bash
# Optional: schedule nightly backups via Unraid User Scripts / cron
/usr/local/emhttp/plugins/smart-boot-recovery/scripts/backup-manager.sh backup all
```

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🔄 Fresh Rebuild Config Upload

Rebuilding on a brand-new USB drive? Boot a fresh Unraid 7.x install, install this plugin, and upload any **Unraid Flash Backup `.zip`**, zipped `config/` folder (standard, flat, or nested), or `flash-backup-*.tar.zst` archive:
- **Parsed preview before writing:** Shows detected server name, `super.dat`, pools, shares, `network.cfg`, Docker templates count, VM config, plugins count, and license keys.
- **Selective restore:** Check/uncheck Disks/Array, Network/Identity, Docker, VMs, and Community Plugins — `*.key` is unchecked by default so a new USB GUID isn't overwritten.
- **Safety snapshot + 1-click reboot:** Automatically snapshots current `/boot/config/`, preserves the `/boot/config/go` hook, and reboots straight back into your full server configuration.

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

## 🔐 Cryptographic Verification

Because this plugin **never unpacks or repacks Unraid's rootfs**—it only appends a tiny `zstd`-`cpio` overlay to the end of `bzroot`—anyone can mathematically prove **zero original Unraid bytes were altered**:

```bash
# Verify /boot/bz* hashes, untouched bzroot prefix hash, and Syslinux 6.03 binaries
/bin/bash /boot/recovery/verify-integrity.sh /boot

# Inspect exact line-by-line diff against stock LimeTech rc.S
/bin/bash /boot/recovery/verify-integrity.sh /boot --diff
```

<details>
<summary><strong>Official Syslinux 6.03 <code>vesamenu.c32</code> SHA-256 Checksums</strong></summary>

```text
# 32-bit Legacy BIOS (syslinux/vesamenu.c32)
3c10fff4d9553c93e35f58b820100fe533dbec6ef48e0757f717ccb3b1c26a26

# 64-bit UEFI (EFI/boot/vesamenu.c32)
147cf966d3d27e525f5e2cc40e05439f97655601f3947dfe4f51a36c3680e58e
```

</details>

<details>
<summary><strong>Logs &amp; Optional Flags</strong></summary>

- `/boot/recovery/repair.log` — Boot-time auto-repairs &amp; OS rollbacks
- `/boot/recovery/auto-update.log` — Initial setup, pre-upgrade snapshots &amp; post-upgrade rebuilds
- `/boot/recovery/backup.log` — WebGUI / CLI Flash, Docker, VM backups &amp; restores
- `/boot/recovery/.repair_attempts` — Consecutive repair counter (auto-deleted on clean boot)
- `/boot/config/serialbzcheck` — *(Optional)* Force sequential SHA-256 checking on slow USB 2.0 drives
- `/boot/config/netrecoverfirst` — *(Optional)* Try Network Recovery before local image
- `/boot/recovery/wpa_supplicant.conf` — *(Optional)* Wi-Fi credentials for early-boot Network Recovery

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

<p align="center"><img src="docs/divider.svg" width="100%" alt=""></p>

<p align="center">
  <sub>Unofficial community project (Alpha) • Always keep a current flash backup before modifying boot files • MIT License</sub>
</p>
