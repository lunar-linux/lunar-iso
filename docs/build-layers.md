# Layered ISO and cloud image builds

**Goal:** after one full build, `make iso` and `make cloudimage` redo only
the layers whose inputs changed. Changing the installer, the live config or a
template file repackages the image in minutes. The kernel is rebuilt only when
its config, its patches or the linux module change. Stage2 is redone only when
the toolchain or the module set changes.

Status: implemented on `bootstrap-source-build`, including the cloud image,
which was moved here from `cloud-init-m3`. §7 has the implementation notes.

## 1. Today

`BUILD` (`ISO_TARGET`) is a single tree that goes stage2 → kernel → pack →
ISO, and the ISO steps change it in place:

| Step                                              | What it does to `BUILD`                                                                                     |
|---------------------------------------------------|-------------------------------------------------------------------------------------------------------------|
| `iso-modules`                                     | `lrm` of every module not in `conf/modules.iso`, deletes `/usr/lib/python*`                                 |
| `iso-strip`                                       | strips every executable, library and kernel module                                                          |
| `iso-files`                                       | deletes SSH host keys and the live dracut config, disables networkd/resolved, copies the live systemd units |
| `kernel`                                          | renames `/boot/vmlinuz-*` and the initramfs to `/boot/linux` and `/boot/initrd`                             |
| `installer`, `iso-isolinux`, `iso-efi`, `iso-sfs` | write `README`, `isolinux/`, `EFI/`, `loader/` and `LiveOS/` into the root of `BUILD`                       |

The ISO filesystem is `BUILD` itself; `xorriso` hides the system directories
with `-m`.

Consequences:

- After one `make iso`, `BUILD` can't build anything anymore, and the only way
  back is a fresh stage2 or a hand-made `BUILD.stage2` copy.
- `template/` is copied into `BUILD` only by `stage2-base` and
  `stage2-extract-moonbase`. Later zlocal changes, like a new zpatch, have to
  be copied in by hand.
- Most of the ISO steps are `.INTERMEDIATE` names or marker files with no real
  inputs. Once they exist, make treats them as done:
  - `$(ISO_TARGET)/sbin/lunar-install` has no prerequisites, so `make iso`
    after an edit under `lunar-install/` silently keeps the old installer;
  - `LiveOS/squashfs.img` depends only on the `.iso-sfs` marker;
  - the final ISO depends on the phony `iso-tools`, so it's rewritten on every
    `make iso`, even when nothing changed.
- `make cloudimage` (on `cloud-init-m3`) already builds from the package
  caches without touching `BUILD`, but its target is `kernel pack installer`:
  step names, not files. Once the qcow2 exists it's never rebuilt.

## 2. Design

### Trees

| Tree                | Role                                                                                     | Changed by                                   |
|---------------------|------------------------------------------------------------------------------------------|----------------------------------------------|
| `BUILD/`            | build root, never trimmed: stage2, the kernel, any later `lin`                           | stage2, `make kernel`, `make chroot` + `lin` |
| `ISO/live/`         | live system: packages, kernel and initrd from the caches, stripped, live config applied  | `make iso`                                   |
| `ISO/overlay/`      | small files merged over `ISO/live` in the squashfs: installer, live units, release files | `make iso`                                   |
| `ISO/cd/`           | ISO 9660 tree: `isolinux/`, `EFI/`, `loader/`, `LiveOS/squashfs.img`, `README`           | `make iso`                                   |
| `cache/cloudimage/` | cloud image work dir (exists today)                                                      | `make cloudimage`                            |

`ISO/` is a new top-level directory, ignored by git and removed by
`make clean` and by a new `make clean-iso`, which leaves `BUILD/` alone.

The package caches in `BUILD/var/cache/lunar` are the interface between the
build root and both images. Stage2 already fails when a module leaves no
cache (`STAGE2_LIN_CHECK`), so the caches are complete.

### Layers and their inputs

Every layer is a real file, so make rebuilds it only when one of its inputs is
newer:

| Layer (file)                                             | Inputs                                                                                                                                                                            |
|----------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| stage2: `stamps/.stage2`                                 | as today                                                                                                                                                                          |
| zlocal sync: `stamps/.zlocal-sync`                       | everything under `template/var/lib/lunar/moonbase/zlocal/`                                                                                                                        |
| package list: `BUILD/var/cache/lunar/packages`           | `BUILD/var/state/lunar/packages`                                                                                                                                                  |
| base files: `BUILD/var/cache/lunar/aaa_base.tar.xz`      | `stamps/.stage2`                                                                                                                                                                  |
| kernel: `BUILD/var/cache/lunar/linux-$(ISO_ARCH).tar.xz` | `kernels/conf/generic.$(ISO_ARCH)`, `stamps/.zlocal-sync`, the linux module's `DETAILS` in `BUILD`                                                                                |
| live root: `ISO/live/.done`                              | package list, base files, kernel, `conf/modules.iso`, `conf/iso.exclude`, the template files copied into it (§3.3)                                                                |
| initrd: `ISO/live/boot/initrd`                           | `ISO/live/.done`, `template/etc/dracut.conf.d/02-lunar-live.conf`                                                                                                                 |
| overlay: `ISO/overlay/.done`                             | `lunar-install/**`, `livecd/template/**`, `template/README`, `template/motd`, `spool/moonbase.tar.bz2`, `conf/config`                                                             |
| squashfs: `ISO/cd/LiveOS/squashfs.img`                   | `ISO/live/.done`, `ISO/overlay/.done`, `scripts/make-squashfs`                                                                                                                    |
| boot files: `ISO/cd/isolinux/*`, `efiboot.img`           | kernel image and initrd in `ISO/live`, `isolinux/*`, `efiboot/**`                                                                                                                 |
| ISO: `lunar-$(ISO_VERSION).iso`                          | squashfs, boot files                                                                                                                                                              |
| cloud image: `lunar-$(ISO_VERSION).qcow2`                | package list, base files, kernel, `scripts/build-cloudimage`, `lunar-install/lib/*.lunar`, `conf/cloudimage.exclude`, `livecd/template/etc/*`, `template/README`, `template/motd` |

`iso-tools` becomes an order-only prerequisite (`| iso-tools`), so
`make iso` with nothing changed does nothing.

What a change costs:

| You change                               | Redone                                                      |
|------------------------------------------|-------------------------------------------------------------|
| `lunar-install/`, `livecd/template/`     | overlay, squashfs, ISO; cloud image                         |
| `02-lunar-live.conf`                     | initrd, boot files, ISO                                     |
| `conf/modules.iso`                       | live root, initrd, squashfs, ISO                            |
| a module, via `make chroot` + `lin foo`  | package list, live root, initrd, squashfs, ISO; cloud image |
| `kernels/conf/generic.*`, a linux zpatch | kernel, then everything after it                            |
| the toolchain, the module set, moonbase  | stage2 (full build)                                         |

The squashfs compression dominates the cheap rebuilds; expect a few minutes.
The live root takes a few minutes more (unpacking about 170 packages and
stripping).

## 3. Changes

### 3.1 Build root

- **zlocal sync (new, `mkfiles/stage2.mk`):** copy `template/.../zlocal/` into
  `BUILD/var/lib/lunar/moonbase/zlocal/` and run `check-zlocal-versions`, as
  `stage2-extract-moonbase` does today. Use `rsync -a --delete` on the
  whole tree, so a removed override or zpatch is removed from `BUILD` too.
  `stage2-extract-moonbase` calls the same recipe.
- **`modules.all`:** match `DETAILS` and `DETAILS.$(ISO_ARCH)`, then
  `sort -u`. Today modules with only an arch file, such as lunar-cloud-init
  with `DETAILS.x86_64`, are never built in stage2:

  ```make
  sed -n 's@^moonbase/core/\([^/]*/\)*\([^/]\+\)/DETAILS\(\.$(ISO_ARCH)\)\?$$@\2@p' | sort -u
  ```

- **Package list:** regenerate `BUILD/var/cache/lunar/packages` from
  `BUILD/var/state/lunar/packages` without the kernel modules
  (`$(KERNEL_MODULES)`), instead of copying it once at the end of stage2. A
  module rebuilt later with `lin` then reaches both images.
- **Kernel (`mkfiles/kernel.mk`):**
  - prerequisites as in §2 instead of `stage2`;
  - `lin -c linux` in `BUILD` as today, but leave `/boot` alone: no rename to
    `linux` and `initrd`. The kernel package already contains
    `/boot/vmlinuz-<ver>` and `System.map` (checked on the 2 Dec x86_64 build);
  - the `linux-$(ISO_ARCH).tar.xz` and `kernels` packaging stays as it is.
- **Base files (`mkfiles/pack.mk`):** unchanged, but depend on
  `stamps/.stage2` only. They capture untracked files from right after
  stage2, so experiments in `make chroot` don't leak into them. Delete
  `aaa_base.tar.xz` to recapture on purpose.

### 3.2 Shared install code

The live root is installed with the functions from
`lunar-install/lib/target.lunar` (`target_base_dirs`,
`target_install_package`, the moonbase and depends steps), the same code the
interactive installer and `build-cloudimage` use. That file comes from
`cloud-init-m3` commit `e1c39ca` ("Move non-interactive install steps into
target.lunar"). It applies cleanly to this branch and is cherry-picked first.

That commit refactored the interactive installer, and the regression test
for it was still open on M3. The first ISO built with this spec is that test
(§5).

### 3.3 Live root (`scripts/build-live-root`, new)

Runs as root, from `make iso`. In `ISO/live` (wiped first):

1. Base dirs and base files (`target_base_dirs`, `aaa_base.tar.xz`). With
   merged /usr, `/bin`, `/sbin` and `/lib` must end up as symlinks into
   `/usr`, and `/usr/sbin` and `/usr/local/sbin` as symlinks to `bin`
   (`target_base_dirs` makes them; packages are unpacked with
   `--keep-directory-symlink` so they stay); the script checks it last.
2. Install the `conf/modules.iso` modules from the package list. A module in
   `modules.iso` with no cache is an error. This replaces the `lrm` step.
3. Install the kernel package, copy `/boot/vmlinuz-*` to `/boot/linux`, run
   `depmod`.
4. Extract moonbase (core and aliases, as in the build root) and copy
   `depends`, then rebuild lunar's module index and caches.
5. Copy `template/usr`: it lives in directories the base files leave out
   (`pack.mk` prunes `/usr/lib`, `/usr/share` and others). The dracut module
   `90lunar-live` belongs to the dracut package, so nothing else is needed.
6. What `iso-files` does today, run through `scripts/chroot-build` with
   `ISO_TARGET=ISO/live`: delete SSH host keys and the sshd enable links,
   disable networkd/resolved, empty `machine-id`, the random-seed link,
   `/var/cache/man`, and the skel files into `/root`.
7. `rm -rf usr/lib/python*`, `ldconfig`, then strip as `iso-strip` does
   today.
8. Hard-link the whole cache dir (all packages, `aaa_base`, kernel tarball,
   `packages`, `kernels`) into `ISO/live/var/cache/lunar/`, so the installer
   on the ISO can install every module, as today. This comes after
   stripping, so that nothing writes to the shared files.
9. The resolv.conf and dhcpcd.duid links into `/tmp`, then
   `touch ISO/live/.done`.

### 3.4 Initrd

Its own rule: copy `02-lunar-live.conf` into `ISO/live/etc/dracut.conf.d/`,
run `dracut -L 2 -f /boot/initrd <kver>` in the chroot (the same call as
lunar's dracut plugin), then remove the config. A dracut config change no
longer recompiles the kernel.

### 3.5 Overlay

`ISO/overlay` is wiped and refilled every time it's rebuilt; it takes seconds:

- `make -C lunar-install install DESTDIR=ISO/overlay`;
- `moonbase.tar.bz2`, `README` and `motd`, as `installer.mk` writes them
  today;
- `livecd/template/etc/systemd` and the `ISO_ETC_FILES` (`lsb-release`,
  `os-release`, `fstab`, `motd`, `issue`, `issue.net`) with the usual `sed`
  substitutions.

Because the overlay is rebuilt from scratch, a file deleted from
`lunar-install/` disappears from the ISO, which in-place reinstalling couldn't
do.

### 3.6 Squashfs and ISO

- `scripts/make-squashfs` takes the source trees as arguments: rsync
  `ISO/live/` into `rootfs.img` with today's excludes, then `ISO/overlay/` on
  top with `rsync -K`, so that the live root's directory symlinks (merged
  /usr: `/sbin` → `usr/bin`, `/usr/sbin` → `bin`) survive the overlay's real
  directories.
  Output: `ISO/cd/LiveOS/squashfs.img`. The 16 GiB `rootfs.img` size stays
  (shrinking it is a separate change).
- `ISO/cd` gets `isolinux/` (syslinux files from `BUILD/usr/share/syslinux`:
  syslinux isn't a live module,
  `linux`, `initrd`, the templated `isolinux/*` files), `README`, and on x86_64
  `EFI/` and `loader/`. On aarch64 (UEFI only) there is no `isolinux/`:
  `linux` and `initrd` are in `boot/`, next to `EFI/` and `loader/`.
- `scripts/create-efi-image` reads the kernel and the initrd from
  `ISO/cd/isolinux` (`ISO/cd/boot` on aarch64), and `systemd-boot` from `BUILD`.
- `xorriso` builds from `ISO/cd`, so the `-m` exclude list goes away.

### 3.7 Cloud image

- `mkfiles/cloudimage.mk`: prerequisites as in §2 instead of
  `kernel pack installer`.
- `scripts/build-cloudimage`: generate `motd` from `template/motd` with the
  same substitutions as the release files, instead of reading
  `BUILD/usr/share/lunar-install/motd`. Nothing else in it reads files
  written by the ISO steps.
- **x86_64 only.** Cloud images are built for x86_64 only: the agent is
  released for amd64 only, and the image is hybrid BIOS+UEFI, while a 32-bit
  kernel can't be booted by the 64-bit UEFI firmware of Proxmox or cloud
  providers. Other architectures stop before any prerequisite runs:

  ```make
  CLOUDIMAGE_ARCHES = x86_64

  ifeq ($(filter $(ISO_ARCH),$(CLOUDIMAGE_ARCHES)),)
  cloudimage:
  	@echo "cloudimage: $(ISO_ARCH) is not supported (supported: $(CLOUDIMAGE_ARCHES))" >&2; exit 1
  else
  cloudimage: $(CLOUDIMAGE)
  endif
  ```

  `scripts/build-cloudimage` checks the same at the top, using `ISO_ARCH`
  and falling back to `uname -m`, for runs that bypass make. Adding an
  architecture later (arm64, see `docs/arm64/plan.md`) means adding it to
  `CLOUDIMAGE_ARCHES` and to that check.

### 3.8 Make targets

| Target              | Does                                                        |
|---------------------|-------------------------------------------------------------|
| `make` / `make iso` | everything needed for the ISO, rebuilding only stale layers |
| `make cloudimage`   | the same for the qcow2                                      |
| `make kernel`       | only the kernel package                                     |
| `make live-root`    | stop after `ISO/live`, to inspect it                        |
| `make clean-iso`    | remove `ISO/`, the ISO and `efiboot.img`; keep `BUILD/`     |
| `make clean`        | as today, plus `ISO/`                                       |

### 3.9 Starting from a saved stage1

Stage2 starts from `cache/`: the stage1 package caches and their `packages`
list. `stage2-target` wipes `BUILD/` and unpacks them. A copy of `cache/`
taken after stage1 can therefore start a later build at stage2:

```sh
make clean && make moonbase-git
make iso STAGE1_CACHE=/path/to/saved-cache
```

With `STAGE1_CACHE` set, `cache/.stage1` is a copy of that directory, made
after `download` (which sets `BUILD/` up for the source download), and
bootstrap and stage1 don't run. Pass the variable to every `make` of that
build: without it, `cache/.stage1` depends on `stage1-build` again and the
next `make` builds bootstrap and stage1 after all.

Nothing checks that the saved stage1 matches. The caller has to: lunar-ci
reuses one only for a build whose stage1 modules (their moonbase
directories), `aliases` and lunar-iso checkout are unchanged.

### 3.10 Starting from a saved bootstrap

When the stage1 modules changed but the bootstrap modules didn't, a saved
bootstrap still saves its half hour. Right after `make bootstrap`,
`make bootstrap-save BOOTSTRAP_SAVE=DIR` writes `DIR/bootstrap.tar`, `BUILD/`
as the bootstrap left it (without `.bootstrap-work/` and the moonbase), and
`DIR/modules`, the modules the bootstrap built (`bootstrap-fetch-sources`
writes the list to `stamps/bootstrap.modules`). It refuses once stage1 has
started, because stage1 changes `BUILD/`. A later build starts from it:

```sh
make clean && make moonbase-git
make bootstrap BOOTSTRAP_CACHE=DIR
make iso
```

With `BOOTSTRAP_CACHE` set, `bootstrap-base` unpacks `DIR/bootstrap.tar`
into the empty `BUILD/`, `install-moonbase` then puts this build's moonbase
in (the saved package list stays: it only creates the list when it's
missing), the bootstrap sources are fetched as usual, and the toolchain and
the bootstrap modules aren't built. The later `make` runs don't need the
variable: the bootstrap stamps exist. With `STAGE1_CACHE` set as well,
`BOOTSTRAP_CACHE` is ignored, since no bootstrap runs.

As with `STAGE1_CACHE`, nothing here checks that the saved bootstrap
matches. lunar-ci reuses one only when the moonbase directories of the
modules in `DIR/modules`, `aliases`, the lunar-iso checkout and the build
host's compiler are unchanged.

## 4. Existing trees

- `/usr/src/lunar-iso` on .200 (x86_64, built 2 Dec): its `BUILD` has already
  been trimmed by `iso-modules`, so it can't be reused as a build root. The
  first build with this spec there is a full build.
- `/usr/src/lunar-iso-i686`: `BUILD.stage2` and `stamps.stage2` are a clean
  snapshot. Restoring it once and running the new `make iso` avoids a full
  i686 build. The `BUILD.*` and `stamps.*` snapshots aren't needed afterwards.

## 5. Acceptance

On one tree, after a full build:

1. `make iso` again: nothing is rebuilt, and the ISO's mtime doesn't change.
2. Edit a file under `lunar-install/`, then `make iso`: only the overlay,
   squashfs and ISO are redone, with no `lin` and no dracut. The new file is in
   the ISO's `rootfs.img`.
3. Delete a file from `lunar-install/`: it's gone from the next ISO.
4. Touch `02-lunar-live.conf`: only the initrd, boot files and ISO are redone.
5. `make chroot`, `lin` a small module: the next `make iso` and
   `make cloudimage` contain the new version.
6. Add a linux zpatch under `template/`: `make iso` rebuilds the kernel with
   the patch applied and everything after it, without copying anything by
   hand.
7. `make chroot` works after `make iso`, and `lin` in it still works.
8. The ISO boots in QEMU and Proxmox, BIOS and UEFI:
   `scripts/test-kernel-iso iso <iso>` gives `BOOTED`.
9. A full interactive install from that ISO works, BIOS and UEFI (the open
   regression test for `target.lunar`).
10. Compared with the last ISO built the old way, the live root has the same
    modules installed (`/var/state/lunar/packages`) and no files missing
    beyond the expected differences (Python, the leftovers of `lrm`). Diff the
    file lists of both `rootfs.img`s.
11. `make cloudimage`: rebuilt after step 2 and step 5, not after step 4.
    `scripts/test-cloudimage <qcow2> both` passes.
12. On an i686 tree, `make cloudimage` fails at once with the "not supported"
    message, without building the kernel or anything else.
    `scripts/build-cloudimage` run directly fails the same way.

## 6. Out of scope

- Shrinking `rootfs.img` to its content.
- Refreshing moonbase without a new stage2.
- Building only the modules whose moonbase entry changed.
- arm64 (`docs/arm64/plan.md`), M4 and M5. The layered build is what the M4
  test ISO and the M5 release tree (`packages/`) build on.

## 7. Implementation notes

- `scripts/chroot-build` leaves the target's `resolv.conf` alone when
  `CHROOT_KEEP_RESOLV=1`. Every chroot call into the live root uses it,
  because the live root's `resolv.conf` is a symlink into `/tmp`.
- The Makefile sets `.DELETE_ON_ERROR`, so a failed step doesn't leave a
  newer, half-written file that make would take as done.
  `scripts/make-squashfs` and the kernel rule write to a temporary file and
  rename it at the end.
- `conf/modules.all` is a prerequisite of stage2. A tree that already has
  one keeps it until `spool/moonbase.tar.bz2` changes, so the `DETAILS.$ARCH`
  fix only takes effect with a new moonbase or after deleting the file,
  which means a new stage2.
- Logs: the live root steps write to `cache/live-root.log`.
