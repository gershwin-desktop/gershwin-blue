#!/bin/sh
# Prints the directory of the Skia that Executor's High DPI drawing links.
# mac-phoenix pins a prebuilt one (tools/skia/fetch.sh); where that cannot be
# downloaded or there is none for this system, the same revision is built
# here from its sources (this needs git, ninja and python3, and some minutes).
set -e
mp=$1
dest=$2
[ -f "$dest/.complete" ] && { echo "$dest"; exit 0; }
if [ "$(uname -s)" = Linux ] && command -v unzip >/dev/null &&
   bash "$mp/tools/skia/fetch.sh" "" "$dest" >/dev/null; then
    echo "$dest"
    exit 0
fi
echo "no prebuilt Skia; building it from its sources" >&2

src=$dest.src
at() {  # directory, repository, commit
    [ -f "$1/.at-$3" ] && return
    rm -rf "$1"; mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" fetch -q --depth 1 "$2" "$3"
    git -C "$1" checkout -q FETCH_HEAD
    touch "$1/.at-$3"
}
# The revision, and the externals its DEPS pins, of mac-phoenix's build-wasm.sh.
pin() { sed -n "s/^$1=//p" "$mp/tools/skia/build-wasm.sh"; }
at "$src" https://github.com/google/skia.git "$(pin SKIA_COMMIT)" >&2
at "$src/third_party/externals/freetype" \
    https://chromium.googlesource.com/chromium/src/third_party/freetype2.git "$(pin FREETYPE_COMMIT)" >&2
at "$src/third_party/externals/libpng" \
    https://skia.googlesource.com/third_party/libpng.git "$(pin LIBPNG_COMMIT)" >&2
at "$src/third_party/externals/zlib" \
    https://chromium.googlesource.com/chromium/src/third_party/zlib "$(pin ZLIB_COMMIT)" >&2
cd "$src"
[ -x bin/gn ] || python3 bin/fetch-gn >&2

# Core, paths and glyphs from outlines, drawn by the processor; position
# independent, to go into the backend's shared library.
args='is_official_build=true is_component_build=false
skia_enable_tools=false skia_enable_ganesh=false skia_enable_graphite=false
skia_use_gl=false skia_use_vulkan=false skia_use_dawn=false skia_use_egl=false
skia_use_libjpeg_turbo_decode=false skia_use_libjpeg_turbo_encode=false
skia_use_libpng_decode=false skia_use_libpng_encode=false
skia_use_libwebp_decode=false skia_use_libwebp_encode=false
skia_use_wuffs=false skia_use_piex=false skia_use_libavif=false
skia_use_expat=false skia_enable_svg=false skia_enable_skottie=false
skia_enable_pdf=false skia_use_harfbuzz=false skia_use_icu=false
skia_enable_skshaper=false skia_enable_skparagraph=false
skia_use_freetype=true skia_use_system_freetype2=false
skia_use_system_zlib=false skia_use_zlib=false skia_use_system_libpng=false
skia_use_fontconfig=false skia_enable_fontmgr_fontconfig=false
skia_enable_fontmgr_custom_directory=false
skia_enable_fontmgr_custom_embedded=false
skia_enable_fontmgr_custom_empty=true
skia_use_freetype_woff2=false skia_use_freetype_svg=false
extra_cflags=["-fPIC"]'
command -v clang++ >/dev/null || args="$args cc=\"gcc\" cxx=\"g++\""
bin/gn gen out/blue --args="$args" >&2
ninja -C out/blue -j"${JOBS:-4}" skia >&2

case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; *) arch=x64 ;; esac
rm -rf "$dest"
mkdir -p "$dest/out/Release-linux-$arch" "$dest/modules/skcms/src"
cp out/blue/*.a "$dest/out/Release-linux-$arch/"
cp -r include "$dest/include"
cp modules/skcms/*.h "$dest/modules/skcms/"
cp modules/skcms/src/*.h "$dest/modules/skcms/src/"
touch "$dest/.complete"
rm -rf "$src"
echo "$dest"
