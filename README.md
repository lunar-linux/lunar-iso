# lunar-iso

Builds the Lunar Linux install ISO and the Lunar cloud image (qcow2) from
source.

## Goal

The build should be as self-sufficient as possible and produce as many of
its own binaries as it can, so that porting to other platforms stays easy.
Keep this in mind when you change the scripts: prebuilt binaries in this
tree should be kept to a minimum.

Files on the images that no module installs ("alien" files) should also be
kept to a minimum. Modules should provide them wherever they can. The
exceptions live in `template/`. Please do your utmost not to add files to
`template/` that really (really (really)) don't need to be there.

## Requirements

The build no longer needs a Lunar host. It starts with an LFS-style
temporary toolchain built from source with the host's compiler, so any
Linux distribution with a working toolchain can run it.

- Root access on a full VM or a bare-metal machine, not a container. The
  build chroots into the tree with bind mounts of `/dev`, `/proc` and `/sys`,
  and `make cloudimage` uses loop devices.
- Host tools: bash as `/bin/bash`, gcc, g++, make, bison, gawk, texinfo,
  perl, python3, xz, rsync, wget or curl, and git for `make moonbase-git`.
  The makefiles and scripts need bash; a POSIX sh is not enough. Make runs
  its recipes with `/bin/bash` whatever `/bin/sh` is.
- For the ISO: xorriso, mksquashfs, mkfs.ext4 1.43 or newer (for `-d`),
  mkfs.fat and mtools. The ISO needs no loop devices or mounts outside the
  build chroot.
- For the cloud image: qemu-img, losetup, sfdisk, partx, mkfs.vfat,
  mkfs.ext4, e2fsck and blkid.
- Disk: about 100 GB. An x86_64 tree is around 20 GB after the bootstrap
  alone.

### Installing the host tools

On a Lunar host, `make iso` installs xorriso, mksquashfs, rsync and mtools
with `lin` when they are missing. Everything else, mkfs.fat (dosfstools)
included, has to be installed by hand.

On any other distribution the build installs nothing: install all of the
tools above yourself before you run `make`. On Debian or Ubuntu these are
the packages `docker/Dockerfile` uses:

```sh
apt-get install bison build-essential bzip2 ca-certificates cpio file \
  gawk git m4 patch perl python3 rsync texinfo wget xz-utils \
  dosfstools e2fsprogs mtools squashfs-tools xorriso \
  fdisk qemu-utils util-linux
```

## Quick start

```sh
cp conf/config.in conf/config
$EDITOR conf/config      # ISO_ARCH, ISO_MAJOR, ISO_CODENAME, ISO_DATE, ...
make                     # same as make iso
make cloudimage          # optional, x86_64 only
make dist                # checksums and xz for the release
```

The output goes to the top of the tree: `lunar-$(ISO_VERSION).iso` and
`lunar-$(ISO_VERSION).qcow2`.

`ISO_MAKES` and `BOOTSTRAP_JOBS` in `conf/config` set the parallel jobs.
`BOOTSTRAP_JOBS` defaults to `ISO_MAKES`.

## Building in a container

`make docker-TARGET` runs `make TARGET` in a Docker container that holds the
host tools (`docker/Dockerfile`, Debian), for example `make docker-iso`. The
image is built on first use. The tree is mounted at the same path, so
`BUILD/` and the caches stay on the host, and native and container runs can
take turns on the same tree. Variables given on the command line are passed
on (`make docker-iso ISO_MAKES=8`).

The chroot steps need `CAP_SYS_ADMIN` with Docker's AppArmor and seccomp
profiles turned off. `make docker-cloudimage` also needs loop devices, so it
runs `--privileged` with the host's `/dev`. Neither is a security boundary:
the container keeps the host tools fixed, it doesn't sandbox the build.
`DOCKER` (e.g. `podman`), `DOCKER_IMAGE` and `DOCKER_RUN_OPTS` can be set
on the command line.

## How the build works

```
bootstrap ──> stage1 ──> stage2 ──> kernel + pack ──┬─> iso (+ installer overlay)
                                                    └─> cloudimage
```

1. **bootstrap**: extract the moonbase into `BUILD/`, fetch the sources the
   bootstrap needs, build a temporary cross toolchain in `BUILD/tools`, then
   use it to build a minimal set of modules into `BUILD/`.
2. **stage1**: inside a chroot in `BUILD/`, rebuild the toolchain
   (`conf/modules.toolchain`) and the minimal system (`conf/modules.stage1`)
   with `lin`, then copy the package caches to `cache/`.
3. **stage2**: start over with a clean `BUILD/`, install the stage1
   packages, rebuild the toolchain (`conf/modules.stage2`), then build every
   core module that isn't excluded (`conf/modules.exclude`,
   `conf/modules.exclude.$(ISO_ARCH)`, `conf/modules.kernel`).
4. **kernel**, **pack** and **installer** package the kernel
   (`kernels/conf/generic.$(ISO_ARCH)`), the alien files (`aaa_base.tar.xz`)
   and the installer overlay.
5. **iso** and **cloudimage** assemble the images from the package caches in
   `BUILD/var/cache/lunar`. They only read `BUILD/`.

After stage2, `BUILD/` stays a working build root. `make iso` and
`make cloudimage` only redo the layers whose inputs changed: editing the
installer or a template file repackages the image in minutes, and the kernel
is only rebuilt when its config, its patches or the linux module change.
[docs/build-layers.md](docs/build-layers.md) explains the design.

## Directory layout

| Path             | What it is                                                            |
|------------------|-----------------------------------------------------------------------|
| `conf/`          | `config.in` (copy it to `config`) and the module lists for each stage |
| `template/`      | alien files copied into the build root, and the zlocal moonbase       |
| `livecd/`        | files for the live system only: release files, systemd units          |
| `lunar-install/` | the installer                                                         |
| `kernels/conf/`  | kernel configs, one per arch                                          |
| `isolinux/`      | BIOS boot loader files, `*.$(ISO_ARCH)` variants                      |
| `efiboot/`       | systemd-boot entries for UEFI (x86_64)                                |
| `mkfiles/`       | the make rules, one file for each step                                |
| `scripts/`       | build helpers and test scripts                                        |
| `docs/`          | design notes and guides                                               |
| `docker/`        | the container for `make docker-TARGET`                                |

Created by the build, ignored by git:

| Path      | What it is                                                                   |
|-----------|------------------------------------------------------------------------------|
| `spool/`  | downloaded sources and `moonbase.tar.bz2` (`ISO_SOURCE_CACHE` keeps them)    |
| `cache/`  | stage1 package caches; logs and the cloud image work dir                     |
| `BUILD/`  | the build root                                                               |
| `stamps/` | markers for the steps that don't produce a single file                       |
| `ISO/`    | `live/` (live root), `overlay/` (installer and live files), `cd/` (ISO tree) |

## Make targets

The usual ones:

| Target              | What it does                                               |
|---------------------|------------------------------------------------------------|
| `iso` (default)     | build everything needed and create the ISO                 |
| `cloudimage`        | create the qcow2 cloud image (x86_64)                      |
| `dist`              | write sha256 files and compress the ISO with xz            |
| `kernel`            | build the precompiled kernel package                       |
| `chroot`            | open a shell in the build root                             |
| `zlocal-sync`       | copy `template/.../zlocal` into the build root again       |
| `download-moonbase` | fetch the current `moonbase.tar.bz2` from `MOONBASE_URL`   |
| `moonbase-git`      | pack `moonbase.tar.bz2` from a local git clone (see below) |
| `clean-iso`         | remove `ISO/` and the ISO, keep `BUILD/` and the caches    |
| `clean`             | remove everything the build created                        |

Each step can also be run on its own:

| Step      | Targets                                                                                                                                                      |
|-----------|--------------------------------------------------------------------------------------------------------------------------------------------------------------|
| bootstrap | `target`, `bootstrap-base`, `install-moonbase`, `bootstrap-sources`, `bootstrap-toolchain`, `bootstrap-modules`, `bootstrap`                                 |
| download  | `download-lunar` (all core sources into `spool/`), `download`                                                                                                |
| stage1    | `stage1-spool`, `stage1-moonbase`, `stage1-toolchain`, `stage1-build`, `stage1-cache`, `stage1`                                                              |
| stage2    | `stage2-target`, `stage2-base`, `stage2-modules`, `stage2-spool`, `stage2-extract-moonbase`, `stage2-moonbase`, `stage2-toolchain`, `stage2-build`, `stage2` |
| packaging | `pack-base`, `pack`, `kernel` (alias `linux`), `installer` (alias `overlay`)                                                                                 |
| ISO       | `iso-tools`, `live-root`, `initrd`, `iso-sfs`, `iso-cd`, `iso`                                                                                               |

## Using a git moonbase

`spool/moonbase.tar.bz2` can be packed from a git clone in the tree, at
`moonbase-git/core`.

1. Run `make moonbase-git`. The first run creates the clone; later runs only
   repack `spool/moonbase.tar.bz2`.
2. Make your changes in `moonbase-git/core` and commit them to the active
   branch. Only committed changes are packed.
3. Run `make moonbase-git` again to update `spool/moonbase.tar.bz2`.

A new moonbase makes the next `make iso` start over from the beginning.

To go back to the official moonbase, run `make download-moonbase`. It
overwrites `spool/moonbase.tar.bz2` with the current one from Lunar Linux.

Small changes to single modules are usually easier as zlocal overrides in
`template/var/lib/lunar/moonbase/zlocal`. `make kernel` and `make zlocal-sync`
pick them up without a new stage2.

## Tips

- Steps that don't produce a single file leave a marker in `stamps/`. Delete
  a marker to redo that step. `cache/.stage1` marks a finished stage1.
- `make clean-iso` is the quick way to rebuild only the images.
- Logs for the live root and the cloud image are in `cache/`.

## Testing

With an ISO built (and, for the cloud image test, `make cloudimage`):

```sh
make test-smoke           # 2 installer tests and the cloud image, QEMU/KVM here
make test-pr              # the 12 tests of the moonbase PR builds (no degraded RAID)
make test-full            # all 17 installer tests and the cloud image
make test-full-proxmox    # the installer tests on a Proxmox VE node (TEST_PVE_* in conf/tests.config)
make test-cloudimage      # only the cloud image
```

The suites are listed in `conf/tests`; `make test` is `make test-smoke`.
The results go to `test-results/`.

| Script                         | What it tests                                                                            |
|--------------------------------|------------------------------------------------------------------------------------------|
| `scripts/test-cloudimage`      | boots the qcow2 in QEMU with a NoCloud seed and checks provisioning                      |
| `scripts/test-install`         | runs the installer in a throwaway VM (QEMU/KVM here, or Proxmox VE) and boots the result |
| `scripts/test-install-proxmox` | `test-install` on a Proxmox VE node (`-H proxmox`)                                       |
| `scripts/test-kernel-iso`      | boots any kernel against an existing ISO in QEMU                                         |
| `scripts/run-tests`            | runs a suite from `conf/tests` and prints a summary; the make targets above use it       |

Each script explains its options in its header. [docs/testing.md](docs/testing.md)
describes what the tests check, which ones the CI runs and what isn't
covered.

## Further reading

- [docs/build-layers.md](docs/build-layers.md): the layered ISO and cloud
  image build
- [docs/cloud-image.md](docs/cloud-image.md): using the cloud image, with
  Proxmox VE
- [docs/testing.md](docs/testing.md): the tests and what they cover
