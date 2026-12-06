# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=wireless-redox
PKG_VERSION:=20261206~bef56d6
PKG_RELEASE:=1
PKG_SOURCE_VERSION:=bef56d62a72c4826ab9a411308872d87ad6002db
PKG_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(PKG_SOURCE_VERSION)?
PKG_SOURCE:=$(PKG_NAME)-$(PKG_SOURCE_VERSION).tar.gz
PKG_HASH:=1cb1d7a0ea07a381c75c1907f03b3ea90ff2017378f5a59c5efe81576f85766e
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)-$(PKG_SOURCE_VERSION)
PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_BUILD_PARALLEL:=1
NATIVE_GENL_PATCH:=$(TOPDIR)/target/linux/qualcommbe/patches-6.18/0508-netlink-native-family-dispatch-and-socket-cookie.patch
PKG_FILE_DEPENDS:=$(NATIVE_GENL_PATCH)
PKG_EXTMOD_SUBDIRS:=kernel/probe

include $(INCLUDE_DIR)/package.mk

# This package tests the real native registration and owner lifecycle.
# It is not a physical driver or a replacement for the C kernel ABI.
define KernelPackage/wireless-redox-qualification
  SUBMENU:=Wireless Drivers
  TITLE:=Native Rust wireless registration qualification
  URL:=https://github.com/codeandsolder/wireless-redox
  DEPENDS:=@TARGET_qualcommbe_ipq53xx @KERNEL_RUST \
    @!PACKAGE_kmod-cfg80211 @!PACKAGE_kmod-mac80211
  CONFLICTS:=kmod-cfg80211 kmod-mac80211
  FILES:=$(PKG_BUILD_DIR)/kernel/probe/wireless_production_test.ko
endef

define KernelPackage/wireless-redox-qualification/description
  Isolated management-only native nl80211 qualification module.
  No physical radio is registered. Never load alongside C cfg80211.
  Not selected in the normal Wave 7 image and not autoloaded.
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	cmp "$(NATIVE_GENL_PATCH)" "$(PKG_BUILD_DIR)/kernel/probe/patches/0002-genl-native-dispatch.patch"
endef

define Build/Configure
endef

define Build/Compile
	grep -Fxq 'CONFIG_RUST=y' "$(LINUX_DIR)/.config"
	! grep -Eq '^CONFIG_CFG80211=[ym]' "$(LINUX_DIR)/.config"
	grep -Eq '^[^[:space:]]+[[:space:]]+genl_sender_cookie[[:space:]]+vmlinux[[:space:]]+EXPORT_SYMBOL_GPL' "$(LINUX_DIR)/Module.symvers"
	grep -Eq '^[^[:space:]]+[[:space:]]+netlink_unicast_cookie[[:space:]]+vmlinux[[:space:]]+EXPORT_SYMBOL_GPL' "$(LINUX_DIR)/Module.symvers"
	$(KERNEL_MAKE) M="$(PKG_BUILD_DIR)/kernel/probe" \
		WIRELESS_REDOX_PRODUCTION_TEST=1 modules
endef

$(eval $(call KernelPackage,wireless-redox-qualification))
