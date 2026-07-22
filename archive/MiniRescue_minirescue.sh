#!/bin/bash
set -e

##############################################################################
#  MiniRescue 备份/恢复系统
#  最小 Linux U 盘启动盘 — BIOS/UEFI 双启
#  用法:
#    sudo ./minirescue.sh /dev/sdb     → 构建 U 盘
#    （构建完成后，插目标机 → U 盘启动 → 进入菜单）
##############################################################################

VERSION="v1.0"

# ══════════════════════════════════════════════════════════════════════════
#  构建模式
# ══════════════════════════════════════════════════════════════════════════

if [ -n "$1" ] && [ -b "$1" ]; then
    DISK="$1"
    echo "========================================"
    echo "  MiniRescue ${VERSION} 构建器"
    echo "  目标: $DISK ($(lsblk -dno SIZE,MODEL $DISK 2>/dev/null))"
    echo "========================================"
    read -p "⚠ 将格式化 $DISK，所有数据丢失！确认? [yes/N] " c
    [ "$c" = "yes" ] || exit 0

    echo "[*] 卸载分区..."
    umount ${DISK}* 2>/dev/null || true
    sleep 1

    # ── 分区 ──
    echo "[*] 创建 GPT 分区表..."
    parted -s "$DISK" mklabel gpt
    parted -s "$DISK" mkpart primary 1MiB 2MiB
    parted -s "$DISK" set 1 bios_grub on
    parted -s "$DISK" mkpart primary fat32 2MiB 514MiB
    parted -s "$DISK" set 2 esp on
    parted -s "$DISK" set 2 boot on
    parted -s "$DISK" mkpart primary ext4 514MiB 100%

    echo "[*] 刷新分区表..."
    partprobe "$DISK" 2>/dev/null || true
    sleep 2

    # ── 等待分区设备 ──
    for i in 1 2 3 4 5; do
        [ -b "${DISK}2" ] && [ -b "${DISK}3" ] && break
        echo "  等待分区设备... (${i}s)"
        sleep 1
    done
    if [ ! -b "${DISK}2" ] || [ ! -b "${DISK}3" ]; then
        echo "[!] 分区设备 ${DISK}2 或 ${DISK}3 未出现"
        ls -la /dev/ | grep "$(basename $DISK)"
        exit 1
    fi

    # ── 格式化 ──
    echo "[*] 格式化..."
    mkfs.fat -F32 -n EFI ${DISK}2
    mkfs.ext4 -L RESCUE ${DISK}3

    # ── 挂载 ──
    echo "[*] 挂载..."
    mkdir -p /mnt/rescue_efi /mnt/rescue_data
    mount ${DISK}2 /mnt/rescue_efi
    mount ${DISK}3 /mnt/rescue_data
    mkdir -p /mnt/rescue_data/{images,logs,rescue,boot}

    # ── GRUB ──
    echo "[*] 安装 GRUB (BIOS + UEFI)..."
    grub-install --target=i386-pc --boot-directory=/mnt/rescue_data/boot "$DISK"
    mkdir -p /mnt/rescue_efi/EFI/BOOT

    cat > /mnt/rescue_data/boot/grub/grub.cfg << 'GRUB'
if [ -f /boot/grub/fonts/wqy-16.pf2 ]; then
    loadfont /boot/grub/fonts/wqy-16.pf2
    set locale_dir=$prefix/locale
    set lang=zh_CN
    terminal_output gfxterm
fi
set timeout=3
set default=0
insmod part_gpt
insmod part_msdos
insmod fat
insmod ext2
insmod gzio
insmod linux
insmod echo
menuentry "MiniRescue ${VERSION} - 启动" {
    search --no-floppy --label --set=root RESCUE
    linux /boot/vmlinuz console=tty0 console=ttyS0,115200n8 i8042.reset i8042.nomux quiet
    initrd /boot/initramfs
}
menuentry "MiniRescue ${VERSION} - 调试 Shell" {
    search --no-floppy --label --set=root RESCUE
    linux /boot/vmlinuz console=tty0 console=ttyS0,115200n8 i8042.reset i8042.nomux single
    initrd /boot/initramfs
}
GRUB

    # 生成 GRUB 中文字体
    if command -v grub-mkfont >/dev/null 2>&1; then
        FONT_DIR="/mnt/rescue_data/boot/grub/fonts"
        mkdir -p "$FONT_DIR"
        FONT_SRC=""
        for ttf in /usr/share/fonts/truetype/wqy/wqy-zenhei.ttc \
                   /usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc; do
            [ -f "$ttf" ] && { FONT_SRC="$ttf"; break; }
        done
        if [ -n "$FONT_SRC" ]; then
            grub-mkfont -s 16 -o "$FONT_DIR/wqy-16.pf2" "$FONT_SRC" 2>/dev/null
            echo "  GRUB 中文字体已生成"
        else
            echo "  [warn] 未找到中文字体，GRUB 菜单显示英文"
        fi
    fi

    MODULES="part_gpt part_msdos fat ext2 linux echo normal gzio test sleep multiboot2"
    FONT_EXTRA=""
    if [ -f /mnt/rescue_data/boot/grub/fonts/wqy-16.pf2 ]; then
        MODULES="$MODULES font gfxterm"
        FONT_EXTRA="boot/grub/fonts/wqy-16.pf2=/mnt/rescue_data/boot/grub/fonts/wqy-16.pf2"
    fi
    grub-mkstandalone \
        --format=x86_64-efi \
        --output=/mnt/rescue_efi/EFI/BOOT/BOOTX64.EFI \
        --locales="" --fonts="" \
        --modules="$MODULES" \
        "boot/grub/grub.cfg=/mnt/rescue_data/boot/grub/grub.cfg" $FONT_EXTRA

    # ── 内核 (优先使用 5.15) ──
    echo "[*] 复制内核..."
    if [ -f /boot/vmlinuz-5.15.0-139-generic ]; then
        KVER="5.15.0-139-generic"
        cp /boot/vmlinuz-5.15.0-139-generic /mnt/rescue_data/boot/vmlinuz
    elif [ -f /boot/vmlinuz-$(uname -r) ]; then
        KVER=$(uname -r)
        cp /boot/vmlinuz-$(uname -r) /mnt/rescue_data/boot/vmlinuz
    elif [ -f /boot/vmlinuz ]; then
        KVER=$(basename $(readlink /boot/vmlinuz) | sed 's/vmlinuz-//')
        cp /boot/vmlinuz /mnt/rescue_data/boot/vmlinuz
    else
        echo "[!] 找不到内核"; umount /mnt/rescue_efi /mnt/rescue_data 2>/dev/null; exit 1
    fi
    MODDIR="/lib/modules/$KVER"

    # ── 构建 initramfs ──
    echo "[*] 构建 initramfs..."
    INITDIR=$(mktemp -d)

    # ----- init -----
    cat > "$INITDIR/init" << 'INIT'
#!/bin/sh
# MiniRescue init v2

mkdir -p /proc /sys /dev /tmp /mnt/data

mount -t proc  none /proc  2>/dev/null || echo "  [warn] proc"
mount -t sysfs none /sys   2>/dev/null || echo "  [warn] sysfs"
mount -t devtmpfs none /dev 2>/dev/null || mount -t tmpfs none /dev 2>/dev/null || echo "  [warn] dev"
mount -t tmpfs -o size=512M tmpfs /tmp 2>/dev/null || echo "  [warn] tmp"

# ── 启动日志（输出到文件 + 控制台） ──
BOOTLOG=/tmp/boot.log
: > "$BOOTLOG"
mknod /tmp/bootpipe p 2>/dev/null
cat /tmp/bootpipe | tee -a "$BOOTLOG" &
exec > /tmp/bootpipe 2>&1

[ -e /dev/null ]    || mknod -m 644 /dev/null c 1 3   2>/dev/null || true
[ -e /dev/console ] || mknod -m 600 /dev/console c 5 1 2>/dev/null || true
[ -e /dev/tty ]     || mknod -m 666 /dev/tty c 5 0     2>/dev/null || true
[ -e /dev/tty0 ]    || mknod -m 666 /dev/tty0 c 4 0    2>/dev/null || true
[ -e /dev/random ]  || mknod -m 666 /dev/random c 1 8  2>/dev/null || true
[ -e /dev/urandom ] || mknod -m 666 /dev/urandom c 1 9 2>/dev/null || true

export PATH=/bin:/sbin
KMOD=/lib/modules/KERNEL_VER

# ═══════════════════════════════════════════════════════════
#  硬件驱动初始化
# ═══════════════════════════════════════════════════════════
echo "[*] 加载硬件驱动..."

# ── 通用存储（AHCI/SATA、NVMe） ──
modprobe nvme        2>/dev/null && echo "  NVMe OK"         || echo "  NVMe 内置"
modprobe ahci        2>/dev/null || true
modprobe libahci     2>/dev/null || true
modprobe sd_mod      2>/dev/null || true

# ── USB 主机控制器 — xhci-pci（模块，USB 3.0 必要） ──
modprobe xhci-pci 2>/dev/null && echo "  xhci-pci OK" || { echo "  xhci-pci 不可用，尝试 insmod"; XP=$(find /lib/modules/KERNEL_VER/kernel/drivers/usb/host -name "xhci-pci.ko" 2>/dev/null | head -1); [ -n "$XP" ] && insmod "$XP" 2>/dev/null && echo "  insmod xhci-pci OK" || echo "  xhci-pci 内置"; }
modprobe xhci-pci-renesas 2>/dev/null || true
modprobe xhci-plat-hcd 2>/dev/null || true

# ── USB 主机控制器（通用：USB 2.0/1.x） ──
for m in xhci_hcd ehci_hcd uhci_hcd ohci_hcd; do
    modprobe "$m" 2>/dev/null && echo "  $m OK" || echo "  $m 内置"
done

# ── 通用存储（虚拟化 + USB 附加 SCSI） ──
modprobe vmw_pvscsi   2>/dev/null && echo "    vmw_pvscsi OK"   || true
modprobe virtio_scsi  2>/dev/null && echo "    virtio_scsi OK"  || true
modprobe virtio_blk   2>/dev/null && echo "    virtio_blk OK"   || true
modprobe uas          2>/dev/null && echo "    uas OK"          || true
modprobe usb_storage  2>/dev/null || true

# ── HID 键盘鼠标 ──
modprobe hid            2>/dev/null && echo "    hid OK"     || { echo "    hid 不可用，尝试 insmod"; HDIR="$KMOD/kernel/drivers/hid"; insmod "$HDIR/hid.ko" 2>/dev/null && echo "    insmod hid OK" || echo "    hid 不可用"; }
modprobe hid-generic    2>/dev/null && echo "    hid-generic OK"  || { echo "    hid-generic 不可用，尝试 insmod"; HDIR="$KMOD/kernel/drivers/hid"; insmod "$HDIR/hid-generic.ko" 2>/dev/null && echo "    insmod hidgen OK" || echo "    hid-generic 不可用"; }
modprobe usbhid         2>/dev/null && echo "    usbhid OK"  || { echo "    usbhid 不可用，尝试 insmod"; HDIR="$KMOD/kernel/drivers/hid"; insmod "$HDIR/usbhid/usbhid.ko" 2>/dev/null && echo "    insmod usbhid OK" || echo "    usbhid 不可用"; }

# ── 输入设备（PS/2 键盘 + evdev 事件层） ──
modprobe i8042    2>/dev/null && echo "    i8042 OK"   || echo "    i8042 内置"
modprobe serio    2>/dev/null && echo "    serio OK"   || true
modprobe atkbd    2>/dev/null && echo "    atkbd OK"   || echo "    atkbd 内置"
modprobe evdev    2>/dev/null && echo "    evdev OK"   || true

# ── 通用文件系统 ──
for m in ext4 vfat exfat nls_utf8 nls_cp437 nls_cp936 nls_iso8859-1; do
    modprobe "$m" 2>/dev/null || true
done

echo "  [USB] 等待 USB 设备枚举..."
sleep 6

echo "  [SCSI] 扫描存储设备..."
for shost in /sys/class/scsi_host/host*/scan; do
    echo "- - -" > "$shost" 2>/dev/null || true
done
sleep 2

echo "  [/proc/bus/input/devices]"
cat /proc/bus/input/devices 2>/dev/null | head -40
if cat /proc/bus/input/devices 2>/dev/null | grep -qiE "keyboard|at.*kbd|ps/2.*kbd"; then
    echo "  ✅ 键盘已识别!"
else
    echo "  ⚠️ 键盘设备未出现，USB/PS2 设备列表:"
    for d in /sys/bus/usb/devices/*; do
        [ -d "$d" ] || continue
        echo "  USB:$(basename $d): $(cat $d/product 2>/dev/null || echo 'unknown')"
    done 2>/dev/null
    for d in /sys/bus/serio/devices/*/description; do
        [ -f "$d" ] && echo "  PS2: $(cat $d 2>/dev/null)" || true
    done 2>/dev/null
fi

sleep 1

echo "[*] 挂载 MINIRESCUE (FAT32) 分区..."
mkdir -p /mnt/data
mounted=0
DATA_DEV=""
sleep 2

echo "  扫描 FAT32 分区..."
for dev in $(cat /proc/partitions 2>/dev/null | awk 'NR>2 && $3 >= 100000 && $4 !~ /loop/ {print "/dev/"$4}'); do
    [ -b "$dev" ] || continue
    mount -t vfat "$dev" /mnt/data 2>/dev/null || continue
    if [ -f /mnt/data/rescue/menu ]; then
        echo "  ✓ MINIRESCUE (FAT32): $dev"
        DATA_DEV="$dev"
        mounted=1
        break
    fi
    umount /mnt/data 2>/dev/null || true
done

# 若 FAT32 未找到，回退自动探测
if [ "$mounted" -eq 0 ]; then
    echo "  FAT32 未找到，自动探测..."
    for dev in $(cat /proc/partitions 2>/dev/null | awk 'NR>2 && $3 >= 100000 && $4 !~ /loop/ {print "/dev/"$4}'); do
        [ -b "$dev" ] || continue
        mount "$dev" /mnt/data 2>/dev/null || continue
        if [ -f /mnt/data/rescue/menu ]; then
            echo "  ✓ 数据分区 (自动): $dev"
            DATA_DEV="$dev"
            mounted=1
            break
        fi
        umount /mnt/data 2>/dev/null || true
    done
fi

export PATH=/bin:/sbin:/mnt/data/rescue
export HOME=/root
export TERM=linux

# ── 挂载 STORAGE（ext4 → /mnt/data/images，从 DATA_DEV 同盘查找） ──
if [ "$mounted" -eq 1 ] && [ -n "$DATA_DEV" ]; then
    mkdir -p /mnt/data/images
    DISK_NAME=$(echo "$DATA_DEV" | sed 's/[0-9]*$//')
    echo "  查找 STORAGE 分区 (同盘: ${DISK_NAME}*[0-9])..."
    for dev in $(ls ${DISK_NAME}*[0-9] 2>/dev/null); do
        [ -b "$dev" ] || continue
        [ "$dev" = "$DATA_DEV" ] && continue
        mount -t ext4 "$dev" /mnt/data/images 2>/dev/null || mount "$dev" /mnt/data/images 2>/dev/null || continue
        echo "  ✓ STORAGE (ext4): $dev → /mnt/data/images"
        break
    done
fi

# ── 保存启动日志到数据分区 ──
if [ "$mounted" -eq 1 ]; then
    LOGDIR=/mnt/data/logs
    mkdir -p "$LOGDIR"
    kill %1 2>/dev/null || true
    sleep 1
    sync
    if [ -f "$BOOTLOG" ]; then
        cp "$BOOTLOG" "$LOGDIR/boot_$(date +%Y%m%d_%H%M).log" 2>/dev/null
    fi
    dmesg > "$LOGDIR/dmesg_$(date +%Y%m%d_%H%M).log" 2>/dev/null
    echo "  Boot logs saved to $LOGDIR"
fi

# 获取可用的控制台设备
CONSOLE=""
for c in tty0 tty1 console; do
    [ -c "/dev/$c" ] && { CONSOLE="/dev/$c"; break; }
done

# 将 stdin/stdout/stderr 连接到控制台
if [ -n "$CONSOLE" ]; then
    exec < "$CONSOLE" > "$CONSOLE" 2>&1
fi

# 运行菜单（优先数据分区，其次内置）
if [ "$mounted" -eq 1 ] && [ -f /mnt/data/rescue/menu ]; then
    echo "[*] 启动菜单..."
    exec /bin/sh /mnt/data/rescue/menu
fi
if [ -f /rescue/menu ]; then
    echo "[*] 启动内置菜单..."
    exec /bin/sh /rescue/menu
fi

# 都失败 — 进入交互式 shell
echo "[!] 菜单不可用，进入 Shell"
exec /bin/sh
INIT
    sed -i "s|KERNEL_VER|$KVER|g" "$INITDIR/init"
    chmod +x "$INITDIR/init"

    # ----- busybox -----
    mkdir -p "$INITDIR/bin"
    if [ -f /bin/busybox ]; then
        cp /bin/busybox "$INITDIR/bin/"
        for cmd in sh echo cat ls mkdir mount umount modprobe insmod lsmod rmmod \
                   sleep dd gzip gunzip stat lsblk grep awk sed basename dirname \
                   cut tr printf sync reboot poweroff read clear blockdev \
                   cttyhack find; do
            ln -sf busybox "$INITDIR/bin/$cmd" 2>/dev/null || true
        done
    else
        echo "[!] 未找到 busybox，尝试复制系统工具..."
        for cmd in sh dd gzip sleep mount umount reboot poweroff ls cat mkdir; do
            command -v "$cmd" >/dev/null 2>&1 && \
                cp "$(command -v "$cmd")" "$INITDIR/bin/" 2>/dev/null || true
        done
    fi

    # ----- 内核模块 -----
    if [ -d "$MODDIR" ]; then
        mkdir -p "$INITDIR/$MODDIR"
        cp "$MODDIR/modules.dep" "$MODDIR/modules.dep.bin" "$INITDIR/$MODDIR/" 2>/dev/null || true
        # USB 主机控制器
        find "$MODDIR/kernel/drivers/usb/host" -name "xhci-pci.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/usb/host" -name "xhci-pci-renesas.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/usb/host" -name "xhci-plat-hcd.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        # 通用存储
        find "$MODDIR/kernel/drivers/scsi" -name "vmw_pvscsi.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/scsi" -name "virtio_scsi.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/block" -name "virtio_blk.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/usb/storage" -name "uas.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        # HID 键盘鼠标
        for m in hid.ko hid-generic.ko; do
            find "$MODDIR/kernel/drivers/hid" -maxdepth 1 -name "$m" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        done
        find "$MODDIR/kernel/drivers/hid/usbhid" -name "*.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        # 输入
        find "$MODDIR/kernel/drivers/input" -name "joydev.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/input" -name "evdev.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        # 通用文件系统
        for fsd in exfat ntfs3 hfsplus isofs; do
            find "$MODDIR/kernel/fs/$fsd" -name "*.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        done
        # 通用网卡
        find "$MODDIR/kernel/drivers/net/ethernet/intel/e1000" -name "*.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/net/ethernet/intel/e1000e" -name "*.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/net/ethernet/realtek" -name "r8169.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/net/ethernet/broadcom" -name "tg3.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        find "$MODDIR/kernel/drivers/net" -name "virtio_net.ko" -exec cp --parents {} "$INITDIR" \; 2>/dev/null || true
        echo "  内核模块已复制 ($KVER)"
    fi

    # ----- 菜单脚本 (同时写入数据分区 + initramfs fallback) -----
    echo "[*] 写入菜单脚本..."

    cat > /mnt/rescue_data/rescue/menu << 'MENU'
#!/bin/sh

##############################################################################
#  MiniRescue ${VERSION} — Backup/Restore Menu
##############################################################################

IMGDIR=/mnt/data/images
LOGDIR=/mnt/data/logs
mkdir -p "$IMGDIR" "$LOGDIR"

# ANSI colors
R='\033[0;31m'    G='\033[0;32m'    Y='\033[1;33m'
C='\033[0;36m'    B='\033[1;34m'    W='\033[1;37m'
N='\033[0m'       D='\033[2m'       BL='\033[1;30m'

# echo wrapper: interpret ANSI escapes
echo() { command printf '%b\n' "$*"; }

clear_screen() { printf "\033c"; }

header() {
    clear_screen
    echo ""
    echo "  ${C}╔══════════════════════════════════════════════════════╗${N}"
    echo "  ${C}║       ${W}MiniRescue Backup/Restore${C}                    ║${N}"
    echo "  ${C}║       ${D}v1.0 | Linux Kernel 6.x | RAM Mode${C}            ║${N}"
    echo "  ${C}╚══════════════════════════════════════════════════════╝${N}"
    echo ""
}

show_disks() {
    echo "  ${Y}Available disks:${N}"
    lsblk -d -o NAME,SIZE,MODEL,TYPE 2>/dev/null | grep disk | \
        awk '{printf "    %s%-8s%s  %-8s  %s\n", "'$G'",$1,"'$N'",$2,$3}'
    echo ""
    echo "  ${Y}Partitions:${N}"
    lsblk -o NAME,SIZE,FSTYPE,LABEL 2>/dev/null | grep -v loop | \
        awk '{printf "    %s%-12s%s  %-8s  %-10s  %s\n", "'$G'",$1,"'$N'",$2,$3,$4}'
    echo ""
}

pick_disk() {
    local prompt="$1" varname="$2"
    while true; do
        show_disks
        printf "  ${C}${prompt}${N} [例如: ${B}/dev/nvme0n1${N}]: "
        read dev
        [ -z "$dev" ] && return 1
        if [ ! -b "$dev" ]; then
            echo "  ${R}Error: $dev not found!${N}"
            sleep 1; continue
        fi
        # 从挂载点反推启动盘（不硬编码 sdb）
        BOOT_DEV=$(mount | grep '/mnt/data ' | head -1 | awk '{print $1}')
        BOOT_DISK=$(echo "$BOOT_DEV" | sed 's/[0-9]*$//')
        if [ -n "$BOOT_DISK" ] && echo "$dev" | grep -q "^$BOOT_DISK"; then
            echo "  ${Y}Warning: $dev is the boot USB drive${N}"
            printf "  继续使用此设备? [y/N]: "; read c
            [ "$c" = "y" ] || [ "$c" = "Y" ] || continue
        fi
        eval "$varname=\"$dev\""
        return 0
    done
}

pick_img() {
    echo "  ${Y}Available images:${N}"
    local i=1; local found=0
    for f in "$IMGDIR"/*.img "$IMGDIR"/*.img.gz "$IMGDIR"/*.img.zst "$IMGDIR"/*.img.xz; do
        [ -f "$f" ] || continue
        found=1
        local size=$(ls -lh "$f" | awk '{print $5}')
        printf "  ${G}[%d]${N} %-40s ${D}(%s)${N}\n" $i "$(basename "$f")" "$size"
        eval "img$i=\"$f\""
        i=$((i+1))
    done
    if [ "$found" -eq 0 ]; then
        echo "  ${R}No image files found${N}"
        echo "  路径: $IMGDIR"
        return 1
    fi
    echo ""
    printf "  Select number: "; read num
    eval "SEL=\$img$num"
    if [ -z "$SEL" ] || [ ! -f "$SEL" ]; then
        echo "  ${R}Invalid choice${N}"; sleep 1; return 1
    fi
}

do_restore() {
    header
    echo "  ${G}[1] Restore Disk from Image${N}"
    echo "  ${D}Write .img/.img.gz to target disk${N}"
    echo ""
    pick_img || { echo "  Press Enter to return..."; read; return; }
    local img="$SEL"
    pick_disk "Select target disk" DST || return

    echo ""
    echo "  镜像: ${G}$(basename "$img")${N} ($(ls -lh "$img" | awk '{print $5}'))"
    echo "  目标: ${R}$DST${N} ($(lsblk -dno SIZE $DST 2>/dev/null))"
    echo ""
    echo "  ${R}!!! WARNING: ALL data on $DST will be OVERWRITTEN !!!${N}"
    echo "  ${R}!!! This operation is IRREVERSIBLE !!!${N}"
    echo ""
    printf "  确认恢复? 请输入 ${R}YES${N}: "
    read confirm
    [ "$confirm" = "YES" ] || { echo "  已取消"; sleep 1; return; }

    umount ${DST}* 2>/dev/null || true
    echo ""
    echo "  ${G}[*] 开始恢复...${N}"

    # 分压缩格式处理
    case "$img" in
        *.gz)   gzip -dc "$img" | dd of="$DST" bs=4M status=progress conv=fsync ;;
        *.zst)  zstd -dc "$img" | dd of="$DST" bs=4M status=progress conv=fsync ;;
        *.xz)   xz -dc "$img"  | dd of="$DST" bs=4M status=progress conv=fsync ;;
        *)      dd if="$img" of="$DST" bs=4M status=progress conv=fsync ;;
    esac
    sync
    echo ""
    echo "  ${G}[✓] 恢复完成!${N}"
    echo ""
    printf "  是否重启系统? [y/N]: "
    read rb
    if [ "$rb" = "y" ] || [ "$rb" = "Y" ]; then
        echo "  系统将在 5 秒后重启..."; sleep 5; reboot -f
    fi
    echo "  按 Enter 返回菜单..."; read
}

do_backup() {
    header
    echo "  ${G}[2] 备份磁盘到镜像${N}"
    echo "  ${D}将整个磁盘压缩为 .img.gz 文件${N}"
    echo ""
    pick_disk "选择要备份的源磁盘" SRC || return

    local defname="backup_$(date +%Y%m%d_%H%M).img.gz"
    printf "  输入镜像文件名 [${G}$defname${N}]: "
    read imgname
    [ -z "$imgname" ] && imgname="$defname"
    case "$imgname" in *.gz|*.zst|*.xz) ;; *) imgname="${imgname}.gz" ;; esac
    local outpath="$IMGDIR/$imgname"

    echo ""
    echo "  源磁盘: ${G}$SRC${N} ($(lsblk -dno SIZE $SRC 2>/dev/null))"
    echo "  输出:   ${G}$outpath${N}"
    echo ""
    printf "  确认开始备份? [y/N]: "
    read confirm
    [ "$confirm" = "y" ] || [ "$confirm" = "Y" ] || return

    echo ""
    echo "  ${G}[*] 开始备份...${N}"
    dd if="$SRC" bs=4M status=progress | gzip -c > "$outpath"
    sync
    echo ""
    echo "  ${G}[✓] 备份完成!${N}"
    echo "  文件: $outpath"
    echo "  大小: $(ls -lh "$outpath" | awk '{print $5}')"
    echo ""
    printf "  是否重启系统? [y/N]: "
    read rb
    if [ "$rb" = "y" ] || [ "$rb" = "Y" ]; then
        echo "  系统将在 5 秒后重启..."; sleep 5; reboot -f
    fi
    echo "  按 Enter 返回菜单..."; read
}

do_clone() {
    header
    echo "  ${G}[3] 磁盘对拷 (A → B)${N}"
    echo "  ${D}两块磁盘直接逐字节克隆${N}"
    echo ""
    pick_disk "选择源磁盘" SRC || return
    pick_disk "选择目标磁盘" DST || return
    [ "$SRC" = "$DST" ] && { echo "  ${R}错误: 源和目标不能相同${N}"; sleep 2; return; }

    echo ""
    echo "  源: ${G}$SRC${N} ($(lsblk -dno SIZE $SRC 2>/dev/null))"
    echo "  目标: ${R}$DST${N} ($(lsblk -dno SIZE $DST 2>/dev/null))"
    echo ""
    echo "  ${R}!!! 将完全覆盖 $DST !!!${N}"
    printf "  确认? 请输入 ${R}YES${N}: "
    read confirm
    [ "$confirm" = "YES" ] || { echo "  已取消"; sleep 1; return; }

    umount ${DST}* 2>/dev/null || true
    echo ""
    echo "  ${G}[*] 开始对拷...${N}"
    dd if="$SRC" of="$DST" bs=4M status=progress conv=fsync
    sync
    echo ""
    echo "  ${G}[✓] 对拷完成!${N}"
    echo "  按 Enter 返回菜单..."; read
}

disk_info() {
    header
    echo "  ${Y}完整磁盘信息:${N}"
    echo ""
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL,UUID 2>/dev/null | \
        awk 'NR==1{printf "  %s%s%s\n", "'$C'",$0,"'$N'"} NR>1{printf "  %s\n", $0}'
    echo ""
    echo "  ${D}--- 按 Enter 返回菜单 ---${N}"
    read
}

# ── 主循环 ──
while true; do
    header
    echo "  ${Y}Main Menu:${N}"
    echo ""
    printf "  ${G}[1]${N} Restore Disk from Image    ${D}Write .img/.img.gz to target disk${N}\n"
    printf "  ${G}[2]${N} Backup Disk to Image       ${D}Compress entire disk to .img.gz${N}\n"
    printf "  ${G}[3]${N} Disk Clone (A -> B)        ${D}Byte-by-byte disk copy${N}\n"
    printf "  ${G}[4]${N} View Disk Info             ${D}Show all disks & partitions${N}\n"
    printf "  ${R}[5]${N} Reboot                     ${D}reboot -f${N}\n"
    printf "  ${R}[6]${N} Power Off                  ${D}poweroff -f${N}\n"
    printf "  ${Y}[0]${N} Shell (Advanced)           ${D}Manual dd / fdisk / parted${N}\n"
    echo ""
    printf "  ${C}Choice [0-6]:${N} "
    read choice
    case "$choice" in
        1) do_restore ;;
        2) do_backup ;;
        3) do_clone ;;
        4) disk_info ;;
        5) echo "  重启中..."; sleep 3; reboot -f ;;
        6) echo "  关机中..."; sleep 3; poweroff -f ;;
        0) echo "  输入 exit 返回菜单"; /bin/sh ;;
        *) ;;
    esac
done
MENU
    chmod +x /mnt/rescue_data/rescue/menu

    # 部署菜单到 FAT32 分区（init 扫描用，确保 /mnt/data = sdX2）
    mkdir -p /mnt/rescue_efi/rescue/MiniRescue
    cp /mnt/rescue_data/rescue/menu /mnt/rescue_efi/rescue/menu
    cp /mnt/rescue_data/rescue/menu /mnt/rescue_efi/rescue/MiniRescue/menu
    chmod +x /mnt/rescue_efi/rescue/menu
    chmod +x /mnt/rescue_efi/rescue/MiniRescue/menu
    echo "  菜单已部署到 FAT32 分区 (sdX2)"

    # fallback 到 initramfs
    mkdir -p "$INITDIR/rescue"
    cp /mnt/rescue_data/rescue/menu "$INITDIR/rescue/menu"
    chmod +x "$INITDIR/rescue/menu"

    # ── 打包 initramfs ──
    cd "$INITDIR"
    find . | cpio -o -H newc | gzip -9 > /mnt/rescue_data/boot/initramfs
    cd -
    rm -rf "$INITDIR"

    # ── 卸载 ──
    umount /mnt/rescue_efi /mnt/rescue_data

    echo ""
    echo "========================================"
    echo "  MiniRescue ${VERSION} U 盘构建完成!"
    echo "========================================"
    echo ""
    lsblk "$DISK"
    echo ""
    echo "使用: 插入目标机器 → 开机选 U 盘启动"
    echo ""
    echo "放入系统镜像:"
    echo "  sudo mount ${DISK}3 /mnt"
    echo "  sudo dd if=/dev/nvme0n1 bs=4M | gzip -c > /mnt/images/system.img.gz"
    echo "  sudo umount /mnt"
    exit 0
fi

# ══════════════════════════════════════════════════════════════════════════
#  无参数模式: 显示帮助
# ══════════════════════════════════════════════════════════════════════════

echo "MiniRescue ${VERSION} — 最小 Linux U 盘备份/恢复方案"
echo ""
echo "用法:"
echo "  sudo $0 /dev/sdb   构建启动 U 盘"
echo "  sudo $0 /dev/sda   构建到其他设备"
echo ""
echo "支持: BIOS/UEFI 双启动 | NVMe / SATA / USB"
echo "      GPT / MBR 兼容 | 镜像备份/恢复/对拷"
