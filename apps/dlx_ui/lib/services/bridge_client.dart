import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:downloadx/downloadx.dart' show DiagnosticLevel;
import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../l10n/l10n.dart';
import '../models/download_info.dart';
import '../models/download_item.dart';
import '../models/settings.dart';
import 'bridge_server.dart';
import 'downloads_api.dart';

/// A download window's connection to the app that does the downloading.
///
/// Notifies when the settings, the followed download or the connection change.
class BridgeClient extends ChangeNotifier implements DownloadsApi {
  BridgeClient._(this._socket);

  static Future<BridgeClient> connect({
    required int port,
    required String token,
    String? request,
  }) async {
    final uri = Uri(
      scheme: 'ws',
      host: '127.0.0.1',
      port: port,
      path: '/window',
      queryParameters: {'request': ?request},
    );
    final socket = await WebSocket.connect(
      '$uri',
      headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
    );
    final client = BridgeClient._(socket);
    socket.listen(
      client._onMessage,
      onDone: client._onClosed,
      onError: (_) => client._onClosed(),
    );
    await client._ready.future;
    return client;
  }

  final WebSocket _socket;
  final Completer<void> _ready = Completer();
  final Map<int, Completer<Object?>> _calls = {};
  int _nextCall = 0;

  late final WindowRequest request;
  late Settings settings;

  /// The download this window follows, once there is one.
  DownloadItem? item;
  bool removed = false;
  bool connected = true;

  void _onMessage(Object? data) {
    final msg = jsonDecode(data as String) as Map<String, dynamic>;
    switch (msg['type']) {
      case 'init':
        request = WindowRequest.fromJson(
          msg['request'] as Map<String, dynamic>,
        );
        _useSettings(msg);
        _ready.complete();
      case 'settings':
        _useSettings(msg);
        notifyListeners();
      case 'info':
        final info = DownloadInfo.fromJson(msg['info'] as Map<String, dynamic>);
        final current = item;
        if (current == null || current.id != info.id) {
          item = DownloadItem(info);
          notifyListeners();
        } else {
          current.update(info);
          current.tick();
        }
      case 'removed':
        removed = true;
        notifyListeners();
      case 'reply':
        final call = _calls.remove(msg['call']);
        final error = msg['error'] as String?;
        error == null
            ? call?.complete(msg['result'])
            : call?.completeError(RequestError(error));
    }
  }

  void _useSettings(Map<String, dynamic> msg) {
    settings = Settings.fromJson(
      msg['settings'] as Map<String, dynamic>,
      fallback: const Settings(targetPath: '', mcpToken: ''),
    );
    useLanguage(settings.language);
  }

  void _onClosed() {
    connected = false;
    for (final call in _calls.values) {
      call.completeError(const RequestError('dlx is no longer running'));
    }
    _calls.clear();
    if (!_ready.isCompleted) {
      _ready.completeError(const RequestError('dlx is no longer running'));
    }
    notifyListeners();
  }

  Future<Object?> _call(String method, Map<String, Object?> args) {
    if (!connected) {
      return Future.error(const RequestError('dlx is no longer running'));
    }
    final call = _nextCall++;
    final reply = _calls[call] = Completer<Object?>();
    _socket.add(jsonEncode({'call': call, 'method': method, 'args': args}));
    return reply.future;
  }

  @override
  Future<({String id, bool existed})> add(AddRequest request) async {
    final r = await _call('add', request.toJson()) as Map<String, dynamic>;
    return (id: r['id'] as String, existed: r['existed'] as bool);
  }

  @override
  Future<ProbeSummary> probe(String url, Map<String, String> headers) async =>
      ProbeSummary.fromJson(
        await _call('probe', {'url': url, 'headers': headers})
            as Map<String, dynamic>,
      );

  @override
  Future<void> start(String id, {bool now = false}) =>
      _call('start', {'id': id, 'now': now});

  @override
  Future<void> changeAddress(
    String id,
    String url, {
    Map<String, String>? headers,
  }) => _call('changeAddress', {'id': id, 'url': url, 'headers': headers});

  @override
  Future<int?> freeSpace(String folder) async =>
      await _call('freeSpace', {'folder': folder}) as int?;

  @override
  Future<void> pause(String id) => _call('pause', {'id': id});

  @override
  Future<void> restart(String id) => _call('restart', {'id': id});

  @override
  Future<void> remove(String id, {bool deleteFile = false}) =>
      _call('remove', {'id': id, 'deleteFile': deleteFile});

  @override
  Future<void> configure(String id, Map<String, Object?> settings) =>
      _call('configure', {'id': id, 'settings': settings});

  @override
  Future<List<LogLine>> logs(String id) async => [
    for (final l in await _call('logs', {'id': id}) as List)
      (
        timestamp: (l as Map)['timestamp'] as int,
        level: DiagnosticLevel.values.byName(l['level'] as String),
        message: l['message'] as String,
      ),
  ];

  @override
  Future<String> report(String id) async =>
      await _call('report', {'id': id}) as String;

  @override
  Future<void> openFile(String id) => _call('openFile', {'id': id});

  @override
  Future<void> showInFolder(String id) => _call('showInFolder', {'id': id});

  /// Shows another download in this window.
  Future<void> follow(String id) => _call('follow', {'id': id});

  Future<void> close() => _socket.close();
}
