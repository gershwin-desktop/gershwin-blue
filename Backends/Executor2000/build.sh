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
program=$out/executor

# A fresh clone does not have the submodules yet.  Executor that is there is
# left at whatever version it has been moved to.
if [ ! -f "$top/executor/CMakeLists.txt" ]; then
    git -C "$top" submodule update --init executor || {
        echo "Executor is missing and could not be fetched" >&2
        exit 1
    }
fi
if [ ! -f "$top/executor/syn68k/CMakeLists.txt" ] ||
   git -C "$top/executor" submodule status | grep -q '^+'; then
    git -C "$top/executor" submodule update --init --recursive
fi

stamp=$(cd "$top" && { git -C executor rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/*.h Emulator/front/*; } | sha256sum)
if [ -x "$program" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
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

if ! { cmake -S "$out/tree" -B "$out/build" -DCMAKE_BUILD_TYPE=Release \
           -DFRONT_ENDS=blue &&
       cmake --build "$out/build" --target executor-blue -j"${JOBS:-4}"; } \
        > "$out/build.log" 2>&1; then
    grep -E "error|Error" "$out/build.log" | head -20 >&2
    echo "Building Executor failed; see $out/build.log" >&2
    exit 1
fi
cp "$out/build/executor" "$program"
echo "$stamp" > "$out/stamp"
