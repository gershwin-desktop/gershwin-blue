#!/bin/sh
# Builds libDingusPPC.so from the dingusppc submodule here, which stays as it
# was checked out.  A patch in patches/, should one ever be needed, goes onto a
# copy of it.  Only what has changed is compiled again.
set -e
# Called from Blue's GNUmakefile, whose settings are not the emulator's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
src=$top/dingusppc

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.  Its own submodules are not used.
if [ ! -f "$src/CMakeLists.txt" ]; then
    git -C "$top" submodule update --init dingusppc || {
        echo "dingusppc is missing and could not be fetched" >&2
        exit 1
    }
fi

mkdir -p "$out"
if ls "$top"/patches/*.patch >/dev/null 2>&1; then
    stamp=$({ git -C "$src" rev-parse HEAD; cat "$top"/patches/*.patch; } | sha256sum)
    if [ "$(cat "$out/tree.stamp" 2>/dev/null)" != "$stamp" ]; then
        rm -rf "$out/tree"
        cp -a "$src" "$out/tree"
        for p in "$top"/patches/*.patch; do
            patch -s -p1 -d "$out/tree" < "$p" || {
                echo "$p does not apply to this dingusppc; see README.md" >&2
                exit 1
            }
        done
        echo "$stamp" > "$out/tree.stamp"
    fi
    src=$out/tree
fi

if ! make -j"${JOBS:-4}" -f "$top/Emulator/emulator.mk" SRC="$src" OUT="$out" \
        HERE="$top/Emulator" COMMON="$common" > "$out/build.log" 2>&1; then
    grep -E "error|undefined" "$out/build.log" | head -20 >&2
    echo "Building DingusPPC failed; see $out/build.log" >&2
    exit 1
fi
