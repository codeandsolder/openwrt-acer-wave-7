#!/usr/bin/env bash
set -Eeuo pipefail
cd "$(dirname "$(realpath "$0")")"
source trial-output.sh
fail(){ exit 17; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/first" "$tmp/second" "$tmp/third" "$tmp/fourth"
create_trial_output "$tmp/first" "$tmp/first/harness-verification/a"
create_trial_output "$tmp/first" "$tmp/first/harness-verification/b"
[[ $(stat -c %a "$tmp/first/harness-verification") == 700 &&
   $(stat -c %a "$tmp/first/harness-verification/a") == 700 ]]
reject(){ if (create_trial_output "$@"); then echo "unexpected acceptance: $*" >&2; exit 1; else [[ $? == 17 ]]; fi; }
reject "$tmp/first" "$tmp/first/harness-verification/a"
reject "$tmp/first" "$tmp/first/harness-verification/a/nested"
reject "$tmp/first" "$tmp/second/harness-verification/a"
ln -s "$tmp/first/harness-verification" "$tmp/second/harness-verification"
reject "$tmp/second" "$tmp/second/harness-verification/a"
touch "$tmp/third/harness-verification"
reject "$tmp/third" "$tmp/third/harness-verification/a"
ln -s "$tmp/missing" "$tmp/fourth/harness-verification"
reject "$tmp/fourth" "$tmp/fourth/harness-verification/a"
one=$(contrast_load_output "$tmp/first" "$tmp/second/harness-verification/contrast" a2-spread)
two=$(contrast_load_output "$tmp/first" "$tmp/third/harness-verification/contrast" a2-spread)
[[ "$one" != "$two" && "$one" == "$(contrast_load_output "$tmp/first" "$tmp/second/harness-verification/contrast" a2-spread)" ]]
create_trial_output "$tmp/first" "$one"
create_trial_output "$tmp/first" "$two"
echo TRIAL_OUTPUT_PASS
