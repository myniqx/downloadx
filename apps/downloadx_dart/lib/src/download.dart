import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'chunk.dart';
import 'chunk_scheduler.dart';
import 'config.dart';
import 'constants.dart';
import 'events.dart';
import 'files.dart';
import 'hls/session.dart';
import 'io.dart';
import 'key2log.dart';
import 'meta.dart';
import 'probe.dart';
import 'request.dart';
import 'retry.dart';
import 'speed_tracker.dart';
import 'throttle.dart';
import 'types.dart';

/// What a run already tried in order to recover from failed chunks.
class _RecoveryState {
  bool rangeFallbackDone = false;
  bool resourceRestartDone = false;

  /// Bytes on disk at the last link refresh; -1 before the first one.
  int refreshedAt = -1;
}

/// Orchestrates the probe → meta → chunk lifecycle for a single download.
class Download implements GlobalConfig {
  final String id;

  /// Where the file comes from; see [setUrl].
  String get url => _meta.url;
  final EventEmitter emitter = EventEmitter();
  final DownloadOptions options;
  final DlxContext _context;

  DownloadState _state = DownloadState.idle;
  ProbeResult? _probe;
  late MetaFile _meta;
  List<Chunk> _chunks = [];
  final AggregateSpeed _aggregate = AggregateSpeed();
  late Throttle _throttle;

  Future<void>? _runningPromise;
  bool _pauseRequested = false;
  bool _cancelRequested = false;
  Timer? _progressTimer;
  int _startedAt = 0;

  /// When the last run ended; null while one is transferring.
  int? _endedAt;
  int _chunkSeq = 0;

  /// Aborts requests of the current run that don't belong to a chunk.
  CancelToken? _runAbort;

  /// A start() that arrived while the previous run was still winding down.
  bool _restartRequested = false;
  bool _disposed = false;

  /// Tail of the save chain; saves never overlap.
  Future<void> _saveChain = Future.value();

  /// Save that is waiting for its turn and will pick up all changes so far.
  Future<void>? _pendingSave;
  int _savedLogCount = 0;
  final Map<String, int> _stalledSince = {};
  final List<LogEntry> _logs = [];

  // ---- GlobalConfig delegation -------------------------------------------

  @override
  DownloadxIo get io => _context.io;
  @override
  String get cachePath => _context.cachePath;
  @override
  int get maxParallel => _context.maxParallel;
  @override
  num get speedLimit => _meta.speedLimit ?? _context.speedLimit;
  @override
  Throttle get sharedThrottle => _context.sharedThrottle;

  @override
  int get maxRetries => _meta.maxRetries ?? _context.maxRetries;
  @override
  int get retryDelay => _meta.retryDelay ?? _context.retryDelay;
  @override
  num get retryBackoff => _meta.retryBackoff ?? _context.retryBackoff;
  @override
  int get speedSampleWindow => _context.speedSampleWindow;
  @override
  int get requestTimeout => _context.requestTimeout;
  @override
  Map<String, String> get headers {
    final local = _meta.headers;
    if (local == null) return _context.headers;
    return {..._context.headers, ...local};
  }

  @override
  ChunkMode get chunkMode => _meta.chunkMode ?? _context.chunkMode;
  @override
  int get targetChunkCount =>
      _meta.targetChunkCount ?? _context.targetChunkCount;
  @override
  String get targetPath => _meta.targetPath ?? _context.targetPath;
  @override
  int get minChunkSize => _meta.minChunkSize ?? _context.minChunkSize;
  @override
  bool get journal => _meta.journal ?? _context.journal;

  // ------------------------------------------------------------------------

  factory Download.fromMeta(MetaFile meta, DlxContext context,
          [List<LogEntry> initialLogs = const []]) =>
      Download._(meta.id, meta.url, const DownloadOptions(), context, meta,
          initialLogs);

  Download(String id, String url, DownloadOptions options, DlxContext context)
      : this._(id, url, options, context, null, const []);

  Download._(this.id, String url, this.options, this._context,
      MetaFile? initialMeta, List<LogEntry> initialLogs) {
    _throttle = Throttle(options.speedLimit ?? 0);
    _logs.addAll(initialLogs);
    _savedLogCount = initialLogs.length;
    if (initialMeta != null) {
      _meta = initialMeta;
      if (initialMeta.speedLimit != null) {
        _throttle.setCapacity(initialMeta.speedLimit!);
      }
      _state = dehydrateState(initialMeta.state);
      initialMeta.state = _state;
    } else {
      _meta = createEmptyMeta(id: id, url: url);
      if (options.filename != null) _meta.filename = options.filename;
      if (options.targetPath != null) _meta.targetPath = options.targetPath;
      if (options.speedLimit != null) _meta.speedLimit = options.speedLimit;
      if (options.minChunkSize != null) _meta.minChunkSize = options.minChunkSize;
      if (options.journal != null) _meta.journal = options.journal;
      if (options.description != null) _meta.description = options.description;
      if (options.targetChunkCount != null) {
        _meta.targetChunkCount = options.targetChunkCount;
      }
      if (options.chunkMode != null) _meta.chunkMode = options.chunkMode;
      if (options.maxRetries != null) _meta.maxRetries = options.maxRetries;
      if (options.retryDelay != null) _meta.retryDelay = options.retryDelay;
      if (options.retryBackoff != null) {
        _meta.retryBackoff = options.retryBackoff;
      }
      // Copies, so later changes don't leak into the caller's maps.
      if (options.metadata != null) _meta.metadata = {...options.metadata!};
      if (options.headers != null) _meta.headers = {...options.headers!};
      addLog(code: 'download.created', params: {'url': url, 'options': options.toString()});
    }
    emitter.onType<ChunkLifecycleEvent>((payload) {
      if (payload.status == ChunkStatus.completed ||
          payload.status == ChunkStatus.failed ||
          payload.status == ChunkStatus.reassigned) {
        _aggregate.remove(payload.chunkId);
      }
    });
  }

  /// Current lifecycle state of this download.
  DownloadState get state => _state;

  /// The probe result populated after the initial HEAD/GET, or null before.
  ProbeResult? get probe => _probe;

  /// The sidecar meta file for this download.
  MetaFile get meta => _meta;

  /// Total file size in bytes, or null when unknown.
  int? get totalBytes => _probe?.totalSize ?? _meta.totalSize;

  /// Sum of bytes written across all chunks.
  int get downloadedBytes {
    if (_chunks.isEmpty) {
      var sum = 0;
      for (final c in _meta.chunks) {
        sum += c.downloadedBytes;
      }
      return sum;
    }
    var sum = 0;
    for (final c in _chunks) {
      sum += c.downloadedBytes;
    }
    return sum;
  }

  /// Resolved filename (meta → probe → fallback).
  String get filename =>
      _meta.filename ?? _probe?.filename ?? 'download-$id';

  /// Absolute path where the finished file will be written.
  String get targetFilePath => io.joinPath([targetPath, filename]);

  /// Absolute path of the in-progress `.part` file.
  String get partFilePath => io.joinPath([cachePath, '$id$tempExt']);

  /// The persistent log entries for this download.
  List<LogEntry> get logs => List.unmodifiable(_logs);

  /// Rendered log entries — each entry resolved to a human-readable message.
  List<({int timestamp, DiagnosticLevel level, String message})> get renderedLogs =>
      _logs.map((e) => (
        timestamp: e.timestamp,
        level: e.level,
        message: renderLog(e.code, e.params),
      )).toList();

  @override
  void addLog({
    DiagnosticLevel level = DiagnosticLevel.info,
    required LogCode code,
    Map<String, dynamic>? params,
  }) {
    final timestamp = _nowMs();
    final message = renderLog(code, params);
    _logs.add(LogEntry(level: level, code: code, params: params, timestamp: timestamp));
    final event = LogEvent(id, timestamp: timestamp, level: level, message: message);
    emitter.emit(event);
    _journalWrite(event);
  }

  /// True from [start] until the run has fully ended, including pausing.
  bool get isRunning => _runningPromise != null;

  /// True while a pause or cancel is taking effect.
  bool get isStopping => isRunning && _pauseRequested;

  /// Completes when the current run (if any) has ended.
  Future<void> whenIdle() => _runningPromise ?? Future.value();

  /// Start (or resume) the download. Completes on finish/pause/error. Called
  /// while a pause is still taking effect, it starts again as soon as the old
  /// run has ended.
  Future<void> start() {
    if (_state == DownloadState.completed || _disposed) return Future.value();

    final running = _runningPromise;
    if (running != null) {
      if (!_pauseRequested) return running;
      _restartRequested = true;
      return running.then((_) =>
          _restartRequested || isRunning ? start() : Future<void>.value());
    }

    _pauseRequested = false;
    _cancelRequested = false;
    _restartRequested = false;
    _meta.errorMessage = null;
    final signal = _runAbort = CancelToken();
    // Set before the run starts: its first events may already call pause().
    final done = Completer<void>();
    _runningPromise = done.future;
    done.complete(_execute(signal).whenComplete(() => _runningPromise = null));
    return done.future;
  }

  /// Pause the download. Resumes from progress on the next [start] call.
  void pause() {
    _restartRequested = false;
    if (!isRunning) return;
    _pauseRequested = true;
    _stopRun();
  }

  /// Cancel the download. Progress is preserved for potential resume.
  void cancel() {
    _restartRequested = false;
    if (!isRunning) return;
    _cancelRequested = true;
    _pauseRequested = true;
    _stopRun();
  }

  void _stopRun() {
    _runAbort?.cancel();
    for (final c in _chunks) {
      c.pause();
    }
  }

  /// Delete the downloaded file and its meta sidecar. Also cancels if running.
  /// After clear() the Download object should be considered disposed.
  Future<void> clear() async {
    _disposed = true;
    cancel();
    try {
      await whenIdle();
    } catch (_) {
      /* ignore */
    }
    // An unfinished save would bring the files back.
    await _saveChain;
    await safeUnlink(io, partFilePath);
    final locator = MetaLocator(dir: cachePath, id: id);
    await deleteMeta(io, locator).catchError((_) {});
    await deleteLog(io, locator).catchError((_) {});
    await safeUnlink(io, _journalPath());
    // HLS writes segments to {cachePath}/{id}-hls/ — clean up the directory.
    if (_probe?.isHls == true || _meta.isHls) {
      final session = _hlsSession();
      await session.cleanup(session.segDir());
    }
  }

  /// Change the speed limit mid-download. 0 = unlimited. null clears the
  /// per-download override.
  void setSpeedLimit(int? bytesPerSec) {
    final old = _meta.speedLimit;
    _throttle.setCapacity(bytesPerSec ?? 0);
    _meta.speedLimit = bytesPerSec;
    addLog(code: 'config.speedLimit', params: {'old': old ?? 0, 'new': bytesPerSec ?? 0, 'scope': ''});
    _save();
  }

  /// Upper bound on live chunks; takes effect on the next split decision.
  void setTargetChunkCount(int? n) {
    final old = _meta.targetChunkCount;
    _meta.targetChunkCount = n;
    addLog(code: 'config.targetChunkCount', params: {'old': old ?? 0, 'new': n ?? 0, 'scope': ''});
    _save();
  }

  /// Override the target directory for this download's final file.
  void setTargetPath(String? path) {
    final old = _meta.targetPath;
    _meta.targetPath = path;
    addLog(code: 'config.targetPath', params: {'old': old ?? '', 'new': path ?? '', 'scope': ' (overridden)'});
    _save();
  }

  /// Minimum bytes remaining before a chunk can be split.
  void setMinChunkSize(int? bytes) {
    final old = _meta.minChunkSize;
    _meta.minChunkSize = bytes;
    addLog(code: 'config.minChunkSize', params: {'old': old ?? 0, 'new': bytes ?? 0, 'scope': ''});
    _save();
  }

  /// Toggle NDJSON journal writing; takes effect on the next diagnostic event.
  void setJournal(bool? enabled) {
    final old = _meta.journal;
    _meta.journal = enabled;
    addLog(code: 'config.journal', params: {'old': '${old ?? false}', 'new': '${enabled ?? false}', 'scope': ''});
    _save();
  }

  /// Chunking strategy; `single` stops further splits. null
  /// follows the manager again.
  void setChunkMode(ChunkMode? value) {
    final old = _meta.chunkMode;
    _meta.chunkMode = value;
    addLog(code: 'config.chunkMode', params: {'old': old?.name ?? 'global', 'new': value?.name ?? 'global'});
    _save();
  }

  /// Retries per request before it fails; takes effect on the next failure. null
  /// follows the manager again.
  void setMaxRetries(int? value) {
    final old = _meta.maxRetries;
    _meta.maxRetries = value;
    addLog(code: 'config.maxRetries', params: {'old': old ?? 'global', 'new': value ?? 'global'});
    _save();
  }

  /// Base delay (ms) between retries; takes effect on the next request. null
  /// follows the manager again.
  void setRetryDelay(int? value) {
    final old = _meta.retryDelay;
    _meta.retryDelay = value;
    addLog(code: 'config.retryDelay', params: {'old': old ?? 'global', 'new': value ?? 'global'});
    _save();
  }

  /// Multiplier applied to the delay after every retry. null
  /// follows the manager again.
  void setRetryBackoff(num? value) {
    final old = _meta.retryBackoff;
    _meta.retryBackoff = value;
    addLog(code: 'config.retryBackoff', params: {'old': old ?? 'global', 'new': value ?? 'global'});
    _save();
  }

  /// Continue from another address of the same file, for example when a signed
  /// link has expired. The next [start] keeps the progress if the server
  /// describes the same file there, and starts over otherwise. Throws a
  /// [StateError] while running and after completion.
  void setUrl(String url) {
    if (isRunning) throw StateError('Pause the download to change its url');
    if (_state == DownloadState.completed) {
      throw StateError('The download is already complete');
    }
    final old = _meta.url;
    _meta.url = url;
    _meta.finalUrl = null;
    addLog(code: 'config.url', params: {'old': old, 'new': url});
    _save();
  }

  /// Override the filename. null clears the override (falls back to probe then URL).
  void setFilename(String? name) {
    final old = _meta.filename;
    _meta.filename = name;
    addLog(code: 'config.filename', params: {'old': old ?? '', 'new': name ?? ''});
    _save();
  }

  /// Set or clear the free-form description.
  void setDescription(String? text) {
    final old = _meta.description;
    _meta.description = text;
    addLog(code: 'config.description', params: {'old': old ?? '', 'new': text ?? ''});
    _save();
  }

  /// Merge key/value pairs into per-download metadata. null clears all metadata.
  /// Pass {key: null} to remove a single key.
  void setMetadata(Map<String, String?> patch) {
    final current = {...?_meta.metadata};
    for (final entry in patch.entries) {
      if (entry.value == null) {
        current.remove(entry.key);
      } else {
        current[entry.key] = entry.value!;
      }
    }
    _meta.metadata = current.isEmpty ? null : current;
    addLog(code: 'config.metadata', params: {'patch': jsonEncode(patch)});
    _save();
  }

  /// Clear all metadata.
  void clearMetadata() {
    _meta.metadata = null;
    addLog(code: 'config.metadata', params: {'patch': 'cleared'});
    _save();
  }

  /// Merge HTTP headers into per-download headers (merged on top of global).
  /// null value for a key removes that header from the local override.
  void setHeaders(Map<String, String?> patch) {
    final current = {...?_meta.headers};
    for (final entry in patch.entries) {
      if (entry.value == null) {
        current.remove(entry.key);
      } else {
        current[entry.key] = entry.value!;
      }
    }
    _meta.headers = current.isEmpty ? null : current;
    addLog(
        code: 'config.headers',
        params: {'patch': jsonEncode(redactHeaders(patch))});
    _save();
  }

  /// Clear all per-download header overrides (reverts to global headers).
  void clearHeaders() {
    _meta.headers = null;
    addLog(code: 'config.headers', params: {'patch': 'cleared'});
    _save();
  }

  /// Pre-allocate the part file to its final size. Requires `io.truncate` and a
  /// known total size; silently no-ops otherwise.
  Future<void> alloc() async {
    final truncate = io.truncate;
    final total = _probe?.totalSize;
    if (truncate == null || total == null || total <= 0) return;
    try {
      await truncate(partFilePath, total);
      addLog(code: 'alloc.completed', params: {'bytes': total});
    } catch (err) {
      addLog(level: DiagnosticLevel.warn, code: 'alloc.failed', params: {'message': err.toString()});
    }
  }

  /// Returns snapshots of all current chunks.
  List<ChunkSnapshot> getChunkSnapshots() =>
      _chunks.map((c) => c.snapshot()).toList();

  /// Compact machine-readable status report.
  DownloadDescription describe() {
    final total = totalBytes;
    final downloaded = downloadedBytes;
    final speed = _aggregate.totalSpeed;
    final snaps = getChunkSnapshots();
    final live = snaps
        .where((s) =>
            s.status != ChunkStatus.completed &&
            s.status != ChunkStatus.reassigned)
        .toList();

    // HLS: percent/ETA are segment-based since total bytes are unknown.
    if (_isSegmentMode) {
      final totalSegments = snaps.length;
      final doneSegments = snaps
          .where((s) =>
              s.status == ChunkStatus.completed ||
              s.status == ChunkStatus.reassigned)
          .length;
      final elapsed = _elapsedMs;
      return DownloadDescription(
        id: id,
        url: url,
        filename: filename,
        targetPath: _meta.targetPath,
        addedAt: _meta.addedAt,
        completedAt: _meta.completedAt,
        errorMessage: _meta.errorMessage,
        description: _meta.description,
        metadata: _meta.metadata,
        state: _state,
        totalBytes: null,
        downloadedBytes: downloaded,
        percent: totalSegments > 0
            ? (doneSegments / totalSegments * 1000).round() / 10
            : null,
        totalSpeedBps: speed.round(),
        etaMs: doneSegments > 0 && doneSegments < totalSegments
            ? (elapsed / doneSegments * (totalSegments - doneSegments)).round()
            : null,
        elapsedMs: elapsed,
        activeChunks:
            snaps.where((s) => s.status == ChunkStatus.downloading).length,
        totalChunks: totalSegments,
        chunks: live
            .map((s) => ChunkDescription(
                  id: s.id,
                  status: s.status,
                  quality: s.quality,
                  offset: s.offset,
                  length: s.length,
                  downloadedBytes: s.downloadedBytes,
                  retries: s.retries,
                ))
            .toList(),
        recentIssues: _recentIssues,
        hlsSegmentsDone: doneSegments,
        hlsTotalSegments: totalSegments,
      );
    }

    return DownloadDescription(
      id: id,
      url: url,
      filename: filename,
      targetPath: _meta.targetPath,
      addedAt: _meta.addedAt,
      completedAt: _meta.completedAt,
      errorMessage: _meta.errorMessage,
      description: _meta.description,
      metadata: _meta.metadata,
      state: _state,
      totalBytes: total,
      downloadedBytes: downloaded,
      percent: total != null && total > 0
          ? (downloaded / total * 1000).round() / 10
          : null,
      totalSpeedBps: speed.round(),
      etaMs: total != null && speed > 0
          ? ((total - downloaded) / speed * 1000).round()
          : null,
      elapsedMs: _elapsedMs,
      activeChunks:
          snaps.where((s) => s.status == ChunkStatus.downloading).length,
      totalChunks: snaps.length,
      chunks: live
          .map((s) => ChunkDescription(
                id: s.id,
                status: s.status,
                quality: s.quality,
                offset: s.offset,
                length: s.length,
                downloadedBytes: s.downloadedBytes,
                retries: s.retries,
              ))
          .toList(),
      recentIssues: _recentIssues,
    );
  }

  List<RecentIssue> get _recentIssues => _logs
      .where((e) => e.level == DiagnosticLevel.warn || e.level == DiagnosticLevel.error)
      .toList()
      .reversed
      .take(10)
      .toList()
      .reversed
      .map((e) => RecentIssue(timestamp: e.timestamp, level: e.level, message: renderLog(e.code, e.params)))
      .toList();

  /// Human/LLM-friendly one-screen summary of [describe]. Stable line format.
  String describeText() {
    final d = describe();
    final lines = <String>[];
    final size = d.totalBytes == null
        ? 'unknown size'
        : '${_formatBytes(d.downloadedBytes)} / ${_formatBytes(d.totalBytes!)}';
    final pct = d.percent == null ? '' : ' (${_trimNum(d.percent!)}%)';
    lines.add('${d.filename} [${d.state.name}] $size$pct');
    if (d.state == DownloadState.downloading) {
      final eta = d.etaMs == null ? 'unknown' : _formatDuration(d.etaMs!);
      lines.add(
          'speed ${_formatBytes(d.totalSpeedBps)}/s, ETA $eta, chunks ${d.activeChunks} active / ${d.totalChunks} total');
    }
    for (final c in d.chunks) {
      final chunkPct = c.length > 0 && c.length != unknownSizeLength
          ? '${(c.downloadedBytes / c.length * 100).round()}%'
          : _formatBytes(c.downloadedBytes);
      final retries = c.retries > 0 ? ', retries ${c.retries}' : '';
      lines.add(
          '  ${c.id}: ${c.status.name}/${c.quality.name} $chunkPct$retries');
    }
    final recent = d.recentIssues;
    for (final issue in recent.sublist(recent.length > 3 ? recent.length - 3 : 0)) {
      lines.add('  ${issue.level.name}: ${issue.message}');
    }
    return lines.join('\n');
  }

  Future<void> _execute(CancelToken signal) async {
    try {
      _setState(DownloadState.probing);
      // Keep the last good probe if this one gets interrupted.
      var probe = _probe = await _runProbe(signal);
      if (await _settleIfStopped()) return;

      if (probe.isHls) {
        await _runHls(probe, signal);
        return;
      }

      await _ensureTargetDirs();
      await _prepareChunks(probe);
      if (await _settleIfStopped()) return;

      if (probe.totalSize == 0) {
        // Nothing to request, but finalize needs a file to move.
        await io.writeFile(partFilePath, Uint8List(0));
        await _finalize();
        return;
      }
      if (_isAllComplete()) {
        await _finalize();
        return;
      }

      _setState(DownloadState.downloading);
      final recovery = _RecoveryState();
      while (true) {
        await alloc();
        await _driveChunks();
        if (await _settleIfStopped()) return;
        final failed = _firstFailed();
        if (failed == null) break;
        final recovered = await _recover(probe, recovery, signal);
        if (await _settleIfStopped()) return;
        if (recovered == null) throw _failureOf(failed);
        probe = recovered;
      }
      await _finalize();
    } catch (err) {
      if (await _settleIfStopped()) return;
      await _failWith(err);
    } finally {
      _stopProgressTimer();
      _aggregate.clear();
      _endedAt = _nowMs();
    }
  }

  /// Handles a pause or cancel request. Returns true when the run must end.
  Future<bool> _settleIfStopped() async {
    if (!_pauseRequested && !_cancelRequested) return false;
    _stopProgressTimer();
    _setState(
        _cancelRequested ? DownloadState.cancelled : DownloadState.paused);
    await _save();
    return true;
  }

  Future<void> _failWith(Object error) async {
    _stopProgressTimer();
    _meta.errorMessage = _messageOf(error);
    _setState(DownloadState.error);
    emitter.emit(ErrorEvent(id, error: error, fatal: true));
    await _save();
  }

  Future<ProbeResult> _runProbe(CancelToken signal) async {
    addLog(code: 'probe.started', params: {'url': url});
    try {
      final probe = await withRetry(
        (_) => probeUrl(ProbeOptions(
          fetch: io.fetch,
          url: url,
          headers: headers,
          signal: signal,
          timeoutMs: requestTimeout,
          filenameHint: _meta.filename,
        )),
        RetryOptions(
          maxRetries: maxRetries,
          retryDelay: retryDelay,
          retryBackoff: retryBackoff,
          signal: signal,
        ),
      );
      addLog(code: 'probe.completed', params: {
        'size': probe.totalSize ?? -1,
        'ranges': probe.acceptsRanges ? 'yes' : 'no',
        'filename': probe.filename,
      });
      return probe;
    } catch (err) {
      if (!signal.isCancelled) {
        addLog(
            level: DiagnosticLevel.error,
            code: 'probe.error',
            params: {'message': _messageOf(err)});
      }
      rethrow;
    }
  }

  /// Reacts to failed chunks the download itself can fix. Returns the probe to
  /// continue with, or null when the failure is final.
  Future<ProbeResult?> _recover(
      ProbeResult probe, _RecoveryState state, CancelToken signal) async {
    final codes = {
      for (final c in _chunks)
        if (c.status == ChunkStatus.failed) c.failureCode,
    };

    if (codes.contains(failureContentEncoded)) {
      // Decoded size is unknown: stream the whole body from the start.
      addLog(level: DiagnosticLevel.warn, code: 'encoding.fallback');
      return _adoptProbe(
          probe.copyWith(acceptsRanges: false, unknownSize: true),
          forceFresh: true);
    }

    if (codes.contains(failureRangeNotHonored)) {
      if (!state.resourceRestartDone) {
        final fresh = await _runProbe(signal);
        if (!canResumeAgainst(_meta, fresh)) {
          state.resourceRestartDone = true;
          addLog(level: DiagnosticLevel.warn, code: 'resource.changed');
          return _adoptProbe(fresh, forceFresh: true);
        }
      }
      if (state.rangeFallbackDone) return null;
      state.rangeFallbackDone = true;
      addLog(level: DiagnosticLevel.warn, code: 'range.fallback');
      return _adoptProbe(probe.copyWith(acceptsRanges: false),
          forceFresh: true);
    }

    // A rejected redirect target is often an expired signed URL. Requesting
    // another one is worth it as long as every round gets further.
    final refreshable =
        probe.finalUrl != url && downloadedBytes > state.refreshedAt;
    if (codes.contains(failureLinkRejected) && refreshable) {
      state.refreshedAt = downloadedBytes;
      addLog(level: DiagnosticLevel.warn, code: 'link.refresh');
      return _adoptProbe(await _runProbe(signal), forceFresh: false);
    }
    return null;
  }

  Future<ProbeResult> _adoptProbe(ProbeResult probe,
      {required bool forceFresh}) async {
    _probe = probe;
    _meta.chunks = getChunkSnapshots();
    await _prepareChunks(probe, forceFresh: forceFresh);
    return probe;
  }

  Future<void> _ensureTargetDirs() async {
    await io.mkdir(targetPath);
    if (cachePath != targetPath) {
      await io.mkdir(cachePath);
    }
  }

  /// Builds this run's chunks. Progress from an earlier run is kept only when
  /// the probe describes the same resource and the part file really holds the
  /// recorded bytes; otherwise everything is planned from scratch.
  Future<void> _prepareChunks(ProbeResult probe,
      {bool forceFresh = false}) async {
    final resumable = !forceFresh && await _canResume(probe);
    if (!resumable) {
      if (!forceFresh && _meta.chunks.any((c) => c.downloadedBytes > 0)) {
        addLog(level: DiagnosticLevel.warn, code: 'resource.changed');
      }
      await safeUnlink(io, partFilePath);
    }
    applyProbeToMeta(
        _meta, probe, resumable ? _meta.chunks : _planSnapshots(probe));
    _chunks = _meta.chunks.map((snap) => _buildChunk(snap, probe)).toList();
    _chunkSeq = max(_chunkSeq, _chunks.length);
    await persist();
  }

  Future<bool> _canResume(ProbeResult probe) async {
    final chunks = _meta.chunks;
    if (chunks.isEmpty || chunks.any((c) => c.isSegment == true)) return false;
    if (!canResumeAgainst(_meta, probe)) return false;
    // Several chunks can't be fetched without range requests.
    if (chunks.length > 1 && !probe.acceptsRanges) return false;

    final written = chunks.fold(
        0,
        (end, c) =>
            c.downloadedBytes > 0 ? max(end, c.offset + c.downloadedBytes) : end);
    if (written == 0) return true;
    if (!await io.exists(partFilePath)) return false;
    if (io.fileSize == null) return true;
    final size = await _sizeOf(partFilePath) ?? 0;
    final total = probe.totalSize;
    return size >= written && (total == null || size <= total);
  }

  /// Size of [path], or null when it can't be determined.
  Future<int?> _sizeOf(String path) async {
    try {
      return await io.fileSize?.call(path);
    } catch (_) {
      return null;
    }
  }

  List<ChunkSnapshot> _planSnapshots(ProbeResult probe) {
    final totalSize = probe.totalSize;
    // Unknown total size: a single open-ended chunk that streams until EOF.
    final plans = totalSize == null
        ? const [
            ChunkPlan(offset: 0, length: unknownSizeLength, downloadedBytes: 0)
          ]
        : planChunks(PlanOptions(
            totalSize: totalSize,
            targetChunkCount:
                chunkMode == ChunkMode.single || !probe.acceptsRanges
                    ? 1
                    : targetChunkCount,
            minChunkSize: minChunkSize,
          ));
    return [
      for (final (i, plan) in plans.indexed)
        ChunkSnapshot(
          id: '$id-c$i',
          offset: plan.offset,
          length: plan.length,
          downloadedBytes: plan.downloadedBytes,
          status: ChunkStatus.pending,
          quality: ChunkQuality.good,
          retries: 0,
        ),
    ];
  }

  Chunk _buildChunk(ChunkSnapshot snap, ProbeResult probe) {
    // Segment chunks (HLS) download their own URI into their own file and are
    // never split. Only #EXT-X-BYTERANGE segments need range requests.
    final isSegment = snap.isSegment == true;
    return Chunk(ChunkParams(
      id: snap.id,
      downloadId: id,
      url: isSegment ? (snap.uri ?? url) : probe.finalUrl,
      originUrl: url,
      targetFilePath:
          isSegment ? (snap.targetFilePath ?? partFilePath) : partFilePath,
      offset: snap.offset,
      remoteOffset: isSegment ? snap.remoteOffset : null,
      length: snap.length,
      initialDownloadedBytes: snap.downloadedBytes,
      acceptsRanges: isSegment ? snap.remoteOffset != null : probe.acceptsRanges,
      isSegment: isSegment,
      uri: isSegment ? snap.uri : null,
      durationSec: isSegment ? snap.durationSec?.toDouble() : null,
      // The probe's validators describe the playlist, not its segments.
      etag: isSegment ? null : probe.etag,
      lastModified: isSegment ? null : probe.lastModified,
      global: this,
      emitter: emitter,
      throttle: (bytes, signal) async {
        await sharedThrottle.consume(bytes, signal);
        await _throttle.consume(bytes, signal);
      },
      medianSpeedRef: () => _aggregate.medianWindowedSpeed(),
    ));
  }

  /// Runs all unfinished chunks; completes once none is running any more.
  Future<void> _driveChunks() async {
    if (_pauseRequested || _cancelRequested) return;
    final runners = <String, Future<void>>{};
    final done = <String>{};

    void launch(Chunk chunk) {
      _aggregate.add(chunk.id, chunk.speedTracker);
      runners[chunk.id] = chunk.run().whenComplete(() => done.add(chunk.id));
    }

    // A playlist can have hundreds of segments, so cap how many run at once.
    // Normal downloads launch every planned chunk immediately; the dynamic
    // splitter grows them up to targetChunkCount.
    final segmentMode = _isSegmentMode;
    void launchPending() {
      for (final c in _chunks) {
        if (segmentMode && runners.length >= max(1, targetChunkCount)) break;
        if (c.status == ChunkStatus.pending && !runners.containsKey(c.id)) {
          launch(c);
        }
      }
    }

    _startProgressTimer();
    launchPending();

    while (runners.isNotEmpty) {
      await Future.any(runners.values);
      runners.removeWhere((id, _) => done.contains(id));

      if (_pauseRequested || _cancelRequested) {
        await Future.wait(runners.values);
        break;
      }

      final added = segmentMode ? null : _splitChunk();
      if (added != null) launch(added);
      launchPending();

      await _save();
    }
    _stopProgressTimer();
  }

  /// Hands half of the slowest chunk's remaining range to a new chunk.
  Chunk? _splitChunk() {
    final probe = _probe;
    if (probe == null || !probe.acceptsRanges || probe.totalSize == null) {
      return null;
    }
    if (chunkMode == ChunkMode.single || _firstFailed() != null) return null;
    final candidate = findSplitCandidate(FindSplitOptions(
      activeChunks: _chunks
          .where((c) =>
              c.status != ChunkStatus.completed &&
              c.status != ChunkStatus.failed &&
              c.status != ChunkStatus.reassigned)
          .toList(),
      maxChunks: targetChunkCount,
      minChunkSize: minChunkSize,
      trigger: SplitReason.completedReassign,
    ));
    if (candidate == null) return null;

    final range = candidate.newRange;
    final chunk = _buildChunk(
      ChunkSnapshot(
        id: '$id-c$_chunkSeq',
        offset: range.offset,
        length: range.length,
        downloadedBytes: 0,
        status: ChunkStatus.pending,
        quality: ChunkQuality.good,
        retries: 0,
      ),
      probe,
    );
    _chunkSeq += 1;
    _chunks.add(chunk);
    addLog(code: 'chunk.split', params: {
      'source': candidate.chunk.id,
      'id': chunk.id,
      'offset': range.offset,
      'end': range.offset + range.length,
      'length': range.length,
    });
    emitter.emit(ChunkSplitEvent(
      id,
      sourceChunkId: candidate.chunk.id,
      newChunkId: chunk.id,
      splitOffset: range.offset,
      reason: candidate.reason,
    ));
    return chunk;
  }

  /// HLS download via the unified chunk pipeline. Each segment is an isSegment
  /// Chunk written to its own file; segments download through [_driveChunks]
  /// (with concurrency capped at targetChunkCount), then are concatenated into
  /// the final output. The playlist is re-resolved every run so resume picks up
  /// fresh segment URIs and skips already-downloaded segment files.
  Future<void> _runHls(ProbeResult probe, CancelToken signal) async {
    final session = _hlsSession();
    await _ensureTargetDirs();
    final resolution = await session.resolve(url, signal: signal);
    if (await _settleIfStopped()) return;

    if (resolution is HlsMultiStreamResult) {
      final count = resolution.streams.length;
      addLog(code: 'hls.multi-stream', params: {'count': count});
      await session.registerStreams(
        resolution.streams,
        filename,
        targetFilePath,
        sourceUrl: url,
        headers: _meta.headers ?? const {},
      );
      addLog(code: 'hls.streams-registered', params: {'count': count});
      _meta.completedAt = _nowMs();
      _setState(DownloadState.completed);
      await _save();
      return;
    }

    await io.mkdir(session.segDir());
    final parts = planParts((resolution as HlsMediaResolution).playlist);
    final snapshots = await _planSegments(session, parts);
    addLog(code: 'hls.segments-planned', params: {
      'total': snapshots.length,
      'done': snapshots.where((s) => s.status == ChunkStatus.completed).length,
    });
    applyProbeToMeta(_meta, probe, snapshots);
    _chunks = snapshots.map((snap) => _buildChunk(snap, probe)).toList();
    await persist();
    if (await _settleIfStopped()) return;

    _setState(DownloadState.downloading);
    await _driveChunks();
    if (await _settleIfStopped()) return;
    final failed = _firstFailed();
    if (failed != null) throw _failureOf(failed);

    // All segments downloaded — concat into the final output and clean up.
    final segmentPaths = List.generate(_chunks.length, session.segPath);
    final target = await _claimOutput();
    try {
      addLog(code: 'hls.concat-started', params: {
        'segments': segmentPaths.length,
        'output': target.path,
      });
      await session.concat(segmentPaths, target.path);
    } catch (_) {
      // Don't leave a truncated video that looks finished.
      await safeUnlink(io, target.path);
      rethrow;
    } finally {
      target.release();
    }
    _meta.filename = target.filename;
    await session.cleanup(session.segDir());
    addLog(code: 'hls.concat-completed', params: {'output': target.path});
    await _complete();
  }

  /// One snapshot per part; parts already on disk are marked completed.
  Future<List<ChunkSnapshot>> _planSegments(
      HlsSession session, List<HlsPart> parts) async {
    final previous = _meta.chunks;
    final samePlaylist = previous.length == parts.length;
    final snapshots = <ChunkSnapshot>[];
    for (final (i, part) in parts.indexed) {
      final path = session.segPath(i);
      final before = samePlaylist ? previous[i] : null;
      final done = before != null && await _isSegmentDone(before, part, path);
      if (!done) await safeUnlink(io, path);
      snapshots.add(ChunkSnapshot(
        id: '$id-c$i',
        offset: 0,
        length:
            done ? before.length : (part.byteRange?.length ?? unknownSizeLength),
        downloadedBytes: done ? before.downloadedBytes : 0,
        status: done ? ChunkStatus.completed : ChunkStatus.pending,
        quality: ChunkQuality.good,
        retries: 0,
        isSegment: true,
        targetFilePath: path,
        uri: part.uri,
        durationSec: part.durationSec,
        remoteOffset: part.byteRange?.offset,
      ));
    }
    return snapshots;
  }

  /// The file alone proves nothing: it may be a partially written segment.
  Future<bool> _isSegmentDone(
      ChunkSnapshot before, HlsPart part, String path) async {
    if (before.isSegment != true || before.status != ChunkStatus.completed) {
      return false;
    }
    // Signed query strings change between runs, the path does not.
    if (_withoutQuery(before.uri ?? '') != _withoutQuery(part.uri)) return false;
    if (before.remoteOffset != part.byteRange?.offset) return false;
    if (!await io.exists(path)) return false;
    if (io.fileSize == null) return true;
    return await _sizeOf(path) == before.downloadedBytes;
  }

  Future<void> _finalize() async {
    final expected = totalBytes;
    if (expected != null && expected > 0) {
      final actual = await _sizeOf(partFilePath);
      if (actual != null && actual != expected) {
        addLog(
            level: DiagnosticLevel.error,
            code: 'finalize.size-mismatch',
            params: {'expected': expected, 'actual': actual});
        throw Exception(
            'size mismatch after download: expected $expected bytes, found $actual');
      }
    }
    // The target path may have changed since the run started.
    await _ensureTargetDirs();
    final target = await _claimOutput();
    try {
      await moveFile(io, partFilePath, target.path);
    } finally {
      target.release();
    }
    _meta.filename = target.filename;
    addLog(code: 'finalize.completed', params: {'path': target.path});
    await _complete();
  }

  Future<ClaimedTarget> _claimOutput() async {
    final wanted = filename;
    final target = await claimTarget(io, targetPath, wanted);
    if (target.filename != wanted) {
      addLog(
          level: DiagnosticLevel.warn,
          code: 'finalize.renamed',
          params: {'wanted': wanted, 'filename': target.filename});
    }
    return target;
  }

  Future<void> _complete() async {
    final bytes = downloadedBytes;
    _endedAt = _nowMs();
    _meta.completedAt = _endedAt;
    _setState(DownloadState.completed);
    addLog(code: 'download.completed', params: {
      'bytes': bytes,
      'duration': _formatDuration(_elapsedMs),
    });
    await _save();
    emitter.emit(CompletedEvent(
      id,
      filename: filename,
      totalBytes: bytes,
      durationMs: _elapsedMs,
    ));
  }

  HlsSession _hlsSession() =>
      HlsSession(id: id, context: _context, config: this);

  int get _elapsedMs =>
      _startedAt == 0 ? 0 : (_endedAt ?? _nowMs()) - _startedAt;

  Chunk? _firstFailed() {
    for (final c in _chunks) {
      if (c.status == ChunkStatus.failed) return c;
    }
    return null;
  }

  bool _isAllComplete() {
    if (_chunks.isEmpty) return false;
    return _chunks.every((c) =>
        c.status == ChunkStatus.completed ||
        c.status == ChunkStatus.reassigned);
  }

  void _setState(DownloadState next) {
    if (_state == next) return;
    final prev = _state;
    _state = next;
    _meta.state = dehydrateState(next);
    if (next == DownloadState.downloading) {
      _startedAt = _nowMs();
      _endedAt = null;
    }
    emitter.emit(StateChangeEvent(id, previous: prev, current: next));
    if (next == DownloadState.downloading) {
      addLog(
          code: downloadedBytes > 0 ? 'download.resumed' : 'download.started');
    } else if (next == DownloadState.paused) {
      addLog(code: 'download.paused');
    } else if (next == DownloadState.cancelled) {
      addLog(code: 'download.cancelled');
    } else if (next == DownloadState.error) {
      addLog(level: DiagnosticLevel.error, code: 'download.error', params: {'message': _meta.errorMessage ?? 'unknown error'});
    }
  }

  void _startProgressTimer() {
    if (_progressTimer != null) return;
    _progressTimer = Timer.periodic(
        const Duration(milliseconds: progressIntervalMs), (timer) {
      _emitProgress();
      _recoverStalledChunks();
      // Bounds how much a crash can lose on long-running chunks.
      if (timer.tick % persistEveryTicks == 0) _save();
    });
  }

  void _recoverStalledChunks() {
    final now = _nowMs();
    for (final c in _chunks) {
      if (c.status == ChunkStatus.downloading &&
          c.quality == ChunkQuality.stalled) {
        final since = _stalledSince[c.id];
        if (since == null) {
          _stalledSince[c.id] = now;
        } else if (now - since >= stallRecoveryMs) {
          _stalledSince.remove(c.id);
          addLog(level: DiagnosticLevel.warn, code: 'chunk.stall', params: {'id': c.id, 'duration': now - since});
          c.restart('stalled');
        }
      } else {
        _stalledSince.remove(c.id);
      }
    }
  }

  void _stopProgressTimer() {
    if (_progressTimer != null) {
      _progressTimer!.cancel();
      _progressTimer = null;
    }
    _emitProgress();
  }

  /// True when this download is running in HLS segment mode.
  bool get _isSegmentMode =>
      _chunks.isNotEmpty && _chunks.any((c) => c.isSegment);

  void _emitProgress() {
    final downloaded = downloadedBytes;
    final speed = _aggregate.totalSpeed;

    if (_isSegmentMode) {
      // HLS: progress is segment-based, not byte-based (total size unknown).
      final totalSegments = _chunks.length;
      final doneSegments = _chunks
          .where((c) =>
              c.status == ChunkStatus.completed ||
              c.status == ChunkStatus.reassigned)
          .length;
      final elapsed = _elapsedMs;
      emitter.emit(ProgressEvent(
        id,
        totalBytes: null,
        downloadedBytes: downloaded,
        totalSpeed: speed,
        activeChunks:
            _chunks.where((c) => c.status == ChunkStatus.downloading).length,
        percent:
            totalSegments > 0 ? doneSegments / totalSegments * 100 : null,
        etaMs: doneSegments > 0 && doneSegments < totalSegments
            ? (elapsed / doneSegments * (totalSegments - doneSegments)).round()
            : null,
        hlsSegmentsDone: doneSegments,
        hlsTotalSegments: totalSegments,
      ));
      return;
    }

    final total = totalBytes;
    emitter.emit(ProgressEvent(
      id,
      totalBytes: total,
      downloadedBytes: downloaded,
      totalSpeed: speed,
      activeChunks:
          _chunks.where((c) => c.status == ChunkStatus.downloading).length,
      percent: total != null && total > 0 ? downloaded / total * 100 : null,
      etaMs: total != null && speed > 0 && total >= downloaded
          ? ((total - downloaded) / speed * 1000).round()
          : null,
    ));
  }

  String _journalPath() => io.joinPath([cachePath, '$id$journalExt']);

  void _journalWrite(LogEvent event) {
    if (journal != true) return;
    final append = io.appendFile;
    if (append == null) return;
    final entry = {
      'downloadId': event.downloadId,
      'timestamp': event.timestamp,
      'level': event.level.name,
      'message': event.message,
    };
    final line = utf8.encode('${jsonEncode(entry)}\n');
    append(_journalPath(), line).catchError((_) {});
  }

  /// Writes the meta sidecar and log. Calls are serialised, and those made
  /// while another save is running share a single follow-up save.
  Future<void> persist() {
    final pending = _pendingSave;
    if (pending != null) return pending;
    final save = _saveChain.then((_) async {
      _pendingSave = null;
      if (!_disposed) await _writeSidecars();
    });
    _pendingSave = save;
    _saveChain = save.catchError((_) {});
    return save;
  }

  /// [persist] with failures ignored; the next save retries a failed one.
  Future<void> _save() => persist().catchError((_) {});

  Future<void> _writeSidecars() async {
    final locator = MetaLocator(dir: cachePath, id: id);
    _meta.state = dehydrateState(_state);
    if (_chunks.isNotEmpty) _meta.chunks = getChunkSnapshots();
    await persistMeta(io, locator, _meta);
    final count = _logs.length;
    if (count == _savedLogCount) return;
    try {
      await persistLogs(io, locator, _logs);
      _savedLogCount = count;
    } catch (_) {
      /* the log is informational; retried with the next save */
    }
  }
}

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

String _formatBytes(int n) {
  if (n >= 1000000000) return '${(n / 1e9).toStringAsFixed(2)} GB';
  if (n >= 1000000) return '${(n / 1e6).toStringAsFixed(1)} MB';
  if (n >= 1000) return '${(n / 1e3).toStringAsFixed(1)} KB';
  return '$n B';
}

String _formatDuration(int ms) {
  final secs = (ms / 1000).round();
  if (secs < 60) return '${secs}s';
  final mins = secs ~/ 60;
  if (mins < 60) return '${mins}m ${secs % 60}s';
  return '${mins ~/ 60}h ${mins % 60}m';
}

String _trimNum(double n) {
  if (n == n.roundToDouble()) return n.toInt().toString();
  return n.toString();
}

Object _failureOf(Chunk chunk) =>
    chunk.failure ??
    Exception(chunk.lastError ?? 'chunk ${chunk.id} failed');

/// Error text without Dart's class-name prefixes.
String _messageOf(Object err) {
  if (err is AbortError) return err.message;
  if (err is TransientAbort) return err.message;
  final text = err.toString();
  const prefix = 'Exception: ';
  return text.startsWith(prefix) ? text.substring(prefix.length) : text;
}

String _withoutQuery(String url) => url.replaceFirst(RegExp(r'[?#].*$'), '');
