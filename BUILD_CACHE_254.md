# 2.5.4 — Shared build cache
Normal build uses only aarch64-apple-ios. Rust sources, Cargo target and dependency links live under ~/Downloads/TIKIDOWLOAD/.tiki-rust-cache, reused for identical core source fingerprints across versions. Xcode DerivedData is also shared. Existing old caches are never automatically deleted.
Optional: TIKI_RUST_TESTS=1 bash build_tikidownload.sh enables host Rust tests; TIKI_RUST_SIMULATOR=1 bash prepare_rust.sh prepares simulator Rust libraries (other simulator dependencies still need preparation).
No application code or Rust core changes. First use may build once; subsequent identical builds reuse Cargo artifacts. Old folders retain their existing artifacts until manually cleaned.
