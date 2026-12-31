import 'dart:io';

import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/services/android.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  // The binding blocks real requests, our server needs them.
  setUp(() => HttpOverrides.global = null);

  late List<MethodCall> calls;
  late List<AddRequest> shared;
  String? pending;

  setUp(() {
    calls = [];
    shared = [];
    pending = null;
    messenger.setMockMethodCallHandler(androidChannel, (call) async {
      calls.add(call);
      if (call.method == 'openFile') {
        throw PlatformException(code: 'open', message: 'No app');
      }
      if (call.method != 'takeShared') return null;
      final text = pending;
      pending = null;
      return text;
    });
  });

  Future<void> fromAndroid(String method) => messenger.handlePlatformMessage(
    androidChannel.name,
    androidChannel.codec.encodeMethodCall(MethodCall(method)),
    (_) {},
  );
  List<Object?> sent(String method) => [
    for (final c in calls)
      if (c.method == method) c.arguments,
  ];

  test('finds the link in a shared text', () {
    const cases = {
      'https://a.com/x.zip': 'https://a.com/x.zip',
      'Look at this:\nhttps://a.com/x.zip?t=1&b=2\nNice': //
          'https://a.com/x.zip?t=1&b=2',
      'See (https://a.com/x.zip).': 'https://a.com/x.zip',
      'https://a.com/File_(1)': 'https://a.com/File_(1)',
      '"HTTPS://a.com/x", they said': 'HTTPS://a.com/x',
      '  no link here\nat all': 'no link here',
      '': '',
    };
    cases.forEach((text, url) => expect(sharedAddress(text), url));
  });

  test('takes links shared before and after the start', () async {
    final (:service, support: _, files: _) = await openService();
    final host = AndroidHost(service, onShared: shared.add);
    addTearDown(host.dispose);

    pending = 'https://a.com/first.zip';
    await host.start();
    expect([for (final r in shared) r.url], ['https://a.com/first.zip']);
    expect(sent('askStorage'), hasLength(1));

    pending = 'Second https://a.com/second.zip';
    await fromAndroid('shared');
    expect(shared.last.url, 'https://a.com/second.zip');
    expect(shared, hasLength(2));
  });

  test('shows a download from start to finish', () async {
    final server = await FileServer.start();
    final (:service, support: _, :files) = await openService();
    final host = AndroidHost(service, onShared: shared.add);
    addTearDown(host.dispose);
    await host.start();
    expect(sent('progress'), isEmpty);

    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(4000, 'a.bin')),
    );
    expect(sent('askNotifications'), hasLength(1));
    expect((sent('progress').first as Map)['title'], 'a.bin');
    expect(sent('idle'), isEmpty);

    server.release();
    await service.whenSettled(id);
    expect(sent('idle'), hasLength(1));
    expect(sent('scan'), ['${files.path}/a.bin']);
    expect(sent('notify').single, {
      'id': id,
      'title': 'a.bin',
      'text': 'Download complete · 3.9 KB',
    });
  });

  test('reports a failure', () async {
    final server = await FileServer.start();
    final (:service, support: _, files: _) = await openService();
    final host = AndroidHost(service, onShared: shared.add);
    addTearDown(host.dispose);
    await host.start();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(1, 'x').replaceFirst('/1/', '/missing/')),
    );
    await service.whenSettled(id);
    expect(service.item(id)!.info.phase, Phase.failed);
    expect(
      (sent('notify').single as Map)['text'],
      contains('no longer at this address'),
    );
    expect(sent('scan'), isEmpty);
  });

  test('pauses from the notification and when the time is up', () async {
    final server = await FileServer.start();
    final (:service, support: _, files: _) = await openService();
    final host = AndroidHost(service, onShared: shared.add);
    addTearDown(host.dispose);
    await host.start();
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(4000, 'a.bin')),
    );

    await fromAndroid('pauseAll');
    await service.whenSettled(id);
    expect(service.item(id)!.info.phase, Phase.paused);
    expect(sent('idle'), hasLength(1));
    expect(sent('notify'), isEmpty);

    await service.start(id);
    await fromAndroid('outOfTime');
    await service.whenSettled(id);
    expect(service.item(id)!.info.phase, Phase.paused);
    expect((sent('notify').single as Map)['title'], 'Downloads paused');
  });

  test('sums the running downloads up', () {
    DownloadInfo info(String name, int done, int? total) => DownloadInfo(
      id: name,
      url: 'https://example.com/$name',
      filename: name,
      phase: Phase.downloading,
      totalBytes: total,
      downloadedBytes: done,
      speed: 1024,
      etaMs: null,
      elapsedMs: 0,
      addedAt: 0,
      completedAt: null,
      error: null,
      description: null,
      metadata: const {},
      isHls: false,
      segmentsDone: null,
      segmentsTotal: null,
      streams: const {},
      acceptsRanges: true,
      contentType: null,
      chunks: const [],
      chunkSpeeds: const {},
      config: const {},
      overrides: const {},
    );
    expect(describeProgress([info('a', 50, 200)]), {
      'title': 'a',
      'text': '25% · 1.0 KB/s',
      'percent': 25,
    });
    expect(describeProgress([info('a', 100, 200), info('b', 0, 200)]), {
      'title': '2 downloads',
      'text': '25% · 2.0 KB/s',
      'percent': 25,
    });
    expect(describeProgress([info('a', 100, null)]), {
      'title': 'a',
      'text': '100 B · 1.0 KB/s',
      'percent': null,
    });
  });

  test(
    'says why a file can\'t be opened',
    () => expectLater(
      androidOpenFile('/x'),
      throwsA(
        isA<RequestError>().having((e) => e.message, 'message', 'No app'),
      ),
    ),
  );
}
