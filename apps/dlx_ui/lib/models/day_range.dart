/// A daily period, in minutes since midnight. It may go past midnight; when
/// both ends are the same it covers the whole day.
class DayRange {
  const DayRange(this.from, this.to);
  final int from;
  final int to;

  static const _day = 24 * 60;

  bool contains(DateTime time) {
    final now = time.hour * 60 + time.minute;
    if (from == to) return true;
    return from < to ? now >= from && now < to : now >= from || now < to;
  }

  static bool isMinute(Object? v) => v is int && v >= 0 && v < _day;
}

/// "09:30"
String formatClock(int minutes) =>
    '${'${minutes ~/ 60}'.padLeft(2, '0')}:${'${minutes % 60}'.padLeft(2, '0')}';

/// "9", "9:30" or "09.30" as minutes; null when it isn't a time.
int? parseClock(String text) {
  final m = RegExp(r'^(\d{1,2})(?:[:.](\d{2}))?$').firstMatch(text.trim());
  if (m == null) return null;
  final hours = int.parse(m[1]!);
  final minutes = int.parse(m[2] ?? '0');
  return hours < 24 && minutes < 60 ? hours * 60 + minutes : null;
}
