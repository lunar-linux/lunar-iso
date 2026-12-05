.PHONY: cloudimage

# Cloud image (qcow2) for Proxmox and other NoCloud hypervisors, built from
# the package caches of the build root, like the ISO's live root, without
# touching the build root or the ISO tree (docs/build-layers.md).
CLOUDIMAGE = $(ISO_SOURCE)/lunar-$(ISO_VERSION).qcow2

# x86_64 only, see scripts/build-cloudimage
CLOUDIMAGE_ARCHES = x86_64

CLOUDIMAGE_INPUTS = $(ISO_TARGET)/var/cache/lunar/packages \
	$(ISO_TARGET)/var/cache/lunar/aaa_base.tar.xz $(KERNEL_TARBALL) \
	$(PACKAGE_CACHES) \
	$(ISO_SOURCE)/spool/moonbase.tar.bz2 \
	$(ISO_SOURCE)/scripts/build-cloudimage \
	$(wildcard $(ISO_SOURCE)/lunar-install/lib/*.lunar) \
	$(wildcard $(ISO_SOURCE)/conf/cloudimage.exclude) \
	$(addprefix $(ISO_SOURCE)/livecd/template/etc/, lsb-release os-release issue issue.net) \
	$(ISO_SOURCE)/template/README $(ISO_SOURCE)/template/motd \
	$(ISO_SOURCE)/conf/config

ifeq ($(filter $(ISO_ARCH),$(CLOUDIMAGE_ARCHES)),)
cloudimage:
	@echo "cloudimage: $(ISO_ARCH) is not supported (supported: $(CLOUDIMAGE_ARCHES))" >&2; exit 1
else
cloudimage: $(CLOUDIMAGE)
endif

$(CLOUDIMAGE): $(CLOUDIMAGE_INPUTS)
	@echo cloudimage
	@ISO_KERNEL="$(ISO_KERNEL)" ISO_CNAME="$(ISO_CNAME)" ISO_COPYRIGHTYEAR="$(ISO_COPYRIGHTYEAR)" \
	  CLOUDIMAGE_SIZE="$(CLOUDIMAGE_SIZE)" \
	  $(ISO_SOURCE)/scripts/build-cloudimage $@
