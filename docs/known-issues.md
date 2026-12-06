# Known issues

Open problems in the installer and the ISO that need a decision before
they can be fixed. Each entry says what happens, why, and the options
with their trade-offs. Tested with `scripts/test-install-proxmox`
(Proxmox VE, QEMU) unless noted.

## Software RAID with UEFI: only the first disk can boot

**Status:** open, needs a decision. Part of #102 (problem 3).

### What happens

The installer has no way to make a UEFI system on software RAID boot
from every disk. With the layout the installer can set up today:

- each disk: an EFI system partition (ESP) + a Linux RAID partition;
- `/` on md0 (RAID1 or RAID5), the first disk's ESP mounted as `/boot`;
- systemd-boot, the kernels and the initramfs on that one ESP

the system boots and runs fine, and it keeps booting with any other disk
missing. Without the first disk it doesn't boot: the other ESPs are empty.
Tested: RAID1 over two disks, first disk removed; the firmware found no
boot loader and fell through to the next boot device.

| Layout                                               | Disk removed | Boots?                  |
|------------------------------------------------------|--------------|-------------------------|
| RAID1, BIOS, grub2 on every disk                     | first        | yes, degraded (`[2/1]`) |
| RAID5 (3 disks), BIOS, grub2 on every disk           | first        | yes, degraded (`[3/2]`) |
| RAID1, UEFI, systemd-boot on the first ESP           | second       | yes, degraded           |
| RAID5 (3 disks), UEFI, systemd-boot on the first ESP | second       | yes, degraded           |
| RAID1, UEFI, systemd-boot on the first ESP           | first        | **no**                  |

So on UEFI, RAID protects the data but not the ability to boot.

### Why it isn't simply "put the ESP on the array"

The firmware reads the ESP as a plain FAT partition; it knows nothing
about md. An ESP on an md device only works with metadata 1.0 (the md
superblock at the end, so the start of the partition looks like FAT),
and even then the firmware and systemd-boot write to the ESP (the
systemd-boot random seed on every boot, firmware capsule updates) through
one member only, behind md's back. The mirror then differs without md
knowing, and a later resync can copy either version.

### Options

|                                                         | How                                                                                                                                                                                  | For                                                                         | Against                                                                                                                              |
|---------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------|
| **A. Warn**                                             | Refuse an ESP on an md device; warn that only the first disk is bootable                                                                                                             | Trivial                                                                     | Not redundant                                                                                                                        |
| **B. systemd-boot on every ESP**                        | Every member gets systemd-boot, the kernels and the initramfs; a hook copies `/boot` to the other ESPs after each kernel or initramfs change (a lunar plugin or a systemd path unit) | Keeps systemd-boot                                                          | The copy has to work on every kernel update, forever; a missed copy leaves an old kernel on the other disks                          |
| **C. ESP on md RAID1, metadata 1.0**                    | One `/boot` on a RAID1 array the firmware sees as FAT (Fedora's installer offers this)                                                                                               | One `/boot`, nothing to copy                                                | Firmware and boot loader writes go to one member only (see above)                                                                    |
| **D. grub2 EFI, an ESP per disk, `/boot` on the array** | Each ESP holds only grub's EFI binary, installed on every disk with its own EFI boot entry; the kernels and initramfs live on md0, which grub reads                                  | Redundant, nothing to copy on kernel updates (grub's binary rarely changes) | grub2 instead of systemd-boot on UEFI RAID; the installer's grub2 UEFI code needs work (today it requires `/boot` itself to be vfat) |

**Proposal:** D for UEFI with a RAID root, and A as the fallback when
systemd-boot is chosen anyway. D matches what the BIOS path already does
(grub2 on every member disk, kernels on the array), and it's the only
option that stays redundant without a copy step that can silently fail.

**Questions for the team**

- Is grub2 on UEFI acceptable for RAID installs, or must it be
  systemd-boot (then B)?
- Where should the ESPs be mounted with D: `/efi` (systemd's convention)
  or `/boot/efi`?
- Should the express RAID option (planned) always use D on UEFI?

## Degraded RAID boot waits about 2½ minutes

**Status:** open, low priority.

With a RAID member missing, the initramfs waits for it before it starts
the array degraded: in the tests about 140 s from power-on to a running
system, instead of about 10 s. That is dracut's normal behaviour (it
waits for all members first, then forces the degraded start), but on the
console it looks like a hang. Options: tell the user (a dracut hook that
prints why it waits), or shorten the wait (`rd.retry=`), at the cost of
starting arrays degraded on slow disks.

## BIOS: grub2 must see enough RAID members through the firmware

**Status:** not a bug in the installer; worth documenting for users.

grub2 reads `/boot` from the array through the BIOS disk services, so it
can only use disks the firmware gives a BIOS drive number to. For RAID1
one disk is enough; RAID5 needs two of three. Some firmware only maps the
disks in its boot order (Proxmox/SeaBIOS does this: the test puts every
member in the boot order). If grub stops at `grub rescue>` with
`disk 'mduuid/…' not found`, add the other member disks to the firmware's
boot order.

## Still open from #102

- **10.** `lunar-autoinstall` has no RAID support (unattended installs).

Fixed so far: the grub2 install disk for NVMe and md roots (with grub2 on
every member disk), loading `md_mod` in the live system and in the
installed initramfs, the 0xFD warning, the metadata menu, mdadm's terminal
questions, the md device nodes, arrays lost after a rescan, the "used"
tag of started arrays, `mdadm.conf`, and a failed boot loader install now
stops and tells the user instead of carrying on.
