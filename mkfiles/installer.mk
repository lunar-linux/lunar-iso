.PHONY: installer overlay

# The overlay: the installer, the live units and the release files, merged
# over the live root in the squashfs. It is rebuilt from scratch whenever
# one of its sources changes, which takes seconds; files deleted from the
# sources disappear from the image.
OVERLAY_DONE = $(ISO_OVERLAY)/.done

ISO_ETC_FILES = lsb-release os-release fstab motd issue issue.net

SUBST = sed -e 's:%VERSION%:$(ISO_VERSION):g' -e 's:%CODENAME%:$(ISO_CODENAME):g' -e 's:%DATE%:$(ISO_DATE):g' -e 's:%KERNEL%:$(ISO_KERNEL):g' -e 's:%CNAME%:$(ISO_CNAME):g' -e 's:%COPYRIGHTYEAR%:$(ISO_COPYRIGHTYEAR):g' -e 's:%LABEL%:LUNAR_$(ISO_MAJOR):'

# Generated files inside lunar-install/ are left out: they are outputs of
# the recipe and would make the overlay look stale after every build. The
# directories are inputs too: deleting a file changes its directory.
OVERLAY_INPUTS := $(shell find $(ISO_SOURCE)/lunar-install $(ISO_SOURCE)/livecd/template \
	\( -type d -o -type f \) ! -name '*~' ! -path '$(ISO_SOURCE)/lunar-install/sbin/lunar-install' \
	! -path '$(ISO_SOURCE)/lunar-install/etc/config' 2>/dev/null) \
	$(ISO_SOURCE)/template/README $(ISO_SOURCE)/template/motd \
	$(ISO_SOURCE)/spool/moonbase.tar.bz2 $(ISO_SOURCE)/conf/config \
	$(ISO_SOURCE)/mkfiles/installer.mk

installer overlay: $(OVERLAY_DONE)

$(OVERLAY_DONE): $(OVERLAY_INPUTS)
	@echo overlay
	@rm -rf --one-file-system $(ISO_OVERLAY)
	@mkdir -p $(ISO_OVERLAY)/etc $(ISO_OVERLAY)/usr/share/lunar-install
	@$(MAKE) -s -C $(ISO_SOURCE)/lunar-install install DESTDIR=$(ISO_OVERLAY) > /dev/null
	@install -m644 $(ISO_SOURCE)/spool/moonbase.tar.bz2 $(ISO_OVERLAY)/usr/share/lunar-install/moonbase.tar.bz2
	@$(SUBST) $(ISO_SOURCE)/template/README > $(ISO_OVERLAY)/README
	@$(SUBST) $(ISO_SOURCE)/template/motd > $(ISO_OVERLAY)/usr/share/lunar-install/motd
	@cp -r $(ISO_SOURCE)/livecd/template/etc/systemd $(ISO_OVERLAY)/etc/
	@for f in $(ISO_ETC_FILES); do \
	  $(SUBST) $(ISO_SOURCE)/livecd/template/etc/$$f > $(ISO_OVERLAY)/etc/$$f || exit 1; \
	done
	@touch $@
