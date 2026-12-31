import 'dart:math';

import 'package:downloadx/downloadx.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../models/download_info.dart';
import '../../services/speed_history.dart';
import '../../util/format.dart';
import '../theme.dart';

/// The progress of a download. Where the parts are known, each fills from its
/// own start, which shows what the parallel connections are doing.
class DownloadBar extends StatelessWidget {
  const DownloadBar({super.key, required this.info, this.height = 6});

  final DownloadInfo info;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = colors.phase(info.phase);
    final total = info.totalBytes;
    final parts =
        !info.isHls &&
        total != null &&
        total > 0 &&
        info.chunks.isNotEmpty &&
        info.phase != Phase.completed;
    return Semantics(
      label: tr('Progress'),
      value: formatPercent(info.progress),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(height / 2),
        child: SizedBox(
          height: height,
          child: parts
              ? CustomPaint(
                  size: Size.infinite,
                  painter: _PartsPainter(
                    info.chunks,
                    total,
                    colors.raised,
                    color,
                    colors.bad,
                  ),
                )
              : LinearProgressIndicator(
                  // An endless animation only while something is happening.
                  value: info.progress ?? (info.phase.isRunning ? null : 0),
                  minHeight: height,
                  color: color,
                  backgroundColor: colors.raised,
                ),
        ),
      ),
    );
  }
}

class _PartsPainter extends CustomPainter {
  _PartsPainter(this.chunks, this.total, this.track, this.fill, this.stalled);

  final List<ChunkSnapshot> chunks;
  final int total;
  final Color track;
  final Color fill;
  final Color stalled;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = track;
    canvas.drawRect(Offset.zero & size, paint);
    for (final c in chunks) {
      if (c.downloadedBytes <= 0) continue;
      final slow =
          c.status == ChunkStatus.failed ||
          (c.status == ChunkStatus.downloading &&
              c.quality == ChunkQuality.stalled);
      paint.color = slow ? stalled : fill;
      canvas.drawRect(
        Rect.fromLTWH(
          c.offset / total * size.width,
          0,
          // Also visible when only a few bytes have arrived.
          max(1, c.downloadedBytes / total * size.width),
          size.height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_PartsPainter old) => true;
}

/// Recent speed as a stacked area, one band per connection or download. The
/// highest value is labelled, a line marks the speed limit.
class SpeedChart extends StatelessWidget {
  const SpeedChart({
    super.key,
    required this.history,
    this.limit = 0,
    this.height = 96,
    this.labels = true,
  });

  final SpeedHistory history;
  final int limit;
  final double height;
  final bool labels;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    var peak = 0.0;
    for (final f in history.frames) {
      peak = max(peak, f.values.fold(0, (a, b) => a + b));
    }
    return Semantics(
      label: tr('Speed over time, highest {speed}', {
        'speed': formatSpeed(peak),
      }),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _AreaPainter(
                  history,
                  history.revision,
                  peak,
                  limit,
                  colors,
                ),
              ),
            ),
            if (labels && peak > 0)
              Text(
                formatSpeed(peak),
                style: TextSizes.small.copyWith(color: colors.faint),
              ),
          ],
        ),
      ),
    );
  }
}

class _AreaPainter extends CustomPainter {
  _AreaPainter(this.history, this.revision, this.peak, this.limit, this.colors);

  final SpeedHistory history;
  final int revision;
  final double peak;
  final int limit;
  final DlxColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final frames = history.frames;
    final base = Paint()
      ..color = colors.line
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(0, size.height - .5),
      Offset(size.width, size.height - .5),
      base,
    );
    if (peak <= 0 || frames.length < 2) return;

    final scale = (size.height - 4) / (peak * 1.1);
    final step = size.width / (history.capacity - 1);
    // New values enter on the right.
    final left = size.width - (frames.length - 1) * step;
    final ids = <String>{for (final f in frames) ...f.keys}.toList();
    var below = List<double>.filled(frames.length, 0);

    for (final (i, id) in ids.indexed) {
      final top = [
        for (final (j, f) in frames.indexed) below[j] + (f[id] ?? 0),
      ];
      double y(double v) => size.height - v * scale;
      final area = Path()..moveTo(left, y(top.first));
      for (var j = 1; j < top.length; j++) {
        area.lineTo(left + j * step, y(top[j]));
      }
      for (var j = top.length - 1; j >= 0; j--) {
        area.lineTo(left + j * step, y(below[j]));
      }
      canvas.drawPath(
        area..close(),
        Paint()..color = colors.series(i).withValues(alpha: .45),
      );
      below = top;
    }

    final outline = Path()..moveTo(left, size.height - below.first * scale);
    for (var j = 1; j < below.length; j++) {
      outline.lineTo(left + j * step, size.height - below[j] * scale);
    }
    canvas.drawPath(
      outline,
      Paint()
        ..color = colors.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeJoin = StrokeJoin.round,
    );

    final limitY = size.height - limit * scale;
    if (limit > 0 && limitY > 0) {
      final dash = Paint()
        ..color = colors.warn
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 8) {
        canvas.drawLine(Offset(x, limitY), Offset(x + 4, limitY), dash);
      }
    }
  }

  @override
  bool shouldRepaint(_AreaPainter old) =>
      old.revision != revision ||
      old.history != history ||
      old.colors != colors ||
      old.limit != limit;
}

/// What each connection is doing right now.
class ConnectionList extends StatelessWidget {
  const ConnectionList({super.key, required this.info});

  final DownloadInfo info;
  static const _shown = 16;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final active =
        info.chunks
            .where(
              (c) =>
                  c.status == ChunkStatus.downloading ||
                  c.status == ChunkStatus.failed,
            )
            .toList()
          ..sort((a, b) => a.offset.compareTo(b.offset));
    if (active.isEmpty) {
      return Text(
        tr('No open connections'),
        style: TextSizes.small.copyWith(color: colors.muted),
      );
    }
    return Column(
      children: [
        for (final c in active.take(_shown))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: c.length > 0 && c.length < unknownSizeLength
                          ? (c.downloadedBytes / c.length).clamp(0, 1)
                          : 0,
                      minHeight: 4,
                      color: _color(colors, c),
                      backgroundColor: colors.raised,
                    ),
                  ),
                ),
                const SizedBox(width: Gap.m),
                SizedBox(
                  width: 150,
                  child: Text(
                    _label(c),
                    textAlign: TextAlign.end,
                    style: TextSizes.number.copyWith(
                      fontSize: 12,
                      color: colors.muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (active.length > _shown)
          Text(
            tr('and {n} more', {'n': active.length - _shown}),
            style: TextSizes.small.copyWith(color: colors.muted),
          ),
      ],
    );
  }

  static Color _color(DlxColors colors, ChunkSnapshot c) =>
      c.status == ChunkStatus.failed
      ? colors.bad
      : switch (c.quality) {
          ChunkQuality.good => colors.accent,
          ChunkQuality.poor => colors.warn,
          ChunkQuality.stalled => colors.bad,
        };

  String _label(ChunkSnapshot c) {
    if (c.status == ChunkStatus.failed) return tr('failed');
    final speed = formatSpeed(info.chunkSpeeds[c.id] ?? 0);
    final note = c.retries > 0
        ? tr('retry {n}', {'n': c.retries})
        : c.quality == ChunkQuality.good
        ? null
        : c.quality == ChunkQuality.poor
        ? tr('slow')
        : tr('stalled');
    return note == null ? speed : '$note · $speed';
  }
}
