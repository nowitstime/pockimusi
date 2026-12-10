################################################################################
#
# love
#
################################################################################

LOVE_VERSION = 11.5
LOVE_SOURCE = love-$(LOVE_VERSION)-linux-src.tar.gz
LOVE_SITE = https://github.com/love2d/love/releases/download/$(LOVE_VERSION)
LOVE_LICENSE = Zlib
LOVE_LICENSE_FILES = license.txt
LOVE_DEPENDENCIES = host-pkgconf luajit sdl2 openal freetype zlib libmodplug \
	libvorbis libtheora mpg123
# configure picks the Objective-C++ linker (for macOS) for the executable:
# point it at the cross compiler too
LOVE_CONF_ENV = OBJCXX="$(TARGET_CXX)"
LOVE_CONF_OPTS = --with-lua=luajit --with-luaversion=2.1 --disable-gme \
	--disable-mpg123 --disable-library-enet --disable-library-luasocket

$(eval $(autotools-package))
