import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:downloadx/downloadx.dart';

enum AppThemeMode { system, light, dark }

/// File types the browser extension offers for download.
const defaultFileTypes = [
  'zip', 'gz', 'tar', 'rar', '7z', 'bz2', 'xz', 'zst', //
  'iso', 'dmg', 'img', 'pkg', 'exe', 'msi', 'deb', 'rpm', 'apk',
  'pdf', 'epub', 'mobi', 'djvu', 'torrent',
  'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'wmv', 'm4v', 'ts', 'm3u8',
  'mp3', 'flac', 'aac', 'wav', 'ogg', 'opus', 'm4a',
];

/// Everything the user can configure. Engine values have the same names as in
/// the engine and the CLI.
class Settings {
  final String targetPath;
  final int maxParallel;
  final int speedLimit;
  final int targetChunkCount;
  final int minChunkSize;
  final ChunkMode chunkMode;
  final int maxRetries;
  final int retryDelay;
  final num retryBackoff;
  final int requestTimeout;
  final bool journal;
  final Map<String, String> headers;

  final AppThemeMode themeMode;

  /// Closing the main window hides it, so downloads and the browser connection
  /// keep running.
  final bool keepRunning;

  /// Whether the extension looks for downloads on the pages the user visits.
  final bool browserMonitor;
  final List<String> fileTypes;

  /// Whether files of [fileTypes] that the browser starts to download open in
  /// dlx instead.
  final bool browserTakeOver;

  final bool mcpEnabled;
  final String mcpToken;

  const Settings({
    required this.targetPath,
    required this.mcpToken,
    this.maxParallel = 3,
    this.speedLimit = 0,
    this.targetChunkCount = 4,
    this.minChunkSize = 1024 * 1024,
    this.chunkMode = ChunkMode.auto,
    this.maxRetries = 5,
    this.retryDelay = 1000,
    this.retryBackoff = 2,
    this.requestTimeout = 30000,
    this.journal = false,
    this.headers = const {},
    this.themeMode = AppThemeMode.system,
    this.keepRunning = true,
    this.browserMonitor = true,
    this.fileTypes = defaultFileTypes,
    this.browserTakeOver = true,
    this.mcpEnabled = false,
  });

  /// Names that belong to the engine; agents may change these and no others.
  static const engineKeys = {
    'targetPath',
    'maxParallel',
    'speedLimit',
    'targetChunkCount',
    'minChunkSize',
    'chunkMode',
    'maxRetries',
    'retryDelay',
    'retryBackoff',
    'requestTimeout',
    'journal',
    'headers',
  };

  Map<String, Object?> toJson() => {
    'targetPath': targetPath,
    'maxParallel': maxParallel,
    'speedLimit': speedLimit,
    'targetChunkCount': targetChunkCount,
    'minChunkSize': minChunkSize,
    'chunkMode': chunkMode.name,
    'maxRetries': maxRetries,
    'retryDelay': retryDelay,
    'retryBackoff': retryBackoff,
    'requestTimeout': requestTimeout,
    'journal': journal,
    'headers': headers,
    'themeMode': themeMode.name,
    'keepRunning': keepRunning,
    'browserMonitor': browserMonitor,
    'fileTypes': fileTypes,
    'browserTakeOver': browserTakeOver,
    'mcpEnabled': mcpEnabled,
    'mcpToken': mcpToken,
  };

  /// Copy with some values replaced, by name.
  Settings merge(Map<String, Object?> changes) =>
      Settings.fromJson({...toJson(), ...changes}, fallback: this);

  /// Unusable values fall back one by one, so a damaged or older file never
  /// costs the user the rest of their settings.
  factory Settings.fromJson(
    Map<String, Object?> j, {
    required Settings fallback,
  }) {
    int number(String key, int fallback, {int min = 0}) {
      final v = j[key];
      return v is num && v >= min ? v.toInt() : fallback;
    }

    T value<T>(String key, T fallback) => j[key] is T ? j[key] as T : fallback;

    T byName<T extends Enum>(List<T> values, String key, T fallback) =>
        values.where((v) => v.name == j[key]).firstOrNull ?? fallback;

    final targetPath = value('targetPath', '').trim();
    final backoff = j['retryBackoff'];
    final headers = j['headers'];
    final types = j['fileTypes'];
    return Settings(
      targetPath: targetPath.isEmpty ? fallback.targetPath : targetPath,
      maxParallel: number('maxParallel', fallback.maxParallel, min: 1),
      speedLimit: number('speedLimit', fallback.speedLimit),
      targetChunkCount: number(
        'targetChunkCount',
        fallback.targetChunkCount,
        min: 1,
      ),
      minChunkSize: number('minChunkSize', fallback.minChunkSize, min: 1),
      chunkMode: byName(ChunkMode.values, 'chunkMode', fallback.chunkMode),
      maxRetries: number('maxRetries', fallback.maxRetries),
      retryDelay: number('retryDelay', fallback.retryDelay),
      retryBackoff: backoff is num && backoff >= 1
          ? backoff
          : fallback.retryBackoff,
      requestTimeout: number('requestTimeout', fallback.requestTimeout, min: 1),
      journal: value('journal', fallback.journal),
      headers: headers is Map
          ? headers.map((k, v) => MapEntry('$k', '$v'))
          : fallback.headers,
      themeMode: byName(AppThemeMode.values, 'themeMode', fallback.themeMode),
      keepRunning: value('keepRunning', fallback.keepRunning),
      browserMonitor: value('browserMonitor', fallback.browserMonitor),
      fileTypes: types is List
          ? [for (final t in types) '$t'.toLowerCase()]
          : fallback.fileTypes,
      browserTakeOver: value('browserTakeOver', fallback.browserTakeOver),
      mcpEnabled: value('mcpEnabled', fallback.mcpEnabled),
      mcpToken: value('mcpToken', '').isEmpty
          ? fallback.mcpToken
          : value('mcpToken', ''),
    );
  }

  Settings defaults() => Settings(targetPath: targetPath, mcpToken: mcpToken);
}

/// A random secret for local connections.
String newToken() {
  final random = Random.secure();
  return base64Url
      .encode([for (var i = 0; i < 24; i++) random.nextInt(256)])
      .replaceAll('=', '');
}

class SettingsStore {
  SettingsStore(String path, this._defaults) : _file = File(path);

  final File _file;
  final Settings _defaults;
  Future<void> _saving = Future.value();

  Future<Settings> load() async {
    try {
      final json = jsonDecode(await _file.readAsString());
      return Settings.fromJson((json as Map).cast(), fallback: _defaults);
    } catch (_) {
      return _defaults; // first start, or an unreadable file
    }
  }

  /// Saves run one after another and replace the file in one step.
  Future<void> save(Settings settings) =>
      _saving = _saving.catchError((_) {}).then((_) async {
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsString(
          const JsonEncoder.withIndent('  ').convert(settings.toJson()),
          flush: true,
        );
        await tmp.rename(_file.path);
      });
}
