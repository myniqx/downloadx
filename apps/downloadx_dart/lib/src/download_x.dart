import 'dart:async';

import 'config.dart';
import 'constants.dart';
import 'download.dart';
import 'events.dart';
import 'io.dart';
import 'key2log.dart';
import 'meta.dart';
import 'native_io.dart';
import 'throttle.dart';
import 'types.dart';

/// Manager: a registry of [Download]s with a `maxParallel` queue, event relay,
/// and a manager-wide shared bandwidth throttle.
class DownloadX implements DlxContext {
  final EventEmitter emitter = EventEmitter();

  final Map<String, Download> _downloads = {};
  final Map<String, void Function()> _unrelay = {};
  final List<Download> _queue = [];
  int _maxParallel;
  String _targetPath;
  final String _cachePath;
  final DownloadXConfig _baseConfig;
  final DownloadxIo _io;

  /// Manager-wide bandwidth cap shared by ALL downloads (0 = unlimited).
  /// Per-download `speedLimit` still applies on top.
  final Throttle _sharedThrottle;

  /// Removals in progress; re-adding the same id waits for them.
  final Map<String, Future<void>> _clearing = {};

  /// Running downloads whose end will wake up the queue.
  final Set<Download> _watched = {};

  DownloadX(DownloadXConfig config)
      // Setters change these values, so don't write into the caller's object.
      : _baseConfig = _copyConfig(config),
        _io = config.io ?? NativeIo(),
        _maxParallel = config.maxParallel ?? DefaultConfig.maxParallel,
        _targetPath = config.targetPath,
        _cachePath = config.cachePath ?? config.targetPath,
        _sharedThrottle =
            Throttle(config.speedLimit ?? DefaultConfig.speedLimit);

  /// Scans `cachePath` for persisted meta files and rebuilds the in-memory
  /// download list. Safe to call multiple times.
  Future<void> restoreFromCache() async {
    final metas = await listMetaFiles(_io, _cachePath);
    for (final meta in metas) {
      if (_downloads.containsKey(meta.id)) continue;
      final logs = await loadLogs(_io, MetaLocator(dir: _cachePath, id: meta.id));
      final download = Download.fromMeta(meta, this, logs);
      final unrelay = download.emitter.pipeTo(emitter);
      _downloads[meta.id] = download;
      _unrelay[meta.id] = unrelay;
    }
  }

  /// Register a new download. Returns the [Download] handle for imperative
  /// control. Pass `autoStart: true` to begin immediately.
  @override
  Future<Download> addUrl(String url,
      [DownloadOptions options = const DownloadOptions()]) async {
    var id = options.id ?? _hashUrl(url);
    await _clearing[id];
    var existing = _downloads[id];
    // The id may belong to a download that has moved on to another address.
    while (options.id == null && existing != null && existing.url != url) {
      id = _hashUrl(id);
      await _clearing[id];
      existing = _downloads[id];
    }
    if (existing != null) return existing;
    final download = Download(id, url, options, this);
    final unrelay = download.emitter.pipeTo(emitter);
    _downloads[id] = download;
    _unrelay[id] = unrelay;

    await download.persist();

    if (options.autoStart == true) {
      unawaited(start(id));
    }
    return download;
  }

  /// Begin a single download (honours maxParallel — queues if full).
  Future<void> start([String? id]) async {
    if (id == null) {
      for (final d in _downloads.values) {
        _enqueue(d);
      }
    } else {
      final d = _downloads[id];
      if (d == null) throw ArgumentError('DownloadX: unknown id $id');
      _enqueue(d);
    }
    _pump();
  }

  /// Ids of the downloads waiting for a free slot, next one first.
  List<String> get queued => [for (final d in _queue) d.id];

  /// Move a waiting download to [position] in the queue, 0 being next.
  /// Returns false when it isn't waiting.
  bool moveInQueue(String id, int position) {
    final from = _queue.indexWhere((d) => d.id == id);
    if (from == -1) return false;
    final download = _queue.removeAt(from);
    _queue.insert(position.clamp(0, _queue.length), download);
    return true;
  }

  /// Pause one (or all, when [id] omitted) downloads.
  void pause([String? id]) {
    if (id == null) {
      _queue.clear();
      for (final d in _downloads.values) {
        d.pause();
      }
      return;
    }
    final d = _downloads[id];
    if (d == null) return;
    d.pause();
    _queue.remove(d);
  }

  /// Cancel and delete the part file, meta sidecar, and journal for one (or
  /// all) downloads. Works on completed downloads too.
  Future<void> clear([String? id]) async {
    if (id == null) {
      // Empty the queue first, or finishing runs would launch what's in it.
      _queue.clear();
      await Future.wait(_downloads.keys.toList().map(_remove));
      return;
    }
    await (_clearing[id] ?? _remove(id));
  }

  Future<void> _remove(String id) {
    final download = _downloads.remove(id);
    if (download == null) return Future.value();
    _queue.remove(download);
    final unrelay = _unrelay.remove(id);
    return _clearing[id] = download.clear().whenComplete(() {
      unrelay?.call();
      // Block body: returning the removed future would deadlock.
      _clearing.remove(id);
    });
  }

  /// Returns the [Download] with [id], or null when not registered.
  Download? operator [](String id) => _downloads[id];

  /// Returns the [Download] with [id], or null when not registered.
  Download? getDownload(String id) => _downloads[id];

  /// Returns all registered downloads sorted by registration time.
  List<Download> list() {
    final all = _downloads.values.toList();
    all.sort((a, b) => a.meta.addedAt.compareTo(b.meta.addedAt));
    return all;
  }

  /// Compact status reports for every registered download.
  List<DownloadDescription> describeAll() =>
      list().map((d) => d.describe()).toList();

  /// Manager-wide bandwidth cap shared by all downloads. 0 = unlimited.
  void setSpeedLimit(int? bytesPerSec) =>
      _sharedThrottle.setCapacity(bytesPerSec ?? DefaultConfig.speedLimit);

  @override
  num get speedLimit => _sharedThrottle.capacityBytesPerSec;

  /// Change the maximum number of concurrent downloads. Triggers a queue pump.
  void setMaxParallel(int n) {
    if (n < 1) throw ArgumentError('maxParallel must be >= 1');
    _maxParallel = n;
    _pump();
  }

  @override
  int get maxParallel => _maxParallel;

  /// Change the global target directory for future downloads.
  void setTargetPath(String path) => _targetPath = path;

  @override
  String get targetPath => _targetPath;

  @override
  String get cachePath => _cachePath;

  /// Upper bound on live chunks per download. Only updates downloads still
  /// carrying the old global value; pass `override` to force all.
  void setTargetChunkCount(int? n, {bool override = false}) {
    final effective = n ?? DefaultConfig.targetChunkCount;
    final old = _baseConfig.targetChunkCount ?? DefaultConfig.targetChunkCount;
    _baseConfig.targetChunkCount = effective;
    for (final dl in _downloads.values) {
      if (override || dl.targetChunkCount == old) dl.setTargetChunkCount(effective);
    }
  }

  @override
  int get targetChunkCount =>
      _baseConfig.targetChunkCount ?? DefaultConfig.targetChunkCount;

  /// Minimum bytes remaining before a chunk can be split. Only updates
  /// downloads still carrying the old global value; pass `override` to force all.
  void setMinChunkSize(int? bytes, {bool override = false}) {
    final effective = bytes ?? DefaultConfig.minChunkSize;
    final old = _baseConfig.minChunkSize ?? DefaultConfig.minChunkSize;
    _baseConfig.minChunkSize = effective;
    for (final dl in _downloads.values) {
      if (override || dl.minChunkSize == old) dl.setMinChunkSize(effective);
    }
  }

  @override
  int get minChunkSize =>
      _baseConfig.minChunkSize ?? DefaultConfig.minChunkSize;

  /// Toggle NDJSON journal writing. Only updates downloads still carrying the
  /// old global value; pass `override` to force all.
  void setJournal(bool? enabled, {bool override = false}) {
    final effective = enabled ?? false;
    final old = _baseConfig.journal ?? false;
    _baseConfig.journal = effective;
    for (final dl in _downloads.values) {
      if (override || dl.journal == old) dl.setJournal(effective);
    }
  }

  @override
  bool get journal => _baseConfig.journal ?? false;

  @override
  DownloadxIo get io => _io;

  @override
  Map<String, String> get headers => _baseConfig.headers ?? const {};

  /// Chunking strategy for downloads without their own `chunkMode`.
  @override
  ChunkMode get chunkMode => _baseConfig.chunkMode ?? DefaultConfig.chunkMode;

  /// Merge HTTP headers into the global headers config.
  /// null value for a key removes that header; see [clearHeaders].
  void setHeaders(Map<String, String?> patch) {
    final current = {...?_baseConfig.headers};
    for (final entry in patch.entries) {
      if (entry.value == null) {
        current.remove(entry.key);
      } else {
        current[entry.key] = entry.value!;
      }
    }
    _baseConfig.headers = current.isEmpty ? null : current;
  }

  /// Clear all global headers.
  void clearHeaders() => _baseConfig.headers = null;

  /// Chunking strategy; `single` stops further splits. null
  /// restores the default. Downloads with their own value keep it unless
  /// `override` is set.
  void setChunkMode(ChunkMode? value, {bool override = false}) {
    _baseConfig.chunkMode = value ?? DefaultConfig.chunkMode;
    if (!override) return;
    for (final dl in _downloads.values) {
      dl.setChunkMode(null);
    }
  }

  /// Retries per request before it fails; takes effect on the next failure. null
  /// restores the default. Downloads with their own value keep it unless
  /// `override` is set.
  void setMaxRetries(int? value, {bool override = false}) {
    _baseConfig.maxRetries = value ?? DefaultConfig.maxRetries;
    if (!override) return;
    for (final dl in _downloads.values) {
      dl.setMaxRetries(null);
    }
  }

  /// Base delay (ms) between retries; takes effect on the next request. null
  /// restores the default. Downloads with their own value keep it unless
  /// `override` is set.
  void setRetryDelay(int? value, {bool override = false}) {
    _baseConfig.retryDelay = value ?? DefaultConfig.retryDelay;
    if (!override) return;
    for (final dl in _downloads.values) {
      dl.setRetryDelay(null);
    }
  }

  /// Multiplier applied to the delay after every retry. null
  /// restores the default. Downloads with their own value keep it unless
  /// `override` is set.
  void setRetryBackoff(num? value, {bool override = false}) {
    _baseConfig.retryBackoff = value ?? DefaultConfig.retryBackoff;
    if (!override) return;
    for (final dl in _downloads.values) {
      dl.setRetryBackoff(null);
    }
  }

  /// Network idle timeout (ms) for all downloads. null restores the default.
  void setRequestTimeout(int? ms) =>
      _baseConfig.requestTimeout = ms ?? DefaultConfig.requestTimeout;

  @override
  int get maxRetries => _baseConfig.maxRetries ?? DefaultConfig.maxRetries;

  @override
  int get retryDelay => _baseConfig.retryDelay ?? DefaultConfig.retryDelay;

  @override
  num get retryBackoff =>
      _baseConfig.retryBackoff ?? DefaultConfig.retryBackoff;

  @override
  int get speedSampleWindow =>
      _baseConfig.speedSampleWindow ?? DefaultConfig.speedSampleWindow;

  @override
  int get requestTimeout =>
      _baseConfig.requestTimeout ?? DefaultConfig.requestTimeout;

  @override
  Throttle get sharedThrottle => _sharedThrottle;

  @override
  void addLog({
    DiagnosticLevel level = DiagnosticLevel.info,
    required LogCode code,
    Map<String, dynamic>? params,
  }) {
    // stub — manager-level context has no single download log
  }

  /// Returns the current effective global config as a JSON-compatible map.
  Map<String, Object?> getConfig() => {
        'targetPath': _targetPath,
        'cachePath': _cachePath,
        'maxParallel': _maxParallel,
        'speedLimit': _sharedThrottle.capacityBytesPerSec,
        'targetChunkCount': targetChunkCount,
        'minChunkSize': minChunkSize,
        'maxRetries': maxRetries,
        'retryDelay': retryDelay,
        'retryBackoff': retryBackoff,
        'speedSampleWindow': speedSampleWindow,
        'requestTimeout': requestTimeout,
        'chunkMode': chunkMode.name,
        'journal': journal,
        'headers': {...headers},
      };

  void _enqueue(Download download) {
    if (download.state == DownloadState.completed) return;
    // A download that is still pausing has to run again afterwards.
    if (download.isRunning && !download.isStopping) return;
    if (!_queue.contains(download)) _queue.add(download);
  }

  /// Starts queued downloads while fewer than `maxParallel` are running.
  void _pump() {
    var running = 0;
    for (final d in _downloads.values) {
      if (!d.isRunning) continue;
      running += 1;
      _watch(d);
    }
    while (running < _maxParallel && _queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      unawaited(next.start());
      _watch(next);
      running += 1;
    }
  }

  /// Pumps the queue once [download] ends, no matter who started it.
  void _watch(Download download) {
    if (!_watched.add(download)) return;
    unawaited(download.whenIdle().whenComplete(() {
      _watched.remove(download);
      _pump();
    }));
  }
}

DownloadXConfig _copyConfig(DownloadXConfig config) => DownloadXConfig(
      io: config.io,
      targetPath: config.targetPath,
      cachePath: config.cachePath,
      maxParallel: config.maxParallel,
      chunkMode: config.chunkMode,
      targetChunkCount: config.targetChunkCount,
      minChunkSize: config.minChunkSize,
      maxRetries: config.maxRetries,
      retryDelay: config.retryDelay,
      retryBackoff: config.retryBackoff,
      speedSampleWindow: config.speedSampleWindow,
      speedLimit: config.speedLimit,
      headers: {...?config.headers},
      requestTimeout: config.requestTimeout,
      journal: config.journal,
    );

/// Build a [DownloadX] and rehydrate any persisted downloads in `cachePath`.
/// Restored downloads stay in their last persisted state (no autostart).
Future<DownloadX> createDownloadX(DownloadXConfig config) async {
  final dx = DownloadX(config);
  await dx.restoreFromCache();
  return dx;
}

/// Deterministic 16-char id from a URL. FNV-1a folded into hex (no crypto
/// dependency). Byte-for-byte compatible with the TypeScript implementation.
String _hashUrl(String url) {
  var h1 = 0x811c9dc5;
  var h2 = 0x01000193;
  for (var i = 0; i < url.length; i += 1) {
    final code = url.codeUnitAt(i);
    h1 = _imul32(h1 ^ code, 0x01000193);
    h2 = _imul32(h2 + code, 0x85ebca6b);
  }
  final hex = h1.toRadixString(16).padLeft(8, '0') +
      h2.toRadixString(16).padLeft(8, '0');
  return hex.substring(0, 16);
}

/// 32-bit integer multiply with the same low-32-bit result as JS `Math.imul`,
/// returned unsigned (matching the TS code's `>>> 0`).
int _imul32(int a, int b) {
  a &= 0xffffffff;
  b &= 0xffffffff;
  final aLo = a & 0xffff;
  final aHi = (a >>> 16) & 0xffff;
  final bLo = b & 0xffff;
  final bHi = (b >>> 16) & 0xffff;
  final lo = aLo * bLo;
  final mid = ((aHi * bLo) + (aLo * bHi)) & 0xffffffff;
  return (lo + ((mid << 16) & 0xffffffff)) & 0xffffffff;
}
