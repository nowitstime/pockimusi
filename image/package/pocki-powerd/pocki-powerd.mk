################################################################################
#
# pocki-powerd
#
################################################################################

POCKI_POWERD_SITE = $(BR2_EXTERNAL_POCKIMUSI_PATH)/package/pocki-powerd/src
POCKI_POWERD_SITE_METHOD = local
POCKI_POWERD_LICENSE = Apache-2.0
POCKI_POWERD_LICENSE_FILES = LICENSE
POCKI_POWERD_DEPENDENCIES = alsa-lib

define POCKI_POWERD_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra -O2 \
		-o $(@D)/pocki-powerd $(@D)/pocki-powerd.c -lasound
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra -O2 \
		-o $(@D)/pocki-usbd $(@D)/pocki-usbd.c
endef

define POCKI_POWERD_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/pocki-powerd $(TARGET_DIR)/usr/sbin/pocki-powerd
	$(INSTALL) -D -m 0755 $(@D)/pocki-usbd $(TARGET_DIR)/usr/sbin/pocki-usbd
endef

$(eval $(generic-package))
