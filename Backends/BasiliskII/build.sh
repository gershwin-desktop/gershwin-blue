#!/bin/sh
# Builds libBasiliskII.so from the macemu submodule here, which stays as it was
# checked out: a copy of its Basilisk II gets the patches in patches/ and
# Blue's own files from Emulator/ and ../../Common.  Nothing is done when none
# of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not the emulator's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
name=BasiliskII
. "$top/../../Common/build-steps.sh"
lib=$out/libBasiliskII.so

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.
if [ ! -f "$top/macemu/BasiliskII/src/Unix/autogen.sh" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress macemu || {
        echo "macemu is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C macemu rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree"
say "copying its sources and applying Blue's patches"
cp -a "$top/macemu/BasiliskII" "$out/tree/"
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this macemu; see README.md" >&2
        exit 1
    }
done

unix=$out/tree/BasiliskII/src/Unix
cp "$top"/Emulator/*.cpp "$top"/Emulator/blue.h "$common"/BlueEmu.h "$common"/BlueEmuAPI.cpp \
    "$common"/BlueDisk.h "$common"/BlueDisk*.cpp "$common"/BlueGuestApps.* "$unix/"
# Blue's own file system access in place of the emulator's.
cp "$common"/BlueMacName.h "$common"/BlueReach.h "$unix/"
rm -f "$unix/extfs_unix.cpp"
cp "$common"/BlueExtfs.cpp "$unix/extfs_unix.cpp"
cd "$unix"
say "configuring"
run env NO_CONFIGURE=1 ./autogen.sh || failed "Configuring"
run ./configure --disable-sdl-video --disable-sdl-audio --with-gtk=no \
    --without-mon --without-esd --with-bincue=no --with-libvhd=no \
    --with-vdeplug=no --disable-vosf --disable-jit-compiler \
    --enable-addressing=direct || failed "Configuring"

# The sources the system decides; Blue's own in place of the X11, sound and
# clipboard drivers.
sys="video_blue.cpp windows_blue.cpp guest_blue.cpp BlueGuestApps.cpp library_blue.cpp
     pause_blue.cpp audio_blue.cpp clip_blue.cpp BlueEmuAPI.cpp BlueDisk.cpp BlueDiskGeneric.cpp
     extfs_unix.cpp serial_unix.cpp ether_unix.cpp Linux/scsi_linux.cpp
     ../dummy/prefs_editor_dummy.cpp main_unix.cpp prefs_unix.cpp"
flags="-g -O2 -fPIC -fno-strict-aliasing -fwrapv -DBLUE_LIBRARY -DBLUE_BASILISK"
say "compiling"
run make -j"${JOBS:-4}" library CXXFLAGS="$flags" CFLAGS="-g -O2 -fPIC -DBLUE_LIBRARY" \
        SYSSRCS="$(echo $sys)" LIBS="-lpthread -lrt -lm -lasound -lX11 -lcurl" || failed "Compiling"
cp libBasiliskII.so "$lib"
echo "$stamp" > "$out/stamp"
