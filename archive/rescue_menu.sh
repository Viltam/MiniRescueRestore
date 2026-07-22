#!/bin/sh

##############################################################################
#  MiniRescue v1.0 — Backup/Restore Menu
##############################################################################

# 确保 stdin/stdout 是终端（防止无控制台时 read 阻塞）
if ! tty >/dev/null 2>&1; then
    for t in /dev/tty1 /dev/tty0 /dev/console; do
        [ -c "$t" ] || continue
        exec < "$t" > "$t" 2>&1
        break
    done 2>/dev/null
    if ! tty >/dev/null 2>&1; then
        echo "FATAL: no console device" > /dev/console 2>/dev/null
        exit 1
    fi
fi

IMGDIR=/mnt/data/images
LOGDIR=/mnt/data/logs
mkdir -p "$IMGDIR" "$LOGDIR"

# ANSI colors
R='\033[0;31m'    G='\033[0;32m'    Y='\033[1;33m'
C='\033[0;36m'    B='\033[1;34m'    W='\033[1;37m'
N='\033[0m'       D='\033[2m'       BL='\033[1;30m'

# Color echo (interprets ANSI escapes via printf %b)
echoc() { command printf '%b\n' "$*"; }

# dd progress detection (busybox dd lacks status=progress)
DD_OPTS="conv=fsync"
dd --help 2>&1 | grep -q progress && DD_OPTS="status=progress conv=fsync"

# Get disk size in bytes from /sys/block/*/size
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
    echoc "  ${C}║       ${D}v1.0 | Linux Kernel 6.x | RAM Mode${C}            ║${N}"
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
        # 排除 loop 设备；boot 盘由 mount 检测过滤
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
        # 从挂载点反推启动盘（不硬编码 sdb，支持任意 /dev/sdX）
        BOOT_DEV=$(mount | grep '/mnt/data ' | head -1 | awk '{print $1}')
        BOOT_DISK=$(echo "$BOOT_DEV" | sed 's/[0-9]*$//')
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

do_restore() {
    header
    echoc "  ${G}[1] Restore Disk from Image${N}"
    echoc "  ${D}Write .img/.img.gz to target disk${N}"
    echoc ""
    pick_img || { echoc "  Press Enter to return..."; read; return; }
    local img="$SEL"
    pick_disk "Select target disk" DST || return
    echoc ""
    echoc "  Image: ${G}$(basename "$img")${N} ($(ls -lh "$img" | awk '{print $5}'))"
    echoc "  Target: ${R}$DST${N} ($(get_disk_size $DST) bytes)"
    echoc "  ${R}!!! Restoring to $DST in 3 seconds...${N}"
    sleep 3
    umount ${DST}* 2>/dev/null || true
    echoc ""
    echoc "  ${G}[*] Restoring...${N}"
    case "$img" in
        *.gz)   if command -v gunzip >/dev/null 2>&1; then
                    gunzip -c "$img" 2>/dev/null | dd of="$DST" bs=4M $DD_OPTS
                else
                    gzip -dc "$img" | dd of="$DST" bs=4M $DD_OPTS
                fi ;;
        *.zst)  if command -v zstd >/dev/null 2>&1; then
                    zstd -dc "$img" | dd of="$DST" bs=4M $DD_OPTS
                else
                    echoc "  ${R}zstd not available${N}"; sleep 2; return
                fi ;;
        *.xz)   if command -v xz >/dev/null 2>&1; then
                    xz -dc "$img" | dd of="$DST" bs=4M $DD_OPTS
                else
                    echoc "  ${R}xz not available${N}"; sleep 2; return
                fi ;;
        *)      dd if="$img" of="$DST" bs=4M $DD_OPTS ;;
    esac
    sync
    echoc ""
    echoc "  ${G}[OK] Restore complete!${N}"
    echoc "  Powering off in 3 seconds..."
    sleep 3
    poweroff -f
}

do_backup() {
    header
    echoc "  ${G}[2] Backup Disk to Image${N}"
    echoc "  ${D}Compress entire disk to .img.gz${N}"
    echoc ""
    pick_disk "Select source disk" SRC || return

    # 读取磁盘型号作为默认文件名
    local name=$(basename "$SRC")
    local model=$(cat "/sys/block/$name/device/model" 2>/dev/null | tr -d '\0' | xargs)
    local size=$(get_disk_size $SRC)
    if [ "$size" -ge 1073741824 ]; then
        hr="$((size / 1073741824)).$(((size % 1073741824) * 10 / 1073741824))G"
    elif [ "$size" -ge 1048576 ]; then
        hr="$((size / 1048576))M"
    else
        hr="${size}B"
    fi

    # 自动生成文件名：用型号名替换空格/特殊字符，加 .img.gz
    local defname=$(echo "$model" | sed 's/[^a-zA-Z0-9._-]/_/g' | sed 's/__*/_/g; s/^_//; s/_$//')
    [ -z "$defname" ] && defname="disk_$(date +%Y%m%d_%H%M)"
    defname="${defname}.img.gz"

    echoc ""
    echoc "  ${Y}Disk Information:${N}"
    echoc "  Device: ${G}$SRC${N}"
    echoc "  Model:  ${C}$model${N}"
    echoc "  Size:   ${C}$hr${N}"
    echoc ""
    echoc "  Auto-generated filename:"
    echoc "  ${G}$defname${N}"
    echoc ""
    printf "  Press Enter to use default, or type new name: "
    read imgname
    [ -z "$imgname" ] && imgname="$defname"
    case "$imgname" in *.gz|*.zst|*.xz) ;; *) imgname="${imgname}.gz" ;; esac
    local outpath="$IMGDIR/$imgname"

    echoc ""
    echoc "  Output: ${G}$outpath${N}"
    echoc ""
    printf "  Start backup? [y/N]: "
    read confirm
    [ "$confirm" = "y" ] || [ "$confirm" = "Y" ] || return
    echoc ""
    echoc "  ${G}[*] Backing up...${N}"
    if command -v pv >/dev/null 2>&1; then
        local totalsize=$(get_disk_size $SRC)
        dd if="$SRC" bs=4M 2>/dev/null | pv -s "$totalsize" | gzip -c > "$outpath"
    else
        dd if="$SRC" bs=4M $DD_OPTS 2>/dev/null | gzip -c > "$outpath"
    fi
    sync
    echoc ""
    echoc "  ${G}[OK] Backup complete!${N}"
    echoc "  File: $outpath"
    echoc "  Size: $(ls -lh "$outpath" | awk '{print $5}')"
    echoc "  Powering off in 3 seconds..."
    sleep 3
    poweroff -f
}

do_clone() {
    header
    echoc "  ${G}[3] Disk Clone (A -> B)${N}"
    echoc "  ${D}Byte-by-byte disk copy${N}"
    echoc ""
    pick_disk "Select source disk" SRC || return
    pick_disk "Select target disk" DST || return
    [ "$SRC" = "$DST" ] && { echoc "  ${R}Error: source = target${N}"; sleep 2; return; }
    echoc ""
    echoc "  Source: ${G}$SRC${N} ($(get_disk_size $SRC) bytes)"
    echoc "  Target: ${R}$DST${N} ($(get_disk_size $DST) bytes)"
    echoc ""
    echoc "  ${R}!!! Will $DST be COMPLETELY OVERWRITTEN !!!${N}"
    printf "  Confirm? Type ${R}YES${N}: "
    read confirm
    [ "$confirm" = "YES" ] || { echoc "  Cancelled"; sleep 1; return; }
    umount ${DST}* 2>/dev/null || true
    echoc ""
    echoc "  ${G}[*] Cloning...${N}"
    if command -v pv >/dev/null 2>&1; then
        local totalsize=$(get_disk_size $SRC)
        dd if="$SRC" bs=4M 2>/dev/null | pv -s "$totalsize" | dd of="$DST" bs=4M $DD_OPTS
    else
        dd if="$SRC" of="$DST" bs=4M $DD_OPTS
    fi
    sync
    echoc ""
    echoc "  ${G}[OK] Clone complete!${N}"
    echoc "  Powering off in 3 seconds..."
    sleep 3
    poweroff -f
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

# Main loop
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
    read choice
    case "$choice" in
        1) do_restore ;;
        2) do_backup ;;
        3) do_clone ;;
        4) disk_info ;;
        5) echoc "  Rebooting..."; sleep 3; reboot -f ;;
        6) echoc "  Powering off..."; sleep 3; poweroff -f ;;
        0) echoc "  Type 'exit' to return"; /bin/sh ;;
        *) ;;
    esac
done
