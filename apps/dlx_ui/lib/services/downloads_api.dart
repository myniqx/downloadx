import 'dart:io';

import 'package:downloadx/downloadx.dart';

/// Every web address in [text], without repetitions.
List<String> findAddresses(String text) => {
  for (final m in RegExp(
    r'https?://[^\s<>"]+',
    caseSensitive: false,
  ).allMatches(text))
    _withoutPunctuation(m[0]!),
}.toList();

/// Drops what belongs to the sentence around a link, but not the end of
/// "File_(1)".
String _withoutPunctuation(String url) {
  while (RegExp(r"""[.,;:!?'*)\]}]$""").hasMatch(url)) {
    final last = url[url.length - 1];
    final open = const {')': '(', ']': '[', '}': '{'}[last];
    if (open != null &&
        open.allMatches(url).length >= last.allMatches(url).length) {
      break;
    }
    url = url.substring(0, url.length - 1);
  }
  return url;
}

/// A mistake in a request, worded for the person or agent who made it.
class RequestError implements Exception {
  const RequestError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// What a new download window or the extension asks for.
class AddRequest {
  const AddRequest({
    required this.url,
    this.settings = const {},
    this.autoStart = true,
    this.duplicate = false,
  });

  final String url;

  /// Per-download settings by name, see [applyDownloadSettings].
  final Map<String, Object?> settings;
  final bool autoStart;

  /// Add the URL even if it is in the list already.
  final bool duplicate;

  Map<String, Object?> toJson() => {
    'url': url,
    'settings': settings,
    'autoStart': autoStart,
    'duplicate': duplicate,
  };

  factory AddRequest.fromJson(Map<String, dynamic> j) => AddRequest(
    url: j['url'] as String,
    settings: (j['settings'] as Map?)?.cast() ?? const {},
    autoStart: j['autoStart'] as bool? ?? true,
    duplicate: j['duplicate'] as bool? ?? false,
  );
}

/// What a URL turned out to be, before anything is downloaded.
class ProbeSummary {
  const ProbeSummary({
    required this.filename,
    required this.totalBytes,
    required this.acceptsRanges,
    required this.contentType,
    required this.isHls,
    required this.finalUrl,
    this.continues,
  });

  final String filename;
  final int? totalBytes;
  final bool acceptsRanges;
  final String? contentType;
  final bool isHls;
  final String finalUrl;

  /// An unfinished download of the same file from another address.
  final String? continues;

  factory ProbeSummary.of(ProbeResult p, {String? continues}) => ProbeSummary(
    continues: continues,
    filename: p.filename,
    totalBytes: p.totalSize,
    acceptsRanges: p.acceptsRanges,
    contentType: p.contentType,
    isHls: p.isHls,
    finalUrl: p.finalUrl,
  );

  Map<String, Object?> toJson() => {
    'filename': filename,
    'totalBytes': totalBytes,
    'acceptsRanges': acceptsRanges,
    'contentType': contentType,
    'isHls': isHls,
    'finalUrl': finalUrl,
    'continues': ?continues,
  };

  factory ProbeSummary.fromJson(Map<String, dynamic> j) => ProbeSummary(
    filename: j['filename'] as String,
    totalBytes: j['totalBytes'] as int?,
    acceptsRanges: j['acceptsRanges'] as bool,
    contentType: j['contentType'] as String?,
    isHls: j['isHls'] as bool,
    finalUrl: j['finalUrl'] as String,
    continues: j['continues'] as String?,
  );
}

typedef LogLine = ({int timestamp, DiagnosticLevel level, String message});

/// Everything the widgets can do with downloads. The main window talks to the
/// engine directly, download windows go through a connection to it.
abstract interface class DownloadsApi {
  Future<({String id, bool existed})> add(AddRequest request);
  Future<ProbeSummary> probe(String url, Map<String, String> headers);

  /// With [now] it doesn't wait for the scheduled hours.
  Future<void> start(String id, {bool now = false});
  Future<void> pause(String id);
  Future<void> restart(String id);

  /// Continues an unfinished download from another [url] of the same file.
  /// [headers] replace those of the download.
  Future<void> changeAddress(
    String id,
    String url, {
    Map<String, String>? headers,
  });

  /// Bytes that can be downloaded into [folder]; null when that isn't known.
  Future<int?> freeSpace(String folder);

  /// Takes the download off the list. A finished file is kept unless
  /// [deleteFile] is set.
  Future<void> remove(String id, {bool deleteFile = false});

  /// Changes per-download settings by name; null goes back to the global value.
  Future<void> configure(String id, Map<String, Object?> settings);
  Future<List<LogLine>> logs(String id);

  /// Text for a bug report or an agent.
  Future<String> report(String id);
  Future<void> openFile(String id);
  Future<void> showInFolder(String id);
}

/// Names accepted by [applyDownloadSettings], in the order they are shown.
const downloadSettingKeys = {
  'filename',
  'targetPath',
  'speedLimit',
  'targetChunkCount',
  'minChunkSize',
  'chunkMode',
  'maxRetries',
  'retryDelay',
  'retryBackoff',
  'journal',
  'headers',
  'description',
  'metadata',
};

/// Checks [settings] and returns the values in the engine's types. Null values
/// are kept: they mean "back to the global value".
Map<String, Object?> checkSettings(
  Map<String, Object?> settings,
  Set<String> allowed,
) {
  final result = <String, Object?>{};
  for (final MapEntry(:key, :value) in settings.entries) {
    if (!allowed.contains(key)) {
      throw RequestError(
        'Unknown setting "$key". Available: ${allowed.join(', ')}',
      );
    }
    Never bad(String expected) => throw RequestError('$key must be $expected');
    int integer(int min) =>
        value is num && value >= min && value == value.toInt()
        ? value.toInt()
        : bad('a whole number of at least $min');

    result[key] = value == null
        ? null
        : switch (key) {
            'maxParallel' || 'targetChunkCount' || 'minChunkSize' => integer(1),
            'requestTimeout' => integer(1),
            'speedLimit' || 'maxRetries' || 'retryDelay' => integer(0),
            'retryBackoff' =>
              value is num && value >= 1
                  ? value
                  : bad('a number of at least 1'),
            'chunkMode' =>
              ChunkMode.values.asNameMap()[value] ??
                  bad(
                    'one of ${ChunkMode.values.map((m) => m.name).join(', ')}',
                  ),
            'journal' => value is bool ? value : bad('true or false'),
            'headers' || 'metadata' =>
              value is Map
                  ? value.map((k, v) => MapEntry('$k', '$v'))
                  : bad('an object with text values'),
            'filename' => value is String ? plainFilename(value) : bad('text'),
            'targetPath' =>
              value is String && File(value.trim()).isAbsolute
                  ? value.trim()
                  : bad('an absolute path'),
            _ =>
              value is String && value.trim().isNotEmpty
                  ? value.trim()
                  : bad('text'),
          };
  }
  return result;
}

/// A name without directories, so a web page or agent can't write elsewhere.
String plainFilename(String name) {
  final base = name
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_')
      .trim();
  if (base.isEmpty || RegExp(r'^\.+$').hasMatch(base)) {
    throw const RequestError('filename must be a plain file name');
  }
  return base;
}

/// Applies settings that went through [checkSettings] to a live download.
/// `headers` and `metadata` replace what was there.
void applyDownloadSettings(Download d, Map<String, Object?> settings) {
  for (final MapEntry(:key, :value) in settings.entries) {
    switch (key) {
      case 'filename':
        d.setFilename(value as String?);
      case 'targetPath':
        d.setTargetPath(value as String?);
      case 'speedLimit':
        d.setSpeedLimit(value as int?);
      case 'targetChunkCount':
        d.setTargetChunkCount(value as int?);
      case 'minChunkSize':
        d.setMinChunkSize(value as int?);
      case 'chunkMode':
        d.setChunkMode(value as ChunkMode?);
      case 'maxRetries':
        d.setMaxRetries(value as int?);
      case 'retryDelay':
        d.setRetryDelay(value as int?);
      case 'retryBackoff':
        d.setRetryBackoff(value as num?);
      case 'journal':
        d.setJournal(value as bool?);
      case 'description':
        d.setDescription(value as String?);
      case 'headers':
        d.clearHeaders();
        if (value != null) d.setHeaders(value as Map<String, String>);
      case 'metadata':
        d.clearMetadata();
        if (value != null) d.setMetadata(value as Map<String, String>);
    }
  }
}

/// The same settings as options for a new download.
DownloadOptions downloadOptions(Map<String, Object?> s, {String? id}) =>
    DownloadOptions(
      id: id,
      filename: s['filename'] as String?,
      targetPath: s['targetPath'] as String?,
      speedLimit: s['speedLimit'] as int?,
      targetChunkCount: s['targetChunkCount'] as int?,
      minChunkSize: s['minChunkSize'] as int?,
      chunkMode: s['chunkMode'] as ChunkMode?,
      maxRetries: s['maxRetries'] as int?,
      retryDelay: s['retryDelay'] as int?,
      retryBackoff: s['retryBackoff'] as num?,
      journal: s['journal'] as bool?,
      headers: s['headers'] as Map<String, String>?,
      description: s['description'] as String?,
      metadata: s['metadata'] as Map<String, String>?,
    );
