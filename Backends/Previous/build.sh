#!/bin/sh
# Builds libprevious.so from the previous submodule here, which stays as it was
# checked out: a copy of it gets the patches in patches/ and Blue's own files
# from Emulator/ and ../../Common.  Nothing is done when none of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not Previous's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
name=Previous
. "$top/../../Common/build-steps.sh"
lib=$out/libprevious.so

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.
if [ ! -e "$top/previous/.git" ]; then
    say "fetching its sources"
    # Blue used to export them from Subversion into the same folder.
    [ ! -f "$top/previous/.revision" ] || rm -rf "$top/previous"
    git -C "$top" submodule update --init --progress previous || {
        echo "Previous is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C previous rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out"
say "copying its sources and applying Blue's patches"
cp -a "$top/previous" "$out/tree"
# The machines' ROMs come with it; Blue asks before it fetches one.
rm -f "$out/tree/.git" "$out"/tree/src/*.BIN
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this Previous; see README.md" >&2
        exit 1
    }
done
mkdir "$out/tree/src/blue"
cp "$top"/Emulator/*.c "$common"/BlueEmu.h "$common"/BlueEmuAPI.cpp \
    "$common"/BlueReach.h "$out/tree/src/blue/"

flags="-fPIC -DBLUE_LIBRARY"
say "configuring"
run cmake -S "$out/tree" -B "$out/build" -DBLUE_LIBRARY=1 \
           -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_PCAP=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_Readline=ON \
           -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" || failed "Configuring"
say "compiling"
run cmake --build "$out/build" -j"${JOBS:-4}" --target previous ||
    failed "Compiling"
cp "$out/build/src/libprevious.so" "$lib"
echo "$stamp" > "$out/stamp"
