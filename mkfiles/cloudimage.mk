.PHONY: cloudimage

# Cloud image (qcow2) for Proxmox and other NoCloud hypervisors, built from
# the stage2 package caches; independent of (and not touching) the ISO tree.
CLOUDIMAGE = $(ISO_SOURCE)/lunar-$(ISO_VERSION).qcow2

cloudimage: $(CLOUDIMAGE)

$(CLOUDIMAGE): kernel pack installer
	@echo cloudimage
	@ISO_KERNEL="$(ISO_KERNEL)" ISO_CNAME="$(ISO_CNAME)" ISO_COPYRIGHTYEAR="$(ISO_COPYRIGHTYEAR)" \
	  CLOUDIMAGE_SIZE="$(CLOUDIMAGE_SIZE)" CLOUDIMAGE_MOONBASE="$(CLOUDIMAGE_MOONBASE)" \
	  CLOUDIMAGE_BUILD_MODULES="$(CLOUDIMAGE_BUILD_MODULES)" \
	  $(ISO_SOURCE)/scripts/build-cloudimage $@
