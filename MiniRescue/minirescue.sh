#!/bin/bash
# MiniRescue v1.0 — 自包含部署脚本
# 用法: sudo $0 /dev/sdX

set -e

DISK="${1:?用法: sudo $0 /dev/sdX}"
[ -b "$DISK" ] || { echo "错误: $DISK 不是块设备"; exit 1; }

echo "============================================"
echo "  MiniRescue v1.0 — 部署到 $DISK"
echo "============================================"
echo "警告: 将清空 $DISK 所有数据！"
read -p "确认? [yes/N] " c
[ "$c" = "yes" ] || exit 0

cd "$(dirname "$0")"

echo "[*] 卸载分区..."
umount ${DISK}* 2>/dev/null || true
sleep 1

echo "[*] 创建 GPT 分区表..."
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart primary 1MiB 2MiB
parted -s "$DISK" set 1 bios_grub on
parted -s "$DISK" mkpart primary fat32 2MiB 62MiB
parted -s "$DISK" set 2 esp on
parted -s "$DISK" set 2 boot on
parted -s "$DISK" mkpart primary 62MiB 100%
echo "  分区完成"
partprobe "$DISK" 2>/dev/null; sleep 2

echo "[*] 格式化..."
busybox mkdosfs -F32 -n "MINIRESCUE" ${DISK}2 2>/dev/null
mkfs.exfat -n STORAGE ${DISK}3 2>/dev/null

echo "[*] 挂载并部署文件..."
mount ${DISK}2 /mnt
mkdir -p /mnt/{boot/grub,rescue,EFI/BOOT}

cp menu /mnt/rescue/menu
cp /bin/busybox /mnt/rescue/busybox
chmod 644 /mnt/rescue/menu

echo "[*] 构建 initramfs..."
bash build_initramfs.sh /mnt 2>&1 | tail -3

echo "[*] GRUB 配置..."
printf '%s\n' 'set timeout=0' 'set default=0' 'insmod part_gpt' 'insmod fat' 'insmod exfat' 'insmod ext2' 'insmod linux' 'insmod echo' 'search --no-floppy --label --set=root MINIRESCUE' '' 'menuentry "MiniRescue v1.0" {' '    linux /boot/vmlinuz console=tty0 quiet loglevel=0' '    initrd /boot/initramfs' '}' > /mnt/boot/grub/grub.cfg

echo "[*] 安装 BIOS GRUB..."
grub-install --target=i386-pc --boot-directory=/mnt/boot "$DISK" 2>&1 | head -1

echo "[*] 安装 UEFI GRUB..."
grub-mkstandalone \
    --format=x86_64-efi \
    --output=/mnt/EFI/BOOT/BOOTX64.EFI \
    --locales="" --fonts="" \
    --modules="part_gpt fat exfat ext2 linux echo normal" \
    "boot/grub/grub.cfg=/mnt/boot/grub/grub.cfg"

echo "[*] 卸载..."
umount /mnt

echo ""
echo "============================================"
echo "  MiniRescue v1.0  部署完成！"
echo "  设备: $DISK"
echo "  分区: 1M BIOS + 60M FAT + 剩余 exFAT"
echo "  引导: BIOS + UEFI (timeout=0 静默)"
echo "  菜单: 备份 / 恢复 / 克隆"
echo "============================================"
lsblk "$DISK" -o NAME,SIZE,FSTYPE,LABEL
