# Unraid Smart Boot Recovery

![Status](https://img.shields.io/badge/Status-Alpha%20Release-orange?style=flat-square)
![Plugin Version](https://img.shields.io/badge/Plugin%20Version-2027.01.04-blue?style=flat-square)
![Unraid](https://img.shields.io/badge/Unraid-7.x-f15a2c?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)

> [!WARNING]
> **Alpha Release (`v2027.01.04`):** This project is currently in **alpha** and is still undergoing full real-hardware testing. Do **not** deploy on a mission-critical server without first taking a full flash drive backup (**Main → Boot Device → Flash Backup**). Expect changes as testing progresses.

Self-healing boot checksum recovery, automatic pre-upgrade OS rollback snapshots, hybrid local + network repair (`releases.unraid.net`), multi-core parallel SHA-256 verification, WebGUI Backup & Restore (Flash, Docker, VMs + Fresh-Rebuild Config ZIP Upload), and a full-screen graphical Syslinux 6.03 boot manager for **Unraid OS 7.x**.

![Smart Boot Manager Preview](docs/boot-menu-preview.png)

> **100% EULA-Compliant & Open Source:** This repository contains **zero Unraid binaries**. On installation, your server builds `/boot/recovery/unraid-recovery.img` and patches `/boot/bzroot` locally from your own official Unraid files.

---

## 1-Click Plugin Installation (Running Unraid Server)

In the Unraid WebGUI, go to **Plugins → Install Plugin**, paste this URL, and click **Install**:

```
https://raw.githubusercontent.com/eoghan2t9/unraid-smart-boot/main/plugin/smart-boot-recovery.plg
```

Once installed, open **Settings → Utilities → Smart Boot Recovery** to manage recovery images, OS rollback snapshots, backups, disaster-recovery config restores, boot options, and logs.

---

## Features

### 1. Self-Healing Early-Boot Recovery (`rc.S`)
- **Single-pass audit of all 5 OS files:** Checks `bzimage`, `bzroot`, `bzfirmware`, `bzmodules`, and `bzroot-gui` (plus their `.sha256` files) together and repairs every faulty file in one pass before rebooting.
- **Multi-core parallel SHA-256 verification:** Hashes all 5 files concurrently across available CPU threads during boot to shave seconds off startup on USB 3.0+, SSD/NVMe, ZFS boot pools, and lower-power CPUs *(optional `/boot/config/serialbzcheck` opt-out for older USB 2.0 sticks)*.
- **Smart targeted extraction:** Mounts `/boot/recovery/unraid-recovery.img` read-only (auto-detecting SquashFS or `ext4`) and copies out **only** the faulty file(s). If only a 65-byte `.sha256` file is missing/damaged while the main file is intact, it restores only the `.sha256`.
- **Flash read-back verification:** After writing a replacement file and running `sync`, drops kernel page cache (`/proc/sys/vm/drop_caches`) and re-verifies the SHA-256 directly from flash media before moving it into place — catching dying USB drives that silently corrupt writes.
- **Boot-loop protection:** Tracks consecutive repair attempts in `/boot/recovery/.repair_attempts` (max **2** attempts, automatically cleared on a clean boot) so a physically failing USB stick never loops forever.
- **OS version mismatch guard:** Verifies the recovery image's embedded `version` stamp against `/etc/unraid-version` before restoring.
- **FAT32 & ZFS boot support:** Cleanly flushes and unmounts `/boot` on both FAT32 USB drives and ZFS boot pools before auto-rebooting.

### 2. Hybrid Local + Network Recovery (`releases.unraid.net`)
- **Automatic two-tier fallback:** Uses `/boot/recovery/unraid-recovery.img` first (instant, offline) and automatically falls back to **Network Recovery** if the local image is missing, corrupted, or version-mismatched *(or enable `/boot/config/netrecoverfirst` in the WebGUI to try Network first and keep `unraid-recovery.img` as the offline fallback)*.
- **Dedicated boot menu entries:** Includes **Recovery Mode (`unraidrecover`)** and **Network Recovery (`unraidnetrecover`)** using fallback `/recovery/bzimage` + `/recovery/bzroot` in case `/bzimage` or `/bzroot` is too damaged to reach normal early boot.
- **Stable & Beta/RC probing:** Automatically probes Unraid's official `releases.unraid.net` servers for your exact/latest **stable** build (`releases.unraid.net/json`) or latest **beta/RC** build (`releases.unraid.net/os?branch=next`), downloads the ZIP into a RAM `tmpfs`, verifies the full ZIP **SHA-256**, repairs `/boot/bz*` without touching `/boot/config/`, and auto-reboots.
- **Hardware-tailored NIC & Wi-Fi firmware bundling:** When `auto-update-recovery.sh` runs on your live server, it inspects your active NIC/Wi-Fi drivers (`/sys/class/net/*/device/driver` + `modinfo -F firmware`) and surgically bundles *only* your server's required firmware blobs plus `curl`, `unzip`, and (if Wi-Fi is present) `wpa_supplicant`/`iw` into `/opt/recovery/` inside the `bzroot` overlay (~3–6 MB, zero redistributed binaries).

### 3. Automatic Pre-Upgrade OS Snapshots & Rollback
- **Stock Unraid Update OS hook (`event/stopping_svcs`):** Whenever you update Unraid via **Tools → Update OS** and click **Reboot**, the plugin detects the newly staged `/boot/bzimage` before shutdown (zero writes on normal reboots) and automatically saves your current OS + pre-upgrade `/boot/config/` into `/boot/recovery/snapshots/<old_ver>/` (moving the existing recovery image for zero extra USB space during the upgrade).
- **Boot-menu OS Rollback (`unraidrollback=<ver>`):** Automatically adds an **"Unraid OS - Rollback to `<old_ver>`"** entry to `/boot/syslinux/syslinux.cfg` *before* the new OS even boots once. If the new OS fails to boot or breaks hardware, select Rollback from the boot menu to restore all 5 previous OS files and auto-reboot cleanly.
- **WebGUI 1-Click Rollback:** Under **Settings → Utilities → Smart Boot Recovery**, view saved OS snapshots, create a manual snapshot before upgrading, or click **Rollback OS & Reboot** / **Rollback OS + Config & Reboot** *(preserves your USB license `*.key`)*.

### 4. WebGUI Backup & Restore Manager (Flash, Docker, VMs)
- **USB Flash Boot Device:** Full `/boot` backup compressed with multi-threaded `zstd -T0` + `.sha256` checksum (excludes `unraid-recovery.img` by default to keep archives compact; Flash restore automatically **preserves your license `*.key`**).
- **Docker (Appdata + Templates):** Backs up user templates (`/boot/config/plugins/dockerMan/templates-user`), `docker.cfg`, and appdata (`/mnt/user/appdata`) with optional graceful stop/restart of running containers for consistent database backups.
- **Virtual Machines:** Backs up libvirt XML definitions, UEFI OVMF NVRAM, `domain.cfg`, plus an optional toggle for sparse-aware VM vDisks (`/mnt/user/domains`).
- **Archive Manager & Retention:** Lists all `.tar.zst` archives with Type badge, size, date, SHA-256 status, **Verify / Restore / Delete** buttons, automatic retention pruning (default: keep last `5` per type), live log polling, and standalone CLI (`/usr/local/emhttp/plugins/smart-boot-recovery/scripts/backup-manager.sh backup all`) for cron / User Scripts scheduling.

### 5. Disaster Recovery — Fresh-Rebuild Config Archive Upload
- Rebuilding on a brand-new USB stick? Boot a fresh Unraid 7.x install, install this plugin, and upload any **Unraid Flash Backup `.zip`**, zipped `config/` folder (standard `config/...`, flat, or nested wrapper layout), or `flash-backup-*.tar.zst` / `.tar.gz` archive.
- **Parsed Preview & Selective Restore:** Automatically detects and previews your server name, disk/array assignments (`super.dat`, `disk.cfg`, pools, shares), network/identity/users, Docker templates, VM config, community plugins, and license keys before writing anything.
- **Safe by default:** Takes an automatic pre-restore snapshot of `/boot/config/`, leaves `*.key` unchecked by default so a new USB drive's GUID-bound license isn't overwritten, preserves the `/boot/config/go` hook, and offers **1-Click Restore & Reboot** to bring your disks, network, Dockers, VMs, and plugins straight back online.

### 6. Automatic Post-Update Regeneration & Full-Screen Boot Manager
- **Zero-wear fast-path:** Hooked in the background from `/boot/config/go` (`[ -f ... ] && /bin/bash ... &`, FAT32 `fmask=177` compatible); exits in `<10 ms` with zero flash writes on normal boots.
- **Dynamic `rc.S` patching:** On the first boot after an Unraid OS upgrade, verifies all 5 new `/boot/bz*` files, extracts the new release's stock `rc.S`, dynamically injects Smart Boot Recovery (preserving upstream LimeTech changes), appends the `root:root` `zstd`-`cpio` overlay, rebuilds `unraid-recovery.img` natively via `/sbin/mke2fs -d`, and sends an Unraid WebGUI notification.
- **Full-screen resolution-adaptive boot theme:** Uses official **Syslinux 6.03** `vesamenu.c32` (32-bit Legacy BIOS + 64-bit UEFI) with a `1920×1080` full-bleed dark-slate & amber/orange splash (`SMART BOOT` shield emblem, zero LimeTech logos) and dynamic horizontal centering across any monitor or IPMI/KVM (`800×600` to `1920×1080+`). Automatically restores theme files and preserves custom kernel `append` flags if an upgrade resets `syslinux.cfg`.
- **`/boot/config/` untouched:** Boot-time recovery and the auto-updater never modify or overwrite `/boot/config/` (drive assignments, license `.key`, shares, Docker/VM configs, plugins).

---

## Verify Integrity (Cryptographic Proof)

Because this tool **never unpacks or repacks Unraid's rootfs**—it only appends a tiny `zstd`-`cpio` overlay to the end of `bzroot`—you can mathematically prove that **zero original Unraid bytes were altered**:

```bash
/bin/bash /boot/recovery/verify-integrity.sh /boot
```

To inspect every single line changed between LimeTech's stock `rc.S` and the patched `rc.S`:
```bash
/bin/bash /boot/recovery/verify-integrity.sh /boot --diff
```

Official `kernel.org` Syslinux 6.03 `vesamenu.c32` SHA-256 hashes bundled in `theme/`:
- BIOS (`syslinux/vesamenu.c32`): `3c10fff4d9553c93e35f58b820100fe533dbec6ef48e0757f717ccb3b1c26a26`
- UEFI (`EFI/boot/vesamenu.c32`): `147cf966d3d27e525f5e2cc40e05439f97655601f3947dfe4f51a36c3680e58e`

---

## Logs & Optional Configuration

| File on `/boot` | Purpose |
| --- | --- |
| `/boot/recovery/repair.log` | Timestamped log of every boot-time auto-repair & OS rollback |
| `/boot/recovery/auto-update.log` | Log of initial setup, pre-upgrade snapshots & post-upgrade rebuilds |
| `/boot/recovery/backup.log` | Log of WebGUI / CLI Flash, Docker, VM backups & restores |
| `/boot/recovery/.repair_attempts` | Consecutive repair counter (auto-deleted on clean boot) |
| `/boot/config/serialbzcheck` | *(Optional)* Force sequential SHA-256 checking on slow USB 2.0 drives |
| `/boot/config/netrecoverfirst` | *(Optional)* Try Network Recovery (`releases.unraid.net`) before local image |
| `/boot/recovery/wpa_supplicant.conf` | *(Optional)* Wi-Fi credentials for early-boot Network Recovery over wireless |

---

## Changelog

- **`v2027.01.04`** — Automatic pre-upgrade OS rollback snapshots (`event/stopping_svcs` hook + boot-menu `unraidrollback=<ver>` + WebGUI 1-click Rollback OS / OS+Config & Reboot).
- **`v2027.01.03`** — Disaster Recovery Config Archive Upload (`.zip`, `.tar.zst`, `.tar.gz`), parsed preview, selective category restore, automatic pre-restore snapshot, and 1-click Restore & Reboot.
- **`v2027.01.02`** — WebGUI Backup & Restore Manager (Flash, Docker appdata + templates, VM XML/NVRAM + sparse vDisks), retention pruning, and standalone `backup-manager.sh` CLI.
- **`v2027.01.01`** — Initial alpha release: self-healing `rc.S`, multi-core parallel SHA-256, hybrid Local + Network Recovery (`releases.unraid.net`), surgical NIC/Wi-Fi firmware bundling, auto post-update regeneration, and full-screen `1920×1080` Syslinux 6.03 theme.

---

## How to Uninstall / Revert to Stock

1. Uninstall **Smart Boot Recovery** from Unraid's **Plugins** page (removes the WebGUI plugin, event hook, and `/boot/config/go` entry).
2. *(Optional full revert)* Delete `/boot/recovery/`, `/boot/syslinux/vesamenu.c32`, `/boot/syslinux/unraid-splash.png`, and `/boot/EFI/boot/vesamenu.c32`, restore `default menu.c32` in `/boot/syslinux/syslinux.cfg`, and replace `/boot/bzroot` + `/boot/bzroot.sha256` with the stock copies from your Unraid release ZIP.

---

*Disclaimer: This is an unofficial community modification currently in alpha. Always keep a current backup of your Unraid flash drive before modifying boot files.*
