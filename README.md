# workstation

Personal tooling I want to carry across machines. Supports Debian/Ubuntu and
Fedora hosts running GNOME, and Macs.

## New Mac

1. Sign in, let Jamf/Self Service finish (GlobalProtect comes from there).
2. In Terminal, install the Command Line Tools (gives you `git`) and wait for
   the installer window to finish:

   ```sh
   xcode-select --install
   ```

3. Clone this repo and run the installer. Expect two password prompts:
   the Homebrew installer, then `brew bundle` (Homebrew clears sudo's
   cached password at the start of each `brew` command, on purpose):

   ```sh
   git clone https://github.com/SomeEngineer42/workstation.git ~/dev/github.com/SomeEngineer42/workstation
   ~/dev/github.com/SomeEngineer42/workstation/install.sh
   ```

4. Open a new terminal and run `update` for macOS, App Store and Homebrew
   updates. Then `gh auth login`, and sign in to Claude, Slack, etc.

`install.sh` first asks whether this is a **worker machine**: one you reach
over SSH. Not every machine is. The answer is saved in
`~/.config/workstation/machine` and reused on every re-run; to change it,
run `install.sh --worker` or `install.sh --not-worker`. A machine installed
from the USB stick gets the answer from its install plan instead.

`install.sh` on a Mac runs `macos/provision.sh`:

- Homebrew (added to `~/.zshenv` and `~/.zprofile`, so commands run over
  SSH or mosh find Homebrew's tools too), then everything in `macos/Brewfile`:
  git, gh, jq, ripgrep, tmux, mosh, pyenv, openconnect, colima + the docker CLI,
  Claude Desktop, Claude Code, VS Code, Chrome, Firefox, Slack, Zoom,
  Discord, Beyond Compare, Unity Hub. To add an app everywhere, add it to the
  Brewfile and re-run `install.sh`.
- Apps already in `/Applications` (dragged in, or pushed by Jamf) are
  adopted by Homebrew instead of failing, so `update` keeps them current.
- colima is the Docker runtime (no Docker Desktop) and starts at login.
- `~/.local/bin` on PATH and pyenv in `~/.zshrc`.
- Worker machines only: on AC power the Mac never sleeps, even with the lid
  closed, so it stays reachable over SSH, but the display turns off after 10
  minutes. Battery settings are unchanged, so a closed lid on battery still
  sleeps it. The closed-lid part is a launchd agent that starts when you log
  in, so log in once after a restart. To undo it, run
  `launchctl bootout gui/$(id -u)/workstation.stay-awake` and delete
  `~/Library/LaunchAgents/workstation.stay-awake.plist`. Turn on Remote
  Login yourself (System Settings > General > Sharing); the script only
  warns if it is off. Other Macs' power settings are left alone, and
  answering no later doesn't undo these.
- Worker machines only, for VNC: window, Dock and Finder animations off and
  desktop widgets hidden (per-user `defaults`; undo with `defaults delete`),
  and a warning if Screen Sharing is off. Do these by hand once, since
  macOS won't let a script: Accessibility > Display > Reduce motion and
  Reduce transparency, a solid-colour wallpaper, and Spotlight > Search
  Privacy for `~/dev`. Connect over an SSH tunnel
  (`ssh -L 5901:localhost:5900 <mac>`, then VNC to `localhost:5901`).
  For a terminal that survives dropped connections, run
  `mosh <mac> -- tmux new -A -s main`.

It then copies `macos/bin/update` and `common/bin/tools` into `~/.local/bin`. Everything is safe to
re-run.

`update` upgrades Homebrew packages (`--greedy`, so self-updating apps too),
App Store apps, GP Connect (the GlobalProtect-openconnect GUI, from its
GitHub releases; checksum and Developer ID team checked, never replaced
while running), and Apple updates that need no restart (Safari, Command Line
Tools). On a new Mac, `update` is what installs GP Connect; open it once to
enter the licence. It lists macOS updates that need a restart; install those from
System Settings, or `update --macos` to install the current version's
point releases and restart. A new major macOS version is never installed by
the script.

## Layout

```
common/                shared across all machines
  bin/
    fixdisplays        best monitor layout via Mutter DBus (one-shot)
    fixdisplays-watch  runs fixdisplays on Mutter MonitorsChanged
    fixaudio           best audio output/input via pactl (one-shot)
    fixaudio-watch     runs fixaudio on PipeWire card/sink/source changes
    ssh-agent-check    makes gcr-ssh-agent the only SSH agent (--fix)
    tools              AWS CLI, gh and more from a container (needs only Docker)
  bash_functions/
    ongoing.sh         `ongoing`: update and open the repos in an Obsidian note
  systemd/user/
    fixdisplays.service
    fixaudio.service
  applications/
    kill-chat-apps.desktop  dash button that pkills Discord and Zoom
  sysctl.d/
    60-inotify.conf    raise inotify watch limits (IDEs + Obsidian ENOSPC)

containers/
  tools/               Dockerfile behind `tools`
.devcontainer/         the same image, for VS Code's "Reopen in Container"

debian/                apt-based hosts
  provision.sh         backports kernel, CLI tooling, Docker CE, VS Code,
                       Claude Desktop, Chrome, Beyond Compare, apt/journal caps,
                       login screen stays awake on AC
  bootstrap.sh         installs Debian from a live USB: LUKS root, optional
                       encrypted data disks, GNOME; first login runs install.sh
  firstrun.sh          first-login terminal: install.sh, then update
  survey.sh            read-only hardware report: disks, health, stable names
  live/build.sh        builds the workstation live USB image (live-build)
  live/workstation-live  what the stick runs at boot: network, Claude, install
  live/write-usb.sh    writes the image to a USB stick
  live/test-vm.sh      boots the image, or the installed system, in QEMU
  live/test-install.sh unattended end-to-end install test in QEMU (~10 min)
  bin/update           apt upgrade + local .deb + GlobalProtect + Zoom + Discord

fedora/                dnf-based hosts
  provision.sh         Docker CE, VS Code, prerequisites
  bin/update           dnf upgrade + local .rpm + GlobalProtect + Zoom

macos/                 Macs
  Brewfile             CLI tools, colima, and apps for `brew bundle`
  provision.sh         Command Line Tools, Homebrew, adopt existing apps,
                       Brewfile, colima at login, zsh PATH and pyenv,
                       workers: awake on AC (lid closed too), display off
                       after 10 min,
                       no animations or desktop widgets (VNC)
  launchd/             workstation.stay-awake, for workers
  bin/update           Homebrew (--greedy) + App Store + GP Connect +
                       Apple updates

install.sh             Asks once if this is a worker machine (saved in
                       ~/.config/workstation/machine; --worker/--not-worker).
                       OS-aware: runs provision.sh, installs and applies
                       sysctl drop-ins into /etc/sysctl.d, then copies scripts
                       into ~/.local/bin, shell functions into
                       ~/.bash_functions (adds a loader to ~/.bashrc if
                       none exists), desktop entries into
                       ~/.local/share/applications, and units into
                       ~/.config/systemd/user. Idempotently pins the
                       kill-chat-apps entry to the GNOME dash.
```

## New machine from the workstation USB stick

A bootable stick that starts Claude Code on the machine you are installing.
Claude looks at the hardware, agrees a disk layout with you, and saves a
plan; `debian/bootstrap.sh` then formats the disks and installs Debian.

Build the image once (and again whenever you want a fresher stick), on any
Debian machine with this repo:

```sh
sudo debian/live/build.sh                # -> build/workstation-live.iso
debian/live/test-vm.sh                   # optional: try it in QEMU first
sudo debian/live/write-usb.sh /dev/sdX   # erases the stick
```

After changing `bootstrap.sh`, `debian/live/test-install.sh` runs a real
install in a virtual machine with three blank disks, with nobody at the
keyboard, and `debian/live/test-vm.sh --installed` boots the result. It
tests your working tree, so no image rebuild is needed.

On the new machine:

1. Boot the stick in UEFI mode. It starts by itself and opens one terminal
   about a minute later. On Wi-Fi only, it offers `nmtui` to connect. It
   then pulls this repo and updates Claude Code.
2. Claude starts. Press Enter twice (colour theme, sign-in method); the
   sign-in page opens in Firefox next to the terminal. Then accept the
   folder trust prompt.
3. Claude surveys the disks, asks what the machine is for and its hostname,
   recommends a layout, and dry-runs the plan. Say yes, then type `/exit`.
4. Type ERASE, a disk passphrase and your password. The install then runs by
   itself for 10 to 30 minutes and offers to reboot.
5. After the reboot, enter the passphrase and log in. A terminal runs
   `debian/firstrun.sh` (`install.sh`, then `update`). GNOME opens in its
   overview, so click the terminal (or press Esc) before typing your sudo
   password.

Passwords are asked for by the script after Claude has exited and are never
written to disk. Nothing secret is stored on the stick: no login token, no
Wi-Fi key. Your SSH public keys are authorized for its live user (password
logins are off), so you can also run `/new-machine` from another machine in
this repo and give it the stick's IP address.

If Claude is unavailable, the menu after it exits has `[e]` to write the plan
by hand and `[i]` to install from it. Without the stick, any Debian live
image works: copy the repo over and run the script yourself.

```sh
sudo debian/survey.sh                    # disks, health, stable names
sudo debian/bootstrap.sh --dry-run --disk /dev/disk/by-id/nvme-... \
    --hostname box --user me --timezone America/New_York \
    --data /dev/disk/by-id/ata-...:/data
```

What `bootstrap.sh` installs:

- OS disk: EFI 1G, /boot 2G, then LUKS2 holding ext4 `/` with a swapfile
  (`--swap`, default 8G). GRUB is installed with shim, so Secure Boot works.
- Each `--data DISK:/mount` is one LUKS2 + ext4 partition, unlocked at boot
  by a key file on the encrypted root. The disk passphrase also opens it.
  They are `nofail`: with one missing, the system still boots without it.
- GNOME, firmware, NetworkManager and OpenSSH. This repo is copied to
  `~/dev/github.com/<org>/<repo>` with an autostart entry for
  `debian/firstrun.sh`.
- Optionally `--kernel-args` for every boot, and `--kernel backports` to have
  that kernel from the first boot. [debian/hardware-quirks.md](debian/hardware-quirks.md)
  lists hardware that needs them; Claude checks it against the survey.
- UEFI only. RAID, LVM, btrfs and ZFS are not supported; set those disks up
  after install.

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

On a worker machine (see the question above) it also sets GNOME to never
suspend on AC, to blank the screen after 10 minutes and to skip animations
(remote desktop), and warns if no SSH server is running.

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

## Standard tools in a container

`tools` runs the AWS CLI, `gh`, git, jq, ripgrep, Node, Python, the Docker CLI,
the devcontainer CLI and a few others from one image, so a machine needs
nothing but Docker. `install.sh` installs it. On a machine you don't want to
provision, fetch just the script; the first run builds the image from GitHub:

```sh
mkdir -p ~/.local/bin
curl -fsSL https://raw.githubusercontent.com/SomeEngineer42/workstation/main/common/bin/tools -o ~/.local/bin/tools
chmod +x ~/.local/bin/tools
~/.local/bin/tools
```

```sh
tools                               # a shell with everything
tools aws sts get-caller-identity   # one command
tools --update                      # rebuild with the newest versions
tools --versions
```

- Nothing in the image is pinned, so `tools --update` is the whole upgrade
  story. After 30 days it reminds you. A failed update keeps the old image.
- It sees the current repo at its real path, plus `~/.aws`, `~/.ssh`,
  `~/.config/gh`, your git config and the SSH agent, so logins are shared with
  the host. It never mounts all of `~`. Anything else written is discarded.
- Without an identity (below), `gh` logins the host keeps in its keyring aren't visible inside. Run
  `tools gh auth login` once; that stores the token in plain text in
  `~/.config/gh/hosts.yml`.
- On a Mac, the browser can't reach the container to finish a login: use
  `aws login --remote` or `aws sso login --use-device-code`. The SSH agent
  isn't passed through there either.
- `--docker` adds the host's Docker socket, which amounts to root on the host,
  for things like `tools --docker devcontainer up --workspace-folder .`.
- Project tools such as the CDK stay in each project's `package.json`.

### More than one GitHub or AWS account

Put a name in a `.tools-identity` file in any folder, and everything below it
uses that identity's own logins. The nearest file going up wins, so one in `~`
is the default:

```sh
echo personal > ~/.tools-identity
echo business > ~/dev/github.com/my-business/.tools-identity

cd ~/dev/github.com/my-business/some-repo
tools --identity          # business (from ...)
tools gh auth login       # signs in for business only
```

- Each identity lives in `~/.config/tools/<name>/`: `gh/` and `aws/` are
  mounted over `~/.config/gh` and `~/.aws`, so each has its own active `gh`
  account and its own `default` AWS profile. An optional `env` file adds
  `KEY=value` lines.
- `gh` tokens are stored there in plain text, readable only by you.
- A `.tools-identity` inside a repo is ignored, so a cloned repo can't choose
  which logins it gets. `AWS_PROFILE`, `GH_TOKEN` and AWS keys set in your shell
  are ignored too, because they would override the identity.
- Only `tools` reads this. The host's own `gh` and `aws`, and devcontainers that
  mount `~/.aws`, still use the host's logins. Git's name, email and key come
  from your git config (`includeIf`).

To add a tool, edit [containers/tools/Dockerfile](containers/tools/Dockerfile)
and try it before pushing:

```sh
TOOLS_CONTEXT=$PWD/containers/tools common/bin/tools --update
```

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

- Checks every repo in parallel and runs `git pull --ff-only` only when it's on
  its default branch with no uncommitted changes (gives up after
  `ONGOING_PULL_TIMEOUT`, default 60s). A repo on any other branch, or on a
  detached HEAD, is assumed to be work in progress and left exactly as it is;
  it never switches branches.
- The default branch comes from origin on every run, so a default changed on
  the server is picked up and the local `origin/HEAD` refreshed. The cached one
  is the fallback when origin can't be reached.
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
  external at its native resolution and highest refresh, laid out
  left-to-right by connector name. First external is primary. Native = the
  largest mode with the EDID-preferred mode's aspect ratio (the Odyssey Neo G9
  prefers 3840x1080 over HDMI, though the panel is 5120x1440).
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

Optional, per machine (not installed): `~/.config/fixdisplays/max-refresh`,
one `<EDID product> <max Hz>` per line, `#` comments. Use it when a link lists
modes it can't carry, e.g. an HDMI cable that fails HDMI 2.1 FRL training
(`HDMI FRL link training failed` in `journalctl -k`): 120/144 Hz then blanks
the screen and re-hotplugs. Product names are in `~/.config/monitors.xml`.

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
