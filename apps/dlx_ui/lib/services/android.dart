import 'dart:async';

import 'package:flutter/services.dart';

import '../models/download_info.dart';
import '../util/format.dart';
import 'download_service.dart';
import 'downloads_api.dart';

/// The other end is AppHost.kt.
const androidChannel = MethodChannel('dlx/android');

/// The Download folder the user sees in the Files app.
Future<String> androidDownloadsFolder() async =>
    (await androidChannel.invokeMethod<String>('downloadsFolder'))!;

Future<void> androidOpenFile(String path) => _open('openFile', path);

/// Android can't open a certain folder, only its Downloads app.
Future<void> androidOpenDownloads() => _open('openDownloads');

Future<void> _open(String method, [String? path]) async {
  try {
    await androidChannel.invokeMethod<void>(method, path);
  } on PlatformException catch (e) {
    throw RequestError(e.message ?? 'Android could not open it');
  }
}

/// Connects the downloads to Android: keeps them running in the background
/// with a notification, and receives links from the share menu.
class AndroidHost {
  AndroidHost(this._service, {required this.onShared});

  final DownloadService _service;
  final void Function(AddRequest) onShared;

  /// The last phase of each download, to see which ones just ended.
  final Map<String, Phase> _phases = {};
  bool _active = false;
  bool _askedNotifications = false;
  DateTime _lastUpdate = DateTime(0);

  /// Android drops notifications that change more often than this.
  static const _updateInterval = Duration(seconds: 1);

  Future<void> start() async {
    androidChannel.setMethodCallHandler(_onCall);
    for (final item in _service.items) {
      _phases[item.id] = item.info.phase;
    }
    _service.addListener(_changed);
    _service.ticker.addListener(_progress);
    // Also what arrived while we were starting.
    await _takeShared();
    // The answer shows when a download can't be saved.
    await androidChannel.invokeMethod<void>('askStorage');
  }

  void dispose() {
    androidChannel.setMethodCallHandler(null);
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
          'Downloads paused',
          'Android limits the time in the background. Open dlx to resume.',
        );
    }
  }

  Future<void> _takeShared() async {
    final text = await androidChannel.invokeMethod<String>('takeShared');
    if (text != null) onShared(AddRequest(url: sharedAddress(text)));
  }

  void _changed() {
    final items = _service.items;
    for (final item in items) {
      final info = item.info;
      final before = _phases[info.id];
      _phases[info.id] = info.phase;
      if (before == null || before == info.phase) continue;
      if (info.phase == Phase.completed) {
        _completed(info);
      } else if (info.phase == Phase.failed) {
        _notify(info.id, info.filename, info.error ?? 'Download failed');
      }
    }
    final ids = {for (final item in items) item.id};
    _phases.removeWhere((id, _) => !ids.contains(id));

    final active = items.any((item) => item.info.phase.canPause);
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

  void _completed(DownloadInfo info) {
    if (info.streams.isNotEmpty) {
      _notify(info.id, info.filename, 'Choose a quality to download');
      return;
    }
    // Lists the file in other apps right away.
    _send('scan', _service.pathOf(info.id));
    _notify(
      info.id,
      info.filename,
      'Download complete · ${formatBytes(info.downloadedBytes)}',
    );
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
        : '${active.length} downloads',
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
String sharedAddress(String text) {
  final match = RegExp(
    r'https?://[^\s<>"]+',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return text.trim().split('\n').first;
  var url = match[0]!;
  // Punctuation of the sentence around it, but not the end of "File_(1)".
  while (RegExp(r'''[.,;:!?'*)\]}]$''').hasMatch(url)) {
    final last = url[url.length - 1];
    final open = const {')': '(', ']': '[', '}': '{'}[last];
    if (open != null &&
        open.allMatches(url).length >= last.allMatches(url).length) {
      break;
    }
    url = url.substring(0, url.length - 1);
  }
  return url;
}
