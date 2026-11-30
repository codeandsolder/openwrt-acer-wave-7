# Passive debugfs snapshots only: never use this for files whose reads issue
# firmware requests. A failed read is discarded; only an exact EBUSY is retried.
read_debugfs(){
    local f="$1" data attempt=1
    while :; do
        if data=$(cat "$f" 2>&1); then
            printf '%s\n' "$data"
            return 0
        fi
        case "$data" in
            'cat: read error: Resource busy'|'cat: read error: Device or resource busy')
                if [ "$attempt" -lt 5 ]; then
                    attempt=$((attempt + 1))
                    # The target BusyBox has integer-only sleep and no usleep.
                    ucode -e 'exit(sleep(20) ? 0 : 1);' || return 1
                    continue
                fi
                ;;
        esac
        printf 'debugfs %s: %s\n' "$f" "$data" >&2
        return 1
    done
}

# simple_read_from_buffer() files may regenerate their payload for every
# read, including the EOF read. Use one read for short, bounded snapshots.
# Do not use for seq_file or payloads that can exceed this bound.
read_debugfs_once(){
    local f="$1" data
    if ! data=$(dd if="$f" bs=4096 count=1 2>/dev/null); then
        printf 'debugfs %s: bounded read failed\n' "$f" >&2
        return 1
    fi
    if [ -z "$data" ] || [ "${#data}" -ge 4095 ]; then
        printf 'debugfs %s: empty or oversized bounded read\n' "$f" >&2
        return 1
    fi
    printf '%s\n' "$data"
}
