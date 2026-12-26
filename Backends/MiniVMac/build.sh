#!/bin/sh
# Builds libMiniVMac.so from the minivmac submodule here, which stays as it was
# checked out: a copy of it is configured for a Mac Plus, gets the patch in
# patches/ and is compiled with Blue's own files from Emulator/ and
# ../../Common in place of its X11 glue.  Nothing is done when none of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not the emulator's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
name=MiniVMac
. "$top/../../Common/build-steps.sh"
lib=$out/libMiniVMac.so

# A fresh clone does not have the submodule yet.  One that is there is left at
# whatever version it has been moved to.
if [ ! -f "$top/minivmac/setup/tool.c" ]; then
    say "fetching its sources"
    git -C "$top" submodule update --init --progress minivmac || {
        echo "minivmac is missing and could not be fetched" >&2
        exit 1
    }
fi

stamp=$(cd "$top" && { git -C minivmac rev-parse HEAD 2>/dev/null || true
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out/tree" "$out/obj"
say "copying its sources and applying Blue's patches"
cp -a "$top/minivmac/setup" "$top/minivmac/src" "$out/tree/"
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to this minivmac; see README.md" >&2
        exit 1
    }
done

# Mini vMac's own tool writes the configuration headers.
cd "$out/tree"
configure_mac() {
    gcc -o setup_t setup/tool.c &&
    ./setup_t -t lx64 -api xwn -m Plus -hres 1024 -vres 768 -speed 3 \
        -sound 1 -drives 20 -sony-tag 1 -sony-sum 1 -sony-dc42 1 > setup.sh &&
    sh setup.sh
}
say "configuring"
run configure_mac || failed "Configuring"

# The screen's size is chosen when the emulator starts, and video memory is
# as large as its address space allows.
sed -i \
    -e 's/^#define vMacScreenWidth .*/extern int BlueScreenWidth, BlueScreenHeight;\n#define vMacScreenWidth BlueScreenWidth/' \
    -e 's/^#define vMacScreenHeight .*/#define vMacScreenHeight BlueScreenHeight/' \
    cfg/CNFUDALL.h
sed -i 's/^#define kVidMemRAM_Size .*/#define kVidMemRAM_Size 0x00040000/' cfg/CNFUDPIC.h

flags="-O2 -fPIC -fno-strict-aliasing -fwrapv -I$out/tree/cfg -I$out/tree/src -I$top/Emulator -I$common"
compile_core() {
    for f in GLOBGLUE M68KITAB MINEM68K VIAEMDEV IWMEMDEV SCCEMDEV RTCEMDEV \
             ROMEMDEV SCSIEMDV SONYEMDV SCRNEMDV MOUSEMDV KBRDEMDV SNDEMDEV \
             PROGMAIN; do
        echo "src/$f.c"
        gcc $flags -c "src/$f.c" -o "$out/obj/$f.o" || return 1
    done
}
compile_glue() {
    echo "Emulator/glue.c"
    gcc $flags -c "$top/Emulator/glue.c" -o "$out/obj/glue.o" || return 1
    for f in "$top/Emulator/host.cpp" "$top/Emulator/windows.cpp" \
             "$common/BlueEmuAPI.cpp" "$common/BlueDisk.cpp"; do
        echo "$(basename "$f")"
        g++ $flags -Wall -c "$f" -o "$out/obj/$(basename "$f" .cpp).o" || return 1
    done
    echo "linking"
    g++ -shared -Wl,-Bsymbolic -Wl,--no-undefined -o "$lib" "$out"/obj/*.o \
        -lpthread -lasound -lcurl
}
say "compiling"
run compile_core || failed "Compiling"
run compile_glue || failed "Compiling"
echo "$stamp" > "$out/stamp"
