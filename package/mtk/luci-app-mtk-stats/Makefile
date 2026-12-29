include $(TOPDIR)/rules.mk

LUCI_TITLE:=LuCI support for MediaTek Filogic hardware offload stats
LUCI_DEPENDS:=+luci-base +rpcd-mod-ucode +ucode-mod-fs +ucode-mod-uci
LUCI_PKGARCH:=all

PKG_VERSION:=1.0.0
PKG_RELEASE:=6
PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=Dante <dante@seckv.com>

define Package/luci-app-mtk-stats/conffiles
/etc/config/mtk_stats
endef

define Package/luci-app-mtk-stats/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/mtk-stats enable >/dev/null 2>&1
	/etc/init.d/mtk-stats start >/dev/null 2>&1
	/etc/init.d/rpcd restart >/dev/null 2>&1
}
exit 0
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
