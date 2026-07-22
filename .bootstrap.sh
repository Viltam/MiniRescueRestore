#!/bin/bash
# Bootstrap — 生成自包含一键部署所需的文件
# 用法: sudo bash ./.bootstrap.sh
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
KVER="7.0.0-14-generic"
GRUB_SRC="/usr/lib/grub/i386-pc"

echo "========================================"
echo "  Bootstrap — 生成部署文件"
echo "========================================"

# ── 0. 准备工作：确保 rescue/ 目录存在（build_initramfs 会从中复制菜单） ──
for dir in MiniRescue DiskRestore; do
    mkdir -p "$SCRIPT_DIR/$dir/rescue"
    cp "$SCRIPT_DIR/$dir/menu" "$SCRIPT_DIR/$dir/rescue/menu"
done

# ── 1. vmlinuz ──
echo "[1/5] 复制内核..."
for dir in MiniRescue DiskRestore; do
    cp /boot/vmlinuz-$KVER "$SCRIPT_DIR/$dir/vmlinuz"
done

# ── 2. busybox ──
echo "[2/5] 复制 busybox..."
for dir in MiniRescue DiskRestore; do
    cp /bin/busybox "$SCRIPT_DIR/$dir/busybox"
done
# MiniRescue 额外需要 rescue/busybox（PATH 回退）
cp /bin/busybox "$SCRIPT_DIR/MiniRescue/rescue/busybox"

# ── 3. initramfs（使用本地内核/modules，构建到本地目录） ──
echo "[3/5] 构建 initramfs (MiniRescue)..."
bash "$SCRIPT_DIR/MiniRescue/build_initramfs.sh" "$SCRIPT_DIR/MiniRescue" "$KVER"

echo "[3/5] 构建 initramfs (DiskRestore)..."
bash "$SCRIPT_DIR/DiskRestore/build_initramfs.sh" "$SCRIPT_DIR/DiskRestore" "$KVER"

# ── 4. GRUB 模块 + 配置 ──
echo "[4/5] 部署 GRUB 模块..."
for dir in MiniRescue DiskRestore; do
    BOOTDIR="$SCRIPT_DIR/$dir/boot/grub"
    mkdir -p "$BOOTDIR/i386-pc"
    cp -r "$GRUB_SRC"/* "$BOOTDIR/i386-pc/"
    # 通用 grub.cfg（部署时 minirescue.sh 会覆盖）
    printf '%s\n' \
        'set timeout=0' 'set default=0' \
        'insmod part_gpt' 'insmod fat' 'insmod exfat' \
        'insmod ext2' 'insmod linux' 'insmod echo' \
        'search --no-floppy --label --set=root MINIRESCUE' '' \
        'menuentry "MiniRescue v1.4" {' \
        '    linux /boot/vmlinuz console=tty0 quiet loglevel=0' \
        '    initrd /boot/initramfs' '}' > "$BOOTDIR/grub.cfg"
done

# ── 5. UEFI GRUB ──
echo "[5/5] 构建 UEFI GRUB..."
for dir in MiniRescue DiskRestore; do
    EFIDIR="$SCRIPT_DIR/$dir/EFI/BOOT"
    mkdir -p "$EFIDIR"
    grub-mkstandalone \
        --format=x86_64-efi \
        --output="$EFIDIR/BOOTX64.EFI" \
        --locales="" --fonts="" \
        --modules="part_gpt fat exfat ext2 linux echo normal" \
        "boot/grub/grub.cfg=$SCRIPT_DIR/$dir/boot/grub/grub.cfg" 2>&1 | tail -1
done

echo ""
echo "========================================"
echo "  完成！大小:"
du -sh "$SCRIPT_DIR/MiniRescue" "$SCRIPT_DIR/DiskRestore"
echo "========================================"
