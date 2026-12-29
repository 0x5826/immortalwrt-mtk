include $(TOPDIR)/rules.mk

PKG_NAME:=mtk-csi-daemon
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=Dante <dante@seckv.com>

include $(INCLUDE_DIR)/package.mk

define Package/mtk-csi-daemon
  SECTION:=net
  CATEGORY:=MTK Properties
  SUBMENU:=Applications
  TITLE:=MediaTek Wi-Fi CSI sensing daemon
  DEPENDS:=@(TARGET_mediatek_filogic||TARGET_mediatek_mt7988) +libnl-tiny
endef

define Package/mtk-csi-daemon/description
  Lightweight C daemon that collects MediaTek mt7915/mt798x Wi-Fi CSI
  subcarrier data via nl80211 vendor commands, performs bandwidth-adaptive
  multi-antenna motion classification, and publishes real-time state.
endef

define Package/mtk-csi-daemon/conffiles
/etc/config/mtk_csi
/etc/mtk_csi_baseline.json
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) -O2 -Wall -Wextra \
		-I$(STAGING_DIR)/usr/include/libnl-tiny \
		$(PKG_BUILD_DIR)/mtk_csi_daemon.c \
		$(TARGET_LDFLAGS) -lnl-tiny -lm \
		-o $(PKG_BUILD_DIR)/mtk-csi-daemon
endef

define Package/mtk-csi-daemon/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/mtk-csi-daemon $(1)/usr/sbin/mtk-csi-daemon
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/mtk-csi.init $(1)/etc/init.d/mtk-csi
	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/mtk_csi.config $(1)/etc/config/mtk_csi
endef

$(eval $(call BuildPackage,mtk-csi-daemon))
