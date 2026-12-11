# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261211~8078400f
WIRELESS_REDOX_SOURCE_VERSION:=8078400feeae969295bc37fc37aa4bec77617738
WIRELESS_REDOX_SOURCE_REF:=refs/heads/integration/wave7-monitor-fault-20261211
WIRELESS_REDOX_SOURCE_HASH:=150a0a1a375cc5901f5136986e8d12cf51132b80c0df8a94f5a485ba8256f7b6
WIRELESS_REDOX_DFS_VENDOR_HASH:=59f1d0471674f4c05ee82841a6e90d667bf13d16592302f2f82ac041ff908d0e
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
