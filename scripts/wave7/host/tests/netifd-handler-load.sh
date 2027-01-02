#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Pass the host ucode command or the target ucode command under QEMU.
set -euo pipefail
repo=$(cd -- "$(dirname -- "$0")/../../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/handlers"
cp "$repo/package/network/config/netifd/files/lib/netifd/utils.uc" "$work/"
cat >"$work/handlers/mac80211.sh" <<'DUMP'
#!/bin/sh
[ "$#" = 2 ] && [ -z "$1" ] && [ "$2" = dump ] || exit 1
printf '%s\n' 'status message' '{"name":"mac80211"}' '{"name":"another"}'
DUMP
chmod +x "$work/handlers/mac80211.sh"
cat >"$work/check.uc" <<'UCODE'
import { handler_load } from "./utils.uc";
import * as fs from "fs";

let names = [];
fs.open("./missing", "r");
handler_load("./handlers", (script, data) => {
	push(names, script + ":" + data.name);
	// An unrelated lookup in a callback cannot end the current dump.
	fs.open("./missing", "r");
});
if (join(",", names) != "mac80211.sh:mac80211,mac80211.sh:another")
	die("missing handlers: " + join(",", names));
print("PASS netifd driver discovery\n");
UCODE
if [[ $# == 0 ]]; then set -- ucode; fi
cd "$work"
timeout 10 "$@" check.uc
