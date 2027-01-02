#!/usr/bin/env bash
# Exercise the real cmake.mk expansion, including late overrides used by
# bootstrap tools that must build before the in-tree ccache exists.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cmake" <<'SH'
#!/bin/sh
set -eu
# Nested try_compile projects can initialize launchers from this environment.
test -z "${CMAKE_C_COMPILER_LAUNCHER-}"
test -z "${CMAKE_CXX_COMPILER_LAUNCHER-}"
test -z "${CMAKE_ASM_COMPILER_LAUNCHER-}"
printf '%s\n' "$@"
SH
chmod +x "$tmp/cmake"
cat > "$tmp/Makefile" <<'MAKE'
STAGING_DIR_HOST:=/fixture/host
HOSTCC:=host-cc
HOSTCXX:=host-cxx
HOSTCC_NOCACHE:=host-cc
HOSTCXX_NOCACHE:=host-cxx
TARGET_CC:=target-cc
TARGET_CXX:=target-cxx
TARGET_CC_NOCACHE:=target-cc
TARGET_CXX_NOCACHE:=target-cxx
EXTERNAL_SCCACHE_HOST_CC:=/usr/bin/cc
EXTERNAL_SCCACHE_HOST_CXX:=/usr/bin/c++
include $(ROOT)/include/cmake.mk
ifeq ($(BOOTSTRAP),1)
# Read the exact late launcher assignments from the real bootstrap recipe.
include $(OVERRIDES)
endif
all:
	@printf '%s\n' 'host_c=$(CMAKE_HOST_C_COMPILER)' 'host_cxx=$(CMAKE_HOST_CXX_COMPILER)' 'host_c_launcher=$(CMAKE_HOST_C_COMPILER_LAUNCHER)' 'host_cxx_launcher=$(CMAKE_HOST_CXX_COMPILER_LAUNCHER)' 'target_c_launcher=$(CMAKE_C_COMPILER_LAUNCHER)'
configure:
	$(call Host/Configure/Default)
MAKE
run(){ make -s -f "$tmp/Makefile" ROOT="$root" OVERRIDES="$tmp/overrides.mk" "$@"; }
normal=$(run CONFIG_CCACHE=y)
plain=$(run)
for tool in xxhash ccache; do
    sed -n '/^CMAKE_C_COMPILER_LAUNCHER[[:space:]]*:=/p; /^CMAKE_CXX_COMPILER_LAUNCHER[[:space:]]*:=/p' "$root/tools/$tool/Makefile" > "$tmp/overrides.mk"
    test "$(wc -l < "$tmp/overrides.mk")" = 2
    bootstrap=$(run CONFIG_CCACHE=y BOOTSTRAP=1)
    for name in host_c_launcher host_cxx_launcher; do
        grep -Fxq "$name=/fixture/host/bin/ccache" <<< "$normal"
        grep -Fxq "$name=" <<< "$bootstrap"
        grep -Fxq "$name=" <<< "$plain"
    done
    grep -Fxq 'target_c_launcher=/fixture/host/bin/ccache' <<< "$normal"
    grep -Fxq 'host_c=host-cc' <<< "$bootstrap"
    # External sccache remains the actual compiler command, even for
    # bootstrap recipes. No compiler is executed by this fixture.
    if command -v sccache >/dev/null; then
        for mode in 0 1; do
            managed=$(run CONFIG_EXTERNAL_SCCACHE=y BOOTSTRAP="$mode")
            grep -Fxq "host_c=$(command -v sccache);/usr/bin/cc" <<< "$managed"
            grep -Fxq "host_cxx=$(command -v sccache);/usr/bin/c++" <<< "$managed"
            grep -Fxq 'host_c_launcher=' <<< "$managed"
            grep -Fxq 'host_cxx_launcher=' <<< "$managed"
            args=$(PATH="$tmp:$PATH" CMAKE_C_COMPILER_LAUNCHER=ambient \
                CMAKE_CXX_COMPILER_LAUNCHER=ambient CMAKE_ASM_COMPILER_LAUNCHER=ambient \
                run CONFIG_EXTERNAL_SCCACHE=y BOOTSTRAP="$mode" HOST_BUILD_DIR="$tmp" configure)
            for lang in C CXX ASM; do
                compiler=/usr/bin/cc
                if [[ $lang == CXX ]]; then compiler=/usr/bin/c++; fi
                grep -Fxq -- "-DCMAKE_${lang}_COMPILER=$(command -v sccache);$compiler" <<< "$args"
                grep -Fxq -- "-DCMAKE_${lang}_COMPILER_LAUNCHER=" <<< "$args"
            done
        done
    fi
done
echo WAVE7_CMAKE_BOOTSTRAP_PASS
