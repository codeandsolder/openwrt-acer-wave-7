#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# A native driver needs built-in signature primitives before its first
# family registration. Module verification must not pull in cfg80211.
set -eu
[ "$#" -eq 1 ] || { echo "usage: $0 KERNEL_DIR" >&2; exit 2; }
kernel=$1
for feature in WIRELESS_REDOX_REGDB_VERIFY SYSTEM_DATA_VERIFICATION \
    SYSTEM_TRUSTED_KEYRING KEYS ASYMMETRIC_KEY_TYPE ASYMMETRIC_PUBLIC_KEY_SUBTYPE \
    X509_CERTIFICATE_PARSER PKCS7_MESSAGE_PARSER ASN1 OID_REGISTRY CRYPTO_RSA CRYPTO_SHA256; do
    grep -Fxq "CONFIG_$feature=y" "$kernel/.config" ||
        { echo "missing built-in native regdb provider: $feature" >&2; exit 1; }
done
if grep -Eq '^CONFIG_(CFG80211|MAC80211)=[ym]$' "$kernel/.config"; then
    echo 'legacy wireless kernel family selected' >&2
    exit 1
else
    [ "$?" -eq 1 ]
fi
grep -Eq '^[^[:space:]]+[[:space:]]+verify_pkcs7_signature[[:space:]]+vmlinux[[:space:]]+EXPORT_SYMBOL_GPL([[:space:]]|$)' "$kernel/Module.symvers" ||
    { echo 'missing built-in kernel PKCS#7 verification export' >&2; exit 1; }
