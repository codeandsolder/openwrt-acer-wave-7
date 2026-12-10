# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261210~b422395b
WIRELESS_REDOX_SOURCE_VERSION:=b422395bd852a0e9b4f8d5a0b23038598c2d281f
WIRELESS_REDOX_SOURCE_HASH:=c9c13c4c31b4fc5135bbcc54a7930b590be68a8273f51b6ca348e71d427b908d
WIRELESS_REDOX_DFS_VENDOR_HASH:=cdd7542f13678173a04bb73581ffc5a798980e507741da57f0f3b2e61a912224
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
