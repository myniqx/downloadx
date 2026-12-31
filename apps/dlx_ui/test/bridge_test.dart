import 'dart:convert';
import 'dart:io';

import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/services/bridge_client.dart';
import 'package:dlx_ui/services/bridge_server.dart';
import 'package:dlx_ui/services/download_service.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  late FileServer files;
  late DownloadService service;
  late BridgeServer bridge;
  late List<WindowRequest> windows;
  late int shown;

  late List<String> links;
  setUp(() async {
    files = await FileServer.start();
    service = (await openService()).service;
    windows = [];
    shown = 0;
    links = [];
    bridge = BridgeServer(
      service,
      onOpenWindow: windows.add,
      onShowApp: () => shown++,
      onLink: links.add,
    );
    await bridge.start(port: 0);
    addTearDown(bridge.stop);
  });

  Future<BridgeClient> openWindow(WindowRequest request) async {
    final client = await BridgeClient.connect(
      port: bridge.port,
      token: bridge.token,
      request: bridge.register(request),
    );
    addTearDown(client.close);
    return client;
  }

  group('access', () {
    Future<WebSocket> connect(String path, Map<String, String> headers) =>
        WebSocket.connect(
          'ws://127.0.0.1:${bridge.port}$path',
          headers: headers,
        );

    test('web pages and unknown programs are turned away', () async {
      for (final (path, headers) in [
        ('/', <String, String>{}),
        ('/', {'origin': 'https://example.com'}),
        ('/', {'origin': 'null'}),
        ('/window', {'origin': 'chrome-extension://abc'}),
        ('/window', {'authorization': 'Bearer wrong'}),
      ]) {
        await expectLater(
          connect(path, headers),
          throwsA(isA<WebSocketException>()),
          reason: '$path $headers',
        );
      }
      expect(bridge.browsers.value + bridge.windowCount, 0);
    });

    test('a second start brings the window up', () async {
      final client = HttpClient();
      addTearDown(client.close);
      Future<int> show(String token, [String link = '']) async {
        final request = await client.post('127.0.0.1', bridge.port, '/show');
        request.headers.set('authorization', 'Bearer $token');
        request.write(link);
        return (await request.close()).statusCode;
      }

      expect(await show('wrong'), 403);
      expect(shown, 0);
      expect(await show(bridge.token), 200);
      expect(shown, 1);
      expect(await show(bridge.token, 'dlx://open'), 200);
      expect(links, ['dlx://open']);
    });
  });

  group('extension', () {
    late WebSocket socket;
    final messages = <Map<String, dynamic>>[];

    setUp(() async {
      messages.clear();
      socket = await WebSocket.connect(
        'ws://127.0.0.1:${bridge.port}/',
        headers: {'origin': 'chrome-extension://abc'},
      );
      addTearDown(socket.close);
      socket.listen(
        (m) => messages.add(jsonDecode(m as String) as Map<String, dynamic>),
      );
    });

    void send(Map<String, Object?> message) => socket.add(jsonEncode(message));
    Map<String, dynamic>? last(String type) =>
        messages.where((m) => m['type'] == type).lastOrNull;

    test('knows the settings and reports what can be opened', () async {
      Map<String, dynamic>? options() =>
          last('options')?['options'] as Map<String, dynamic>?;
      await service.updateSettings({'takeOverMinSize': 5000, 'language': 'tr'});
      await until(() => options()?['language'] == 'tr', 'options');
      expect(options()!['takeOverMinSize'], 5000);

      final (:id, existed: _) = await service.add(
        AddRequest(url: files.url(100, 'a.bin')),
      );
      Map<String, dynamic>? row() =>
          (last('progress')?['downloads'] as List?)?.firstOrNull
              as Map<String, dynamic>?;
      await until(() => row()?['canOpen'] == true, 'the file');
      expect(row()!['totalBytes'], 100);

      File(service.pathOf(id)!).deleteSync();
      send({'action': 'open', 'id': id});
      await until(() => last('error') != null, 'the error');
      expect(last('error')!['id'], id);
      expect(last('error')!['message'], 'Dosya artık yerinde değil');
      await service.updateSettings({'language': 'en'});
    });

    test('adds downloads in order and hears about their progress', () async {
      for (final name in ['a', 'b', 'c']) {
        send({
          'action': 'add-url',
          'url': files.url(100, name),
          'options': {
            'filename': '../$name.bin',
            'targetPath': '/etc',
            'headers': {'referer': 'https://page'},
          },
        });
      }
      await until(
        () =>
            (last('progress')?['downloads'] as List?)?.every(
                  (d) => (d as Map)['state'] == 'completed',
                ) ==
                true &&
            service.items.length == 3,
        'all three to finish',
      );
      expect(messages.where((m) => m['type'] == 'added').map((m) => m['url']), [
        for (final name in ['a', 'b', 'c']) files.url(100, name),
      ]);
      final info = service.items.last.info;
      expect(info.filename, 'a.bin');
      expect(info.config['targetPath'], service.settings.targetPath);
      expect(info.config['headers'], {'referer': 'https://page'});
    });

    test('every dialog request opens its own window', () async {
      for (final name in ['a', 'b']) {
        send({
          'action': 'add-url',
          'url': files.url(1, name),
          'openDialog': true,
        });
      }
      await until(() => windows.length == 2);
      expect(windows.map((w) => w.prefill!.url), [
        files.url(1, 'a'),
        files.url(1, 'b'),
      ]);
      expect(service.items, isEmpty);
    });

    test('takes over a browser download only if it gets the file', () async {
      void takeOver(String url, int size) =>
          send({'action': 'take-over', 'url': url, 'size': size});
      Future<void> refused(String url, int size) async {
        messages.clear();
        takeOver(url, size);
        await until(() => last('error') != null);
        expect(last('error'), containsPair('url', url));
      }

      await refused(files.url(100, 'a.zip'), 99);
      await refused(files.url(0, 'x').replaceFirst('/0/', '/gone/'), 100);
      expect(windows, isEmpty);

      takeOver(files.url(100, 'a.zip'), 100);
      takeOver(files.url(200, 'b.zip'), -1); // size unknown to the browser
      await until(() => windows.length == 2);
      expect(
        {for (final w in windows) w.prefill!.url},
        {files.url(100, 'a.zip'), files.url(200, 'b.zip')},
      );

      await service.updateSettings({'browserTakeOver': false});
      await refused(files.url(100, 'a.zip'), 100);
      expect(windows, hasLength(2));
    });

    test('pauses and resumes downloads', () async {
      files.hold();
      final id = (await service.add(AddRequest(url: files.url(5000, 'a')))).id;
      Phase phase() => service.item(id)!.info.phase;
      await until(() => phase() == Phase.downloading);
      send({'action': 'pause', 'id': id});
      await until(() => phase() == Phase.paused);
      files.release();
      send({'action': 'resume', 'id': id});
      await until(() => phase() == Phase.completed);
      send({'action': 'pause', 'id': 'unknown'});
      await until(() => last('error') != null);
    });

    test('can bring the app up', () async {
      send({'action': 'show'});
      await until(() => shown == 1);
    });

    test('is told what went wrong', () async {
      send({'action': 'add-url', 'url': 'blob:x'});
      await until(() => last('error') != null);
      expect(last('error'), containsPair('url', 'blob:x'));
      socket.add('not json');
      await until(
        () => messages.where((m) => m['type'] == 'error').length == 2,
      );
    });

    test('follows changed settings', () async {
      expect(service.settings.browserMonitor, isTrue);
      await service.updateSettings({
        'browserMonitor': false,
        'fileTypes': ['zip'],
      });
      await until(() => last('options') != null);
      expect(last('options')!['options'], {
        'fileExtensions': ['zip'],
        'browseMonitor': false,
        'takeOver': true,
        'takeOverMinSize': 1024 * 1024,
        'language': null,
      });
    });
  });

  group('download window', () {
    test('turns from a form into the progress of its download', () async {
      files.hold();
      final window = await openWindow(
        WindowRequest.add(AddRequest(url: files.url(5000, 'a'))),
      );
      expect(window.request.prefill!.url, files.url(5000, 'a'));
      expect(window.item, isNull);
      expect((await window.probe(files.url(7, 'x'), {})).totalBytes, 7);

      final added = await window.add(window.request.prefill!);
      await until(() => window.item?.info.phase == Phase.downloading);
      expect(window.item!.id, added.id);

      await window.configure(added.id, {'speedLimit': 100000});
      await until(() => window.item!.info.config['speedLimit'] == 100000);
      expect(await window.report(added.id), contains('a'));
      expect(await window.logs(added.id), isNotEmpty);

      files.release();
      await until(() => window.item!.info.phase == Phase.completed);
    });

    test('closing it does not stop the download or other windows', () async {
      files.hold();
      final first = await openWindow(const WindowRequest.add());
      final second = await openWindow(const WindowRequest.add());
      final a = await first.add(AddRequest(url: files.url(5000, 'a')));
      final b = await second.add(AddRequest(url: files.url(5000, 'b')));
      await service.reaches(a.id, Phase.downloading);
      await first.close();
      await until(() => bridge.windowCount == 1);
      expect(service.phase(a.id), Phase.downloading);

      files.release();
      await service.reaches(a.id, Phase.completed);
      await until(() => second.item!.info.phase == Phase.completed);
      expect(second.item!.id, b.id);
      expect(second.connected, isTrue);
    });

    test('moves on to the chosen quality of a playlist', () async {
      final window = await openWindow(const WindowRequest.add());
      await window.add(AddRequest(url: await servePlaylist()));
      await until(() => window.item?.info.streams.length == 2);
      final id = window.item!.info.streams.keys.first;
      await window.start(id);
      await window.follow(id);
      await until(() => window.item!.id == id);
      await until(() => window.item!.info.phase == Phase.completed);
    });

    test('errors arrive as readable messages', () async {
      final window = await openWindow(const WindowRequest.add());
      await expectLater(
        window.add(const AddRequest(url: 'nonsense')),
        requestError('http or https'),
      );
      await expectLater(window.start('nope'), requestError('No download'));
      await expectLater(
        window.configure('nope', {'speedLimit': 1}),
        requestError('No download'),
      );
    });

    test('notices removal and the end of the app', () async {
      final added = await service.add(
        AddRequest(url: files.url(10, 'a'), autoStart: false),
      );
      final window = await openWindow(WindowRequest.show(added.id));
      await until(() => window.item != null);
      await service.remove(added.id);
      await until(() => window.removed);
      expect(window.connected, isTrue);

      await bridge.stop();
      await until(() => !window.connected);
      await expectLater(window.start('x'), requestError('no longer running'));
    });

    test('never receives the agent token or global headers', () async {
      await service.updateSettings({
        'headers': {'cookie': 'secret'},
      });
      final window = await openWindow(const WindowRequest.add());
      expect(window.settings.mcpToken, isEmpty);
      expect(window.settings.headers, isEmpty);
      expect(window.settings.targetPath, service.settings.targetPath);
    });
  });
}
