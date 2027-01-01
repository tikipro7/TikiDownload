#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION=3.8.11
# Subir esta clave (y version= en build_tikidownload.sh, deben coincidir)
# fuerza recompilar libarchive con los filtros nuevos en la Mac.
KEY="$VERSION-lzma1-zstd156-lz4-1100-bz2"
CACHE="$ROOT/.archive-dependency"
PREFIX="$CACHE/ios"
if [[ -f "$PREFIX/lib/libarchive.a" && -f "$PREFIX/include/archive.h" && -f "$PREFIX/COPYING" && -f "$PREFIX/.version" && "$(cat "$PREFIX/.version")" == "$KEY" && -f "$PREFIX/lib/liblzma.a" && -f "$PREFIX/lib/libzstd.a" && -f "$PREFIX/lib/liblz4.a" && -f "$PREFIX/ZSTD-LICENSE" && -f "$PREFIX/LZ4-LICENSE" ]]; then
  exit 0
fi
mkdir -p "$CACHE"
if ! command -v cmake >/dev/null; then
  echo "Instala CMake antes de compilar: brew install cmake"
  exit 1
fi
SOURCE="$CACHE/libarchive-$VERSION"
if [[ ! -f "$SOURCE/CMakeLists.txt" ]]; then
  curl --fail --location --retry 3 --proto '=https' "https://github.com/libarchive/libarchive/releases/download/v$VERSION/libarchive-$VERSION.tar.gz" -o "$CACHE/source.tar.gz"
  tar -xzf "$CACHE/source.tar.gz" -C "$CACHE"
fi
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
XZ=5.8.1
XZ_SOURCE="$CACHE/xz-$XZ"
XZ_PREFIX="$CACHE/xz-ios"
if [[ ! -f "$XZ_PREFIX/lib/liblzma.a" ]]; then
  if [[ ! -f "$XZ_SOURCE/CMakeLists.txt" ]]; then
    curl --fail --location --retry 3 --proto '=https' "https://github.com/tukaani-project/xz/releases/download/v$XZ/xz-$XZ.tar.gz" -o "$CACHE/xz.tar.gz"
    tar -xzf "$CACHE/xz.tar.gz" -C "$CACHE"
  fi
  cmake -S "$XZ_SOURCE" -B "$CACHE/xz-build"     -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK"     -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0     -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$XZ_PREFIX"     -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF     -DXZ_TOOL_XZ=OFF -DXZ_TOOL_XZDEC=OFF -DXZ_TOOL_LZMADEC=OFF -DXZ_TOOL_LZMAINFO=OFF -DXZ_TOOL_SCRIPTS=OFF
  cmake --build "$CACHE/xz-build" --config Release --target liblzma --parallel 2
  cmake --install "$CACHE/xz-build" --config Release --component liblzma || true
  # CMake component labels differ; locate the verified build output and source headers.
  LZMA_LIB="$(find "$CACHE/xz-build" -name liblzma.a -type f -print -quit)"
  [[ -n "$LZMA_LIB" ]] || { echo "Missing iOS liblzma"; exit 1; }
  mkdir -p "$XZ_PREFIX/lib" "$XZ_PREFIX/include"
  cp "$LZMA_LIB" "$XZ_PREFIX/lib/liblzma.a"
  cp -R "$XZ_SOURCE/src/liblzma/api/." "$XZ_PREFIX/include/"
fi

# zstd estático (filtro .zst / .tar.zst / .tzst). Versión fijada.
ZSTD=1.5.6
ZSTD_SOURCE="$CACHE/zstd-$ZSTD"
ZSTD_PREFIX="$CACHE/zstd-ios"
if [[ ! -f "$ZSTD_PREFIX/lib/libzstd.a" ]]; then
  if [[ ! -f "$ZSTD_SOURCE/build/cmake/CMakeLists.txt" ]]; then
    curl --fail --location --retry 3 --proto '=https' "https://github.com/facebook/zstd/releases/download/v$ZSTD/zstd-$ZSTD.tar.gz" -o "$CACHE/zstd.tar.gz"
    tar -xzf "$CACHE/zstd.tar.gz" -C "$CACHE"
  fi
  cmake -S "$ZSTD_SOURCE/build/cmake" -B "$CACHE/zstd-build" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$ZSTD_PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
    -DZSTD_BUILD_STATIC=ON -DZSTD_BUILD_SHARED=OFF \
    -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_TESTS=OFF -DZSTD_BUILD_CONTRIB=OFF \
    -DZSTD_MULTITHREAD_SUPPORT=OFF
  cmake --build "$CACHE/zstd-build" --config Release --target libzstd_static --parallel 2
  ZSTD_LIB="$(find "$CACHE/zstd-build" -name libzstd.a -type f -print -quit)"
  [[ -n "$ZSTD_LIB" ]] || { echo "Missing iOS libzstd"; exit 1; }
  mkdir -p "$ZSTD_PREFIX/lib" "$ZSTD_PREFIX/include"
  cp "$ZSTD_LIB" "$ZSTD_PREFIX/lib/libzstd.a"
  cp "$ZSTD_SOURCE/lib/zstd.h" "$ZSTD_PREFIX/include/"
  [[ -f "$ZSTD_SOURCE/lib/zstd_errors.h" ]] && cp "$ZSTD_SOURCE/lib/zstd_errors.h" "$ZSTD_PREFIX/include/"
  [[ -f "$ZSTD_SOURCE/lib/zdict.h" ]] && cp "$ZSTD_SOURCE/lib/zdict.h" "$ZSTD_PREFIX/include/"
fi

# lz4 estático (filtro .lz4 / .tar.lz4 / .tlz4). Versión fijada.
LZ4=1.10.0
LZ4_SOURCE="$CACHE/lz4-$LZ4"
LZ4_PREFIX="$CACHE/lz4-ios"
if [[ ! -f "$LZ4_PREFIX/lib/liblz4.a" ]]; then
  if [[ ! -f "$LZ4_SOURCE/build/cmake/CMakeLists.txt" ]]; then
    curl --fail --location --retry 3 --proto '=https' "https://github.com/lz4/lz4/releases/download/v$LZ4/lz4-$LZ4.tar.gz" -o "$CACHE/lz4.tar.gz"
    tar -xzf "$CACHE/lz4.tar.gz" -C "$CACHE"
  fi
  cmake -S "$LZ4_SOURCE/build/cmake" -B "$CACHE/lz4-build" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$LZ4_PREFIX" \
    -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DLZ4_BUILD_CLI=OFF
  cmake --build "$CACHE/lz4-build" --config Release --target lz4_static --parallel 2
  LZ4_LIB="$(find "$CACHE/lz4-build" -name liblz4.a -type f -print -quit)"
  [[ -n "$LZ4_LIB" ]] || { echo "Missing iOS liblz4"; exit 1; }
  mkdir -p "$LZ4_PREFIX/lib" "$LZ4_PREFIX/include"
  cp "$LZ4_LIB" "$LZ4_PREFIX/lib/liblz4.a"
  cp "$LZ4_SOURCE/lib/lz4.h" "$LZ4_SOURCE/lib/lz4frame.h" "$LZ4_SOURCE/lib/lz4hc.h" "$LZ4_PREFIX/include/"
fi

# Directorio de build nuevo: la caché de build-lzma traía ZSTD/LZ4/BZip2 en OFF.
# BZip2 sale del SDK de iOS (libbz2.tbd + bzlib.h); el enlace final usa -lbz2.
# HAVE_LIBZSTD y compañía se pre-siembran: CHECK_FUNCTION_EXISTS enlaza un
# ejecutable de prueba y en cross-compile iOS puede fallar aunque la lib sirva;
# las tres funciones existen en zstd 1.5.6. Abajo se verifica config.h igual.
cmake -S "$SOURCE" -B "$CACHE/build-full" \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$SDK" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DBUILD_SHARED_LIBS=OFF -DENABLE_TEST=OFF -DENABLE_TAR=OFF \
  -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_UNZIP=OFF \
  -DENABLE_OPENSSL=OFF -DENABLE_MBEDTLS=OFF -DENABLE_NETTLE=OFF \
  -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_LZMA=ON -DLIBLZMA_LIBRARY="$XZ_PREFIX/lib/liblzma.a" -DLIBLZMA_INCLUDE_DIR="$XZ_PREFIX/include" \
  -DENABLE_ZSTD=ON -DZSTD_LIBRARY="$ZSTD_PREFIX/lib/libzstd.a" -DZSTD_INCLUDE_DIR="$ZSTD_PREFIX/include" \
  -DHAVE_LIBZSTD=1 -DHAVE_ZSTD_compressStream=1 -DHAVE_ZSTD_minCLevel=1 \
  -DENABLE_LZ4=ON -DLZ4_LIBRARY="$LZ4_PREFIX/lib/liblz4.a" -DLZ4_INCLUDE_DIR="$LZ4_PREFIX/include" \
  -DENABLE_BZip2=ON -DBZIP2_LIBRARY="$SDK/usr/lib/libbz2.tbd" -DBZIP2_INCLUDE_DIR="$SDK/usr/include" \
  -DENABLE_ICONV=OFF -DENABLE_ACL=OFF -DENABLE_XATTR=OFF \
  -DENABLE_ZLIB=ON -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
# Falla en voz alta si algún filtro quedó fuera: mejor eso que una app que
# dice soportar .zst/.lz4/.bz2 y no los abre.
CONFIG_H="$(find "$CACHE/build-full" -name config.h -type f -print -quit)"
[[ -n "$CONFIG_H" ]] || { echo "No se encontró config.h de libarchive"; exit 1; }
for macro in HAVE_LIBZSTD HAVE_LIBLZ4 HAVE_LIBBZ2; do
  grep -q "^#define $macro 1" "$CONFIG_H" || { echo "libarchive quedó sin $macro: revisa el log de cmake"; exit 1; }
done
cmake --build "$CACHE/build-full" --config Release --target archive_static --parallel "$(sysctl -n hw.ncpu)"
mkdir -p "$PREFIX/lib" "$PREFIX/include"
LIB="$(find "$CACHE/build-full" -name libarchive.a -type f -print -quit)"
[[ -n "$LIB" ]] || { echo "No se encontró libarchive.a"; exit 1; }
cp "$LIB" "$PREFIX/lib/libarchive.a"
cp "$SOURCE/libarchive/archive.h" "$SOURCE/libarchive/archive_entry.h" "$PREFIX/include/"
cp "$SOURCE/COPYING" "$PREFIX/COPYING"
cp "$XZ_PREFIX/lib/liblzma.a" "$PREFIX/lib/"
cp "$XZ_SOURCE/COPYING" "$PREFIX/XZ-COPYING"
cp "$ZSTD_PREFIX/lib/libzstd.a" "$PREFIX/lib/"
cp "$LZ4_PREFIX/lib/liblz4.a" "$PREFIX/lib/"
if [[ -f "$ZSTD_SOURCE/LICENSE" ]]; then cp "$ZSTD_SOURCE/LICENSE" "$PREFIX/ZSTD-LICENSE";
elif [[ -f "$ZSTD_SOURCE/COPYING" ]]; then cp "$ZSTD_SOURCE/COPYING" "$PREFIX/ZSTD-LICENSE";
else echo "Falta la licencia de zstd"; exit 1; fi
if [[ -f "$LZ4_SOURCE/LICENSE" ]]; then cp "$LZ4_SOURCE/LICENSE" "$PREFIX/LZ4-LICENSE";
elif [[ -f "$LZ4_SOURCE/lib/LICENSE" ]]; then cp "$LZ4_SOURCE/lib/LICENSE" "$PREFIX/LZ4-LICENSE";
else echo "Falta la licencia de lz4"; exit 1; fi
echo "$KEY" > "$PREFIX/.version"
