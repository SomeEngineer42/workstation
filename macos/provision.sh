#!/usr/bin/env bash
# Provision a Mac with the tools and apps I always want.
#
# Idempotent: every step checks for prior state before touching the system.
# Safe to re-run. Runs under macOS's stock bash 3.2, so no bash 4 features.
#
# Steps:
#   1. Xcode Command Line Tools (git, compilers)
#   2. Homebrew, wired into ~/.zprofile
#   3. `brew bundle` installs everything in macos/Brewfile, adopting apps
#      already in /Applications so `brew upgrade` keeps them current
#   4. colima as the Docker runtime, started at login
#   5. Shell startup: ~/.local/bin on PATH, pyenv
#
# Expect one password prompt (two on a brand-new Mac: the Homebrew installer
# asks too). Homebrew clears sudo's cached password the first time each
# `brew` command needs root, by design, so keep it to one `brew bundle`.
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

main() {
    [[ "$(uname -s)" == Darwin ]] || die "this is the macOS provisioner"
    install_clt
    install_homebrew
    install_bundle
    configure_docker
    configure_shell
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
