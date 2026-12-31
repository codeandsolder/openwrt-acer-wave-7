#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Common inline Wave7 FIT verification, for the distinct NAND and RAM DTBs.
wave7_verify_fit() {
    local mode=$1 fit=$2 kernel=$3 dtb=$4 out=$5 repo=$6
    [[ "$mode" == nand || "$mode" == ram || "$mode" == coldboot ]] || fail 'unknown boot mode'
    local bytes total padding key configuration knode dnode
    bytes=$(stat -c %s "$fit")
    total=$(od -An -tx1 -j4 -N4 "$fit" | tr -d '[:space:]')
    [[ "$total" =~ ^[0-9a-f]{8}$ ]] || fail 'FIT header'
    total=$((16#$total))
    (( total >= 40 )) || fail 'FIT header'
    if [[ "$mode" != nand ]]; then
        (( bytes == (total+65535)/65536*65536 )) ||
            fail 'RAM FIT alignment'
        padding=$((bytes-total))
        if (( padding > 0 )); then
            tail -c "$padding" "$fit" | cmp -n "$padding" - /dev/zero ||
                fail 'RAM FIT nonzero padding'
        fi
    else
        (( bytes == total )) || fail 'NAND FIT length'
    fi
    fit_string() { fdtget -t s "$fit" "$1" "$2"; }
    fit_bytes() {
        # fdtget prints one or two hex digits per byte. Normalize to two;
        # -t r is not portable across dtc releases and appends a newline.
        fdtget -t bx "$fit" "$1" "$2" |
            awk '{for(i=1;i<=NF;i++) printf "%s%s",(length($i)==1 ? "0":""),$i}'
    }
    [[ $(fdtget -l "$fit" /images) == $'kernel-1\nfdt-1' &&
       $(fdtget -l "$fit" /configurations) == config@mi04.1-c2 &&
       $(fit_string /configurations default) == config@mi04.1-c2 ]] ||
        fail 'expected FIT kernel and DTB only'
    configuration=/configurations/config@mi04.1-c2
    [[ $(fit_string "$configuration" kernel) == kernel-1 &&
       $(fit_string "$configuration" fdt) == fdt-1 ]] || fail 'FIT boot references'
    # No other payload reference, including an external ramdisk or loadables.
    for key in ramdisk loadables; do
        if fdtget -p "$fit" "$configuration" | rg -Fxq "$key"; then
            fail "unexpected FIT $key"
        fi
    done
    knode=/images/kernel-1
    dnode=/images/fdt-1
    [[ $(fit_string "$knode" type) == kernel &&
       $(fit_string "$knode" os) == linux &&
       $(fit_string "$knode" arch) == arm64 &&
       $(fit_string "$knode" compression) == lzma &&
       $(fdtget -t x "$fit" "$knode" load) == 41000000 &&
       $(fdtget -t x "$fit" "$knode" entry) == 41000000 &&
       $(fit_string "$dnode" type) == flat_dt &&
       $(fit_string "$dnode" arch) == arm64 &&
       $(fit_string "$dnode" compression) == none ]] ||
        fail 'FIT boot format'
    fit_bytes "$knode" data | xxd -r -p > "$out/kernel.lzma"
    fit_bytes "$dnode" data | xxd -r -p > "$out/board.dtb"
    check_hashes() {
        local node=$1 payload=$2 crc sha expected_crc expected_sha
        [[ $(fit_string "$node/hash-1" algo) == crc32 &&
           $(fit_string "$node/hash-2" algo) == sha1 ]] || fail 'FIT hash algorithms'
        crc=$(cksum -a crc32b --untagged "$payload")
        crc=${crc%% *}
        expected_crc=$(fit_bytes "$node/hash-1" value)
        [[ $(printf '%08x' "$crc") == "$expected_crc" ]] || fail "FIT CRC32: $node"
        sha=$(sha1sum "$payload")
        expected_sha=$(fit_bytes "$node/hash-2" value)
        [[ ${sha%% *} == "$expected_sha" ]] || fail "FIT SHA1: $node"
    }
    check_hashes "$knode" "$out/kernel.lzma"
    check_hashes "$dnode" "$out/board.dtb"
    xz --format=lzma --decompress --stdout "$out/kernel.lzma" |
        cmp - "$kernel" || fail 'FIT kernel differs from selected OpenWrt build'
    cmp "$out/board.dtb" "$dtb" || fail 'FIT DTB differs from selected OpenWrt build'
    "$repo/scripts/wave7/verify-boot-mode-dtb.sh" "$mode" "$out/board.dtb" "$(command -v dtc)"
}
