# workstation

Personal tooling I want to carry across machines. Supports Debian/Ubuntu and
Fedora hosts running GNOME.

## Layout

```
common/                shared across all machines
  bin/
    fixdisplays        best monitor layout via Mutter DBus (one-shot)
    fixdisplays-watch  runs fixdisplays on Mutter MonitorsChanged
    fixaudio           best audio output/input via pactl (one-shot)
    fixaudio-watch     runs fixaudio on PipeWire card/sink/source changes
    ssh-agent-check    makes gcr-ssh-agent the only SSH agent (--fix)
  bash_functions/
    ongoing.sh         `ongoing`: update and open the repos in an Obsidian note
  systemd/user/
    fixdisplays.service
    fixaudio.service
  applications/
    kill-chat-apps.desktop  dash button that pkills Discord and Zoom
  sysctl.d/
    60-inotify.conf    raise inotify watch limits (IDEs + Obsidian ENOSPC)

debian/                apt-based hosts
  provision.sh         backports kernel, CLI tooling, Docker CE, VS Code,
                       Claude Desktop, Chrome, Beyond Compare, apt/journal caps,
                       login screen stays awake on AC
  bin/update           apt upgrade + local .deb + GlobalProtect + Zoom + Discord

fedora/                dnf-based hosts
  provision.sh         Docker CE, VS Code, prerequisites
  bin/update           dnf upgrade + local .rpm + GlobalProtect + Zoom

install.sh             OS-aware: runs provision.sh, installs and applies
                       sysctl drop-ins into /etc/sysctl.d, then copies scripts
                       into ~/.local/bin, shell functions into
                       ~/.bash_functions (adds a loader to ~/.bashrc if
                       none exists), desktop entries into
                       ~/.local/share/applications, and units into
                       ~/.config/systemd/user. Idempotently pins the
                       kill-chat-apps entry to the GNOME dash.
```

## Install

```sh
git clone <this repo> </path/to/checkout>
cd </path/to/checkout>
./install.sh                     # needs sudo
```

The installer detects Debian vs Fedora via `/etc/os-release`, runs the
matching `provision.sh` (installs Docker CE, VS Code, and prerequisites via
the official upstream repos), then **copies** `common/` + the per-OS `bin/`
and systemd units into `~/.local/bin` and `~/.config/systemd/user`.

Files are copied rather than symlinked so the repo can live anywhere and be
moved or deleted after install. To push local edits from the repo, re-run
`./install.sh`. Every step is idempotent — already-installed packages,
existing apt/dnf sources, and up-to-date destination files are all no-ops.

**What provisioning installs**

- Prerequisites: `curl`, `jq`, `git`, `python3`, python GObject bindings
- Docker CE (docker.com repo) + compose plugin; adds `$USER` to `docker` group
- VS Code (Microsoft repo)
- Debian only: kernel and headers from `<codename>-backports`; CLI and build
  tooling; Claude Desktop, Chrome, and Beyond Compare from their vendor repos;
  apt no longer keeps downloaded `.deb`s and the journal is capped at 500M.
  Every package is marked manual so `update`'s `apt autoremove` can't take it.
  Zoom, Discord, and GlobalProtect have no apt repo — run `update` afterwards
  to install them.
- inotify limits raised to 524288 watches / 1024 instances, so IDEs don't
  starve Obsidian and other file watchers (`ENOSPC: System limit for number
  of file watchers reached`). Installed to `/etc/sysctl.d/` and applied
  immediately; Debian 13+ ignores `/etc/sysctl.conf`.

## SSH agent

`install.sh` runs `ssh-agent-check --fix` so GCR's agent (`gcr-ssh-agent`) is
the only SSH agent. It unlocks passphrase-protected keys with passphrases
saved in the login keyring, which PAM unlocks at login, so keys work after a
reboot without `ssh-add`. Tick "automatically unlock when I log in" the
first time each key prompts.

- unmasks and enables `gcr-ssh-agent.socket`
- masks OpenSSH's `ssh-agent.socket`/`.service` (Debian enables them
  globally; they start empty and race GCR for `SSH_AUTH_SOCK`)
- writes `~/.config/environment.d/10-ssh-auth-sock.conf` pointing
  `SSH_AUTH_SOCK` at `$XDG_RUNTIME_DIR/gcr/ssh`

Run `ssh-agent-check` with no arguments to diagnose. Apps launched from the
desktop keep the agent GNOME Shell had at login, even when restarted, which
shows up as `Permission denied (publickey)` inside devcontainers. Until the
next login, `--fix` stops the empty OpenSSH agent and links its socket path
to GCR's. Don't start `ssh-agent` or `gnome-keyring-daemon` by hand.

## What `ongoing` does

Reads a list of repos from an Obsidian note (one `org/repo` path per line,
bullets and trailing notes allowed, ~~struck-through~~ lines skipped), then:

- Updates every repo in parallel: if there's no uncommitted work, it checks out
  the default branch and runs `git pull --ff-only` (gives up after
  `ONGOING_PULL_TIMEOUT`, default 60s). Repos with local changes are left alone.
- Opens each one in a new Cursor or VS Code window, **in list order**. On a cold
  start it waits for the editor to be ready before opening the next window.
- Shows live progress for each repo, then a summary.

You pick Cursor or VS Code when both are installed. When only one is, it's used
without asking.

```sh
ongoing          # update and open everything
ongoing edit     # open the list in Obsidian
ongoing --help   # settings
```

Paths in the note are relative to `ONGOING_ROOT` (default `~/dev`). Set it in
`~/.bash_aliases` if your checkouts live elsewhere. `ONGOING_FILE` points at
the note (default `~/Documents/Obsidian Vault/Ongoing projects.md`).

## What `fixdisplays` does

- Any external monitor present → disable the builtin panel (eDP), enable each
  external at its EDID-preferred (native) resolution and highest refresh,
  laid out left-to-right by connector name. First external is primary.
- No external → enable the builtin at its best mode.
- Idempotent. First application of a target uses Mutter's `TEMPORARY` method
  (no prompt). Repeating the same target within `CONFIRM_WINDOW_SEC` uses
  `PERSISTENT` (Mutter prompts to confirm and writes it into
  `~/.config/monitors.xml`) — the escape hatch for flapping configs. It
  prompts at most once per target per window: an unanswered prompt reverts
  after 20 s, and re-prompting on each revert looped every 21 s all night.
- Does nothing while the screen is locked or the displays are powered off.
  Monitors drop and renegotiate in standby; `fixdisplays-watch` converges once
  on unlock. Lock the screen and leave jobs running overnight.
- Circuit breaker: more than `MAX_APPLIES` applies in `APPLY_WINDOW_SEC`
  (6 in 10 min) stops applying and logs `circuit breaker open`.
  `fixdisplays --force` overrides the lock check and the breaker.

State: `~/.cache/fixdisplays/history.json` (auto-trimmed).

## What `fixaudio` does

WirePlumber remembers the last output you picked, so after a day on the
laptop speaker or a monitor's HDMI audio at the office it keeps using that
at home even with the headphone jack plugged in. `fixaudio` ranks what is
actually connected and sets the system default, which Zoom's "Same as
system" follows.

- Output: Bluetooth > headphone jack > USB > laptop speaker > HDMI/DP.
- Input: Bluetooth > headset jack mic > USB (webcam) > laptop mics.
- Devices whose port reports "not available" (unplugged jack, HDMI with no
  monitor) and virtual sinks (Zoom's `zoomcombine`, loopbacks) are skipped.
- Unmutes the chosen device and raises it to `MIN_VOLUME_PCT` if lower.
  Streams playing on the old default are moved to the new one.
- Only acts when the set of usable devices changes, so a device you pick by
  hand sticks until something is plugged in or unplugged. The last set is
  kept in `$XDG_RUNTIME_DIR/fixaudio.json`, so every login converges once.

```sh
fixaudio --status                      # ranked devices and the pick
fixaudio --force                       # apply now
journalctl --user -u fixaudio -f       # live log
```

Change the order with `SINK_RANK` / `SOURCE_RANK` in `common/bin/fixaudio`.

## Verify

```sh
journalctl --user -u fixdisplays -f    # live log
~/.local/bin/fixdisplays               # apply now
```

## Tuning

- `CONFIRM_WINDOW_SEC` in `common/bin/fixdisplays` — 0 disables the fallback
  prompt entirely.
- `MAX_APPLIES` / `APPLY_WINDOW_SEC` in `common/bin/fixdisplays` — circuit
  breaker limits.
- `RUN_DELAYS_MS` in `common/bin/fixdisplays-watch` — when to reapply after a
  hotplug event.

## Adding a new OS

1. Create `<osname>/bin/` and drop OS-specific scripts in there.
2. Add a `<osname>/provision.sh` for system-package setup.
3. Add the OS's ID to `detect_os()` in `install.sh`.
