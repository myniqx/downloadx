import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/services/download_service.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:flutter_test/flutter_test.dart';

/// A server for files of any size: `/<bytes>/<name>`. With [hold] it stops
/// halfway through every response until [release] is called.
class FileServer {
  FileServer._(this._server) {
    _server.listen(_serve);
  }

  static Future<FileServer> start() async {
    final server = FileServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(() async {
      server.release();
      await server._server.close(force: true);
    });
    return server;
  }

  final HttpServer _server;
  final List<HttpHeaders> requests = [];
  Completer<void>? _gate;

  /// Names that get a 403 answer, like expired links.
  final Set<String> refused = {};

  void hold() => _gate ??= Completer();
  void release() {
    _gate?.complete();
    _gate = null;
  }

  String url(int bytes, String name) =>
      'http://127.0.0.1:${_server.port}/$bytes/$name';

  Future<void> _serve(HttpRequest request) async {
    requests.add(request.headers);
    final response = request.response;
    try {
      if (refused.contains(request.uri.pathSegments.last)) {
        response.statusCode = 403;
        return;
      }
      final size = int.tryParse(request.uri.pathSegments.first);
      if (size == null) {
        response.statusCode = 404;
        return;
      }
      var from = 0;
      var to = size - 1;
      final range = RegExp(r'bytes=(\d+)-(\d*)')
          .firstMatch(request.headers.value('range') ?? '');
      if (range != null) {
        from = int.parse(range[1]!);
        if (range[2]!.isNotEmpty) to = min(to, int.parse(range[2]!));
        response.statusCode = 206;
        response.headers.set('content-range', 'bytes $from-$to/$size');
      }
      response.headers
        ..set('accept-ranges', 'bytes')
        ..set('etag', '"$size"')
        ..contentType = ContentType.binary;
      response.contentLength = to - from + 1;
      if (request.method == 'HEAD') return;
      final half = (to - from + 1) ~/ 2;
      response.add(List.filled(half, 65));
      await response.flush();
      await _gate?.future;
      response.add(List.filled(to - from + 1 - half, 65));
    } finally {
      await response.close().catchError((_) => response);
    }
  }
}

/// A service with its own folders. Returned folders are real, `files` is where
/// downloads go.
Future<({DownloadService service, Directory support, Directory files})>
openService({Directory? root, DateTime Function() now = DateTime.now}) async {
  final dir = root ?? await tempDir();
  final support = Directory('${dir.path}/support')..createSync();
  final files = Directory('${dir.path}/files')..createSync();
  final service = await DownloadService.open(
    supportDir: support.path,
    downloadsDir: files.path,
    now: now,
  );
  addTearDown(service.shutdown);
  return (service: service, support: support, files: files);
}

Future<Directory> tempDir() async {
  final dir = await Directory.systemTemp.createTemp('dlx_test');
  addTearDown(() async {
    if (dir.existsSync()) await dir.delete(recursive: true);
  });
  return dir;
}

/// Waits for something that happens on another connection or event.
Future<void> until(bool Function() test, [String what = 'condition']) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

extension ServiceChecks on DownloadService {
  Phase phase(String id) => item(id)!.info.phase;

  Future<void> reaches(String id, Phase phase) =>
      until(() => item(id)?.info.phase == phase, '${phase.name} ($id)');
}

Matcher requestError(String text) => throwsA(
  isA<RequestError>().having((e) => e.message, 'message', contains(text)),
);

Map<String, dynamic> jsonRoundTrip(Object? value) =>
    jsonDecode(jsonEncode(value)) as Map<String, dynamic>;

/// An HLS master playlist with two qualities of two segments each.
Future<String> servePlaylist() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final path = request.uri.path;
    if (path.endsWith('.m3u8')) {
      request.response.headers.set(
        'content-type',
        'application/vnd.apple.mpegurl',
      );
    }
    if (request.method != 'HEAD') {
      request.response.write(switch (path) {
        '/master.m3u8' =>
          '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\nhigh.m3u8\n',
        '/low.m3u8' || '/high.m3u8' =>
          '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
              '#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST\n',
        _ => 'segment',
      });
    }
    await request.response.close();
  });
  return 'http://127.0.0.1:${server.port}/master.m3u8';
}
