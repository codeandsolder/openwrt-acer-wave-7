#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# procd drops privileges before executing ubusd. The daemon must also be
# able to look up the user and group of its first local peer.
set -eu
[ "$#" = 1 ] && [ -n "$1" ] || exit 2
root=$1
check() {
	if [ -L "$root/$1" ] || ! test "$2" "$root/$1" ||
	   [ "$(stat -c %a "$root/$1")" != "$3" ]; then
		echo "Wave7 init: expected /$1 mode 0$3 in the assembled image (check checkout permissions and cached packages)" >&2
		exit 1
	fi
}
for path in bin sbin lib usr usr/lib etc; do
	check "$path" -d 755
done
check sbin/ubusd -f 755
check bin/ubus -f 755
check etc/passwd -f 644
check etc/group -f 644
