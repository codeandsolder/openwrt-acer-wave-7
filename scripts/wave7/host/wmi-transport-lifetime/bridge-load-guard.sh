#!/bin/sh
# Runs on the AP through one SSH channel. Rules and identity are pinned by
# the host, stdin remains reserved for the release handshake.
set -eu
test "$#" = 2
boot=$1 table=$2
case "$table" in wave7_bridge_????????????) ;; *) exit 2 ;; esac
case "$table" in *[!a-z0-9_]*) exit 2 ;; esac
test "$(cat /proc/sys/kernel/random/boot_id)" = "$boot"
if nft list table bridge "$table" >/dev/null 2>&1; then exit 1; fi
printf '%s\n' "$rules" | nft -c -f -
# Install only our fresh table. nft applies the transaction atomically.
owned=0
cleanup_table(){
    if [ "$owned" = 1 ]; then
        nft delete table bridge "$table"
        owned=0
    fi
}
trap cleanup_table EXIT
trap 'exit 1' HUP INT TERM
printf '%s\n' "$rules" | nft -f -
owned=1
echo BRIDGE_TABLE_READY
request=''
read -r -t 900 request || exit 1
test "$request" = release
cleanup_table
trap - EXIT
echo BRIDGE_TABLE_REMOVED
