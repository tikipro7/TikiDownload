#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
PROJECT="$ROOT/TikiDownload.xcodeproj"
PBX="$PROJECT/project.pbxproj"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/TikiDownload-Fixed"
OUT="$ROOT/build-output"
mkdir -p "$OUT"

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
PLIST="$APP/Info.plist"
 /usr/libexec/PlistBuddy -c "Set :UIFileSharingEnabled true" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :UIFileSharingEnabled bool true" "$PLIST"
 /usr/libexec/PlistBuddy -c "Set :LSSupportsOpeningDocumentsInPlace true" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :LSSupportsOpeningDocumentsInPlace bool true" "$PLIST"
echo "OK: File Sharing y apertura de Documents habilitados."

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
