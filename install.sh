#!/usr/bin/env bash
# Install workstation tooling on a fresh Debian- or Fedora-based GNOME system,
# or on a Mac.
#
# Usage: install.sh [--worker | --not-worker]
#
# First it asks whether this is a worker machine (reached over SSH: never
# sleeps on AC, display still turns off) and saves the answer in
# ~/.config/workstation/machine. Later runs reuse it; the flags change it.
#
# On macOS it runs macos/provision.sh (Homebrew, the Brewfile, colima) and
# copies macos/bin into ~/.local/bin; everything else below is Linux-only.
#
# Runs the OS-specific provision.sh (installs Docker, VS Code, prerequisites),
# installs and applies sysctl drop-ins into /etc/sysctl.d,
# then copies scripts into ~/.local/bin, shell functions into
# ~/.bash_functions (sourced from ~/.bashrc), desktop entries into
# ~/.local/share/applications, and systemd units into
# ~/.config/systemd/user, makes gcr-ssh-agent the only SSH agent, and enables
# the fixdisplays and fixaudio services.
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
#                      sysctl drop-ins)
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
        read -rp "Is this a worker machine? [y/N] " reply
        case "$reply" in [Yy]*) answer=yes ;; *) answer=no ;; esac
    fi
    save_worker "$answer"
    ok "worker=$answer (saved in $MACHINE_FILE)"
}

is_worker() { [[ "$(saved_worker || true)" == yes ]]; }

configure_worker_linux() {
    # GNOME, per user: never suspend on AC, blank the screen after 10 min.
    # (The login screen's own AC setting is debian/provision.sh's job.)
    say "worker power"
    if ! is_worker; then
        ok "not a worker; power settings left alone"
        return
    fi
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

pin_to_dash() {
    # pin_to_dash <desktop-file-basename> — append entry to
    # org.gnome.shell.favorite-apps if missing. Leaves order alone otherwise
    # so the user can drag pins around without us clobbering it.
    local entry="$1"
    if ! command -v gsettings >/dev/null; then
        warn "gsettings not found; skipping dash pin for $entry"
        return
    fi
    local current
    current="$(gsettings get org.gnome.shell favorite-apps 2>/dev/null || echo '[]')"
    if [[ "$current" == *"'$entry'"* ]]; then
        ok "dash favorite $entry (already pinned)"
        return
    fi
    local updated
    if [[ "$current" == "[]" || "$current" == "@as []" ]]; then
        updated="['$entry']"
    else
        updated="${current%]}, '$entry']"
    fi
    gsettings set org.gnome.shell favorite-apps "$updated"
    ok "pinned $entry to dash"
}

main_macos() {
    # Linux-only pieces (GNOME, systemd, PipeWire, sysctl, gcr-ssh-agent,
    # the bash-only `ongoing`) have no macOS counterpart and are skipped.
    say "installing macos scripts into $BIN_DST"
    install_dir "$REPO_DIR/macos/bin" "$BIN_DST"
    # The rest of common/bin is Linux-only.
    install_file "$REPO_DIR/common/bin/tools" "$BIN_DST/tools"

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
    pin_to_dash "kill-chat-apps.desktop"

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

    configure_worker_linux

    printf '\n%sDone.%s Ensure %s%s%s is on your PATH.\n' \
        "$BOLD" "$RESET" "$DIM" "$BIN_DST" "$RESET"
}

main "$@"
