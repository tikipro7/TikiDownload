# 2.5.7 — Local uploads
- Removed experimental external in-place pickers from Uploads.
- My downloads browses the app's Documents/Downloads directly, with search, folders, refresh, sizes and multi-selection. Configured custom destination remains available separately.
- Selected files enter existing upload queue; no new file copies for local selections.
- Optional import-as-copy remains available with explicit storage warning.
- Instructions for moving files via iOS Files, without claiming that all providers support zero-copy moves.
- No changes to download, upload transport, Rust, torrent, archive extraction, or build scripts.
- ZIP and script syntax checked; Xcode/device testing still required.
