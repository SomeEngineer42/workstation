#!/usr/bin/env bash
# Provision a Mac with the tools and apps I always want.
#
# Idempotent: every step checks for prior state before touching the system.
# Safe to re-run. Runs under macOS's stock bash 3.2, so no bash 4 features.
#
# Steps:
#   1. Xcode Command Line Tools (git, compilers)
#   2. Homebrew, wired into ~/.zshenv (for SSH commands) and ~/.zprofile
#   3. `brew bundle` installs everything in macos/Brewfile, adopting apps
#      already in /Applications so `brew upgrade` keeps them current
#   4. colima as the Docker runtime, started at login
#   5. Shell startup: ~/.local/bin on PATH, pyenv
#   6. Worker machines only (install.sh asks, and saves the answer in
#      ~/.config/workstation/machine): on AC never sleep, lid closed or not,
#      so it is reachable over SSH, display off after 10 minutes; checks
#      Remote Login
#   7. Worker machines only: fewer animations and no desktop widgets, for
#      VNC; checks Screen Sharing
#
# Expect one password prompt (two on a brand-new Mac: the Homebrew installer
# asks too), plus one more whenever the power settings need changing.
# Homebrew clears sudo's cached password the first time each `brew` command
# needs root, by design, so keep it to one `brew bundle`.
#
# Upgrades afterwards are `update` (macos/bin/update).

set -euo pipefail

MAC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BREWFILE="$MAC_DIR/Brewfile"

BOLD=$'\e[1m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; RESET=$'\e[0m'
say()  { printf '%s==>%s %s\n' "$BOLD" "$RESET" "$1"; }
ok()   { printf '%s ok%s   %s\n' "$GREEN" "$RESET" "$1"; }
warn() { printf '%s warn%s %s\n' "$YELLOW" "$RESET" "$1"; }
die()  { printf '%serror%s %s\n' "$RED" "$RESET" "$1" >&2; exit 1; }

append_once() {
    # append_once <file> <marker> <text> — append text unless marker is in file.
    local file="$1" marker="$2" text="$3"
    if [[ -f "$file" ]] && grep -qF -- "$marker" "$file"; then
        ok "$file already has: $marker"
        return
    fi
    printf '\n%s\n' "$text" >> "$file"
    ok "added to $file: $marker"
}

# ---------- Command Line Tools ----------
install_clt() {
    say "Xcode Command Line Tools"
    if xcode-select -p >/dev/null 2>&1; then
        ok "installed ($(xcode-select -p))"
        return
    fi
    xcode-select --install || true
    die "finish the Command Line Tools installer that just opened, then re-run this script"
}

# ---------- Homebrew ----------
brew_prefix() {
    if [[ "$(uname -m)" == arm64 ]]; then echo /opt/homebrew; else echo /usr/local; fi
}

install_homebrew() {
    say "Homebrew"
    local prefix; prefix="$(brew_prefix)"
    if [[ -x "$prefix/bin/brew" ]]; then
        ok "installed ($("$prefix/bin/brew" --version | head -1))"
    else
        # The official installer; it asks for your password itself.
        /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    fi
    eval "$("$prefix/bin/brew" shellenv)"
    # ~/.zshenv is read by every zsh, including the non-login shell that runs
    # `ssh mac 'cmd'` and mosh-server, which otherwise get /usr/bin:/bin only.
    # ~/.zprofile stays too: /etc/zprofile's path_helper reorders PATH in
    # login shells, and this puts Homebrew back in front afterwards.
    append_once "$HOME/.zshenv" "brew shellenv" "eval \"\$($prefix/bin/brew shellenv)\""
    append_once "$HOME/.zprofile" "brew shellenv" "eval \"\$($prefix/bin/brew shellenv)\""
    brew analytics off >/dev/null 2>&1 || true
}

# ---------- Brewfile ----------
BUNDLE_FAILED=0
install_bundle() {
    # Apps already in /Applications (dragged in, or pushed by Jamf) are
    # adopted by brew in place, so `update` keeps them current from then on.
    # A failure here (usually one app) is reported at the end instead of
    # stopping the rest of provisioning.
    say "brew bundle ($BREWFILE)"
    brew update
    if brew bundle --file="$BREWFILE"; then
        ok "everything in the Brewfile is installed"
    else
        BUNDLE_FAILED=1
        warn "some Brewfile entries failed; continuing (see the end)"
    fi
}

# ---------- Docker via colima ----------
configure_docker() {
    say "Docker (colima)"
    local cfg="$HOME/.docker/config.json" plugins tmp
    plugins="$(brew --prefix)/lib/docker/cli-plugins"
    mkdir -p "$HOME/.docker"
    [[ -s "$cfg" ]] || echo '{}' > "$cfg"

    # Homebrew's buildx and compose plugins live outside ~/.docker.
    tmp="$(mktemp)"
    jq --arg d "$plugins" \
        '.cliPluginsExtraDirs = ((.cliPluginsExtraDirs // []) + [$d] | unique)' \
        "$cfg" > "$tmp" && mv "$tmp" "$cfg"
    ok "docker finds plugins in $plugins"

    # Docker Desktop leaves "credsStore": "desktop" behind, which breaks
    # every pull once Desktop is gone. Use the macOS keychain instead.
    if [[ "$(jq -r '.credsStore // ""' "$cfg")" == desktop ]] \
        && ! command -v docker-credential-desktop >/dev/null; then
        tmp="$(mktemp)"
        jq '.credsStore = "osxkeychain"' "$cfg" > "$tmp" && mv "$tmp" "$cfg"
        ok "credsStore desktop -> osxkeychain"
    fi

    # Plugin symlinks into a removed Docker.app shadow Homebrew's.
    local link
    for link in "$HOME/.docker/cli-plugins"/*; do
        [[ -L "$link" && ! -e "$link" ]] || continue
        rm "$link"
        ok "removed dangling plugin $(basename "$link")"
    done

    if [[ -d /Applications/Docker.app ]]; then
        warn "Docker Desktop is still installed; it and colima fight over the docker context"
    fi

    # Start at login, and now. colima switches the docker context to itself.
    if [[ "$(brew services list | awk '$1 == "colima" {print $2}')" == started ]]; then
        ok "colima service already started"
    else
        brew services start colima
        ok "colima starts at login"
    fi
    local tries=0
    until colima status >/dev/null 2>&1 || (( ++tries > 60 )); do
        sleep 2
    done
    if docker info >/dev/null 2>&1; then
        ok "docker is talking to colima ($(docker context show))"
    else
        warn "colima is not answering yet; check with: colima status"
    fi
}

# ---------- shell ----------
configure_shell() {
    say "shell startup"
    append_once "$HOME/.zprofile" '.local/bin' 'export PATH="$HOME/.local/bin:$PATH"'
    append_once "$HOME/.zshrc" 'pyenv init' 'command -v pyenv >/dev/null && eval "$(pyenv init - zsh)" && eval "$(pyenv virtualenv-init -)"'
}

# ---------- power (worker machines) ----------
# Only when ~/.config/workstation/machine says worker=yes (install.sh asks).
# Other Macs keep whatever power settings they have; answering no later does
# not undo these, so set them back in System Settings if a worker retires.
#
# On AC the Mac never sleeps, so SSH always answers, but the display
# still turns off after 10 minutes so nothing stays lit on the panel.
# Battery settings are left alone: a laptop in a bag should still sleep.
#   sleep 0         never sleep when idle
#   displaysleep 10 display off after 10 minutes idle
#   womp 1          wake for network access
#   tcpkeepalive 1  keep connections alive through any sleep that does happen
#   ttyskeepawake 1 an open SSH session keeps the Mac awake, on battery too
# None of these stop a closed lid from sleeping the Mac. AWAKE_AGENT does: it
# keeps `caffeinate -s` running while you're logged in, which only counts on AC.
# `pmset disablesleep 1` would too, but on battery as well.
AWAKE_AGENT="workstation.stay-awake"
AC_POWER="sleep=0 displaysleep=10 womp=1 tcpkeepalive=1 ttyskeepawake=1"

ac_power_value() {
    # ac_power_value <key> — current AC setting from `pmset -g custom`.
    pmset -g custom | awk -v k="$1" '
        /^AC Power:/ { ac = 1; next }
        /^[^ ].*:$/  { ac = 0 }
        ac && $1 == k { print $2 }'
}

configure_power() {
    say "power (workers: awake on AC even with the lid closed, display off after 10 min)"
    local machine="$HOME/.config/workstation/machine"
    if ! grep -qx 'worker=yes' "$machine" 2>/dev/null; then
        ok "not a worker machine; power settings left alone"
        return
    fi
    local pair key want args=()
    for pair in $AC_POWER; do
        key="${pair%%=*}"; want="${pair#*=}"
        if [[ "$(ac_power_value "$key")" == "$want" ]]; then
            ok "AC $key is $want"
        else
            args+=("$key" "$want")
        fi
    done
    if (( ${#args[@]} )); then
        sudo pmset -c "${args[@]}"
        ok "set on AC: ${args[*]}"
    fi

    local src="$MAC_DIR/launchd/$AWAKE_AGENT.plist" domain
    local dst="$HOME/Library/LaunchAgents/$AWAKE_AGENT.plist"
    domain="gui/$(id -u)"
    if cmp -s "$src" "$dst" && launchctl print "$domain/$AWAKE_AGENT" >/dev/null 2>&1; then
        ok "stays awake with the lid closed on AC"
    else
        mkdir -p "$HOME/Library/LaunchAgents"
        cp "$src" "$dst"
        launchctl bootout "$domain/$AWAKE_AGENT" 2>/dev/null || true
        if launchctl bootstrap "$domain" "$dst"; then
            ok "stays awake with the lid closed on AC, from now and at each login"
        else
            warn "$AWAKE_AGENT did not start; it will at your next login"
        fi
    fi

    # Remote Login is a System Settings toggle (and may be managed by Jamf);
    # turning it on from a script needs Full Disk Access, so only check it.
    if nc -z -G 2 localhost 22 >/dev/null 2>&1; then
        ok "Remote Login (SSH) is on"
    else
        warn "Remote Login is off: System Settings > General > Sharing > Remote Login"
    fi
}

# ---------- remote desktop (worker machines) ----------
# VNC resends whatever changes on screen, so animations and desktop widgets
# cost bandwidth and lag. These are per-user defaults, safe to undo with
# `defaults delete <domain> <key>`. Reduce transparency and Reduce motion
# matter most but macOS won't let a script set them, so they're a reminder.
# One per line: domain key type value (as `defaults read` prints it).
REMOTE_DEFAULTS="
NSGlobalDomain           NSAutomaticWindowAnimationsEnabled bool   0
NSGlobalDomain           NSWindowResizeTime                 float  0.001
com.apple.dock           launchanim                         bool   0
com.apple.dock           magnification                      bool   0
com.apple.dock           mineffect                          string scale
com.apple.finder         DisableAllAnimations               bool   1
com.apple.WindowManager  StandardHideWidgets                bool   1
com.apple.WindowManager  StageManagerHideWidgets            bool   1
"

configure_remote_desktop() {
    say "remote desktop (workers: fewer animations, no desktop widgets)"
    local machine="$HOME/.config/workstation/machine"
    if ! grep -qx 'worker=yes' "$machine" 2>/dev/null; then
        ok "not a worker machine; left alone"
        return
    fi
    local domain key type value arg restart=""
    while read -r domain key type value; do
        [[ -n "$domain" ]] || continue
        if [[ "$(defaults read "$domain" "$key" 2>/dev/null)" == "$value" ]]; then
            continue
        fi
        arg="$value"
        if [[ "$type" == bool ]]; then
            if [[ "$value" == 1 ]]; then arg=true; else arg=false; fi
        fi
        defaults write "$domain" "$key" "-$type" "$arg"
        ok "set $domain $key = $arg"
        case "$domain" in
            com.apple.dock)   restart="$restart Dock" ;;
            com.apple.finder) restart="$restart Finder" ;;
        esac
    done <<EOF
$REMOTE_DEFAULTS
EOF
    local app
    for app in $(printf '%s\n' $restart | sort -u); do
        killall "$app" 2>/dev/null || true
    done
    ok "animations and desktop widgets are off (some apps pick it up on relaunch)"

    if nc -z -G 2 localhost 5900 >/dev/null 2>&1; then
        ok "Screen Sharing (VNC) is on"
    else
        warn "Screen Sharing is off: System Settings > General > Sharing > Screen Sharing"
    fi
    warn "by hand, once: Accessibility > Display > Reduce motion and Reduce transparency,"
    warn "a solid-colour wallpaper, and Spotlight > Search Privacy for ~/dev"
}

main() {
    [[ "$(uname -s)" == Darwin ]] || die "this is the macOS provisioner"
    install_clt
    install_homebrew
    install_bundle
    configure_docker
    configure_shell
    configure_power
    configure_remote_desktop
    if (( BUNDLE_FAILED )); then
        warn "brew bundle failed for some apps; scroll up for 'Error:'."
        warn "'Operation not permitted' on an app in /Applications is macOS App"
        warn "Management: allow your terminal app under System Settings > Privacy"
        warn "& Security > App Management, or move that app to the Trash, then re-run."
        exit 1
    fi
    printf '\n%sDone.%s Run %supdate%s for macOS, App Store and Homebrew updates.\n' \
        "$BOLD" "$RESET" "$BOLD" "$RESET"
}

main "$@"
