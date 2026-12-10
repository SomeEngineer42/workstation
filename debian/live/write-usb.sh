#!/usr/bin/env bash
# Write the workstation live image to a USB stick. ERASES the stick.
#
# Refuses anything that is not a whole USB disk, and asks you to type the
# device name before writing.
#
# Usage: sudo debian/live/write-usb.sh /dev/sdX [image.iso]

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEV="${1:-}"
ISO="${2:-$REPO_DIR/build/workstation-live.iso}"

die() { printf '\e[31merror\e[0m %s\n' "$1" >&2; exit 1; }

[[ -n "$DEV" ]] || { sed -n '2,/^$/{s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; echo "USB disks:"; lsblk -dno NAME,SIZE,TRAN,MODEL | awk '$3=="usb"{print "  /dev/"$0}'; exit 1; }
[[ $EUID -eq 0 ]] || die "run as root (sudo)"
[[ -f "$ISO" ]] || die "no image at $ISO; run debian/live/build.sh first"
[[ -b "$DEV" ]] || die "$DEV is not a block device"
DEV="$(readlink -f "$DEV")"
[[ "$(lsblk -dno TYPE "$DEV")" == disk ]] || die "$DEV is not a whole disk"
[[ "$(lsblk -dno TRAN "$DEV")" == usb ]] || die "$DEV is not a USB device"

lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL,MOUNTPOINTS "$DEV"
read -rp "Type $(basename "$DEV") to erase it and write $(basename "$ISO"): " reply
[[ "$reply" == "$(basename "$DEV")" ]] || die "aborted; nothing was changed"

for p in $(lsblk -lno PATH "$DEV" | tail -n +2); do umount -q "$p" 2>/dev/null || true; done
if lsblk -no MOUNTPOINTS "$DEV" | grep -q .; then
    lsblk -o NAME,MOUNTPOINTS "$DEV"
    die "could not unmount $DEV: close any window or shell that is using it, then try again"
fi
dd if="$ISO" of="$DEV" bs=4M status=progress oflag=direct conv=fsync
sync
echo "Done. The stick is safe to remove."
