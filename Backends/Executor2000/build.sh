#!/bin/sh
# Builds obj-emulator/executor, Executor 2000 with Blue's front end, from the
# submodule here, which stays as it was checked out: a copy of it gets the
# patches in patches/ and Blue's own files from Emulator/.  Nothing is done
# when none of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not Executor's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
out=$top/obj-emulator
name=Executor2000
. "$top/../../Common/build-steps.sh"
program=$out/executor

# A fresh clone does not have the submodules yet.  Executor that is there is
# left at whatever version it has been moved to.
if [ ! -f "$top/executor/CMakeLists.txt" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress executor || {
        echo "Executor is missing and could not be fetched" >&2
        exit 1
    }
fi
if [ ! -f "$top/executor/syn68k/CMakeLists.txt" ] ||
   git -C "$top/executor" submodule status | grep -q '^+'; then
    say "fetching the sources it builds on"
    git -C "$top/executor" submodule update --init --recursive --progress
fi

stamp=$(cd "$top" && { git -C executor rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/*.h Emulator/front/* \
                           Emulator/share/* ../../Common/BlueReach.h \
                           ../../Common/BlueMacName.h; } | sha256sum)
if [ -x "$program" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
say "copying its sources and applying Blue's patches"
(cd "$top/executor" && tar cf - --exclude=.git .) | (cd "$out/tree" && tar xf -)
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this Executor; see README.md" >&2
        exit 1
    }
done
front=$out/tree/src/config/front-ends/blue
mkdir -p "$front"
cp "$top"/Emulator/front/* "$top"/Emulator/blue_shm.h "$front/"
# Blue's file sharing is part of Executor's File Manager.
cp "$top"/Emulator/share/* "$top/../../Common/BlueReach.h" \
    "$top/../../Common/BlueMacName.h" "$out/tree/src/file/localvolume/"

say "configuring"
run cmake -S "$out/tree" -B "$out/build" -DCMAKE_BUILD_TYPE=Release \
    -DFRONT_ENDS=blue || failed "Configuring"
say "compiling"
run cmake --build "$out/build" --target executor-blue -j"${JOBS:-4}" ||
    failed "Compiling"
cp "$out/build/executor" "$program"
echo "$stamp" > "$out/stamp"
