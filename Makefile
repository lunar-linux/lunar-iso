#
# Makefile to make ISO's
#

# Default target
all: iso

#
# all user configurable options are in conf/config
#

# The recipes use bash features (brace expansion, &>), so don't run them
# with the host's /bin/sh, which is dash on Debian and Ubuntu
SHELL := /bin/bash

# need to make this defined during run-time
ISO_SOURCE:=$(shell bash -c "pwd -P")

# define the kernel arch name
###ISO_KARCH=$(shell arch | grep -qw i.86 && echo i386 || arch)
# and the general arch (i386/i686)
ISO_ARCH:=$(shell arch)

include $(ISO_SOURCE)/conf/config

# The bootstrap scripts read BOOTSTRAP_JOBS from the environment. It is
# exported below even when conf/config doesn't set it, which would export an
# empty value and make them fall back to -j1 (ISO_MAKES isn't exported).
BOOTSTRAP_JOBS ?= $(ISO_MAKES)

$(ISO_SOURCE)/conf/config:
	@echo First copy conf/config.in to conf/config and change the base
	@echo parameters. Afterwards run make again.

###ISO_KSUFFIX = $(shell if echo $(ISO_KVER) | grep -q "^2\.6\." ; then echo 2.6 ; else echo 2.4 ; fi ;)

ifeq ($(ISO_ARCH),x86_64)
  ISO_LD_LINUX = ld-linux-x86-64.so.2
else ifeq ($(ISO_ARCH),aarch64)
  ISO_LD_LINUX = ld-linux-aarch64.so.1
else
  ISO_LD_LINUX = ld-linux.so.2
endif

# define the location where the ISO will be generated
ISO_TARGET = $(ISO_SOURCE)/BUILD

# persistent stamp directory for tracking build progress
ISO_STAMPS = $(ISO_SOURCE)/stamps

# the images are assembled outside the build root (docs/build-layers.md):
# ISO_LIVE is the live system, ISO_OVERLAY the small files merged over it in
# the squashfs, ISO_CD the ISO 9660 tree
ISO_DIR = $(ISO_SOURCE)/ISO
ISO_LIVE = $(ISO_DIR)/live
ISO_OVERLAY = $(ISO_DIR)/overlay
ISO_CD = $(ISO_DIR)/cd

###export ISO_SOURCE ISO_TARGET ISO_MAJOR ISO_MINOR ISO_VERSION ISO_CODENAME \
###       ISO_DATE ISO_CNAME ISO_KVER ISO_PVER ISO_GRSVER ISO_LUNAR_MODULE \
###       ISO_KSUFFIX ISO_MAKES ISO_REDUCE ISO_BUILD ISO_KARCH ISO_GCCARCH

export ISO_SOURCE ISO_TARGET ISO_BUILD ISO_VERSION ISO_CODENAME ISO_DATE ISO_LABEL ISO_MAJOR \
       ISO_ARCH ISO_GCCARCH BOOTSTRAP_HOST BOOTSTRAP_TARGET BOOTSTRAP_CROSS_TARGET \
       BOOTSTRAP_JOBS BOOTSTRAP_NO_PATCH_MODULES MOONBASE_URL ISO_LD_LINUX ISO_MERGED_USR \
       ISO_SOURCE_CACHE ISO_SOURCE_CACHE_DAYS \
       ISO_DIR ISO_LIVE ISO_OVERLAY ISO_CD

.SUFFIXES:

# a failed recipe must not leave a newer, half-written target behind
.DELETE_ON_ERROR:

include mkfiles/bootstrap.mk
include mkfiles/download.mk
include mkfiles/stage1.mk
include mkfiles/stage2.mk
include mkfiles/pack.mk
include mkfiles/kernel.mk
include mkfiles/installer.mk
include mkfiles/iso.mk
include mkfiles/cloudimage.mk
include mkfiles/docker.mk
include mkfiles/test.mk

clean:
	rm -rf --one-file-system $(ISO_TARGET) $(ISO_DIR) $(ISO_SOURCE)/{spool,cache,stamps,efiboot.img}
	rm -f $(ISO_SOURCE)/lunar-$(ISO_VERSION).qcow2{,.sha256}

# remove the assembled images only; the build root and its caches stay
clean-iso:
	rm -rf --one-file-system $(ISO_DIR) $(ISO_SOURCE)/efiboot.img $(ISO_SOURCE)/lunar-$(ISO_VERSION).iso

# Convenient target for development
chroot:
	$(ISO_SOURCE)/scripts/chroot-build /bin/bash

dist:
	@sha256sum lunar-$(ISO_VERSION).iso > lunar-$(ISO_VERSION).iso.sha256
	@xz lunar-$(ISO_VERSION).iso
	@sha256sum lunar-$(ISO_VERSION).iso.xz > lunar-$(ISO_VERSION).iso.xz.sha256
	@[ ! -f lunar-$(ISO_VERSION).qcow2 ] || sha256sum lunar-$(ISO_VERSION).qcow2 > lunar-$(ISO_VERSION).qcow2.sha256
