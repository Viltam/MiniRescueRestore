#!/bin/sh
##############################################################################
#  DiskRestore — 自动恢复专用版
#  递归查找 U 盘中的 *.img.gz，自动恢复到目标磁盘，完成后关机
##############################################################################

R='\033[0;31m'    G='\033[0;32m'    Y='\033[1;33m'
C='\033[0;36m'    B='\033[1;34m'    W='\033[1;37m'
N='\033[0m'       D='\033[2m'

echoc() { command printf '%b\n' "$*"; }

if ! tty >/dev/null 2>&1; then
    for t in /dev/tty1 /dev/tty0 /dev/console; do
        [ -c "$t" ] || continue
        exec < "$t" > "$t" 2>&1; break
    done 2>/dev/null
fi

# ── DD 选项（busybox dd 不支持 status=progress） ──
DD_OPTS="conv=fsync"
dd --help 2>&1 | grep -q progress && DD_OPTS="status=progress conv=fsync"

echoc ""
echoc "  ${C}╔═══════════════════════════════════════════════╗${N}"
echoc "  ${C}║     ${W}DiskRestore${C}                            ║${N}"
echoc "  ${C}║     ${D}v1.0 | RAM Mode${C}                        ║${N}"
echoc "  ${C}╚═══════════════════════════════════════════════╝${N}"
echoc ""

# ── 递归查找备份文件 ──
IMGDIR=/mnt/data/images
echoc "  Searching for *.img.gz..."

# 用 find 查找，确保路径不含换行
IMG=$(find "$IMGDIR" -name "*.img.gz" -type f 2>/dev/null | head -1 | tr -d '\n\r')

if [ -z "$IMG" ] || [ ! -f "$IMG" ]; then
    echoc "  ${R}No backup file (*.img.gz) found in $IMGDIR${N}"
    echoc "  Entering shell..."
    exec /bin/sh
fi

SIZE=$(ls -lh "$IMG" 2>/dev/null | awk '{print $5}')
echoc "  Found: ${G}$(basename "$IMG")${N} (${C}$SIZE${N})"
echoc ""

# ── 动态检测 U 盘设备（排除当前启动盘） ──
BOOT_DEV=$(mount | grep "/mnt/data " | head -1 | awk '{print $1}')
BOOT_DISK=$(echo "$BOOT_DEV" | sed 's/[0-9]*$//')
echoc "  Boot device: $BOOT_DISK (excluded)"

# ── 查找目标磁盘 ──
echoc "  Detecting target disk..."
TARGET=""
for d in /dev/sd? /dev/nvme?n?; do
    [ -b "$d" ] || continue
    name=$(basename "$d")
    echo "$name" | grep -q "^loop" && continue
    # 排除 U 盘自身
    [ "$d" = "$BOOT_DISK" ] && continue
    sectors=$(cat "/sys/block/$name/size" 2>/dev/null || echo 0)
    [ "$sectors" -lt 100000 ] && continue
    TARGET="$d"
    model=$(cat "/sys/block/$name/device/model" 2>/dev/null | tr -d '\0' | xargs || echo "")
    bytes=$((sectors * 512))
    if [ "$bytes" -ge 1073741824 ]; then
        hr="$((bytes / 1073741824)).$(((bytes % 1073741824) * 10 / 1073741824))G"
    else
        hr="$((bytes / 1048576))M"
    fi
    echoc "  Target: ${G}$d${N} ${C}$hr${N} $model"
done

if [ -z "$TARGET" ]; then
    echoc "  ${R}No target disk found!${N}"
    exec /bin/sh
fi

# ── 恢复 ──
echoc ""
echoc "  Image: ${G}$(basename "$IMG")${N}"
echoc "  Restoring to: ${R}$TARGET${N}"

umount ${TARGET}* 2>/dev/null || true
echoc ""
echoc "  ${G}[*] Restoring...${N}"

if command -v pv >/dev/null 2>&1; then
    gzip -dc "$IMG" | pv -s $(stat -c%s "$IMG" 2>/dev/null || echo 0) 2>&1 | dd of="$TARGET" bs=4M $DD_OPTS 2>/dev/null
else
    gzip -dc "$IMG" | dd of="$TARGET" bs=4M $DD_OPTS
fi

sync
echoc ""
echoc "  ${G}[OK] Restore complete!${N}"
echoc "  Powering off in 3 seconds..."
sleep 3
poweroff -f
