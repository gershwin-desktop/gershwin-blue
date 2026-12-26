#!/bin/sh
# Builds libSheepRazor.so from the SheepRazor submodule here, which stays as it
# was checked out: a copy of it gets the patches in patches/ and Blue's own
# files from Emulator/ and ../../Common.  Nothing is done when none of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not SheepRazor's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
lib=$out/libSheepRazor.so

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.
if [ ! -f "$top/SheepRazor/SheepRazor/src/Unix/autogen.sh" ]; then
    git -C "$top" submodule update --init SheepRazor || {
        echo "SheepRazor is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C SheepRazor rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
cp -a "$top/SheepRazor/BasiliskII" "$top/SheepRazor/SheepRazor" "$out/tree/"
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this SheepRazor; see README.md" >&2
        exit 1
    }
done

unix=$out/tree/SheepRazor/src/Unix
cp "$top"/Emulator/*.cpp "$common"/BlueEmu.h "$common"/BlueEmuAPI.cpp \
    "$common"/BlueDisk.h "$common"/BlueDisk*.cpp "$unix/"
cd "$unix"
NO_CONFIGURE=1 ./autogen.sh > "$out/build.log" 2>&1
./configure --disable-sdl-video --disable-sdl-audio --with-gtk=no \
    --without-mon --without-esd --disable-jit >> "$out/build.log" 2>&1

flags="-g -O2 -fPIC -fno-strict-aliasing -fno-strict-overflow -D_REENTRANT -DBLUE_LIBRARY"
# The sources the system decides; Blue's own where there is one.
audio=../dummy/audio_dummy.cpp
[ -f audio_blue.cpp ] && audio=audio_blue.cpp
clip=../dummy/clip_dummy.cpp
[ -f clip_blue.cpp ] && clip=clip_blue.cpp
sys="video_blue.cpp open_blue.cpp pause_blue.cpp BlueEmuAPI.cpp BlueDisk.cpp BlueDiskGeneric.cpp
     extfs_unix.cpp ../dummy/prefs_dummy.cpp
     serial_unix.cpp ether_unix.cpp Linux/scsi_linux.cpp
     ../dummy/prefs_editor_dummy.cpp $audio $clip"
mkdir -p obj
if ! make -j"${JOBS:-4}" library CXXFLAGS="$flags" CFLAGS="-g -O2 -fPIC" \
        SYSSRCS="$(echo $sys)" LIBS="-lpthread -lm -lX11 -lasound -lcurl" >> "$out/build.log" 2>&1; then
    grep -E "error|undefined" "$out/build.log" | head -20 >&2
    echo "Building SheepRazor failed; see $out/build.log" >&2
    exit 1
fi
cp libSheepRazor.so "$lib"
echo "$stamp" > "$out/stamp"
