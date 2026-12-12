.PHONY: test test-smoke test-full test-smoke-proxmox test-full-proxmox

# The tests of the images built here (docs/testing.md); they never start a
# build. The suites are in conf/tests, scripts/run-tests runs them:
#
#   test-smoke, test-full                  installer tests with QEMU/KVM here,
#                                          one at a time
#   test-smoke-proxmox, test-full-proxmox  installer tests on the Proxmox VE
#                                          node TEST_PVE_HOST, over ssh
#
# Each one also tests the cloud image (BIOS and UEFI, QEMU here) alongside,
# when there is one (make cloudimage; x86_64 only). The results go to
# test-results/, emptied first.

TEST_ISO = $(ISO_SOURCE)/lunar-$(ISO_VERSION).iso
TEST_IMAGE = $(ISO_SOURCE)/lunar-$(ISO_VERSION).qcow2
TEST_RESULTS = $(ISO_SOURCE)/test-results
TEST_RUN = $(ISO_SOURCE)/scripts/run-tests -a $(ISO_ARCH) -o $(TEST_RESULTS)

TEST_CLOUD = $(if $(filter x86_64,$(ISO_ARCH)),$(if $(wildcard $(TEST_IMAGE)),-c $(TEST_IMAGE)))
TEST_PVE_JOBS ?= 1
TEST_PVE_OPTS = $(strip $(if $(TEST_PVE_STORAGE),-s $(TEST_PVE_STORAGE)) \
	$(if $(TEST_PVE_BRIDGE),-b $(TEST_PVE_BRIDGE)) \
	$(if $(TEST_PVE_VLAN),-v $(TEST_PVE_VLAN)))

test: test-smoke

test-smoke test-full:
	@[ -f $(TEST_ISO) ] || { echo "No $(TEST_ISO): run make iso first"; exit 2; }
	@[ -n "$(TEST_CLOUD)" ] || echo "No cloud image test: no $(notdir $(TEST_IMAGE)) (make cloudimage), or not x86_64"
	@$(TEST_RUN) -s $(@:test-%=%) $(TEST_CLOUD) $(TEST_ISO)

test-smoke-proxmox test-full-proxmox:
	@[ -n "$(TEST_PVE_HOST)" ] || { echo "Set TEST_PVE_HOST (and the other TEST_PVE_ settings) in conf/config"; exit 2; }
	@[ -f $(TEST_ISO) ] || { echo "No $(TEST_ISO): run make iso first"; exit 2; }
	@[ -n "$(TEST_CLOUD)" ] || echo "No cloud image test: no $(notdir $(TEST_IMAGE)) (make cloudimage), or not x86_64"
	@$(TEST_RUN) -s $(@:test-%-proxmox=%) -R '$(TEST_PVE_HOST)' -j $(TEST_PVE_JOBS) \
		$(if $(TEST_PVE_ISO_STORAGE),-S '$(TEST_PVE_ISO_STORAGE)') \
		$(if $(TEST_PVE_OPTS),-e '$(TEST_PVE_OPTS)') $(TEST_CLOUD) $(TEST_ISO)
