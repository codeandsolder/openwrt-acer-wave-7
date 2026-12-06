#!/usr/bin/env bash
# Independent cross-kernel native AP qualification; exact candidate and rollback images.
set -Eeuo pipefail
umask 077
usage(){ echo "usage: $0 --verify-artifacts CANDIDATE_DIR ROLLBACK_DIR | --run-native CANDIDATE_DIR ROLLBACK_DIR PREDECESSOR_RUN [--boot-wmi-trace] | --watch CANDIDATE_DIR ROLLBACK_DIR RUN [--boot-wmi-trace]" >&2; exit 2; }
case "${1:-}" in
  --verify-artifacts) [[ $# == 3 ]] || usage ;;
  --run-native|--watch) [[ $# == 4 || ( $# == 5 && $5 == --boot-wmi-trace ) ]] || usage ;;
  *) usage ;;
esac
boot_wmi_option=()
[[ $# != 5 ]] || boot_wmi_option=(--boot-wmi-trace)
base=$(realpath -e "$2")
parent=$(realpath -e "$3")
[[ -d $base && -d $parent && $base != "$parent" ]] || usage
candidate_manifest="$base/native-manifest.json"
rollback_manifest="$parent/native-manifest.json"
guard8=/home/jan/firmware/wave7/trials/20261120-secondary-ap-guard8
key=/home/jan/.ssh/wave7-root-rsa
iface=enp4s0f4u2u2u4
ip=192.168.76.250
direct=enp4s0f4u2u4
direct_ip=192.168.76.2
router=192.168.76.1
mac=70:5a:6f:5a:bb:14
attestor=$(dirname "$(realpath "$0")")/attest-management.sh
upstream=/home/jan/scripts/wave7/secondary-ap-guard8/lab-upstream.sh
digest(){ sha256sum "$1" | cut -d' ' -f1; }
fail(){ echo "RADIO_TRIAL_FAIL $*" >&2; exit 1; }
value(){ sed -n "s/^$2=//p" <<< "$1" | head -1; }
log(){ printf '%s %s\n' "$(date -Is)" "$*" | tee -a "$out/observer.log"; }
finish(){ log "$1"; printf '%s\n' "$1" > "$out/status"; exit "${2:-0}"; }
validate_manifest(){
    local manifest=$1 dir=$2 name sha
    jq -e '
      def hash: type=="string" and test("^[a-f0-9]{64}$");
      def hashes: type=="object" and all(.[]; hash);
      (.image|type=="string" and test("^[a-zA-Z0-9_.-]+[.]bin$")) and
      (.image_sha256|hash) and (.fit_sha256|hash) and (.rootfs_sha256|hash) and
      (.revision|type=="string" and test("^r0[+][0-9]+-[a-f0-9]{10}-ap-dhcp-guard8$")) and
      (.kernel|type=="string" and test("^[0-9]+[.][0-9]+[.][0-9]+$")) and
      (.builder_commit|type=="string" and test("^[a-f0-9]{40}$")) and
      (.radio_release|type=="string" and test("^[a-zA-Z0-9_.-]+$")) and
      (.radio_sha256|hashes and length==46 and all(keys[]; test("^(IPQ5332|QCN6432)/hw1[.]0/[a-zA-Z0-9_.-]+$"))) and
      (.module_sha256|hashes and all(keys[]; test("^[a-zA-Z0-9_-]+[.]ko$")) and has("ath12k.ko") and has("ath12k_wifi7.ko") and has("cfg80211.ko") and has("mac80211.ko") and has("qcom-ppe.ko")) and
      (if has("full_module_sha256") or has("kernel_notes_sha256") then
          (.kernel_notes_sha256|hash) and
          (.full_module_sha256|hashes and length>=4 and all(keys[]; test("^[a-zA-Z0-9_-]+[.]ko$"))) and
          (.module_sha256 == .full_module_sha256)
       else true end) and
      (if has("netifd_script_sha256") then
          (.netifd_script_sha256|hashes and length>0 and all(keys[]; test("^usr/libexec/network/[a-zA-Z0-9_.-]+[.]uc$")))
       else true end) and
      (.policy_sha256|hashes and (keys==["etc/config/dhcp","etc/config/dropbear","etc/config/firewall","etc/config/network","etc/config/wireless","etc/dropbear/authorized_keys","etc/init.d/wave7-firstboot-failsafe","etc/openwrt_version","etc/shadow","etc/wave7-role-profile","lib/preinit/05_wave7_firstboot_watchdog","lib/preinit/76_wave7_ap_overlay_reset","lib/wave7/overlay-reset.sh","lib/wave7/role-firstboot.sh"]))
    ' "$manifest" >/dev/null || fail 'manifest schema'
    name=$(jq -er .image "$manifest"); sha=$(jq -er .image_sha256 "$manifest")
    [[ -f $dir/$name && ! -L $dir/$name && $(digest "$dir/$name") == "$sha" ]] || fail 'image digest'
    [[ $(tar xOf "$dir/$name" sysupgrade-acer_wave7/CONTROL) == BOARD=acer_wave7 ]] || fail 'board'
    [[ $(tar xOf "$dir/$name" sysupgrade-acer_wave7/kernel | sha256sum | cut -d' ' -f1) == "$(jq -er .fit_sha256 "$manifest")" ]] || fail 'FIT digest'
    [[ $(tar xOf "$dir/$name" sysupgrade-acer_wave7/root | sha256sum | cut -d' ' -f1) == "$(jq -er .rootfs_sha256 "$manifest")" ]] || fail 'rootfs digest'
}
verify_rf_fits(){
    uv run --offline --no-project python -B "$(dirname "$(realpath "$0")")/../wmi-transport-lifetime/verify-band-transition.py" "$base" "$parent"
}
verify_artifacts(){
    validate_manifest "$candidate_manifest" "$base"
    validate_manifest "$rollback_manifest" "$parent"
    [[ $(jq -er .image_sha256 "$candidate_manifest") != $(jq -er .image_sha256 "$rollback_manifest") ]] || fail 'identical images'
    [[ $(jq -er .radio_release "$candidate_manifest") == $(jq -er .radio_release "$rollback_manifest") ]] || fail 'radio release changed'
    # Ordinary native comparisons remain exact. Explicit RF profiles may
    # differ only in the two stock board-specific external-radio files.
    if jq -e 'has("band_profile")' "$candidate_manifest" >/dev/null ||
       jq -e 'has("band_profile")' "$rollback_manifest" >/dev/null; then
        local m name expected_board expected_cal
        for m in "$candidate_manifest" "$rollback_manifest"; do
            name=$(jq -er '.band_profile // "5g80"' "$m")
            case "$name" in
                5g80|5g160)
                    expected_board=f63bb6540a01b18dd342493f7cac32573ceb5888b048a92da6600a21633f42f7
                    expected_cal=ee077ea46ebe8d9dae38af54bf4a03881742e2ac80a24a7e852f6398817e1aa5 ;;
                6g80|6g160)
                    expected_board=bdfdf48ff3c3859997dd4afceaa72c561d72926923138bdb20f142a28b78f811
                    expected_cal=5e2cc782f6f0cd002b5243d27f99f432de3c88d72b5baa5b0544033359df0e3b ;;
                *) fail 'invalid band profile' ;;
            esac
            jq -e --arg b "$expected_board" --arg c "$expected_cal" '
              .radio_sha256["QCN6432/hw1.0/board.bin"] == $b and
              .radio_sha256["QCN6432/hw1.0/caldata_1.bin"] == $c' "$m" >/dev/null ||
                fail 'stock band pins'
        done
        [[ $(jq -cS '.radio_sha256 | del(.["QCN6432/hw1.0/board.bin"], .["QCN6432/hw1.0/caldata_1.bin"])' "$candidate_manifest") == \
           $(jq -cS '.radio_sha256 | del(.["QCN6432/hw1.0/board.bin"], .["QCN6432/hw1.0/caldata_1.bin"])' "$rollback_manifest") ]] ||
            fail 'unrelated radio firmware changed'
        if [[ $(jq -er '.band_profile // "unprofiled"' "$candidate_manifest") == $(jq -er '.band_profile // "unprofiled"' "$rollback_manifest") ]]; then
            # A profiling kernel is a separate full-closure experiment.
            # Verify its exact normal parent in either direction, including
            # the real FIT payload and sealed config/module evidence.
            if [[ $(jq -er .fit_sha256 "$candidate_manifest") != $(jq -er .fit_sha256 "$rollback_manifest") ]] &&
               { jq -e 'has("kernel_notes_sha256")' "$candidate_manifest" >/dev/null ||
                 jq -e 'has("kernel_notes_sha256")' "$rollback_manifest" >/dev/null; }; then
                uv run --offline --no-project python -B "$(dirname "$(realpath "$0")")/../wmi-transport-lifetime/verify-profile-kernel-transition.py" "$base" "$parent" ||
                    fail 'diagnostic kernel transition'
            else
                # Same explicit RF profile: module-only trials must preserve the
                # complete FIT, radio closure and all non-identity policy files.
                [[ $(jq -er .fit_sha256 "$candidate_manifest") == $(jq -er .fit_sha256 "$rollback_manifest") &&
                   $(jq -er .kernel "$candidate_manifest") == $(jq -er .kernel "$rollback_manifest") &&
                   $(jq -cS .radio_sha256 "$candidate_manifest") == $(jq -cS .radio_sha256 "$rollback_manifest") &&
                   $(jq -cS '.policy_sha256 | del(.["etc/openwrt_version"], .["etc/wave7-role-profile"])' "$candidate_manifest") == \
                   $(jq -cS '.policy_sha256 | del(.["etc/openwrt_version"], .["etc/wave7-role-profile"])' "$rollback_manifest") ]] ||
                    fail 'same-profile trial changed FIT/radio/policy'
                [[ $(jq -cS '.module_sha256 | keys' "$candidate_manifest") == "$(jq -cS '.module_sha256 | keys' "$rollback_manifest")" ]] || fail 'module inventory changed'
                [[ $(jq -cS '.full_module_sha256 // null' "$candidate_manifest") == $(jq -cS '.full_module_sha256 // null' "$rollback_manifest") &&
                   $(jq -cS '.kernel_notes_sha256 // null' "$candidate_manifest") == $(jq -cS '.kernel_notes_sha256 // null' "$rollback_manifest") ]] ||
                    fail 'same-profile diagnostic kernel identity changed'
            fi
        else
            [[ $(jq -cS .module_sha256 "$candidate_manifest") == $(jq -cS .module_sha256 "$rollback_manifest") &&
               $(jq -er .kernel "$candidate_manifest") == $(jq -er .kernel "$rollback_manifest") ]] ||
                fail 'RF experiment changed driver modules/kernel version'
            [[ $(jq -cS '.policy_sha256 | del(.["etc/openwrt_version"], .["etc/wave7-role-profile"], .["etc/config/wireless"])' "$candidate_manifest") == \
               $(jq -cS '.policy_sha256 | del(.["etc/openwrt_version"], .["etc/wave7-role-profile"], .["etc/config/wireless"])' "$rollback_manifest") ]] ||
                fail 'RF experiment changed unrelated policy'
            for field in full_module_sha256 kernel_notes_sha256 netifd_script_sha256; do
                [[ $(jq -cS --arg key "$field" '.[$key] // null' "$candidate_manifest") == \
                   $(jq -cS --arg key "$field" '.[$key] // null' "$rollback_manifest") ]] ||
                    fail "RF experiment changed $field"
            done
            verify_rf_fits || fail 'RF experiment changed FIT kernel or unrelated DTB properties'
        fi
    else
        [[ $(jq -cS .radio_sha256 "$candidate_manifest") == $(jq -cS .radio_sha256 "$rollback_manifest") ]] ||
            fail 'radio firmware changed in cross-kernel comparison'
    fi
}
verify_artifacts
native="$base/$(jq -er .image "$candidate_manifest")"
native_sha=$(jq -er .image_sha256 "$candidate_manifest")
rev=$(jq -er .revision "$candidate_manifest")
builder=$(jq -er .builder_commit "$candidate_manifest")
kernel=$(jq -er .kernel "$candidate_manifest")
rollback="$parent/$(jq -er .image "$rollback_manifest")"
rollback_sha=$(jq -er .image_sha256 "$rollback_manifest")
rollback_rev=$(jq -er .revision "$rollback_manifest")
rollback_kernel=$(jq -er .kernel "$rollback_manifest")
rollback_builder=$(jq -er .builder_commit "$rollback_manifest")
if [[ $1 == --verify-artifacts ]]; then echo NATIVE_IMAGE_ARTIFACTS_PASS; exit 0; fi
[[ $base == /home/jan/firmware/wave7/trials/* && $parent == /home/jan/firmware/wave7/trials/* ]] || fail 'not lab trial directories'
physical_peer(){
    ping -I "$direct_ip" -c 1 -W 1 "$router" >/dev/null 2>&1 || return 1
    ping -I "$ip" -c 1 -W 1 "$router" >/dev/null 2>&1 || return 1
    for nic in "$direct" "$iface"; do
        ip neigh show "$router" dev "$nic" | grep -Fqi "lladdr $mac " || return 1
        [[ $(cat "/sys/class/net/$nic/carrier") == 1 ]] || return 1
    done
}
stock(){
    ssh -F /home/jan/.ssh/config -n -o BatchMode=yes -o ConnectTimeout=3 -o ConnectionAttempts=1 wave7 "$@"
}
# Bootstrap using the attestor's SSH KEX on a verified physical path.
# Both paths are still required for preflight and acceptance.
pin_native(){
    local nic source result wanted wanted_kernel pair
    wanted=$rev; wanted_kernel=$kernel
    if [[ ${restoring:-0} == 1 ]]; then wanted=$rollback_rev; wanted_kernel=$rollback_kernel; fi
    for pair in "enp4s0f4u2u2u4:192.168.76.250" "$direct:$direct_ip"; do
        nic=${pair%%:*}
        source=${pair#*:}
        [[ $(cat "/sys/class/net/$nic/carrier" 2>/dev/null) == 1 ]] || continue
        ping -I "$source" -c 1 -W 1 "$router" >/dev/null 2>&1 || continue
        ip neigh show "$router" dev "$nic" | grep -Fqi "lladdr $mac " || continue
        rm -f "$known.new"
        result=$(ssh -n -T -i "$key" -o "BindInterface=$nic" -o "BindAddress=$source" \
            -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=3 \
            -o ConnectionAttempts=1 -o HostKeyAlgorithms=ssh-ed25519 \
            -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=accept-new \
            -o "UserKnownHostsFile=$known.new" "root@$router" \
            'uname -r; cat /rom/etc/openwrt_version; cat /sys/class/net/br-lan/address' \
            2>>"$out/pin.log") || continue
        [[ $result == "$(printf '%s\n%s\n%s' "$wanted_kernel" "$wanted" "$mac")" ]] || continue
        [[ -s $known.new ]] || continue
        ssh-keygen -lf "$known.new" >> "$out/host-key-fingerprints.txt" || continue
        mv "$known.new" "$known"
        iface=$nic
        ip=$source
        log "NATIVE_PIN path=$iface source=$ip"
        if (( ${#boot_wmi_option[@]} )) && [[ ${restoring:-0} == 0 ]]; then
            boot_wmi_arm "$(remote 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || :)"
        fi
        return 0
    done
    rm -f "$known.new"
    return 1
}
remote(){
    ssh -n -T -i "$key" -o "BindInterface=$iface" -o "BindAddress=$ip"         -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=4         -o ConnectionAttempts=1 -o ServerAliveInterval=4 -o ServerAliveCountMax=2 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known"         "root@$router" "$@"
}
# Optional diagnostics never extend or waive the independent acceptance gate.
boot_wmi_remote(){
    local action=$1 boot=$2 script
    script=$(cat "$(dirname "$(realpath "$0")")/../wmi-transport-lifetime/ap-boot-wmi-trace.sh") || return 1
    remote "set -- '$action' '$boot' '$rev' '$builder' '$kernel' '$boot_wmi_sha'; $script"
}
boot_wmi_arm(){
    local boot=$1
    [[ $boot =~ ^[a-f0-9-]{36}$ && $boot != "$boot_wmi_attempted" ]] || return 0
    boot_wmi_attempted=$boot
    if boot_wmi_remote arm "$boot" > "$out/boot-wmi-$boot-arm.txt" 2>&1; then
        boot_wmi_armed=$boot
        log BOOT_WMI_ARMED
    else
        log BOOT_WMI_ARM_FAILED
    fi
}
boot_wmi_collect(){
    local boot=$1
    [[ $boot == "$boot_wmi_armed" ]] || return 0
    if boot_wmi_remote collect "$boot" > "$out/boot-wmi-$boot-trace.txt" 2>&1 &&
       (cd "$out"; sha256sum "boot-wmi-$boot-arm.txt" "boot-wmi-$boot-trace.txt" > "boot-wmi-$boot.sha256"); then
        log BOOT_WMI_COLLECTED
        boot_wmi_armed=''
    else
        log BOOT_WMI_COLLECT_FAILED
    fi
}
boot_wmi_cleanup(){
    [[ -z $boot_wmi_armed ]] || boot_wmi_remote discard "$boot_wmi_armed" >/dev/null 2>&1 || :
}
upload(){
    scp -q -O -i "$key" -o "BindInterface=$iface" -o "BindAddress=$ip"         -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=5         -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known"         "$1" "root@$router:$2"
}
read_state(){
    remote 'set -eu
        echo "boot=$(cat /proc/sys/kernel/random/boot_id)"
        echo "rev=$(cat /rom/etc/openwrt_version)"
        echo "merged_rev=$(cat /etc/openwrt_version)"
        echo "kernel=$(uname -r)"
        echo "bootfail=$(fw_printenv -n bootfail)"
        echo "keep=$(test -e /tmp/wave7-keep-boot && echo 1 || echo 0)"
        echo "token=$(test -e /tmp/wave7-ap-management-verified && echo 1 || echo 0)"
        echo "q6=$(n=0; for p in 0 1 2; do [ "$(cat /sys/class/remoteproc/remoteproc$p/state)" != running ] || n=$((n+1)); done; echo "$n")"
        echo "ap=$(iw dev ap-mld0 info 2>/dev/null | grep -Ec "link ID[[:space:]]+[01]" || :)"
        echo "noc=$(dmesg | grep -c "NOC ERROR DETECTED" || :)"
        echo "lan=$(cat /sys/class/net/lan/carrier)"
        echo "lan_speed=$(cat /sys/class/net/lan/speed)"
        echo "lan1=$(cat /sys/class/net/lan1/carrier)"
        echo "lan1_speed=$(cat /sys/class/net/lan1/speed)"
        echo "local_ready=$(. /rom/lib/wave7/role-firstboot.sh; wave7_secondary_ap_local_ready >/dev/null 2>&1 && echo 1 || echo 0)"
        echo "ping=$(ping -I br-lan -c 1 -W 1 192.168.76.2 >/dev/null 2>&1 && ping -I br-lan -c 1 -W 1 192.168.76.250 >/dev/null 2>&1 && echo 1 || echo 0)"
        echo "builder=$(sed -n "s/^builder_commit=//p" /rom/etc/wave7-role-profile)"
        echo "radio=$(sed -n "s/^trial_radio_release=//p" /rom/etc/wave7-role-profile)"
        echo "address=$(ip -4 -o addr show dev br-lan | awk "{print \$4}" | head -1)"
    '
}
verify_runtime(){
    local manifest=$1 prefix=${2:-} target_kernel path got expect group field root
    local -a paths
    target_kernel=$(jq -er .kernel "$manifest")
    local -a groups=(radio_sha256 module_sha256 policy_sha256)
    if jq -e 'has("full_module_sha256")' "$manifest" >/dev/null; then
        groups=(radio_sha256 full_module_sha256 policy_sha256)
        got=$(remote 'sha256sum /sys/kernel/notes') || return 1
        [[ $got == "$(jq -er .kernel_notes_sha256 "$manifest")  /sys/kernel/notes" ]] || return 1
        printf '%s\n' "$got" > "$out/${prefix}kernel-notes-runtime.txt"
    fi
    if jq -e 'has("netifd_script_sha256")' "$manifest" >/dev/null; then
        groups+=(netifd_script_sha256)
    fi
    for group in "${groups[@]}"; do
        mapfile -t paths < <(jq -r --arg group "$group" '.[$group]|keys[]' "$manifest")
        expect=$(jq -r --arg group "$group" '.[$group]|to_entries|sort_by(.key)[]|"\(.value)  \(.key)"' "$manifest")
        case "$group" in
          radio_sha256) field=lib/firmware/ath12k ;;
          module_sha256|full_module_sha256) field="lib/modules/$target_kernel" ;;
          policy_sha256|netifd_script_sha256) field='' ;;
        esac
        for root in /rom /; do
            path="${root%/}/$field"
            if [[ $group == full_module_sha256 ]]; then
                got=$(remote "cd '$path' && find . -name '*.ko' -print | LC_ALL=C sort") || return 1
                [[ $got == "$(printf './%s\n' "${paths[@]}" | LC_ALL=C sort)" ]] || return 1
            fi
            got=$(remote "cd '$path' && sha256sum ${paths[*]}") || return 1
            [[ $got == "$expect" ]] || return 1
        done
    done
    remote 'cat /proc/interrupts' > "$out/${prefix}irq-runtime.txt" || return 1
    rg -q 'wbm2host-tx-completions-ring4$' "$out/${prefix}irq-runtime.txt" || return 1
    remote 'cat /sys/kernel/debug/ath12k/ahb-c000000.wifi/srng_state' > "$out/${prefix}srng-initial.txt" || return 1
    rg -qx 'rx_release=5 rx_rbm=10 rx_buffer_rbm=10' "$out/${prefix}srng-initial.txt" || return 1
    rg -qx 'map tcl=3 wbm=3 rbm=8' "$out/${prefix}srng-initial.txt" || return 1
    rg -q '^WBM3 id=131 ' "$out/${prefix}srng-initial.txt" || return 1
    rg -q '^WBM_RX5 id=133 ' "$out/${prefix}srng-initial.txt" || return 1
    local release; release=$(jq -er .radio_release "$manifest")
    remote "lsmod | grep -E '^ath12k[[:space:]]'; lsmod | grep -E '^ath12k_wifi7[[:space:]]'; dmesg | grep -F '$release'" > "$out/${prefix}radio-runtime.txt" || return 1
}
readiness_failures(){
    local s=$1 wanted_rev=$2 wanted_kernel=$3 wanted_builder=$4 line
    for line in "rev=$wanted_rev" "merged_rev=$wanted_rev" "kernel=$wanted_kernel" "builder=$wanted_builder" bootfail=0 keep=1 token=1 q6=3 ap=2 noc=0 lan=1 lan_speed=2500 lan1=1 lan1_speed=1000 local_ready=1 ping=1 address=192.168.76.1/24; do
        if ! grep -Fxq "$line" <<< "$s"; then
            printf '%s expected=%s actual=%s\n' "${line%%=*}" "${line#*=}" "$(value "$s" "${line%%=*}")"
        fi
    done
    if ! systemctl is-active --quiet wave7-lab-upstream-guard8.service; then
        printf '%s\n' 'upstream_service expected=active actual=inactive'
    fi
}
ready(){
    [[ -z $(readiness_failures "$@") ]]
}
predecessor_ok(){
    local run=$1 status
    [[ -d $run && -f $run/status && -s $run/last-state.txt && -s $run/known_hosts ]] || return 1
    status=$(cat "$run/status")
    if [[ $run == "$parent"/runs/native-* && $status == SOAK_PASS ]]; then
        return 0
    fi
    # A failed restore may have successfully booted and soaked its
    # rollback image. The record belongs to the attempted target, not
    # the currently running image. Do not rewrite or copy its status.
    local run_base state
    run_base=$(dirname "$(dirname "$run")")
    [[ $(dirname "$run_base") == "$(dirname "$parent")" &&
       $run == "$run_base"/runs/native-* &&
       $(dirname "$run") == "$run_base/runs" &&
       $status == ROLLED_BACK ]] || return 1
    state=$(cat "$run/last-state.txt")
    [[ $(value "$state" rev) == "$rollback_rev" &&
       $(value "$state" merged_rev) == "$rollback_rev" &&
       $(value "$state" kernel) == "$rollback_kernel" &&
       $(value "$state" builder) == "$rollback_builder" ]] || return 1
    grep -Eq ' ROLLBACK_IDENTITY_VERIFIED$' "$run/observer.log" &&
        grep -Eq ' ROLLED_BACK$' "$run/observer.log"
}
# Non-login SSH and remote executor sessions need not export the systemd
# user bus environment. Resolve the real login manager runtime directory;
# scope the canonical D-Bus address to these commands only.
resolve_user_manager(){
    user_runtime=$(loginctl show-user "$(id -u)" -p RuntimePath --value) ||
        fail 'cannot resolve user manager runtime directory'
    [[ $user_runtime == "/run/user/$(id -u)" && -O $user_runtime &&
       -S $user_runtime/bus && -O $user_runtime/bus ]] ||
        fail 'invalid user manager bus'
    user_systemctl show --property=Version --value >/dev/null ||
        fail 'cannot contact user manager'
}
user_systemctl(){
    DBUS_SESSION_BUS_ADDRESS="unix:path=$user_runtime/bus" systemctl --user "$@"
}
user_systemd_run(){
    DBUS_SESSION_BUS_ADDRESS="unix:path=$user_runtime/bus" systemd-run --user "$@"
}
common_preflight(){
    local observers
    verify_artifacts
    [[ $(id -un) == jan && -r $key ]] || fail 'Asus identity'
    physical_peer || fail 'lab physical peer'
    for nic in "$direct" "$iface"; do
        [[ $(cat "/sys/class/net/$nic/carrier") == 1 ]] || fail 'carrier'
    done
    "$attestor" --selftest
    "$upstream" --check
    systemctl is-active --quiet wave7-lab-upstream-guard8.service || fail 'lab upstream inactive'
    resolve_user_manager
    for service in wave7-q6-devcoredump-capture wave7-q6-noc-kmsg wave7-q6-noc-events; do
        user_systemctl is-active --quiet "$service.service" || fail "$service inactive"
    done
    observers=$(user_systemctl --no-pager --no-legend list-units --state=active,activating 'wave7-openwrt-watch-*' 'wave7-fallback-watch-*' 'wave7-secondary-ap-supervisor-*' 'wave7-integrated-supervisor-*' 'wave7-autonomous-observer-*' 'wave7-qdss-supervisor-*') || fail 'cannot enumerate user observers'
    [[ -z $observers ]] || fail 'another active observer'
    (cd /home/jan/firmware/wave7/captures/20261125-vendor-fallback && sha256sum -c SHA256SUMS)
}
acquire_native_lab_lock(){
    local lock="$guard8/.lab-control.lock"
    [[ -f $lock && ! -L $lock && -O $lock ]] || fail 'invalid lab lock'
    # Allow a serialized qualification wrapper to retain its open file
    # description through both flash and post-flash evidence collection.
    if [[ ! /proc/self/fd/8 -ef "$lock" ]]; then
        exec 8<>"$lock"
    fi
    flock -n 8 || fail 'lab already reserved'
}
case "${1:-}" in
--run-native)
    acquire_native_lab_lock
    common_preflight
    predecessor=$(realpath -e "$4")
    predecessor_ok "$predecessor" || fail 'parent soak incomplete'
    known="$predecessor/known_hosts"
    source_boot=$(value "$(cat "$predecessor/last-state.txt")" boot)
    state=$(read_state)
    [[ $(value "$state" boot) == "$source_boot" ]] || fail 'predecessor boot changed'
    ready "$state" "$rollback_rev" "$rollback_kernel" "$rollback_builder" || fail 'predecessor unhealthy'
    [[ -z $(remote 'iw dev ap-mld0 station dump') ]] || fail 'client still attached'
    tag=native-$(date +%Y%m%d-%H%M%S)
    out="$base/runs/$tag"
    mkdir -p "$out"
    verify_runtime "$rollback_manifest" predecessor- || fail 'predecessor runtime identity'
    printf '%s\n' "$predecessor" > "$out/predecessor-run.txt"
    printf '%s\n' "$source_boot" > "$out/stock-boot"
    printf '%s\n' "$state" > "$out/predecessor-state.txt"
    remote 'cat /proc/sys/kernel/random/boot_id; dmesg; logread' > "$out/predecessor-capture.txt"
    dest=/tmp/wave7-native-candidate.bin
    upload "$native" "$dest"
    result=$(remote "sha256sum '$dest'; /sbin/sysupgrade -T -n '$dest'") || fail 'native image validation'
    [[ $result == "$native_sha  $dest"* ]] || fail 'native image hash'
    unit="wave7-secondary-ap-supervisor-$tag"
    fallback="wave7-fallback-watch-$tag"
    flash_started=0
    cleanup_native(){
        local rc=$?
        if (( rc != 0 && ! flash_started )); then
            user_systemctl stop "$unit.service" "$fallback.service" >/dev/null 2>&1 || :
            echo ABORTED_PRE_FLASH > "$out/status"
        fi
    }
    trap cleanup_native EXIT
    user_systemd_run --quiet --unit="$unit" --property=RuntimeMaxSec=1500 -- "$(realpath "$0")" --watch "$base" "$parent" "$out" "${boot_wmi_option[@]}"
    user_systemd_run --quiet --unit="$fallback" --property=RuntimeMaxSec=1500 -- /home/jan/scripts/wave7/wave7-fallback-watch.sh "$tag"
    for _ in {1..15}; do
        [[ -r $out/status && $(cat "$out/status") == ARMED ]] && break
        sleep 1
    done
    [[ -r $out/status && $(cat "$out/status") == ARMED ]] || fail 'observer not armed'
    user_systemctl is-active --quiet "$unit.service" || fail 'observer inactive'
    user_systemctl is-active --quiet "$fallback.service" || fail 'fallback inactive'
    [[ $(remote 'cat /proc/sys/kernel/random/boot_id') == "$source_boot" ]] || fail 'source rebooted'
    flash_started=1
    echo FLASHING_NOW > "$out/flash.log"
    timeout 135 ssh -n -T -i "$key" -o "BindInterface=$iface" -o "BindAddress=$ip" \
        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=4 \
        -o ConnectionAttempts=1 -o ServerAliveInterval=4 -o ServerAliveCountMax=2 \
        -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known" \
        "root@$router" "/sbin/sysupgrade -n '$dest'" >> "$out/flash.log" 2>&1 || :
    grep -Fq 'Commencing upgrade. Closing all shell sessions.' "$out/flash.log" || { flash_started=0; fail 'native upgrade did not start'; }
    echo "RUN_DIR=$out"
    while :; do
        observer_state=$(user_systemctl show "$unit.service" -p ActiveState --value) ||
            fail 'lost user manager while observing flash'
        case "$observer_state" in
            active|activating|deactivating|reloading) sleep 5 ;;
            inactive|failed) break ;;
            *) fail "unexpected observer state: $observer_state" ;;
        esac
    done
    if [[ $(cat "$out/status") == SOAK_PASS || $(cat "$out/status") == ROLLED_BACK ]]; then
        user_systemctl stop "$fallback.service"
    fi
    cat "$out/status" "$out/observer.log"
    [[ $(cat "$out/status") == SOAK_PASS || $(cat "$out/status") == ROLLED_BACK ]]
    ;;
--watch)
    [[ $4 == "$base"/runs/native-* ]] || fail 'invalid run'
    out=$4
    known="$out/known_hosts"
    exec 9>"$out/.watch.lock"
    flock -n 9 || fail 'observer already running'
    echo ARMED > "$out/status"
    log ARMED
    deadline=$(( $(date +%s) + 1350 ))
    current_boot='' verified=0 healthy_since=0 first_seen=0 accepted=0 restoring=0 attempted=0
    prior_state='' prior_failures=''
    boot_wmi_attempted='' boot_wmi_armed=''
    boot_wmi_sha=$(jq -er '.module_sha256["ath12k.ko"]' "$candidate_manifest")
    if (( ${#boot_wmi_option[@]} )); then trap boot_wmi_cleanup EXIT; fi
    while (( $(date +%s) < deadline )); do
        now=$(date +%s)
        if [[ ! -s $known ]] && ! pin_native; then
            if [[ $(stock 'uname -r' 2>/dev/null || :) == 5.4.213 ]] && [[ -s $out/flash.log ]] &&
               grep -q '^FLASHING_NOW$' "$out/flash.log" &&
               [[ $(stock 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || :) != "$(cat "$out/stock-boot")" ]]; then
                finish VENDOR_FALLBACK 2
            fi
            sleep 2; continue
        fi
        if ! state=$(read_state 2>/dev/null); then
            if [[ $(stock 'uname -r' 2>/dev/null || :) == 5.4.213 ]] && [[ -s $out/flash.log ]] &&
               grep -q '^FLASHING_NOW$' "$out/flash.log" &&
               [[ $(stock 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || :) != "$(cat "$out/stock-boot")" ]]; then
                finish VENDOR_FALLBACK 2
            fi
            # A new native boot can recreate its key. Only retry the physical
            # identity gate after a failed strict SSH, never bypass it.
            pin_native || :
            sleep 3; continue
        fi
        boot=$(value "$state" boot); gotrev=$(value "$state" rev)
        [[ $boot =~ ^[a-f0-9-]{36}$ ]] || finish INVALID_BOOT 2
        if [[ $boot != "$current_boot" ]]; then
            log "NEW_BOOT $boot revision=$gotrev"
            current_boot=$boot; verified=0; healthy_since=0; first_seen=$now
            printf '%s\n' "$state" > "$out/first-$boot.txt"
        fi
        printf '%s\n' "$state" > "$out/last-state.txt"
        if [[ "$state" != "$prior_state" ]]; then
            { printf '=== %s\n' "$(date -Is)"; printf '%s\n' "$state"; } >> "$out/state-history.txt"
            prior_state=$state
        fi
        if [[ $restoring == 1 ]]; then
            [[ $gotrev == "$rollback_rev" && $(value "$state" kernel) == "$rollback_kernel" && $(value "$state" builder) == "$rollback_builder" ]] || { sleep 3; continue; }
            if (( ! verified )) && [[ $(value "$state" q6) == 3 && $(value "$state" ap) == 2 ]]; then
                if verify_runtime "$rollback_manifest" rollback-; then verified=1; log ROLLBACK_IDENTITY_VERIFIED; fi
            fi
            (( verified )) || { sleep 3; continue; }
            if [[ $(value "$state" keep) == 0 ]]; then
                "$attestor" --run "$router" "$rollback_rev" "$rollback_kernel" "$iface" "$ip" "$known" >> "$out/rollback-attest.log" 2>&1 || :
            elif ready "$state" "$rollback_rev" "$rollback_kernel" "$rollback_builder"; then
                (( healthy_since )) || healthy_since=$now
                if (( now-healthy_since >= 300 )); then finish ROLLED_BACK; fi
            else
                healthy_since=0
            fi
            sleep 3; continue
        fi
        [[ $gotrev == "$rev" && $(value "$state" merged_rev) == "$rev" && $(value "$state" builder) == "$builder" && $(value "$state" kernel) == "$kernel" ]] || finish UNKNOWN_REVISION 2
        if (( ${#boot_wmi_option[@]} )); then boot_wmi_arm "$boot"; fi
        if (( ! verified )) && [[ $(value "$state" q6) == 3 && $(value "$state" ap) == 2 ]]; then
            if verify_runtime "$candidate_manifest"; then
                verified=1
                log RADIO_IDENTITY_VERIFIED
                if (( ${#boot_wmi_option[@]} )); then boot_wmi_collect "$boot"; fi
                remote 'cat /rom/etc/wave7-role-profile; dmesg; iw dev ap-mld0 info' > "$out/initial-radio.txt" 2>&1 || :
            fi
        fi
        if (( verified )) && [[ $(value "$state" keep) == 0 ]]; then
            "$attestor" --run "$router" "$rev" "$kernel" "$iface" "$ip" "$known" >> "$out/attest.log" 2>&1 || :
        fi
        if [[ $(value "$state" keep) == 1 && $(value "$state" bootfail) == 0 ]]; then
            if (( ! accepted )); then accepted=1; log KEEP_BOOT; fi
            failures=$(readiness_failures "$state" "$rev" "$kernel" "$builder")
            if [[ "$failures" != "$prior_failures" ]]; then
                { printf '=== %s\n' "$(date -Is)"; printf '%s\n' "${failures:-READY}"; } >> "$out/readiness-history.txt"
                prior_failures=$failures
            fi
            if (( verified )) && [[ -z "$failures" ]]; then
                if (( ! healthy_since )); then healthy_since=$now; log FIRST_HEALTHY; echo SOAKING > "$out/status"; fi
                if (( now-healthy_since >= 300 )); then
                    remote 'cat /proc/sys/kernel/random/boot_id; dmesg; iw dev ap-mld0 info' > "$out/soak-final.txt"
                    finish SOAK_PASS
                fi
            else
                healthy_since=0
                if [[ $(value "$state" noc) =~ ^[1-9][0-9]*$ ]] || (( now-first_seen > 165 )); then
                    (( ! attempted )) || finish ROLLBACK_FAILED 2
                    attempted=1
                    printf '%s\n' "$state" > "$out/pre-rollback-state.txt"
                    printf '%s\n' "$failures" > "$out/pre-rollback-readiness.txt"
                    log ROLLBACK_REQUESTED
                    remote 'cat /proc/sys/kernel/random/boot_id; dmesg; logread' > "$out/pre-rollback.txt" 2>&1 || :
                    upload "$rollback" /tmp/wave7-radio-rollback.bin || finish ROLLBACK_COPY_FAILED 2
                    result=$(remote 'sha256sum /tmp/wave7-radio-rollback.bin; /sbin/sysupgrade -T -n /tmp/wave7-radio-rollback.bin') || finish ROLLBACK_PREFLIGHT_FAILED 2
                    [[ $result == "$rollback_sha  /tmp/wave7-radio-rollback.bin"* ]] || finish ROLLBACK_SHA_FAILED 2
                    restoring=1; healthy_since=0; verified=0
                    log ROLLBACK_NATIVE_SYSUPGRADE
                    timeout 135 ssh -n -T -i "$key" -o "BindInterface=$iface" -o "BindAddress=$ip" \
                        -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=4 \
                        -o ConnectionAttempts=1 -o ServerAliveInterval=4 -o ServerAliveCountMax=2 \
                        -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$known" \
                        "root@$router" '/sbin/sysupgrade -n /tmp/wave7-radio-rollback.bin' > "$out/rollback.log" 2>&1 || :
                fi
            fi
        fi
        sleep 3
    done
    finish WATCH_TIMEOUT 2
    ;;
*) usage ;;
esac
