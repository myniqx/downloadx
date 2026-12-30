import 'dart:convert';
import 'dart:io';

import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/models/settings.dart';
import 'package:dlx_ui/services/download_service.dart';
import 'package:dlx_ui/services/mcp_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'support.dart';

void main() {
  late FileServer files;
  late DownloadService service;
  late McpService mcp;

  setUp(() async {
    files = await FileServer.start();
    service = (await openService()).service;
    mcp = McpService(service, port: 0);
    addTearDown(mcp.close);
  });

  Future<McpClient> connect([String? token]) async {
    final client = McpClient(
      const Implementation(name: 'test', version: '1'),
    );
    await client.connect(
      StreamableHttpClientTransport(
        Uri.parse(mcp.url),
        opts: StreamableHttpClientTransportOptions(
          requestInit: {
            'headers': {
              'Authorization': 'Bearer ${token ?? service.settings.mcpToken}',
            },
          },
        ),
      ),
    );
    addTearDown(client.close);
    return client;
  }

  Future<McpClient> enabled() async {
    await service.updateSettings({'mcpEnabled': true});
    await mcp.settled;
    expect(mcp.error, isNull);
    return connect();
  }

  Future<dynamic> call(
    McpClient client,
    String tool, [
    Map<String, dynamic> args = const {},
    bool fails = false,
  ]) async {
    final result = await client.callTool(
      CallToolRequest(name: tool, arguments: args),
    );
    final text = (result.content.single as TextContent).text;
    expect(result.isError, fails, reason: text);
    return fails ? text : jsonDecode(text);
  }

  test('runs only while it is switched on', () async {
    await mcp.settled;
    expect(mcp.running, isFalse);
    await enabled();
    expect(mcp.running, isTrue);
    await service.updateSettings({'mcpEnabled': false});
    await mcp.settled;
    expect(mcp.running, isFalse);
    await expectLater(connect(), throwsA(anything));
  });

  test('needs the current token', () async {
    await enabled();
    final old = service.settings.mcpToken;
    await expectLater(connect('wrong'), throwsA(anything));
    await service.updateSettings({'mcpToken': newToken()});
    await expectLater(connect(old), throwsA(anything));
    await connect();
  });

  test('says so when the port is taken', () async {
    final other = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(other.close);
    final blocked = McpService(service, port: other.port);
    addTearDown(blocked.close);
    await service.updateSettings({'mcpEnabled': true});
    await blocked.settled;
    expect(blocked.running, isFalse);
    expect(blocked.error, contains('${other.port}'));
  });

  test('a download from start to finish', () async {
    final client = await enabled();
    final url = files.url(5000, 'a.bin');
    expect(
      await call(client, 'probe_url', {'url': url}),
      containsPair('totalBytes', 5000),
    );
    files.hold();
    final added = await call(client, 'add_download', {
      'url': url,
      'headers': {'cookie': 'secret'},
      'metadata': {'ticket': '7'},
    });
    final id = added['id'] as String;
    await service.reaches(id, Phase.downloading);

    // Pausing reports the finished pause, not one in progress.
    final paused = await call(client, 'pause_downloads', {
      'ids': [id, 'nope'],
    });
    expect(paused[0]['state'], 'paused');
    expect(paused[1]['error'], contains('nope'));

    final limited = await call(client, 'configure_download', {
      'id': id,
      'speedLimit': 0,
      'maxRetries': null,
    });
    expect(limited['ownSettings'], ['speedLimit']);

    files.release();
    await call(client, 'resume_downloads', {
      'ids': [id],
    });
    final done = await call(client, 'wait_for_download', {'id': id});
    expect(done['state'], 'completed');
    expect(File(done['path'] as String).lengthSync(), 5000);

    final details = await call(client, 'get_download', {'id': id});
    expect(details['metadata'], {'ticket': '7'});
    expect(jsonEncode(details), isNot(contains('secret')));

    final again = await call(client, 'add_download', {'url': url});
    expect(again['alreadyInList'], isTrue);

    await call(client, 'remove_downloads', {
      'ids': [id],
    });
    expect(await call(client, 'list_downloads'), isEmpty);
    expect(File(done['path'] as String).existsSync(), isTrue);
  });

  test('waiting ends after the given time', () async {
    final client = await enabled();
    files.hold();
    final added = await call(client, 'add_download', {
      'url': files.url(5000, 'a'),
    });
    final state = await call(client, 'wait_for_download', {
      'id': added['id'],
      'timeoutSeconds': 1,
    });
    expect(state['state'], 'downloading');
  });

  test('agents reach download settings only', () async {
    final client = await enabled();
    await service.updateSettings({
      'headers': {'authorization': 'secret'},
    });
    final settings = await call(client, 'update_settings', {'maxParallel': 7});
    expect(settings['maxParallel'], 7);
    expect(settings['headers'], {'authorization': '(hidden)'});
    expect(settings.keys, unorderedEquals(Settings.engineKeys));
    for (final args in <Map<String, dynamic>>[
      {'mcpToken': 'x'},
      {'keepRunning': false},
      {'maxParallel': 0},
    ]) {
      await call(client, 'update_settings', args, true);
    }
    expect(service.settings.maxParallel, 7);
  });

  test('mistakes come back as readable errors', () async {
    final client = await enabled();
    expect(
      await call(client, 'add_download', {'url': 'x'}, true),
      'Enter an http or https address',
    );
    expect(
      await call(client, 'get_download', {'id': 'nope'}, true),
      contains('No download'),
    );
  });
}
