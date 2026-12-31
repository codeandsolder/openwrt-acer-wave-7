# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk
include $(TOPDIR)/package/kernel/wireless-redox/source.mk

PKG_NAME:=wireless-dfs-store
PKG_VERSION:=$(WIRELESS_REDOX_VERSION)
PKG_RELEASE:=1
PKG_SOURCE_VERSION:=$(WIRELESS_REDOX_SOURCE_VERSION)
PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION)-vendor.tar.zst
PKG_SOURCE_URL:=@OPENWRT
PKG_SOURCE_PROTO:=cargo-vendor-archive
PKG_VENDOR_FILE:=$(WIRELESS_REDOX_SOURCE_FILE)
PKG_VENDOR_URL:=$(WIRELESS_REDOX_SOURCE_URL)
PKG_VENDOR_HASH:=$(WIRELESS_REDOX_SOURCE_HASH)
PKG_HASH:=$(WIRELESS_REDOX_DFS_VENDOR_HASH)
PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
SCAN_DEPS=../../kernel/wireless-redox/source.mk
PKG_FILE_DEPENDS:=$(TOPDIR)/package/kernel/wireless-redox/source.mk

# This is a single small Rust executable, not a shared runtime consumer.
# Link Rust std into it while retaining the ordinary OpenWrt musl ABI.
RUST_PREFER_DYNAMIC:=0

include $(INCLUDE_DIR)/package.mk
include $(INCLUDE_DIR)/rust-package.mk

define Package/wireless-dfs-store
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Native wireless durable DFS journal service
  URL:=https://github.com/codeandsolder/wireless-redox
  DEPENDS:=@(TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native||TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot||TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot_ap) @USE_RUST_TOOLCHAIN $(RUST_PKG_DEPENDS) +libgcc
endef

define Package/wireless-dfs-store/description
  Privileged journal and clock transport for the native wireless RF authority.
  The live journal is installation state, not an installed package file.
endef

define Build/Compile
	$(call Build/Compile/Cargo,scripts/dfs-store)
endef

define Package/wireless-dfs-store/install
	$(INSTALL_DIR) $(1)/usr/sbin $(1)/etc/init.d $(1)/etc/hotplug.d/misc
	$(INSTALL_BIN) $(PKG_INSTALL_DIR)/bin/wireless-dfs-store $(1)/usr/sbin/
	$(INSTALL_BIN) ./files/wireless-dfs-store.init $(1)/etc/init.d/wireless-dfs-store
	$(INSTALL_DATA) ./files/90-wireless-dfs-store $(1)/etc/hotplug.d/misc/
endef

$(eval $(call BuildPackage,wireless-dfs-store))
