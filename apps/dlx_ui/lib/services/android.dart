import 'dart:async';

import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../models/download_info.dart';
import '../util/format.dart';
import 'download_service.dart';
import 'downloads_api.dart';
import 'finish_watcher.dart';

/// The other end is AppHost.kt.
const androidChannel = MethodChannel('dlx/android');

/// The Download folder the user sees in the Files app.
Future<String> androidDownloadsFolder() async =>
    (await androidChannel.invokeMethod<String>('downloadsFolder'))!;

Future<void> androidOpenFile(String path) => _open('openFile', path);

Future<void> androidOpenLink(String url) => _open('openLink', url);

Future<int?> androidFreeBytes(String folder) =>
    androidChannel.invokeMethod<int>('freeBytes', folder);

/// Android can't open a certain folder, only its Downloads app.
Future<void> androidOpenDownloads() => _open('openDownloads');

Future<void> _open(String method, [String? path]) async {
  try {
    await androidChannel.invokeMethod<void>(method, path);
  } on PlatformException catch (e) {
    throw RequestError(e.message ?? tr('Android could not open it'));
  }
}

/// Connects the downloads to Android: keeps them running in the background
/// with a notification, and receives links from the share menu.
class AndroidHost {
  AndroidHost(this._service, {required this.onShared});

  final DownloadService _service;
  final void Function(AddRequest) onShared;

  FinishWatcher? _watcher;
  bool _active = false;
  bool _askedNotifications = false;
  DateTime _lastUpdate = DateTime(0);

  /// Android drops notifications that change more often than this.
  static const _updateInterval = Duration(seconds: 1);

  Future<void> start() async {
    androidChannel.setMethodCallHandler(_onCall);
    _watcher = FinishWatcher(_service, _finished);
    _service.addListener(_changed);
    _changed(); // downloads may have continued from the last time
    _service.ticker.addListener(_progress);
    // Also what arrived while we were starting.
    await _takeShared();
    // The answer shows when a download can't be saved.
    await androidChannel.invokeMethod<void>('askStorage');
  }

  void dispose() {
    androidChannel.setMethodCallHandler(null);
    _watcher?.dispose();
    _service.removeListener(_changed);
    _service.ticker.removeListener(_progress);
  }

  Future<void> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'shared':
        await _takeShared();
      case 'pauseAll':
        _service.pauseAll();
      case 'outOfTime':
        if (!_active) return;
        // Better than being stopped halfway through a write.
        _service.pauseAll();
        _notify(
          'paused',
          tr('Downloads paused'),
          tr('Android limits the time in the background. Open dlx to resume.'),
        );
    }
  }

  Future<void> _takeShared() async {
    final text = await androidChannel.invokeMethod<String>('takeShared');
    if (text != null) onShared(AddRequest(url: sharedAddress(text)));
  }

  void _changed() {
    _sendTexts();
    final active = _service.items.any((item) => item.info.phase.canPause);
    if (active == _active) return;
    _active = active;
    if (!active) {
      _send('idle');
      return;
    }
    if (!_askedNotifications) {
      _askedNotifications = true;
      _send('askNotifications');
    }
    _lastUpdate = DateTime(0);
    _progress();
  }

  void _finished(DownloadInfo info) {
    // Lists the file in other apps right away.
    if (info.phase == Phase.completed && info.streams.isEmpty) {
      _send('scan', _service.pathOf(info.id));
    }
    _notify(info.id, info.filename, describeFinish(info));
  }

  /// The language of [_sendTexts] last time.
  String? _textsIn;

  /// What the notification itself says, in the language of the app.
  void _sendTexts() {
    if (_textsIn == language) return;
    _textsIn = language;
    _send('texts', {
      'pauseAll': tr('Pause all'),
      'progress': tr('Progress'),
      'results': tr('Finished and failed downloads'),
    });
  }

  void _progress() {
    if (!_active) return;
    final now = DateTime.now();
    if (now.difference(_lastUpdate) < _updateInterval) return;
    _lastUpdate = now;
    _send(
      'progress',
      describeProgress([
        for (final item in _service.items)
          if (item.info.phase.canPause) item.info,
      ]),
    );
  }

  void _notify(String id, String title, String text) =>
      _send('notify', {'id': id, 'title': title, 'text': text});

  /// Notifications are extras: a problem with them must not stop downloads.
  void _send(String method, [Object? arguments]) => unawaited(
    androidChannel
        .invokeMethod<void>(method, arguments)
        .catchError((_) {}, test: (e) => e is PlatformException),
  );
}

/// The progress notification for the downloads that are running or queued.
Map<String, Object?> describeProgress(List<DownloadInfo> active) {
  var done = 0;
  var total = 0;
  var speed = 0;
  var known = active.isNotEmpty;
  for (final info in active) {
    done += info.downloadedBytes;
    total += info.totalBytes ?? 0;
    speed += info.speed;
    if ((info.totalBytes ?? 0) <= 0) known = false;
  }
  final fraction = known ? (done / total).clamp(0.0, 1.0) : null;
  return {
    'title': active.length == 1
        ? active.single.filename
        : tr('{n} downloads', {'n': active.length}),
    'text': [
      if (fraction != null) '${(fraction * 100).floor()}%',
      if (fraction == null && done > 0) formatBytes(done),
      formatSpeed(speed),
    ].join(' · '),
    'percent': fraction == null ? null : (fraction * 100).floor(),
  };
}

/// The first link in a shared text; apps often add a title or a sentence.
/// Without a link the text itself, so the user sees what came in.
String sharedAddress(String text) =>
    findAddresses(text).firstOrNull ?? text.trim().split('\n').first;
