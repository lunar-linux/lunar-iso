.PHONY: test test-smoke test-pr test-full test-smoke-proxmox test-pr-proxmox test-full-proxmox test-cloudimage

# The tests of the images built here (docs/testing.md); they never start a
# build. The suites are in conf/tests, scripts/run-tests runs them:
#
#   test-smoke, test-pr, test-full         installer tests with QEMU/KVM here,
#                                          one at a time
#   test-smoke-proxmox, test-pr-proxmox,   installer tests on the Proxmox VE
#   test-full-proxmox                      node TEST_PVE_HOST, over ssh
#   test-cloudimage                        only the cloud image test
#
# The installer test targets also test the cloud image (BIOS and UEFI, QEMU
# here) alongside, as TEST_CLOUDIMAGE says. The results go to test-results/,
# emptied first.
#
# The TEST_ settings are in conf/tests.config (from conf/tests.config.in),
# which no build target depends on

-include $(ISO_SOURCE)/conf/tests.config

TEST_ISO = $(ISO_SOURCE)/lunar-$(ISO_VERSION).iso
TEST_IMAGE = $(ISO_SOURCE)/lunar-$(ISO_VERSION).qcow2
TEST_RESULTS = $(ISO_SOURCE)/test-results
TEST_RUN = $(ISO_SOURCE)/scripts/run-tests -a $(ISO_ARCH) -o $(TEST_RESULTS)

TEST_PVE_OPTS = $(strip $(if $(TEST_PVE_STORAGE),-s $(TEST_PVE_STORAGE)) \
	$(if $(TEST_PVE_BRIDGE),-b $(TEST_PVE_BRIDGE)) \
	$(if $(TEST_PVE_VLAN),-v $(TEST_PVE_VLAN)))

# Shell code that prints "-c IMAGE" when the cloud image is to be tested,
# per TEST_CLOUDIMAGE (auto, yes or no; $1 overrides it), the reasons on
# stderr. It fails when the image must be tested and can't be: not x86_64,
# missing, or out of date: one of its inputs (mkfiles/cloudimage.mk) is
# newer, so "make cloudimage" would build it again
TEST_CLOUD_NEWER = $$(find $(wildcard $(CLOUDIMAGE_INPUTS)) -maxdepth 0 -newer $(TEST_IMAGE) 2> /dev/null | head -n 1)
TEST_CLOUD_SELECT = \
	mode=$(or $(1),$(TEST_CLOUDIMAGE),auto); \
	case $$mode in (auto|yes|no) ;; (*) echo "TEST_CLOUDIMAGE must be auto, yes or no, not $$mode" >&2; exit 2 ;; esac; \
	[ $$mode != no ] || exit 0; \
	if [ $(ISO_ARCH) != x86_64 ]; then why="the cloud image is x86_64 only"; \
	elif [ ! -f $(TEST_IMAGE) ]; then why="no $(notdir $(TEST_IMAGE)) (make cloudimage)"; \
	else newer=$(TEST_CLOUD_NEWER); \
	  if [ -n "$$newer" ]; then \
	    if [ $$mode = yes ]; then why="$(notdir $(TEST_IMAGE)) is out of date: $${newer\#$(ISO_SOURCE)/} is newer (make cloudimage)"; \
	    else echo "Warning: $(notdir $(TEST_IMAGE)) is out of date ($${newer\#$(ISO_SOURCE)/} is newer): testing it anyway" >&2; fi; \
	  fi; \
	fi; \
	if [ -n "$$why" ]; then \
	  if [ $$mode = yes ]; then echo "Can't test the cloud image: $$why" >&2; exit 2; fi; \
	  echo "No cloud image test: $$why" >&2; exit 0; \
	fi; \
	echo "-c $(TEST_IMAGE)"

TEST_NEED_ISO = [ -f $(TEST_ISO) ] || { echo "No $(TEST_ISO): run make iso first"; exit 2; }

test: test-smoke

test-smoke test-pr test-full:
	@$(TEST_NEED_ISO)
	@cloud=$$($(TEST_CLOUD_SELECT)) && \
		$(TEST_RUN) -s $(@:test-%=%) $$cloud $(TEST_ISO)

test-smoke-proxmox test-pr-proxmox test-full-proxmox:
	@[ -n "$(TEST_PVE_HOST)" ] || { echo "Set TEST_PVE_HOST (and the other TEST_PVE_ settings) in conf/tests.config (from conf/tests.config.in)"; exit 2; }
	@$(TEST_NEED_ISO)
	@cloud=$$($(TEST_CLOUD_SELECT)) && \
		$(TEST_RUN) -s $(@:test-%-proxmox=%) -R '$(TEST_PVE_HOST)' -j $(or $(TEST_PVE_JOBS),1) \
		$(if $(TEST_PVE_ISO_STORAGE),-S '$(TEST_PVE_ISO_STORAGE)') \
		$(if $(TEST_PVE_OPTS),-e '$(TEST_PVE_OPTS)') $$cloud $(TEST_ISO)

# Only the cloud image, whatever TEST_CLOUDIMAGE says: it must be there (an
# out of date one is tested with a warning, as with auto)
test-cloudimage:
	@cloud=$$($(call TEST_CLOUD_SELECT,auto)) && [ -n "$$cloud" ] || exit 2; \
		$(TEST_RUN) -t "" $$cloud
