# SPDX-License-Identifier: GPL-2.0-only
# One source revision for the native driver and its privileged DFS daemon.
# Exact native cold-boot integration checkpoint; not a production pin.
WIRELESS_REDOX_VERSION:=20261210~a7ec8b6f
WIRELESS_REDOX_SOURCE_VERSION:=a7ec8b6f61dbee0da8c16b689d65226b1e496a07
WIRELESS_REDOX_SOURCE_REF:=refs/heads/integration/wave7-coldboot-direct-20261210
WIRELESS_REDOX_SOURCE_HASH:=4d0324a79de6474a7d089b8fc94595e6b455cbd3980069457d6564632575d44d
WIRELESS_REDOX_DFS_VENDOR_HASH:=d6aa151c513471b0c1d00488951c961330537393fa7fbf546ec726579c61816e
WIRELESS_REDOX_SOURCE_URL:=https://codeload.github.com/codeandsolder/wireless-redox/tar.gz/$(WIRELESS_REDOX_SOURCE_VERSION)?
WIRELESS_REDOX_SOURCE_FILE:=wireless-redox-$(WIRELESS_REDOX_SOURCE_VERSION).tar.gz
