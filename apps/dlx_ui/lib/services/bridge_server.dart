import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../l10n/l10n.dart';
import '../models/download_info.dart';
import '../models/download_item.dart';
import '../models/settings.dart';
import 'download_service.dart';
import 'downloads_api.dart';

/// The port the browser extension looks for.
const extensionPort = 46582;

/// Less than the extension waits, so a window never opens for a download that
/// the browser has kept.
const takeOverTimeout = Duration(seconds: 5);

/// What a download window should show when it opens: a form for a new download,
/// or an existing download.
class WindowRequest {
  const WindowRequest.add([this.prefill]) : downloadId = null;
  const WindowRequest.show(String this.downloadId) : prefill = null;

  final AddRequest? prefill;
  final String? downloadId;

  Map<String, Object?> toJson() => {
    'prefill': prefill?.toJson(),
    'downloadId': downloadId,
  };

  factory WindowRequest.fromJson(Map<String, dynamic> j) {
    final id = j['downloadId'] as String?;
    if (id != null) return WindowRequest.show(id);
    final prefill = j['prefill'] as Map<String, dynamic>?;
    return WindowRequest.add(
      prefill == null ? null : AddRequest.fromJson(prefill),
    );
  }
}

/// Local connections to the running app, on the loopback interface only:
///
///  * the browser extension (`/`), recognised by its origin, which browsers
///    don't let web pages fake. It can add, pause and resume downloads, see
///    their progress, open finished files and bring the app's window up.
///  * download windows (`/window`) and a second start of the app (`/show`),
///    which are our own processes and present [token].
class BridgeServer {
  BridgeServer(
    this._service, {
    required this.onOpenWindow,
    required this.onShowApp,
    this.onLink,
    String? token,
  }) : token = token ?? newToken();

  final DownloadService _service;
  final void Function(WindowRequest) onOpenWindow;
  final void Function() onShowApp;

  /// A `dlx://` link that started the app a second time.
  final void Function(String link)? onLink;
  final String token;

  HttpServer? _server;
  int get port => _server!.port;

  /// False when another program holds [extensionPort].
  bool get reachableByExtension => _server?.port == _wantedPort;
  int _wantedPort = extensionPort;

  final Set<WebSocket> _extensions = {};
  final Set<_WindowSession> _windows = {};

  /// Number of browsers with the extension that are connected.
  final ValueNotifier<int> browsers = ValueNotifier(0);
  int get windowCount => _windows.length;

  final Map<String, WindowRequest> _requests = {};

  Future<void> start({int port = extensionPort}) async {
    _wantedPort = port;
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      // Download windows can still connect, they are told the port.
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    _server!.listen(_handle);
    _service.addListener(_onServiceChange);
    _service.ticker.addListener(_onTick);
  }

  Future<void> stop() async {
    _service.removeListener(_onServiceChange);
    _service.ticker.removeListener(_onTick);
    for (final socket in [..._extensions, ..._windows.map((w) => w._socket)]) {
      unawaited(socket.close());
    }
    await _server?.close(force: true);
  }

  /// Keeps [request] until the window that is being started asks for it.
  String register(WindowRequest request) {
    final key = newToken();
    _requests[key] = request;
    return key;
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      switch (request.uri.path) {
        case '/' when _isExtension(request):
          _addExtension(await WebSocketTransformer.upgrade(request));
        case '/window' when _isOurs(request):
          final key = request.uri.queryParameters['request'];
          final wanted = _requests.remove(key) ?? const WindowRequest.add();
          final session = _WindowSession(
            await WebSocketTransformer.upgrade(request),
            _service,
            wanted,
          );
          _windows.add(session);
          unawaited(session.done.whenComplete(() => _windows.remove(session)));
        case '/show' when _isOurs(request) && request.method == 'POST':
          final link = await utf8.decodeStream(request);
          link.isEmpty ? onShowApp() : onLink?.call(link);
          await request.response.close();
        default:
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
      }
    } catch (_) {
      // A client that went away must not affect the others.
    }
  }

  bool _isExtension(HttpRequest r) {
    final origin = Uri.tryParse(r.headers.value('origin') ?? '');
    return WebSocketTransformer.isUpgradeRequest(r) &&
        const {'chrome-extension', 'moz-extension'}.contains(origin?.scheme);
  }

  bool _isOurs(HttpRequest r) =>
      r.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $token';

  // -- Extension --------------------------------------------------------------

  void _addExtension(WebSocket socket) {
    socket.pingInterval = const Duration(seconds: 20);
    _extensions.add(socket);
    browsers.value = _extensions.length;
    void leave() {
      _extensions.remove(socket);
      browsers.value = _extensions.length;
    }

    _send(socket, {'type': 'handshake', 'serverType': 'ui', ..._options()});
    _send(socket, _progress());
    // One at a time, so downloads are added in the order they were sent.
    var queue = Future<void>.value();
    socket.listen(
      (data) => queue = queue.then((_) => _onExtensionMessage(socket, data)),
      onDone: leave,
      onError: (_) => leave(),
      cancelOnError: true,
    );
  }

  Map<String, Object?> _options() => {
    'options': {
      'fileExtensions': _service.settings.fileTypes,
      'browseMonitor': _service.settings.browserMonitor,
      'takeOver': _service.settings.browserTakeOver,
      'takeOverMinSize': _service.settings.takeOverMinSize,
      'language': switch (_service.settings.language) {
        '' => null,
        final code => code,
      },
    },
  };

  Map<String, Object?> _progress() => {
    'type': 'progress',
    'downloads': [
      for (final item in _service.items)
        {
          'id': item.id,
          'url': item.info.url,
          'filename': item.info.filename,
          'state': item.info.phase.name,
          'percent': switch (item.info.progress) {
            final p? => p * 100,
            null => null,
          },
          'speed': item.info.speed,
          'totalBytes': item.info.totalBytes,
          'canOpen':
              item.info.phase == Phase.completed && item.info.streams.isEmpty,
        },
    ],
  };

  Future<void> _onExtensionMessage(WebSocket socket, Object? data) async {
    String? url;
    Object? id;
    try {
      final msg = jsonDecode(data as String) as Map<String, dynamic>;
      id = msg['id'];
      switch (msg['action']) {
        case 'add-url':
          url = msg['url'] as String;
          final request = extensionRequest(url, msg['options']);
          if (msg['openDialog'] == true) {
            onOpenWindow(WindowRequest.add(request));
          } else {
            await _service.add(request);
          }
          _send(socket, {'type': 'added', 'url': url});
        case 'take-over':
          // Asks the server first, which must not hold up other messages.
          unawaited(_takeOver(socket, msg));
        case 'pause':
          await _service.pause(msg['id'] as String);
        case 'resume':
          await _service.start(msg['id'] as String);
        case 'open':
          await _service.openFile(msg['id'] as String);
        case 'show-in-folder':
          await _service.showInFolder(msg['id'] as String);
        case 'show':
          onShowApp();
        case 'list':
          _send(socket, _progress());
      }
    } catch (err) {
      _send(socket, {
        'type': 'error',
        'url': url,
        'id': ?id,
        'message': tr(describeError(err)),
      });
    }
  }

  /// Opens a window for a download the browser has already begun, but only if
  /// dlx gets the same file: some links work once or need the browser itself.
  /// On an error the browser carries on.
  Future<void> _takeOver(WebSocket socket, Map<String, dynamic> msg) async {
    final url = msg['url'];
    try {
      if (!_service.settings.browserTakeOver) {
        throw const RequestError('Taking over downloads is turned off');
      }
      final request = extensionRequest(url as String, msg['options']);
      final headers = request.settings['headers'] as Map<String, String>?;
      final found = await _service
          .probe(url, headers ?? const {})
          .timeout(takeOverTimeout);
      if (found.contentType?.startsWith('text/html') ?? false) {
        throw const RequestError('The server sent a page instead of the file');
      }
      final size = msg['size'];
      if (!found.isHls &&
          size is num &&
          size > 0 &&
          found.totalBytes != null &&
          found.totalBytes != size) {
        throw const RequestError('The server sent a different file');
      }
      onOpenWindow(WindowRequest.add(request));
      _send(socket, {'type': 'added', 'url': url});
    } catch (err) {
      _send(socket, {
        'type': 'error',
        'url': url,
        'message': tr(describeError(err)),
      });
    }
  }

  // -- Broadcasts -------------------------------------------------------------

  Object? _lastOptions;

  void _onServiceChange() {
    if (_extensions.isNotEmpty) {
      final options = jsonEncode({'type': 'options', ..._options()});
      if (options != _lastOptions) {
        _lastOptions = options;
        _broadcast(options);
      }
      _broadcast(jsonEncode(_progress()));
    }
    for (final window in _windows) {
      window.onServiceChange();
    }
  }

  void _onTick() {
    if (_extensions.isEmpty || _service.count((p) => p.isRunning) == 0) return;
    _broadcast(jsonEncode(_progress()));
  }

  void _broadcast(String message) {
    for (final socket in _extensions) {
      socket.add(message);
    }
  }
}

/// Reads what the extension sent. It may name the file and pass on the
/// browser's headers, but not choose where on disk things go.
AddRequest extensionRequest(String url, Object? options) {
  final o = options is Map ? options : const {};
  final settings = <String, Object?>{};
  if (o['filename'] case final String name when name.trim().isNotEmpty) {
    try {
      settings['filename'] = plainFilename(name);
    } on RequestError {
      // The server's own name will do.
    }
  }
  if (o['description'] case final String text when text.trim().isNotEmpty) {
    settings['description'] = text.trim();
  }
  for (final key in const ['headers', 'metadata']) {
    if (o[key] case final Map map when map.isNotEmpty) {
      settings[key] = map.map((k, v) => MapEntry('$k', '$v'));
    }
  }
  return AddRequest(url: url, settings: settings);
}

void _send(WebSocket socket, Map<String, Object?> msg) =>
    socket.add(jsonEncode(msg));

/// The app's side of one download window.
class _WindowSession {
  _WindowSession(this._socket, this._service, WindowRequest request) {
    _socket.pingInterval = const Duration(seconds: 20);
    _send(_socket, {
      'type': 'init',
      'request': request.toJson(),
      'settings': _settings(),
    });
    if (request.downloadId case final id?) _follow(id);
    _socket.listen(
      _onMessage,
      onDone: _close,
      onError: (_) => _close(),
      cancelOnError: true,
    );
  }

  final WebSocket _socket;
  final DownloadService _service;
  final Completer<void> _done = Completer();
  Future<void> get done => _done.future;

  DownloadItem? _item;

  Map<String, Object?> _settings() => _service.settings.toJson()
    ..remove('mcpToken')
    ..remove('headers');

  void _close() {
    _item?.removeListener(_sendInfo);
    if (!_done.isCompleted) _done.complete();
  }

  void _follow(String id) {
    _item?.removeListener(_sendInfo);
    _item = _service.item(id)?..addListener(_sendInfo);
    _sendInfo();
  }

  void _sendInfo() {
    final item = _item;
    if (item == null) return;
    _send(_socket, {'type': 'info', 'info': item.info.toJson()});
  }

  void onServiceChange() {
    _send(_socket, {'type': 'settings', 'settings': _settings()});
    final item = _item;
    if (item != null && _service.item(item.id) == null) {
      _item = null;
      item.removeListener(_sendInfo);
      _send(_socket, {'type': 'removed'});
    }
  }

  Future<void> _onMessage(Object? data) async {
    final msg = jsonDecode(data as String) as Map<String, dynamic>;
    final reply = <String, Object?>{'type': 'reply', 'call': msg['call']};
    try {
      reply['result'] = await _run(
        msg['method'] as String,
        msg['args'] as Map<String, dynamic>,
      );
    } catch (err) {
      reply['error'] = describeError(err);
    }
    if (_socket.readyState == WebSocket.open) _send(_socket, reply);
  }

  Future<Object?> _run(String method, Map<String, dynamic> args) async {
    final id = args['id'] as String? ?? '';
    switch (method) {
      case 'add':
        final added = await _service.add(AddRequest.fromJson(args));
        _follow(added.id);
        return {'id': added.id, 'existed': added.existed};
      case 'probe':
        final headers = (args['headers'] as Map).cast<String, String>();
        return (await _service.probe(args['url'] as String, headers)).toJson();
      case 'follow':
        _follow(id);
      case 'start':
        await _service.start(id, now: args['now'] == true);
      case 'changeAddress':
        await _service.changeAddress(
          id,
          args['url'] as String,
          headers: (args['headers'] as Map?)?.cast(),
        );
        _follow(id);
      case 'freeSpace':
        return _service.freeSpace(args['folder'] as String);
      case 'pause':
        await _service.pause(id);
      case 'restart':
        await _service.restart(id);
      case 'remove':
        await _service.remove(id, deleteFile: args['deleteFile'] == true);
      case 'configure':
        await _service.configure(id, args['settings'] as Map<String, dynamic>);
      case 'logs':
        return [
          for (final l in await _service.logs(id))
            {
              'timestamp': l.timestamp,
              'level': l.level.name,
              'message': l.message,
            },
        ];
      case 'report':
        return _service.report(id);
      case 'openFile':
        await _service.openFile(id);
      case 'showInFolder':
        await _service.showInFolder(id);
      default:
        throw RequestError('Unknown method $method');
    }
    return null;
  }
}
