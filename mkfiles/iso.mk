.PHONY: iso iso-tools live-root initrd iso-sfs iso-cd

# The ISO is assembled outside the build root from the package caches in
# $(ISO_TARGET)/var/cache/lunar (docs/build-layers.md). Every step is a real
# file, so "make iso" only redoes what is older than its inputs, and the build
# root stays usable for "make kernel", "make chroot" and later builds.

iso: $(ISO_SOURCE)/lunar-$(ISO_VERSION).iso

# Boot options for xorriso, set per architecture below: BIOS (isolinux) on
# x86_64 and i686, UEFI (systemd-boot) on x86_64 and aarch64
XORRISO_BIOS_OPTS :=
XORRISO_EFI_OPTS :=

# Host system iso tools
iso-tools:
	@which xorriso &> /dev/null || lin libisoburn
	@which mksquashfs &> /dev/null || lin squashfs
	@which rsync &> /dev/null || lin rsync
	@which mcopy &> /dev/null || lin mtools

# The modules installed in the live system
include $(ISO_SOURCE)/conf/modules.iso

CACHE_DIR = $(ISO_TARGET)/var/cache/lunar
# The package caches themselves: a module rebuilt at the same version (same
# package list) still reaches the images
PACKAGE_CACHES := $(wildcard $(CACHE_DIR)/*-$(ISO_BUILD).tar.xz)

# Live root: packages, kernel, live configuration, stripped
LIVE_DONE = $(ISO_LIVE)/.done
LIVE_TEMPLATE_FILES := $(shell find $(ISO_SOURCE)/template/usr 2>/dev/null)

live-root: $(LIVE_DONE)

$(LIVE_DONE): $(CACHE_DIR)/packages $(CACHE_DIR)/aaa_base.tar.xz $(KERNEL_TARBALL) \
		$(ISO_SOURCE)/spool/moonbase.tar.bz2 $(ISO_SOURCE)/conf/modules.iso \
		$(ISO_SOURCE)/scripts/build-live-root $(ISO_SOURCE)/lunar-install/lib/target.lunar \
		$(wildcard $(ISO_SOURCE)/conf/iso.exclude) \
		$(LIVE_TEMPLATE_FILES) $(PACKAGE_CACHES) | iso-tools
	@echo live-root
	@LIVE_MODULES="$(ISO_MODULES)" $(ISO_SOURCE)/scripts/build-live-root

# The live initrd, made by dracut in the live root with the live config
# added for the run
LIVE_DRACUT_CONF = $(ISO_SOURCE)/template/etc/dracut.conf.d/02-lunar-live.conf

initrd: $(ISO_LIVE)/boot/initrd

$(ISO_LIVE)/boot/initrd: $(LIVE_DONE) $(LIVE_DRACUT_CONF)
	@echo initrd
	@set -e; \
	kver=$$(ls $(ISO_LIVE)/lib/modules); \
	[ $$(echo $$kver | wc -w) -eq 1 ] || { echo "initrd: expected one kernel in $(ISO_LIVE)/lib/modules, found: $$kver" >&2; exit 1; }; \
	install -Dm644 $(LIVE_DRACUT_CONF) $(ISO_LIVE)/etc/dracut.conf.d/02-lunar-live.conf; \
	rc=0; \
	ISO_TARGET=$(ISO_LIVE) CHROOT_KEEP_RESOLV=1 $(ISO_SOURCE)/scripts/chroot-build \
	  dracut -L 2 -f /boot/initrd.tmp $$kver || rc=$$?; \
	rm -f $(ISO_LIVE)/etc/dracut.conf.d/02-lunar-live.conf; \
	[ $$rc -eq 0 ] || exit $$rc; \
	mv $(ISO_LIVE)/boot/initrd.tmp $@

# Squashfs: the live root with the overlay merged over it
SQUASHFS = $(ISO_CD)/LiveOS/squashfs.img

iso-sfs: $(SQUASHFS)

$(SQUASHFS): $(LIVE_DONE) $(OVERLAY_DONE) $(ISO_SOURCE)/scripts/make-squashfs | iso-tools
	@echo squashfs
	@$(ISO_SOURCE)/scripts/make-squashfs $@ $(ISO_LIVE) $(ISO_OVERLAY)

# The ISO 9660 tree. The boot loader files come from the build root, the
# kernel and initrd from the live root. aarch64 has no BIOS, so no isolinux:
# its kernel and initrd are in boot/
ifeq ($(ISO_ARCH),aarch64)
ISO_BOOT_DIR = boot
else
ISO_BOOT_DIR = isolinux
endif
export ISO_BOOT_DIR

CD_FILES = $(addprefix $(ISO_CD)/$(ISO_BOOT_DIR)/, linux initrd) $(ISO_CD)/README $(SQUASHFS)

$(ISO_CD)/$(ISO_BOOT_DIR)/linux: $(LIVE_DONE)
	@install -Dm644 $(ISO_LIVE)/boot/linux $@

$(ISO_CD)/$(ISO_BOOT_DIR)/initrd: $(ISO_LIVE)/boot/initrd
	@install -Dm644 $< $@

ifneq ($(ISO_ARCH),aarch64)
SYSLINUX_FILES = isolinux.bin isohdpfx.bin ldlinux.c32 libcom32.c32 libutil.c32
ISOLINUX_FILES = README f1.txt f2.txt f3.txt generate-iso.sh isolinux.cfg

CD_FILES += $(addprefix $(ISO_CD)/isolinux/, $(SYSLINUX_FILES) $(ISOLINUX_FILES))

XORRISO_BIOS_OPTS := -eltorito-boot isolinux/isolinux.bin \
	-eltorito-catalog isolinux/boot.cat \
	-no-emul-boot -boot-load-size 4 -boot-info-table \
	-isohybrid-mbr $(ISO_CD)/isolinux/isohdpfx.bin \
	--mbr-force-bootable

$(addprefix $(ISO_CD)/isolinux/, $(SYSLINUX_FILES)): $(ISO_CD)/isolinux/%: $(ISO_STAMPS)/.stage2
	@install -Dm644 $(ISO_TARGET)/usr/share/syslinux/$* $@

$(ISO_CD)/isolinux/%: $(ISO_SOURCE)/isolinux/% $(ISO_SOURCE)/conf/config
	@mkdir -p $(dir $@)
	@$(SUBST) $< > $@

$(ISO_CD)/isolinux/%: $(ISO_SOURCE)/isolinux/%.$(ISO_ARCH) $(ISO_SOURCE)/conf/config
	@mkdir -p $(dir $@)
	@$(SUBST) $< > $@
endif

$(ISO_CD)/README: $(ISO_SOURCE)/template/README $(ISO_SOURCE)/conf/config
	@mkdir -p $(dir $@)
	@$(SUBST) $< > $@

# EFI for USB and CD (not i686: a 32-bit kernel can't be booted by 64-bit
# UEFI firmware). EFI_ARCH is UEFI's name for the architecture. On x86_64 UEFI
# is the second El Torito entry after BIOS, on aarch64 the only one
ifneq ($(filter $(ISO_ARCH),x86_64 aarch64),)
ifeq ($(ISO_ARCH),x86_64)
EFI_ARCH = x64
XORRISO_EFI_OPTS = -append_partition 2 0xef $(EFIBOOT_IMG) -eltorito-alt-boot -e --interval:appended_partition_2:all:: -no-emul-boot -isohybrid-gpt-basdat
else
EFI_ARCH = AA64
XORRISO_EFI_OPTS = -append_partition 2 0xef $(EFIBOOT_IMG) -appended_part_as_gpt -e --interval:appended_partition_2:all:: -no-emul-boot
endif
export EFI_ARCH
SYSTEMD_BOOT = $(ISO_TARGET)/usr/lib/systemd/boot/efi/systemd-boot$(shell echo $(EFI_ARCH) | tr A-Z a-z).efi
EFIBOOT_IMG = $(ISO_SOURCE)/efiboot.img

CD_FILES += $(ISO_CD)/EFI/BOOT/BOOT$(EFI_ARCH).EFI $(ISO_CD)/loader/loader.conf \
	$(ISO_CD)/loader/entries/lunariso-$(ISO_ARCH).conf $(EFIBOOT_IMG)

$(ISO_CD)/EFI/BOOT/BOOT$(EFI_ARCH).EFI: $(ISO_STAMPS)/.stage2
	@install -Dm644 $(SYSTEMD_BOOT) $@

$(ISO_CD)/loader/loader.conf: $(ISO_SOURCE)/efiboot/loader/loader.conf
	@install -Dm644 $< $@

$(ISO_CD)/loader/entries/lunariso-$(ISO_ARCH).conf: $(ISO_SOURCE)/efiboot/loader/entries/lunariso-$(ISO_ARCH)-cd.conf $(ISO_SOURCE)/conf/config
	@mkdir -p $(dir $@)
	@$(SUBST) $< > $@

$(EFIBOOT_IMG): $(ISO_CD)/$(ISO_BOOT_DIR)/linux $(ISO_CD)/$(ISO_BOOT_DIR)/initrd $(ISO_STAMPS)/.stage2 \
		$(shell find $(ISO_SOURCE)/efiboot -type f) $(ISO_SOURCE)/scripts/create-efi-image $(ISO_SOURCE)/conf/config | iso-tools
	@echo "Creating EFI boot image"
	@$(ISO_SOURCE)/scripts/create-efi-image
endif

iso-cd: $(CD_FILES)

# Generate the actual image
$(ISO_SOURCE)/lunar-$(ISO_VERSION).iso: $(CD_FILES) | iso-tools
	@echo iso
	@xorriso -as mkisofs \
	-iso-level 3 \
	-full-iso9660-filenames \
	-joliet \
	-joliet-long \
	-rational-rock \
	-o $@.tmp -l \
	-partition_offset 16 \
	$(XORRISO_BIOS_OPTS) \
	$(XORRISO_EFI_OPTS) \
	-publisher "Lunar Linux - http://www.lunar-linux.org/" \
	-volid 'LUNAR_$(ISO_MAJOR)' \
	-appid 'Lunar-$(ISO_VERSION)' $(ISO_CD)
	@mv $@.tmp $@
