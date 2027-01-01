# 2.5.2 — Archive Stability
- Native picker presented directly by UIKit, retaining its delegate and security scopes. Dismissal precedes provider scanning or upload preparation. Folder picker uses the same path.
- Archive catalog and upload folder enumeration run off the main thread; internal Downloads list does not depend on the system picker.
- Browse in 500-entry pages, with a limit of 5000 selected entries across pages. Search and folder selection apply to the displayed page, not the whole archive. For whole archives use the original Extract action. Subsequent pages rescan prior headers; solid archives may be slow.
- Bounded diagnostic log in Documents, available via Share diagnostics. No complete archive copies.
- Native decoder memory depends on archive format and compression dictionary; paging limits Swift metadata but does not guarantee arbitrary 7z/RAR files fit iOS memory. Native picker/provider and Xcode runtime require device verification.
- DownloadManager and RustCore identical to 2.5.1; no added dependencies.
- Native tests: early-stop listing, selective extraction, safe paths, previews, multipart streaming, SmartHTTP.
