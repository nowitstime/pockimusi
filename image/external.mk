include $(sort $(wildcard $(BR2_EXTERNAL_POCKIMUSI_PATH)/package/*/*.mk))

# The panel's init sequence is loaded as firmware when its driver probes.
# There's no initramfs, so build it into the kernel (CONFIG_EXTRA_FIRMWARE,
# relative to the kernel tree, see board/rg35xxplus/linux.fragment).
define POCKIMUSI_LINUX_PANEL_FIRMWARE
	mkdir -p $(LINUX_DIR)/external-firmware/panels
	cp $(BR2_EXTERNAL_POCKIMUSI_PATH)/board/rg35xxplus/firmware/panels/* \
		$(LINUX_DIR)/external-firmware/panels/
endef
LINUX_POST_PATCH_HOOKS += POCKIMUSI_LINUX_PANEL_FIRMWARE
