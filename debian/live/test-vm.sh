#!/usr/bin/env bash
# Try the live image, and the system it installs, in a QEMU/KVM virtual
# machine with three blank disks: one NVMe, one SATA SSD, one spinning disk.
# Needs no root: your user must be in the kvm group.
#
#   debian/live/test-vm.sh              boot the live image (as a USB stick)
#   debian/live/test-vm.sh --installed  boot what the installer put on disk
#   debian/live/test-vm.sh --fresh      wipe the virtual disks first
#   debian/live/test-vm.sh --headless   no window; the QEMU monitor is on
#                                       stdin/stdout (try: screendump f.ppm)
#
# SSH to the VM: ssh -p 2222 user@127.0.0.1 (live image) or your own user
# (installed system). The disks live in ~/.cache/workstation-live-vm.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ISO="$REPO_DIR/build/workstation-live.iso"
VM_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/workstation-live-vm"
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
INSTALLED=0
DISPLAY_ARGS=(-display gtk)

die() { printf '\e[31merror\e[0m %s\n' "$1" >&2; exit 1; }

while (( $# )); do
    case "$1" in
        --installed) INSTALLED=1 ;;
        --fresh)     rm -rf "$VM_DIR" ;;
        --headless)  DISPLAY_ARGS=(-display none -monitor stdio) ;;
        --iso)       ISO="$2"; shift ;;
        -h|--help)   sed -n '2,/^$/{s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit 0 ;;
        *)           die "unknown argument: $1" ;;
    esac
    shift
done

command -v qemu-system-x86_64 >/dev/null || die "install qemu-system-x86"
[[ -r "$OVMF_CODE" ]] || die "install ovmf"
[[ -w /dev/kvm ]] || die "no access to /dev/kvm; add yourself to the kvm group"

mkdir -p "$VM_DIR"
[[ -f "$VM_DIR/vars.fd" ]] || cp "$OVMF_VARS" "$VM_DIR/vars.fd"
make_disk() { [[ -f "$VM_DIR/$1" ]] || qemu-img create -q -f qcow2 "$VM_DIR/$1" "$2"; }
make_disk nvme.qcow2 64G
make_disk ssd.qcow2 128G
make_disk hdd.qcow2 500G

args=(
    -enable-kvm -machine q35 -cpu host -smp 4 -m 6G
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
    -drive "if=pflash,format=raw,file=$VM_DIR/vars.fd"
    -drive "if=none,id=nvme0,format=qcow2,file=$VM_DIR/nvme.qcow2"
    -device nvme,drive=nvme0,serial=VMNVME0001
    -drive "if=none,id=ssd0,format=qcow2,file=$VM_DIR/ssd.qcow2"
    -device ide-hd,drive=ssd0,bus=ide.0,rotation_rate=1,serial=VMSSD0001
    -drive "if=none,id=hdd0,format=qcow2,file=$VM_DIR/hdd.qcow2"
    -device ide-hd,drive=hdd0,bus=ide.1,rotation_rate=7200,serial=VMHDD0001
    -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22"
    -device virtio-vga "${DISPLAY_ARGS[@]}"
)
if (( ! INSTALLED )); then
    [[ -f "$ISO" ]] || die "no image at $ISO; run debian/live/build.sh first"
    args+=(
        -device qemu-xhci
        -drive "if=none,id=stick,format=raw,readonly=on,file=$ISO"
        -device usb-storage,drive=stick,removable=on,bootindex=0
    )
fi

exec qemu-system-x86_64 "${args[@]}"
