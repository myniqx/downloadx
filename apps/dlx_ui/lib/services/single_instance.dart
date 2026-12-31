import 'dart:convert';
import 'dart:io';

import 'bridge_server.dart';

/// Lets a second start of the app bring up the first one instead.
class SingleInstance {
  SingleInstance(String supportDir)
    : _file = File('$supportDir${Platform.pathSeparator}instance.json');

  final File _file;

  /// True when an app was already running; it has been asked to show itself, or
  /// what [link] is about.
  Future<bool> showRunning([String? link]) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 1);
    try {
      final j = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      final request = await client.post('127.0.0.1', j['port'] as int, '/show')
        ..headers.set(HttpHeaders.authorizationHeader, 'Bearer ${j['token']}');
      if (link != null) request.add(utf8.encode(link));
      final response = await request.close().timeout(
        const Duration(seconds: 2),
      );
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false; // no file, or left behind by a process that is gone
    } finally {
      client.close(force: true);
    }
  }

  Future<void> announce(BridgeServer server) => _file.writeAsString(
    jsonEncode({'port': server.port, 'token': server.token}),
  );

  Future<void> withdraw() async {
    try {
      await _file.delete();
    } on FileSystemException {
      // Nothing to withdraw.
    }
  }
}
