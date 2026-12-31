#!/bin/sh
# Builds obj-emulator/libmacphoenix.so from the mac-phoenix submodule here,
# which stays as it was checked out: a copy of it gets the patches in
# patches/.  Blue's drivers for Basilisk II are built into it.  Nothing is done
# when none of this has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not the emulator's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
basilisk=$(cd "$top/../BasiliskII/Emulator" && pwd)
out=$top/obj-emulator
mp=$top/mac-phoenix
name=MacPhoenix
. "$common/build-steps.sh"
library=$out/libmacphoenix.so

if [ ! -f "$mp/CMakeLists.txt" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress mac-phoenix || {
        echo "mac-phoenix is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C "$mp" rev-parse HEAD 2>/dev/null || true
                       cat build.sh CMakeLists.txt patches/*.patch Emulator/* \
                           shim/Qt6* shim/include/* "$basilisk"/* \
                           "$common"/Blue*; } | sha256sum)
if [ -f "$library" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
say "copying its sources and applying Blue's patches"
(cd "$mp" && tar cf - src) | (cd "$out/tree" && tar xf -)
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this mac-phoenix" >&2
        exit 1
    }
done

say "configuring"
run cmake -S "$top" -B "$out/build" -DCMAKE_BUILD_TYPE=Release \
    -DMACPHOENIX="$out/tree" -DBLUE_COMMON="$common" \
    -DBLUE_BASILISK="$basilisk" || failed "Configuring"
say "compiling"
run cmake --build "$out/build" --target macphoenix -j"${JOBS:-4}" ||
    failed "Compiling"
cp "$out/build/libmacphoenix.so" "$library"
echo "$stamp" > "$out/stamp"
