# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

PKG_NAME:=wireless-redox
PKG_VERSION:=20261207~a6df971
PKG_RELEASE:=1
PKG_SOURCE_VERSION:=a6df971965e3eafb14bf5844dedac7af622bfcf7
PKG_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(PKG_SOURCE_VERSION)?
PKG_SOURCE:=$(PKG_NAME)-$(PKG_SOURCE_VERSION).tar.gz
PKG_HASH:=8ab89451221de846c20ea1503f9bc39d58375108c5a50afaaff29ae455398942
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)-$(PKG_SOURCE_VERSION)
PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_BUILD_PARALLEL:=1
# Retain the actual Kbuild-generated module identity, not a package-assigned
# constant. The loaded module publishes this note in sysfs.
PKG_KEEP_BUILD_ID:=1
NATIVE_GENL_PATCH:=$(TOPDIR)/target/linux/qualcommbe/patches-6.18/0508-netlink-native-family-dispatch-and-socket-cookie.patch
PKG_FILE_DEPENDS:=$(NATIVE_GENL_PATCH)
PKG_EXTMOD_SUBDIRS:=kernel/probe

include $(INCLUDE_DIR)/package.mk

# Userspace feature selection is not a claim about a physical wiphy.
# Compile hostapd/supplicant with the full PHY vocabulary; actual runtime
# capabilities remain qualified by native nl80211. Keep these shared
# selections independent of the legacy C mac80211 package.
define KernelPackage/wireless-redox/Default
  SUBMENU:=Wireless Drivers
  URL:=https://github.com/codeandsolder/wireless-redox
  DEPENDS:=@TARGET_qualcommbe_ipq53xx @KERNEL_RUST \
    @!PACKAGE_kmod-cfg80211 @!PACKAGE_kmod-mac80211 \
    +@DRIVER_11AC_SUPPORT +@DRIVER_11AX_SUPPORT +@DRIVER_11BE_SUPPORT
  CONFLICTS:=kmod-cfg80211 kmod-mac80211
endef

# This package tests the real native registration and owner lifecycle.
# It is not a physical driver or a replacement for the C kernel ABI.
define KernelPackage/wireless-redox-qualification
  $(call KernelPackage/wireless-redox/Default)
  TITLE:=Native Rust wireless registration qualification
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
