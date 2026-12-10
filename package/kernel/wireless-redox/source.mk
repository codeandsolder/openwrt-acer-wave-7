# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261211~d51cc1e6
WIRELESS_REDOX_SOURCE_VERSION:=d51cc1e632dbdbd959db7b70e1e461ca3a94d11b
WIRELESS_REDOX_SOURCE_REF:=refs/heads/integration/wave7-coldboot-next-20261210
WIRELESS_REDOX_SOURCE_HASH:=fda8ba1b06f421c59541b7c6c6e9369d3f9ff05eb10d204638a3ec9bb8e75a74
WIRELESS_REDOX_DFS_VENDOR_HASH:=993634e6e3539a771cdb0fa1dff554adaefea52a52b55dd4f73188c2aa8adbf5
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
