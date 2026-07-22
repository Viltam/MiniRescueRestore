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
    parted -s "$DISK" mkpart primary fat32 2MiB 62MiB
    parted -s "$DISK" set 2 esp on
    parted -s "$DISK" set 2 boot on
    parted -s "$DISK" mkpart primary ext4 62MiB 100%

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
#  MiniRescue v1.4 — Backup/Restore/Clone Menu
#  Simplified backup flow + auto poweroff after 5min idle
##############################################################################

# ── 强制绑定到 /dev/tty1 ──
for t in /dev/tty1 /dev/tty0 /dev/console; do
    [ -c "$t" ] || continue
    exec < "$t" > "$t" 2>&1
    echo -n "" > "$t" 2>/dev/null && break
done 2>/dev/null

if ! tty >/dev/null 2>&1; then
    echo "FATAL: no console device" > /dev/console 2>/dev/null
    exit 1
fi

IMGDIR=/mnt/data/images
LOGDIR=/mnt/data/logs
mkdir -p "$IMGDIR" "$LOGDIR"

LOG_FILE="$LOGDIR/op_$(date +%Y%m%d_%H%M%S).log"
touch "$LOG_FILE"
log() { echo "[$(date +%H:%M:%S)] $*" >> "$LOG_FILE"; echoc "$@"; }
logcmd() { echo "[$(date +%H:%M:%S)] CMD: $*" >> "$LOG_FILE"; "$@" 2>>"$LOG_FILE" >>"$LOG_FILE"; RC=$?; echo "[$(date +%H:%M:%S)] EXIT=$RC" >> "$LOG_FILE"; return $RC; }

R='\033[0;31m'    G='\033[0;32m'    Y='\033[1;33m'
C='\033[0;36m'    B='\033[1;34m'    W='\033[1;37m'
N='\033[0m'       D='\033[2m'       BL='\033[1;30m'

echoc() { command printf '%b\n' "$*"; }

get_base_disk() {
    local dev="$1"
    case "$dev" in
        /dev/nvme*n*p*) echo "$dev" | sed 's/p[0-9]*$//' ;;
        /dev/sd*[0-9])  echo "$dev" | sed 's/[0-9]*$//' ;;
        /dev/vd*[0-9])  echo "$dev" | sed 's/[0-9]*$//' ;;
        /dev/hd*[0-9])  echo "$dev" | sed 's/[0-9]*$//' ;;
        /dev/mmcblk*p*) echo "$dev" | sed 's/p[0-9]*$//' ;;
        *) echo "$dev" ;;
    esac
}

check_dd_progress() {
    dd status=progress if=/dev/zero of=/dev/null count=1 bs=1 2>/dev/null
    return $?
}

show_spinner() {
    local pid="$1" name="$2"
    local spin='-\|/'
    local i=0
    tput civis 2>/dev/null || true
    while kill -0 "$pid" 2>/dev/null; do
        i=$(( (i+1) % 4 ))
        printf "\r  ${G}Processing${N} ${C}$name${N} ... ${spin:$i:1}"
        sleep 1
    done
    printf "\r  ${G}Processing${N} ${C}$name${N} ... ${G}done${N}   \n"
    tput cnorm 2>/dev/null || true
}

get_disk_size() {
    local dev="$1" name
    [ -b "$dev" ] || { echo "0"; return; }
    name=$(basename "$dev")
    if [ -f "/sys/block/$name/size" ]; then
        echo $(($(cat "/sys/block/$name/size") * 512))
    else
        echo "0"
    fi
}

clear_screen() { printf "\033c"; }

header() {
    clear_screen
    echoc ""
    echoc "  ${C}╔══════════════════════════════════════════════════════╗${N}"
    echoc "  ${C}║       ${W}MiniRescue${C}                                    ║${N}"
    echoc "  ${C}║       ${D}v1.4 | Linux Kernel 6.x | RAM Mode${C}            ║${N}"
    echoc "  ${C}╚══════════════════════════════════════════════════════╝${N}"
    echoc ""
}

show_disks() {
    echoc "  ${Y}Available disks:${N}"
    local i=1
    DISK_LIST=/tmp/.disks
    : > "$DISK_LIST"
    for d in /dev/sd? /dev/nvme?n? /dev/hd? /dev/vd? /dev/mmcblk?; do
        [ -b "$d" ] || continue
        name=$(basename "$d")
        echo "$name" | grep -qE "^(loop)" && continue
        if [ -f "/sys/block/$name/size" ]; then
            sectors=$(cat "/sys/block/$name/size")
            bytes=$((sectors * 512))
            if [ "$bytes" -ge 1073741824 ]; then
                hr="$((bytes / 1073741824)).$(((bytes % 1073741824) * 10 / 1073741824))G"
            elif [ "$bytes" -ge 1048576 ]; then
                hr="$((bytes / 1048576)).$(((bytes % 1048576) * 10 / 1048576))M"
            else
                hr="${sectors} sectors"
            fi
        else
            hr="unknown"
        fi
        model=$(cat "/sys/block/$name/device/model" 2>/dev/null | tr -d '\0' | xargs || echo "")
        printf "  ${G}[$i]${N} /dev/$name ${C}$hr${N} $model\n"
        echo "/dev/$name" >> "$DISK_LIST"
        i=$((i+1))
    done
    [ "$i" -eq 1 ] && echoc "  ${R}No disks found!${N}"
    echoc ""
    echoc "  ${Y}Partitions (≥100MB):${N}"
    for d in /dev/sd?[0-9] /dev/nvme?n?p? /dev/hd?[0-9] /dev/vd?[0-9]; do
        [ -b "$d" ] || continue
        name=$(basename "$d")
        [ -f "/sys/block/${name%[0-9]}/${name}/size" ] || continue
        psize=$(cat "/sys/block/${name%[0-9]}/${name}/size")
        pbytes=$((psize * 512))
        [ "$pbytes" -lt 104857600 ] && continue
        if [ "$pbytes" -ge 1073741824 ]; then
            hr="$((pbytes / 1073741824)).$(((pbytes % 1073741824) * 10 / 1073741824))G"
        else
            hr="$((pbytes / 1048576))M"
        fi
        echoc "    ${G}$d${N} $hr"
    done
    echoc ""
}

safe_umount() {
    local dev="$1"
    local failed=0
    for mnt in $(mount | grep "^$dev" | awk '{print $1}'); do
        echoc "  ${Y}Unmounting $mnt...${N}"
        if ! umount "$mnt" 2>/dev/null; then
            echoc "  ${R}Failed to unmount $mnt${N}"
            failed=1
        fi
    done
    if mount | grep -q "^$dev"; then
        echoc "  ${R}Error: $dev is still mounted! Aborting.${N}"
        return 1
    fi
    return 0
}

pick_disk() {
    local prompt="$1" varname="$2"
    while true; do
        show_disks
        printf "  ${C}${prompt}${N}\n"
        printf "  ${C}Enter number${N} [1-9] or device path: "
        read dev
        [ -z "$dev" ] && return 1
        if echo "$dev" | grep -qE '^[0-9]+$'; then
            sel=$(sed -n "${dev}p" /tmp/.disks 2>/dev/null)
            [ -n "$sel" ] && [ -b "$sel" ] && dev="$sel"
        fi
        if [ ! -b "$dev" ]; then
            echoc "  ${R}Error: $dev not found!${N}"
            sleep 1; continue
        fi
        BOOT_DEV=$(mount | grep '/mnt/data ' | head -1 | awk '{print $1}')
        BOOT_DISK=$(get_base_disk "$BOOT_DEV")
        if [ -n "$BOOT_DISK" ] && echo "$dev" | grep -q "^$BOOT_DISK"; then
            echoc "  ${Y}Warning: $dev is the boot USB drive${N}"
            printf "  Continue anyway? [y/N]: "; read c
            [ "$c" = "y" ] || [ "$c" = "Y" ] || continue
        fi
        eval "$varname=\"$dev\""
        return 0
    done
}

pick_img() {
    echoc "  ${Y}Available images:${N}"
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
        echoc "  ${R}No image files found${N}"
        echoc "  Path: $IMGDIR"
        return 1
    fi
    echoc ""
    printf "  Select number: "; read num
    eval "SEL=\$img$num"
    if [ -z "$SEL" ] || [ ! -f "$SEL" ]; then
        echoc "  ${R}Invalid choice${N}"; sleep 1; return 1
    fi
}

get_decompressed_size() {
    local img="$1"
    local sz=0
    case "$img" in
        *.gz)
            sz=$(gunzip -l "$img" 2>/dev/null | tail -1 | awk '{print $2}')
            ;;
        *.zst)
            if command -v zstd >/dev/null 2>&1; then
                sz=$(zstd -l "$img" 2>/dev/null | tail -1 | awk '{print $2}')
            fi
            ;;
        *.xz)
            sz=0
            ;;
        *)
            sz=$(wc -c < "$img")
            ;;
    esac
    echo "$sz" | grep -qE '^[0-9]+$' || sz=0
    echo "$sz"
}

do_restore() {
    header
    echoc "  ${G}[1] Restore Disk from Image${N}"
    echoc "  ${D}Write .img/.img.gz to target disk${N}"
    echoc ""
    pick_img || { echoc "  Press Enter to return..."; read; return; }
    local img="$SEL"
    pick_disk "Select target disk" DST || return

    local decompressed_size
    decompressed_size=$(get_decompressed_size "$img")

    echoc ""
    echoc "  Image: ${G}$(basename "$img")${N} ($(ls -lh "$img" | awk '{print $5}'))"
    echoc "  Target: ${R}$DST${N} ($(get_disk_size "$DST") bytes)"
    if [ "$decompressed_size" -gt 0 ]; then
        echoc "  Decompressed: ${C}$decompressed_size bytes${N}"
    fi
    echoc ""
    printf "  ${R}Confirm restore? Type YES:${N} "
    read confirm
    [ "$confirm" = "YES" ] || { echoc "  Cancelled"; sleep 1; return; }

    if ! safe_umount "$DST"; then
        echoc "  Press Enter to return..."; read; return
    fi

    echoc ""
    echoc "  ${G}[*] Restoring...${N}"
    log "Start restore $img -> $DST"

    local rc=0
    case "$img" in
        *.gz)
            log "Format: gzip"
            if command -v pv >/dev/null 2>&1; then
                (gunzip -c "$img" | pv -s "$decompressed_size" -ptrb > "$DST") &
                local pid=$!
                wait "$pid"; rc=$?
            else
                (gunzip -c "$img" | dd of="$DST" bs=4M conv=fsync) &
                local pid=$!
                show_spinner "$pid" "$(basename "$img")"
                wait "$pid"; rc=$?
            fi
            ;;
        *.zst)
            log "Format: zstd"
            if command -v zstd >/dev/null 2>&1; then
                if command -v pv >/dev/null 2>&1; then
                    (zstd -dc "$img" | pv -s "$decompressed_size" -ptrb > "$DST") &
                    local pid=$!
                    wait "$pid"; rc=$?
                else
                    (zstd -dc "$img" | dd of="$DST" bs=4M conv=fsync) &
                    local pid=$!
                    show_spinner "$pid" "$(basename "$img")"
                    wait "$pid"; rc=$?
                fi
            else
                echoc "  ${R}zstd not available${N}"; sleep 2; return
            fi
            ;;
        *.xz)
            log "Format: xz"
            if command -v xz >/dev/null 2>&1; then
                if command -v pv >/dev/null 2>&1; then
                    (xz -dc "$img" | pv -s "$decompressed_size" -ptrb > "$DST") &
                    local pid=$!
                    wait "$pid"; rc=$?
                else
                    (xz -dc "$img" | dd of="$DST" bs=4M conv=fsync) &
                    local pid=$!
                    show_spinner "$pid" "$(basename "$img")"
                    wait "$pid"; rc=$?
                fi
            else
                echoc "  ${R}xz not available${N}"; sleep 2; return
            fi
            ;;
        *)
            log "Format: raw"
            local imgsize=$(wc -c < "$img" 2>/dev/null || echo 0)
            if command -v pv >/dev/null 2>&1; then
                (pv -s "$imgsize" -ptrb "$img" > "$DST") &
                local pid=$!
                wait "$pid"; rc=$?
            else
                (dd if="$img" of="$DST" bs=4M conv=fsync) &
                local pid=$!
                show_spinner "$pid" "$(basename "$img")"
                wait "$pid"; rc=$?
            fi
            ;;
    esac

    log "Restore done (exit=$rc)"
    sync
    if [ $rc -ne 0 ]; then
        echoc ""
        echoc "  ${R}[FAIL] Restore failed with exit code $rc${N}"
        echoc "  Press Enter to return..."; read; return
    fi
    echoc ""
    echoc "  ${G}[OK] Restore complete!${N}"
    echoc "  Syncing disks..."
    sync; sync
    echoc "  Powering off in 3 seconds..."
    sleep 3
    sync; poweroff -f
}

# ── do_backup: 简化流程 ──
do_backup() {
    header
    echoc "  ${G}[2] Backup Disk to Image${N}"
    echoc "  ${D}Compress entire disk to .img.gz${N}"
    echoc ""
    pick_disk "Select source disk" SRC || return

    local name=$(basename "$SRC")
    local model=$(cat "/sys/block/$name/device/model" 2>/dev/null | tr -d '\0' | xargs)
    local size=$(get_disk_size "$SRC")
    if [ "$size" -ge 1073741824 ]; then
        hr="$((size / 1073741824)).$(((size % 1073741824) * 10 / 1073741824))G"
    elif [ "$size" -ge 1048576 ]; then
        hr="$((size / 1048576))M"
    else
        hr="${size}B"
    fi

    # 自动生成文件名
    local defname=$(echo "$model" | sed 's/[^a-zA-Z0-9._-]/_/g' | sed 's/__*/_/g; s/^_//; s/_$//')
    [ -z "$defname" ] && defname="disk_$(date +%Y%m%d_%H%M)"
    defname="${defname}.img.gz"
    local outpath="$IMGDIR/$defname"

    echoc ""
    echoc "  ${Y}Disk Information:${N}"
    echoc "  Device: ${G}$SRC${N}"
    echoc "  Model:  ${C}$model${N}"
    echoc "  Size:   ${C}$hr${N}"
    echoc ""
    echoc "  Auto-generated filename:"
    echoc "  ${G}$defname${N}"
    echoc ""

    # 只有同名文件存在时才提示覆盖
    if [ -f "$outpath" ]; then
        echoc "  ${Y}Warning: $defname already exists${N}"
        printf "  Overwrite? [y/N]: "; read ow
        [ "$ow" = "y" ] || [ "$ow" = "Y" ] || return
    fi

    echoc ""
    echoc "  ${G}[*] Backing up...${N}"
    log "Start backup $SRC -> $outpath"

    local totalsize=$(get_disk_size "$SRC")
    local rc=0

    if command -v pv >/dev/null 2>&1; then
        (dd if="$SRC" bs=4M 2>/dev/null | pv -s "$totalsize" -ptrb | gzip -1 > "$outpath") &
        local pid=$!
        wait "$pid"; rc=$?
    elif check_dd_progress; then
        (dd if="$SRC" bs=4M status=progress | gzip -1 > "$outpath") &
        local pid=$!
        wait "$pid"; rc=$?
    else
        (dd if="$SRC" bs=4M | gzip -1 > "$outpath") &
        local pid=$!
        show_spinner "$pid" "$(basename "$SRC")"
        wait "$pid"; rc=$?
    fi

    log "Backup done (exit=$rc)"
    sync
    if [ $rc -ne 0 ]; then
        echoc ""
        echoc "  ${R}[FAIL] Backup failed with exit code $rc${N}"
        echoc "  Press Enter to return..."; read; return
    fi
    echoc ""
    echoc "  ${G}[OK] Backup complete!${N}"
    echoc "  File: $outpath"
    echoc "  Size: $(ls -lh "$outpath" | awk '{print $5}')"
    echoc "  Syncing disks..."
    sync; sync
    echoc "  Powering off in 3 seconds..."
    sleep 3
    sync; poweroff -f
}

do_clone() {
    header
    echoc "  ${G}[3] Disk Clone (A -> B)${N}"
    echoc "  ${D}Byte-by-byte disk copy${N}"
    echoc ""
    pick_disk "Select source disk" SRC || return
    pick_disk "Select target disk" DST || return
    [ "$SRC" = "$DST" ] && { echoc "  ${R}Error: source = target${N}"; sleep 2; return; }

    local src_size=$(get_disk_size "$SRC")
    local dst_size=$(get_disk_size "$DST")

    echoc ""
    echoc "  Source: ${G}$SRC${N} ($src_size bytes)"
    echoc "  Target: ${R}$DST${N} ($dst_size bytes)"

    if [ "$dst_size" -lt "$src_size" ]; then
        echoc ""
        echoc "  ${R}WARNING: Target is smaller than source!${N}"
        echoc "  Data beyond ${dst_size} bytes will be truncated."
    fi

    echoc ""
    echoc "  ${R}!!! Will $DST be COMPLETELY OVERWRITTEN !!!${N}"
    printf "  Confirm? Type ${R}YES${N}: "
    read confirm
    [ "$confirm" = "YES" ] || { echoc "  Cancelled"; sleep 1; return; }

    if ! safe_umount "$DST"; then
        echoc "  Press Enter to return..."; read; return
    fi

    echoc ""
    echoc "  ${G}[*] Cloning...${N}"
    log "Start clone $SRC -> $DST"

    local rc=0
    if command -v pv >/dev/null 2>&1; then
        (dd if="$SRC" bs=4M 2>/dev/null | pv -s "$src_size" -ptrb | dd of="$DST" bs=4M conv=fsync) &
        local pid=$!
        wait "$pid"; rc=$?
    elif check_dd_progress; then
        (dd if="$SRC" of="$DST" bs=4M status=progress conv=fsync) &
        local pid=$!
        wait "$pid"; rc=$?
    else
        (dd if="$SRC" of="$DST" bs=4M conv=fsync) &
        local pid=$!
        show_spinner "$pid" "clone"
        wait "$pid"; rc=$?
    fi

    log "Clone done (exit=$rc)"
    sync
    if [ $rc -ne 0 ]; then
        echoc ""
        echoc "  ${R}[FAIL] Clone failed with exit code $rc${N}"
        echoc "  Press Enter to return..."; read; return
    fi
    echoc ""
    echoc "  ${G}[OK] Clone complete!${N}"
    echoc "  Syncing disks..."
    sync; sync
    echoc "  Powering off in 3 seconds..."
    sleep 3
    sync; poweroff -f
}

disk_info() {
    header
    echoc "  ${Y}Disk Information:${N}"
    echoc ""
    echoc "  ${C}NAME         SIZE       MODEL${N}"
    for d in /dev/sd? /dev/nvme?n? /dev/hd? /dev/vd? /dev/mmcblk?; do
        [ -b "$d" ] || continue
        name=$(basename "$d")
        echo "$name" | grep -q "^loop" && continue
        if [ -f "/sys/block/$name/size" ]; then
            sectors=$(cat "/sys/block/$name/size")
            bytes=$((sectors * 512))
            if [ "$bytes" -ge 1073741824 ]; then
                hr="$((bytes / 1073741824)).$(((bytes % 1073741824) * 10 / 1073741824))G"
            elif [ "$bytes" -ge 1048576 ]; then
                hr="$((bytes / 1048576))M"
            else
                hr="${sectors}s"
            fi
        else
            hr="?"
        fi
        model=$(cat "/sys/block/$name/device/model" 2>/dev/null | tr -d '\0' | xargs || echo "")
        echoc "  ${G}$(printf '%-12s' $d)${N} $(printf '%-10s' $hr) $model"
    done
    echoc ""
    echoc "  ${D}--- Press Enter to return ---${N}"
    read
}

# ── 菜单无操作 5 分钟自动关机 ──
IDLE_TIMEOUT=300  # 5 分钟 = 300 秒

while true; do
    header
    echoc "  ${Y}Main Menu:${N}"
    echoc ""
    printf "  ${G}[1]${N} Restore Disk from Image    ${D}Write .img/.img.gz to target disk${N}\n"
    printf "  ${G}[2]${N} Backup Disk to Image       ${D}Compress entire disk to .img.gz${N}\n"
    printf "  ${G}[3]${N} Disk Clone (A -> B)        ${D}Byte-by-byte disk copy${N}\n"
    printf "  ${G}[4]${N} View Disk Info             ${D}Show all disks & partitions${N}\n"
    printf "  ${R}[5]${N} Reboot                     ${D}reboot -f${N}\n"
    printf "  ${R}[6]${N} Power Off                  ${D}poweroff -f${N}\n"
    printf "  ${Y}[0]${N} Shell (Advanced)           ${D}Manual dd / fdisk / parted${N}\n"
    echoc ""
    printf "  ${C}Choice [0-6]:${N} "

    # read -t: 超时自动关机
    if ! read -t "$IDLE_TIMEOUT" choice; then
        echoc ""
        echoc "  ${Y}No operation for 5 minutes. Powering off...${N}"
        sleep 3
        sync; poweroff -f
    fi

    case "$choice" in
        1) do_restore ;;
        2) do_backup ;;
        3) do_clone ;;
        4) disk_info ;;
        5) echoc "  Rebooting..."; sleep 3; sync; reboot -f ;;
        6) echoc "  Powering off..."; sleep 3; sync; poweroff -f ;;
        0) echoc "  Type 'exit' to return"; /bin/sh ;;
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
