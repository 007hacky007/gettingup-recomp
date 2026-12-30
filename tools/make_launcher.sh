#!/bin/bash
# Makes "out/launcher/Getting Up.app": the launcher that sets the game up from
# the player's own disc image and starts it. In it are the runtime, the
# translator and this project's part of the game, compiled, and the texture
# upscaler. No part of the game is, so the app can be given to others.
#
#   tools/apple_deps.sh macos     (once: the libraries, built for macOS 14)
#   tools/make_launcher.sh
#
# Needs Xcode, and CMake, Ninja, llvm@22, glslang and spirv-cross from
# Homebrew, as the Mac build does. GU_JOBS limits the compilers at a time.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
jobs=${GU_JOBS:-$(sysctl -n hw.ncpu)}
build=out/build/macapp prefix=out/apple/prefix-macos dl=out/downloads
app="out/launcher/Getting Up.app"
stage="out/launcher/.new.app"
[ -d "$prefix" ] || { echo "first: tools/apple_deps.sh macos"; exit 1; }

echo "== runtime, translator, port"
cmake --preset macapp > out/make_launcher.log
cmake --build "$build" -j "$jobs" --target recomp_lift gu_port recomp_mss32 recomp_bink \
  recomp_dinput8 recomp_xinput recomp_d3d8 recomp_dbghelp >> out/make_launcher.log
echo "== hdtex, unshield"
cmake -S tools/hdtex -B out/build/hdtex -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 >> out/make_launcher.log
cmake --build out/build/hdtex -j "$jobs" >> out/make_launcher.log
clang -O2 -arch arm64 -mmacosx-version-min=14.0 -Wno-deprecated-declarations -DHAVE_CONFIG_H \
  -I tools/unshield -I third_party/unshield -I third_party/unshield/lib \
  third_party/unshield/lib/*.c third_party/unshield/src/unshield.c -lz -liconv -o out/build/unshield
echo "== launcher"
swift build -c release --package-path launcher --scratch-path out/build/launcher >> out/make_launcher.log

# The upscaler: Real-ESRGAN's ncnn runner and its compact photo model.
fetch() {  # url sha256 file
  mkdir -p "$dl"
  [ -f "$dl/$3" ] || curl -fsSL -o "$dl/$3.part" "$1" && { [ -f "$dl/$3" ] || mv "$dl/$3.part" "$dl/$3"; }
  echo "$2  $dl/$3" | shasum -a 256 -c - > /dev/null || { echo "$dl/$3 is not the expected file"; exit 1; }
}
release=https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0
fetch $release/realesrgan-ncnn-vulkan-20220424-macos.zip \
  e0ad05580abfeb25f8d8fb55aaf7bedf552c375b5b4d9bd3c8d59764d2cc333a realesrgan-macos.zip
fetch $release/realesr-general-x4v3.pth \
  8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292 realesr-general-x4v3.pth

echo "== app"
rm -rf "$stage"
c="$stage/Contents" kit="$stage/Contents/Resources/toolkit"
mkdir -p "$c/MacOS" "$c/Frameworks" "$kit"/{bin,models,port,include/runtime,licenses}
cp "$(swift build -c release --package-path launcher --scratch-path out/build/launcher --show-bin-path)/GettingUp" "$c/MacOS/Getting Up"
cp launcher/Resources/Info.plist "$c/Info.plist"

iconset=out/launcher/AppIcon.iconset
rm -rf "$iconset" && mkdir -p "$iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s launcher/Resources/AppIcon.png --out "$iconset/icon_${s}x${s}.png" > /dev/null
  sips -z $((s * 2)) $((s * 2)) launcher/Resources/AppIcon.png --out "$iconset/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "$iconset" -o "$c/Resources/AppIcon.icns"
cp "$c/Resources/AppIcon.icns" launcher/Resources/game-Info.plist "$kit/"

# Libraries: what the game's app gets too. Only rpaths inside a bundle.
own_rpath() {  # file rpath
  otool -l "$1" | awk '/LC_RPATH/{r=1} r&&/ path /{print $2; r=0}' | while read -r p; do
    install_name_tool -delete_rpath "$p" "$1"
  done
  install_name_tool -add_rpath "$2" "$1" 2> /dev/null
}
for l in audio bink d3d8 d3d9 dbghelp dinput8 gfx hlsl image mss32 runtime x87 xinput; do
  cp "$build/x86recomp/librecomp_$l.dylib" "$c/Frameworks/"
done
cp "$prefix/lib/libSDL3.0.dylib" "$c/Frameworks/"
cp "$build/x86recomp/tools/lifter/recomp_lift" out/build/hdtex/hdtex out/build/unshield "$kit/bin/"
unzip -p "$dl/realesrgan-macos.zip" realesrgan-ncnn-vulkan > out/build/realesrgan-universal
lipo out/build/realesrgan-universal -thin arm64 -output "$kit/bin/realesrgan-ncnn-vulkan"
chmod 755 "$kit/bin/"*
for f in "$c"/Frameworks/*.dylib; do own_rpath "$f" @loader_path; done
own_rpath "$kit/bin/recomp_lift" @loader_path/../../../Frameworks
# Nothing may come from outside the app and the system.
outside=$(otool -L "$c"/Frameworks/*.dylib "$kit"/bin/* "$c/MacOS/Getting Up" | grep '^	' | awk '{print $1}' |
          grep -vE '^(@rpath/lib(recomp_|SDL3\.)|/usr/lib/|/System/)' | sort -u || true)
[ -z "$outside" ] || { echo "links to things outside the app: $outside"; exit 1; }

python3 -I tools/hdtex/convert_model.py "$dl/realesr-general-x4v3.pth" "$kit/models/realesr-general-x4v3"

# What compiling the game's code takes: the flags recomp_add_lifted (x86recomp)
# uses, for this app's oldest macOS, and the headers it includes.
echo "-O2 -g0 -DNDEBUG -std=gnu++20 -arch arm64 -mmacosx-version-min=14.0 -fno-strict-aliasing \
-fnon-call-exceptions -ffp-contract=off -fno-fast-math -fno-omit-frame-pointer \
-mno-omit-leaf-frame-pointer -Wno-everything" > "$kit/cxxflags"
x=vendor/x86recomp/src
cp $x/runtime/lifted_table.cpp "$kit/include/runtime/"
for h in $(clang++ -std=gnu++20 -I $x -MM $x/runtime/lifted_table.cpp | tr -d '\\' | tr ' ' '\n' | grep '\.h$'); do
  h=${h#*"$x/"}
  mkdir -p "$kit/include/$(dirname "$h")"
  cp "$x/$h" "$kit/include/$h"
done
cp "$build"/CMakeFiles/gu_port.dir/src/*.o "$kit/port/"
cp -R symbols manifest "$kit/"
mv "$kit/manifest/modules" "$kit/modules"

cp LICENSE "$kit/licenses/this-project.txt"
cp vendor/x86recomp/LICENSE "$kit/licenses/x86recomp.txt"
cp third_party/unshield/LICENSE "$kit/licenses/unshield.txt"
cp out/apple/src/SDL3-*/LICENSE.txt "$kit/licenses/SDL3.txt"
cp out/apple/src/ffmpeg-*/COPYING.LGPLv2.1 "$kit/licenses/FFmpeg-LGPL-2.1.txt"
cp out/apple/src/glslang/LICENSE.txt "$kit/licenses/glslang.txt"
cp out/apple/src/spirv-cross/LICENSE "$kit/licenses/SPIRV-Cross.txt"
cp out/build/hdtex/_deps/astcenc-src/LICENSE.txt "$kit/licenses/astc-encoder.txt"
cp launcher/Resources/licenses/*.txt "$kit/licenses/"

# Changes when anything the engine is made from does (Places.state).
(cd "$c" && find Frameworks Resources/toolkit/{bin/recomp_lift,cxxflags,include,manifest,modules,port,symbols} -type f |
  LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -c1-20) > out/launcher/version
mv out/launcher/version "$kit/VERSION"

for f in "$c"/Frameworks/*.dylib "$kit"/bin/*; do codesign --force --sign - "$f" 2> /dev/null; done
codesign --force --sign - "$stage"
codesign --verify --deep --strict "$stage"
rm -rf "$app" "$iconset"
mv "$stage" "$app"
du -sh "$app"
