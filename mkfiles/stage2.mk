.INTERMEDIATE: stage2 stage2-target stage2-base stage2-modules stage2-spool stage2-extract-moonbase stage2-moonbase stage2-toolchain stage2-build

.SECONDARY: $(ISO_STAMPS)/.stage2-target $(ISO_STAMPS)/.stage2-base $(ISO_STAMPS)/.stage2-modules $(ISO_STAMPS)/.stage2-spool $(ISO_STAMPS)/.stage2-extract-moonbase $(ISO_STAMPS)/.stage2-moonbase $(ISO_STAMPS)/.stage2-toolchain $(ISO_STAMPS)/.stage2

stage2: stage2-build $(ISO_TARGET)/var/cache/lunar/packages


# clean the target directory for stage2
$(ISO_STAMPS)/.stage2-target: stage1
	@echo stage2-target
	@rm -f $(ISO_STAMPS)/.stage2-base $(ISO_STAMPS)/.stage2-modules $(ISO_STAMPS)/.stage2-spool $(ISO_STAMPS)/.stage2-extract-moonbase $(ISO_STAMPS)/.stage2-moonbase $(ISO_STAMPS)/.stage2-toolchain $(ISO_STAMPS)/.stage2
	@rm -rf $(ISO_TARGET)
	@mkdir $(ISO_TARGET)
	@touch $@

stage2-target: $(ISO_STAMPS)/.stage2-target


# create base directory structure
$(ISO_STAMPS)/.stage2-base: stage2-target
	@echo stage2-base
	@mkdir -p $(ISO_TARGET)/usr/{bin,lib}
ifeq ($(ISO_MERGED_USR),yes)
# sbin is merged into bin as well: systemd taints the system "unmerged-bin"
# unless /usr/sbin is a symlink to bin
	@mkdir -p $(ISO_TARGET)/usr/local/bin
	@ln -snf usr/bin $(ISO_TARGET)/bin
	@ln -snf usr/bin $(ISO_TARGET)/sbin
	@ln -snf usr/lib $(ISO_TARGET)/lib
	@ln -snf bin $(ISO_TARGET)/usr/sbin
	@ln -snf bin $(ISO_TARGET)/usr/local/sbin
ifeq ($(ISO_ARCH),x86_64)
	@ln -snf usr/lib $(ISO_TARGET)/lib64
	@ln -snf lib $(ISO_TARGET)/usr/lib64
endif
ifeq ($(ISO_ARCH),i686)
	@ln -snf usr/lib $(ISO_TARGET)/lib32
	@ln -snf lib $(ISO_TARGET)/usr/lib32
endif
else
	@mkdir -p $(ISO_TARGET)/{bin,sbin,lib,usr/sbin}
ifeq ($(ISO_ARCH),x86_64)
	@ln -snf lib $(ISO_TARGET)/lib64
	@ln -snf lib $(ISO_TARGET)/usr/lib64
endif
ifeq ($(ISO_ARCH),i686)
	@ln -snf lib $(ISO_TARGET)/lib32
	@ln -snf lib $(ISO_TARGET)/usr/lib32
endif
endif
	@cp -r $(ISO_SOURCE)/template/etc $(ISO_TARGET)
	@chmod 0600 $(ISO_TARGET)/etc/shadow
	@cp -r $(ISO_SOURCE)/template/var $(ISO_TARGET)
	@[ ! -d $(ISO_SOURCE)/template/usr ] || cp -r $(ISO_SOURCE)/template/usr $(ISO_TARGET)
	@cp $(ISO_SOURCE)/kernels/conf/generic.$(ISO_ARCH) $(ISO_TARGET)/etc/lunar/local/.config.current
	@echo MAKES=$(ISO_MAKES) > $(ISO_TARGET)/etc/lunar/local/optimizations.GNU_MAKE
	@touch $@

stage2-base: $(ISO_STAMPS)/.stage2-base


# install the module caches
$(ISO_STAMPS)/.stage2-modules: stage2-base
	@echo stage2-modules
	@for archive in $(ISO_SOURCE)/cache/*-$(ISO_BUILD).tar.xz ; do \
	  tar -xJf "$$archive" -C $(ISO_TARGET) --keep-directory-symlink || exit 1 ; \
	done
	@mkdir -p $(ISO_TARGET)/var/state/lunar
	@touch $(ISO_TARGET)/var/state/lunar/packages.backup
	@grep -v "`sed 's/^/^/;s/:.*/:/' $(ISO_SOURCE)/cache/packages`" $(ISO_TARGET)/var/state/lunar/packages.backup | cat > $(ISO_TARGET)/var/state/lunar/packages
	@cat $(ISO_SOURCE)/cache/packages >> $(ISO_TARGET)/var/state/lunar/packages
	@cp $(ISO_TARGET)/var/state/lunar/packages $(ISO_TARGET)/var/state/lunar/packages.backup
	@$(ISO_SOURCE)/scripts/chroot-build /sbin/ldconfig
	@touch $@

stage2-modules: $(ISO_STAMPS)/.stage2-modules


# copy the source files
$(ISO_STAMPS)/.stage2-spool: stage2-target download
	@echo stage2-spool
	@mkdir -p $(ISO_TARGET)/var/spool/lunar
	@ln $(ISO_SOURCE)/spool/* $(ISO_TARGET)/var/spool/lunar/
	@touch $@

stage2-spool: $(ISO_STAMPS)/.stage2-spool


$(ISO_STAMPS)/.stage2-extract-moonbase: stage2-target $(ISO_SOURCE)/spool/moonbase.tar.bz2
	@echo stage2-extract-moonbase
	@mkdir -p $(ISO_TARGET)/var/lib/lunar/moonbase
	@rm -r $(ISO_TARGET)/var/lib/lunar/moonbase
	@tar -xjf $(ISO_SOURCE)/spool/moonbase.tar.bz2 -C $(ISO_TARGET)/var/lib/lunar moonbase/core moonbase/aliases
	@mkdir -p $(ISO_TARGET)/var/lib/lunar/moonbase/zlocal
	@if [ -d $(ISO_SOURCE)/template/var/lib/lunar/moonbase/zlocal ]; then \
	  cp -r $(ISO_SOURCE)/template/var/lib/lunar/moonbase/zlocal/* $(ISO_TARGET)/var/lib/lunar/moonbase/zlocal/ 2>/dev/null || true; \
	fi
	@$(ISO_SOURCE)/scripts/check-zlocal-versions $(ISO_TARGET)/var/lib/lunar/moonbase
	@mkdir -p $(ISO_TARGET)/var/state/lunar/moonbase
	@touch $(ISO_TARGET)/var/state/lunar/packages{,.backup}
	@cp $(ISO_SOURCE)/template/var/state/lunar/depends $(ISO_TARGET)/var/state/lunar/depends
	@cp $(ISO_TARGET)/var/state/lunar/depends{,.backup}
	@touch $@

stage2-extract-moonbase: $(ISO_STAMPS)/.stage2-extract-moonbase


# generate the required cache files
$(ISO_STAMPS)/.stage2-moonbase: stage2-base stage2-modules stage2-extract-moonbase
	@echo stage2-build-moonbase
	@$(ISO_SOURCE)/scripts/chroot-build lsh create_module_index
	@$(ISO_SOURCE)/scripts/chroot-build lsh create_depends_cache
	@$(ISO_SOURCE)/scripts/chroot-build lsh update_plugins
	@touch $@

stage2-moonbase: $(ISO_STAMPS)/.stage2-moonbase


# build all the require modules for the iso. The list is recomputed on every
# run (the tarball can be replaced by an older copy, which its mtime wouldn't
# show) and rewritten only when it changes.
.PHONY: FORCE
FORCE:

$(ISO_SOURCE)/conf/modules.all: $(ISO_SOURCE)/spool/moonbase.tar.bz2 FORCE
	@echo ALL_MODULES=`tar -tf $< | sed -n 's@^moonbase/core/\([^/]*/\)*\([^/]\+\)/DETAILS\(\.$(ISO_ARCH)\)\?$$@\2@p' | LC_ALL=C sort -u` > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi

# not for "make clean", the tests or moonbase-git alone: making it can
# download moonbase
ifneq ($(if $(MAKECMDGOALS),$(filter-out clean test test-% moonbase-git,$(MAKECMDGOALS)),all),)
-include $(ISO_SOURCE)/conf/modules.all
endif
include $(ISO_SOURCE)/conf/modules.stage2
include $(ISO_SOURCE)/conf/modules.kernel
include $(ISO_SOURCE)/conf/modules.exclude
-include $(ISO_SOURCE)/conf/modules.exclude.$(ISO_ARCH)

# Build the modules in $mods inside the chroot. A module only counts as built
# when lin succeeds and leaves a package cache for the installed version:
# "lsh module_installed" alone is also true for modules registered from the
# stage1 caches, so it can't tell when their rebuild failed.
STAGE2_LIN_CHECK = v=$$(lvu installed $$mod); ls /var/cache/lunar/$$mod-$$v-*.tar.xz > /dev/null 2>&1 || { echo "ERROR: $$mod left no package cache for version $$v" >&2; exit 1; }
STAGE2_LIN_LOOP = n=0; for mod in $${mods[@]}; do n=$$((n+1)); echo "-> BUILDING $$mod ($$n of $${\#mods[@]})"; lin -c $$mod || { echo "ERROR: $$mod failed to build" >&2; exit 1; }; $(STAGE2_LIN_CHECK); done

# Every module must be in the build root's moonbase before hours of lin
STAGE2_CHECK = $(ISO_SOURCE)/scripts/check-stage2-modules $(ISO_TARGET)/var/lib/lunar/moonbase/core
STAGE2_BUILD_MODULES = $(filter-out $(KERNEL_MODULES) $(STAGE2_MODULES) $(EXCLUDE_MODULES),$(ALL_MODULES))

$(ISO_STAMPS)/.stage2-toolchain: stage2-moonbase stage2-spool $(ISO_SOURCE)/conf/modules.all
	@echo stage2-toolchain
	@$(STAGE2_CHECK) $(STAGE2_MODULES)
	@ASK_FOR_REBUILDS=n PROMPT_DELAY=0 $(ISO_SOURCE)/scripts/chroot-build bash -c 'export LANG=C LC_ALL=C; mods=($(STAGE2_MODULES)); $(STAGE2_LIN_LOOP)' </dev/null
	@touch $@

stage2-toolchain: $(ISO_STAMPS)/.stage2-toolchain

$(ISO_STAMPS)/.stage2: stage2-toolchain
	@echo stage2-build
	@$(STAGE2_CHECK) $(STAGE2_BUILD_MODULES)
	@cp /etc/resolv.conf $(ISO_TARGET)/etc/resolv.conf
	@ASK_FOR_REBUILDS=n PROMPT_DELAY=0 $(ISO_SOURCE)/scripts/chroot-build bash -c 'export LANG=C LC_ALL=C; mods=($$(lsh sort_by_dependency $(STAGE2_BUILD_MODULES))); $(STAGE2_LIN_LOOP)' </dev/null
	# Rebuild systemd again to enable cryptsetup (cyclic dependency)
	@perl -pe -i 'if(/^systemd:cryptsetup/) { s/:off:/:on:/; }' $(ISO_TARGET)/var/state/lunar/depends
	@ASK_FOR_REBUILDS=n PROMPT_DELAY=0 $(ISO_SOURCE)/scripts/chroot-build bash -c 'mod=systemd; lin -c $$mod || { echo "ERROR: $$mod failed to rebuild" >&2; exit 1; }; $(STAGE2_LIN_CHECK)' </dev/null
	@rm -f $(ISO_TARGET)/etc/resolv.conf
	@touch $@

stage2-build: $(ISO_STAMPS)/.stage2

# The package list both images install from: the installed modules of the
# build root without the kernel, which is packaged separately. Regenerated
# whenever lunar's state changes (a later "lin" in make chroot reaches the
# images), but only rewritten when its content changes, so that rebuilding
# the kernel doesn't make the images look stale.
$(ISO_TARGET)/var/cache/lunar/packages: $(ISO_STAMPS)/.stage2 $(wildcard $(ISO_TARGET)/var/state/lunar/packages)
	@mkdir -p $(ISO_TARGET)/var/cache/lunar
	@grep -v $(foreach m,$(KERNEL_MODULES),-e '^$(m):') $(ISO_TARGET)/var/state/lunar/packages > $@.tmp || true
	@if cmp -s $@.tmp $@; then rm $@.tmp; else echo package-list; mv $@.tmp $@; fi


# Copy zlocal from the template into the build root again, so that zpatches
# and module overrides added after stage2 are used by later builds (the
# kernel). Removed overrides and zpatches are removed from the build root as
# well; nothing else writes to its zlocal.
ZLOCAL_SOURCE = $(ISO_SOURCE)/template/var/lib/lunar/moonbase/zlocal
# files and directories: deleting a zpatch changes its directory
ZLOCAL_FILES := $(shell find $(ZLOCAL_SOURCE) 2>/dev/null)

$(ISO_STAMPS)/.zlocal-sync: $(ISO_STAMPS)/.stage2 $(ZLOCAL_FILES)
	@echo zlocal-sync
	@mkdir -p $(ZLOCAL_SOURCE) $(ISO_TARGET)/var/lib/lunar/moonbase/zlocal
	@rsync -a --delete $(ZLOCAL_SOURCE)/ $(ISO_TARGET)/var/lib/lunar/moonbase/zlocal/
	@$(ISO_SOURCE)/scripts/check-zlocal-versions $(ISO_TARGET)/var/lib/lunar/moonbase
	@touch $@

.PHONY: zlocal-sync
zlocal-sync: $(ISO_STAMPS)/.zlocal-sync
