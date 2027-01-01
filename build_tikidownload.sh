#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$ROOT/TikiDownload.xcodeproj"
PBX="$PROJECT/project.pbxproj"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/TikiDownload-Shared"
OUT="$ROOT/build-output"
mkdir -p "$OUT"

# Run the dependency-free Smart Turbo controller tests before invoking Xcode.
clang -std=c11 -Wall -Wextra -Werror \
  "$ROOT/TikiDownload/SmartHTTP.c" "$ROOT/Tests/smart_http_test.c" \
  -o "$OUT/smart_http_test"
"$OUT/smart_http_test"

# Verify the GoFile multipart stream reads the original file in bounded memory.
swiftc "$ROOT/TikiDownload/DirectUploadStreams.swift" "$ROOT/Tests/direct_upload_stream_test.swift" \
  -o "$OUT/direct_upload_stream_test"
"$OUT/direct_upload_stream_test"

[[ -d "$PROJECT" ]] || { echo "ERROR: No encuentro TikiDownload.xcodeproj"; exit 1; }
[[ -f "$ROOT/TikiDownload/BrowserView.swift" ]] || { echo "ERROR: Falta TikiDownload/BrowserView.swift"; exit 1; }

cp "$PBX" "$PBX.backup.$(date +%Y%m%d-%H%M%S)"

# Reparar referencia: el PBXBuildFile de BrowserView debe apuntar a B...06,
# no al producto TikiDownload.app (B...05).
python3 - "$PBX" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
s=p.read_text()
wrong='A10000000000000000000005 /* BrowserView.swift in Sources */ = {isa = PBXBuildFile; fileRef = B10000000000000000000005 /* BrowserView.swift */; };'
right='A10000000000000000000005 /* BrowserView.swift in Sources */ = {isa = PBXBuildFile; fileRef = B10000000000000000000006 /* BrowserView.swift */; };'
if wrong in s:
    s=s.replace(wrong,right)
if right not in s:
    raise SystemExit("ERROR: No pude validar la referencia de BrowserView.swift")
if 'B10000000000000000000006 /* BrowserView.swift */' not in s:
    raise SystemExit("ERROR: No existe la referencia de archivo BrowserView.swift")
p.write_text(s)
print("OK: referencia de BrowserView.swift corregida y validada.")
PY

BASE="$HOME/Downloads/TIKIDOWLOAD"
# Preserve old caches; bootstrap missing dependencies for a fresh checkout.
if ! command -v cmake >/dev/null; then
  if command -v brew >/dev/null; then brew install cmake
  else
    echo "CMake missing: downloading official macOS universal binary."
    CMAKE_VERSION=3.31.8
    mkdir -p "$ROOT/.build-tools"
    curl --fail --location --retry 3 --proto '=https'       "https://github.com/Kitware/CMake/releases/download/v$CMAKE_VERSION/cmake-$CMAKE_VERSION-macos-universal.tar.gz"       -o "$ROOT/.build-tools/cmake.tar.gz"
    tar -xzf "$ROOT/.build-tools/cmake.tar.gz" -C "$ROOT/.build-tools"
    export PATH="$ROOT/.build-tools/cmake-$CMAKE_VERSION-macos-universal/CMake.app/Contents/bin:$PATH"
  fi
fi
bash "$ROOT/prepare_rust.sh"
for dep in .archive-dependency .torrent-dependency; do
  if [[ "$dep" == .archive-dependency ]]; then
    lib=libarchive.a; version=3.8.11-lzma1-zstd156-lz4-1100-bz2
  else
    lib=libtiki_torrent.a; version=2.0.14/3.5.10/1.86.0/5-rust
  fi
  found=""
  while IFS= read -r candidate; do
    prefix="$(dirname "$(dirname "$candidate")")"
    [[ -f "$prefix/.version" && "$(cat "$prefix/.version")" == "$version" ]] || continue
    if [[ "$dep" == .archive-dependency ]]; then
      [[ -f "$prefix/lib/liblzma.a" && -f "$prefix/lib/libzstd.a" && -f "$prefix/lib/liblz4.a" && -f "$prefix/XZ-COPYING" && -f "$prefix/ZSTD-LICENSE" && -f "$prefix/LZ4-LICENSE" && -f "$prefix/include/archive.h" && -f "$prefix/include/archive_entry.h" && -f "$prefix/COPYING" ]] || continue
    else
      [[ -f "$prefix/lib/libssl.a" && -f "$prefix/lib/libcrypto.a" && -f "$prefix/cacert.pem" && -d "$prefix/licenses" ]] || continue
    fi
    found="$(dirname "$prefix")"; break
  done < <(if [[ -d "$BASE" ]]; then find "$BASE" -type f -path "*/$dep/ios/lib/$lib" -print; fi)
  if [[ -z "$found" ]]; then
    if [[ "$dep" == .archive-dependency ]]; then
      if [[ ! -e "$ROOT/$dep" && -d "$BASE" ]]; then
        old="$(find "$BASE" -type f -path "*/$dep/ios/.version" -print -quit)"
        if [[ -n "$old" ]]; then
          previous="$(dirname "$(dirname "$old")")"
          mkdir -p "$ROOT/$dep"
          for component in libarchive-3.8.11 xz-5.8.1 xz-ios zstd-1.5.6 zstd-ios lz4-1.10.0 lz4-ios; do
            if [[ -d "$previous/$component" ]]; then ln -s "$previous/$component" "$ROOT/$dep/$component"; fi
          done
        fi
      fi
      bash "$ROOT/prepare_archive.sh"
    else
      # Copy reusable source/SSL cache, leaving previous builds untouched.
      if [[ ! -e "$ROOT/$dep" && -d "$BASE" ]]; then
        old="$(find "$BASE" -type f -path "*/$dep/ios/.version" -print -quit)"
        if [[ -n "$old" ]]; then
          previous="$(dirname "$(dirname "$old")")"
          mkdir -p "$ROOT/$dep"
          for component in libtorrent-2.0.14 boost_1_86_0 openssl-3.5.10 openssl-ios-sdkfix; do
            if [[ -d "$previous/$component" ]]; then
              if [[ "$component" == libtorrent-2.0.14 ]]; then
                mkdir -p "$ROOT/$dep/$component"
                cp -R "$previous/$component/." "$ROOT/$dep/$component/"
              else
                ln -s "$previous/$component" "$ROOT/$dep/$component"
              fi
            fi
          done
        fi
      fi
      bash "$ROOT/prepare_torrent.sh"
    fi
    found="$ROOT/$dep"
  fi
  if [[ "$found" != "$ROOT/$dep" ]]; then
    if [[ -e "$ROOT/$dep" || -L "$ROOT/$dep" ]]; then
      mv "$ROOT/$dep" "$ROOT/$dep.backup.$(date +%Y%m%d-%H%M%S)"
    fi
    ln -s "$found" "$ROOT/$dep"
  fi
  echo "Reutilizando: $found"
done

echo "== Limpiando =="
xcodebuild -project "$PROJECT" -scheme TikiDownload -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO clean

echo "== Compilando =="
set -o pipefail
xcodebuild -project "$PROJECT" -scheme TikiDownload -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO build \
  2>&1 | tee "$OUT/TikiDownload_build.log"

APP="$DERIVED/Build/Products/Release-iphoneos/TikiDownload.app"
[[ -d "$APP" ]] || { echo "ERROR: No se generó TikiDownload.app"; exit 1; }

# Validar que iOS exponga Documents en la app Archivos.
cp "$ROOT/.archive-dependency/ios/COPYING" "$APP/libarchive-LICENSE.txt"
cp "$ROOT/.archive-dependency/ios/XZ-COPYING" "$APP/liblzma-LICENSE.txt"
[[ -f "$ROOT/.archive-dependency/ios/ZSTD-LICENSE" ]] && cp "$ROOT/.archive-dependency/ios/ZSTD-LICENSE" "$APP/zstd-LICENSE.txt"
[[ -f "$ROOT/.archive-dependency/ios/LZ4-LICENSE" ]] && cp "$ROOT/.archive-dependency/ios/LZ4-LICENSE" "$APP/lz4-LICENSE.txt"
cp "$ROOT/.torrent-dependency/ios/cacert.pem" "$APP/torrent-cacert.pem"
cp -R "$ROOT/.torrent-dependency/ios/licenses" "$APP/TorrentLicenses"
cp -R "$ROOT/.rust-dependency/licenses" "$APP/RustLicenses"
PLIST="$APP/Info.plist"
 /usr/libexec/PlistBuddy -c "Set :UIFileSharingEnabled true" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :UIFileSharingEnabled bool true" "$PLIST"
 /usr/libexec/PlistBuddy -c "Set :LSSupportsOpeningDocumentsInPlace true" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :LSSupportsOpeningDocumentsInPlace bool true" "$PLIST"
echo "OK: File Sharing y apertura de Documents habilitados."

# Register .torrent and magnet import in the packaged application.
python3 - "$PLIST" <<'PYPLIST'
import plistlib,sys
p=sys.argv[1]
with open(p,"rb") as f: info=plistlib.load(f)
info["CFBundleDocumentTypes"] = info.get("CFBundleDocumentTypes",[]) + [{
    "CFBundleTypeName":"BitTorrent Metadata","CFBundleTypeRole":"Viewer",
    "LSHandlerRank":"Alternate","LSItemContentTypes":["org.bittorrent.torrent"]
}]
info["UTImportedTypeDeclarations"] = info.get("UTImportedTypeDeclarations",[]) + [{
    "UTTypeIdentifier":"org.bittorrent.torrent","UTTypeDescription":"BitTorrent metadata",
    "UTTypeConformsTo":["public.data"],
    "UTTypeTagSpecification":{"public.filename-extension":["torrent"],"public.mime-type":["application/x-bittorrent"]}
}]
info["CFBundleURLTypes"] = info.get("CFBundleURLTypes",[]) + [{
    "CFBundleURLName":"com.tiki.TikiDownload.magnet","CFBundleURLSchemes":["magnet"]
}]
with open(p,"wb") as f: plistlib.dump(info,f)
PYPLIST


EXT="$APP/PlugIns/TikiDownloadLiveActivity.appex"
[[ -d "$EXT" ]] || { echo "ERROR: falta la extensión Live Activity"; exit 1; }
/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionPointIdentifier" "$EXT/Info.plist" | grep -qx 'com.apple.widgetkit-extension'
/usr/libexec/PlistBuddy -c "Print :NSSupportsLiveActivities" "$APP/Info.plist" | grep -qx true
echo "OK: extensión Live Activity incluida y configurada."
rm -f "$OUT/TikiDownload_unsigned.ipa"
rm -rf "$OUT/Payload"
mkdir -p "$OUT/Payload"
cp -R "$APP" "$OUT/Payload/TikiDownload.app"
(cd "$OUT" && /usr/bin/zip -qry TikiDownload_unsigned.ipa Payload)
rm -rf "$OUT/Payload"

echo
echo "BUILD SUCCEEDED"
echo "IPA: $OUT/TikiDownload_unsigned.ipa"
echo "LOG: $OUT/TikiDownload_build.log"
echo "La IPA no está firmada; debes firmarla para instalarla en iPhone."
