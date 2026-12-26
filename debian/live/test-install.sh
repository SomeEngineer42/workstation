#!/usr/bin/env bash
# End-to-end test of debian/bootstrap.sh: boot the live image in QEMU/KVM
# and run a real, unattended install onto three blank virtual disks (NVMe
# as the OS disk, an SSD as /home, a spinning disk as /data). With --pool the
# SSD joins the NVMe in a btrfs pool instead. Needs no root
# and nobody at the keyboard; takes about 10 minutes.
#
# The files in your working tree are laid over the image's copy of the repo
# first, so this tests uncommitted changes to bootstrap.sh and survey.sh
# without rebuilding the image.
#
# How it gets in: the image's kernel is booted directly with one extra
# argument, and QEMU hands systemd a throwaway unit (fw_cfg credentials)
# that runs the test as root and powers off. Nothing in the image is
# test-specific.
#
# Afterwards, boot what it installed:
#   debian/live/test-vm.sh --installed
# Disk passphrase: vm-test-passphrase   Login: tester / testpw
#
# Usage: debian/live/test-install.sh [--pool] [--iso FILE]

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ISO="$REPO_DIR/build/workstation-live.iso"
VM_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/workstation-live-vm"
T="$VM_DIR/test"
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS=/usr/share/OVMF/OVMF_VARS_4M.fd

SSD_LINE='data=/dev/disk/by-id/$(byid VMSSD0001):/home'

die() { printf '\e[31merror\e[0m %s\n' "$1" >&2; exit 1; }

while (( $# )); do
    case "$1" in
        --iso)     ISO="$2"; shift ;;
        --pool)    SSD_LINE='pool=/dev/disk/by-id/$(byid VMSSD0001)' ;;
        -h|--help) sed -n '2,/^$/{s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit 0 ;;
        *)         die "unknown argument: $1" ;;
    esac
    shift
done

command -v qemu-system-x86_64 >/dev/null || die "install qemu-system-x86"
command -v 7z >/dev/null || die "install 7zip (used to read the kernel out of the image)"
[[ -r "$OVMF_CODE" ]] || die "install ovmf"
[[ -w /dev/kvm ]] || die "no access to /dev/kvm; add yourself to the kvm group"
[[ -f "$ISO" ]] || die "no image at $ISO; run debian/live/build.sh first"

rm -rf "$VM_DIR"
mkdir -p "$T"
cp "$OVMF_VARS" "$VM_DIR/vars.fd"
qemu-img create -q -f qcow2 "$VM_DIR/nvme.qcow2" 64G
qemu-img create -q -f qcow2 "$VM_DIR/ssd.qcow2" 128G
qemu-img create -q -f qcow2 "$VM_DIR/hdd.qcow2" 500G

(cd "$T" && 7z x -y "$ISO" live/vmlinuz live/initrd.img >/dev/null)
(cd "$REPO_DIR" && git ls-files -co --exclude-standard -z | tar --null -T - -cf "$T/repo.tar")

cat >"$T/t.service" <<'EOF'
[Unit]
Description=Workstation installer end-to-end test
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash /sys/firmware/qemu_fw_cfg/by_name/opt/wstest/raw
TimeoutStartSec=infinity
EOF

# Runs as root in the live system. ttyS1 has no login prompt on it, so it is
# a clean channel back to the host.
cat >"$T/in-vm.sh" <<'EOF'
exec >/dev/ttyS1 2>&1
echo "TEST-BEGIN"
R=/opt/workstation
tar -xf /sys/firmware/qemu_fw_cfg/by_name/opt/wsrepo/raw -C "$R"
for _ in $(seq 1 30); do curl -s -m 5 -o /dev/null https://deb.debian.org && break; sleep 2; done
"$R/debian/survey.sh"
byid() { ls /dev/disk/by-id/ | grep "$1" | grep -v -- -part | head -n1; }
install -d /run/workstation
cat >/run/workstation/plan <<PLAN
disk=/dev/disk/by-id/$(byid VMNVME0001)
hostname=vmtest
user=tester
fullname=Test User
timezone=America/New_York
swap=2G
kernel=backports
kernel_args=nvme.quirks=2646:5008:simple_suspend
@SSD_LINE@
data=/dev/disk/by-id/$(byid VMHDD0001):/data
PLAN
"$R/debian/bootstrap.sh" --dry-run --plan /run/workstation/plan
echo "TEST-DRYRUN-RC=$?"
printf 'ERASE\nvm-test-passphrase\nvm-test-passphrase\ntestpw\ntestpw\n' \
    | "$R/debian/bootstrap.sh" --plan /run/workstation/plan
rc=$?
echo "TEST-INSTALL-RC=$rc"
if [ "$rc" -ne 0 ]; then
    for f in /var/log/bootstrap-*.log; do echo "--- end of $f"; tail -n 40 "$f"; done
fi
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,PARTLABEL
echo "TEST-END"
sync
systemctl poweroff
EOF

sed -i "s|@SSD_LINE@|$SSD_LINE|" "$T/in-vm.sh"

echo "Installing in a VM; this takes about 10 minutes. Log: $T/install.log"
timeout 3600 qemu-system-x86_64 \
    -enable-kvm -machine q35 -cpu host -smp 4 -m 6G -no-reboot \
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" \
    -drive "if=pflash,format=raw,file=$VM_DIR/vars.fd" \
    -drive "if=none,id=nvme0,format=qcow2,file=$VM_DIR/nvme.qcow2" \
    -device nvme,drive=nvme0,serial=VMNVME0001 \
    -drive "if=none,id=ssd0,format=qcow2,file=$VM_DIR/ssd.qcow2" \
    -device ide-hd,drive=ssd0,bus=ide.0,rotation_rate=1,serial=VMSSD0001 \
    -drive "if=none,id=hdd0,format=qcow2,file=$VM_DIR/hdd.qcow2" \
    -device ide-hd,drive=hdd0,bus=ide.1,rotation_rate=7200,serial=VMHDD0001 \
    -nic user,model=virtio-net-pci \
    -device qemu-xhci \
    -drive "if=none,id=stick,format=raw,readonly=on,file=$ISO" \
    -device usb-storage,drive=stick,removable=on \
    -kernel "$T/live/vmlinuz" -initrd "$T/live/initrd.img" \
    -append "boot=live components noeject console=ttyS0 console=tty0 systemd.wants=t.service" \
    -fw_cfg "name=opt/io.systemd.credentials/systemd.extra-unit.t.service,file=$T/t.service" \
    -fw_cfg "name=opt/wstest,file=$T/in-vm.sh" \
    -fw_cfg "name=opt/wsrepo,file=$T/repo.tar" \
    -serial "file:$T/console.log" -serial "file:$T/install.log" \
    -device virtio-vga -display none -monitor none || true

if grep -aq "TEST-DRYRUN-RC=0" "$T/install.log" && grep -aq "TEST-INSTALL-RC=0" "$T/install.log" \
    && grep -aq "supports nvme.quirks" "$T/install.log"; then
    printf '\e[32mPASS\e[0m install finished. Boot it: debian/live/test-vm.sh --installed\n'
    echo "Disk passphrase: vm-test-passphrase   Login: tester / testpw"
else
    grep -a "TEST-" "$T/install.log" || true
    die "install failed; see $T/install.log"
fi
