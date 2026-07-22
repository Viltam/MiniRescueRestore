# Uautoback — AGENTS.md

## Project Overview

Minimal Linux USB-based backup/restore system. Builds a bootable U-disk
(BIOS+UEFI) with a busybox initramfs. Supports full-disk backup to compressed
images, restore from those images, and byte-for-byte disk clone. Two editions:

- **MiniRescue** (top-level + MiniRescue/): Full interactive TUI menu (backup,
  restore, clone, disk info, reboot, poweroff). Supports .img, .img.gz,
  .img.zst, .img.xz formats. ANSI-colored, Chinese + English prompts.
- **DiskRestore** (DiskRestore/): Silent auto-restore. Finds first .img.gz and
  first non-boot disk, writes with dd+optional pv progress, poweroffs on
  completion. English only, zero interaction.

## Editions vs Source Code

Two independent implementations:

| Layer | Location | Init style | Menu | Self-contained? |
|-------|----------|-----------|------|-----------------|
| All-in-one builder | `./minirescue.sh` | v2 (verbose, insmod) | Embedded (v1.4) | Copies from system |
| Standalone editions | `MiniRescue/`, `DiskRestore/` | v3 (quiet, `2>/dev/null`) | Local file | Yes — bundles vmlinuz, busybox, GRUB, initramfs |

The top-level `minirescue.sh` is the **original all-in-one builder**: it
partitions, formats, builds initramfs with embedded init v2 and embedded menu
v1.4, and installs GRUB — everything from system resources.

`MiniRescue/` and `DiskRestore/` are **self-contained standalone editions**:
they bundle all deployment artifacts (kernel, busybox, GRUB modules, initramfs)
so deployment works on ANY Linux host without matching kernel/GRUB installation.

## Build / Deploy

```bash
# Bootstrap: regenerate deployment artifacts (run once after clone)
sudo bash ./.bootstrap.sh

# One-key deploy: works on ANY Linux host with GRUB + parted
sudo MiniRescue/minirescue.sh /dev/sdX        # MiniRescue (interactive menu)
sudo DiskRestore/minirescue.sh /dev/sdX       # DiskRestore (silent restore)

# Build full U-disk from system resources (top-level all-in-one)
sudo ./minirescue.sh /dev/sdX

# Deploy to both sde (MiniRescue) and sdf (DiskRestore) in one pass
sudo ./deploy_all.sh
```

**Host dependencies:** `busybox`, `parted`, `grub-pc-bin`,
`grub-efi-amd64-bin`, `mkfs.fat` (or `dosfstools`), `cpio`, `zstd`,
`exfat-utils` (or `exfatprogs`), `grub-mkfont` (optional, for CJK GRUB).

**Self-contained deploy** (`MiniRescue/` and `DiskRestore/`): bundles pre-built
`vmlinuz`, `busybox`, GRUB modules (`boot/grub/i386-pc/`), UEFI GRUB
(`EFI/BOOT/BOOTX64.EFI`), and initramfs (`boot/initramfs`). The `minirescue.sh`
script copies these directly to the U-disk — only `parted`, `grub-install`,
`grub-mkstandalone`, and `mkfs` are required on the build host.

**Regenerate artifacts:** After changing kernel/GRUB/busybox, run:
```bash
sudo bash ./.bootstrap.sh
```

## Architecture

```
U-disk Partition Layout (GPT) — top-level minirescue.sh:
  sdX1 (1M)      BIOS_GRUB          — GRUB core.img (i386-pc)
  sdX2 (60M)     FAT32 EFI/MINIRESCUE — kernel + initramfs + menus + GRUB UEFI
  sdX3 (rest)    ext4 (label=RESCUE)  — backup images (*.img.gz)

U-disk Partition Layout — MiniRescue/DiskRestore standalone:
  sdX1 (1M)      BIOS_GRUB          — GRUB core.img
  sdX2 (60M)     FAT32 MINIRESCUE   — kernel + initramfs + menu + GRUB UEFI
  sdX3 (rest)    exFAT (label=STORAGE) — backup images

Boot flow:
  UEFI/BIOS → GRUB (timeout=0, quiet loglevel=0)
    → kernel with console=tty0 quiet [or single for debug]
    → /init (embedded in initramfs)
      → mount proc / sysfs / devtmpfs / tmpfs
      → create /dev/null, console, tty, tty0, random nodes
      → boot log pipe (stdout → named pipe → tee → file + console)
      → modprobe drivers (see below)
      → sleep 5 → SCSI rescan → sleep 2
      → discover MINIRESCUE partition:
          scan /dev/sd*[0-9] /dev/nvme*n*p* for FAT32 with rescue/menu
      → mount STORAGE (ext4 or exFAT, same disk, partition 3)
      → save boot.log + dmesg to STORAGE/logs/
      → exec > $CONSOLE  (SIGPIPE guard: kill tee BEFORE redirecting)
      → launch chain:
          DiskRestore/menu (priority)
          MiniRescue/menu (fallback)
          /rescue/menu (initramfs-internal fallback)
          /bin/sh (shell fallback)
```

## Driver Loading Sequence

```
Storage:      nvme, ahci, libahci, sd_mod
USB hosts:    xhci-pci, xhci-pci-renesas, xhci-plat-hcd,
              xhci_hcd, ehci_hcd, uhci_hcd, ohci_hcd
Virtual/SCSI: vmw_pvscsi, virtio_scsi, virtio_blk, uas, usb_storage
HID:          hid, hid-generic, usbhid
Input:        i8042, serio, atkbd, evdev
Filesystems:  ext4, vfat, exfat, nls_utf8, nls_cp437, nls_cp936, nls_iso8859-1
```

All modprobes use `|| true` — failures are non-fatal because most drivers are
compiled into the kernel on recent Ubuntu kernels.

## Key Files & Directories

- **`minirescue.sh`** (top-level, 1009 lines): All-in-one U-disk builder.
  Partitions, formats, installs GRUB (BIOS+UEFI), copies kernel, builds
  initramfs with embedded init v2 and embedded menu v1.4. The primary entry
  point when building from system resources.
- **`deploy_all.sh`**: Developer convenience script. Deploys MiniRescue→`/dev/sde`
  and DiskRestore→`/dev/sdf` in one pass. Hardcoded device paths.
- **`MiniRescue/`**: Self-contained standalone MiniRescue edition. Bundles
  `vmlinuz`, `busybox`, `boot/` (GRUB modules + initramfs), `EFI/` (UEFI GRUB),
  `menu` (v1.4 TUI), `build_initramfs.sh`, `minirescue.sh`, `replace_init.sh`,
  `init_template.sh`.
- **`DiskRestore/`**: Self-contained standalone DiskRestore edition (silent
  auto-restore). Same bundle as MiniRescue/ but with restore-only menu and
  init (no `replace_init.sh`).
- **`archive/`**: Historical snapshots of earlier iterations.

### MiniRescue/ and DiskRestore/ internal structure

- **`vmlinuz`**: Pre-built kernel binary (copied to U-disk during deploy)
- **`busybox`**: Pre-built busybox binary (embedded in initramfs + rescue fallback)
- **`boot/initramfs`**: Pre-built initramfs with kernel modules + init script
- **`boot/grub/`**: GRUB BIOS modules + configuration
- **`EFI/BOOT/BOOTX64.EFI`**: GRUB UEFI standalone binary
- **`menu`**: The menu script (TUI for MiniRescue, silent for DiskRestore)
- **`rescue/`**: Runtime fallback files (busybox + menu) deployed to U-disk
- **`build_initramfs.sh`**: Initramfs builder. Copies busybox symlinks, kernel
  modules (decompresses `.ko.zst`→`.ko`), ntfs-3g, pv. Embeds init from
  `init_template.sh`. Prefers local `vmlinuz` over system `/boot/`.
- **`init_template.sh`**: The "v3" init script template. Contains `KERNEL_VER`
  placeholder → substituted at build time via `sed`.
- **`replace_init.sh`** (MiniRescue only): Syncs `init_template.sh` into
  `build_initramfs.sh`. Run after editing an init template.

## Init Script Flow (v3, from init_template.sh)

1. Mount proc, sysfs, devtmpfs, tmpfs (512M)
2. Create /dev/null, console, tty, tty0, random, urandom if missing
3. Boot log: stdout → named pipe → `tee -a /tmp/boot.log` (background)
4. Load all kernel drivers (quiet: `2>/dev/null || true`)
5. `sleep 5` → SCSI rescan → `sleep 2`
6. Print block devices and input devices
7. **Mount MINIRESCUE** (FAT32): scan `/dev/sd*[0-9]` and `/dev/nvme*n*p*`,
   try vfat first, then auto-detect. Check for `rescue/menu` or
   `rescue/MiniRescue/menu` or `rescue/DiskRestore/menu`.
8. **Mount STORAGE**: same base disk as MINIRESCUE, partition 3 (ext4 or
   auto-detect). Mounts to `/mnt/data/images`.
9. Find available console (`tty1` > `tty0` > `/dev/console`)
10. **Kill tee**, `exec > "$CONSOLE"` (P0: must redirect BEFORE any echo to
    avoid SIGPIPE killing PID 1)
11. Save boot.log + dmesg to `$LOGDIR`
12. **Launch chain**: `DiskRestore/menu` → `MiniRescue/menu` → `/rescue/menu` → shell

## Common Pitfalls

- **`.ko.zst` refs in modules.dep**: `build_initramfs.sh` decompresses `.ko.zst`
  to `.ko` and runs `sed -i 's/\.ko\.zst/\.ko/g'` on `modules.dep`. If modules
  fail to load, verify `modules.dep` references match actual `.ko` filenames.
- **SIGPIPE kills PID 1**: After killing the boot-log tee process, always
  `exec > "$CONSOLE"` before any subsequent `echo`. Violating this causes
  immediate init death when the pipe breaks.
- **busybox lacks `blkid` and `mount -L`**: All partition detection scans
  `/dev/sd*[0-9]` directly. No label-based lookup.
- **No busybox on build host**: `apt-get install busybox`. The initramfs copies
  busybox as the single userspace binary.
- **pv not available**: Falls back to plain `dd` without progress bar. pv is
  optional, copied into initramfs when available.
- **CJK text = boxes**: Linux framebuffer console lacks CJK fonts. Only English
  is reliably displayable. MiniRescue menu uses Chinese labels but this shows
  as garbage on most console hardware.
- **init v2 vs v3**: The top-level `minirescue.sh` (all-in-one) embeds the
  "v2" init with verbose output and `insmod` fallbacks. `MiniRescue/` and
  `DiskRestore/` use the "v3" init (quieter, cleaner). Edits to
  `init_template.sh` only affect the v3 path; the v2 init is edited directly
  inside `minirescue.sh`.

## GRUB Config

- Top-level `minirescue.sh`: `timeout=3`, bilingual Chinese/English menu,
  includes debug shell entry. CJK font attempted via `grub-mkfont`.
- Standalone `MiniRescue/minirescue.sh` & `DiskRestore/minirescue.sh`:
  `timeout=0`, no fonts, plain English config.
- All use `search --no-floppy --label --set=root RESCUE` (top-level) or
  `search --no-floppy --label --set=root MINIRESCUE` (standalone).

Regenerate UEFI GRUB after config changes:

```bash
grub-mkstandalone --format=x86_64-efi --output=/mnt/EFI/BOOT/BOOTX64.EFI \
  --locales="" --fonts="" \
  --modules="part_gpt fat exfat ext2 linux echo normal" \
  "boot/grub/grub.cfg=/mnt/boot/grub/grub.cfg"
```

## Coding Conventions

- **Shell style**: POSIX `#!/bin/sh` for init and menu scripts (run inside
  busybox ash). `#!/bin/bash` for builder scripts (run on Ubuntu host).
- **Error handling**: Builders use `set -e`. Init scripts use `|| true`
  everywhere — every modprobe, mount, and copy is best-effort.
- **Quiet by default**: Most modprobes redirect `2>/dev/null`. The v3 init
  suppresses all driver loading noise.
- **Templates use placeholder**: `KERNEL_VER` in init_template.sh → `sed`
  substitution at build time.
- **Menu ANSI codes**: `printf '%b\n'` via `echoc()` shell function
  (busybox `echo` doesn't interpret escapes). `\033c` for clear screen.
- **Color scheme**: `R=red`, `G=green`, `Y=yellow`, `C=cyan`, `B=blue`,
  `W=white`, `D=dim`, `N=reset`.
- **dd options**: `conv=fsync` always. `status=progress` added if `dd --help`
  shows it (busybox dd lacks this).

## Testing

Build a U-disk and boot on target hardware:

```bash
# Build
sudo ./minirescue.sh /dev/sdb

# Deploy image to STORAGE partition
sudo mount /dev/sdb3 /mnt
sudo dd if=/dev/sda bs=4M | gzip -c > /mnt/images/backup_$(date +%Y%m%d).img.gz
sudo umount /mnt
```

Verification checks:
- GRUB appears (timeout screen or immediate boot for DiskRestore)
- Kernel loads, init mounts MINIRESCUE partition
- Menu appears (interactive for MiniRescue, silent auto-restore for DiskRestore)
- Keyboard works (usbhid + hid-generic loaded)
- Backup creates `.img.gz` in STORAGE/images/
- Restore writes target disk, poweroff/reboot works
- Logs saved to `$STORAGE/logs/boot_*.log` and `dmesg_*.log`

## Handoff Notes for AI Agents

- **Two init trees exist**: Editing `init_template.sh` and running
  `replace_init.sh` updates only the v3 init in `build_initramfs.sh`. The v2
  init embedded in `minirescue.sh` must be edited directly inside that script.
- **Partition layout mismatch**: The top-level `minirescue.sh` uses ext4
  (label=RESCUE) for partition 3. The standalone `MiniRescue/` and
  `DiskRestore/` use exFAT (label=STORAGE). The init scripts handle both.
- **`deploy_all.sh`** has hardcoded `/dev/sde` and `/dev/sdf` — never run on
  a machine where those aren't the target USB drives.
- **Busybox limitations**: No `blkid`, no `mount -L`, no `openvt`, limited
  `dd`. The init and menu scripts work around all of these.
- **Menu search path**: Init scans `rescue/DiskRestore/menu`,
  `rescue/MiniRescue/menu`, `rescue/menu` — in that order. The directory on
  the FAT32 partition is `rescue/`, not `DiskRestore/` or `MiniRescue/`.
