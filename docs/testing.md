# Testing

What the test scripts check, which combinations the CI runs, and what no
test covers yet. Each script's header lists all of its options.

| Script                         | What it tests                                                      | Run by the CI |
|--------------------------------|--------------------------------------------------------------------|---------------|
| `scripts/test-install`         | the ISO: installs with lunar-install in a VM, boots the result     | yes, 24 tests |
| `scripts/test-install-proxmox` | the same on a Proxmox VE node (`test-install -H proxmox`)          | no            |
| `scripts/test-cloudimage`      | the cloud image: NoCloud provisioning, under BIOS and UEFI         | yes, 2 tests  |
| `scripts/test-kernel-iso`      | boots another kernel against an existing ISO, for kernel debugging | no            |
| `scripts/run-tests`            | a suite of the above from `conf/tests`, with a summary table       | its list      |

## The installer test

`scripts/test-install ISO` drives the interactive installer the way a user
would, over the serial console, and checks the installed system:

1. Creates a throwaway VM (2 GB, 2 cores, 10 GB disks by default) and boots
   the ISO.
2. Steps through lunar-install: disk selection, partitioning (express, or
   prepared through the guest agent for RAID, `-f` and `-M`),
   encryption and volume groups with `-L` and `-M`, filesystems, swap,
   boot loader, the package transfer, the root password.
3. Reboots into the installed system. With grub2, root logs in on the
   serial console that the installer set up for it.
4. Checks through the guest agent: systemd reports `running`, no failed
   units, / is on the installed disk (not the live boot), / has the expected
   filesystem, swap is active, `/bin` is merged into `/usr`; with `-u -g`,
   the firmware booted Lunar's grub2 entry ("Lunar Linux",
   `\EFI\lunar\grubx64.efi`) and
   `\EFI\BOOT\BOOTX64.EFI` is a copy of it, the grub2 fallback. It
   prints the kernel, command line, mounts and package count. With `-u -g`
   it then deletes that entry and boots again: the firmware must find the
   fallback. With `-L` and `-M` it also checks what `/`, `/home` and swap
   are on, the active volumes and `/etc/crypttab`. With LUKS it enters the
   passphrase once at boot, on the serial console with grub2 and on the VGA
   console with systemd-boot (a second question fails the test), and checks
   that the passphrase is in no file or command line and that there are no
   key files. See [installer-storage.md](installer-storage.md).
5. With `-x N`: removes RAID member disk N, boots again and checks that
   md0 comes up degraded and the system still reaches `running`.

The VM is destroyed when the test passes and kept for inspection when it
fails. The serial console goes to a log file (`-o`); every wait reports once
a minute what it waits for and the end of the console, and `-T` (default 45
minutes) fails a test that hangs, naming the phase it was in.

A failed test on qemu also saves the VM's VGA screen and three samples of
its CPU registers next to the serial log (`NAME.png` and `NAME.cpu.txt` for
`-o NAME.log`), before it stops the VM. They are all there is of a system
that hangs before it writes to the serial console. `test-cloudimage` does
the same, and saves the serial console too, when `EVIDENCE_DIR` is set.

Two hosts:

- **qemu** (default): QEMU/KVM on the machine itself, no root and no
  network needed (the installer installs from the ISO). OVMF comes from the
  edk2-ovmf module (`/usr/share/edk2/x64`) or qemu's bundled firmware.
- **proxmox**: a Proxmox VE node, run there as root (`-H proxmox`, or the
  `test-install-proxmox` wrapper).

The options that pick what gets tested:

| Option      | Tests                                                                                                                                   |
|-------------|-----------------------------------------------------------------------------------------------------------------------------------------|
| (none)      | BIOS (SeaBIOS), grub2 in the MBR, a virtio SCSI disk, express partitioning                                                              |
| `-u`        | UEFI (OVMF, q35) and systemd-boot                                                                                                       |
| `-g`        | with `-u`: grub2 instead of systemd-boot; no grub2 disk question, Lunar's entry booted, then a boot through the fallback without it     |
| `-n`        | an NVMe disk (`/dev/nvme0n1pN` names)                                                                                                   |
| `-r N`      | / on an md RAID array over N disks, made in the installer's RAID step; the disks are found by their serials, as the kernel names vary   |
| `-l 5`      | RAID5 instead of RAID1 (needs `-r 3` or more)                                                                                           |
| `-B`        | RAID with BIOS but no BIOS boot partitions: the installer must refuse grub2 and warn; the test then fixes the partitions and retries    |
| `-x N`      | after the checks, boot again without RAID member disk N (0 is the first, with /boot under UEFI)                                         |
| `-f FS`     | / on ext4, xfs, btrfs, ext3 or ext2, without a separate /boot (with `-u` the installer must first refuse to go on without a vfat /boot) |
| `-L LAYOUT` | the guided layout `lvm`, `encrypted` or `encrypted-lvm`; not with `-r`, `-f` or `-M`                                                    |
| `-M home`   | / on a plain partition, /home on LUKS                                                                                                   |
| `-M raid`   | with `-r 2`: LUKS on md0, the group `lunar` on that, / on its volume `root`                                                             |
| `-M keep`   | a reinstall: / is formatted and /home, both LUKS with one passphrase, is kept with a file in it                                         |

## The cloud image test

`scripts/test-cloudimage IMAGE.qcow2 [bios|uefi|both]` boots the cloud image
on a 12 GB overlay disk with a generated NoCloud seed (user-data,
meta-data, network-config) and checks over SSH:

- cloud-init finished and `cloud-init status` exits 0
- the hostname from the seed is set
- the seed's user exists with its SSH key and passwordless sudo
- the root filesystem grew to fill the disk
- `write_files` and `runcmd` ran
- SSH password authentication is off (`ssh_pwauth: false`)
- the default user `lunar` exists and root's password is locked
- merged /usr with sbin merged into bin (`/bin`, `/sbin` → `usr/bin`;
  `/usr/sbin`, `/usr/local/sbin` → `bin`), and systemd doesn't report the
  system as tainted `unmerged-usr` or `unmerged-bin`
- systemd reports `running`
- it booted through the expected boot loader: grub2 under BIOS,
  systemd-boot under UEFI
- the guest agent answers
- a second boot: cloud-init still exits 0, and the SSH host keys and the
  network configuration are unchanged

It needs qemu with user-mode networking (libslirp) for the SSH port
forward. With KVM both firmwares take about 2 minutes.

## What the CI runs

The Jenkins pipeline (`iso/Jenkinsfile` in
[lunar-linux/lunar-ci](https://github.com/lunar-linux/lunar-ci)) builds
the ISO and the cloud image from scratch every week, then runs two test
branches in parallel on the build host:

**Installer tests**, one VM at a time. The suites are in `conf/tests`,
which the pipeline reads with `scripts/run-tests -l SUITE`: `TESTS=full`
(the weekly default) runs all 24; `TESTS=smoke` only the first two;
`TESTS=pr` (the default of the moonbase PR builds) the 14 that install and
boot every disk type, RAID level and filesystem, and encrypted LVM under
BIOS and UEFI, without the degraded and
broken-boot RAID tests (`raid1-bios-B` and the four `-x` tests), which the
weekly build covers.

| Test                   | Options               | Catches                                                                                             |
|------------------------|-----------------------|-----------------------------------------------------------------------------------------------------|
| `scsi-bios`            | (defaults)            | the basic BIOS install: grub2, express partitioning                                                 |
| `scsi-uefi`            | `-u`                  | the basic UEFI install: ESP as /boot, systemd-boot                                                  |
| `nvme-bios`            | `-n`                  | NVMe partition names, grub2 on NVMe                                                                 |
| `nvme-uefi-grub2`      | `-n -u -g`            | the same with UEFI and grub2: no disk question, its EFI entry booted, the fallback boots without it |
| `raid1-bios`           | `-r 2`                | / on RAID1, grub2 on every member disk, md in the initramfs                                         |
| `raid5-bios`           | `-r 3 -l 5`           | / on RAID5                                                                                          |
| `raid1-uefi`           | `-r 2 -u`             | RAID1 root with the ESP outside the array                                                           |
| `raid5-uefi`           | `-r 3 -l 5 -u`        | RAID5 root with UEFI                                                                                |
| `raid1-bios-B`         | `-r 2 -B`             | the installer's check for missing BIOS boot partitions                                              |
| `raid1-bios-x0`        | `-r 2 -x 0`           | booting degraded without the first disk (grub2 on the second, the initramfs starting md0 degraded)  |
| `raid5-bios-x0`        | `-r 3 -l 5 -x 0`      | the same for RAID5                                                                                  |
| `raid1-uefi-x1`        | `-r 2 -u -x 1`        | booting degraded under UEFI without the second disk                                                 |
| `raid5-uefi-x1`        | `-r 3 -l 5 -u -x 1`   | the same for RAID5                                                                                  |
| `xfs-bios`             | `-f xfs`              | / on xfs with no separate /boot: grub2 reads the kernels from xfs                                   |
| `xfs-uefi`             | `-f xfs -u`           | the installer refusing to go on without a vfat /boot, then / on xfs with the ESP as /boot           |
| `btrfs-bios`           | `-f btrfs`            | / on btrfs, grub2 reading the kernels from it                                                       |
| `raid1-xfs-bios`       | `-r 2 -f xfs`         | md0 formatted as xfs                                                                                |
| `lvm-bios`             | `-L lvm`              | the guided LVM layout: / and swap on volumes                                                        |
| `crypt-uefi`           | `-u -L encrypted`     | the guided encrypted layout: / on LUKS, swap file, passphrase on the VGA console                    |
| `crypt-lvm-bios`       | `-L encrypted-lvm`    | guided LVM on LUKS with grub2, passphrase on the serial console                                     |
| `crypt-lvm-uefi`       | `-u -L encrypted-lvm` | the same with systemd-boot, passphrase on the VGA console                                           |
| `crypt-home-bios`      | `-M home`             | an encrypted /home only, unlocked after / is mounted                                                |
| `raid1-crypt-lvm-bios` | `-r 2 -M raid`        | LVM on LUKS on RAID1                                                                                |
| `crypt-keep-home`      | `-M keep`             | a reinstall that keeps an encrypted /home                                                           |

**Cloud image tests**: `cloudimage-bios` and `cloudimage-uefi`, in every
suite.

`TESTS=none` skips both branches. For an i686 build the UEFI tests and the
cloud image tests are left out (a 32-bit kernel can't boot on 64-bit UEFI,
and the cloud image is x86_64 only).

Each build keeps, as artifacts: a summary table per branch
(`tests/summary.txt`, `cloudtests/summary.txt`), the JUnit reports Jenkins
shows on the build's Test Result page, each test's output (`.out`) and each
installer test's serial console log (`.log`).

## Not covered

- **RAID1 under UEFI without the first disk** (`-r 2 -u -x 0`): only the
  first disk has an EFI system partition, so this fails today; see
  [known-issues.md](known-issues.md).
- **ext3 and ext2 roots**: `test-install -f` can check them, but no suite
  does.
- **i686**: the pipeline can build and test it (`ISO_ARCH=i686`), but the
  weekly run is x86_64 only.
- **The cloud image on Proxmox**: the CI boots it in plain QEMU, not as a
  Proxmox clone with its cloud-init drive.
- Anything the tests don't drive: other boot loaders (lilo), network
  or proxy settings in the installer, a non-default kernel, the
  live system itself beyond starting the installer.

## Running the suites with make

The make targets run a suite against the images this tree built; they
never start a build.

| Target                    | Runs                                                          |
|---------------------------|---------------------------------------------------------------|
| `make test-smoke`         | the `smoke` installer tests with QEMU/KVM here, one at a time |
| `make test-pr`            | the `pr` installer tests the same way                         |
| `make test-full`          | the `full` installer tests the same way                       |
| `make test-smoke-proxmox` | the `smoke` installer tests on a Proxmox VE node, over ssh    |
| `make test-pr-proxmox`    | the `pr` installer tests the same way                         |
| `make test-full-proxmox`  | the `full` installer tests the same way                       |
| `make test-cloudimage`    | only the cloud image test                                     |

`make test` is `make test-smoke`. The installer test targets also run the
cloud image test (BIOS and UEFI, QEMU here) alongside, as `TEST_CLOUDIMAGE`
says:

- `auto` (default): when there is a cloud image (`make cloudimage`; x86_64
  only). If one of its inputs is newer, so that `make cloudimage` would
  build it again, it is tested anyway, with a warning.
- `yes`: it must be there and up to date, else the target fails before any
  test runs.
- `no`: never.

`make test-cloudimage` tests only the cloud image; it fails when there is
none and warns when it is out of date.

For an i686 ISO the UEFI tests are left out. The results go to
`test-results/` (emptied first): `NAME.out` for each test's output,
`NAME.log` for an installer test's serial console, and `summary.txt`, the
table that is also printed at the end. make fails when a test does.

The `TEST_` settings go in `conf/tests.config` (copy
`conf/tests.config.in`), or on the make command line
(`make test-full TEST_CLOUDIMAGE=yes`), which wins. They are kept out of
`conf/config` because the installer, ISO and cloud image layers depend on
that file: a change there rebuilds them, a change in `conf/tests.config`
rebuilds nothing.

The `-proxmox` targets need the node in `conf/tests.config`: `TEST_PVE_HOST`
(`user@host`, root on the node) and, when test-install's defaults don't fit,
`TEST_PVE_ISO_STORAGE`, `TEST_PVE_STORAGE`, `TEST_PVE_BRIDGE` and
`TEST_PVE_VLAN` (`none` for no tag). They copy the test scripts to a
temporary directory on the node, upload the ISO into the ISO storage unless
the same file is there, run the tests there, copy the results back and
remove the directory. `TEST_PVE_JOBS` (default 1) runs that many test VMs at
once: each has 2 GB of memory and up to three disks. A failed test keeps
its VM on the node.

For one test or a few, call the runner directly; `scripts/run-tests -h`
lists its options:

```sh
scripts/run-tests -t "raid5-uefi xfs-uefi" lunar-VERSION.iso
scripts/run-tests -R root@NODE -j 4 -s full lunar-VERSION.iso
```

## Running the tests by hand

On any x86_64 Linux host with KVM (`/dev/kvm` writable), qemu, python3 and,
for the cloud image, libslirp, xorriso and ssh:

```sh
scripts/test-install lunar-VERSION.iso                # BIOS, SCSI
scripts/test-install -u -r 3 -l 5 -x 1 lunar-VERSION.iso
scripts/test-cloudimage lunar-VERSION.qcow2 both
```

On a Proxmox VE node, as root:

```sh
scripts/test-install-proxmox -u /var/lib/vz/template/iso/lunar-VERSION.iso
```

Follow a running installer test with `tail -f` on its serial log. A failed
test keeps its VM: with qemu, its disks are in the work directory (`-w`);
with Proxmox, the VM stays on the node.

## Storage tests without a VM

These test the installer's LVM, LUKS and RAID code (`lunar-install/lib`)
without an ISO.

**Unit tests** (`tests/unit`) replace the storage commands with shell
functions, and need no root and no devices. They need Linux (bash 5, GNU
tools):

```sh
for f in tests/unit/*.sh; do echo "$f"; bash "$f" || break; done
```

**Acceptance tests** (`tests/acceptance/ac-*.sh`) and **integration tests**
(`tests/integration`, all but `common.sh`) use real LUKS and LVM on loop
files, with a fake `dialog`. `tests/acceptance/run.sh` runs one file as root
in a privileged Docker container:

```sh
bash tests/acceptance/run.sh tests/acceptance/ac-7-encrypt-partition.sh
for f in tests/acceptance/ac-*.sh; do bash tests/acceptance/run.sh "$f"; done
for f in tests/integration/*.sh; do
  [ "${f##*/}" = common.sh ] || bash tests/acceptance/run.sh "$f"
done
```

It exits with 0 on pass, 1 on failure and 3 when it could not run the test.

- On a Mac, the repository must be in a folder that Docker shares.
- Tests on loop devices run one at a time: they queue on a lock. A test
  refuses to start when device-mapper names `cryptN` or `lunar*` exist
  already, as on a Linux host that uses them itself.
- Each test has 60 seconds, not counting the wait for the lock.
- The image `lunar-iso-storage-test` is built on first use. Remove it after
  changing `tests/acceptance/Dockerfile`.

On a Mac, the unit tests run in the same image:

```sh
docker run --rm -v "$PWD":/repo:ro -w /repo lunar-iso-storage-test \
  bash -c 'for f in tests/unit/*.sh; do echo "$f"; bash "$f" || break; done'
```
