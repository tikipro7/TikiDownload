#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/output" "$TMP/mismatch" "$TMP/preview"
python3 - "$TMP" <<'PY'
import sys,zipfile
with zipfile.ZipFile(sys.argv[1]+'/sample.ipa','w',compression=zipfile.ZIP_DEFLATED) as z:
    z.writestr('folder/unwanted.txt','should not extract')
    z.writestr('../escape.txt','unsafe')
    z.writestr('folder/wanted.txt','wanted')
    z.writestr('other.txt','should not extract')
PY
if command -v pkg-config >/dev/null && pkg-config --exists libarchive; then
  read -r -a FLAGS <<< "$(pkg-config --cflags --libs libarchive)"
elif [[ "$(uname -s)" == Darwin ]]; then FLAGS=(-larchive)
else echo "libarchive headers required"; exit 1; fi
"${CC:-cc}" -D_XOPEN_SOURCE=700 -D_POSIX_C_SOURCE=200809L -std=c11 -Wall -Wextra -Werror \
 "$ROOT/TikiDownload/ArchiveBridge.c" "$ROOT/Tests/archive_explorer_test.c" "${FLAGS[@]}" -o "$TMP/test"
"$TMP/test" "$TMP/sample.ipa" "$TMP/output" "$TMP/mismatch" "$TMP/preview"
[[ "$(cat "$TMP/output/folder/wanted.txt")" == wanted ]]
[[ ! -e "$TMP/output/folder/unwanted.txt" && ! -e "$TMP/output/other.txt" && ! -e "$TMP/escape.txt" ]]
[[ -z "$(find "$TMP/mismatch" -type f -print)" ]]
[[ "$(cat "$TMP/preview/folder/wanted.txt")" == wanted ]]
echo "Only requested file was written"
