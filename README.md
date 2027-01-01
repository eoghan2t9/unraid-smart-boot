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

Once installed, open **Settings → Utilities → Smart Boot Recovery** to view live recovery status, run **Backup & Restore** for your **USB Flash Drive, Docker (appdata + templates), and VMs (XML/NVRAM + optional vDisks)**, run cryptographic integrity verification, toggle boot options (`serialbzcheck` / `netrecoverfirst`), trigger a manual rebuild, and inspect logs.

---


Have you ever rebooted a headless Unraid server only for it to stall indefinitely at `bzmodules checksum error - press ENTER key to reboot...` due to USB flash bitrot or an unclean shutdown?

**Unraid Smart Boot Recovery** makes Unraid's early boot (`rc.S`) self-healing: if a boot file fails its SHA-256 checksum, it automatically mounts a local read-only recovery image on `/boot`, restores **only** the faulty file(s), verifies the flash read-back checksum after dropping page cache, logs the repair, and automatically reboots into a healthy system — **all completely hands-free**.

> **100% EULA-Compliant & Open Source (~71 KB):** This package contains **zero Unraid binaries**. It consists solely of plain-text bash scripts and official `kernel.org` Syslinux 6.03 `vesamenu.c32` modules. On first boot, your server builds its own recovery image locally from your existing official Unraid files.

---

## Features

### Self-Healing Boot Recovery
- **Single-pass audit of all 5 OS files:** Checks `bzimage`, `bzroot`, `bzfirmware`, `bzmodules`, and `bzroot-gui` (plus their `.sha256` files) together and repairs every faulty file in one pass before rebooting.
- **Multi-core parallel SHA-256 verification:** Hashes all 5 files concurrently across available CPU threads during boot to shave seconds off startup on USB 3.0+, SSD/NVMe, ZFS boot pools, and lower-power CPUs *(optional `/boot/config/serialbzcheck` opt-out for older USB 2.0 sticks)*.
- **Smart targeted extraction:** Mounts `/boot/recovery/unraid-recovery.img` read-only (supports both SquashFS and ext4) and copies out **only** the corrupted file(s). If only a 65-byte `.sha256` file is missing/damaged while the main file is intact, it restores only the `.sha256`.
- **Flash read-back verification:** After writing a replacement file and running `sync`, drops kernel page cache (`/proc/sys/vm/drop_caches`) and re-verifies the SHA-256 directly from flash media before moving it into place — catching dying USB drives that silently corrupt writes.
- **Boot-loop protection:** Tracks consecutive repair attempts in `/boot/recovery/.repair_attempts` (max **2** attempts, automatically cleared on a clean boot) so a physically failing USB stick never loops forever.
- **OS version mismatch guard:** Verifies the recovery image's embedded `version` stamp against `/etc/unraid-version` before restoring.
- **Fallback Recovery Mode (`unraidrecover`):** Adds an **"Unraid OS - Recovery Mode"** entry to the boot menu using a separate `/recovery/bzimage` + `/recovery/bzroot` in case `/bzimage` or `/bzroot` is too damaged to reach normal early boot.
- **Full Network Recovery (`unraidnetrecover` & automatic fallback):**
  - If `/boot/recovery/unraid-recovery.img` is missing, corrupted, or version-mismatched—or when you select **"Unraid OS - Network Recovery"** from the boot menu—early boot brings up wired Ethernet (DHCP or static IPv4 from `/boot/config/network.cfg`) or Wi-Fi (`wpa_supplicant.conf`).
  - Automatically probes Unraid's official `releases.unraid.net` servers for your exact/latest **stable** release (or latest **beta/RC** build on the `next` channel if you run a prerelease), downloads the ZIP into a RAM `tmpfs`, verifies the full ZIP **SHA-256**, repairs `/boot/bz*` without touching `/boot/config/`, and automatically reboots.
  - **Hardware-tailored NIC & Wi-Fi firmware bundling:** When `auto-update-recovery.sh` runs on your live server, it inspects your active NIC/Wi-Fi drivers (`/sys/class/net/*/device/driver` + `modinfo -F firmware`) and surgically bundles *only* your server's required firmware blobs plus `curl`, `unzip`, and (if Wi-Fi is present) `wpa_supplicant`/`iw` into `/opt/recovery/` inside the `bzroot` overlay (~3–6 MB, zero redistributed binaries).
  - *(Optional)* Create `/boot/config/netrecoverfirst` to try Network Recovery first and keep `unraid-recovery.img` as the offline fallback.
- **FAT32 & ZFS boot support:** Cleanly flushes and unmounts `/boot` on both FAT32 USB drives and ZFS boot pools before auto-rebooting.

### Automatic Post-Update Regeneration
- Hooked in the background from `/boot/config/go` (exits in `<10 ms` with **zero flash writes** on normal boots).
- On the first boot after an Unraid OS upgrade:
  1. Verifies all 5 newly installed `/boot/bz*` files against their `.sha256` checksums.
  2. Extracts the new release's stock `etc/rc.d/rc.S` and **dynamically injects** the recovery logic (preserving any upstream LimeTech changes; safely aborts with a WebGUI warning if a future major release changes `rc.S` layout).
  3. Validates syntax with `bash -n`, appends a tiny `root:root` `zstd`-`cpio` overlay to `/boot/bzroot` (preserving 100% of original permissions, setuid bits, and `/dev` nodes), and updates `/boot/bzroot.sha256`.
  4. Rebuilds `/boot/recovery/unraid-recovery.img` natively using Unraid's built-in `/sbin/mke2fs -d` (zero external packages required).
  5. Sends an Unraid WebGUI notification when finished.

### Unraid-Themed Graphical Boot Manager
- Upgrades the plain Syslinux text menu to an `800×600` dark-slate & signature Unraid orange/red graphical boot menu using official **Syslinux 6.03** `vesamenu.c32` (32-bit Legacy BIOS + 64-bit UEFI) and `/syslinux/unraid-splash.png`.
- Includes hotkeys (`U`, `G`, `S`, `M`, `R`, `T`) and live per-entry help descriptions.
- Automatically preserves all your custom kernel `append` options (e.g., `vfio-pci.ids`, `isolcpus`) and restores the theme if a future upgrade resets `syslinux.cfg` (after verifying Syslinux `6.03` ABI compatibility).

### `/boot/config/` Is 100% Untouched
- Neither boot-time recovery nor the auto-updater ever modifies, overwrites, or backs up `/boot/config/`. Your drive assignments (`super.dat`), license `.key`, shares, Docker/VM settings, and plugins are completely left alone.

---

## Requirements
- **Unraid OS 7.x** (tested on 7.4.1 and simulated 7.4.1 → 7.4.2 upgrade)
- At least **~1.4 GB free** on your `/boot` USB flash drive (for `unraid-recovery.img` + fallback kernel/initrd)
- Always take a flash backup first (**Main → Boot Device → Flash Backup**)

---

## Installation (3 Steps)

1. **Download `Unraid-SmartBoot-Recovery-Kit.zip` (~71 KB)** and copy the **`recovery/`** folder onto the root of your Unraid USB boot drive (`/boot/recovery/`).
2. **Add one line** to the bottom of your existing `/boot/config/go`:
   ```bash
   # Smart Boot Recovery: auto-initialize & rebuild recovery image after Unraid OS updates
   [ -f /boot/recovery/auto-update-recovery.sh ] && /bin/bash /boot/recovery/auto-update-recovery.sh &
   ```
3. **Reboot** — or initialize immediately without rebooting by running this in the Unraid terminal:
   ```bash
   /bin/bash /boot/recovery/auto-update-recovery.sh
   ```
   You'll receive a green Unraid WebGUI notification once `/boot/recovery/unraid-recovery.img` and the patched `bzroot` are ready (takes ~20–40 seconds depending on USB write speed).

---

## Verify Integrity (Cryptographic Proof)

Because this kit **never unpacks or repacks Unraid's rootfs**—it only appends a ~5 KB `zstd`-`cpio` overlay containing `etc/rc.d/rc.S` to the end of `bzroot`—you can mathematically prove that **zero original Unraid bytes were altered**:

```bash
/bin/bash /boot/recovery/verify-integrity.sh /boot
```

To inspect every single line changed between LimeTech's stock `rc.S` and the patched `rc.S`:
```bash
/bin/bash /boot/recovery/verify-integrity.sh /boot --diff
```

What it verifies:
- `bzimage`, `bzfirmware`, `bzmodules`, and `bzroot-gui` are 100% untouched official Unraid files.
- The original prefix of `bzroot` (`0..87966572` on Unraid 7.4.1) hashes to LimeTech's exact official `bzroot.sha256` (`cc678e9696ada4aa185db42c92f0fd3223f363a86228f6632b32a181e589d1d7`).
- The appended overlay contains **only** `etc/rc.d/rc.S`.
- Both `vesamenu.c32` binaries match official `kernel.org` `syslinux-6.03.tar.xz` SHA-256 hashes:
  - BIOS (`syslinux/vesamenu.c32`): `3c10fff4d9553c93e35f58b820100fe533dbec6ef48e0757f717ccb3b1c26a26`
  - UEFI (`EFI/boot/vesamenu.c32`): `147cf966d3d27e525f5e2cc40e05439f97655601f3947dfe4f51a36c3680e58e`

---

## Logs & Optional Configuration

| File on `/boot` | Purpose |
| --- | --- |
| `/boot/recovery/repair.log` | Timestamped log of every boot-time auto-repair |
| `/boot/recovery/auto-update.log` | Log of initial setup & automatic post-upgrade rebuilds |
| `/boot/recovery/.repair_attempts` | Consecutive repair counter (auto-deleted on clean boot) |
| `/boot/config/serialbzcheck` | *(Optional)* Create this empty file (`touch /boot/config/serialbzcheck`) to force sequential SHA-256 checking on slow USB 2.0 drives |
| `/boot/config/netrecoverfirst` | *(Optional)* Create this empty file to try Network Recovery (`releases.unraid.net`) first and use `unraid-recovery.img` as offline fallback |
| `/boot/recovery/wpa_supplicant.conf` | *(Optional)* Wi-Fi credentials for early-boot Network Recovery over wireless |

---

## How to Uninstall / Revert to Stock

1. Remove the `auto-update-recovery.sh` line from `/boot/config/go`.
2. Delete `/boot/recovery/`, `/boot/syslinux/vesamenu.c32`, `/boot/syslinux/unraid-splash.png`, and `/boot/EFI/boot/vesamenu.c32`.
3. In `/boot/syslinux/syslinux.cfg`, change `default vesamenu.c32` back to `default menu.c32` (or restore your backup `syslinux.cfg`).
4. Replace `/boot/bzroot` and `/boot/bzroot.sha256` with the stock copies from your Unraid release ZIP (or your flash backup) and reboot.

---

*Disclaimer: This is an unofficial community modification. Always keep a current backup of your Unraid flash drive before modifying boot files.*
