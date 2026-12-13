# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261213~69a25a8f
WIRELESS_REDOX_SOURCE_VERSION:=69a25a8f65a034fbb124c3565fdef9e92bbe1787
WIRELESS_REDOX_SOURCE_REF:=refs/heads/diagnostics/wave7-paired-stop-consolidated-20261213
WIRELESS_REDOX_SOURCE_HASH:=aad83fb242ca860e8973c66451dec5a62147cf4797457970c990feed69726a55
WIRELESS_REDOX_DFS_VENDOR_HASH:=729db47cdfc17b2c10b3d510af99ac77aee4eceaee9dc6ecd591d76dc56dc464
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
