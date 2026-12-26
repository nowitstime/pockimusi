################################################################################
#
# pocki-powerd
#
################################################################################

POCKI_POWERD_SITE = $(BR2_EXTERNAL_POCKIMUSI_PATH)/package/pocki-powerd/src
POCKI_POWERD_SITE_METHOD = local
POCKI_POWERD_LICENSE = Apache-2.0
POCKI_POWERD_DEPENDENCIES = alsa-lib zlib freetype luajit

# pockiscreen (src/screen): the game's screen, buttons and saving without LÖVE,
# a test that conf/screen.txt turns on. It lives in this package because CI
# rebuilds this one on every run; a new package would rebuild the whole base.

define POCKI_POWERD_BUILD_CMDS
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra -O2 \
		-o $(@D)/pocki-powerd $(@D)/pocki-powerd.c -lasound
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra -O2 \
		-o $(@D)/pocki-usbd $(@D)/pocki-usbd.c $(@D)/shot.c -lz
	$(TARGET_CC) $(TARGET_CFLAGS) $(TARGET_LDFLAGS) -Wall -Wextra -O3 -fno-math-errno -fno-trapping-math \
		-shared -fPIC -fvisibility=hidden -I$(STAGING_DIR)/usr/include/freetype2 \
		-o $(@D)/libpockiscreen.so $(@D)/screen/draw.c $(@D)/screen/screen.c \
		$(@D)/screen/system.c -lfreetype -lm -lpthread
endef

define POCKI_POWERD_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/pocki-powerd $(TARGET_DIR)/usr/sbin/pocki-powerd
	$(INSTALL) -D -m 0755 $(@D)/pocki-usbd $(TARGET_DIR)/usr/sbin/pocki-usbd
	$(INSTALL) -D -m 0755 $(@D)/libpockiscreen.so $(TARGET_DIR)/usr/share/pockiscreen/libpockiscreen.so
	$(INSTALL) -D -m 0644 $(@D)/screen/host.lua $(TARGET_DIR)/usr/share/pockiscreen/host.lua
	$(INSTALL) -D -m 0644 $(@D)/screen/Vera.ttf $(TARGET_DIR)/usr/share/pockiscreen/Vera.ttf
endef

$(eval $(generic-package))
