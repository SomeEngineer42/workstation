---
name: new-machine
description: Install Debian on a new machine booted from a live USB. Surveys its disks, asks what the machine is for, recommends a disk layout, dry-runs debian/bootstrap.sh and hands the install over to the user. Works on the workstation live USB itself, or over SSH to any Debian live system. Use when the user says "new machine", "set up a new box", "set up this machine", "install Debian on <host>", or "bootstrap from the live USB".
---

# New machine from a live USB

`debian/bootstrap.sh` does the install. Your job is to choose its settings
with the user, above all which disks get erased and what goes where, and to
ask as little as you can. You never type or see the disk passphrase or the
user's password: the script asks the user for those.

First work out where you are:

- **On the stick**: `/etc/workstation/defaults` exists. You are running on
  the workstation live USB, on the machine being installed. Follow the steps
  below as written.
- **Remote**: otherwise you are on an existing machine and the new one is a
  Debian live system on the network. Read "Remote mode" at the end first.

## 1. Survey (read only)

Run exactly this, which needs no permission prompt on the stick:

```bash
sudo /opt/workstation/debian/survey.sh
```

It prints firmware mode, CPU, RAM, every disk with its bus, size, whether it
spins, what is on it now, its stable `/dev/disk/by-id` name, SMART health,
and the defaults baked into the stick (user, full name, timezone). If it
says legacy BIOS, stop: the user must reboot and pick the stick's UEFI entry.

Then read `debian/hardware-quirks.md` in this repo and look up every NVMe PCI
id and the graphics hardware from the survey. When an entry matches, follow
it: it can add required plan lines and change which disk gets the OS. Tell
the user which entries matched. Don't skip this step: some of these faults
only show up days later, as a machine that dies in its sleep.

If the machine is a laptop, ask the user to keep it plugged in and the lid
open until the install has finished and rebooted. The live system does not
have the fixes the installed one gets.

## 2. Agree the layout

Tell the user in a few lines what you found: the disks in plain words, and
anything already on them that looks like data or another OS. Then ask, in
one go, only what you can't infer:

- what the machine is for (dev workstation, Docker or VM host, media or
  datasets, builds), if the hardware doesn't make it obvious;
- whether it is a worker machine: one they will reach over SSH, so on AC
  it never sleeps (the display still turns off). Not every machine is;
  ask even when the hardware makes the rest obvious;
- whether anything on the disks must be kept (only if they aren't blank);
- the hostname.

Use the stick's defaults for user, full name and timezone without asking;
show them in the plan so the user can object.

Then recommend one layout with a reason per disk:

- OS on the fastest disk (NVMe over SATA SSD over spinning). It always gets
  EFI, /boot and an encrypted root with a swapfile.
- A second fast disk suits `/home` (survives reinstalling the OS disk) or
  `/var/lib/docker` (image and build churn).
- An entry in `debian/hardware-quirks.md` overrides the two rules above.
- Spinning disks suit bulk storage at `/data`.
- Swap: 8G normally, about RAM size for big builds. No hibernation.
- A disk with a failing health check, or one the user wants to keep, is
  left out. Leaving a disk unused is fine.

A locked LUKS disk hides what is on it, so ask; don't call it empty. One
btrfs or LVM volume can also span several disks, and erasing any one of them
can destroy all of it. If the disks hold an old install, get a clear yes that
its backup exists off this machine and has been test-read.

By default each extra disk is its own ext4-on-LUKS filesystem (`data=`). If
the user wants `/` and `/home` spread over several disks as one space, use
`pool=` for the extra disks: one encrypted btrfs filesystem across them and
the OS disk. Don't suggest it yourself. Before planning it, tell them that
losing any one of those disks loses all of `/` and `/home`, and get a yes to
that. Pool only SSDs or NVMe disks, never a spinning or failing one, and swap
becomes compressed RAM. `/home` can't also be a `data=` disk.

If the user wants RAID, LVM across disks, mirrored btrfs or ZFS, say plainly
that it doesn't do that: install on the OS disk alone and set those disks up after first boot.

## 3. Save the plan and dry-run it

Write `/run/workstation/plan`, one `key=value` per line. Always use the
`/dev/disk/by-id/...` names from the survey, never `/dev/sdX`.

```
disk=/dev/disk/by-id/nvme-...
hostname=box
user=matt
fullname=Matt Example
timezone=America/New_York
swap=8G
worker=yes
data=/dev/disk/by-id/ata-...:/home
data=/dev/disk/by-id/ata-...:/data
```

For a btrfs pool, add `pool=/dev/disk/by-id/...` for each disk that joins
the OS disk; it may repeat.

Two more keys, only when `debian/hardware-quirks.md` or the user calls for
them:

- `kernel_args=` extra kernel arguments for every boot, space separated.
- `kernel=backports` boots the backports kernel from the start. Without it
  the first boot uses Debian's stable kernel, which silently ignores module
  options that are newer than it is.

Then check it, again with exactly this command:

```bash
sudo /opt/workstation/debian/bootstrap.sh --dry-run --plan /run/workstation/plan
```

Fix whatever it rejects. Show the user the ERASE lines it prints and get a
clear yes. If a quirk matched, also check that the printed `kernel:` line has
its settings. If they change their mind, rewrite the plan and dry-run again.

## 4. Hand over

Tell the user: "The plan is saved. Type /exit and the install starts. You
will be asked to type ERASE, then a disk passphrase and your password; after
that it runs by itself for 10 to 30 minutes and offers to reboot." If a quirk
matched, also give them its "after the first boot" check, since this session
won't be there. Then stop.
Do not run bootstrap.sh without `--dry-run` yourself and never pass `--yes`.

If you were started after a failed install, read the end of
`/var/log/bootstrap-apt.log` and `/var/log/bootstrap-debootstrap.log`,
explain the cause, and go back to step 3.

## After the reboot

The user types the disk passphrase and logs in. A terminal opens and runs
`debian/firstrun.sh` (install.sh, then `update`), which asks for their sudo
password. OpenSSH is on, so an existing machine can reach the new one as
`<user>@<hostname>` for anything else, such as disks that were left out.

## Remote mode

For a stock Debian live image, or to drive the workstation stick from
another machine. Ask for the new machine's IP (the stick shows it at boot).

- Workstation stick: your SSH keys are already authorized. Use
  `ssh user@<ip>` and the same `/opt/workstation/...` commands as above.
- Stock Debian live: the user first runs, on its console,
  `sudo apt update && sudo apt install -y openssh-server && ip -br a`
  (live user `user`, password `live`), then `ssh-copy-id user@<ip>` here.
  Copy this repo over and use `~/workstation` in place of `/opt/workstation`:

  ```bash
  tar -C "$(git rev-parse --show-toplevel)" -c . | ssh user@<ip> 'rm -rf ~/workstation && mkdir ~/workstation && tar -x -C ~/workstation'
  ```

Run the survey and the dry run through `ssh user@<ip> sudo ...`. Save the
plan on the new machine at `/tmp/plan`. For the real install, start this in
the user's terminal so they can answer its prompts, and tell them to switch
to it:

```bash
ssh -t user@<ip> sudo <repo>/debian/bootstrap.sh --plan /tmp/plan
```

Suggest this machine's timezone (`timedatectl show -p Timezone --value`) and
ask for the user name and full name, since a stock image has no defaults.
