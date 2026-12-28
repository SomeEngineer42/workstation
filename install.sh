#!/usr/bin/env bash
# Install workstation tooling on a fresh Debian- or Fedora-based GNOME system,
# or on a Mac.
#
# Usage: install.sh [--worker | --not-worker]
#
# First it asks whether this is a worker machine (reached over SSH: never
# sleeps on AC, display still turns off). Any other Linux machine stays awake
# with its screen on and unlocked while on AC. It saves the answer in
# ~/.config/workstation/machine. Later runs reuse it; the flags change it.
#
# On macOS it runs macos/provision.sh (Homebrew, the Brewfile, colima) and
# copies macos/bin into ~/.local/bin; everything else below is Linux-only.
#
# Runs the OS-specific provision.sh (installs Docker, VS Code, prerequisites),
# installs and applies sysctl drop-ins into /etc/sysctl.d and udev rules into
# /etc/udev/rules.d,
# then copies scripts into ~/.local/bin, shell functions into
# ~/.bash_functions (sourced from ~/.bashrc), desktop entries into
# ~/.local/share/applications, and systemd units into
# ~/.config/systemd/user, makes gcr-ssh-agent the only SSH agent, sets up the
# GNOME desktop (Dash to Dock, one workspace, Alt+Tab between windows, dark
# mode with a purple accent), and
# enables the fixdisplays and fixaudio services.
#
# Everything is COPIED, not symlinked, so the repo can live anywhere and can
# be moved or deleted after install. To push local edits from the repo,
# re-run this script.
#
# Every step is idempotent — already-installed packages, existing apt/dnf
# sources, and up-to-date destination files are all no-ops.
#
# Layout:
#   common/            shared across all machines (fixdisplays, fixaudio,
#                      shell functions, services, dash desktop entries,
#                      sysctl drop-ins, udev rules, lid setting)
#   debian/            Debian/Ubuntu-only (provision, update)
#   fedora/            Fedora-only (provision, update)
#   macos/             macOS-only (Brewfile, provision, update)

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DST="$HOME/.local/bin"
UNIT_DST="$HOME/.config/systemd/user"
APPS_DST="$HOME/.local/share/applications"
FUNCS_DST="$HOME/.bash_functions"

BOLD=$'\e[1m'; DIM=$'\e[2m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; RESET=$'\e[0m'
say()  { printf '%s==>%s %s\n' "$BOLD" "$RESET" "$1"; }
ok()   { printf '%s ok%s   %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '%s warn%s %s\n' "$YELLOW" "$RESET" "$1"; }
die()  { printf '%serror%s %s\n' "$RED" "$RESET" "$1" >&2; exit 1; }

detect_os() {
    if [[ "$(uname -s)" == Darwin ]]; then
        echo "macos"
        return
    fi
    if [[ ! -r /etc/os-release ]]; then
        die "cannot read /etc/os-release"
    fi
    . /etc/os-release
    local ids="${ID:-} ${ID_LIKE:-}"
    case " $ids " in
        *" debian "*|*" ubuntu "*) echo "debian" ;;
        *" fedora "*|*" rhel "*)   echo "fedora" ;;
        *) die "unsupported OS: ID=$ID ID_LIKE=${ID_LIKE:-}" ;;
    esac
}

install_file() {
    # install_file <src> <dst> [mode]
    #   - If dst is a stale symlink or differs from src, back it up first.
    #   - No-op when src and dst already have identical content.
    local src="$1" dst="$2" mode="${3:-preserve}"
    mkdir -p "$(dirname "$dst")"

    if [[ -L "$dst" ]]; then
        local backup="$dst.bak.$(date +%Y%m%d-%H%M%S)"
        mv "$dst" "$backup"
        warn "replaced symlink $dst (backup: $backup)"
    fi

    if [[ -f "$dst" ]] && cmp -s "$src" "$dst"; then
        ok "$dst (up to date)"
        return
    fi

    if [[ -f "$dst" ]]; then
        local backup="$dst.bak.$(date +%Y%m%d-%H%M%S)"
        cp -a "$dst" "$backup"
        warn "backed up $dst -> $backup"
    fi

    if [[ "$mode" == "preserve" ]]; then
        local perms
        perms="$(stat -c '%a' "$src" 2>/dev/null || stat -f '%Lp' "$src")"
        install -m "$perms" "$src" "$dst"
    else
        install -m "$mode" "$src" "$dst"
    fi
    ok "installed $dst"
}

install_dir() {
    # install_dir <src_dir> <dst_dir> — copy each regular file into place.
    local src_dir="$1" dst_dir="$2"
    [[ -d "$src_dir" ]] || return 0
    shopt -s nullglob
    local any=0
    for f in "$src_dir"/*; do
        [[ -f "$f" ]] || continue
        install_file "$f" "$dst_dir/$(basename "$f")"
        any=1
    done
    shopt -u nullglob
    (( any )) || warn "no files in $src_dir"
}

install_sysctl() {
    # install_sysctl <src_dir> — copy *.conf into /etc/sysctl.d and apply
    # each one that changed, so no reboot is needed.
    local src_dir="$1"
    [[ -d "$src_dir" ]] || return 0
    shopt -s nullglob
    for f in "$src_dir"/*.conf; do
        local dst="/etc/sysctl.d/$(basename "$f")"
        if [[ -f "$dst" ]] && cmp -s "$f" "$dst"; then
            ok "$dst (up to date)"
            continue
        fi
        sudo install -m 0644 "$f" "$dst"
        sudo sysctl -q -p "$dst"
        ok "installed and applied $dst"
    done
    shopt -u nullglob
}

install_root_file() {
    # install_root_file <src> <dst> — copy a config file into /etc.
    # Returns 1 if dst was already up to date, so callers can skip reloading.
    local src="$1" dst="$2"
    if [[ -f "$dst" ]] && cmp -s "$src" "$dst"; then
        ok "$dst (up to date)"
        return 1
    fi
    sudo install -D -m 0644 "$src" "$dst" || die "could not install $dst"
    ok "installed $dst"
}

install_udev_rules() {
    # Each rule matches its own hardware, so it does nothing elsewhere.
    local f changed=0
    for f in "$REPO_DIR"/common/udev/rules.d/*.rules; do
        if install_root_file "$f" "/etc/udev/rules.d/$(basename "$f")"; then changed=1; fi
    done
    if (( changed )); then
        sudo udevadm control --reload
        sudo udevadm trigger --action=change --subsystem-match=pci --attr-match=vendor=0x10de
        ok "udev rules applied"
    fi
}

ensure_bash_functions_loaded() {
    # Interactive bash sources every ~/.bash_functions/*.sh. Appends a loader
    # to ~/.bashrc unless ~/.bashrc or ~/.bash_aliases already has one.
    local rc="$HOME/.bashrc" f
    for f in "$rc" "$HOME/.bash_aliases"; do
        if [[ -f "$f" ]] && grep -q '\.bash_functions/' "$f"; then
            ok "bash functions loader (already in $f)"
            return
        fi
    done
    cat >> "$rc" <<'EOF'

# Shell functions installed by workstation/install.sh
for f in ~/.bash_functions/*.sh; do [ -r "$f" ] && . "$f"; done
unset f
EOF
    ok "added bash functions loader to $rc"
}

# ---------- what kind of machine ----------
# Not every machine is a worker. A worker is reached over SSH, so on AC it
# never idle-sleeps, while its display still turns off. The answer is asked
# once and kept in $MACHINE_FILE (key=value, read by the provisioners too);
# --worker / --not-worker change it. debian/bootstrap.sh writes it from the
# install plan, so a USB-installed machine isn't asked again.
MACHINE_FILE="$HOME/.config/workstation/machine"
WORKER_FLAG=""

saved_worker() {
    [[ -r "$MACHINE_FILE" ]] && sed -nE 's/^worker=(yes|no)$/\1/p' "$MACHINE_FILE" | tail -1
}

save_worker() {
    mkdir -p "$(dirname "$MACHINE_FILE")"
    local tmp; tmp="$(mktemp)"
    { [[ -r "$MACHINE_FILE" ]] && grep -v '^worker=' "$MACHINE_FILE"; echo "worker=$1"; } >"$tmp"
    mv "$tmp" "$MACHINE_FILE"
}

decide_worker() {
    say "machine type"
    local answer reply
    if [[ -n "$WORKER_FLAG" ]]; then
        answer="$WORKER_FLAG"
    else
        answer="$(saved_worker || true)"
        if [[ -n "$answer" ]]; then
            ok "worker=$answer (saved in $MACHINE_FILE; change with --worker or --not-worker)"
            return
        fi
        if [[ ! -t 0 ]]; then
            warn "no answer saved and no terminal to ask; treating as not a worker this run"
            return
        fi
        echo "A worker machine is one you reach over SSH. On AC power it never sleeps;"
        echo "its display still turns off after 10 minutes. Battery behaviour is unchanged."
        [[ "$(uname -s)" == Darwin ]] ||
            echo "Any other machine also keeps its screen on and unlocked while on AC."
        read -rp "Is this a worker machine? [y/N] " reply
        case "$reply" in [Yy]*) answer=yes ;; *) answer=no ;; esac
    fi
    save_worker "$answer"
    ok "worker=$answer (saved in $MACHINE_FILE)"
}

is_worker() { [[ "$(saved_worker || true)" == yes ]]; }

configure_awake_linux() {
    # Not a worker: someone sits at it, so while plugged in the screen stays
    # on and unlocked too. On battery GNOME's own settings apply unchanged.
    local unit=stay-awake-on-ac.service
    if command -v gsettings >/dev/null; then
        gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'
    else
        warn "gsettings not found; set suspend by hand"
    fi
    systemctl --user enable --now "$unit"
    systemctl --user restart "$unit"
    ok "$unit active: on AC, no suspend, blanking or auto-lock"

    if install_root_file "$REPO_DIR/common/systemd/logind.conf.d/60-workstation-lid.conf" \
        /etc/systemd/logind.conf.d/60-workstation-lid.conf; then
        # Reload, never restart: restarting logind can end the session.
        sudo systemctl reload systemd-logind || warn "lid setting applies after a reboot"
    fi
}

configure_power_linux() {
    # GNOME, per user. Worker: never suspend on AC, blank the screen after
    # 10 min. (The login screen's own AC setting is debian/provision.sh's job.)
    say "power while plugged in"
    if ! is_worker; then
        configure_awake_linux
        return
    fi
    # In case this machine wasn't a worker before.
    systemctl --user disable --now stay-awake-on-ac.service 2>/dev/null || true
    if command -v gsettings >/dev/null; then
        gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'
        gsettings set org.gnome.desktop.session idle-delay 600
        ok "on AC: no suspend; screen blanks after 10 minutes"
        # Animations cost bandwidth and lag over VNC / remote desktop.
        gsettings set org.gnome.desktop.interface enable-animations false
        ok "animations off (for remote desktop)"
    else
        warn "gsettings not found; set suspend and screen blank by hand"
    fi
    if systemctl is-active --quiet ssh 2>/dev/null || systemctl is-active --quiet sshd 2>/dev/null; then
        ok "SSH server is running"
    else
        warn "SSH server is not running: install openssh-server and enable ssh (sshd on Fedora)"
    fi
}

provision() {
    local os="$1"
    local script="$REPO_DIR/$os/provision.sh"
    [[ -x "$script" ]] || die "no provision script for $os at $script"
    say "provisioning ($os)"
    "$script"
}

gsettings_append() {
    # gsettings_append <schema> <key> <value> — add a string to a list setting.
    # Returns 1, changing nothing, if it is already there.
    local schema="$1" key="$2" value="$3" current
    current="$(gsettings get "$schema" "$key" 2>/dev/null || echo '[]')"
    if [[ "$current" == *"'$value'"* ]]; then
        return 1
    fi
    if [[ "$current" == "[]" || "$current" == "@as []" ]]; then
        gsettings set "$schema" "$key" "['$value']" || die "could not set $schema $key"
    else
        gsettings set "$schema" "$key" "${current%]}, '$value']" || die "could not set $schema $key"
    fi
}

first_app() {
    # first_app <desktop-file>... — print the first one that is installed.
    local entry dir dirs
    IFS=: read -ra dirs <<<"${XDG_DATA_HOME:-$HOME/.local/share}:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:/var/lib/flatpak/exports/share"
    for entry in "$@"; do
        for dir in "${dirs[@]}"; do
            if [[ -f "$dir/applications/$entry" ]]; then
                echo "$entry"
                return
            fi
        done
    done
    return 1
}

setup_dock() {
    # Replace the distro's default dock apps, but only on a dock nobody has
    # changed. Any other dock is left exactly as it is, on every run.
    say "dock apps"
    if ! command -v gsettings >/dev/null; then
        warn "gsettings not found; skipping dock apps"
        return
    fi
    local kill=kill-chat-apps.desktop current default
    current="$(gsettings get org.gnome.shell favorite-apps)"
    # The memory backend holds no user settings, so this prints the default.
    default="$(GSETTINGS_BACKEND=memory gsettings get org.gnome.shell favorite-apps)"
    # Earlier versions of this script added the kill button to the default.
    if [[ "$current" != "$default" && "$current" != "${default%]}, '$kill']" ]]; then
        ok "dock already customized; left alone"
        return
    fi

    # One line per slot, first installed name wins (Debian and Fedora differ).
    # Apps that aren't installed are skipped.
    local slots=(
        "org.gnome.Terminal.desktop org.gnome.Ptyxis.desktop org.gnome.Console.desktop"
        "org.gnome.Nautilus.desktop"
        "firefox-esr.desktop firefox.desktop org.mozilla.firefox.desktop"
        "google-chrome.desktop com.google.Chrome.desktop"
        "com.anthropic.Claude.desktop"
        "$kill"
    )
    local slot names app list=""
    for slot in "${slots[@]}"; do
        read -ra names <<<"$slot"
        if app="$(first_app "${names[@]}")"; then
            list+="${list:+, }'$app'"
        else
            warn "not installed, so not in the dock: ${names[0]}"
        fi
    done
    gsettings set org.gnome.shell favorite-apps "[$list]"
    ok "dock set to: $list"
}

configure_dash_to_dock() {
    # Only what differs from the extension's defaults. Which monitor the dock
    # is on is left out: connector names (HDMI-2, ...) differ per machine.
    local schema=org.gnome.shell.extensions.dash-to-dock
    if ! gsettings list-keys "$schema" >/dev/null 2>&1; then
        warn "Dash to Dock settings not found; is the extension installed?"
        return
    fi
    local key value failed=0
    while read -r key value; do
        gsettings set "$schema" "$key" "$value" || { warn "could not set $key"; failed=1; }
    done <<'EOF'
click-action 'focus-or-previews'
show-show-apps-button false
show-trash false
EOF
    if (( ! failed )); then
        ok "dock: click shows window previews; no apps button or trash"
    fi
}

configure_gnome_desktop() {
    say "GNOME desktop"
    if ! command -v gsettings >/dev/null; then
        warn "gsettings not found; skipping GNOME desktop settings"
        return
    fi

    # The package comes from provision.sh. Set the key rather than calling
    # `gnome-extensions enable`, which fails until the shell has seen the
    # extension, and on Wayland that takes a new login.
    local dock="dash-to-dock@micxgx.gmail.com"
    gsettings set org.gnome.shell disable-user-extensions false
    if gsettings_append org.gnome.shell enabled-extensions "$dock"; then
        ok "Dash to Dock enabled (if it was just installed, from the next login)"
    else
        ok "Dash to Dock already enabled"
    fi
    configure_dash_to_dock

    gsettings set org.gnome.mutter dynamic-workspaces false
    gsettings set org.gnome.desktop.wm.preferences num-workspaces 1
    ok "one fixed workspace"

    # Alt+Tab is bound to switch-applications by default; Super+Tab keeps it.
    local wm=org.gnome.desktop.wm.keybindings
    gsettings set "$wm" switch-applications "['<Super>Tab']"
    gsettings set "$wm" switch-applications-backward "['<Shift><Super>Tab']"
    gsettings set "$wm" switch-windows "['<Alt>Tab']"
    gsettings set "$wm" switch-windows-backward "['<Shift><Alt>Tab']"
    ok "Alt+Tab switches windows, Super+Tab switches apps"

    local ui=org.gnome.desktop.interface
    gsettings set "$ui" color-scheme 'prefer-dark'
    # Older GTK 3 apps ignore color-scheme and only follow the theme name.
    gsettings set "$ui" gtk-theme 'Adwaita-dark'
    # Accent colours arrived in GNOME 47.
    if [[ "$(gsettings range "$ui" accent-color 2>/dev/null)" == *"'purple'"* ]]; then
        gsettings set "$ui" accent-color 'purple'
        ok "dark mode, purple accent"
    else
        ok "dark mode (this GNOME has no accent colours)"
    fi
}

main_macos() {
    # Linux-only pieces (GNOME, systemd, PipeWire, sysctl, gcr-ssh-agent,
    # the bash-only `ongoing`) have no macOS counterpart and are skipped.
    say "installing macos scripts into $BIN_DST"
    install_dir "$REPO_DIR/macos/bin" "$BIN_DST"

    printf '\n%sDone.%s Open a new terminal so %s%s%s is on your PATH, then run %supdate%s.\n' \
        "$BOLD" "$RESET" "$DIM" "$BIN_DST" "$RESET" "$BOLD" "$RESET"
}

main() {
    while (( $# )); do
        case "$1" in
            --worker)     WORKER_FLAG=yes ;;
            --not-worker) WORKER_FLAG=no ;;
            -h|--help)    sed -n '2,/^$/{s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"; exit 0 ;;
            *)            die "unknown argument: $1 (try --worker, --not-worker)" ;;
        esac
        shift
    done

    local os
    os="$(detect_os)"
    say "detected OS: $os"
    decide_worker

    if [[ "$os" == macos ]]; then
        # Install `update` even if one app failed, then report the failure.
        local rc=0
        provision "$os" || rc=$?
        main_macos
        return "$rc"
    fi

    provision "$os"

    say "installing common sysctl settings into /etc/sysctl.d"
    install_sysctl "$REPO_DIR/common/sysctl.d"

    say "installing udev rules into /etc/udev/rules.d"
    install_udev_rules

    say "installing common scripts into $BIN_DST"
    install_dir "$REPO_DIR/common/bin" "$BIN_DST"

    say "installing $os scripts into $BIN_DST"
    install_dir "$REPO_DIR/$os/bin" "$BIN_DST"

    say "installing common shell functions into $FUNCS_DST"
    install_dir "$REPO_DIR/common/bash_functions" "$FUNCS_DST"
    ensure_bash_functions_loaded

    say "making gcr-ssh-agent the only SSH agent"
    "$BIN_DST/ssh-agent-check" --fix || warn "ssh agent setup incomplete; see above"

    say "installing common desktop entries into $APPS_DST"
    install_dir "$REPO_DIR/common/applications" "$APPS_DST"

    setup_dock
    configure_gnome_desktop

    say "installing common systemd user units into $UNIT_DST"
    install_dir "$REPO_DIR/common/systemd/user" "$UNIT_DST"

    if [[ -d "$REPO_DIR/$os/systemd/user" ]]; then
        say "installing $os systemd user units into $UNIT_DST"
        install_dir "$REPO_DIR/$os/systemd/user" "$UNIT_DST"
    fi

    systemctl --user daemon-reload
    local unit
    for unit in fixdisplays.service fixaudio.service; do
        say "enabling $unit"
        systemctl --user enable --now "$unit"
        # Restart to pick up any script changes we just installed.
        systemctl --user restart "$unit"
        ok "$unit active"
    done

    configure_power_linux

    printf '\n%sDone.%s Ensure %s%s%s is on your PATH.\n' \
        "$BOLD" "$RESET" "$DIM" "$BIN_DST" "$RESET"
}

main "$@"
