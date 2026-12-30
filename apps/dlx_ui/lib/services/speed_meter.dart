import 'package:downloadx/downloadx.dart';

/// Speed of a download as people expect to see it: bytes that arrived between
/// regular samples, slightly smoothed. The engine's own reading compares two
/// network reads, which can be a millisecond apart and then jumps wildly.
class SpeedMeter {
  SpeedMeter([int Function()? now])
    : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const _weight = 0.4; // of the newest sample

  final int Function() _now;
  int? _at;
  int _bytes = 0;
  Map<String, int> _chunkBytes = {};

  /// Bytes per second.
  double total = 0;

  /// Bytes per second of each open connection, by chunk id.
  Map<String, double> chunks = {};

  void sample(List<ChunkSnapshot> snapshots) {
    final now = _now();
    final at = _at;
    final elapsed = at == null ? 0 : now - at;
    if (at != null && elapsed <= 0) return;

    double next(double? previous, int before, int after) {
      final speed = (after - before).clamp(0, after) * 1000 / elapsed;
      return previous == null || previous == 0
          ? speed
          : previous + (speed - previous) * _weight;
    }

    final bytes = snapshots.fold(0, (sum, c) => sum + c.downloadedBytes);
    final speeds = <String, double>{};
    if (at != null) {
      total = next(total, _bytes, bytes);
      for (final c in snapshots) {
        if (c.status != ChunkStatus.downloading) continue;
        // A chunk that is new since the last sample began at zero.
        speeds[c.id] = next(
          chunks[c.id],
          _chunkBytes[c.id] ?? 0,
          c.downloadedBytes,
        );
      }
    }
    chunks = speeds;
    _at = now;
    _bytes = bytes;
    _chunkBytes = {for (final c in snapshots) c.id: c.downloadedBytes};
  }
}
