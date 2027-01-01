# TikiDownload 2.5.9 — background task recovery and MediaFire range fix

- Segmented HTTP requests now send the server validator using the standard `If-Range` request header. The previous code sent it under the response header name (`ETag` or `Last-Modified`), which is not equivalent.
- Background task restoration now prefers the stable download UUID stored in `taskDescription`, rather than requiring the task URL to exactly match the original URL. This matters when a host such as MediaFire redirects a download to a CDN URL.
- Restoration accepts the legacy validator header for tasks created by older builds, while still requiring the validator to match the recovery manifest before reusing a range.
- Transport-only headers are removed when restoring request headers, so old `ETag`/`Last-Modified` headers are not accidentally replayed as custom request headers.
- Parallel range downloads are used only when the origin provides a stable strong ETag or Last-Modified validator. Without one, the app uses a single background URLSession task rather than creating parallel parts that cannot be safely validated after relaunch.
- Version: 2.5.9 (2509).

Validation: Swift parser syntax check passed. A full Xcode/iOS SDK build and an on-device MediaFire download interrupted during transfer are still required. This patch does not claim that an incomplete in-flight URLSession temporary file can be recovered; completed range files are reusable, and any interrupted range must be requested again.
