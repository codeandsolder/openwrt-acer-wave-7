#!/bin/sh
set -eu

repo=$(CDPATH="" cd -- "$(dirname -- "$0")/../.." && pwd)
vendor_manifest="$repo/scripts/wave7/firmware.sha256"
six_manifest="$repo/scripts/wave7/firmware-6ghz.sha256"
diagnostic_manifest="$repo/scripts/wave7/diagnostic-firmware.sha256"
diagnostic_source="$repo/scripts/wave7/diagnostic-firmware"

fail() { echo "Wave 7 firmware: $*" >&2; exit 1; }

selected_band() {
    config=$1
    [ -r "$config" ] || fail "missing resolved configuration: $config"
    awk '
        /^CONFIG_TARGET_qualcommbe_ipq53xx_DEVICE_acer_wave7_native(_coldboot)?=y$/ {native++}
        /^CONFIG_WAVE7_NATIVE_RF_5GHZ=y$/ {five++}
        /^CONFIG_WAVE7_NATIVE_RF_6GHZ=y$/ {six++}
        END {
            if (native==0 && five==0 && six==0) print "5g"
            else if (native==1 && five==1 && six==0) print "5g"
            else if (native==1 && six==1 && five==0) print "6g"
            else exit 1
        }' "$config" || fail 'invalid RF selection'
}

vendor_pins() {
    case "$1" in
        5g) cat "$vendor_manifest" ;;
        6g)
            # Replace only the board-specific external RF pair.
            awk 'NR==FNR {override[$2]=$1; next}
                 $2 in override {$1=override[$2]; delete override[$2]}
                 {printf "%s  %s\n",$1,$2}
                 END {for (path in override) exit 1}' "$six_manifest" "$vendor_manifest"
            ;;
        *) fail "invalid RF path $1" ;;
    esac
}

# Require the complete regular-file inventory and exact pinned bytes.
# Symlinks and special files cannot substitute for firmware.
verify_tree() (
    dir=$1
    pins=$2
    [ -d "$dir" ] && [ ! -L "$dir" ] || fail "missing or nonregular firmware directory $dir"
    nonregular=$(find "$dir" ! -type d ! -type f -print -quit) ||
        fail "cannot inspect firmware directory $dir"
    [ -z "$nonregular" ] || fail "nonregular firmware entry in $dir"
    expected=$(printf '%s\n' "$pins" | awk '{print $2}' | LC_ALL=C sort)
    actual=$(cd "$dir" && find . -type f -printf '%P\n') ||
        fail "cannot enumerate firmware files in $dir"
    actual=$(printf '%s\n' "$actual" | LC_ALL=C sort)
    [ "$actual" = "$expected" ] || fail "firmware file set mismatch in $dir"
    (cd "$dir" && printf '%s\n' "$pins" | sha256sum --check --status -) ||
        fail "firmware checksum mismatch in $dir"
)

mode=stage
[ "$#" -eq 0 ] || mode=$1
case "$mode" in
    selected-band)
        [ "$#" -eq 2 ] || exit 2
        selected_band "$2"
        ;;
    manifest)
        [ "$#" -eq 2 ] || exit 2
        vendor_pins "$2"
        cat "$diagnostic_manifest"
        ;;
    stage)
        [ "$#" -le 3 ] || exit 2
        source="${2:-$HOME/firmware/wave7/vendor-radio/wbe1.4-01734/ath12k}"
        band=5g
        [ ! -e "$repo/.config" ] || band=$(selected_band "$repo/.config")
        verify_tree "$source" "$(vendor_pins 5g)"
        verify_tree "$diagnostic_source" "$(cat "$diagnostic_manifest")"
        if [ "$band" = 6g ]; then
            [ "$#" -eq 3 ] || fail '6g requires the pinned external board/calibration donor directory'
            donor=$3
            # The donor contains the same relative paths as the override
            # manifest, not an arbitrary unverified replacement firmware tree.
            verify_tree "$donor" "$(cat "$six_manifest")"
        else
            [ "$#" -le 2 ] || fail '5g must not take a 6g donor'
        fi
        overlay="$repo/files/lib/firmware/ath12k"
        mkdir -p "$overlay"
        rsync -a --delete "$source/" "$overlay/"
        if [ "$band" = 6g ]; then rsync -a "$donor/" "$overlay/"; fi
        rsync -a "$diagnostic_source/" "$overlay/"
        pins=$(vendor_pins "$band"; cat "$diagnostic_manifest")
        verify_tree "$overlay" "$pins"
        printf 'Staged %s verified Wave 7 firmware files (%s)\n' "$(printf '%s\n' "$pins" | wc -l)" "$band"
        ;;
    verify-root)
        [ "$#" -eq 3 ] || exit 2
        pins=$(vendor_pins "$3"; cat "$diagnostic_manifest")
        verify_tree "$2/lib/firmware/ath12k" "$pins"
        ;;
    *)
        echo "Usage: $0 stage [SOURCE_DIR [6G_DONOR_DIR]] | selected-band CONFIG | manifest 5g|6g | verify-root ROOTFS 5g|6g" >&2
        exit 2
        ;;
esac
