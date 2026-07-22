#!/bin/bash
# DiskRestore: 构建 initramfs
# 用法: sudo $0 [挂载点] [内核版本]
set -e

MP="${1:-/mnt}"
KVER="$2"

if [ -z "$KVER" ]; then
    KVER=$(ls -t /boot/vmlinuz-* 2>/dev/null | head -1 | sed 's|/boot/vmlinuz-||')
    [ -z "$KVER" ] && { echo "[!] 找不到内核，请指定: sudo $0 /mnt 7.0.0-14-generic"; exit 1; }
fi
echo "  挂载点: $MP"
echo "  内核版本: $KVER"
mkdir -p "$MP/boot"
if [ -f "$MP/vmlinuz" ]; then
    cp "$MP/vmlinuz" "$MP/boot/vmlinuz"
    echo "  内核: 使用本地文件"
else
    cp /boot/vmlinuz-$KVER "$MP/boot/vmlinuz" 2>/dev/null || { echo "[!] 找不到 /boot/vmlinuz-$KVER"; exit 1; }
fi
MODDIR="/lib/modules/$KVER"

INITDIR=$(mktemp -d)
echo "INITDIR=$INITDIR"

# ── init 脚本（使用 DiskRestore/init_template.sh） ──
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/init_template.sh" ]; then
    echo "cat > \"\$INITDIR/init\" << 'INIT'" > /tmp/.dr_init_cmd
    cat "$SCRIPT_DIR/init_template.sh" >> /tmp/.dr_init_cmd
    echo "INIT" >> /tmp/.dr_init_cmd
    bash /tmp/.dr_init_cmd 2>/dev/null || {
        # fallback: 直接嵌入
cat > "$INITDIR/init" << 'INIT'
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
INIT
    }
else
    echo "[!] init_template.sh not found in $SCRIPT_DIR"
    exit 1
fi

# 用实际内核版本替换占位符
sed -i "s|KERNEL_VER|$KVER|g" "$INITDIR/init"
chmod +x "$INITDIR/init"

# ── busybox ──
mkdir -p "$INITDIR/bin"
cp /bin/busybox "$INITDIR/bin/"
for cmd in sh echo cat ls mkdir mount umount modprobe insmod lsmod rmmod \
           sleep dd gzip gunzip stat lsblk grep awk sed basename dirname \
           cut tr printf sync reboot poweroff read clear blockdev \
           cttyhack find strings sort xargs dmesg \
           vi fdisk more cp mv rm chmod ps df du head tail \
           tar unzip which wc touch hexdump lsscsi losetup \
           bunzip2 bzcat lzcat lzma unxz expr dc tee; do
    ln -sf busybox "$INITDIR/bin/$cmd" 2>/dev/null || true
done

# ── pv（进度显示） ──
if command -v pv >/dev/null 2>&1; then
    cp "$(command -v pv)" "$INITDIR/usr/bin/" 2>/dev/null || true
    for lib in libc.so.6; do
        find /lib /usr/lib -name "$lib" -exec cp -L {} "$INITDIR/usr/lib/x86_64-linux-gnu/" \; 2>/dev/null || true
    done
fi

# ── pv（Pipe Viewer — 进度显示工具）──
if command -v pv >/dev/null 2>&1; then
    mkdir -p "$INITDIR/usr/bin"
    cp "$(command -v pv)" "$INITDIR/usr/bin/" 2>/dev/null || true
    echo "  pv 已复制 (进度显示)"
fi

# ── 内核模块 ──
if [ -d "$MODDIR" ]; then
    mkdir -p "$INITDIR/$MODDIR"
    cp "$MODDIR/modules.dep" "$MODDIR/modules.dep.bin" "$INITDIR/$MODDIR/" 2>/dev/null || true
    sed -i 's/\.ko\.zst/\.ko/g' "$INITDIR/$MODDIR/modules.dep" 2>/dev/null || true

    copy_kmods() {
        local dir="$1" pattern="${2:-*.ko*}"
        find "$dir" -name "$pattern" 2>/dev/null | while read f; do
            case "$f" in
                *.zst) target="$INITDIR/${f%.zst}"; mkdir -p "$(dirname "$target")"; unzstd -f -q -o "$target" "$f" 2>/dev/null || true ;;
                *) cp --parents "$f" "$INITDIR" 2>/dev/null || true ;;
            esac
        done
    }
    copy_kmods "$MODDIR/kernel/drivers/usb/storage"
    copy_kmods "$MODDIR/kernel/drivers/usb/host"
    copy_kmods "$MODDIR/kernel/drivers/usb/core"
    copy_kmods "$MODDIR/kernel/drivers/usb/common"
    copy_kmods "$MODDIR/kernel/drivers/scsi" "*.ko*" -maxdepth 1
    for sd in megaraid mpt3sas; do [ -d "$MODDIR/kernel/drivers/scsi/$sd" ] && copy_kmods "$MODDIR/kernel/drivers/scsi/$sd"; done
    copy_kmods "$MODDIR/kernel/drivers/block" "virtio_blk.ko*"
    copy_kmods "$MODDIR/kernel/drivers/ata"
    copy_kmods "$MODDIR/kernel/drivers/hid"
    copy_kmods "$MODDIR/kernel/drivers/input"
    copy_kmods "$MODDIR/kernel/fs/nls" "nls_*.ko*"
    for fsd in exfat ntfs3 hfsplus isofs vfat; do copy_kmods "$MODDIR/kernel/fs/$fsd"; done
    copy_kmods "$MODDIR/kernel/drivers/nvme"
    copy_kmods "$MODDIR/kernel/drivers/net/ethernet/intel/e1000"
    copy_kmods "$MODDIR/kernel/drivers/net/ethernet/intel/e1000e"
    copy_kmods "$MODDIR/kernel/drivers/net/ethernet/realtek" "r8169.ko*"
    copy_kmods "$MODDIR/kernel/drivers/net/ethernet/broadcom" "tg3.ko*"
    copy_kmods "$MODDIR/kernel/drivers/net" "virtio_net.ko*"
    echo "  内核模块已复制 ($KVER)"
    du -sh "$INITDIR/$MODDIR/kernel" 2>/dev/null || true
fi

# ── menu fallback ──
mkdir -p "$INITDIR/rescue"
if [ -f "$MP/rescue/menu" ]; then
    cp "$MP/rescue/menu" "$INITDIR/rescue/menu"
    chmod +x "$INITDIR/rescue/menu"
fi

# ── 打包 initramfs ──
cd "$INITDIR"
find . | cpio -o -H newc | gzip -9 > "$MP/boot/initramfs"
cd -
rm -rf "$INITDIR"
echo "initramfs 构建完成: $MP/boot/initramfs"
