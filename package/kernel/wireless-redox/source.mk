# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261213~ab560a4a
WIRELESS_REDOX_SOURCE_VERSION:=ab560a4ad22a787859d5a20b88e2b6a94f588f98
WIRELESS_REDOX_SOURCE_REF:=refs/heads/diagnostics/wave7-paired-stop-consolidated-20261213
WIRELESS_REDOX_SOURCE_HASH:=ae2e1696631a8b2091a0b65e6c6bf341b732d83c162bdbeb29d93aa219c4cea0
WIRELESS_REDOX_DFS_VENDOR_HASH:=a350c0c0f73bcebe86f2c8f711900d3702b5d95a4c029319818a38b1eb0891f0
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
