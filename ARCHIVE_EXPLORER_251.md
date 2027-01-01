# TikiDownload 2.5.1 — Archive Explorer

- Browse ZIP, RAR, 7Z and IPA contents from Files / detected archives, including supported multi-volume sets.
- Search, navigate folders, select individual files or folder descendants and extract only the selection.
- Show known uncompressed sizes; unknown sizes are explicitly indicated.
- Quick Look for supported small images/documents (up to 16 MiB), extracted temporarily and removed when the preview closes.
- Direct access to originals with security-scoped URLs and coordinated reads; no full compressed archive copy.
- Native document picker uses distinct single, multiple and folder modes, with explicit delegate callbacks. Direct upload also offers single-file and folder selection.
- Selective extraction and listing use native libarchive; full extraction retains Rust and native fallback. Solid formats may need to decode preceding data without writing it.
- Existing traversal/link checks, storage reserve and original preservation remain. IPA files are not automatically extracted.
- Network download manager and Rust core unchanged from 2.5.0.

## Verification
Native tests: IPA/ZIP listing, selected output only, mismatched selection rejection, preview success and size limit, multipart ZIP streaming, unsafe links/traversal rejection, SmartHTTP regression. Shell syntax checks. Xcode/iOS and Quick Look UI are not verified in this environment.
