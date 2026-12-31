import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloadx/downloadx.dart';
import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import '../models/day_range.dart';
import '../models/download_info.dart';
import '../models/download_item.dart';
import '../models/settings.dart';
import 'disk_space.dart';
import 'downloads_api.dart';
import 'file_actions.dart';
import 'speed_history.dart';
import 'speed_meter.dart';

/// Owns the engine. Everything that controls downloads — the main window, the
/// download windows, the browser extension and agents — goes through here.
///
/// Notifies when the list, a phase or the settings change. Progress is reported
/// by the individual [DownloadItem]s, and [ticker] advances the charts.
class DownloadService extends ChangeNotifier implements DownloadsApi {
  DownloadService._(
    this._manager,
    this._store,
    this._settings,
    this._session,
    this._cachePath,
    this._now,
  );

  static Future<DownloadService> open({
    required String supportDir,
    required String downloadsDir,
    DownloadxIo? io,
    DateTime Function() now = DateTime.now,
  }) async {
    final store = SettingsStore(
      '$supportDir${Platform.pathSeparator}settings.json',
      Settings(targetPath: downloadsDir, mcpToken: newToken()),
    );
    final settings = await store.load();
    // Also keeps a freshly generated token.
    await store.save(settings);
    useLanguage(settings.language);
    final cachePath = '$supportDir${Platform.pathSeparator}cache';
    final manager = await createDownloadX(
      DownloadXConfig(
        io: io,
        targetPath: settings.targetPath,
        cachePath: cachePath,
        maxParallel: settings.maxParallel,
        speedLimit: settings.limitAt(now()),
        targetChunkCount: settings.targetChunkCount,
        minChunkSize: settings.minChunkSize,
        chunkMode: settings.chunkMode,
        maxRetries: settings.maxRetries,
        retryDelay: settings.retryDelay,
        retryBackoff: settings.retryBackoff,
        requestTimeout: settings.requestTimeout,
        journal: settings.journal,
        headers: settings.headers,
      ),
    );
    final service = DownloadService._(
      manager,
      store,
      settings,
      File('$supportDir${Platform.pathSeparator}session.json'),
      cachePath,
      now,
    );
    manager.list().forEach(service._track);
    for (final d in manager.list()) {
      if (d.state == DownloadState.completed) service._pinFolder(d.id);
    }
    manager.emitter.on(service._onEvent);
    service._limit = settings.limitAt(now());
    service._open = settings.mayRunAt(now());
    await service._restoreSession();
    service._timer = Timer.periodic(tickInterval, (_) => service._tick());
    return service;
  }

  /// Metadata key that links a stream to its playlist, as in the CLI.
  static const _streamOf = 'streamOf';

  static const tickInterval = Duration(milliseconds: 500);

  final DownloadX _manager;
  final SettingsStore _store;
  Timer? _timer;

  Settings _settings;
  Settings get settings => _settings;

  final Map<String, DownloadItem> _items = {};

  /// Started, but waiting for a free slot. The engine doesn't report this.
  final Set<String> _queued = {};
  final Map<String, SpeedMeter> _meters = {};

  final DateTime Function() _now;

  /// Queued here, not in the engine, until the scheduled hours begin.
  final List<String> _held = [];

  /// Started by the user regardless of the scheduled hours.
  final Set<String> _urgent = {};

  /// Whether the schedule lets downloads run, and the speed limit in effect.
  bool _open = true;
  int _limit = 0;

  /// The total speed limit in effect now, 0 for none.
  int get speedLimit => _limit;

  /// Remembers what was active, to continue it after a restart.
  final File _session;
  final String _cachePath;

  /// Speed of each running download, for the overall chart.
  final SpeedHistory totalHistory = SpeedHistory(capacity: 120);
  final ValueNotifier<int> ticker = ValueNotifier(0);

  /// Newest first.
  List<DownloadItem> get items =>
      _items.values.toList()
        ..sort((a, b) => b.info.addedAt.compareTo(a.info.addedAt));

  DownloadItem? item(String id) => _items[id];

  /// Ids of what waits to be downloaded, the next one first.
  List<String> get waiting => [..._manager.queued, ..._held];

  int get totalSpeed =>
      _items.values.fold(0, (sum, item) => sum + item.info.speed);

  int count(bool Function(Phase) test) =>
      _items.values.where((item) => test(item.info.phase)).length;

  // -- Commands ---------------------------------------------------------------

  @override
  Future<({String id, bool existed})> add(AddRequest request) async {
    final url = checkUrl(request.url);
    final settings = checkSettings(request.settings, downloadSettingKeys);
    if (!request.duplicate) {
      final existing = _manager.list().where((d) => d.url == url).firstOrNull;
      if (existing != null) return (id: existing.id, existed: true);
    }
    // The engine derives the id from the URL, a second copy needs its own.
    final taken = _manager.list().any((d) => d.url == url);
    final id = taken
        ? newToken().replaceAll(RegExp('[^A-Za-z0-9]'), 'x')
        : null;
    final download = await _manager.addUrl(
      url,
      downloadOptions(settings, id: id),
    );
    _track(download);
    notifyListeners();
    if (request.autoStart) await start(download.id);
    return (id: download.id, existed: false);
  }

  @override
  Future<ProbeSummary> probe(String url, Map<String, String> headers) async {
    try {
      final found = await probeUrl(
        ProbeOptions(
          fetch: _manager.io.fetch,
          url: checkUrl(url),
          headers: {..._manager.headers, ...headers},
          timeoutMs: 15000,
        ),
      );
      return ProbeSummary.of(found, continues: _unfinishedLike(found)?.id);
    } on RequestError {
      rethrow;
    } catch (err) {
      throw RequestError(describeError(err));
    }
  }

  /// A download that [found] could complete: signed links get a new address
  /// every time.
  Download? _unfinishedLike(ProbeResult found) {
    if ((found.totalSize ?? 0) == 0) return null;
    for (final d in _manager.list()) {
      if (d.state != DownloadState.completed &&
          d.url != found.url &&
          d.downloadedBytes > 0 &&
          d.totalBytes == found.totalSize &&
          d.meta.finalUrl != null &&
          filenameFromUrl(d.meta.finalUrl!) ==
              filenameFromUrl(found.finalUrl)) {
        return d;
      }
    }
    return null;
  }

  @override
  Future<void> changeAddress(
    String id,
    String url, {
    Map<String, String>? headers,
  }) async {
    final d = _require(id);
    final address = checkUrl(url);
    if (d.state == DownloadState.completed) {
      throw const RequestError('This download is already finished');
    }
    if (_manager.list().any((other) => other != d && other.url == address)) {
      throw const RequestError('This address is already in your list');
    }
    await pause(id);
    await d.whenIdle();
    if (headers != null) {
      d.clearHeaders();
      d.setHeaders(headers);
    }
    d.setUrl(address);
    await start(id);
  }

  @override
  Future<int?> freeSpace(String folder) async {
    // Data is collected in the cache first.
    final free = await Future.wait([freeBytes(folder), freeBytes(_cachePath)]);
    return free.nonNulls.fold<int?>(
      null,
      (least, n) => least == null || n < least ? n : least,
    );
  }

  @override
  Future<void> start(String id, {bool now = false}) async {
    final d = _require(id);
    if (d.state == DownloadState.completed) return;
    final idle = !d.isRunning || d.isStopping;
    // Before start(): a free slot makes it run right away.
    if (idle) _queued.add(id);
    if (now) {
      _urgent.add(id);
      _held.remove(id);
    }
    if (_open || _urgent.contains(id)) {
      await _manager.start(id);
    } else if (idle && !_held.contains(id)) {
      _held.add(id);
    }
    _refresh(id);
    notifyListeners();
  }

  @override
  Future<void> pause(String id) async {
    _require(id);
    _forgetQueued(id);
    _manager.pause(id);
    _refresh(id);
    notifyListeners();
  }

  void _forgetQueued(String id) {
    _queued.remove(id);
    _held.remove(id);
    _urgent.remove(id);
  }

  Future<void> startAll() async {
    // Oldest first, the order they were added in.
    for (final item in items.reversed) {
      if (item.info.phase.canStart) await start(item.id);
    }
  }

  void pauseAll() {
    _queued.clear();
    _held.clear();
    _urgent.clear();
    _manager.pause();
    _items.keys.forEach(_refresh);
    notifyListeners();
  }

  /// Moves a waiting download to [position] in [waiting], 0 being next.
  void moveInQueue(String id, int position) {
    if (_held.remove(id)) {
      _held.insert(
        (position - _manager.queued.length).clamp(0, _held.length),
        id,
      );
    } else if (!_manager.moveInQueue(id, position)) {
      throw const RequestError('This download is not waiting');
    }
    notifyListeners();
  }

  /// Downloads again from the start, with the same settings.
  @override
  Future<void> restart(String id) async {
    final old = _require(id);
    final meta = old.meta;
    final options = DownloadOptions(
      id: id,
      filename: meta.filename,
      targetPath: meta.targetPath,
      chunkMode: meta.chunkMode,
      targetChunkCount: meta.targetChunkCount,
      speedLimit: meta.speedLimit,
      minChunkSize: meta.minChunkSize,
      journal: meta.journal,
      maxRetries: meta.maxRetries,
      retryDelay: meta.retryDelay,
      retryBackoff: meta.retryBackoff,
      headers: meta.headers,
      description: meta.description,
      metadata: meta.metadata,
    );
    _forgetQueued(id);
    await _manager.clear(id);
    await _manager.addUrl(old.url, options);
    await start(id);
  }

  @override
  Future<void> remove(String id, {bool deleteFile = false}) async {
    final d = _require(id);
    final file = deleteFile && d.state == DownloadState.completed
        ? File(d.targetFilePath)
        : null;
    _forgetQueued(id);
    _meters.remove(id);
    // Not disposed: a widget may still hold it for this frame.
    _items.remove(id);
    notifyListeners();
    await _manager.clear(id);
    if (file != null && await file.exists()) await file.delete();
  }

  Future<void> clearCompleted() async {
    final done = items.where((i) => i.info.phase == Phase.completed);
    await Future.wait([for (final item in done) remove(item.id)]);
  }

  @override
  Future<void> configure(String id, Map<String, Object?> settings) async {
    final d = _require(id);
    final checked = checkSettings(settings, downloadSettingKeys);
    if (d.state == DownloadState.completed &&
        (checked.containsKey('filename') ||
            checked.containsKey('targetPath'))) {
      throw const RequestError(
        'The file is finished and can no longer be moved',
      );
    }
    applyDownloadSettings(d, checked);
    _refresh(id);
  }

  @override
  Future<List<LogLine>> logs(String id) async => _require(id).renderedLogs;

  @override
  Future<String> report(String id) async => _require(id).describeText();

  @override
  Future<void> openFile(String id) async => openPath(_finishedPath(id));

  @override
  Future<void> showInFolder(String id) async => revealPath(_finishedPath(id));

  String? pathOf(String id) => _manager.getDownload(id)?.targetFilePath;

  /// Path of a finished file.
  String _finishedPath(String id) {
    final d = _require(id);
    if (d.state != DownloadState.completed) {
      throw const RequestError('The download is not finished yet');
    }
    if (item(id)?.info.streams.isNotEmpty ?? false) {
      throw const RequestError('A playlist has no file, choose a quality');
    }
    return d.targetFilePath;
  }

  /// Changes settings by name. With [override] they also replace what single
  /// downloads set for themselves.
  Future<void> updateSettings(
    Map<String, Object?> changes, {
    bool override = false,
  }) async {
    final engine = {
      for (final e in changes.entries)
        if (Settings.engineKeys.contains(e.key)) e.key: e.value,
    };
    checkSettings(engine, Settings.engineKeys);
    final next = _settings.merge(changes);
    _settings = next;

    if (engine.containsKey('targetPath')) {
      _manager.setTargetPath(next.targetPath);
      if (override) _eachUnfinished((d) => d.setTargetPath(null));
    }
    if (engine.containsKey('speedLimit')) {
      if (override) _eachUnfinished((d) => d.setSpeedLimit(null));
    }
    if (engine.containsKey('maxParallel')) {
      _manager.setMaxParallel(next.maxParallel);
    }
    if (engine.containsKey('targetChunkCount')) {
      _manager.setTargetChunkCount(next.targetChunkCount, override: override);
    }
    if (engine.containsKey('minChunkSize')) {
      _manager.setMinChunkSize(next.minChunkSize, override: override);
    }
    if (engine.containsKey('chunkMode')) {
      _manager.setChunkMode(next.chunkMode, override: override);
    }
    if (engine.containsKey('maxRetries')) {
      _manager.setMaxRetries(next.maxRetries, override: override);
    }
    if (engine.containsKey('retryDelay')) {
      _manager.setRetryDelay(next.retryDelay, override: override);
    }
    if (engine.containsKey('retryBackoff')) {
      _manager.setRetryBackoff(next.retryBackoff, override: override);
    }
    if (engine.containsKey('requestTimeout')) {
      _manager.setRequestTimeout(next.requestTimeout);
    }
    if (engine.containsKey('journal')) {
      _manager.setJournal(next.journal, override: override);
    }
    if (engine.containsKey('headers')) {
      _manager.clearHeaders();
      _manager.setHeaders(next.headers);
    }
    useLanguage(next.language);
    await _followSchedule();
    _items.keys.forEach(_refresh);
    notifyListeners();
    await _store.save(next);
  }

  /// Completes when [id] is finished, failed, paused or removed.
  Future<void> whenSettled(String id) async {
    final done = Completer<void>();
    void check() {
      final phase = _items[id]?.info.phase;
      if ((phase == null || !phase.canPause) && !done.isCompleted) {
        done.complete();
      }
    }

    addListener(check);
    check();
    await done.future.whenComplete(() => removeListener(check));
  }

  // -- Schedule and session ---------------------------------------------------

  /// Applies the hours in the settings to the current time.
  Future<void> _followSchedule() async {
    final time = _now();
    final limit = _settings.limitAt(time);
    if (limit != _limit) {
      _limit = limit;
      _manager.setSpeedLimit(limit);
      if (!_closing) notifyListeners();
    }
    final open = _settings.mayRunAt(time);
    if (open == _open) return;
    _open = open;
    if (open) {
      _urgent.clear();
      final held = [..._held];
      _held.clear();
      for (final id in held) {
        await start(id);
      }
      return;
    }
    for (final id in _active()) {
      if (_urgent.contains(id)) continue;
      _manager.pause(id);
      _queued.add(id);
      _held.add(id);
      _refresh(id);
    }
    notifyListeners();
  }

  /// What is running, then what waits.
  List<String> _active() {
    final waits = waiting;
    return [
      for (final item in items.reversed)
        if (item.info.phase.canPause && !waits.contains(item.id)) item.id,
      ...waits,
    ];
  }

  bool _closing = false;
  String _savedSession = '';
  Future<void> _savingSession = Future.value();

  @override
  void notifyListeners() {
    super.notifyListeners();
    _saveSession();
  }

  void _saveSession() {
    if (_closing || _restoring) return;
    final session = jsonEncode(_active());
    if (session == _savedSession) return;
    _savedSession = session;
    _savingSession = _savingSession
        .then((_) => _session.writeAsString(session))
        // Costs the user a click after the next start, nothing more.
        .then((_) {}, onError: (_) {});
  }

  bool _restoring = false;

  Future<void> _restoreSession() async {
    if (!_settings.resumeOnStart) return;
    _restoring = true;
    try {
      final ids = jsonDecode(await _session.readAsString()) as List;
      for (final id in ids) {
        if (_items[id]?.info.phase.canStart ?? false) await start(id as String);
      }
    } catch (_) {
      // First start, or an unreadable file.
    } finally {
      _restoring = false;
    }
    _saveSession();
  }

  // -- Internals --------------------------------------------------------------

  void _eachUnfinished(void Function(Download) change) => _manager
      .list()
      .where((d) => d.state != DownloadState.completed)
      .forEach(change);

  Download _require(String id) =>
      _manager.getDownload(id) ??
      (throw RequestError('No download with id "$id"'));

  /// Remembers where a finished file is, so that choosing another download
  /// folder later doesn't make us look for it there.
  void _pinFolder(String id) {
    final d = _manager.getDownload(id);
    if (d != null && d.meta.targetPath == null) d.setTargetPath(d.targetPath);
  }

  void _track(Download d) =>
      _items.putIfAbsent(d.id, () => DownloadItem(_describe(d)));

  DownloadInfo _describe(Download d) => DownloadInfo.of(
    d,
    queued: _queued.contains(d.id),
    startsAt: _held.contains(d.id) ? formatClock(_settings.scheduleFrom) : null,
    speeds: _meters[d.id],
    streams: d.state == DownloadState.completed ? _streamsOf(d.id) : const {},
  );

  /// The best quality first.
  Map<String, String> _streamsOf(String playlist) {
    // The engine names them "Video 1280x720.ts" or "Video 800kbps.ts".
    int quality(Download d) => int.parse(
      RegExp(r'(\d+)(x\d+|kbps)\.\w+$').firstMatch(d.filename)?[1] ?? '0',
    );
    final streams = [
      for (final d in _manager.list())
        if (d.meta.metadata?[_streamOf] == playlist) d,
    ]..sort((a, b) => quality(b).compareTo(quality(a)));
    return {for (final d in streams) d.id: d.filename};
  }

  /// An HLS master playlist "completes" by adding one download per quality,
  /// which the engine doesn't announce.
  void _adoptStreams(String playlist) {
    for (final d in _manager.list()) {
      if (_items.containsKey(d.id)) continue;
      d.setMetadata({_streamOf: playlist});
      _track(d);
    }
  }

  void _refresh(String id) {
    final d = _manager.getDownload(id);
    if (d != null) _items[id]?.update(_describe(d));
  }

  /// Once the server has named the file, its kind decides the folder.
  void _sortIntoFolder(String id) {
    final d = _manager.getDownload(id);
    if (d == null || d.meta.targetPath != null) return;
    final folder = _settings.folderFor(d.filename);
    if (folder == d.targetPath) return;
    if (_manager.io is NativeIo) {
      try {
        // The engine has already made sure that its own folder exists.
        Directory(folder).createSync(recursive: true);
      } on FileSystemException {
        return; // the main folder will do
      }
    }
    d.setTargetPath(folder);
  }

  void _onEvent(DownloadEvent e) {
    final id = e.downloadId;
    if (!_items.containsKey(id)) return;
    switch (e) {
      case StateChangeEvent() || CompletedEvent() || ErrorEvent():
        final state = _manager.getDownload(id)?.state;
        if (state == DownloadState.probing) _queued.remove(id);
        if (state == DownloadState.downloading) _sortIntoFolder(id);
        if (state == DownloadState.completed) {
          _pinFolder(id);
          _adoptStreams(id);
        }
        if (state != DownloadState.downloading) _meters.remove(id);
        _refresh(id);
        notifyListeners();
      default:
        break;
    }
  }

  void _tick() {
    unawaited(_followSchedule());
    final frame = <String, double>{};
    for (final item in _items.values) {
      if (!item.info.phase.isRunning) continue;
      final d = _manager.getDownload(item.id);
      if (d == null) continue;
      (_meters[item.id] ??= SpeedMeter()).sample(d.getChunkSnapshots());
      _refresh(item.id);
      item.tick();
      frame[item.id] = item.info.speed.toDouble();
    }
    // Redrawing an unchanged chart would keep an idle app busy.
    if (frame.isEmpty && totalHistory.isFlat) return;
    totalHistory.push(frame);
    ticker.value++;
  }

  /// Pauses everything and waits until progress is on disk.
  Future<void> shutdown() async {
    _timer?.cancel();
    // What is active now continues after the next start.
    _closing = true;
    await _savingSession;
    final running = _manager.list().where((d) => d.isRunning).toList();
    _manager.pause();
    await Future.wait([for (final d in running) d.whenIdle()])
        .timeout(const Duration(seconds: 5), onTimeout: () => const []);
    await Future.wait([for (final d in running) d.persist()]);
  }

  @override
  void dispose() {
    _timer?.cancel();
    ticker.dispose();
    super.dispose();
  }
}

/// The trimmed URL, or a [RequestError] when it can't be downloaded.
String checkUrl(String input) {
  final url = input.trim();
  final uri = Uri.tryParse(url);
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty) {
    throw const RequestError('Enter an http or https address');
  }
  return url;
}

/// Drops the exception class name from messages shown to people.
String describeError(Object err) =>
    err.toString().replaceFirst(RegExp(r'^[A-Za-z]*(Exception|Error):? ?'), '');
