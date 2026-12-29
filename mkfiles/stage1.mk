.INTERMEDIATE: stage1 stage1-spool stage1-moonbase stage1-toolchain stage1-build stage1-cache

stage1: stage1-cache


# install the sources
$(ISO_STAMPS)/.stage1-spool: download
	@echo stage1-spool
	@mkdir -p $(ISO_TARGET)/var/spool/lunar
	@ln -f $(ISO_SOURCE)/spool/* $(ISO_TARGET)/var/spool/lunar/
	@touch $@

stage1-spool: $(ISO_STAMPS)/.stage1-spool


# generate the required cache files. The kernel config replaces the template's
# stub: modules that check kernel options (systemd) read it when the build
# host isn't running a Lunar kernel
$(ISO_STAMPS)/.stage1-moonbase: bootstrap install-moonbase
	@echo stage1-moonbase
	@cp $(ISO_TARGET)/var/state/lunar/packages $(ISO_TARGET)/var/state/lunar/packages.backup
	@$(ISO_SOURCE)/scripts/bootstrap-finalize-root
	@cp $(ISO_SOURCE)/kernels/conf/generic.$(ISO_ARCH) $(ISO_TARGET)/etc/lunar/local/.config.current
	@$(ISO_SOURCE)/scripts/chroot-build lsh create_module_index
	@$(ISO_SOURCE)/scripts/chroot-build lsh create_depends_cache
	@$(ISO_SOURCE)/scripts/chroot-build lsh update_plugins
	@touch $@

stage1-moonbase: $(ISO_STAMPS)/.stage1-moonbase


# Build the modules in $mods inside the chroot. lin must succeed and leave a
# package cache for the installed version: "lsh module_installed" alone is
# also true for the modules the bootstrap registered, so it can't tell when
# their rebuild failed. STAGE2_LIN_CHECK is defined in stage2.mk.
STAGE1_LIN_LOOP = n=0; for mod in $${mods[@]}; do n=$$((n+1)); echo "-> BUILDING $$mod ($$n of $${\#mods[@]})"; lin -rc $$mod || { echo "ERROR: $$mod failed to build" >&2; exit 1; }; $(STAGE2_LIN_CHECK); done

# first build sequence to get the toolchain installed properly
include $(ISO_SOURCE)/conf/modules.toolchain

$(ISO_STAMPS)/.stage1-toolchain: stage1-moonbase stage1-spool
	@echo stage1-toolchain
	@$(ISO_SOURCE)/scripts/chroot-build bash -c 'export LANG=C LC_ALL=C; mods=($(TOOLCHAIN_MODULES)); $(STAGE1_LIN_LOOP)' </dev/null
	@touch $@

stage1-toolchain: $(ISO_STAMPS)/.stage1-toolchain


# first time build all the require modules for a minimal system
include $(ISO_SOURCE)/conf/modules.stage1

$(ISO_STAMPS)/.stage1: stage1-toolchain
	@echo stage1-build
	@$(ISO_SOURCE)/scripts/chroot-build bash -c 'export LANG=C LC_ALL=C; mods=($$(lsh sort_by_dependency $(filter-out $(TOOLCHAIN_MODULES),$(STAGE1_MODULES)))); $(STAGE1_LIN_LOOP)' </dev/null
	@touch $@

stage1-build: $(ISO_STAMPS)/.stage1


ifeq ($(STAGE1_CACHE),)
# replace the cache with the new build cache. cache/packages registers every
# installed module that left a package cache, not only $(STAGE1_MODULES):
# stage2 unpacks every cache, and a module that is unpacked but not registered
# (Linux-PAM, systemd, ... built as dependencies) is rebuilt there as a fresh
# install. Its "install if missing" files, such as /etc/pam.d/system-auth,
# then drop out of its install log and end up untracked in aaa_base.
$(ISO_SOURCE)/cache/.stage1: stage1-build
	@echo stage1-cache
	@rm -rf $(ISO_SOURCE)/cache
	@cp -r $(ISO_TARGET)/var/cache/lunar $(ISO_SOURCE)/cache
	@while IFS=: read -r mod date state ver size; do \
	  if [ -f "$(ISO_SOURCE)/cache/$$mod-$$ver-$(ISO_BUILD).tar.xz" ]; then \
	    echo "$$mod:$$date:$$state:$$ver:$$size"; \
	  fi; \
	done < $(ISO_TARGET)/var/state/lunar/packages > $(ISO_SOURCE)/cache/packages
	@[ -s $(ISO_SOURCE)/cache/packages ] || { echo "ERROR: no package cache in cache/ is named *-$(ISO_BUILD).tar.xz (ISO_BUILD in conf/config)" >&2; exit 1; }
	@touch $@
else
# STAGE1_CACHE=DIR: no bootstrap and no stage1; stage2 starts from DIR, a
# copy of cache/ after an earlier stage1 (its packages list included). The
# caller makes sure DIR matches the moonbase and this checkout: lunar-ci
# reuses one for builds whose stage1 modules are unchanged. Pass it to every
# make of that build, or a later one rebuilds stage1. The download comes
# first: it fills BUILD (moonbase, sources) that stage2-target then replaces
$(ISO_SOURCE)/cache/.stage1: download
	@echo "stage1-cache: from $(STAGE1_CACHE)"
	@[ -f $(STAGE1_CACHE)/packages ] || { echo "ERROR: $(STAGE1_CACHE) has no stage1 packages list" >&2; exit 1; }
	@rm -rf $(ISO_SOURCE)/cache
	@cp -a $(STAGE1_CACHE) $(ISO_SOURCE)/cache
	@touch $@
endif

stage1-cache: $(ISO_SOURCE)/cache/.stage1
