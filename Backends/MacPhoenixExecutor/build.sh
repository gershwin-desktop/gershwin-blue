#!/bin/sh
# Builds obj-emulator/libmacphoenixexecutor.so from the mac-phoenix submodule
# beside this backend, which stays as it was checked out: a copy of it gets
# the patches in patches/.  Nothing is done when nothing has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not Executor's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
out=$top/obj-emulator
mp=$top/../MacPhoenix/mac-phoenix
name=MacPhoenixExecutor
. "$top/../../Common/build-steps.sh"
library=$out/libmacphoenixexecutor.so

if [ ! -f "$mp/CMakeLists.txt" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress ../MacPhoenix/mac-phoenix || {
        echo "mac-phoenix is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C "$mp" rev-parse HEAD 2>/dev/null || true
                       cat build.sh skia.sh CMakeLists.txt patches/*.patch \
                           Emulator/* ../../Common/BlueEmu.h \
                           ../../Common/BlueEmuAPI.cpp; } | sha256sum)
if [ -f "$library" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi
mkdir -p "$out"

# High resolution text and controls need Skia, which takes long to come by
# and so is kept from one build to the next.
skia=OFF
say "getting Skia, for drawing at high resolution"
if JOBS="${JOBS:-4}" sh "$top/skia.sh" "$mp" "$out/skia" >"$out/skia.log" 2>&1; then
    skia=ON
else
    tail -20 "$out/skia.log" >&2
    echo "No Skia: building without High DPI" >&2
fi

rm -rf "$out/tree" "$out/build" "$library"
mkdir -p "$out/tree"
say "copying its sources and applying Blue's patches"
(cd "$mp" && tar cf - --exclude=.git CMakeLists.txt cmake executor/CMakeLists.txt \
     executor/cmake executor/core executor/frontends executor/host src/cpu \
     src/common src/ipc) | (cd "$out/tree" && tar xf -)
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this mac-phoenix" >&2
        exit 1
    }
done

say "configuring"
run cmake -S "$top" -B "$out/build" -DCMAKE_BUILD_TYPE=Release \
    -DMACPHOENIX="$out/tree" -DBLUE_COMMON="$top/../../Common" \
    -DEXECUTOR_SKIA=$skia -DSKIA_DIR="$out/skia" || failed "Configuring"
say "compiling"
run cmake --build "$out/build" --target macphoenixexecutor -j"${JOBS:-4}" ||
    failed "Compiling"
cp "$out/build/libmacphoenixexecutor.so" "$library"
echo "$stamp" > "$out/stamp"
