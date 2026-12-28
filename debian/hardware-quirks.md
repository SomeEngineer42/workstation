# Hardware quirks

Hardware that needs something special when installing Debian. The
`/new-machine` skill looks up what `debian/survey.sh` prints here. Match on
the PCI id, not the disk's name: `nvme0` and `nvme1` can swap between boots.

This repo is public: describe hardware here, not people, places or hostnames.

## Kingston RBUSNS8154P3512GJ, 512 GB NVMe (PCI id `2646:5008`)

**Problem:** after sleep (s2idle) the machine sometimes doesn't come back, or
comes back with its filesystem read-only. Seen in an ASUS TUF Dash F15
FX516PM with drive firmware E8FK11.C. This drive is the suspect, not proven:
the log is on the filesystem that fails, so the moment itself was never
recorded.

**Required plan lines, both of them, wherever the drive ends up:**

```
kernel=backports
kernel_args=nvme.quirks=2646:5008:simple_suspend
```

`simple_suspend` shuts the drive down fully for sleep. The `nvme.quirks`
option only exists in Linux 7.0 and later. Debian 13's stable kernel is 6.12
and ignores it without an error, hence `kernel=backports`.

**Layout:** if there is another healthy NVMe or SSD, put the OS on that one,
even if this drive looks as fast. Use this one for `/home` or `/data`, or
leave it out. In the FX516PM the other drive is an SK hynix HFM512GD3JX013N
(`1c5c:174a`), which has shown no problems: OS there. `/home` on this drive
is still exposed if the fix ever misses, so recommend backups, and say that
leaving it out is the safest choice if the other disk is big enough.

**Btrfs pool (`pool=`):** advise against putting this drive in one. The pool
holds the OS, so one bad resume can take down the whole system. If the user
wants it anyway, keep both plan lines above and turn sleep off after the
first boot. That also stops the lid from suspending the laptop:

```sh
sudo systemctl mask sleep.target suspend.target hibernate.target \
    hybrid-sleep.target suspend-then-hibernate.target
```

**After the first boot, before the first sleep:**

```sh
uname -r                                  # 7.0 or later
cat /sys/module/nvme/parameters/quirks    # 2646:5008:simple_suspend
```

If the second file is missing or empty, the fix is not active: don't let the
machine sleep. Picking the older stable kernel in GRUB also turns it off.

**Evidence** (one machine, May to December 2026): 6 of 18 sleeps never
logged a resume without the option, 1 of 24 with it. So it helps a lot but
may not be complete. `mem_sleep=deep` was tried once instead and failed.

## Laptops with Intel VMD (disks at PCI addresses like `10000:e1:00.0`)

Nothing to do. Debian's initramfs includes the `vmd` driver, so leave VMD as
it is in the firmware setup.

## Laptops with Intel plus NVIDIA graphics (FX516PM: GeForce RTX 3060 Mobile, `10de:2520`)

`bootstrap.sh` installs no NVIDIA driver, so the first boot uses the Intel GPU
and nouveau. Tell the user, and don't add nouveau blacklist arguments to the
plan: without the NVIDIA driver they can leave ports wired to that GPU (HDMI
on the FX516PM) dead. If an external monitor stays dark, use the laptop's own
screen.

When this GPU runtime-suspends under nouveau, monitors on its HDMI port are
not detected. `install.sh` installs `80-nvidia-hdmi-awake.rules`, which keeps
it awake (it uses more battery). Until the first login has run it, HDMI may
stay dark. Check with `cat /sys/bus/pci/devices/0000:01:00.0/power/control`: `on`.

Leave the proprietary driver until the new system is up and has a backup. It
is built by DKMS against the running kernel, and Debian 13's 550 driver is
much older than the backports kernel, so that build may fail. Not tried yet:
update this entry with what worked.
