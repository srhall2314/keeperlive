#!/bin/bash
# Fetches transcribe.cpp's source at a pinned commit and compiles it into
# Vendor/transcribe.cpp/bindings/swift/build-apple/TranscribeCpp.xcframework, where its own Swift package looks for it.
#
# It needs only Xcode: upstream's script (scripts/ci/build_xcframework.sh) uses CMake, and this one makes the same
# macOS arm64 build (Metal on, OpenMP off, static ggml inside one dynamic framework) with clang directly.
# The source lists come from upstream's CMakeLists.txt files, so check them when the pin moves.
set -euo pipefail

REPO=https://github.com/handy-computer/transcribe.cpp
TAG=v0.6.0
COMMIT=fcdf11ce393741db1bf7a84c9d3b6d74c6684866
GGML_VERSION=1.1.0
MIN=14.4

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Vendor/transcribe.cpp"
OBJ="$ROOT/build/speech-library"
OUT="$SRC/bindings/swift/build-apple/TranscribeCpp.xcframework"

if [ ! -d "$SRC/.git" ]; then
  mkdir -p "$ROOT/Vendor"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$REPO" "$SRC" 2>/dev/null
fi
have="$(git -C "$SRC" rev-parse HEAD)"
[ "$have" = "$COMMIT" ] || { echo "Vendor/transcribe.cpp is at $have, not the pinned $COMMIT" >&2; exit 1; }

if [ -d "$OUT" ] && [ "${1:-}" != "--force" ]; then echo "already built: $OUT"; exit 0; fi

rm -rf "$OBJ" "$OUT"
mkdir -p "$OBJ/gen" "$OBJ/o" "$(dirname "$OUT")"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
G="$SRC/ggml/src"
sed -e "s/@GGML_VERSION@/$GGML_VERSION/g" -e "s/@GGML_BUILD_COMMIT@/unknown/g" \
  -e "s/@GGML_VERSION_MAJOR@/$(cut -d. -f1 <<< $GGML_VERSION)/" -e "s/@GGML_VERSION_MINOR@/$(cut -d. -f2 <<< $GGML_VERSION)/" \
  -e "s/@GGML_VERSION_PATCH@/$(cut -d. -f3 <<< $GGML_VERSION)/" "$G/ggml-version.h.in" > "$OBJ/gen/ggml-version.h"
if grep -q '@[A-Z_]*@' "$OBJ/gen/ggml-version.h"; then echo "ggml-version.h.in has a value this script doesn't fill in" >&2; exit 1; fi

COMMON=(-arch arm64 -isysroot "$SDK" "-mmacosx-version-min=$MIN" -O3 -DNDEBUG -fPIC -fvisibility=hidden -w "-ffile-prefix-map=$ROOT/=")
CC=("${COMMON[@]}" -std=gnu11)
CXX=("${COMMON[@]}" -std=c++17 -fvisibility-inlines-hidden)
GGML=(-I"$SRC/ggml/include" -I"$G" -I"$G/ggml-cpu" -I"$G/ggml-metal" -I"$OBJ/gen"
      -DGGML_SCHED_MAX_COPIES=4 -D_XOPEN_SOURCE=600 -D_DARWIN_C_SOURCE)
CPU=(-DGGML_USE_ACCELERATE -DACCELERATE_NEW_LAPACK -DACCELERATE_LAPACK_ILP64 -DGGML_USE_LLAMAFILE)

JOBS="$OBJ/jobs"; : > "$JOBS"
# one compile per line: object, then the whole command, NUL-free and shell-quoted
add() { # source, flags...
  local src="$1"; shift
  local o="$OBJ/o/$(printf '%s' "${src#"$SRC"/}" | tr '/ ' '__').o"
  local cc=(xcrun clang "${CC[@]}")
  case "$src" in *.cpp) cc=(xcrun clang++ "${CXX[@]}");; *.s) cc=(xcrun clang -arch arm64 "-mmacosx-version-min=$MIN" -isysroot "$SDK");; esac
  printf '%q ' "${cc[@]}" "$@" -c "$src" -o "$o" >> "$JOBS"; printf '\n' >> "$JOBS"
}

for f in ggml.c ggml.cpp ggml-alloc.c ggml-backend.cpp ggml-backend-meta.cpp ggml-opt.cpp ggml-threading.cpp ggml-quants.c gguf.cpp; do
  add "$G/$f" "${GGML[@]}"
done
for f in ggml-backend-dl.cpp ggml-backend-reg.cpp; do add "$G/$f" "${GGML[@]}" -DGGML_USE_CPU -DGGML_USE_METAL; done
for f in ggml-cpu.c ggml-cpu.cpp repack.cpp hbm.cpp quants.c traits.cpp amx/amx.cpp amx/mmq.cpp tiled/tiled.cpp tiled/tiled-kernel.cpp \
         binary-ops.cpp unary-ops.cpp vec.cpp ops.cpp llamafile/sgemm.cpp arch/arm/quants.c arch/arm/repack.cpp; do
  add "$G/ggml-cpu/$f" "${GGML[@]}" "${CPU[@]}"
done
for f in ggml-metal.cpp ggml-metal-device.m ggml-metal-device.cpp ggml-metal-common.cpp ggml-metal-context.m ggml-metal-fusion.cpp ggml-metal-ops.cpp ggml-metal-tuning.cpp; do
  add "$G/ggml-metal/$f" "${GGML[@]}" -DGGML_METAL_EMBED_LIBRARY
done

# the GPU programs, embedded as text (upstream: ggml-metal/CMakeLists.txt, GGML_METAL_EMBED_LIBRARY)
K="$G/ggml-metal/kernels"
kernels="$(sed -n '/set(METALLIB_KERNEL_SOURCES/,/)/p' "$G/ggml-metal/CMakeLists.txt" | grep -o 'kernels/[a-z0-9_]*\.metal')"
for k in $kernels; do
  kind="$(basename "$k" .metal)"; f="$K/$kind.metal"; e="$OBJ/gen/embed-$kind.metal"; s="$OBJ/gen/embed-$kind.s"
  heads=("$K/common.h")
  grep -q '#include "dequantize\.h"' "$f" && heads+=("$K/dequantize.h")
  grep -q '#include "quantize\.h"' "$f" && heads+=("$K/quantize.h")
  grep -q '#include "fa_common\.metal"' "$f" && heads+=("$K/fa_common.metal")
  grep -q '#include "fa_vec_common\.metal"' "$f" && heads+=("$K/fa_vec_common.metal")
  cat "${heads[@]}" "$f" \
    | sed -e '/#include "common.h"/d' -e '/#include "dequantize.h"/d' -e '/#include "quantize.h"/d' \
          -e '/#include "fa_common.metal"/d' -e '/#include "fa_vec_common.metal"/d' -e '/#pragma once/d' \
    | sed -e "/__embed_ggml-common.h__/r $G/ggml-common.h" -e '/__embed_ggml-common.h__/d' \
    | sed -e "/#include \"ggml-metal-impl.h\"/r $G/ggml-metal/ggml-metal-impl.h" -e '/#include "ggml-metal-impl.h"/d' > "$e"
  { echo '.section __DATA,__ggml_metallib'
    echo ".globl _ggml_metallib_${kind}_start"; echo "_ggml_metallib_${kind}_start:"; echo ".incbin \"$e\""
    echo ".globl _ggml_metallib_${kind}_end"; echo "_ggml_metallib_${kind}_end:"; } > "$s"
  add "$s"
done

T=(-I"$SRC/include" -I"$SRC/src" -I"$SRC/ggml/include" -DTRANSCRIBE_BUILD "-DTRANSCRIBE_COMMIT=\"${COMMIT:0:7}\"" -DTRANSCRIBE_HAS_METAL=1
   -DTRANSCRIBE_STATIC -DTRANSCRIBE_HAS_BLAS=1 -DMINIZ_NO_INFLATE_APIS -DMINIZ_NO_STDIO -DMINIZ_NO_TIME -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES)
sources="$(sed -n '/^add_library(transcribe$/,/^)/p' "$SRC/src/CMakeLists.txt" | grep -oE '^ +[A-Za-z0-9_/.-]+\.(cpp|c)$' | tr -d ' ')"
for f in $sources; do
  extra=(); [ "$f" = arch/nemotron3_diar/stream.cpp ] && extra=(-ffp-contract=off)
  add "$SRC/src/$f" "${T[@]}" ${extra[@]+"${extra[@]}"}
done

echo "compiling $(wc -l < "$JOBS" | tr -d ' ') files"
tr '\n' '\0' < "$JOBS" | xargs -0 -P "$(sysctl -n hw.ncpu)" -n 1 bash -c 'eval "$1"' _

FW="$OBJ/CTranscribe.framework"
mkdir -p "$FW/Versions/A/Headers" "$FW/Versions/A/Modules" "$FW/Versions/A/Resources"
ln -s A "$FW/Versions/Current"
for d in Headers Modules Resources CTranscribe; do ln -s "Versions/Current/$d" "$FW/$d"; done
xcrun clang++ -dynamiclib -arch arm64 -isysroot "$SDK" "-mmacosx-version-min=$MIN" "$OBJ"/o/*.o \
  -framework Foundation -framework Metal -framework MetalKit -framework Accelerate \
  -install_name @rpath/CTranscribe.framework/Versions/A/CTranscribe -o "$FW/Versions/A/CTranscribe"
cp "$SRC/include/transcribe.h" "$SRC"/include/transcribe/*.h "$FW/Versions/A/Headers/"
sed -i '' 's|#include "transcribe/|#include "|g' "$FW"/Versions/A/Headers/*.h
{ echo 'framework module CTranscribe {'
  for h in "$FW"/Versions/A/Headers/*.h; do echo "    header \"$(basename "$h")\""; done
  echo '    export *'; echo '}'; } > "$FW/Versions/A/Modules/module.modulemap"
cat > "$FW/Versions/A/Resources/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CTranscribe</string>
<key>CFBundleIdentifier</key><string>com.transcribe.CTranscribe</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>CTranscribe</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>${TAG#v}</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>$MIN</string>
</dict></plist>
P
codesign --force --sign - "$FW"
xcodebuild -create-xcframework -framework "$FW" -output "$OUT" | tail -1
