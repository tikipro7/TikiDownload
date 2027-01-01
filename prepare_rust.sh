#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export PATH="$HOME/.cargo/bin:$PATH"
# Toolchain installation is only needed on a fresh Mac; existing rustup is reused.
if ! command -v rustup >/dev/null; then
  curl --fail --proto '=https' --tlsv1.2 --retry 3 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain stable
fi
if ! rustup run stable rustc --version >/dev/null 2>&1; then
  rustup toolchain install stable --profile minimal
fi
# One shared cache for all TikiDownload releases. Source fingerprint separates
# incompatible core changes; the Cargo target directory is shared.
CACHE="${TIKI_RUST_CACHE:-$HOME/Downloads/TIKIDOWLOAD/.tiki-rust-cache}"
mkdir -p "$CACHE"
CACHE="$(cd "$CACHE" && pwd)"

# Keep a stable manifest path for Cargo fingerprints across app releases.
KEY="$(python3 - "$ROOT/RustCore" <<'PYKEY'
import hashlib, pathlib, sys
root=pathlib.Path(sys.argv[1])
h=hashlib.sha256()
for path in sorted([root/'Cargo.toml']+list((root/'src').rglob('*.rs'))+list(root.glob('Cargo.lock'))):
    h.update(str(path.relative_to(root)).encode()+b'\0'+path.read_bytes())
print(h.hexdigest())
PYKEY
)"
export CARGO_TARGET_DIR="$CACHE/target/$KEY"
CORE="$CACHE/sources/$KEY"
mkdir -p "$CORE"
[[ -f "$CORE/Cargo.toml" ]] || cp "$ROOT/RustCore/Cargo.toml" "$CORE/Cargo.toml"
mkdir -p "$CORE/src"
if [[ ! -f "$CORE/src/lib.rs" ]]; then cp -R "$ROOT/RustCore/src/." "$CORE/src/"; fi
if [[ -f "$ROOT/RustCore/Cargo.lock" && ! -f "$CORE/Cargo.lock" ]]; then cp "$ROOT/RustCore/Cargo.lock" "$CORE/Cargo.lock"; fi
MANIFEST="$CORE/Cargo.toml"
if [[ ! -f "$CORE/Cargo.lock" ]]; then
  cargo +stable generate-lockfile --manifest-path "$MANIFEST"
fi
rustup target add --toolchain stable aarch64-apple-ios
if [[ "${TIKI_RUST_TESTS:-0}" == 1 ]]; then
  cargo +stable test --manifest-path "$MANIFEST" --locked
  cargo +stable build --manifest-path "$MANIFEST" --release --locked
  if printf '#include <archive.h>\n' | xcrun --sdk macosx clang -x c -fsyntax-only - >/dev/null 2>&1; then
    TD_RUST_LIB="$CARGO_TARGET_DIR/release/libtiki_core.a" bash "$ROOT/Tests/archive_stream_test.sh"
    bash "$ROOT/Tests/archive_explorer_test.sh"
  fi
fi
export IPHONEOS_DEPLOYMENT_TARGET=16.0
SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)" cargo +stable build --manifest-path "$MANIFEST" --locked --release --target aarch64-apple-ios
DEST="$CACHE/products/$KEY"
mkdir -p "$DEST/iphoneos"
ln -sfn "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libtiki_core.a" "$DEST/iphoneos/libtiki_core.a"
if [[ "${TIKI_RUST_SIMULATOR:-0}" == 1 ]]; then
  rustup target add --toolchain stable aarch64-apple-ios-sim x86_64-apple-ios
  for target in aarch64-apple-ios-sim x86_64-apple-ios; do
    SDKROOT="$(xcrun --sdk iphonesimulator --show-sdk-path)" cargo +stable build --manifest-path "$MANIFEST" --locked --release --target "$target"
  done
  mkdir -p "$DEST/iphonesimulator"
  xcrun lipo -create "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libtiki_core.a" \
    "$CARGO_TARGET_DIR/x86_64-apple-ios/release/libtiki_core.a" -output "$DEST/iphonesimulator/libtiki_core.a"
fi
# Never remove a previous local dependency folder automatically.
LOCAL="$ROOT/.rust-dependency"
if [[ -L "$LOCAL" ]]; then
  if [[ "$(readlink "$LOCAL")" != "$DEST" ]]; then ln -sfn "$DEST" "$LOCAL"; fi
elif [[ -e "$LOCAL" ]]; then
  mv "$LOCAL" "$LOCAL.backup.$(date +%Y%m%d-%H%M%S)"
  ln -s "$DEST" "$LOCAL"
else
  ln -s "$DEST" "$LOCAL"
fi
echo "Rust cache: $CACHE"
# Package dependency notices with the IPA when distributed.
cargo +stable metadata --manifest-path "$MANIFEST" --locked --format-version 1 > "$DEST/metadata.json"
python3 - "$DEST" <<'PYLICENSE'
import json, pathlib, shutil, sys
root=pathlib.Path(sys.argv[1])
dest=root/"licenses"
dest.mkdir(exist_ok=True)
for package in json.loads((root/"metadata.json").read_text())["packages"]:
    if package.get("source") is None: continue
    target=dest/(package["name"]+"-"+package["version"])
    target.mkdir(exist_ok=True)
    for f in pathlib.Path(package["manifest_path"]).parent.iterdir():
        if f.is_file() and (f.name.upper().startswith(("LICENSE","COPYING","NOTICE"))):
            shutil.copy2(f,target/f.name)
PYLICENSE
xcrun lipo -info "$DEST/iphoneos/libtiki_core.a"
if [[ "${TIKI_RUST_SIMULATOR:-0}" == 1 ]]; then xcrun lipo -info "$DEST/iphonesimulator/libtiki_core.a"; fi
