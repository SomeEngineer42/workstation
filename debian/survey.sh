#!/usr/bin/env bash
# Print what an installer needs to know about this machine's hardware.
# Read only: nothing is changed. Run as root to include disk health.
#
# Used by the /new-machine skill before it recommends a disk layout.

set -uo pipefail

section() { printf '\n## %s\n' "$1"; }

section "firmware"
if [[ -d /sys/firmware/efi ]]; then echo "UEFI"; else echo "legacy BIOS (bootstrap.sh needs UEFI)"; fi
if command -v mokutil >/dev/null; then mokutil --sb-state 2>/dev/null; fi
cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name 2>/dev/null | paste -sd' '
echo "running kernel $(uname -r)"

section "cpu and memory"
lscpu | grep -E '^(Model name|CPU\(s\)|Thread|Core)' | sed 's/  */ /g'
free -h | sed -n '1,2p'

section "disks (ROTA 1 = spinning, TRAN = bus, RM 1 = removable)"
lsblk -dno NAME,SIZE,ROTA,RM,TRAN,MODEL,SERIAL -e 7,11

section "NVMe PCI ids (look these up in debian/hardware-quirks.md)"
for c in /sys/class/nvme/nvme*; do
    [[ -e "$c/device/vendor" ]] || continue
    ven="$(cat "$c/device/vendor")"; dev="$(cat "$c/device/device")"
    printf '%-6s %s:%s  %s  firmware %s\n' "$(basename "$c")" "${ven#0x}" "${dev#0x}" \
        "$(xargs <"$c/model")" "$(xargs <"$c/firmware_rev")"
done

section "live USB (never a target)"
src="$(findmnt -no SOURCE /run/live/medium 2>/dev/null || true)"
if [[ -n "$src" ]]; then
    echo "/dev/$(lsblk -no PKNAME "$src" | head -n1) (mounted from $src)"
else
    echo "not a live system"
fi

section "what is on each disk now"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL,MOUNTPOINTS -e 7,11

section "stable names (use these with --disk and --data)"
for link in /dev/disk/by-id/*; do
    case "$(basename "$link")" in
        *-part*|wwn-*|nvme-eui.*|nvme-nvme.*|dm-*|lvm-*|md-*) continue ;;
    esac
    printf '%-10s %s\n' "$(basename "$(readlink -f "$link")")" "$link"
done | sort -k1,1 -k2,2 | awk '!seen[$1]++ || length($2) < 0'

section "disk health"
if [[ $EUID -ne 0 ]]; then
    echo "skipped: run as root"
elif ! command -v smartctl >/dev/null; then
    echo "skipped: smartmontools not installed"
else
    for d in $(lsblk -dno NAME -e 7,11); do
        printf '%-10s %s\n' "$d" "$(smartctl -H "/dev/$d" 2>/dev/null \
            | grep -E 'overall-health|SMART Health Status' | sed 's/.*: *//' || true)"
    done
fi

section "network and graphics"
ip -br link | grep -v '^lo '
if command -v lspci >/dev/null; then lspci -nn | grep -Ei 'vga|3d|display|network|ethernet'; fi

section "defaults baked into the live image"
cat /etc/workstation/defaults 2>/dev/null || echo "none"
