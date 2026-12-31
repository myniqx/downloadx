import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloadx/downloadx.dart' show ChunkMode;
import 'package:flutter/foundation.dart';
import 'package:mcp_dart/mcp_dart.dart';

import '../models/download_info.dart';
import '../models/settings.dart';
import 'download_service.dart';
import 'downloads_api.dart';

const mcpPort = 46583;

/// Lets agents manage downloads over MCP (Streamable HTTP on the loopback
/// interface). Off by default; every request needs the token from Settings.
class McpService extends ChangeNotifier {
  McpService(this._service, {this.port = mcpPort}) {
    // Would print every request.
    silenceMcpLogs();
    _service.addListener(_sync);
    _sync();
  }

  final DownloadService _service;
  final int port;
  StreamableMcpServer? _server;
  Future<void> _changing = Future.value();
  bool? _wanted;

  bool get running => _server != null;
  String? error;
  String get url => 'http://127.0.0.1:${_server?.boundPort ?? port}/mcp';

  /// Completes when the last switch on or off has taken effect.
  Future<void> get settled => _changing;

  void _sync() {
    final wanted = _service.settings.mcpEnabled;
    if (wanted == _wanted) return;
    _wanted = wanted;
    _changing = _changing.then((_) => wanted ? _start() : _stop());
  }

  Future<void> _start() async {
    final server = StreamableMcpServer(
      host: '127.0.0.1',
      port: port,
      enableJsonResponse: true,
      serverFactory: (_) => _build(),
      authenticationHandler: (request) =>
          request.headers.value(HttpHeaders.authorizationHeader) ==
              'Bearer ${_service.settings.mcpToken}'
          ? const StreamableMcpAuthenticationResult.allow()
          : const StreamableMcpAuthenticationResult.unauthorized(),
    );
    try {
      await server.start();
      _server = server;
      error = null;
    } on SocketException {
      error = 'Port $port is used by another program';
    }
    notifyListeners();
  }

  Future<void> _stop() async {
    final server = _server;
    _server = null;
    error = null;
    notifyListeners();
    await server?.stop();
  }

  Future<void> close() async {
    _service.removeListener(_sync);
    await _changing;
    await _server?.stop();
  }

  // -- Tools ------------------------------------------------------------------

  McpServer _build() {
    final server = McpServer(
      const Implementation(
        name: 'dlx',
        title: 'dlx downloads',
        version: '0.4.0',
      ),
      options: const McpServerOptions(
        instructions:
            'Manages downloads in the dlx app on this computer. '
            'Typical use: add_download, then wait_for_download with the '
            'returned id. A video link may be a playlist: it completes at once and '
            'lists its qualities as streams (id: file name), start one with '
            'resume_downloads. Sizes are bytes, durations are milliseconds, '
            'speeds are bytes per second.',
      ),
    );

    void tool(
      String name,
      String description,
      Map<String, Object?> properties,
      Future<Object?> Function(Map<String, dynamic> args) run, {
      List<String> required = const [],
      bool readOnly = false,
      bool destructive = false,
      bool openWorld = false,
    }) {
      server.registerTool(
        name,
        description: description,
        inputSchema: JsonObject.fromJson({
          'type': 'object',
          'properties': properties,
          'required': required,
          'additionalProperties': false,
        }),
        annotations: ToolAnnotations(
          title: name.replaceAll('_', ' '),
          readOnlyHint: readOnly,
          destructiveHint: destructive,
          openWorldHint: openWorld,
        ),
        callback: (args, _) async {
          try {
            return CallToolResult.fromContent([
              TextContent(text: jsonEncode(await run(args))),
            ]);
          } catch (err) {
            return CallToolResult(
              isError: true,
              content: [TextContent(text: describeError(err))],
            );
          }
        },
      );
    }

    const ids = {
      'ids': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 1,
        'description': 'Download ids from list_downloads or add_download',
      },
    };
    const id = {
      'id': {'type': 'string', 'description': 'Download id'},
    };

    tool(
      'list_downloads',
      'Lists downloads, newest first, with state and progress.',
      {
        'state': {
          'type': 'string',
          'enum': [for (final p in Phase.values) p.name],
          'description': 'Only downloads in this state',
        },
      },
      (args) async => [
        for (final item in _service.items)
          if (args['state'] == null || item.info.phase.name == args['state'])
            _summary(item.info),
      ],
      readOnly: true,
    );
    tool(
      'get_download',
      'Details of one download: progress, settings, connections and its log.',
      id,
      (args) async => _details(args['id'] as String),
      required: ['id'],
      readOnly: true,
    );
    tool(
      'add_download',
      'Adds a URL and starts it unless start is false. If the URL is in the '
          'list already, returns that download with alreadyInList: true and '
          'changes nothing.',
      {
        'url': {'type': 'string', 'description': 'http or https address'},
        'start': {'type': 'boolean', 'default': true},
        ..._downloadProperties,
      },
      (args) async {
        final added = await _service.add(
          AddRequest(
            url: args['url'] as String,
            autoStart: args['start'] as bool? ?? true,
            settings: {...args}
              ..remove('url')
              ..remove('start'),
          ),
        );
        return {..._summaryOf(added.id), 'alreadyInList': added.existed};
      },
      required: ['url'],
      openWorld: true,
    );
    tool(
      'wait_for_download',
      'Waits until a download is completed, failed, paused or removed, at most '
          'timeoutSeconds (default 45), then returns its state. Call it again '
          'while the state is still queued, connecting or downloading.',
      {
        ...id,
        'timeoutSeconds': {'type': 'integer', 'minimum': 1, 'maximum': 300},
      },
      (args) async {
        final target = args['id'] as String;
        _summaryOf(target);
        await _service
            .whenSettled(target)
            .timeout(
              Duration(seconds: (args['timeoutSeconds'] as num? ?? 45).toInt()),
              onTimeout: () {},
            );
        return _service.item(target) == null
            ? {'id': target, 'state': 'removed'}
            : _summaryOf(target);
      },
      required: ['id'],
      readOnly: true,
    );
    tool(
      'probe_url',
      'Finds out file name, size and type of a URL without downloading it.',
      {
        'url': {'type': 'string'},
        'headers': _downloadProperties['headers'],
      },
      (args) async => (await _service.probe(
        args['url'] as String,
        (args['headers'] as Map? ?? const {}).map(
          (k, v) => MapEntry('$k', '$v'),
        ),
      )).toJson(),
      required: ['url'],
      readOnly: true,
      openWorld: true,
    );

    void forEach(
      String name,
      String description,
      Future<void> Function(String id) run, {
      bool destructive = false,
    }) => tool(
      name,
      description,
      ids,
      (args) async {
        final results = <Object?>[];
        for (final target in (args['ids'] as List).cast<String>()) {
          try {
            await run(target);
            results.add(
              _service.item(target) == null
                  ? {'id': target, 'state': 'removed'}
                  : _summaryOf(target),
            );
          } catch (err) {
            results.add({'id': target, 'error': describeError(err)});
          }
        }
        return results;
      },
      required: ['ids'],
      destructive: destructive,
    );

    forEach(
      'resume_downloads',
      'Starts or continues downloads; they queue while all slots are busy.',
      _service.start,
    );
    forEach('pause_downloads', 'Pauses downloads, keeping their progress.', (
      id,
    ) async {
      await _service.pause(id);
      // Stopping takes a moment; report the result, not the attempt.
      await _service
          .whenSettled(id)
          .timeout(const Duration(seconds: 5), onTimeout: () {});
    });
    forEach(
      'restart_downloads',
      'Discards the progress of downloads and starts them over.',
      _service.restart,
      destructive: true,
    );
    forEach(
      'remove_downloads',
      'Takes downloads off the list. Finished files are kept, partial data '
          'is deleted.',
      _service.remove,
      destructive: true,
    );

    tool(
      'configure_download',
      'Changes settings of one download, also while it runs. null goes back to '
          'the global setting.',
      {
        ...id,
        for (final e in _downloadProperties.entries) e.key: _nullable(e.value),
      },
      (args) async {
        final target = args['id'] as String;
        await _service.configure(target, {...args}..remove('id'));
        return _details(target);
      },
      required: ['id'],
    );
    tool(
      'change_address',
      'Continues an unfinished download from a new URL of the same file, for '
          'example when a signed link has expired. Progress is kept if the '
          'server has the same file there.',
      {
        ...id,
        'url': {'type': 'string', 'description': 'http or https address'},
        'headers': _downloadProperties['headers'],
      },
      (args) async {
        final target = args['id'] as String;
        await _service.changeAddress(
          target,
          args['url'] as String,
          headers: (args['headers'] as Map?)?.map(
            (k, v) => MapEntry('$k', '$v'),
          ),
        );
        return _summaryOf(target);
      },
      required: ['id', 'url'],
      openWorld: true,
    );
    tool(
      'move_in_queue',
      'Moves a queued download to another position; 0 runs next. Returns the '
          'ids in their new order.',
      {
        ...id,
        'position': {'type': 'integer', 'minimum': 0},
      },
      (args) async {
        _service.moveInQueue(args['id'] as String, args['position'] as int);
        return _service.waiting;
      },
      required: ['id', 'position'],
    );
    tool(
      'get_settings',
      'The global settings used by all downloads that do not set their own.',
      {},
      (_) async => _engineSettings(),
      readOnly: true,
    );
    tool('update_settings', 'Changes global settings.', _globalProperties, (
      args,
    ) async {
      await _service.updateSettings(args);
      return _engineSettings();
    });
    return server;
  }

  Map<String, Object?> _summaryOf(String id) => _summary(
    (_service.item(id) ?? (throw RequestError('No download with id "$id"')))
        .info,
  );

  static Map<String, Object?> _summary(DownloadInfo info) => {
    'id': info.id,
    'filename': info.filename,
    'state': info.phase.name,
    'percent': switch (info.progress) {
      final p? => double.parse((p * 100).toStringAsFixed(1)),
      null => null,
    },
    'downloadedBytes': info.downloadedBytes,
    'totalBytes': info.totalBytes,
    if (info.phase.isRunning) 'speed': info.speed,
    if (info.phase.isRunning) 'etaMs': info.etaMs,
    if (info.streams.isNotEmpty)
      'streams': info.streams
    else if (info.phase == Phase.completed)
      'path': _path(info),
    'error': ?info.error,
    'url': info.url,
  };

  static String _path(DownloadInfo info) =>
      '${info.config['targetPath']}${Platform.pathSeparator}${info.filename}';

  Future<Map<String, Object?>> _details(String id) async {
    final summary = _summaryOf(id);
    final info = _service.item(id)!.info;
    final logs = await _service.logs(id);
    return {
      ...summary,
      'description': info.description,
      'metadata': info.metadata,
      'activeConnections': info.activeChunks,
      'settings': _redact(info.config),
      'ownSettings': info.overrides.toList(),
      'log': [
        for (final l in logs.skip(logs.length > 30 ? logs.length - 30 : 0))
          '${DateTime.fromMillisecondsSinceEpoch(l.timestamp).toIso8601String()} '
              '${l.level.name}: ${l.message}',
      ],
    };
  }

  Map<String, Object?> _engineSettings() => _redact({
    for (final e in _service.settings.toJson().entries)
      if (Settings.engineKeys.contains(e.key)) e.key: e.value,
  });

  /// Headers often carry the user's logins, so agents only see their names.
  static Map<String, Object?> _redact(Map<String, Object?> values) => {
    ...values,
    if (values['headers'] case final Map headers)
      'headers': {for (final name in headers.keys) name: '(hidden)'},
  };
}

Map<String, Object?> _nullable(Object? schema) {
  final s = (schema as Map).cast<String, Object?>();
  return {
    ...s,
    'type': [s['type'], 'null'],
    if (s['enum'] case final List values) 'enum': [...values, null],
  };
}

const _textMap = {
  'type': 'object',
  'additionalProperties': {'type': 'string'},
};

final _sharedProperties = <String, Map<String, Object?>>{
  'targetPath': {
    'type': 'string',
    'description': 'Absolute path of the folder for finished files',
  },
  'speedLimit': {
    'type': 'integer',
    'minimum': 0,
    'description': 'Bytes per second, 0 = unlimited',
  },
  'targetChunkCount': {
    'type': 'integer',
    'minimum': 1,
    'description': 'Parallel connections per download',
  },
  'minChunkSize': {
    'type': 'integer',
    'minimum': 1,
    'description': 'Bytes; smaller parts are not split further',
  },
  'chunkMode': {
    'type': 'string',
    'enum': [for (final m in ChunkMode.values) m.name],
    'description': 'auto = parallel connections, single = one connection',
  },
  'maxRetries': {'type': 'integer', 'minimum': 0},
  'retryDelay': {
    'type': 'integer',
    'minimum': 0,
    'description': 'Milliseconds before the first retry',
  },
  'retryBackoff': {
    'type': 'number',
    'minimum': 1,
    'description': 'The delay is multiplied by this after every retry',
  },
  'journal': {
    'type': 'boolean',
    'description': 'Write a diagnostic event file',
  },
  'headers': {
    ..._textMap,
    'description': 'HTTP headers; replaces the ones that were set',
  },
};

final _downloadProperties = <String, Map<String, Object?>>{
  'filename': {
    'type': 'string',
    'description': 'File name; by default the server decides',
  },
  ..._sharedProperties,
  'description': {'type': 'string', 'description': 'Free-form note'},
  'metadata': {..._textMap, 'description': 'Your own key/value data'},
};

final _globalProperties = <String, Map<String, Object?>>{
  'maxParallel': {
    'type': 'integer',
    'minimum': 1,
    'description': 'Downloads running at the same time; the rest queue',
  },
  ..._sharedProperties,
  'requestTimeout': {
    'type': 'integer',
    'minimum': 1,
    'description': 'Milliseconds without data before a connection is retried',
  },
};
