define Build/fit-inline-rootfs
	rm -f $@.dtb $@.kernel
	cp $@ $@.kernel
	cp $(word 2,$(1)) $@.dtb
	cp $@.kernel $@
	$(call Build/fit-its,$(word 1,$(1)) $@.dtb with-rootfs)
	$(call Build/fit-image,$(word 1,$(1)) $@.dtb with-rootfs)
	kernel_size="$$(stat -c%s $@.kernel)"; \
	rootfs_offset="$$(grep -oba hsqs $@ | \
		awk -F: -v limit="$$kernel_size" '$$1 >= limit {print $$1; exit}')"; \
	[ -n "$$rootfs_offset" ] || { echo "Failed to locate SquashFS in $@"; exit 1; }; \
	pad="$$(( (4096 - ($$rootfs_offset % 4096)) % 4096 ))"; \
	cp $(word 2,$(1)) $@.dtb; \
	dd if=/dev/zero bs=1 count="$$pad" >> $@.dtb 2>/dev/null; \
	cp $@.kernel $@; \
	$(call Build/fit-its,$(word 1,$(1)) $@.dtb with-rootfs)
	$(call Build/fit-image,$(word 1,$(1)) $@.dtb with-rootfs)
	kernel_size="$$(stat -c%s $@.kernel)"; \
	rootfs_offset="$$(grep -oba hsqs $@ | \
		awk -F: -v limit="$$kernel_size" '$$1 >= limit {print $$1; exit}')"; \
	[ "$$(( $$rootfs_offset % 4096 ))" -eq 0 ] || { echo "SquashFS is misaligned in $@"; exit 1; }; \
	rm -f $@.dtb $@.kernel
endef

define Build/verify-wave7-firmware
	test "$$($(TOPDIR)/scripts/wave7/stage-firmware.sh selected-band $(TOPDIR)/.config)" = "$(1)"
	$(TOPDIR)/scripts/wave7/stage-firmware.sh verify-root "$(TARGET_DIR)" $(1)
endef

define Build/verify-wave7-bootargs
	$(TOPDIR)/scripts/wave7/verify-service-root.sh "$(TARGET_DIR)"
	$(TOPDIR)/scripts/wave7/verify-boot-mode-dtb.sh $(word 1,$(1)) \
		$(KDIR)/image-$(word 2,$(1))$(if $(filter ram,$(word 1,$(1))),-initramfs).dtb \
		$(LINUX_DIR)/scripts/dtc/dtc
endef

define Device/acer_wave7-common
	DEVICE_VENDOR := Acer
	DEVICE_MODEL := Wave 7
	# Compile separate DTS variants: persistent NAND root and RAM-only boot.
	DEVICE_DTS := ipq5332-acer-wave7 ipq5332-acer-wave7-initramfs
	DEVICE_DTS_CONFIG := config@mi04.1-c2
	SOC := ipq5332
	# Image profile is not the physical board/upgrade ABI.
	BOARD_NAME := acer_wave7
	SUPPORTED_DEVICES := acer,wave7
	DEVICE_PACKAGES := kmod-dsa-rtl8365mb ethtool phytool
	KERNEL := verify-wave7-firmware 5g | kernel-bin | lzma | \
		verify-wave7-bootargs nand ipq5332-acer-wave7 | fit lzma $$(KDIR)/image-ipq5332-acer-wave7.dtb
	KERNEL_INITRAMFS := verify-wave7-firmware 5g | kernel-bin | lzma | \
		verify-wave7-bootargs ram ipq5332-acer-wave7 | fit lzma $$(KDIR)/image-ipq5332-acer-wave7-initramfs.dtb with-initrd | pad-to 64k
	KERNEL_INITRAMFS_SUFFIX := .itb
endef
define Device/acer_wave7
	$(call Device/acer_wave7-common)
	DEVICE_PACKAGES += kmod-ath12k
endef
TARGET_DEVICES += acer_wave7

define Build/verify-wave7-native-radio
	$(TOPDIR)/scripts/wave7/verify-native-radio-image.sh "$(TARGET_DIR)"
endef

WAVE7_NATIVE_RF := $(if $(filter y,$(CONFIG_WAVE7_NATIVE_RF_6GHZ)),6g,5g)
WAVE7_NATIVE_DTS := ipq5332-acer-wave7-native-$(WAVE7_NATIVE_RF)

define Device/acer_wave7_native
	$(call Device/acer_wave7-common)
	DEVICE_DTS := $(WAVE7_NATIVE_DTS) $(WAVE7_NATIVE_DTS)-initramfs
	DEVICE_VARIANT := Native Rust wireless
	DEFAULT := n
	DEVICE_PACKAGES += kmod-wireless-redox-ath12k iw wifi-scripts wireless-regdb \
		kmod-qrtr-smd kmod-qrtr-mhi
	KERNEL := verify-wave7-native-radio | verify-wave7-firmware $(WAVE7_NATIVE_RF) | kernel-bin | lzma | \
		verify-wave7-bootargs nand $(WAVE7_NATIVE_DTS) | fit lzma $$(KDIR)/image-$(WAVE7_NATIVE_DTS).dtb
	KERNEL_INITRAMFS := verify-wave7-native-radio | verify-wave7-firmware $(WAVE7_NATIVE_RF) | kernel-bin | lzma | \
		verify-wave7-bootargs ram $(WAVE7_NATIVE_DTS) | fit lzma $$(KDIR)/image-$(WAVE7_NATIVE_DTS)-initramfs.dtb with-initrd | pad-to 64k
endef
TARGET_DEVICES += acer_wave7_native


define Device/acer_wave7_native_coldboot-common
	$(call Device/acer_wave7-common)
	DEVICE_DTS := $(WAVE7_NATIVE_DTS)-coldboot-initramfs
	DEFAULT := n
	SUPPORTED_DEVICES :=
	IMAGES :=
	KERNEL :=
	KERNEL_INSTALL :=
	DEVICE_PACKAGES += iw wifi-scripts wireless-regdb kmod-qrtr-smd kmod-qrtr-mhi
endef

define Device/acer_wave7_native_coldboot
	$(call Device/acer_wave7_native_coldboot-common)
	DEVICE_VARIANT := Native Rust cold-boot diagnostic (RAM only)
	DEVICE_PACKAGES += kmod-wireless-redox-ath12k-coldboot
	KERNEL_INITRAMFS := verify-wave7-coldboot-radio | verify-wave7-firmware $(WAVE7_NATIVE_RF) | kernel-bin | lzma | \
		verify-wave7-coldboot-dtb $(WAVE7_NATIVE_DTS)-coldboot-initramfs | fit lzma $$(KDIR)/image-$(WAVE7_NATIVE_DTS)-coldboot-initramfs.dtb with-initrd | pad-to 64k
endef
TARGET_DEVICES += acer_wave7_native_coldboot

define Device/acer_wave7_native_coldboot_ap
	$(call Device/acer_wave7_native_coldboot-common)
	DEVICE_VARIANT := Native Rust cold-boot single-radio AP diagnostic (RAM only)
	DEVICE_PACKAGES += kmod-wireless-redox-ath12k-coldboot-ap
	KERNEL_INITRAMFS := verify-wave7-coldboot-radio wave7-ap | kernel-bin | lzma | \
		verify-wave7-coldboot-dtb $(WAVE7_NATIVE_DTS)-coldboot-initramfs | fit lzma $$(KDIR)/image-$(WAVE7_NATIVE_DTS)-coldboot-initramfs.dtb with-initrd | pad-to 64k
endef
TARGET_DEVICES += acer_wave7_native_coldboot_ap

define Build/verify-wave7-coldboot-radio
	$(TOPDIR)/scripts/wave7/verify-native-coldboot-image.sh "$(TOPDIR)/.config" "$(LINUX_DIR)/.config" "$(TARGET_DIR)" $(1)
endef

define Build/verify-wave7-coldboot-dtb
	$(TOPDIR)/scripts/wave7/verify-service-root.sh "$(TARGET_DIR)"
	$(TOPDIR)/scripts/wave7/verify-boot-mode-dtb.sh coldboot \
		$(KDIR)/image-$(1).dtb $(LINUX_DIR)/scripts/dtc/dtc
endef
