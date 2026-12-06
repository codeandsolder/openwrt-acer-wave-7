#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Kbuild's Rust availability check requires an executable path.
set -eu
dir=${0%/*}
IFS= read -r cache < "$dir/kernel-cache.command"
exec "$cache" "$dir/rustc" "$@"
