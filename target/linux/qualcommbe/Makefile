include $(TOPDIR)/rules.mk

ARCH:=aarch64
BOARD:=qualcommbe
BOARDNAME:=Qualcomm Atheros 802.11be WiSoC-s
FEATURES:=squashfs ramdisk fpu nand rtc emmc
KERNELNAME:=Image
CPU_TYPE:=cortex-a53
SUBTARGETS:=ipq53xx ipq95xx

KERNEL_PATCHVER:=6.18

include $(INCLUDE_DIR)/target.mk
ifneq ($(filter y,$(CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot) $(CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native_coldboot_ap)),)
  LINUX_KCONFIG_LIST += $(CURDIR)/ipq53xx/config-coldboot
  KERNEL_CONFIG_DEPENDS += $(CURDIR)/ipq53xx/config-coldboot
endif
DEFAULT_PACKAGES += \
	kmod-usb3 kmod-usb-dwc3 kmod-usb-dwc3-qcom \
	kmod-leds-gpio kmod-gpio-button-hotplug \
	kmod-qcom-ppe \
	wpad-basic-mbedtls uboot-envtools \
	e2fsprogs kmod-fs-ext4 losetup

$(eval $(call BuildTarget))
