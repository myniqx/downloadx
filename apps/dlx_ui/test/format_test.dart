import 'package:dlx_ui/util/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sizes use units of 1024', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1536), '1.5 KB');
    expect(formatBytes(2 * 1024 * 1024), '2.0 MB');
    expect(formatBytes(3 * 1024 * 1024 * 1024), '3.00 GB');
    expect(formatSpeed(1024), '1.0 KB/s');
  });

  test('percent only says 100 when done', () {
    expect(formatPercent(null), '—');
    expect(formatPercent(0.9999), '99.9%');
    expect(formatPercent(1), '100%');
  });

  test('durations', () {
    expect(formatDuration(5000), '5s');
    expect(formatDuration(90000), '1m 30s');
    expect(formatDuration(3700000), '1h 1m');
    expect(formatDuration(90000000), '1d 1h');
  });

  test('sizes can be typed in many ways', () {
    expect(parseBytes('2 MB'), 2 << 20);
    expect(parseBytes('500k'), 500 << 10);
    expect(parseBytes('1,5 GiB/s'), 1610612736);
    expect(parseBytes('100'), 100);
    for (final bad in ['', 'fast', '-1', '2 XB']) {
      expect(parseBytes(bad), isNull, reason: bad);
    }
  });

  test('a number without a unit is seconds', () {
    expect(parseDuration('30'), 30000);
    expect(parseDuration('500 ms'), 500);
    expect(parseDuration('2m'), 120000);
    expect(parseDuration('soon'), isNull);
  });

  test('field text reads back as the same value', () {
    for (final n in [0, 1, 1000, 1024, 1536, 5000000, 1 << 20, 3 << 30]) {
      expect(parseBytes(editBytes(n)), n);
      expect(parseDuration(editDuration(n)), n);
    }
  });
}
