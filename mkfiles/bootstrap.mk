.INTERMEDIATE: target bootstrap bootstrap-base bootstrap-sources bootstrap-toolchain bootstrap-modules
.PHONY: bootstrap-save

# with STAGE1_CACHE no bootstrap runs at all: nothing to restore
ifneq ($(STAGE1_CACHE),)
override BOOTSTRAP_CACHE :=
endif

bootstrap: bootstrap-base install-moonbase bootstrap-sources bootstrap-toolchain bootstrap-modules


# this rule is shared with the download
$(ISO_STAMPS)/.target:
	@rm -rf $(ISO_TARGET)
	@mkdir -p $(ISO_TARGET) $(ISO_STAMPS)
	@touch $@

target: $(ISO_STAMPS)/.target


ifeq ($(BOOTSTRAP_CACHE),)
# fill the target with the base file required
$(ISO_STAMPS)/.base: $(ISO_STAMPS)/.target
	@echo bootstrap-base
	@mkdir -p $(ISO_TARGET)/{dev,proc,run,sys,tmp,usr/{bin,lib,src},var}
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
# aarch64 has no lib64 or lib32 links: its libraries are in /usr/lib only
	@ln -sf ../run/lock $(ISO_TARGET)/var/lock
	@ln -sf ../run $(ISO_TARGET)/var/run
	@cp -r $(ISO_SOURCE)/template/etc $(ISO_TARGET)
	@chmod 0600 $(ISO_TARGET)/etc/shadow
	@cp -r $(ISO_SOURCE)/template/var $(ISO_TARGET)
	@[ ! -d $(ISO_SOURCE)/template/usr ] || cp -r $(ISO_SOURCE)/template/usr $(ISO_TARGET)
	@echo MAKES=$(ISO_MAKES) > $(ISO_TARGET)/etc/lunar/local/optimizations.GNU_MAKE
ifeq ($(ISO_MERGED_USR),yes)
	@echo "MERGED_USR=yes" > $(ISO_TARGET)/etc/lunar/local/merged-usr
endif
	@touch $@

else
# BOOTSTRAP_CACHE=DIR: BUILD as an earlier bootstrap left it (bootstrap-save),
# instead of building the toolchain and the bootstrap modules. The caller
# makes sure DIR matches: lunar-ci reuses one for builds whose bootstrap
# modules are unchanged. The moonbase of this build replaces the saved one
# (install-moonbase after the restore), and the sources are fetched as usual
$(ISO_STAMPS)/.base: $(ISO_STAMPS)/.target
	@echo "bootstrap-base: from $(BOOTSTRAP_CACHE)"
	@[ -f $(BOOTSTRAP_CACHE)/bootstrap.tar ] || { echo "ERROR: $(BOOTSTRAP_CACHE) has no bootstrap.tar" >&2; exit 1; }
	@tar -xpf $(BOOTSTRAP_CACHE)/bootstrap.tar --numeric-owner -C $(ISO_TARGET)
	@touch $@

$(ISO_STAMPS)/.install-moonbase: | $(ISO_STAMPS)/.base
endif

bootstrap-base: $(ISO_STAMPS)/.base

$(ISO_STAMPS)/.bootstrap-sources: $(ISO_STAMPS)/.base $(ISO_STAMPS)/.install-moonbase
	@echo bootstrap-sources
	@BOOTSTRAP_MODULES_OUT=$(ISO_STAMPS)/bootstrap.modules $(ISO_SOURCE)/scripts/bootstrap-fetch-sources bootstrap
	@$(ISO_SOURCE)/scripts/bootstrap-check-sources $(ISO_STAMPS)/bootstrap.modules
	@touch $@

bootstrap-sources: $(ISO_STAMPS)/.bootstrap-sources

ifeq ($(BOOTSTRAP_CACHE),)
$(ISO_STAMPS)/.bootstrap-toolchain: $(ISO_STAMPS)/.bootstrap-sources
	@echo bootstrap-toolchain
	@$(ISO_SOURCE)/scripts/bootstrap-build-toolchain
	@touch $@
else
$(ISO_STAMPS)/.bootstrap-toolchain: $(ISO_STAMPS)/.bootstrap-sources
	@echo "bootstrap-toolchain: from $(BOOTSTRAP_CACHE)"
	@touch $@
endif

bootstrap-toolchain: $(ISO_STAMPS)/.bootstrap-toolchain

ifeq ($(BOOTSTRAP_CACHE),)
$(ISO_STAMPS)/.bootstrap-modules: $(ISO_STAMPS)/.bootstrap-toolchain
	@echo bootstrap-modules
	@$(ISO_SOURCE)/scripts/bootstrap-build-modules
	@touch $@
else
$(ISO_STAMPS)/.bootstrap-modules: $(ISO_STAMPS)/.bootstrap-toolchain
	@echo "bootstrap-modules: from $(BOOTSTRAP_CACHE)"
	@touch $@
endif

bootstrap-modules: $(ISO_STAMPS)/.bootstrap-modules


# BOOTSTRAP_SAVE=DIR: keep BUILD as the bootstrap left it, for a later
# build's BOOTSTRAP_CACHE: DIR/bootstrap.tar (without the bootstrap's work
# directories and the moonbase, which every build installs again) and
# DIR/modules, the modules the bootstrap built (their moonbase directories
# tell whether a saved bootstrap still fits). Only right after bootstrap:
# stage1 changes BUILD. DIR is replaced as a whole
bootstrap-save: $(ISO_STAMPS)/.bootstrap-modules
	@echo "bootstrap-save: to $(BOOTSTRAP_SAVE)"
	@[ -n "$(BOOTSTRAP_SAVE)" ] || { echo "ERROR: bootstrap-save needs BOOTSTRAP_SAVE=DIR" >&2; exit 1; }
	@[ ! -e $(ISO_STAMPS)/.stage1-moonbase ] || { echo "ERROR: stage1 has changed BUILD since the bootstrap" >&2; exit 1; }
	@[ -f $(ISO_STAMPS)/bootstrap.modules ] || { echo "ERROR: no $(ISO_STAMPS)/bootstrap.modules: bootstrap-sources ran before it was written" >&2; exit 1; }
	@rm -rf $(BOOTSTRAP_SAVE).tmp
	@mkdir -p $(BOOTSTRAP_SAVE).tmp
	@tar -cf $(BOOTSTRAP_SAVE).tmp/bootstrap.tar --numeric-owner --one-file-system \
	  --exclude=./.bootstrap-work --exclude=./var/lib/lunar/moonbase -C $(ISO_TARGET) .
	@cp $(ISO_STAMPS)/bootstrap.modules $(BOOTSTRAP_SAVE).tmp/modules
	@rm -rf $(BOOTSTRAP_SAVE)
	@mv $(BOOTSTRAP_SAVE).tmp $(BOOTSTRAP_SAVE)
