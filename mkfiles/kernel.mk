.PHONY: kernel linux

# The precompiled kernel both images and the installer use: the lunar
# package of linux plus the files needed to build external modules, and the
# "kernels" list the installer offers. Rebuilt only when the kernel config,
# the zlocal patches or the linux module change. The build root's /boot is
# left alone: the images take the kernel from this package.
KERNEL_TARBALL = $(ISO_TARGET)/var/cache/lunar/linux-$(ISO_ARCH).tar.xz
KERNEL_LIST = $(ISO_TARGET)/var/cache/lunar/kernels

kernel linux: $(KERNEL_TARBALL)

$(KERNEL_TARBALL): $(ISO_STAMPS)/.stage2 $(ISO_STAMPS)/.zlocal-sync \
		$(ISO_SOURCE)/kernels/conf/generic.$(ISO_ARCH) \
		$(wildcard $(ISO_TARGET)/var/lib/lunar/moonbase/core/kernel/linux/DETAILS*)
	@echo linux
	@cp $(ISO_SOURCE)/kernels/conf/generic.$(ISO_ARCH) $(ISO_TARGET)/etc/lunar/local/.config.current
	@$(ISO_SOURCE)/scripts/chroot-build bash -c 'lin -c linux' </dev/null
	@set -e; \
	v=$$($(ISO_SOURCE)/scripts/chroot-build lvu installed linux); \
	cache=$(ISO_TARGET)/var/cache/lunar/linux-$$v-$(ISO_BUILD).tar.xz; \
	xz -d -c $$cache > $@.tar; \
	rm $$cache; \
	find $(ISO_TARGET)/usr/src -path '$(ISO_TARGET)/usr/src/linux*' ! -type d \( \
	-type l -o \
	-path '$(ISO_TARGET)/usr/src/linux-*/.config' -o \
	-path '$(ISO_TARGET)/usr/src/linux-*/Module.symvers' -o \
	-path '$(ISO_TARGET)/usr/src/linux-*/scripts/*' -o \
	-path '$(ISO_TARGET)/usr/src/linux-*/include/*' -o \
	-name 'Makefile*' -o \
	-name 'Kconfig*' \) -printf 'usr/src/%P\n' > $@.files; \
	tar -rf $@.tar -C $(ISO_TARGET) -T $@.files; \
	rm $@.files; \
	xz -f $@.tar; \
	echo "linux-$(ISO_ARCH):$$v:You have no choice" > $(KERNEL_LIST); \
	mv $@.tar.xz $@
