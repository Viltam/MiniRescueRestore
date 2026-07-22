#!/bin/sh
# DiskRestore init — 自动恢复专用
# 与 MiniRescue 共享 v3 挂载逻辑，菜单路径为 DiskRestore/menu

mkdir -p /proc /sys /dev /tmp /mnt/data

mount -t proc  none /proc  2>/dev/null || true
mount -t sysfs none /sys   2>/dev/null || true
mount -t devtmpfs none /dev 2>/dev/null || mount -t tmpfs none /dev 2>/dev/null || true
mount -t tmpfs -o size=512M tmpfs /tmp 2>/dev/null || true

[ -e /dev/null ]    || mknod -m 644 /dev/null c 1 3   2>/dev/null || true
[ -e /dev/console ] || mknod -m 600 /dev/console c 5 1 2>/dev/null || true
[ -e /dev/tty ]     || mknod -m 666 /dev/tty c 5 0     2>/dev/null || true
[ -e /dev/tty0 ]    || mknod -m 666 /dev/tty0 c 4 0    2>/dev/null || true
[ -e /dev/random ]  || mknod -m 666 /dev/random c 1 8  2>/dev/null || true
[ -e /dev/urandom ] || mknod -m 666 /dev/urandom c 1 9 2>/dev/null || true

export PATH=/bin:/sbin

# ── 启动日志 ──
BOOTLOG=/tmp/boot.log
: > "$BOOTLOG"
mknod /tmp/bootpipe p 2>/dev/null
cat /tmp/bootpipe | tee -a "$BOOTLOG" &
TEE_PID=$!
exec > /tmp/bootpipe 2>&1

echo "[*] DiskRestore init starting..."
KMOD=/lib/modules/KERNEL_VER

# ═══════════════════════════════════════════════════════════
#  硬件驱动初始化
# ═══════════════════════════════════════════════════════════
echo "[*] Loading drivers..."

# ── 通用存储（AHCI/SATA、NVMe） ──
modprobe nvme       2>/dev/null || true
modprobe ahci       2>/dev/null || true
modprobe libahci    2>/dev/null || true
modprobe sd_mod     2>/dev/null || true

# ── USB 主机控制器 — xhci-pci（模块，USB 3.0 必要） ──
modprobe xhci-pci          2>/dev/null || true
modprobe xhci-pci-renesas  2>/dev/null || true
modprobe xhci-plat-hcd     2>/dev/null || true

# ── USB 主机控制器（通用：USB 2.0/1.x） ──
for m in xhci_hcd ehci_hcd uhci_hcd ohci_hcd; do
    modprobe "$m" 2>/dev/null || true
done

# ── 通用存储（虚拟化 + USB 附加 SCSI） ──
modprobe vmw_pvscsi    2>/dev/null || true
modprobe virtio_scsi   2>/dev/null || true
modprobe virtio_blk    2>/dev/null || true
modprobe uas           2>/dev/null || true
modprobe usb_storage   2>/dev/null || true

# ── HID 键盘鼠标 ──
modprobe hid           2>/dev/null || true
modprobe hid-generic   2>/dev/null || true
modprobe usbhid        2>/dev/null || true

# ── 输入设备（PS/2 键盘 + evdev 事件层） ──
modprobe i8042         2>/dev/null || true
modprobe serio         2>/dev/null || true
modprobe atkbd         2>/dev/null || true
modprobe evdev         2>/dev/null || true

# ── 通用文件系统 ──
for m in ext4 vfat exfat nls_utf8 nls_cp437 nls_cp936 nls_iso8859-1; do
    modprobe "$m" 2>/dev/null || true
done

echo "[*] Waiting for devices (5s)..."
sleep 5

# ── SCSI 重新扫描 ──
echo "[*] Scanning SCSI bus..."
for shost in /sys/class/scsi_host/host*/scan; do
    echo "- - -" > "$shost" 2>/dev/null || true
done
sleep 2

echo "[*] Block devices:"
cat /proc/partitions 2>/dev/null

echo "[*] Input devices:"
cat /proc/bus/input/devices 2>/dev/null | grep -E "Name|Handlers" | head -20

# ── 挂载 MINIRESCUE 分区（FAT32 → /mnt/data） ──
echo "[*] Mounting MINIRESCUE partition (FAT32)..."
mkdir -p /mnt/data
mounted=0
DATA_DEV=""

# 优先用 vfat 类型挂载，确保 /mnt/data = sdX2
for dev in $(ls /dev/sd*[0-9] /dev/nvme*n*p* 2>/dev/null); do
    [ -b "$dev" ] || continue
    mount -t vfat "$dev" /mnt/data 2>/dev/null || continue
    if [ -f /mnt/data/rescue/DiskRestore/menu ] || [ -f /mnt/data/rescue/menu ]; then
        echo "  [OK] MINIRESCUE (FAT32): $dev"
        DATA_DEV="$dev"
        mounted=1
        break
    fi
    umount /mnt/data 2>/dev/null || true
done

# 回退自动探测
if [ "$mounted" -eq 0 ]; then
    echo "[*] FAT32 not found, trying auto-detect..."
    for dev in $(ls /dev/sd*[0-9] /dev/nvme*n*p* 2>/dev/null); do
        [ -b "$dev" ] || continue
        mount "$dev" /mnt/data 2>/dev/null || continue
        if [ -f /mnt/data/rescue/DiskRestore/menu ] || [ -f /mnt/data/rescue/menu ]; then
            echo "  [OK] Data partition (auto): $dev"
            DATA_DEV="$dev"
            mounted=1
            break
        fi
        umount /mnt/data 2>/dev/null || true
    done
fi

# ── 挂载 STORAGE（ext4 → /mnt/data/images） ──
if [ "$mounted" -eq 1 ] && [ -n "$DATA_DEV" ]; then
    mkdir -p /mnt/data/images
    DISK_NAME=$(echo "$DATA_DEV" | sed 's/[0-9]*$//')
    for dev in $(ls ${DISK_NAME}*[0-9] 2>/dev/null); do
        [ -b "$dev" ] || continue
        [ "$dev" = "$DATA_DEV" ] && continue
        mount -t ext4 "$dev" /mnt/data/images 2>/dev/null || mount "$dev" /mnt/data/images 2>/dev/null || continue
        echo "  STORAGE (ext4) mounted: $dev → /mnt/data/images"
        break
    done
fi

export PATH=/bin:/sbin:/mnt/data/rescue

export HOME=/root
export TERM=linux

# ── 查找可用控制台 ──
find_console() {
    for d in /dev/tty1 /dev/tty0 /dev/console; do
        [ -c "$d" ] || continue
        echo "$d"
        return 0
    done
    echo "/dev/console"
}

CONSOLE=$(find_console)

# ── 保存日志 ──
if [ "$mounted" -eq 1 ]; then
    LOGDIR=/mnt/data/logs
    mkdir -p "$LOGDIR"
    [ -n "$TEE_PID" ] && kill "$TEE_PID" 2>/dev/null || true
    exec > "$CONSOLE" 2>&1 < "$CONSOLE"
    sleep 1
    sync
    [ -f "$BOOTLOG" ] && cp "$BOOTLOG" "$LOGDIR/boot_$(date +%Y%m%d_%H%M%S).log" 2>/dev/null || true
    command -v dmesg >/dev/null 2>&1 && dmesg > "$LOGDIR/dmesg_$(date +%Y%m%d_%H%M%S).log" 2>/dev/null || true
    echo "  Logs saved to $LOGDIR"
else
    exec > "$CONSOLE" 2>&1 < "$CONSOLE"
fi

# ── 启动 DiskRestore 菜单（自动恢复） ──
launch_on_tty() {
    local script="$1"
    if [ -f "$script" ]; then
        echo "[*] Starting $(basename $script)..."
        exec /bin/sh "$script"
    fi
}

launch_on_tty /mnt/data/rescue/DiskRestore/menu
launch_on_tty /mnt/data/rescue/menu
launch_on_tty /rescue/menu

# ── 进入 Shell ──
echo "[!] Menu not available, entering shell"
echo "  mounted=$mounted"
ls -la /dev/sd* /dev/nvme* 2>/dev/null
cat /proc/partitions 2>/dev/null
exec /bin/sh < "$CONSOLE" > "$CONSOLE" 2>&1
