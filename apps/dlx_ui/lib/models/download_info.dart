import 'package:downloadx/downloadx.dart';

import '../l10n/l10n.dart';
import '../services/speed_meter.dart';

/// What the user sees as the state of a download. Adds `queued` to the engine's
/// states, which only knows "not running yet".
enum Phase {
  idle('Not started'),
  queued('Queued'),
  connecting('Connecting'),
  downloading('Downloading'),
  paused('Paused'),
  completed('Completed'),
  failed('Failed'),
  cancelled('Cancelled');

  const Phase(this._label);
  final String _label;
  String get label => tr(_label);

  bool get isRunning => this == connecting || this == downloading;
  bool get canPause => isRunning || this == queued;
  bool get canStart => !canPause && this != completed;

  static Phase of(DownloadState state, {required bool queued}) => queued
      ? Phase.queued
      : switch (state) {
          DownloadState.idle => Phase.idle,
          DownloadState.probing => Phase.connecting,
          DownloadState.downloading => Phase.downloading,
          DownloadState.paused => Phase.paused,
          DownloadState.completed => Phase.completed,
          DownloadState.error => Phase.failed,
          DownloadState.cancelled => Phase.cancelled,
        };
}

/// An immutable picture of one download. The main window reads it straight from
/// the engine, download windows receive it as JSON; the widgets can't tell.
class DownloadInfo {
  final String id;
  final String url;
  final String filename;
  final Phase phase;
  final int? totalBytes;
  final int downloadedBytes;
  final int speed;
  final int? etaMs;
  final int elapsedMs;
  final int addedAt;

  /// "01:00" while it waits for the scheduled hours to begin.
  final String? startsAt;
  final int? completedAt;
  final String? error;
  final String? description;
  final Map<String, String> metadata;
  final bool isHls;
  final int? segmentsDone;
  final int? segmentsTotal;

  /// The qualities of an HLS master playlist, as id and file name. Each one is
  /// a download of its own; the playlist itself has no file.
  final Map<String, String> streams;
  final bool? acceptsRanges;
  final String? contentType;
  final List<ChunkSnapshot> chunks;

  /// Current speed of each active chunk, by chunk id.
  final Map<String, double> chunkSpeeds;

  /// Values in effect, whether set here or inherited.
  final Map<String, Object?> config;

  /// Names in [config] that this download sets itself.
  final Set<String> overrides;

  const DownloadInfo({
    required this.id,
    required this.url,
    required this.filename,
    required this.phase,
    required this.totalBytes,
    required this.downloadedBytes,
    required this.speed,
    required this.etaMs,
    required this.elapsedMs,
    required this.addedAt,
    this.startsAt,
    required this.completedAt,
    required this.error,
    required this.description,
    required this.metadata,
    required this.isHls,
    required this.segmentsDone,
    required this.segmentsTotal,
    this.streams = const {},
    required this.acceptsRanges,
    required this.contentType,
    required this.chunks,
    required this.chunkSpeeds,
    required this.config,
    required this.overrides,
  });

  factory DownloadInfo.of(
    Download d, {
    required bool queued,
    String? startsAt,
    SpeedMeter? speeds,
    Map<String, String> streams = const {},
  }) {
    final desc = d.describe();
    final meta = d.meta;
    final phase = Phase.of(d.state, queued: queued);
    final total = desc.totalBytes;
    final speed = phase == Phase.downloading ? (speeds?.total ?? 0).round() : 0;
    return DownloadInfo(
      id: d.id,
      url: d.url,
      filename: _displayName(d),
      phase: phase,
      totalBytes: desc.totalBytes,
      downloadedBytes: desc.downloadedBytes,
      speed: speed,
      etaMs: switch (phase) {
        Phase.downloading when total == null => desc.etaMs,
        Phase.downloading when speed > 0 =>
          ((total! - desc.downloadedBytes) / speed * 1000).round(),
        _ => null,
      },
      elapsedMs: desc.elapsedMs,
      addedAt: desc.addedAt,
      startsAt: startsAt,
      completedAt: desc.completedAt,
      error: desc.errorMessage?.replaceFirst(RegExp('^probe: '), ''),
      description: desc.description,
      metadata: desc.metadata ?? const {},
      isHls: meta.isHls || desc.hlsTotalSegments != null,
      segmentsDone: desc.hlsSegmentsDone,
      segmentsTotal: desc.hlsTotalSegments,
      streams: streams,
      acceptsRanges: d.probe == null && meta.finalUrl == null
          ? null
          : meta.acceptsRanges,
      contentType: meta.contentType,
      chunks: d.getChunkSnapshots(),
      chunkSpeeds: speeds?.chunks ?? const {},
      config: {
        'targetPath': d.targetPath,
        'speedLimit': d.speedLimit.toInt(),
        'targetChunkCount': d.targetChunkCount,
        'minChunkSize': d.minChunkSize,
        'chunkMode': d.chunkMode.name,
        'maxRetries': d.maxRetries,
        'retryDelay': d.retryDelay,
        'retryBackoff': d.retryBackoff,
        'journal': d.journal,
        'headers': meta.headers ?? const <String, String>{},
      },
      overrides: {
        if (meta.targetPath != null) 'targetPath',
        if (meta.speedLimit != null) 'speedLimit',
        if (meta.targetChunkCount != null) 'targetChunkCount',
        if (meta.minChunkSize != null) 'minChunkSize',
        if (meta.chunkMode != null) 'chunkMode',
        if (meta.maxRetries != null) 'maxRetries',
        if (meta.retryDelay != null) 'retryDelay',
        if (meta.retryBackoff != null) 'retryBackoff',
        if (meta.journal != null) 'journal',
      },
    );
  }

  /// Until the server has answered, the engine only has a generated name.
  static String _displayName(Download d) {
    if (d.meta.filename == null && d.probe == null) {
      return filenameFromUrl(d.url) ?? d.url;
    }
    return d.filename;
  }

  /// 0–1, or null while the size is unknown.
  double? get progress {
    if (phase == Phase.completed) return 1;
    final total = totalBytes;
    if (!isHls && total != null && total > 0) {
      return (downloadedBytes / total).clamp(0, 1);
    }
    final segments = segmentsTotal;
    if (segments != null && segments > 0) {
      return ((segmentsDone ?? 0) / segments).clamp(0, 1);
    }
    return null;
  }

  int get activeChunks =>
      chunks.where((c) => c.status == ChunkStatus.downloading).length;

  Map<String, Object?> toJson() => {
    'id': id,
    'url': url,
    'filename': filename,
    'phase': phase.name,
    'totalBytes': totalBytes,
    'downloadedBytes': downloadedBytes,
    'speed': speed,
    'etaMs': etaMs,
    'elapsedMs': elapsedMs,
    'addedAt': addedAt,
    'startsAt': startsAt,
    'completedAt': completedAt,
    'error': error,
    'description': description,
    'metadata': metadata,
    'isHls': isHls,
    'segmentsDone': segmentsDone,
    'segmentsTotal': segmentsTotal,
    'streams': streams,
    'acceptsRanges': acceptsRanges,
    'contentType': contentType,
    'chunks': [for (final c in chunks) c.toJson()],
    'chunkSpeeds': chunkSpeeds,
    'config': config,
    'overrides': overrides.toList(),
  };

  factory DownloadInfo.fromJson(Map<String, dynamic> j) => DownloadInfo(
    id: j['id'] as String,
    url: j['url'] as String,
    filename: j['filename'] as String,
    phase: Phase.values.byName(j['phase'] as String),
    totalBytes: j['totalBytes'] as int?,
    downloadedBytes: j['downloadedBytes'] as int,
    speed: j['speed'] as int,
    etaMs: j['etaMs'] as int?,
    elapsedMs: j['elapsedMs'] as int,
    addedAt: j['addedAt'] as int,
    startsAt: j['startsAt'] as String?,
    completedAt: j['completedAt'] as int?,
    error: j['error'] as String?,
    description: j['description'] as String?,
    metadata: (j['metadata'] as Map).cast(),
    isHls: j['isHls'] as bool,
    segmentsDone: j['segmentsDone'] as int?,
    segmentsTotal: j['segmentsTotal'] as int?,
    streams: (j['streams'] as Map).cast(),
    acceptsRanges: j['acceptsRanges'] as bool?,
    contentType: j['contentType'] as String?,
    chunks: [
      for (final c in j['chunks'] as List)
        ChunkSnapshot.fromJson(c as Map<String, dynamic>),
    ],
    chunkSpeeds: (j['chunkSpeeds'] as Map).map(
      (k, v) => MapEntry(k as String, (v as num).toDouble()),
    ),
    config: (j['config'] as Map).cast(),
    overrides: (j['overrides'] as List).cast<String>().toSet(),
  );
}
