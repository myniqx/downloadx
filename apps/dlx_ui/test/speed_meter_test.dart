import 'package:dlx_ui/services/speed_meter.dart';
import 'package:downloadx/downloadx.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('measures bytes per sample instead of single reads', () {
    var now = 0;
    final meter = SpeedMeter(() => now);
    void at(int ms, Map<String, int> bytes) {
      now = ms;
      meter.sample([
        for (final MapEntry(:key, :value) in bytes.entries)
          ChunkSnapshot(
            id: key,
            offset: 0,
            length: 1000000,
            downloadedBytes: value,
            status: ChunkStatus.downloading,
            quality: ChunkQuality.good,
            retries: 0,
          ),
      ]);
    }

    // Bytes from before a resume are no speed.
    at(0, {'a': 5000});
    expect(meter.total, 0);
    at(500, {'a': 6000});
    expect(meter.total, 2000);
    // A new connection counts from its first byte.
    at(1000, {'a': 7000, 'b': 500});
    expect(meter.chunks, {'a': 2000.0, 'b': 1000.0});
    // Two samples in the same millisecond must not divide by zero.
    at(1000, {'a': 9000, 'b': 500});
    expect(meter.total.isFinite, isTrue);
    // Starting over makes the counter go backwards.
    at(1500, {'a': 0});
    expect(meter.total, greaterThanOrEqualTo(0));
  });
}
