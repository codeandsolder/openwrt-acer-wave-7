#!/bin/sh
# Run only on an attested PMU diagnostic boot. Fixed kernel-cycle period,
# explicit perf readiness acknowledgement, and boot-stable symbol capture.
set -eu
umask 077
[ "$#" = 2 ]
dir=$1
boot=$2
case "$dir" in /tmp/wave7-pmu.*) ;; *) exit 2 ;; esac
[ -d "$dir" ] && [ -x "$dir/perf" ]
same_boot(){ [ "$(cat /proc/sys/kernel/random/boot_id)" = "$boot" ] && [ "$(cat /sys/devices/system/cpu/online)" = 0-3 ]; }
same_boot
pid=
cleanup(){
    if [ -n "$pid" ]; then
        kill -INT "$pid" 2>/dev/null || :
        wait "$pid" || :
    fi
    rm -f "$dir/ctl" "$dir/ack"
}
trap cleanup EXIT
trap 'exit 143' TERM HUP INT
cat /proc/kallsyms > "$dir/kallsyms"
grep -Eq '^[0-9a-f]*[1-9a-f][0-9a-f]* T _stext$' "$dir/kallsyms"
mkfifo "$dir/ctl" "$dir/ack"
exec 3<>"$dir/ctl" 4<>"$dir/ack"
"$dir/perf" record -a -e cycles:k -c 5000000 -P --sample-cpu \
    --clockid boottime --no-buildid --no-buildid-cache -m 256 -D -1 \
    --control=fd:3,4 -o "$dir/perf.data" -- sleep 345 > "$dir/perf.record.log" 2>&1 &
pid=$!
printf 'enable\n' >&3
IFS= read -r -t 10 ack <&4
[ "$ack" = ack ]
same_boot
printf 'PERF_READY boot=%s uptime=%s period=5000000\n' "$boot" "$(cut -d' ' -f1 /proc/uptime)"
wait "$pid"
pid=
same_boot
printf 'PERF_STOP boot=%s uptime=%s\n' "$boot" "$(cut -d' ' -f1 /proc/uptime)"
cat /proc/kallsyms > "$dir/kallsyms-after"
cmp -s "$dir/kallsyms" "$dir/kallsyms-after"
"$dir/perf" report --stdio --header-only -i "$dir/perf.data" > "$dir/perf.header" 2> "$dir/perf.decode.log"
grep -qx '# clockid: boottime (7)' "$dir/perf.header"
"$dir/perf" script --ns --kallsyms "$dir/kallsyms" -F cpu,misc,time,period,ip,sym,symoff,dso \
    -i "$dir/perf.data" > "$dir/perf.samples" 2>> "$dir/perf.decode.log"
same_boot
[ -s "$dir/perf.samples" ] && [ -s "$dir/perf.data" ]
printf 'PERF_END rc=0\n'
