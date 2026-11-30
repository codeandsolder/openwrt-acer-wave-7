#!/bin/sh
# Use actual input and output files: managed compiler wrappers cannot
# distribute a source read from stdin or a discarded object.
# Standalone Kconfig callers (such as scripts/diffconfig.sh) use the
# source tree's staging directory unless make supplied another one.
host_dir=${STAGING_DIR_HOST:-"$PWD/staging_dir/host"}
if [ ! -x "$host_dir/bin/g++" ]; then
	echo n
	exit 0
fi
work=$(mktemp -d "$host_dir/.hostcxx.XXXXXXXX") || {
	echo n
	exit 0
}
trap 'rm -rf -- "$work"' 0
trap 'exit 1' HUP INT TERM
cat > "$work/check.cc" << EOF
#if __clang__
  #if __clang_major__ < $3
    #error "clang too old"
  #endif
#else
  #if __GNUC__ < $1 || (__GNUC__ == $1 && (__GNUC_MINOR__ < $2))
    #error "gcc too old"
  #endif
#endif
EOF
if "$host_dir/bin/g++" -c "$work/check.cc" -o "$work/check.o" >/dev/null 2>&1; then
	echo y
else
	echo n
fi
