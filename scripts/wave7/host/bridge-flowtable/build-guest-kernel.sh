#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build the isolated x86 guest from the patched, clean Linux 6.18 source.
# Use the configured managed sccache for both kernel and host C compilation.
set -Eeuo pipefail
[[ $# -ge 4 && $# -le 5 ]] || { echo 'usage: build-guest-kernel.sh SOURCE INVENTORY NEW_OUTPUT gcc|llvm [JOBS]' >&2; exit 2; }
src=$(realpath -e "$1")
manifest=$(realpath -e "$2")
out=$(realpath -m "$3")
compiler=$4
jobs=${5:-4}
[[ $jobs =~ ^[1-9][0-9]*$ && ! -e $out && ! -L $out ]]
[[ "$out/" != "$src/"* && "$src/" != "$out/"* ]]
[[ -f $src/Makefile && ! -e $src/.config && ! -e $src/include/config/auto.conf ]]
case "$compiler" in
    gcc) args=('CC=sccache gcc' 'HOSTCC=sccache gcc') ;;
    llvm) args=(LLVM=1 'CC=sccache clang' 'HOSTCC=sccache clang') ;;
    *) exit 2 ;;
esac
command -v sccache >/dev/null
uv run --offline --no-project python -B "$(dirname "$(realpath "$0")")/check-source-inventory.py" verify "$src" "$manifest"
mkdir "$out"
sha256sum "$manifest" > "$out/source-inventory.sha256"
build(){ make -C "$src" O="$out" ARCH=x86_64 "${args[@]}" "$@"; }
build tinyconfig 2>&1 | tee "$out/config.log"
c="$out/.config"
required=(64BIT SMP ACPI FILE_LOCKING PRINTK MAGIC_SYSRQ TTY SERIAL_8250 SERIAL_8250_CONSOLE BLK_DEV_INITRD RD_GZIP
    BINFMT_ELF BINFMT_SCRIPT DEVTMPFS PROC_FS SYSFS SHMEM TMPFS MULTIUSER
    POSIX_TIMERS FUTEX EPOLL SIGNALFD TIMERFD EVENTFD NAMESPACES NET_NS
    NET UNIX PACKET INET IPV6 NETDEVICES VETH BRIDGE VLAN_8021Q BRIDGE_VLAN_FILTERING
    NET_SCHED NET_SCH_INGRESS NET_CLS_ACT NET_CLS_MATCHALL NET_ACT_VLAN
    NETFILTER NETFILTER_ADVANCED NETFILTER_INGRESS NF_CONNTRACK NF_CONNTRACK_PROCFS
    NF_CONNTRACK_ZONES NF_TABLES NF_TABLES_INET NF_TABLES_BRIDGE NF_TABLES_IPV4
    NF_TABLES_IPV6 NF_TABLES_NETDEV NF_FLOW_TABLE NF_FLOW_TABLE_INET NFT_FLOW_OFFLOAD
    NF_CONNTRACK_BRIDGE NFT_CT NF_FLOW_TABLE_PROCFS WERROR)
for opt in "${required[@]}" KVM_GUEST PARAVIRT HYPERVISOR_GUEST; do
    "$src/scripts/config" --file "$c" -e "$opt"
done
"$src/scripts/config" --file "$c" --set-val NR_CPUS 4 -d BRIDGE_NETFILTER -d MODULES
build olddefconfig 2>&1 | tee -a "$out/config.log"
for opt in "${required[@]}"; do
    rg -qx "CONFIG_${opt}=y" "$c" || { echo "missing CONFIG_$opt" >&2; exit 1; }
done
rg -qx '# CONFIG_BRIDGE_NETFILTER is not set' "$c"
sha256sum "$c" | tee "$out/config.sha256"
build -j"$jobs" bzImage 2>&1 | tee "$out/build.log"
sha256sum "$out/arch/x86/boot/bzImage" | tee "$out/kernel.sha256"
echo BRIDGE_GUEST_KERNEL_BUILD_PASS
