#!/bin/bash
set -e
# 完成 U 盘构建

DISK="/dev/sde"
MP="/mnt"

# EFI 格式化
mkfs.fat -F32 -n EFI ${DISK}2 2>/dev/null

# 挂载
mkdir -p /mnt2
mount ${DISK}2 /mnt2

# 内核
cp /boot/vmlinuz-7.0.0-14-generic "$MP/boot/vmlinuz"

# 菜单
cp /root/Uautoback/rescue_menu.sh "$MP/rescue/menu"
chmod 644 "$MP/rescue/menu"

# initramfs
bash /root/Uautoback/build_initramfs.sh "$MP"

# GRUB BIOS
grub-install --target=i386-pc --boot-directory="$MP/boot" "$DISK"

# GRUB 配置
mkdir -p "$MP/boot/grub" /mnt2/EFI/BOOT
cat > "$MP/boot/grub/grub.cfg" << 'GRUB'
set timeout=3
set default=0
insmod part_gpt
insmod fat
insmod exfat
insmod ext2
insmod linux
insmod echo
menuentry "MiniRescue v1.0" {
    search --no-floppy --label --set=root RESCUE
    linux /boot/vmlinuz console=tty0 quiet
    initrd /boot/initramfs
}
GRUB

# UEFI GRUB
grub-mkstandalone \
    --format=x86_64-efi \
    --output=/mnt2/EFI/BOOT/BOOTX64.EFI \
    --locales="" --fonts="" \
    --modules="part_gpt fat exfat ext2 linux echo normal" \
    "boot/grub/grub.cfg=$MP/boot/grub/grub.cfg"

umount /mnt2
echo "✅ 构建完成"
lsblk "$DISK" -o NAME,SIZE,FSTYPE,LABEL
