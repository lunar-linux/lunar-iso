# LVM and encryption in the installer

lunar-install can install on LVM, on LUKS (LUKS2), on LVM on LUKS, and on
either of these on top of software RAID. There are two ways to set it up:

- a guided layout in step P, for one disk;
- your own partitions (step P), arrays (step W), encrypted devices (step
  Y), volume groups (step G), then mount points (step M).

## Guided layouts

Step P, `express_mkpart`, erases the disk and makes a GPT. Sizes of
partitions are in parted's units (1 MB = 1000 × 1000 bytes).

| Partition | Size | Content |
|-----------|------|---------|
| BIOS boot, without UEFI only | 1 MB | grub2 |
| /boot | up to 512 MB | ext4; with UEFI vfat, the EFI system partition |
| the rest | | depends on the layout |

The rest of the disk:

| Layout          | Menu entry                                  | Partitions                                  | /                  | Swap                            |
|-----------------|---------------------------------------------|---------------------------------------------|--------------------|---------------------------------|
| `standard`      | Plain partitions                            | root and swap                               | partition, ext4    | partition                       |
| `encrypted`     | Everything except /boot encrypted           | one, LUKS                                   | ext4 on LUKS       | the file `/swapfile` on /       |
| `lvm`           | LVM: volumes can be added and resized       | one, LVM, holding the volume group `lunar`  | volume `root`, ext4 | volume `swap`                  |
| `encrypted-lvm` | LVM, with everything except /boot encrypted | one, LUKS, holding the volume group `lunar` | volume `root`, ext4 | volume `swap`                  |

The group is called `lunar1`, `lunar2` and so on when another disk already
has a group `lunar`.

**Swap size.** About twice the memory on machines with up to 8 GB, about
the memory plus 2 GB above that, and never more than a tenth of the disk.

**Root size** (`lvm` and `encrypted-lvm`). The installer asks, in whole GB
(1024³ bytes). It proposes half of what is left after /boot and swap, at
least 20 GB, and never more than there is. What you don't use stays free in
the volume group. With only 1 GB left it doesn't ask.

The three layouts other than `standard` refuse a disk with less than 1 GB
left for root.

Before erasing, the installer closes the volume groups and encrypted devices
on the disk, after asking. It refuses a disk that is mounted, used as swap
or part of a started RAID array.

## Software RAID (step W)

An array is only a list of disks until you choose "start" in W. For an array
that isn't started:

- Its members and spares are not available in M, Y and G. The same goes for a
  disk with a member on it, and for partitions of a disk that is a member.
  Remove the member in W to use it elsewhere.
- W doesn't take what is selected in M, a disk with a selected partition on
  it, or anything that holds LUKS or LVM. Erase that first: LUKS in step Y,
  a volume group in step G, and what these don't list in a shell
  (`wipefs -a DEVICE`). If step G can't delete the group, erasing one of its
  disks can destroy all its volumes, also those on other disks.
- W hides partitions with old RAID metadata. To reuse one, enter it under
  "New".
- Running a partitioning program on a disk (step P), or a guided layout that
  starts to erase it, takes everything on that disk out of the array, also
  when the same partitions exist again. A message lists them; add them again
  in W.

"start" checks the members once more, because a shell can change disks too.
It refuses one that no longer exists, is selected in M, is mounted or used as
swap, or holds LUKS or LVM. To erase LUKS on a member, remove it from the
array first, as step Y doesn't show members.

The name of an encrypted device in such an array, such as `crypt0`, is not
given to another device while it is closed. Remove it from the array to free
the name.

A started array can't be changed in W. Use it in Y, G or M like a partition.

## Encrypting (step Y)

Y lists partitions, RAID arrays and logical volumes of at least 32 MB that
can be encrypted, unlocked or closed:

- **Not encrypted**: encrypt it. Its content is lost, but the old data is
  not overwritten: parts of it can stay readable on the disk until new data
  replaces it. This is also true for the encrypted guided layouts. The new
  device is opened as `/dev/mapper/cryptN`.
- **Locked**: unlock it and keep the data, encrypt it again, or remove the
  encryption and the data. The last two don't need the old passphrase.
- **Open**: close it, or remove the encryption and the data. Both are
  refused while a volume group, step M or a RAID array uses it.

A passphrase has at least 8 characters: unaccented letters, digits, spaces
and symbols. For a second device the installer offers the same passphrase
again. A forgotten passphrase can't be recovered.

## Volume groups (step G)

G lists the volume groups. You can:

- create a group from partitions, RAID arrays and open encrypted devices
  (press Space to select them in the list, then Enter);
- add one of these to a group;
- create a volume, in whole GB (the largest number offered takes all free
  space);
- delete a volume (pick it in the list) or a group.

The list also has locked encrypted partitions and disks of other volume
groups. Selecting one means **giving up everything on it**, and G asks first:

- **Locked**: the encryption and the data are removed. To keep the data,
  unlock it in step Y instead.
- **In another group**: that whole group is deleted, also its volumes on other
  disks. To keep it, select its volumes in step M instead. G refuses while one
  of its volumes is selected in step M, mounted or open in step Y, and when it
  can't change the group (see below).

What has a mount point in step M, or is in a RAID array that isn't started,
is not in the list.

G warns before it mixes encrypted and unencrypted disks in one group. It
doesn't resize volumes or take a disk out of a group: use `lvresize` or
`vgreduce` in the shell. It doesn't change a group with a missing disk, an
exported one, or one with a volume that has unusual characters in its name.

A new volume has no filesystem. Select it in step M, as root, as another
mount point or as swap.

### Two groups with the same name

This happens when a disk from an older install also has a group `lunar`,
for example to keep its `/home`. At boot LVM may activate only one of them.
The installer warns when such a disk is unlocked and again in step T, and
shows the command to rename one, by its UUID:

```sh
vgrename UUID NEWNAME
vgchange -ay NEWNAME
```

After leaving the shell, select the volumes in step M again under the new
name. A selected device that changed or is gone is dropped from the
selection.

## /boot and boot loaders

`/boot` must be a plain partition (or RAID array), neither encrypted nor on
LVM, because the boot loader reads the kernels from it. **It is not
encrypted**: someone with access to the disk can read or change the kernel
and initramfs.

With `/` on LUKS or LVM, use grub2 or systemd-boot. lilo and grub (legacy)
can't. Step T names the problem and asks before installing a system that
won't boot.

## Swap

Swap is encrypted when it is a volume of an encrypted group, or a file on an
encrypted filesystem. A plain swap partition is not, and neither is a swap
file on an unencrypted filesystem. If something else is encrypted and swap
isn't, step T warns: passwords and keys in memory can end up on the disk.

## What the installed system gets

Step T derives all of this from the devices below those selected in step M,
including groups and encrypted devices that existed before.

### /etc/crypttab

```
crypt0 UUID=<LUKS UUID> none luks,discard,x-initrd.attach
crypt1 UUID=<LUKS UUID> none luks,discard
```

It has one line for each encrypted device below a selected filesystem or
swap, and for **every encrypted disk of a volume group in use**, also a disk
that holds no selected volume: LVM needs all disks of a group. An open
device that nothing uses is left out.

- `none`: no key file, the passphrase is asked for.
- `discard`: see [TRIM](#trim).
- `x-initrd.attach`: set on the devices below `/` and `/usr`. dracut copies
  these lines into the initramfs, which opens them; the others are opened
  later in the boot. A `rd.luks.uuid=` in dracut's configuration would not
  do this: systemd's cryptsetup generator reads only the real kernel command
  line.

A `crypttab` that was not written by the installer is kept as `crypttab-`.

### /etc/fstab

The fstab style menu applies to volumes and encrypted devices as to
partitions: device names (`/dev/lunar/root`, `/dev/mapper/crypt0`), the
UUID of the filesystem (not of the LUKS header), or labels.

### dracut

`/etc/dracut.conf.d/02-storage.conf`, written when LVM or LUKS is in use:

```
add_dracutmodules+=" crypt systemd-cryptsetup lvm "
kernel_cmdline+=" rd.lvm.lv=lunar/root "
```

dracut runs in a chroot and can't detect these itself, so the modules are
named. `rd.lvm.lv=` names the volumes of `/` and `/usr`, which the initramfs
must activate.

With RAID, the installer also writes `/etc/mdadm.conf` and
`02-raid.conf`, which lists the arrays (`rd.md.uuid=`). Without LVM and
LUKS it adds `rd.auto=1`. With them it leaves `rd.auto` out, as dracut
would then open every LUKS device it finds, also those of other systems.

## At boot

The passphrase is asked for on the console. Type it with the keymap chosen
in the installer. If you change the keymap after setting a passphrase, the
installer tells you which keys you will be typing with.

systemd tries an entered passphrase on the other encrypted devices too, so
devices that share one need one question.

**Memory.** Unlocking a LUKS2 device takes a fair amount of memory, and how
much is fixed when the device is encrypted, based on the machine that does
it. A virtual machine cut down to very little memory after the install may
fail to unlock. `cryptsetup luksConvertKey --pbkdf-memory KB DEVICE`, run
before shrinking it, lowers the cost of a passphrase.

## Growing root

Free space in the group can be given to a volume while the system runs:

```sh
vgs                                # VFree: what is left
lvextend -r -L +50G lunar/root     # -r grows the filesystem too
```

## Opening an encrypted system from a live CD

Boot the Lunar ISO and use a shell. Set your keymap first
(`localectl set-keymap NAME`). `lsblk -f` shows the partitions; the LUKS one
has the type `crypto_LUKS`. With RAID, run `mdadm --assemble --scan` first.
Use the names from the system's crypttab (`crypt0`, ...).

```sh
cryptsetup open /dev/sda3 crypt0   # your LUKS partition
vgchange -ay                       # with LVM
mount /dev/lunar/root /mnt         # without LVM: /dev/mapper/crypt0
mount /dev/sda2 /mnt/boot          # your /boot partition
```

After a guided layout, /boot and the LUKS partition are partitions 1 and 2
with UEFI, 2 and 3 with BIOS.

To work inside the system, for example to rebuild the initramfs:

```sh
mount --rbind /dev /mnt/dev
mount --rbind /sys /mnt/sys
mount -t proc proc /mnt/proc
chroot /mnt /bin/bash
```

## TRIM

TRIM is passed through the encryption when every disk below a device
supports it (and there is no dm-integrity layer): crypttab gets `discard`.
This lets an SSD know which blocks are free, but it also **shows anyone who
reads the raw disk which blocks are unused**, and from that roughly how much
data there is and sometimes which filesystem.

To turn it off, remove `discard` from `/etc/crypttab` and rebuild the
initramfs, which has its own copy of the `x-initrd.attach` lines.

Filesystems and swap get the `discard` option in fstab by the same rule:
every disk below must support TRIM. For NVMe disks the kernel is asked, as
for crypttab; for all other disks `hdparm` is, which can't tell for virtio
disks or for a filesystem directly on a RAID array. These get no `discard`
in fstab.
