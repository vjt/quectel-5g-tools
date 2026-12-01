# OpenWRT package Makefile for quectel-5g-tools
#
# To build as a local feed:
#   1. Clone this repo somewhere persistent on the build host
#   2. Add to <openwrt>/feeds.conf:
#        src-link custom /path/to/feeds-local
#   3. Symlink this package dir into feeds-local/:
#        ln -s /path/to/quectel-5g-tools/openwrt/quectel-5g-tools \
#              <openwrt>/feeds-local/quectel-5g-tools
#   4. ./scripts/feeds update custom && ./scripts/feeds install -a -p custom
#   5. make menuconfig (Network -> quectel-5g-tools)
#   6. make package/quectel-5g-tools/compile

include $(TOPDIR)/rules.mk

PKG_NAME:=quectel-5g-tools
PKG_VERSION:=1.10.3
PKG_RELEASE:=1

PKG_LICENSE:=MIT
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Marcello Barnaba <mbarnaba@meta.com>

# Build from the checkout this Makefile lives in, not from a tarball.
#
# The package dir is symlinked into <sdk>/package/, so the sources sit two
# levels up ($(CURDIR)/../.. == the repo root). Fetching them from github
# instead used to break in two ways: anonymous git-over-https is refused
# from datacenter IPs (GitHub answers 401, so SDK builds on rented build
# hosts died), and PKG_SOURCE_VERSION:=HEAD could package a different
# commit than the one the build was triggered for.
#
# The glob skips dotfiles on purpose — no .git in the build dir.
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-$(PKG_VERSION)

include $(INCLUDE_DIR)/package.mk

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) $(CURDIR)/../../* $(PKG_BUILD_DIR)/
endef

define Package/quectel-5g-tools
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Quectel 5G Modem Tools
  DEPENDS:=+lua +luaposix +libuci-lua +luci-lib-jsonc +modemmanager +curl
  URL:=https://github.com/vjt/quectel-5g-tools
endef

define Package/quectel-5g-tools/description
  A collection of Lua tools for monitoring and configuring Quectel 5G modems.
  Designed for GL.iNET routers with Quectel RM520N-GL modems.
  Includes:
    - 5g-info: CLI tool for displaying modem information
    - 5g-monitor: Real-time TUI monitor with signal quality display and beeps
    - 5g-led-bars: procd service driving the GL-X3000 5G signal LEDs from RSRP
    - 5g-watchdog: procd service that detects NSA NR SCG drops via AT
      and forces a re-attach (mode_toggle, then bearer_reconnect).
    - at: Simple AT command wrapper
    - 5g-lock: Band and cell locking utility
    - Prometheus collector for prometheus-node-exporter-lua
endef

# This is a pure-script package — there's no top-level Makefile in the
# source tree to drive a build. Override the default Build/Compile (which
# would invoke `make` in PKG_BUILD_DIR and fail with "no Makefile found")
# with a no-op so the build phase succeeds and Package/install runs.
define Build/Compile
endef

define Package/quectel-5g-tools/install
	# Install Lua library
	$(INSTALL_DIR) $(1)/usr/lib/lua/quectel
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/lua/quectel/*.lua $(1)/usr/lib/lua/quectel/

	# Install Prometheus collectors (glob: quectel.lua + quectel-watchdog.lua + any added later)
	$(INSTALL_DIR) $(1)/usr/lib/lua/prometheus-collectors
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/lua/prometheus-collectors/*.lua $(1)/usr/lib/lua/prometheus-collectors/

	# Install binaries
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/5g-info $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/5g-monitor $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/5g-led-bars $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/5g-watchdog $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/at $(1)/usr/bin/quectel-at
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/5g-lock $(1)/usr/bin/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/bin/modem-debug $(1)/usr/bin/

	# Install procd init scripts
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/etc/init.d/5g-led-bars $(1)/etc/init.d/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/etc/init.d/5g-watchdog $(1)/etc/init.d/
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/etc/init.d/5g-cell-lock $(1)/etc/init.d/

	# Tell ModemManager to skip the Quectel USB AT/DIAG/NMEA/AT2 ports
	# (/dev/ttyUSB0..3). The patched /etc/hotplug.d/tty/25-modemmanager-tty
	# (see x3000/prepare.sh in the OpenWrt fork) honours this list and
	# never reports those ports to MM, leaving them free for our own
	# 5g-info / 5g-monitor / 5g-lock / 5g-led-bars helpers.
	$(INSTALL_DIR) $(1)/etc/modemmanager
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/config/mm-ignore-tty $(1)/etc/modemmanager/ignore-tty

	# Install uci-defaults (each runs once on first boot; see file headers).
	# Glob so new files added to etc/uci-defaults/ in the source tree get
	# picked up without having to remember to update the install recipe.
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/etc/uci-defaults/* $(1)/etc/uci-defaults/

	# Install UCI config
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) $(PKG_BUILD_DIR)/config/quectel.uci $(1)/etc/config/quectel
endef

define Package/quectel-5g-tools/conffiles
/etc/config/quectel
endef

# On a live upgrade the init scripts only get `start`, which procd ignores
# for an unchanged running instance: the daemons would keep the old Lua
# loaded until the next reboot. Every holder of the modem lock has to
# speak the same lockfile format (it gained the declared hold in 1.10.3),
# so restart whichever of them is running. Image builds skip this.
define Package/quectel-5g-tools/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
for s in 5g-led-bars 5g-watchdog prometheus-node-exporter-lua; do
	[ -x /etc/init.d/$$s ] && /etc/init.d/$$s running >/dev/null 2>&1 && \
		/etc/init.d/$$s restart
done
exit 0
endef

$(eval $(call BuildPackage,quectel-5g-tools))
