# Read-only receive steering inventory. Called at each load boundary.
# Linux RPS is separate from the hardware EDMA RSS sysctl and REO map.
capture_rps(){
    echo ==== RPS
    printf 'sock_flow_entries '
    cat /proc/sys/net/core/rps_sock_flow_entries
    for d in /sys/class/net/*; do
        [ -d "$d/queues" ] || continue
        read -r idx < "$d/ifindex" || return 1
        for q in "$d"/queues/rx-*; do
            [ -d "$q" ] || continue
            [ -r "$q/rps_cpus" ] && [ -r "$q/rps_flow_cnt" ] || return 1
            read -r mask < "$q/rps_cpus" || return 1
            read -r flows < "$q/rps_flow_cnt" || return 1
            printf '%s %s %s %s %s\n' "${d##*/}" "$idx" "${q##*/}" "$mask" "$flows"
        done
    done
    echo ==== SOFTNET
    cat /proc/net/softnet_stat
}
