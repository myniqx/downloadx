import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:downloadx/downloadx.dart';

import 'day_range.dart';
import 'file_kind.dart';

enum AppThemeMode { system, light, dark }

/// Order of the list. [queue] shows what runs and what comes next on top.
enum ListSort { added, name, size, state, queue }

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

  /// Whether finished files go into a folder for their kind. [typeFolders]
  /// has the folders by [FileKind] name: inside [targetPath] or absolute.
  final bool sortByType;
  final Map<String, String> typeFolders;

  final AppThemeMode themeMode;

  /// A language code, or empty for the language of the system.
  final String language;
  final ListSort listSort;
  final bool listReversed;

  /// Whether downloads that were active when the app ended continue when it
  /// starts.
  final bool resumeOnStart;
  final bool notifications;

  /// With [scheduleOn], downloads only run during [schedule].
  final bool scheduleOn;
  final int scheduleFrom;
  final int scheduleTo;

  /// With [slowOn], [slowLimit] applies during [slowHours] when it is lower
  /// than [speedLimit].
  final bool slowOn;
  final int slowFrom;
  final int slowTo;
  final int slowLimit;

  /// False until the introduction was shown.
  final bool welcomed;

  /// Closing the main window hides it, so downloads and the browser connection
  /// keep running.
  final bool keepRunning;

  /// Whether the extension looks for downloads on the pages the user visits.
  final bool browserMonitor;
  final List<String> fileTypes;

  /// Whether files of [fileTypes] that the browser starts to download open in
  /// dlx instead.
  final bool browserTakeOver;

  /// Smaller files stay in the browser. 0 takes every size.
  final int takeOverMinSize;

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
    this.sortByType = false,
    this.typeFolders = const {},
    this.themeMode = AppThemeMode.system,
    this.language = '',
    this.listSort = ListSort.added,
    this.listReversed = false,
    this.resumeOnStart = true,
    this.notifications = true,
    this.scheduleOn = false,
    this.scheduleFrom = 1 * 60,
    this.scheduleTo = 7 * 60,
    this.slowOn = false,
    this.slowFrom = 9 * 60,
    this.slowTo = 18 * 60,
    this.slowLimit = 1024 * 1024,
    this.welcomed = false,
    this.keepRunning = true,
    this.browserMonitor = true,
    this.fileTypes = defaultFileTypes,
    this.browserTakeOver = true,
    this.takeOverMinSize = 1024 * 1024,
    this.mcpEnabled = false,
  });

  /// Where a file goes that has no folder of its own.
  String folderFor(String filename) {
    if (!sortByType) return targetPath;
    final kind = FileKind.of(filename);
    final folder = typeFolders[kind.name] ?? kind.folder;
    if (folder.isEmpty) return targetPath;
    return Directory(folder).isAbsolute
        ? folder
        : '$targetPath${Platform.pathSeparator}$folder';
  }

  DayRange get schedule => DayRange(scheduleFrom, scheduleTo);
  DayRange get slowHours => DayRange(slowFrom, slowTo);

  bool mayRunAt(DateTime time) => !scheduleOn || schedule.contains(time);

  /// The total speed limit at [time], 0 for none.
  int limitAt(DateTime time) {
    if (!slowOn || slowLimit == 0 || !slowHours.contains(time)) {
      return speedLimit;
    }
    return speedLimit == 0 ? slowLimit : min(speedLimit, slowLimit);
  }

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
    'sortByType': sortByType,
    'typeFolders': typeFolders,
    'themeMode': themeMode.name,
    'language': language,
    'listSort': listSort.name,
    'listReversed': listReversed,
    'resumeOnStart': resumeOnStart,
    'notifications': notifications,
    'scheduleOn': scheduleOn,
    'scheduleFrom': scheduleFrom,
    'scheduleTo': scheduleTo,
    'slowOn': slowOn,
    'slowFrom': slowFrom,
    'slowTo': slowTo,
    'slowLimit': slowLimit,
    'welcomed': welcomed,
    'keepRunning': keepRunning,
    'browserMonitor': browserMonitor,
    'fileTypes': fileTypes,
    'browserTakeOver': browserTakeOver,
    'takeOverMinSize': takeOverMinSize,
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

    int minute(String key, int fallback) =>
        DayRange.isMinute(j[key]) ? j[key] as int : fallback;

    final folders = j['typeFolders'];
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
      sortByType: value('sortByType', fallback.sortByType),
      typeFolders: folders is Map
          ? folders.map((k, v) => MapEntry('$k', '$v'.trim()))
          : fallback.typeFolders,
      themeMode: byName(AppThemeMode.values, 'themeMode', fallback.themeMode),
      language: value('language', fallback.language),
      listSort: byName(ListSort.values, 'listSort', fallback.listSort),
      listReversed: value('listReversed', fallback.listReversed),
      resumeOnStart: value('resumeOnStart', fallback.resumeOnStart),
      notifications: value('notifications', fallback.notifications),
      scheduleOn: value('scheduleOn', fallback.scheduleOn),
      scheduleFrom: minute('scheduleFrom', fallback.scheduleFrom),
      scheduleTo: minute('scheduleTo', fallback.scheduleTo),
      slowOn: value('slowOn', fallback.slowOn),
      slowFrom: minute('slowFrom', fallback.slowFrom),
      slowTo: minute('slowTo', fallback.slowTo),
      slowLimit: number('slowLimit', fallback.slowLimit),
      // Files from before the introduction existed belong to people who know
      // the app.
      welcomed: value('welcomed', true),
      keepRunning: value('keepRunning', fallback.keepRunning),
      browserMonitor: value('browserMonitor', fallback.browserMonitor),
      fileTypes: types is List
          ? [for (final t in types) '$t'.toLowerCase()]
          : fallback.fileTypes,
      browserTakeOver: value('browserTakeOver', fallback.browserTakeOver),
      takeOverMinSize: number('takeOverMinSize', fallback.takeOverMinSize),
      mcpEnabled: value('mcpEnabled', fallback.mcpEnabled),
      mcpToken: value('mcpToken', '').isEmpty
          ? fallback.mcpToken
          : value('mcpToken', ''),
    );
  }

  Settings defaults() => Settings(
    targetPath: targetPath,
    mcpToken: mcpToken,
    language: language,
    welcomed: true,
  );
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
