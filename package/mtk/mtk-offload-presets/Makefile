# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=mtk-offload-presets
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=GPL-2.0-only
PKG_MAINTAINER:=Dante <dante@seckv.com>

include $(INCLUDE_DIR)/package.mk

define Package/mtk-mt7988-npu-offload
  SECTION:=MTK Properties
  CATEGORY:=MTK Properties
  SUBMENU:=Offload Presets
  TITLE:=MT7988 TOPS/NPU Tunnel Offload (One-Click)
  PKGARCH:=all
  DEPENDS:= \
	@TARGET_mediatek_filogic \
	+kmod-npu \
	+kmod-npu-flow \
	+kmod-npu-flow-autoload
endef

define Package/mtk-mt7988-npu-offload/description
  One-click meta-package to enable MediaTek MT7988 TOPS/NPU hardware tunnel
  offload (GRETAP, VXLAN, L2TPv2, PPTP) over nftables flowtable.
endef

define Package/mtk-mt7988-ipsec-inline
  SECTION:=MTK Properties
  CATEGORY:=MTK Properties
  SUBMENU:=Offload Presets
  TITLE:=MT7988 EIP-197 IPsec Inline Offload (One-Click)
  PKGARCH:=all
  DEPENDS:= \
	@TARGET_mediatek_filogic \
	@!PACKAGE_kmod-crypto-hw-safexcel \
	+kmod-crypto-eip
  CONFLICTS:=kmod-crypto-hw-safexcel
endef

define Package/mtk-mt7988-ipsec-inline/description
  One-click meta-package to enable MediaTek MT7988 EIP-197 IPsec ESP tunnel
  inline hardware offload over nftables flowtable. Mutually exclusive with
  kmod-crypto-hw-safexcel. Does not force-install strongswan.
endef

define Build/Compile
endef

define Package/mtk-mt7988-npu-offload/install
	$(INSTALL_DIR) $(1)/etc
endef

define Package/mtk-mt7988-ipsec-inline/install
	$(INSTALL_DIR) $(1)/etc
endef

$(eval $(call BuildPackage,mtk-mt7988-npu-offload))
$(eval $(call BuildPackage,mtk-mt7988-ipsec-inline))
