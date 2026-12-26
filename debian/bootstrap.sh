#!/usr/bin/env bash
# Install Debian onto a new machine from a Debian live USB, with debootstrap.
#
# Run as root on the live system, from a copy of this repo. ERASES every disk
# it is given. The usual way in is the /new-machine skill, which surveys the
# disks over SSH, works out a layout with you, and builds the command line.
#
# OS disk (--disk), GPT, UEFI only:
#   p1  1 GiB   EFI system partition   /boot/efi   vfat
#   p2  2 GiB   /boot                  ext4        (GRUB can't read LUKS2)
#   p3  rest    LUKS2 -> cryptroot     /           ext4, plus a swapfile
#
# Each --data DISK:MOUNT gets one LUKS2 partition holding ext4, mounted at
# MOUNT (e.g. /home, /data, /var/lib/docker). It unlocks at boot from a key
# file in /etc/cryptsetup-keys.d on the encrypted root; the disk passphrase
# is added as a second key slot so it can still be opened if the OS disk
# dies. Mounts under /data or /home/<user> are chowned to the user. Data
# disks are `nofail`: if one is missing the system still boots, without it.
#
# Each --pool DISK joins the OS disk's root in one btrfs filesystem, so / and
# /home (subvolumes @ and @home) share the space of all those disks. Every
# member is LUKS2 with the same passphrase, asked for once at boot. Files are
# stored once and only metadata is mirrored: LOSING ANY ONE OF THESE DISKS
# LOSES THE WHOLE POOL. Swap is then compressed RAM (zram), since btrfs swap
# files don't suit a filesystem on several disks. Without --pool, / is ext4.
#
# Asks for the disk passphrase and the user's password up front, then runs
# unattended. Installs the GNOME desktop, firmware, NetworkManager, OpenSSH,
# and GRUB with shim (Secure Boot works). Copies this repo into the user's
# home and adds a GNOME autostart entry that runs debian/firstrun.sh
# (install.sh + update) in a terminal at first login.
#
# Usage:
#   sudo debian/bootstrap.sh --disk /dev/disk/by-id/nvme-... --hostname box \
#       --user matt [--fullname "Matt W"] [--data /dev/disk/by-id/ata-...:/data] \
#       [--pool /dev/disk/by-id/nvme-...] [--timezone America/Los_Angeles] \
#       [--swap 16G] [--worker yes|no] [--kernel stable|backports] \
#       [--kernel-args 'a=1 b=2'] [--dry-run]
#   sudo debian/bootstrap.sh --plan FILE [--dry-run]
#
# A plan file holds the same settings, one key=value per line (disk,
# hostname, user, fullname, data, pool, suite, timezone, locale, keymap, swap,
# worker, kernel, kernel_args; `data` and `pool` may repeat). Options after
# --plan override it.
#
# worker=yes|no answers install.sh's "is this a worker machine?" (reached
# over SSH: never sleeps on AC) ahead of time, so first login doesn't ask.
#
# kernel_args are added to every boot, through /etc/default/grub.d. An older
# kernel silently ignores module options it doesn't know, so the install
# warns if the newest installed kernel lacks one. kernel=backports installs
# the backports kernel next to the stable one, so it is there from the first
# boot (install.sh would otherwise add it at first login). Hardware that
# needs either is listed in debian/hardware-quirks.md.

set -euo pipefail

BOLD=$'\e[1m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; RESET=$'\e[0m'
say()  { printf '%s==>%s %s\n' "$BOLD" "$RESET" "$1"; }
ok()   { printf '%s ok%s   %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '%s warn%s %s\n' "$YELLOW" "$RESET" "$1"; }
die()  { printf '%serror%s %s\n' "$RED" "$RESET" "$1" >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET=/mnt/target
MIRROR=http://deb.debian.org/debian
BTRFS_OPTS=noatime,compress=zstd:1

DISK="" HOSTNAME_="" USERNAME="" FULLNAME=""
SUITE="" TIMEZONE="UTC" LOCALE="en_US.UTF-8" KEYMAP="us" SWAP="8G" WORKER=""
KERNEL="stable" KERNEL_ARGS=""
DATA=() POOL=() DRY_RUN=0 ASSUME_YES=0

usage() { sed -n '2,/^$/{s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit "${1:-0}"; }

set_opt() {
    # set_opt <key> <value> — one setting, from the command line or a plan.
    case "$1" in
        disk)      DISK="$2" ;;
        hostname)  HOSTNAME_="$2" ;;
        user)      USERNAME="$2" ;;
        fullname)  FULLNAME="$2" ;;
        data)      DATA+=("$2") ;;
        pool)      POOL+=("$2") ;;
        suite)     SUITE="$2" ;;
        timezone)  TIMEZONE="$2" ;;
        locale)    LOCALE="$2" ;;
        keymap)    KEYMAP="$2" ;;
        swap)      SWAP="$2" ;;
        worker)    WORKER="$2" ;;
        kernel)    KERNEL="$2" ;;
        kernel_args) KERNEL_ARGS="$2" ;;
        *)         return 1 ;;
    esac
}

load_plan() {
    # Read key=value lines; blank lines and # comments are skipped. Values
    # are taken literally: nothing in the file is executed.
    local file="$1" line key
    [[ -r "$file" ]] || die "cannot read plan file $file"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *=* ]] || die "$file: not key=value: $line"
        key="${line%%=*}"
        set_opt "$key" "${line#*=}" || die "$file: unknown key: $key"
    done <"$file"
}

parse_args() {
    while (( $# )); do
        case "$1" in
            --plan)      load_plan "$2"; shift ;;
            --disk)      DISK="$2"; shift ;;
            --hostname)  HOSTNAME_="$2"; shift ;;
            --user)      USERNAME="$2"; shift ;;
            --fullname)  FULLNAME="$2"; shift ;;
            --data)      DATA+=("$2"); shift ;;
            --pool)      POOL+=("$2"); shift ;;
            --suite)     SUITE="$2"; shift ;;
            --timezone)  TIMEZONE="$2"; shift ;;
            --locale)    LOCALE="$2"; shift ;;
            --keymap)    KEYMAP="$2"; shift ;;
            --swap)      SWAP="$2"; shift ;;
            --worker)    WORKER="$2"; shift ;;
            --kernel)    KERNEL="$2"; shift ;;
            --kernel-args) KERNEL_ARGS="$2"; shift ;;
            --dry-run)   DRY_RUN=1 ;;
            --yes)       ASSUME_YES=1 ;;
            -h|--help)   usage 0 ;;
            *)           die "unknown argument: $1 (see --help)" ;;
        esac
        shift
    done
}

# part <disk> <n> — partition device path (nvme0n1 -> nvme0n1p1, sda -> sda1).
part() { [[ "$1" =~ [0-9]$ ]] && echo "${1}p$2" || echo "$1$2"; }

# mapper name for a data mount: /var/lib/docker -> crypt-var-lib-docker
crypt_name() { local m="${1#/}"; echo "crypt-${m//\//-}"; }

# mapper name for the n-th --pool disk (from 0): cryptpool1, cryptpool2, ...
pool_name() { echo "cryptpool$(( $1 + 1 ))"; }

live_medium_disk() {
    local src
    src="$(findmnt -no SOURCE /run/live/medium 2>/dev/null || true)"
    if [[ -n "$src" ]]; then lsblk -no PKNAME "$src" 2>/dev/null | head -n1 || true; fi
}

check_disk() {
    # check_disk <path> — must be a whole, unmounted disk that isn't the USB.
    local d="$1" live
    [[ -b "$d" ]] || die "$d is not a block device"
    [[ "$(lsblk -dno TYPE "$d")" == disk ]] || die "$d is not a whole disk"
    if lsblk -no MOUNTPOINTS "$d" | grep -q .; then
        die "$d has mounted filesystems; unmount them first"
    fi
    if lsblk -no TYPE "$d" | grep -qE '^(crypt|lvm|raid)'; then
        die "$d has an open LUKS, LVM or RAID device on it; close it first"
    fi
    live="$(live_medium_disk)"
    if [[ -n "$live" && "$(basename "$d")" == "$live" ]]; then die "$d is the live USB"; fi
}

validate() {
    [[ $EUID -eq 0 ]] || die "run as root (sudo)"
    [[ -d /sys/firmware/efi ]] || die "not booted in UEFI mode; legacy BIOS is not supported"
    [[ -n "$DISK" ]]      || die "--disk is required"
    [[ -n "$HOSTNAME_" ]] || die "--hostname is required"
    [[ -n "$USERNAME" ]]  || die "--user is required"
    [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "bad user name: $USERNAME"
    [[ "$HOSTNAME_" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] || die "bad hostname: $HOSTNAME_"
    [[ "$SWAP" =~ ^(0|[0-9]+[MG])$ ]] || die "--swap must be 0 or like 8G / 512M"
    [[ "$WORKER" =~ ^(yes|no)?$ ]] || die "--worker must be yes or no"
    [[ "$KERNEL" =~ ^(stable|backports)$ ]] || die "--kernel must be stable or backports"
    # GRUB's config is a shell script, so no quotes, $ or other shell syntax.
    [[ "$KERNEL_ARGS" =~ ^[a-zA-Z0-9\ _.,:=@/^+-]*$ ]] || die "unsupported character in kernel args: $KERNEL_ARGS"
    [[ -e "/usr/share/zoneinfo/$TIMEZONE" ]] || die "unknown timezone: $TIMEZONE"
    if [[ -z "$SUITE" ]]; then
        SUITE="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
        [[ -n "$SUITE" ]] || die "cannot tell the Debian release; pass --suite"
    fi

    DISK="$(readlink -f "$DISK")"
    check_disk "$DISK"

    local seen=("$DISK") spec dev mnt s i
    for i in "${!POOL[@]}"; do
        dev="$(readlink -f "${POOL[$i]}")"
        check_disk "$dev"
        for s in "${seen[@]}"; do
            if [[ "$s" == "$dev" ]]; then die "$dev is used twice"; fi
        done
        seen+=("$dev")
        POOL[$i]="$dev"
    done
    for i in "${!DATA[@]}"; do
        spec="${DATA[$i]}"
        [[ "$spec" == *:/* ]] || die "--data must be DISK:/mount, got $spec"
        dev="$(readlink -f "${spec%%:*}")"; mnt="${spec#*:}"
        [[ "$mnt" =~ ^/[a-zA-Z0-9/_.-]+$ && "$mnt" != / && "$mnt" != /boot* ]] \
            || die "bad mount point for $dev: $mnt"
        if (( ${#POOL[@]} )) && [[ "${mnt%/}" == /home ]]; then
            die "with --pool, /home is part of the pool; it can't also be a --data disk"
        fi
        check_disk "$dev"
        for s in "${seen[@]}"; do
            if [[ "$s" == "$dev" ]]; then die "$dev is used twice"; fi
        done
        seen+=("$dev")
        DATA[$i]="$dev:${mnt%/}"
    done
}

show_plan() {
    say "plan"
    printf '  Debian %s, hostname %s, user %s, %s, %s, keymap %s, swap %s\n' \
        "$SUITE" "$HOSTNAME_" "$USERNAME" "$TIMEZONE" "$LOCALE" "$KEYMAP" "$SWAP"
    printf '  worker machine: %s\n' "${WORKER:-ask at first login}"
    printf '  kernel: %s, extra arguments: %s\n' "$KERNEL" "${KERNEL_ARGS:-none}"
    local rest="LUKS / (rest)" spec dev
    if (( ${#POOL[@]} )); then rest="LUKS btrfs pool: / and /home (rest)"; fi
    printf '\n  %sERASE%s %s -> EFI 1G, /boot 2G, %s\n' "$RED" "$RESET" "$DISK" "$rest"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL "$DISK" | sed 's/^/    /'
    for dev in "${POOL[@]}"; do
        printf '\n  %sERASE%s %s -> LUKS btrfs pool: / and /home\n' "$RED" "$RESET" "$dev"
        lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL "$dev" | sed 's/^/    /'
    done
    if (( ${#POOL[@]} )); then
        echo
        warn "the pool stores files once: losing any one of its $(( ${#POOL[@]} + 1 )) disks loses all of / and /home"
    fi
    for spec in "${DATA[@]}"; do
        printf '\n  %sERASE%s %s -> LUKS %s\n' "$RED" "$RESET" "${spec%%:*}" "${spec#*:}"
        lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL "${spec%%:*}" | sed 's/^/    /'
    done
    echo
}

confirm() {
    (( ASSUME_YES )) && return
    local reply
    read -rp "Type ERASE to wipe the disks above and install: " reply
    [[ "$reply" == ERASE ]] || die "aborted; nothing was changed"
}

read_secret() {
    # read_secret <prompt> <min-length> — prompt twice, print to stdout.
    local a b
    while :; do
        read -rsp "$1: " a; echo >&2
        read -rsp "Again: " b; echo >&2
        if [[ "$a" != "$b" ]]; then warn "they don't match" >&2; continue; fi
        if (( ${#a} < $2 )); then warn "at least $2 characters" >&2; continue; fi
        printf '%s' "$a"; return
    done
}

live_deps() {
    say "live system tools"
    local need=() p
    local pkgs=(debootstrap cryptsetup gdisk dosfstools e2fsprogs)
    if (( ${#POOL[@]} )); then pkgs+=(btrfs-progs); fi
    for p in "${pkgs[@]}"; do
        dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || need+=("$p")
    done
    if (( ${#need[@]} )); then
        apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}"
    fi
    ok "debootstrap, cryptsetup, sgdisk, mkfs ready"
}

OPENED=()
cleanup() {
    set +e
    if mountpoint -q "$TARGET"; then umount -R "$TARGET" 2>/dev/null || umount -lR "$TARGET"; fi
    local n
    for n in "${OPENED[@]}"; do cryptsetup close "$n" 2>/dev/null; done
}

wipe() {
    wipefs -aq "$1"
    sgdisk --zap-all "$1" >/dev/null
}

settle() { partx -u "$1" 2>/dev/null || true; udevadm settle; }

setup_os_disk() {
    say "partitioning $DISK"
    wipe "$DISK"
    sgdisk -n1:0:+1G -t1:EF00 -c1:EFI \
           -n2:0:+2G -t2:8300 -c2:boot \
           -n3:0:0   -t3:8309 -c3:cryptroot "$DISK" >/dev/null
    settle "$DISK"
    ESP="$(part "$DISK" 1)"; BOOT="$(part "$DISK" 2)"; LUKS="$(part "$DISK" 3)"
    ok "$ESP EFI, $BOOT /boot, $LUKS LUKS"

    say "encrypting $LUKS"
    printf '%s' "$PASSPHRASE" | cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$LUKS"
    printf '%s' "$PASSPHRASE" | cryptsetup open --key-file=- "$LUKS" cryptroot
    OPENED+=(cryptroot)
    ok "opened /dev/mapper/cryptroot"

    mkfs.vfat -F32 -n EFI "$ESP" >/dev/null
    mkfs.ext4 -qF -L boot "$BOOT"
    mkdir -p "$TARGET"
    if (( ${#POOL[@]} )); then
        setup_pool
    else
        mkfs.ext4 -qF -L root /dev/mapper/cryptroot
        mount /dev/mapper/cryptroot "$TARGET"
    fi
    ok "filesystems created"

    mkdir -p "$TARGET/boot"; mount "$BOOT" "$TARGET/boot"
    mkdir -p "$TARGET/boot/efi"; mount "$ESP" "$TARGET/boot/efi"
    ok "mounted at $TARGET"
}

setup_pool() {
    # One btrfs filesystem over cryptroot and every --pool disk, mounted at
    # $TARGET with @ as / and @home as /home.
    local i dev name luks members=(/dev/mapper/cryptroot)
    for i in "${!POOL[@]}"; do
        dev="${POOL[$i]}"; name="$(pool_name "$i")"
        say "pool disk $dev"
        wipe "$dev"
        sgdisk -n1:0:0 -t1:8309 -c1:"$name" "$dev" >/dev/null
        settle "$dev"
        luks="$(part "$dev" 1)"
        printf '%s' "$PASSPHRASE" | cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$luks"
        printf '%s' "$PASSPHRASE" | cryptsetup open --key-file=- "$luks" "$name"
        OPENED+=("$name")
        members+=("/dev/mapper/$name")
        ok "opened /dev/mapper/$name"
    done
    mkfs.btrfs -qf -L root -d single -m raid1 "${members[@]}"
    udevadm settle
    mount /dev/mapper/cryptroot "$TARGET"
    btrfs subvolume create "$TARGET/@" >/dev/null
    btrfs subvolume create "$TARGET/@home" >/dev/null
    umount "$TARGET"
    mount -o "$BTRFS_OPTS,subvol=@" /dev/mapper/cryptroot "$TARGET"
    mkdir -p "$TARGET/home"
    mount -o "$BTRFS_OPTS,subvol=@home" /dev/mapper/cryptroot "$TARGET/home"
    ok "btrfs pool over ${#members[@]} disks"
}

run_debootstrap() {
    say "debootstrap $SUITE (several minutes)"
    debootstrap --arch amd64 --components=main,contrib,non-free,non-free-firmware \
        "$SUITE" "$TARGET" "$MIRROR" >/var/log/bootstrap-debootstrap.log 2>&1 \
        || die "debootstrap failed; see /var/log/bootstrap-debootstrap.log"
    ok "base system in $TARGET"
}

setup_data_disks() {
    (( ${#DATA[@]} )) || return 0
    install -d -m 0700 "$TARGET/etc/cryptsetup-keys.d"
    local spec dev mnt name luks key label pass
    pass="$(umask 077; mktemp -p /run)"
    printf '%s' "$PASSPHRASE" >"$pass"
    for spec in "${DATA[@]}"; do
        dev="${spec%%:*}"; mnt="${spec#*:}"; name="$(crypt_name "$mnt")"
        say "data disk $dev -> $mnt"
        wipe "$dev"
        sgdisk -n1:0:0 -t1:8309 -c1:"$name" "$dev" >/dev/null
        settle "$dev"
        luks="$(part "$dev" 1)"
        key="$TARGET/etc/cryptsetup-keys.d/$name.key"
        (umask 077; head -c 64 /dev/urandom >"$key")
        cryptsetup luksFormat --type luks2 --batch-mode --key-file "$key" "$luks"
        cryptsetup luksAddKey --key-file "$key" "$luks" "$pass"
        cryptsetup open --key-file "$key" "$luks" "$name"
        OPENED+=("$name")
        label="${name#crypt-}"
        mkfs.ext4 -qF -L "${label:0:16}" "/dev/mapper/$name"
        mkdir -p "$TARGET$mnt"; mount "/dev/mapper/$name" "$TARGET$mnt"
        ok "$luks unlocks with /etc/cryptsetup-keys.d/$name.key or the disk passphrase"
    done
    rm -f "$pass"
}

uuid() { blkid -s UUID -o value "$1"; }

write_config() {
    say "configuring the new system"
    echo "$HOSTNAME_" >"$TARGET/etc/hostname"
    cat >"$TARGET/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	$HOSTNAME_
::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF

    rm -f "$TARGET/etc/apt/sources.list"
    cat >"$TARGET/etc/apt/sources.list.d/debian.sources" <<EOF
Types: deb
URIs: $MIRROR
Suites: $SUITE $SUITE-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: $SUITE-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

    {
        echo "# <file system> <mount point> <type> <options> <dump> <pass>"
        if (( ${#POOL[@]} )); then
            echo "UUID=$(uuid /dev/mapper/cryptroot) / btrfs $BTRFS_OPTS,subvol=@ 0 0"
            echo "UUID=$(uuid /dev/mapper/cryptroot) /home btrfs $BTRFS_OPTS,subvol=@home 0 0"
        else
            echo "UUID=$(uuid /dev/mapper/cryptroot) / ext4 errors=remount-ro 0 1"
        fi
        echo "UUID=$(uuid "$BOOT") /boot ext4 defaults 0 2"
        echo "UUID=$(uuid "$ESP") /boot/efi vfat umask=0077 0 1"
        if [[ "$SWAP" != 0 ]] && ! (( ${#POOL[@]} )); then echo "/swapfile none swap sw 0 0"; fi
        local spec mnt name
        for spec in "${DATA[@]}"; do
            mnt="${spec#*:}"; name="$(crypt_name "$mnt")"
            echo "UUID=$(uuid "/dev/mapper/$name") $mnt ext4 defaults,nofail,x-systemd.device-timeout=30s 0 2"
        done
    } >"$TARGET/etc/fstab"

    {
        echo "# <target name> <source device> <key file> <options>"
        local spec dev mnt name i
        if (( ${#POOL[@]} )); then
            # The initramfs has to open every member before it can mount /.
            # The same third field on each line makes decrypt_keyctl ask once.
            # x-initrd.attach: without it systemd tries to close the members
            # at shutdown while / is still on them, and can hang there.
            local opts="pool luks,discard,initramfs,x-initrd.attach,keyscript=decrypt_keyctl"
            echo "cryptroot UUID=$(uuid "$LUKS") $opts"
            for i in "${!POOL[@]}"; do
                echo "$(pool_name "$i") UUID=$(uuid "$(part "${POOL[$i]}" 1)") $opts"
            done
        else
            echo "cryptroot UUID=$(uuid "$LUKS") none luks,discard"
        fi
        for spec in "${DATA[@]}"; do
            dev="${spec%%:*}"; mnt="${spec#*:}"; name="$(crypt_name "$mnt")"
            echo "$name UUID=$(uuid "$(part "$dev" 1)") /etc/cryptsetup-keys.d/$name.key luks,discard,nofail"
        done
    } >"$TARGET/etc/crypttab"
    chmod 0600 "$TARGET/etc/crypttab"

    if (( ${#POOL[@]} )); then
        # Written even for --swap 0, to override the package's default.
        local mib="${SWAP%[MG]}"
        if [[ "$SWAP" == *G ]]; then mib=$(( mib * 1024 )); fi
        if [[ "$SWAP" == 0 ]]; then
            echo "# no swap (--swap 0)" >"$TARGET/etc/systemd/zram-generator.conf"
        else
            printf '[zram0]\nzram-size = min(ram / 2, %s)\n' "$mib" \
                >"$TARGET/etc/systemd/zram-generator.conf"
        fi
    elif [[ "$SWAP" != 0 ]]; then
        fallocate -l "$SWAP" "$TARGET/swapfile"
        chmod 0600 "$TARGET/swapfile"
        mkswap -q "$TARGET/swapfile"
    fi

    ln -sf "/usr/share/zoneinfo/$TIMEZONE" "$TARGET/etc/localtime"
    echo "$TIMEZONE" >"$TARGET/etc/timezone"
    cat >"$TARGET/etc/default/keyboard" <<EOF
XKBMODEL="pc105"
XKBLAYOUT="$KEYMAP"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
EOF
    rm -f "$TARGET/etc/resolv.conf"
    cp -L /etc/resolv.conf "$TARGET/etc/resolv.conf"
    ok "hostname, apt sources, fstab, crypttab, swap, timezone, keyboard"
}

bind_mounts() {
    local d
    for d in dev sys; do
        mount --rbind "/$d" "$TARGET/$d"; mount --make-rslave "$TARGET/$d"
    done
    mount -t proc proc "$TARGET/proc"
    mount -t tmpfs tmpfs "$TARGET/run"
}

in_target() { chroot "$TARGET" /usr/bin/env DEBIAN_FRONTEND=noninteractive LC_ALL=C "$@"; }

install_backports_kernel() {
    # Same source file as install_backports in provision.sh, which then skips it.
    say "backports kernel"
    echo "deb $MIRROR $SUITE-backports main contrib non-free non-free-firmware" \
        >"$TARGET/etc/apt/sources.list.d/$SUITE-backports.list"
    in_target apt-get update -qq
    in_target apt-get install -y -q -t "$SUITE-backports" linux-image-amd64 \
        >>/var/log/bootstrap-apt.log 2>&1 \
        || die "backports kernel install failed; see /var/log/bootstrap-apt.log"
    ok "installed next to the stable kernel; GRUB boots the newest"
}

write_kernel_args() {
    # Must run before update-grub.
    [[ -n "$KERNEL_ARGS" ]] || return 0
    install -d "$TARGET/etc/default/grub.d"
    cat >"$TARGET/etc/default/grub.d/workstation.cfg" <<EOF
# Written by debian/bootstrap.sh (kernel_args). Run update-grub after editing.
GRUB_CMDLINE_LINUX="\$GRUB_CMDLINE_LINUX $KERNEL_ARGS"
EOF
    ok "kernel arguments: $KERNEL_ARGS"

    # Kernels ignore unknown module options without failing, so check that
    # the one GRUB will boot knows each <module>.<option>=.
    local kver arg mod opt parms
    kver="$(ls "$TARGET/lib/modules" | sort -V | tail -n1)"
    for arg in $KERNEL_ARGS; do
        [[ "$arg" =~ ^([a-zA-Z0-9_-]+)\.([a-zA-Z0-9_]+)(=|$) ]] || continue
        mod="${BASH_REMATCH[1]}"; opt="${BASH_REMATCH[2]}"
        parms="$(in_target modinfo -k "$kver" -F parm "$mod" 2>/dev/null)" || continue
        if grep -q "^$opt:" <<<"$parms"; then
            ok "kernel $kver supports $mod.$opt"
        else
            warn "kernel $kver has no $mod.$opt: IT WILL BE IGNORED (try kernel=backports)"
        fi
    done
}

install_system() {
    say "installing kernel, firmware, GNOME (the long part)"
    local pkgs=(
        linux-image-amd64 firmware-linux firmware-iwlwifi firmware-realtek
        firmware-sof-signed intel-microcode amd64-microcode
        cryptsetup cryptsetup-initramfs
        grub-efi-amd64 grub-efi-amd64-signed shim-signed efibootmgr
        locales console-setup keyboard-configuration sudo
        network-manager openssh-server task-gnome-desktop gnome-terminal
        git curl ca-certificates
    )
    if (( ${#POOL[@]} )); then
        # keyutils: keyctl, for decrypt_keyctl in the initramfs.
        pkgs+=(btrfs-progs keyutils systemd-zram-generator)
    fi
    in_target apt-get update -qq
    # Debian 13 split the boot-time unlocking of crypttab entries (the data
    # disks) out of systemd; older releases have it built in.
    if in_target apt-cache show systemd-cryptsetup >/dev/null 2>&1; then
        pkgs+=(systemd-cryptsetup)
    fi
    in_target apt-get install -y -q "${pkgs[@]}" >/var/log/bootstrap-apt.log 2>&1 \
        || die "package install failed; see /var/log/bootstrap-apt.log"
    ok "packages installed"
    if [[ "$KERNEL" == backports ]]; then install_backports_kernel; fi

    sed -i "s/^# *\($LOCALE \)/\1/" "$TARGET/etc/locale.gen"
    grep -q "^$LOCALE " "$TARGET/etc/locale.gen" || die "locale $LOCALE not in /etc/locale.gen"
    in_target locale-gen >/dev/null
    in_target update-locale "LANG=$LOCALE"
    ok "locale $LOCALE"

    say "bootloader"
    write_kernel_args
    in_target update-initramfs -u -k all >/dev/null
    in_target grub-install --target=x86_64-efi --efi-directory=/boot/efi \
        --bootloader-id=debian >/dev/null
    # Also install to the fallback path: some firmware drops NVRAM entries.
    in_target grub-install --target=x86_64-efi --efi-directory=/boot/efi \
        --removable --no-nvram >/dev/null
    in_target update-grub >/dev/null 2>&1
    ok "GRUB (shim) installed, initramfs unlocks /"
}

repo_dest() {
    # ~/dev/github.com/<org>/<repo> when origin is on GitHub, else ~/workstation.
    local url
    url="$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null || true)"
    if [[ "$url" =~ github\.com[:/]([^/]+)/([^/]+)$ ]]; then
        echo "dev/github.com/${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
    else
        echo workstation
    fi
}

setup_user() {
    say "user $USERNAME"
    in_target useradd -m -s /bin/bash -G sudo -c "$FULLNAME" "$USERNAME"
    printf '%s:%s\n' "$USERNAME" "$USER_PASSWORD" | chroot "$TARGET" chpasswd
    in_target passwd -l root >/dev/null
    ok "$USERNAME in sudo; root login locked"

    local home="/home/$USERNAME" rel dest spec mnt
    rel="$(repo_dest)"; dest="$home/$rel"
    mkdir -p "$TARGET$(dirname "$dest")"
    cp -a "$REPO_DIR" "$TARGET$dest"
    install -d "$TARGET$home/.config/autostart"
    cat >"$TARGET$home/.config/autostart/workstation-firstrun.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Workstation first run
Exec=gnome-terminal --wait -- $dest/debian/firstrun.sh
NoDisplay=true
X-GNOME-Autostart-enabled=true
EOF
    # Skip GNOME's first-login setup and its "Welcome" dialog, which would
    # otherwise cover the first-run terminal.
    echo yes >"$TARGET$home/.config/gnome-initial-setup-done"
    if [[ -n "$WORKER" ]]; then
        install -d "$TARGET$home/.config/workstation"
        echo "worker=$WORKER" >"$TARGET$home/.config/workstation/machine"
    fi
    install -d "$TARGET/etc/dconf/profile" "$TARGET/etc/dconf/db/local.d"
    printf 'user-db:user\nsystem-db:local\n' >"$TARGET/etc/dconf/profile/user"
    printf "[org/gnome/shell]\nwelcome-dialog-last-shown-version='999'\n" \
        >"$TARGET/etc/dconf/db/local.d/00-workstation"
    in_target dconf update
    in_target chown -R "$USERNAME:$USERNAME" "$home"
    ok "repo at ~/$rel; first login runs debian/firstrun.sh"

    for spec in "${DATA[@]}"; do
        mnt="${spec#*:}"
        if [[ "$mnt" == /data* || "$mnt" == "$home"/* ]]; then
            in_target chown "$USERNAME:$USERNAME" "$mnt"
            ok "$mnt owned by $USERNAME"
        fi
    done
}

main() {
    parse_args "$@"
    validate
    show_plan
    if (( DRY_RUN )); then ok "dry run: checks passed, nothing changed"; exit 0; fi
    confirm

    PASSPHRASE="$(read_secret "Disk encryption passphrase (typed at every boot)" 8)"
    USER_PASSWORD="$(read_secret "Password for $USERNAME" 1)"

    live_deps
    trap cleanup EXIT
    setup_os_disk
    run_debootstrap
    setup_data_disks
    write_config
    bind_mounts
    install_system
    setup_user

    say "unmounting"
    cleanup
    trap - EXIT
    printf '\n%sDone.%s Remove the USB and reboot. Enter the disk passphrase,\n' "$BOLD" "$RESET"
    printf 'log in as %s, and a terminal opens to run install.sh.\n' "$USERNAME"
}

main "$@"
