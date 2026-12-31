/// Sizes and durations as text and back. Units are powers of 1024 both ways,
/// like in the CLI, so what is shown can be typed in again.
library;

import '../l10n/l10n.dart';

String formatBytes(num bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = unit == 0 ? 0 : (unit >= 3 ? 2 : 1);
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

String formatSpeed(num bytesPerSec) => '${formatBytes(bytesPerSec)}/s';

String formatDuration(int ms) {
  final secs = (ms / 1000).round();
  if (secs < 60) return tr('{s}s', {'s': secs});
  final mins = secs ~/ 60;
  if (mins < 60) return tr('{m}m {s}s', {'m': mins, 's': secs % 60});
  final hours = mins ~/ 60;
  if (hours < 24) return tr('{h}h {m}m', {'h': hours, 'm': mins % 60});
  return tr('{d}d {h}h', {'d': hours ~/ 24, 'h': hours % 24});
}

/// Rounds down: 100% means done.
String formatPercent(double? fraction) => switch (fraction) {
  null => '—',
  >= 1 => '100%',
  _ => '${((fraction * 1000).floor() / 10).toStringAsFixed(1)}%',
};

/// A size for an input field: exact, with the largest unit that fits.
String editBytes(int bytes) {
  const units = [('GB', 1 << 30), ('MB', 1 << 20), ('KB', 1 << 10)];
  for (final (name, size) in units) {
    final value = bytes / size;
    if (value >= 1 && (value * 100).roundToDouble() == value * 100) {
      return '${_plain(value)} $name';
    }
  }
  return '$bytes B';
}

/// "2 MB", "500k", "1.5g" or plain bytes; null when it isn't a size.
int? parseBytes(String text) {
  final m = RegExp(r'^(\d+(?:[.,]\d+)?)\s*([kmgt]?)i?b?(?:/s)?$')
      .firstMatch(text.trim().toLowerCase());
  if (m == null) return null;
  const factors = {
    '': 1,
    'k': 1 << 10,
    'm': 1 << 20,
    'g': 1 << 30,
    't': 1 << 40,
  };
  final value = double.parse(m[1]!.replaceAll(',', '.'));
  return (value * factors[m[2]]!).round();
}

String editDuration(int ms) =>
    ms % 1000 == 0 && ms > 0 ? '${ms ~/ 1000} s' : '$ms ms';

/// "30 s", "500ms", "2m"; a plain number means seconds. Null when it isn't one.
int? parseDuration(String text) {
  final m = RegExp(r'^(\d+(?:[.,]\d+)?)\s*(ms|s|m|h)?$')
      .firstMatch(text.trim().toLowerCase());
  if (m == null) return null;
  const factors = {'ms': 1, 's': 1000, 'm': 60000, 'h': 3600000};
  return (double.parse(m[1]!.replaceAll(',', '.')) * factors[m[2] ?? 's']!)
      .round();
}

String _plain(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
