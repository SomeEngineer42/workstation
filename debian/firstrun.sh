#!/usr/bin/env bash
# First-login setup on a machine installed by debian/bootstrap.sh.
#
# Started in a terminal by ~/.config/autostart/workstation-firstrun.desktop.
# Runs install.sh, then `update` (Zoom, Discord, GlobalProtect), and removes
# the autostart entry once install.sh succeeds. On failure the entry stays,
# so the next login tries again; or run this script by hand.

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AUTOSTART="$HOME/.config/autostart/workstation-firstrun.desktop"

BOLD=$'\e[1m'; RED=$'\e[31m'; RESET=$'\e[0m'

finish() { echo; read -rp "Press Enter to close. " _; exit "$1"; }

printf '%sSetting up this machine from %s%s\n\n' "$BOLD" "$REPO_DIR" "$RESET"

if ! "$REPO_DIR/install.sh"; then
    printf '\n%sinstall.sh failed.%s It runs again at next login, or run:\n  %s\n' \
        "$RED" "$RESET" "${BASH_SOURCE[0]}"
    finish 1
fi
rm -f "$AUTOSTART"

if [[ -x "$HOME/.local/bin/update" ]]; then
    echo
    "$HOME/.local/bin/update" || printf '%supdate failed;%s run `update` later.\n' "$RED" "$RESET"
fi

printf '\n%sDone.%s Log out and back in so the docker group and PATH apply.\n' "$BOLD" "$RESET"
finish 0
