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
lib=$out/libprevious.so
source=$top/previous
repository=https://svn.code.sf.net/p/previous/code/trunk
revision=$(cat "$top/upstream.revision")

# Previous is kept in Subversion, so it is exported rather than a submodule.
if [ "$(cat "$source/.revision" 2>/dev/null)" != "$revision" ]; then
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
    exit 0
fi

rm -rf "$out"
mkdir -p "$out"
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
if ! { cmake -S "$out/tree" -B "$out/build" -DBLUE_LIBRARY=1 \
           -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_PCAP=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_Readline=ON \
           -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" &&
       cmake --build "$out/build" -j"${JOBS:-4}" --target previous
     } > "$out/build.log" 2>&1; then
    grep -E "error|undefined|Error" "$out/build.log" | head -20 >&2
    echo "Building Previous failed; see $out/build.log" >&2
    exit 1
fi
cp "$out/build/src/libprevious.so" "$lib"
echo "$stamp" > "$out/stamp"
