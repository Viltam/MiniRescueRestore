#!/bin/bash
# DiskRestore U 盘构建器 — 自动恢复专用（静默启动）
# 用法: sudo ./minirescue.sh /dev/sdX
set -e

VERSION="v1.0"

if [ -n "$1" ] && [ -b "$1" ]; then
    DISK="$1"
    echo "========================================"
    echo "  DiskRestore ${VERSION} 构建器"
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

    for i in 1 2 3 4 5; do
        [ -b "${DISK}2" ] && [ -b "${DISK}3" ] && break
        echo "  等待分区设备... (${i}s)"
        sleep 1
    done
    if [ ! -b "${DISK}2" ] || [ ! -b "${DISK}3" ]; then
        echo "[!] 分区设备未出现"; exit 1
    fi

    # ── 格式化 ──
    echo "[*] 格式化..."
    mkfs.fat -F32 -n DISKRESTORE ${DISK}2
    mkfs.ext4 -L STORAGE ${DISK}3

    # ── 挂载 ──
    echo "[*] 挂载..."
    mkdir -p /mnt/rescue_efi /mnt/rescue_data
    mount ${DISK}2 /mnt/rescue_efi
    mount ${DISK}3 /mnt/rescue_data
    mkdir -p /mnt/rescue_data/{images,logs,boot}

    # ── GRUB (timeout=0，静默启动) ──
    echo "[*] 安装 GRUB (BIOS + UEFI)..."
    grub-install --target=i386-pc --boot-directory=/mnt/rescue_data/boot "$DISK"
    mkdir -p /mnt/rescue_efi/EFI/BOOT

    cat > /mnt/rescue_data/boot/grub/grub.cfg << 'GRUB'
set timeout=0
set default=0
insmod part_gpt
insmod part_msdos
insmod fat
insmod ext2
insmod gzio
insmod linux
insmod echo
menuentry "DiskRestore - Auto Restore" {
    search --no-floppy --label --set=root DISKRESTORE
    linux /boot/vmlinuz console=tty0 quiet loglevel=0
    initrd /boot/initramfs
}
GRUB

    # UEFI 启动文件
    grub-mkstandalone \
        --format=x86_64-efi \
        --output=/mnt/rescue_efi/EFI/BOOT/BOOTX64.EFI \
        --locales="" --fonts="" \
        --modules="part_gpt part_msdos fat ext2 linux echo normal gzio" \
        "boot/grub/grub.cfg=/mnt/rescue_data/boot/grub/grub.cfg"

    # ── 内核 ──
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

    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
    if [ -f "$SCRIPT_DIR/init_template.sh" ]; then
        # 使用 init_template.sh 构建 init
        INIT_SRC=$(cat "$SCRIPT_DIR/init_template.sh")
        cat > "$INITDIR/init" << INITEOF
#!/bin/sh
${INIT_SRC}
INITEOF
    else
        echo "[!] init_template.sh 未找到"; exit 1
    fi

    sed -i "s|KERNEL_VER|$KVER|g" "$INITDIR/init"
    chmod +x "$INITDIR/init"

    # ── busybox ──
    mkdir -p "$INITDIR/bin"
    cp /bin/busybox "$INITDIR/bin/"
    for cmd in sh echo cat ls mkdir mount umount modprobe insmod lsmod rmmod \
               sleep dd gzip gunzip stat grep awk sed basename dirname \
               cut tr printf sync reboot poweroff read clear blockdev \
               cttyhack find strings xargs dmesg \
               cp mv rm chmod ps df du head tail \
               tar unzip which wc touch hexdump losetup \
               expr dc tee; do
        ln -sf busybox "$INITDIR/bin/$cmd" 2>/dev/null || true
    done

    # ── pv ──
    if command -v pv >/dev/null 2>&1; then
        mkdir -p "$INITDIR/usr/bin"
        cp "$(command -v pv)" "$INITDIR/usr/bin/" 2>/dev/null || true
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
        for fsd in exfat vfat; do copy_kmods "$MODDIR/kernel/fs/$fsd"; done
        copy_kmods "$MODDIR/kernel/drivers/nvme"
        echo "  内核模块已复制 ($KVER)"
    fi

    # ── 部署 DiskRestore 菜单到 sdX2 (FAT32) ──
    echo "[*] 部署菜单..."
    mkdir -p /mnt/rescue_efi/rescue
    if [ -f "$SCRIPT_DIR/menu" ]; then
        cp "$SCRIPT_DIR/menu" /mnt/rescue_efi/rescue/DiskRestore/menu
        cp "$SCRIPT_DIR/menu" /mnt/rescue_efi/rescue/menu
        chmod +x /mnt/rescue_efi/rescue/DiskRestore/menu
        chmod +x /mnt/rescue_efi/rescue/menu
        echo "  DiskRestore/menu 已部署到 FAT32"
    else
        echo "[!] menu 脚本未找到"; exit 1
    fi

    # fallback 到 initramfs
    mkdir -p "$INITDIR/rescue"
    cp /mnt/rescue_efi/rescue/DiskRestore/menu "$INITDIR/rescue/menu"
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
    echo "  DiskRestore ${VERSION} U 盘构建完成!"
    echo "========================================"
    echo ""
    lsblk "$DISK"
    echo ""
    echo "使用: 插入目标机器 → 开机选 U 盘启动"
    echo "自动恢复流程:"
    echo "  1. 静默启动 (GRUB timeout=0)"
    echo "  2. 自动挂载分区"
    echo "  3. 查找 /images/*.img.gz"
    echo "  4. 选择目标磁盘 → 恢复 → 关机"
    echo ""
    echo "放入镜像:"
    echo "  sudo mount ${DISK}3 /mnt"
    echo "  sudo cp backup.img.gz /mnt/images/"
    echo "  sudo umount /mnt"
    exit 0
fi

echo "DiskRestore ${VERSION} — 自动恢复 U 盘构建器"
echo ""
echo "用法:"
echo "  sudo $0 /dev/sdb   构建启动 U 盘"
echo "  支持: BIOS/UEFI 双启动 | NVMe / SATA / USB"
