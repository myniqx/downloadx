import 'package:flutter/foundation.dart';

import '../services/speed_history.dart';
import 'download_info.dart';

/// One download as the widgets see it: the latest [info] plus the recent speed
/// of each chunk. Notifies when either changes.
class DownloadItem extends ChangeNotifier {
  DownloadItem(this._info);

  DownloadInfo _info;
  DownloadInfo get info => _info;
  String get id => _info.id;

  final SpeedHistory speedHistory = SpeedHistory();

  void update(DownloadInfo info) {
    _info = info;
    notifyListeners();
  }

  /// Adds one frame to the speed chart; called at a steady rate.
  void tick() {
    if (_info.phase != Phase.downloading) return;
    // Segments of a stream come and go too fast to show one by one.
    speedHistory.push(
      _info.isHls ? {'all': _info.speed.toDouble()} : _info.chunkSpeeds,
    );
  }
}
