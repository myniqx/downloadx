import '../l10n/l10n.dart';
import '../models/download_info.dart';
import '../util/errors.dart';
import '../util/format.dart';
import 'download_service.dart';

/// Reports downloads that have just been completed or failed.
class FinishWatcher {
  FinishWatcher(this._service, this._onFinished) {
    for (final item in _service.items) {
      _phases[item.id] = item.info.phase;
    }
    _service.addListener(_changed);
  }

  final DownloadService _service;
  final void Function(DownloadInfo) _onFinished;
  final Map<String, Phase> _phases = {};

  void dispose() => _service.removeListener(_changed);

  void _changed() {
    final items = _service.items;
    for (final item in items) {
      final info = item.info;
      final before = _phases[info.id];
      _phases[info.id] = info.phase;
      if (before == null || before == info.phase) continue;
      if (info.phase == Phase.completed || info.phase == Phase.failed) {
        _onFinished(info);
      }
    }
    final ids = {for (final item in items) item.id};
    _phases.removeWhere((id, _) => !ids.contains(id));
  }
}

/// The text of a notification about [info].
String describeFinish(DownloadInfo info) {
  if (info.phase == Phase.failed) return failureText(info);
  if (info.streams.isNotEmpty) return tr('Choose a quality to download');
  return tr('Download complete · {size}', {
    'size': formatBytes(info.downloadedBytes),
  });
}
