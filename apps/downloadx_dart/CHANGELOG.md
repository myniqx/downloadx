## 0.4.0 (unreleased)

- **Existing files are no longer overwritten.** A taken name becomes
  `name (1).ext`; `filename` reports the final name.
- **Credentials stay with their host.** `Authorization`, `Cookie` and
  `Proxy-Authorization` are not sent to other hosts after a redirect or from a
  playlist (subdomains keep them), and header values are redacted in logs.
- **Encrypted HLS streams fail with a clear error** instead of saving
  ciphertext. Init sections (`#EXT-X-MAP`) and `#EXT-X-BYTERANGE` now work, and
  playlist requests use the configured headers, timeout and retries.
- File integrity: short bodies are detected, resuming verifies the resource and
  the part file on every start, partial HLS segments are downloaded again, weak
  ETags are not used in `If-Range`, and compressed responses are handled.
- Expired redirect links are refreshed in the middle of a transfer.
- Retries: `Retry-After` is respected, progress restores the retry budget, and
  probes are retried and time out like chunks.
- Pausing, cancelling and clearing take effect at any stage, a `start()` during a
  pause is no longer lost, and `maxParallel` also counts downloads started
  directly.
- All per-download options (`chunkMode`, `targetChunkCount`, `maxRetries`,
  `retryDelay`, `retryBackoff`) now take effect and survive a restart. Setters
  save immediately and never modify the caller's objects.
- Finished files can be moved across devices; provide `copyFile` to do so
  without loading them into memory.
- New live setters on `DownloadX` and `Download`: `setChunkMode`, `setMaxRetries`,
  `setRetryDelay`, `setRetryBackoff`; and `DownloadX.setRequestTimeout`.
- New: `isRunning`, `isStopping`, `whenIdle()`, `persist()` on `Download`, and the
  errors `ContentEncodedError` and `IncompleteBodyError`.

## 0.3.0

- **HLS unified into the chunk pipeline.** Each HLS segment is now downloaded as
  an `isSegment` `Chunk` through the normal `driveChunks` path (parallelism
  capped at `targetChunkCount`), then concatenated. HLS downloads now get speed
  tracking, resume, retry, throttle and the full event system for free.
  - `HlsSession` reduced to playlist resolution + concat + cleanup
    (`resolve` / `registerStreams` / `concat` / `cleanup` / `segDir` / `segPath`).
  - Segment-based progress: percent and ETA derived from completed segments;
    `hlsSegmentsDone` / `hlsTotalSegments` reported on progress events and
    `describe()`.
  - Resume re-resolves the playlist each run and skips already-downloaded
    segment files.
- `DownloadOptions` gained `description` and `metadata` — persisted and returned
  from `describe()`, with no behavioural effect (for host apps to attach notes,
  source links, etc.).

## 0.2.0

- Expanded dartdoc coverage across the full public API (100% of exported symbols).
- Added enum value documentation for `ChunkMode`, `DownloadState`, `ChunkStatus`, `ChunkQuality`, `SplitReason`, and `DiagnosticLevel`.

## 0.1.0

- Initial release.
- Chunked parallel downloads with dynamic splitting and resume support.
- HLS (m3u8) support: master/media playlist parsing, parallel segment download, optional ffmpeg concat via `concatSegments` hook.
- `DownloadOptions` supports `minChunkSize` and `journal` per-download overrides.
- Zero third-party dependencies.
