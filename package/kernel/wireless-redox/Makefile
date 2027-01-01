# SPDX-License-Identifier: GPL-2.0-only

include $(TOPDIR)/rules.mk
include $(INCLUDE_DIR)/kernel.mk

include $(TOPDIR)/package/kernel/wireless-redox/source.mk

PKG_NAME:=wireless-redox
PKG_VERSION:=$(WIRELESS_REDOX_VERSION)
PKG_RELEASE:=2
PKG_SOURCE_VERSION:=$(WIRELESS_REDOX_SOURCE_VERSION)
PKG_SOURCE_URL:=$(WIRELESS_REDOX_SOURCE_URL)
PKG_SOURCE:=$(WIRELESS_REDOX_SOURCE_FILE)
PKG_HASH:=$(WIRELESS_REDOX_SOURCE_HASH)
PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/$(PKG_NAME)-$(PKG_SOURCE_VERSION)
PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_BUILD_PARALLEL:=1
# Retain the actual Kbuild-generated module identity, not a package-assigned
# constant. The loaded module publishes this note in sysfs.
PKG_KEEP_BUILD_ID:=1
NATIVE_GENL_PATCH:=$(TOPDIR)/target/linux/qualcommbe/patches-6.18/0508-netlink-native-family-dispatch-and-socket-cookie.patch
WAVE7_FIRMWARE_PINS:=$(TOPDIR)/scripts/wave7
SCAN_DEPS=source.mk
PKG_FILE_DEPENDS:=$(TOPDIR)/package/kernel/wireless-redox/source.mk $(NATIVE_GENL_PATCH) $(WAVE7_FIRMWARE_PINS)/firmware.sha256 \
  $(WAVE7_FIRMWARE_PINS)/firmware-6ghz.sha256 $(WAVE7_FIRMWARE_PINS)/diagnostic-firmware.sha256 \
  $(WAVE7_FIRMWARE_PINS)/stage-firmware.sh \
  $(WAVE7_FIRMWARE_PINS)/host/check-native-regdb-kernel.sh $(WAVE7_FIRMWARE_PINS)/host/check-native-coldboot-kernel.sh \
  $(WAVE7_FIRMWARE_PINS)/host/check-native-wireless-kbuild.sh $(CURDIR)/files/wave7-native-ap.sh \
  $(CURDIR)/files/wave7-native-ap $(CURDIR)/files/wave7-native-ap-config.uc \
  $(CURDIR)/files/native-ap-dp-affinity
PKG_CONFIG_DEPENDS:=CONFIG_PACKAGE_kmod-wireless-redox-ath12k CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot \
  CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot-ap CONFIG_PACKAGE_kmod-wireless-redox-qualification \
  CONFIG_WAVE7_COLD_BOOT_LIVE_UMAC_TEST CONFIG_WAVE7_COLD_BOOT_AP_RF_SHA256
NATIVE_WAVE7_AP:=$(filter y m,$(CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot-ap))
NATIVE_COLD_BOOT:=$(filter y m,$(CONFIG_PACKAGE_kmod-wireless-redox-ath12k-coldboot) $(NATIVE_WAVE7_AP))
NATIVE_PHYSICAL:=$(filter y m,$(CONFIG_PACKAGE_kmod-wireless-redox-ath12k) $(NATIVE_COLD_BOOT))
NATIVE_LIVE_UMAC_TEST:=$(and $(NATIVE_COLD_BOOT),$(filter y,$(CONFIG_WAVE7_COLD_BOOT_LIVE_UMAC_TEST)))
NATIVE_COLD_BOOT_FLAGS:=$(if $(NATIVE_COLD_BOOT),WIRELESS_REDOX_COLD_BOOT=1 $(if $(NATIVE_LIVE_UMAC_TEST),WIRELESS_REDOX_LIVE_UMAC_RECOVERY=1 WIRELESS_REDOX_LIVE_UMAC_TEST=1))
PKG_EXTMOD_SUBDIRS:=$(if $(NATIVE_PHYSICAL),kernel/production/ath12k,kernel/probe)
NATIVE_MODULE:=$(if $(NATIVE_COLD_BOOT),wireless_ath12k_coldboot_native,wireless_ath12k_native)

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
  DEPENDS+=@!TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native @!TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot \
    @!TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot_ap
  FILES:=$(PKG_BUILD_DIR)/kernel/probe/wireless_production_test.ko
endef

define KernelPackage/wireless-redox-qualification/description
  Isolated management-only native nl80211 qualification module.
  No physical radio is registered. Never load alongside C cfg80211.
  Not selected in the normal Wave 7 image and not autoloaded.
endef

# Physical Wave7 drivers use the same production startup/frontend and
# providers. The cold-boot diagnostic has an independent package and
# module identity; it cannot satisfy the production profile or guard.
define KernelPackage/wireless-redox-ath12k/Common
  $(call KernelPackage/wireless-redox/Default)
  DEPENDS+=@!TARGET_MULTI_PROFILE +kmod-qrtr-smd +kmod-qrtr-mhi +kmod-crypto-cmac +kmod-qcom-ppe +wireless-regdb +wireless-dfs-store
  KCONFIG:=CONFIG_WIRELESS_REDOX_REGDB_VERIFY=y CONFIG_FILE_LOCKING=y
  CONFLICTS+=kmod-wireless-redox-qualification
endef

define KernelPackage/wireless-redox-ath12k
  $(call KernelPackage/wireless-redox-ath12k/Common)
  TITLE:=Native Rust Wave7 wireless driver
  DEPENDS+=@TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native
  CONFLICTS+=kmod-wireless-redox-ath12k-coldboot kmod-wireless-redox-ath12k-coldboot-ap
  FILES:=$(PKG_BUILD_DIR)/kernel/production/ath12k/wireless_ath12k_native.ko
endef

define KernelPackage/wireless-redox-ath12k/description
  Native wireless platform driver for IPQ5332 and QCN6432.
  The immutable Wave7 boot policy owns the single explicit module load.
endef

define KernelPackage/wireless-redox-ath12k-coldboot
  $(call KernelPackage/wireless-redox-ath12k/Common)
  TITLE:=Native Rust Wave7 cold-boot diagnostic (RAM only)
  DEPENDS+=@TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot
  FILES:=$(PKG_BUILD_DIR)/kernel/production/ath12k/wireless_ath12k_coldboot_native.ko
endef

define KernelPackage/wireless-redox-ath12k-coldboot/description
  Manually admitted cold-boot diagnostic of the native physical startup
  path. This package is for supervised RAM boots and retains resources
  for the lifetime of the kernel.
endef

define KernelPackage/wireless-redox-ath12k-coldboot-ap
  $(call KernelPackage/wireless-redox-ath12k/Common)
  TITLE:=Native Rust Wave7 single-radio AP cold-boot diagnostic (RAM only)
  DEPENDS+=@TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot_ap +wifi-scripts +jsonfilter +ucode-mod-fs
  VERSION:=$(subst -rc,_rc,$(LINUX_VERSION)).$(PKG_VERSION)-r2
  CONFLICTS+=kmod-wireless-redox-ath12k-coldboot
  FILES:=$(PKG_BUILD_DIR)/kernel/production/ath12k/wireless_ath12k_coldboot_native.ko
endef

define KernelPackage/wireless-redox-ath12k-coldboot-ap/description
  Supervised cold-boot diagnostic for one 20 MHz AP on the physical
  radio selected by its qualified Wave7 RF record.
endef

define NativeRadioPolicy/Install
	$(INSTALL_DIR) $(1)/etc/wave7
	printf '%s\n' '$(2) separate' > "$(1)/etc/wave7/native-radio-policy"
	$(WAVE7_FIRMWARE_PINS)/stage-firmware.sh manifest 5g > "$(1)/etc/wave7/native-radio-firmware-5g.sha256"
	$(WAVE7_FIRMWARE_PINS)/stage-firmware.sh manifest 6g > "$(1)/etc/wave7/native-radio-firmware-6g.sha256"
endef

define KernelPackage/wireless-redox-ath12k/install
	$(call NativeRadioPolicy/Install,$(1),wireless_ath12k_native)
endef

define NativeRadioPolicy/InstallColdBoot
	$(call NativeRadioPolicy/Install,$(1),wireless_ath12k_coldboot_native)
	$(INSTALL_DIR) $(1)/etc/sysctl.d
	printf '%s\n' 'kernel.panic=0' > "$(1)/etc/sysctl.d/99-wave7-coldboot.conf"
endef

define KernelPackage/wireless-redox-ath12k-coldboot/install
	$(call NativeRadioPolicy/InstallColdBoot,$(1))
endef

define KernelPackage/wireless-redox-ath12k-coldboot-ap/install
	$(call NativeRadioPolicy/InstallColdBoot,$(1))
	$(INSTALL_DIR) $(1)/lib/functions $(1)/lib/wave7 $(1)/sbin
	$(INSTALL_DATA) ./files/native-ap-dp-affinity $(1)/etc/wave7/
	$(INSTALL_DATA) ./files/wave7-native-ap.sh $(1)/lib/functions/
	$(INSTALL_DATA) ./files/wave7-native-ap-config.uc $(1)/lib/wave7/
	$(INSTALL_BIN) ./files/wave7-native-ap $(1)/sbin/
	"$(WAVE7_FIRMWARE_PINS)/stage-firmware.sh" ap-manifest "$(TOPDIR)/.config" > "$(1)/etc/wave7/native-radio-firmware-ap.sha256"
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	cmp "$(NATIVE_GENL_PATCH)" "$(PKG_BUILD_DIR)/kernel/probe/patches/0002-genl-native-dispatch.patch"
endef

define Build/Configure
endef

define Build/Compile
	grep -Fxq 'CONFIG_RUST=y' "$(LINUX_DIR)/.config"
	! grep -Eq '^CONFIG_(CFG80211|MAC80211)=[ym]' "$(LINUX_DIR)/.config"
	grep -Eq '^[^[:space:]]+[[:space:]]+genl_sender_cookie[[:space:]]+vmlinux[[:space:]]+EXPORT_SYMBOL_GPL' "$(LINUX_DIR)/Module.symvers"
	grep -Eq '^[^[:space:]]+[[:space:]]+netlink_unicast_cookie[[:space:]]+vmlinux[[:space:]]+EXPORT_SYMBOL_GPL' "$(LINUX_DIR)/Module.symvers"
	$(if $(NATIVE_PHYSICAL),\
		$(call Build/Compile/Native),$(call Build/Compile/Diagnostic))
endef

define Build/Compile/Native
	if [ -z "$(NATIVE_COLD_BOOT)" ] && \
		! grep -Eq '^[[:space:]]*name:[[:space:]]*"wireless_ath12k_native"' "$(PKG_BUILD_DIR)/kernel/production/ath12k/module.rs"; then \
		echo 'The selected wireless-redox source has no production Wave7 module entry.' >&2; \
		exit 1; \
	fi
	$(foreach feature,CRYPTO_AEAD CRYPTO_HASH CRYPTO_MANAGER CRYPTO_AES CRYPTO_CTR CRYPTO_CCM CRYPTO_GCM CRYPTO_GHASH CRYPTO_LIB_AES CRYPTO_LIB_ARC4 CRYPTO_LIB_GF128MUL CRC32,grep -Fxq "CONFIG_$(feature)=y" "$(LINUX_DIR)/.config" &&) true
	grep -Exq 'CONFIG_CRYPTO_CMAC=[ym]' "$(LINUX_DIR)/.config"
	$(TOPDIR)/scripts/wave7/host/check-native-regdb-kernel.sh "$(LINUX_DIR)"
	$(if $(NATIVE_COLD_BOOT),$(TOPDIR)/scripts/wave7/host/check-native-coldboot-kernel.sh "$(LINUX_DIR)/.config",true)
	test "$(words $(NATIVE_PHYSICAL))" = 1
	test -z "$(filter y m,$(CONFIG_PACKAGE_kmod-wireless-redox-qualification))"
	test -f "$(PKG_BUILD_DIR)/kernel/production/ath12k/Kbuild" && test -f "$(PKG_BUILD_DIR)/kernel/production/ath12k/module.rs"
	grep -Fxq 'CONFIG_FRAME_WARN=2048' "$(LINUX_DIR)/.config"
	grep -Fxq 'CONFIG_WERROR=y' "$(LINUX_DIR)/.config"
	$(if $(NATIVE_WAVE7_AP),test -z "$(NATIVE_LIVE_UMAC_TEST)",true)
	+set -e; \
	$(if $(NATIVE_WAVE7_AP),wave7_rf=$$$$("$(WAVE7_FIRMWARE_PINS)/stage-firmware.sh" selected-ap-rf-sha256 "$(TOPDIR)/.config");) \
	$(KERNEL_MAKE) $(PKG_JOBS) M="$(PKG_BUILD_DIR)/kernel/production/ath12k" $(NATIVE_COLD_BOOT_FLAGS) \
		$(if $(NATIVE_WAVE7_AP),WIRELESS_REDOX_WAVE7_AP=1 WIRELESS_REDOX_WAVE7_RF_SHA256="$$$$wave7_rf") modules; \
	$(WAVE7_FIRMWARE_PINS)/host/check-native-wireless-kbuild.sh "$(PKG_BUILD_DIR)/kernel/production/ath12k" \
		"$(NATIVE_MODULE)" $(if $(NATIVE_COLD_BOOT),1,0) $(if $(NATIVE_LIVE_UMAC_TEST),1,0) \
		$(if $(NATIVE_WAVE7_AP),"$$$$wave7_rf")
	$(PKG_BUILD_DIR)/kernel/probe/check-stack.sh 2048 \
		$(foreach object,module wireless_ieee80211 wireless_mac80211 wireless_cfg80211 wireless_ath12k,"$(PKG_BUILD_DIR)/kernel/production/ath12k/$(object).o") \
		"$(PKG_BUILD_DIR)/kernel/production/ath12k/$(NATIVE_MODULE).ko"
endef

define Build/Compile/Diagnostic
	+$(KERNEL_MAKE) $(PKG_JOBS) M="$(PKG_BUILD_DIR)/kernel/probe" \
		WIRELESS_REDOX_PRODUCTION_TEST=1 modules
endef

$(eval $(call KernelPackage,wireless-redox-qualification))
$(eval $(call KernelPackage,wireless-redox-ath12k))
$(eval $(call KernelPackage,wireless-redox-ath12k-coldboot))
$(eval $(call KernelPackage,wireless-redox-ath12k-coldboot-ap))
