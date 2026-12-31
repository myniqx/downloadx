import 'package:nativeapi/nativeapi.dart';

import '../l10n/l10n.dart';
import '../models/download_info.dart';
import 'download_service.dart';
import 'finish_watcher.dart';

/// Tells the user about finished downloads through the desktop.
class DesktopNotifier {
  DesktopNotifier(
    this._service, {
    required this.isWatched,
    required this.onShow,
  });

  final DownloadService _service;

  /// Whether the user is looking at the list anyway.
  final bool Function() isWatched;

  /// Shows a download in the app.
  final void Function(String id) onShow;

  void start() {
    final system = NotificationManager.instance;
    if (!system.isSupported() ||
        !system.initializeForApp(
          'dlx',
          NotificationShortcutPolicy.requireCreate,
        )) {
      return;
    }
    system.addListener((event) {
      if (event case NotificationActivatedEvent(:final argument?)) {
        _activated(Uri.splitQueryString(argument));
      }
    });
    FinishWatcher(_service, _finished);
  }

  void _finished(DownloadInfo info) {
    if (!_service.settings.notifications || isWatched()) return;
    NotificationManager.instance.showLocal(
      info.id,
      info.filename,
      '',
      describeFinish(info),
      false,
      [for (final (label, _) in _actions(info)) label],
    );
  }

  List<(String, Future<void> Function())> _actions(DownloadInfo info) => [
    if (info.phase == Phase.failed)
      (tr('Try again'), () => _service.start(info.id))
    else if (info.streams.isEmpty) ...[
      (tr('Open'), () => _service.openFile(info.id)),
      (tr('Show in folder'), () => _service.showInFolder(info.id)),
    ],
  ];

  Future<void> _activated(Map<String, String> args) async {
    final info = _service.item(args['tag'] ?? '')?.info;
    if (info == null) return;
    final actions = _actions(info);
    final index = int.tryParse(args['index'] ?? '0') ?? 0;
    if (args['action'] != 'button' || index >= actions.length) {
      return onShow(info.id);
    }
    try {
      await actions[index].$2();
    } catch (_) {
      onShow(info.id); // the file is gone, for example
    }
  }
}
