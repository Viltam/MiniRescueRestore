#!/bin/bash
# deploy Minirescue→sde, DiskRestore→sdf
set -e

echo "=== MiniRescue → sde ==="
umount /dev/sde* 2>/dev/null
dd if=/dev/zero of=/dev/sde bs=1M count=1 2>/dev/null
parted -s /dev/sde mklabel gpt
parted -s /dev/sde mkpart primary 1MiB 2MiB
parted -s /dev/sde set 1 bios_grub on
parted -s /dev/sde mkpart primary fat32 2MiB 62MiB
parted -s /dev/sde set 2 esp on
parted -s /dev/sde set 2 boot on
sleep 1
busybox mkdosfs -F32 -n "MINIRESCUE" /dev/sde2 2>/dev/null
mkfs.exfat -n STORAGE /dev/sde3 2>/dev/null
mount /dev/sde2 /mnt
mkdir -p /mnt/{boot/grub,rescue,EFI/BOOT}
cp /boot/vmlinuz-7.0.0-14-generic /mnt/boot/vmlinuz
cp /root/Uautoback/MiniRescue/menu /mnt/rescue/menu
bash /root/Uautoback/MiniRescue/build_initramfs.sh /mnt
printf '%s\n' 'set timeout=0' 'set default=0' 'insmod part_gpt' 'insmod fat' 'insmod exfat' 'insmod ext2' 'insmod linux' 'insmod echo' 'search --no-floppy --label --set=root MINIRESCUE' '' 'menuentry "MiniRescue v1.0" {' '    linux /boot/vmlinuz console=tty0 quiet loglevel=0' '    initrd /boot/initramfs' '}' > /mnt/boot/grub/grub.cfg
grub-install --target=i386-pc --boot-directory=/mnt/boot /dev/sde 2>&1 | head -1
grub-mkstandalone --format=x86_64-efi --output=/mnt/EFI/BOOT/BOOTX64.EFI --locales="" --fonts="" --modules="part_gpt fat exfat ext2 linux echo normal" "boot/grub/grub.cfg=/mnt/boot/grub/grub.cfg"
umount /mnt
echo "✅ MiniRescue → sde done"

echo "=== DiskRestore → sdf ==="
umount /dev/sdf* 2>/dev/null
dd if=/dev/zero of=/dev/sdf bs=1M count=1 2>/dev/null
parted -s /dev/sdf mklabel gpt
parted -s /dev/sdf mkpart primary 1MiB 2MiB
parted -s /dev/sdf set 1 bios_grub on
parted -s /dev/sdf mkpart primary fat32 2MiB 62MiB
parted -s /dev/sdf set 2 esp on
parted -s /dev/sdf set 2 boot on
sleep 1
busybox mkdosfs -F32 -n "MINIRESCUE" /dev/sdf2 2>/dev/null
mkfs.exfat -n STORAGE /dev/sdf3 2>/dev/null
mount /dev/sdf2 /mnt
mkdir -p /mnt/{boot/grub,rescue,EFI/BOOT}
cp /boot/vmlinuz-7.0.0-14-generic /mnt/boot/vmlinuz
cp /root/Uautoback/DiskRestore/menu /mnt/rescue/menu
bash /root/Uautoback/DiskRestore/build_initramfs.sh /mnt
printf '%s\n' 'set timeout=0' 'set default=0' 'insmod part_gpt' 'insmod fat' 'insmod exfat' 'insmod ext2' 'insmod linux' 'insmod echo' 'search --no-floppy --label --set=root MINIRESCUE' '' 'menuentry "DiskRestore" {' '    linux /boot/vmlinuz console=tty0 quiet loglevel=0' '    initrd /boot/initramfs' '}' > /mnt/boot/grub/grub.cfg
grub-install --target=i386-pc --boot-directory=/mnt/boot /dev/sdf 2>&1 | head -1
grub-mkstandalone --format=x86_64-efi --output=/mnt/EFI/BOOT/BOOTX64.EFI --locales="" --fonts="" --modules="part_gpt fat exfat ext2 linux echo normal" "boot/grub/grub.cfg=/mnt/boot/grub/grub.cfg"
umount /mnt
echo "✅ DiskRestore → sdf done"
lsblk /dev/sde /dev/sdf -o NAME,SIZE,FSTYPE,LABEL
