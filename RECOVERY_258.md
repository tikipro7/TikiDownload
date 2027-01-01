# TikiDownload 2.5.8 — HTTP recovery validator fix

- HTTP segmented downloads now persist a recovery manifest when the server provides either a strong `ETag` or a valid `Last-Modified` value.
- `If-Range` uses the matching validator header. This fixes recovery on hosts/CDNs that omit ETag but provide Last-Modified.
- Recovery manifests created by earlier builds remain readable; old manifests default to the ETag validator.
- On relaunch, completed `.partN` segments are reused only when the source URL, total size, segment layout, and validator still match. Remaining segments are scheduled again.
- The response validator is checked for every completed range before it is accepted, so changed source files are not silently assembled from mixed versions.
- App and Live Activity versions: 2.5.8 (2508).

Important limitation: URLSession does not expose its temporary in-progress download file as a durable segment. If iOS terminates an individual range before it completes, that one range must be downloaded again. Completed ranges remain recoverable. Hosts that provide neither a strong ETag nor Last-Modified cannot be safely resumed across a restart; the app must not guess that the remote file is unchanged.

Validation performed in this workspace: Swift syntax parse and recovery-path source checks. A real Xcode build and a long download interrupted/relaunched on an iPhone are still required; this environment has no iOS SDK.
