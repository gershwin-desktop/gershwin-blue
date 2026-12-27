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
name=SheepRazor
. "$top/../../Common/build-steps.sh"
lib=$out/libSheepRazor.so

# Without it configure leaves the translator out and says nothing.
command -v file >/dev/null || {
    echo "Building SheepRazor needs the 'file' command" >&2
    exit 1
}

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.
if [ ! -f "$top/SheepRazor/SheepRazor/src/Unix/autogen.sh" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress SheepRazor || {
        echo "SheepRazor is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C SheepRazor rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
say "copying its sources and applying Blue's patches"
cp -a "$top/SheepRazor/BasiliskII" "$top/SheepRazor/SheepRazor" "$out/tree/"
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this SheepRazor; see README.md" >&2
        exit 1
    }
done

unix=$out/tree/SheepRazor/src/Unix
cp "$top"/Emulator/*.cpp "$common"/BlueEmu.h "$common"/BlueEmuAPI.cpp \
    "$common"/BlueDisk.h "$common"/BlueDisk*.cpp "$common"/BlueGuestApps.* \
    "$common"/BlueAppleTalk.h "$common"/BlueAppleTalk.cpp "$unix/"
# Blue's own file system access in place of the emulator's.
cp "$common"/BlueMacName.h "$common"/BlueReach.h "$unix/"
rm -f "$unix/extfs_unix.cpp"
cp "$common"/BlueExtfs.cpp "$unix/extfs_unix.cpp"
cd "$unix"
say "configuring"
run env NO_CONFIGURE=1 ./autogen.sh || failed "Configuring"
run ./configure --disable-sdl-video --disable-sdl-audio --with-gtk=no \
    --without-mon --without-esd || failed "Configuring"

flags="-g -O2 -fPIC -fno-strict-aliasing -fno-strict-overflow -D_REENTRANT -DBLUE_LIBRARY"
# The sources the system decides; Blue's own where there is one.
audio=../dummy/audio_dummy.cpp
[ -f audio_blue.cpp ] && audio=audio_blue.cpp
clip=../dummy/clip_dummy.cpp
[ -f clip_blue.cpp ] && clip=clip_blue.cpp
sys="video_blue.cpp open_blue.cpp BlueGuestApps.cpp links_blue.cpp pause_blue.cpp BlueEmuAPI.cpp BlueDisk.cpp BlueDiskGeneric.cpp
     extfs_unix.cpp ../dummy/prefs_dummy.cpp
     serial_unix.cpp ether_unix.cpp BlueAppleTalk.cpp Linux/scsi_linux.cpp
     ../dummy/prefs_editor_dummy.cpp $audio $clip"
mkdir -p obj
say "compiling"
run make -j"${JOBS:-4}" library CXXFLAGS="$flags" CFLAGS="-g -O2 -fPIC" \
        SYSSRCS="$(echo $sys)" LIBS="-lpthread -lm -lX11 -lasound -lcurl" || failed "Compiling"
cp libSheepRazor.so "$lib"
echo "$stamp" > "$out/stamp"
