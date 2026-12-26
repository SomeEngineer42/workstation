#!/usr/bin/env bash
# Build the workstation live USB image: a small Debian live system that
# boots straight into Claude Code running the /new-machine skill.
#
# The image holds:
#   - Claude Code, from Anthropic's signed apt repository
#   - a copy of this repo at /opt/workstation (refreshed with git pull at boot)
#   - the installer's tools: debootstrap, cryptsetup, sgdisk, smartctl
#   - sway with one terminal, and Firefox so Claude's sign-in page can open
#   - Wi-Fi and graphics firmware, NetworkManager (nmtui for Wi-Fi)
#   - OpenSSH with password logins off; your public keys are authorized so
#     you can also drive it from another machine (--no-ssh-keys leaves them out)
#   - your user name, full name and timezone as defaults for the new machine
#
# No passwords, tokens or Wi-Fi keys go into the image.
#
# Uncommitted changes in the working tree are included, so you can test
# before committing. Needs about 10 GB under /var/tmp and takes 10 to 20
# minutes the first time; later builds reuse the package cache.
#
# Usage:
#   sudo debian/live/build.sh [--no-ssh-keys] [--suite trixie]
#       [--user NAME] [--fullname "Full Name"] [--timezone Area/City]
#       [--authorized-keys FILE]
# The last four default to whoever runs sudo: their login, name, timezone
# and ~/.ssh/*.pub.
# Then:
#   debian/live/test-vm.sh                   try it in a virtual machine
#   sudo debian/live/write-usb.sh /dev/sdX   write it to a stick

set -euo pipefail

BOLD=$'\e[1m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; RESET=$'\e[0m'
say()  { printf '%s==>%s %s\n' "$BOLD" "$RESET" "$1"; }
ok()   { printf '%s ok%s   %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '%s warn%s %s\n' "$YELLOW" "$RESET" "$1"; }
die()  { printf '%serror%s %s\n' "$RED" "$RESET" "$1" >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="${WORKSTATION_LIVE_WORK:-/var/tmp/workstation-live}"
OUT="$REPO_DIR/build/workstation-live.iso"
SUITE=trixie
SSH_KEYS=1
CONFIG_ONLY=0
BUILD_USER="${SUDO_USER:-$(id -un)}"
DEF_USER="" FULLNAME="" TIMEZONE="" KEYS_FILE=""
CLAUDE_KEY_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE

while (( $# )); do
    case "$1" in
        --no-ssh-keys) SSH_KEYS=0 ;;
        --suite)       SUITE="$2"; shift ;;
        --user)        DEF_USER="$2"; shift ;;
        --fullname)    FULLNAME="$2"; shift ;;
        --timezone)    TIMEZONE="$2"; shift ;;
        --authorized-keys) KEYS_FILE="$2"; shift ;;
        --config-only) CONFIG_ONLY=1 ;;   # write the live-build config, don't build
        -h|--help)     sed -n '2,/^$/{s/^# \{0,1\}//;p}' "${BASH_SOURCE[0]}"; exit 0 ;;
        *)             die "unknown argument: $1 (see --help)" ;;
    esac
    shift
done

BUILD_HOME="$(getent passwd "$BUILD_USER" | cut -d: -f6)"
: "${DEF_USER:=$BUILD_USER}"
: "${FULLNAME:=$(getent passwd "$DEF_USER" | cut -d: -f5 | cut -d, -f1)}"
: "${TIMEZONE:=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone)}"
[[ -z "$KEYS_FILE" || -r "$KEYS_FILE" ]] || die "cannot read $KEYS_FILE"

if (( ! CONFIG_ONLY )); then
    [[ $EUID -eq 0 ]] || die "run as root (sudo)"
    if ! command -v lb >/dev/null; then
        say "installing live-build"
        apt-get install -y live-build
    fi
fi

say "live-build config in $WORK"
mkdir -p "$WORK"
cd "$WORK"
if [[ -d .build ]]; then lb clean >/dev/null; fi
rm -rf config

lb config \
    --distribution "$SUITE" \
    --architectures amd64 \
    --archive-areas "main contrib non-free non-free-firmware" \
    --binary-images iso-hybrid \
    --debian-installer none \
    --memtest none \
    --firmware-chroot false \
    --firmware-binary false \
    --apt-indices false \
    --chroot-squashfs-compression-type zstd \
    --image-name workstation-live \
    --iso-volume WORKSTATION \
    --iso-application "Workstation installer" \
    --bootappend-live "boot=live components quiet noeject locales=en_US.UTF-8 keyboard-layouts=us timezone=$TIMEZONE" \
    >/dev/null

# live-build's boot menu waits for Enter forever. Boot the first entry
# after 3 seconds so the stick needs no keypress.
grub_templates="${LIVE_BUILD:-/usr/share/live/build}/bootloaders/grub-pc"
[[ -d "$grub_templates" ]] || die "live-build's GRUB templates are not at $grub_templates"
mkdir -p config/bootloaders
cp -a "$grub_templates" config/bootloaders/grub-pc
printf '\nset timeout=3\n' >>config/bootloaders/grub-pc/config.cfg

cat >config/package-lists/workstation.list.chroot <<'EOF'
# getting online
network-manager
systemd-timesyncd
firmware-linux
firmware-misc-nonfree
firmware-iwlwifi
firmware-realtek
firmware-atheros
firmware-brcm80211
firmware-mediatek
intel-microcode
amd64-microcode
openssh-server
curl
ca-certificates
git
gpg

# the installer's tools (debian/bootstrap.sh, debian/survey.sh)
debootstrap
cryptsetup
gdisk
dosfstools
e2fsprogs
btrfs-progs
parted
smartmontools
nvme-cli
pciutils
usbutils
dmidecode
mokutil
efibootmgr

# one terminal, and a browser for Claude's sign-in page
sway
swaybg
foot
firefox-esr
xdg-utils
wl-clipboard
libgl1-mesa-dri
dbus-user-session
fonts-dejavu

# comfort
sudo
locales
less
nano
rsync
bash-completion
EOF

# Claude Code comes from Anthropic's apt repo, added in a hook so the key's
# fingerprint is checked before anything is installed from it.
cat >config/hooks/normal/5000-claude-code.hook.chroot <<EOF
#!/bin/sh
set -e
install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://downloads.claude.ai/keys/claude-code.asc -o /etc/apt/keyrings/claude-code.asc
fpr="\$(gpg --show-keys --with-colons /etc/apt/keyrings/claude-code.asc \\
    | awk -F: '\$1=="pub"{p=1} \$1=="fpr"&&p{print \$10; p=0}')"
if [ "\$fpr" != "$CLAUDE_KEY_FPR" ]; then
    echo "unexpected Claude Code signing key: \$fpr" >&2
    exit 1
fi
echo "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" \\
    >/etc/apt/sources.list.d/claude-code.list
apt-get update
apt-get install -y claude-code
command -v claude
EOF
chmod +x config/hooks/normal/5000-claude-code.hook.chroot

ROOT="$WORK/config/includes.chroot_after_packages"
mkdir -p "$ROOT"

say "copying this repo into the image"
install -d "$ROOT/opt"
git clone -q "$REPO_DIR" "$ROOT/opt/workstation"
# Lay the working tree over the clone so uncommitted work is included.
git -C "$REPO_DIR" ls-files -co --exclude-standard -z \
    | tar -C "$REPO_DIR" --null -T - --ignore-failed-read -c 2>/dev/null \
    | tar -C "$ROOT/opt/workstation" -x
fetch="$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null || true)"
push="$(git -C "$REPO_DIR" remote get-url --push origin 2>/dev/null || true)"
if [[ "$fetch" =~ ^git@github\.com:(.+)$ ]]; then
    # Pull over https (no key on the stick), push over ssh as before.
    fetch="https://github.com/${BASH_REMATCH[1]}"
fi
if [[ -n "$fetch" ]]; then
    git -C "$ROOT/opt/workstation" remote set-url origin "$fetch"
    if [[ "$push" != "$fetch" ]]; then
        git -C "$ROOT/opt/workstation" remote set-url --push origin "$push"
    fi
fi
DIRTY=0
if [[ -n "$(git -C "$REPO_DIR" status --porcelain)" ]]; then
    DIRTY=1
    warn "uncommitted changes are included; this stick will not git pull at boot"
fi
ok "/opt/workstation at $(git -C "$REPO_DIR" log -1 --format=%h)"

install -d "$ROOT/usr/local/bin" "$ROOT/etc/workstation" "$ROOT/etc/profile.d" \
    "$ROOT/etc/ssh/sshd_config.d" "$ROOT/etc/skel/.config/sway" \
    "$ROOT/etc/skel/.config/foot" "$ROOT/etc/skel/.claude"
ln -s /opt/workstation/debian/live/workstation-live "$ROOT/usr/local/bin/workstation-live"

# Defaults the /new-machine skill offers for the new machine (plan format).
cat >"$ROOT/etc/workstation/defaults" <<EOF
user=$DEF_USER
fullname=$FULLNAME
timezone=$TIMEZONE
EOF
echo "$(date +%F) from $(git -C "$REPO_DIR" log -1 --format=%h)$( ((DIRTY)) && echo ' + uncommitted changes')" \
    >"$ROOT/etc/workstation/built"
# A stick built from uncommitted work is newer than the remote: don't pull.
if (( DIRTY )); then touch "$ROOT/etc/workstation/no-pull"; fi

# The repo is root-owned and the live user reads it.
printf '[safe]\n\tdirectory = /opt/workstation\n' >"$ROOT/etc/gitconfig"

echo "PasswordAuthentication no" >"$ROOT/etc/ssh/sshd_config.d/workstation.conf"
if (( SSH_KEYS )) && { [[ -n "$KEYS_FILE" ]] || compgen -G "$BUILD_HOME/.ssh/*.pub" >/dev/null; }; then
    install -d -m 0700 "$ROOT/etc/skel/.ssh"
    if [[ -n "$KEYS_FILE" ]]; then
        cp "$KEYS_FILE" "$ROOT/etc/skel/.ssh/authorized_keys"
    else
        cat "$BUILD_HOME"/.ssh/*.pub >"$ROOT/etc/skel/.ssh/authorized_keys"
    fi
    chmod 0600 "$ROOT/etc/skel/.ssh/authorized_keys"
    ok "authorized $(wc -l <"$ROOT/etc/skel/.ssh/authorized_keys") SSH public key(s) for the live user"
else
    warn "no SSH keys authorized; the stick can only be used at its own keyboard"
fi

# tty1 logs in by itself (live-config). Start sway there; if it can't start
# (no usable graphics), run the installer on the bare console instead.
cat >"$ROOT/etc/profile.d/workstation-live.sh" <<'EOF'
if [ "$(tty)" = /dev/tty1 ] && [ -z "${WORKSTATION_LIVE_STARTED:-}" ]; then
    export WORKSTATION_LIVE_STARTED=1
    export BROWSER=firefox-esr MOZ_ENABLE_WAYLAND=1 WLR_RENDERER_ALLOW_SOFTWARE=1
    if ! sway >/tmp/sway.log 2>&1; then
        echo "The graphical session could not start (see /tmp/sway.log)."
        echo "Claude's sign-in will show a link to open on another device."
        workstation-live
    fi
fi
EOF

cat >"$ROOT/etc/skel/.config/sway/config" <<'EOF'
set $mod Mod4
font pango:DejaVu Sans Mono 11
default_border pixel 2
output * bg #1d2021 solid_color
input * xkb_layout us

exec foot --title "Workstation installer" workstation-live

bindsym $mod+Return exec foot
bindsym $mod+Shift+q kill
bindsym $mod+f fullscreen
bindsym $mod+Left focus left
bindsym $mod+Right focus right
bindsym $mod+Up focus up
bindsym $mod+Down focus down
bindsym $mod+Shift+e exit

bar {
    position top
    status_command while echo "Super+arrows: switch window   Super+Shift+Q: close window   Super+Return: new terminal   $(date +%H:%M)"; do sleep 30; done
}
EOF

printf '[main]\nfont=DejaVu Sans Mono:size=13\n' >"$ROOT/etc/skel/.config/foot/foot.ini"

# Firefox is only there for the sign-in page: no first-run tabs or nags.
install -d "$ROOT/usr/lib/firefox-esr/distribution"
cat >"$ROOT/usr/lib/firefox-esr/distribution/policies.json" <<'EOF'
{
  "policies": {
    "OverrideFirstRunPage": "",
    "OverridePostUpdatePage": "",
    "DontCheckDefaultBrowser": true,
    "DisableTelemetry": true,
    "NoDefaultBookmarks": true
  }
}
EOF

# Let Claude run the read-only survey and the dry run, and save the plan,
# without a permission prompt each time. Anything else still asks.
cat >"$ROOT/etc/skel/.claude/settings.json" <<'EOF'
{
  "theme": "dark",
  "permissions": {
    "allow": [
      "Bash(sudo /opt/workstation/debian/survey.sh)",
      "Bash(sudo /opt/workstation/debian/bootstrap.sh --dry-run --plan /run/workstation/plan)",
      "Edit(//run/workstation/**)",
      "Read(//run/workstation/**)",
      "Read(//etc/workstation/**)",
      "Read(//var/log/bootstrap-*)"
    ]
  }
}
EOF

if (( CONFIG_ONLY )); then ok "config written; not building"; exit 0; fi

say "building the image (log: $WORK/build.log)"
if ! lb build >"$WORK/build.log" 2>&1; then
    tail -n 30 "$WORK/build.log"
    die "lb build failed; full log in $WORK/build.log"
fi

iso="$(ls -t "$WORK"/workstation-live-*.iso 2>/dev/null | head -n1)"
[[ -n "$iso" ]] || die "build finished but no .iso in $WORK"
install -d -o "$BUILD_USER" -g "$BUILD_USER" "$(dirname "$OUT")"
install -o "$BUILD_USER" -g "$BUILD_USER" -m 0644 "$iso" "$OUT"
ok "$OUT ($(du -h "$OUT" | cut -f1))"
printf '\nTry it:   debian/live/test-vm.sh\nWrite it: sudo debian/live/write-usb.sh /dev/sdX\n'
