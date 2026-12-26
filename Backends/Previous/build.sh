#!/bin/sh
# Builds libprevious.so from Previous's sources at the revision named in
# upstream.revision.  They are fetched into previous/ here and stay as they
# came: a copy of them gets the patches in patches/ and Blue's own files from
# Emulator/ and ../../Common.  Nothing is done when none of those has changed.
set -e
# Called from Blue's GNUmakefile, whose settings are not Previous's.
unset MAKEFLAGS MFLAGS MAKELEVEL CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS

top=$(cd "$(dirname "$0")" && pwd)
common=$(cd "$top/../../Common" && pwd)
out=$top/obj-emulator
name=Previous
. "$top/../../Common/build-steps.sh"
lib=$out/libprevious.so
source=$top/previous
repository=https://svn.code.sf.net/p/previous/code/trunk
revision=$(cat "$top/upstream.revision")

# Previous is kept in Subversion, so it is exported rather than a submodule.
if [ "$(cat "$source/.revision" 2>/dev/null)" != "$revision" ]; then
    say "fetching its sources, revision $revision (this takes a while)"
    rm -rf "$source" "$source.part"
    svn export -q -r "$revision" "$repository@$revision" "$source.part" || {
        echo "Previous r$revision could not be fetched (is subversion installed?)" >&2
        exit 1
    }
    # The machines' ROMs come with it; Blue asks before it fetches one.
    rm -f "$source.part"/src/*.BIN
    echo "$revision" > "$source.part/.revision"
    mv "$source.part" "$source"
fi

stamp=$(cd "$top" && { echo "$revision"
                       cat build.sh patches/*.patch Emulator/* "$common"/Blue*; } | sha256sum)
if [ -f "$lib" ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
    say "up to date"
    exit 0
fi

rm -rf "$out"
mkdir -p "$out"
say "copying its sources and applying Blue's patches"
cp -a "$source" "$out/tree"
for p in "$top"/patches/*.patch; do
    patch -s -p1 -d "$out/tree" < "$p" || {
        echo "$p does not apply to Previous r$revision; see README.md" >&2
        exit 1
    }
done
mkdir "$out/tree/src/blue"
cp "$top"/Emulator/*.c "$common"/BlueEmu.h "$common"/BlueEmuAPI.cpp "$out/tree/src/blue/"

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
