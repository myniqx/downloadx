import 'dart:io';

import 'package:dlx_ui/models/download_info.dart';
import 'package:dlx_ui/services/downloads_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  late FileServer server;
  setUp(() async => server = await FileServer.start());

  test('downloads a file with its own settings', () async {
    final (:service, :files, support: _) = await openService();
    final added = await service.add(
      AddRequest(
        url: server.url(1000, 'a.bin'),
        settings: const {
          'filename': 'renamed.bin',
          'description': 'note',
          'headers': {'x-test': '1'},
        },
      ),
    );
    await service.reaches(added.id, Phase.completed);
    expect(File('${files.path}/renamed.bin').lengthSync(), 1000);
    expect(server.requests.last.value('x-test'), '1');
    expect(service.item(added.id)!.info.description, 'note');
  });

  test('the same address is added once unless asked for', () async {
    final (:service, files: _, support: _) = await openService();
    final url = server.url(100, 'a.bin');
    final first = await service.add(AddRequest(url: url, autoStart: false));
    final again = await service.add(AddRequest(url: ' $url '));
    expect(again, (id: first.id, existed: true));
    expect(service.phase(first.id), Phase.idle, reason: 'changes nothing');

    final copy = await service.add(
      AddRequest(url: url, duplicate: true, autoStart: false),
    );
    expect(copy.existed, isFalse);
    expect(service.items, hasLength(2));
  });

  test('only web addresses are accepted', () async {
    final (:service, files: _, support: _) = await openService();
    for (final url in ['', 'file:///etc/passwd', 'ftp://h/x', 'http://']) {
      await expectLater(
        service.add(AddRequest(url: url)),
        requestError('http or https'),
        reason: url,
      );
    }
    expect(service.items, isEmpty);
  });

  test('downloads over the limit are shown as queued', () async {
    final (:service, files: _, support: _) = await openService();
    await service.updateSettings({'maxParallel': 1});
    server.hold();
    final a = await service.add(AddRequest(url: server.url(5000, 'a')));
    final b = await service.add(AddRequest(url: server.url(5000, 'b')));
    await service.reaches(a.id, Phase.downloading);
    expect(service.phase(b.id), Phase.queued);

    await service.pause(b.id);
    expect(service.phase(b.id).canStart, isTrue);
    await service.start(b.id);
    expect(service.phase(b.id), Phase.queued);

    server.release();
    await service.reaches(a.id, Phase.completed);
    await service.reaches(b.id, Phase.completed);
  });

  test('pause, resume and start over', () async {
    final (:service, :files, support: _) = await openService();
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(
        url: server.url(5000, 'a'),
        settings: const {'filename': 'kept.bin', 'maxRetries': 2},
      ),
    );
    await service.reaches(id, Phase.downloading);
    await service.pause(id);
    await service.reaches(id, Phase.paused);
    server.release();
    await service.start(id);
    await service.reaches(id, Phase.completed);

    await service.restart(id);
    await service.reaches(id, Phase.completed);
    final info = service.item(id)!.info;
    expect(info.config['maxRetries'], 2);
    // The finished file is the user's, the second one gets another name.
    expect(info.filename, 'kept (1).bin');
    expect(files.listSync(), hasLength(2));
  });

  test('global and own settings, also while it runs', () async {
    final (:service, files: _, support: _) = await openService();
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(5000, 'a')),
    );
    await service.reaches(id, Phase.downloading);
    DownloadInfo info() => service.item(id)!.info;

    await service.updateSettings({'speedLimit': 1000, 'maxRetries': 9});
    expect(info().config['speedLimit'], 1000);
    expect(info().config['maxRetries'], 9);

    await service.configure(id, {'speedLimit': 500});
    expect(info().overrides, contains('speedLimit'));
    await service.updateSettings({'speedLimit': 2000});
    expect(info().config['speedLimit'], 500);

    await service.configure(id, {'speedLimit': null});
    expect(info().config['speedLimit'], 2000);

    await service.configure(id, {'speedLimit': 500, 'maxRetries': 1});
    await service.updateSettings({
      'speedLimit': 0,
      'maxRetries': 4,
    }, override: true);
    expect(info().config['speedLimit'], 0);
    expect(info().config['maxRetries'], 4);
    expect(info().overrides, isEmpty);
  });

  test('a wrong global setting changes nothing', () async {
    final (:service, files: _, support: _) = await openService();
    await expectLater(
      service.updateSettings({'maxRetries': 1, 'maxParallel': 0}),
      requestError('maxParallel'),
    );
    expect(service.settings.maxRetries, 5);
  });

  test('a running download can go to another folder', () async {
    final (:service, :files, support: _) = await openService();
    final other = await tempDir();
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(5000, 'a.bin')),
    );
    await service.reaches(id, Phase.downloading);
    await service.configure(id, {
      'targetPath': other.path,
      'filename': 'b.bin',
    });
    server.release();
    await service.reaches(id, Phase.completed);
    expect(File('${other.path}/b.bin').existsSync(), isTrue);
    expect(files.listSync(), isEmpty);
    await expectLater(
      service.configure(id, {'filename': 'c'}),
      requestError('finished'),
    );
  });

  test('finished files are found after the folder changes', () async {
    final (:service, :files, support: _) = await openService();
    final other = await tempDir();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(100, 'a.bin')),
    );
    await service.reaches(id, Phase.completed);
    await service.updateSettings({'targetPath': other.path});
    expect(service.item(id)!.info.config['targetPath'], files.path);
    await service.remove(id, deleteFile: true);
    expect(files.listSync(), isEmpty);
  });

  test('removing keeps the file unless told otherwise', () async {
    final (:service, :files, support: _) = await openService();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(100, 'a.bin')),
    );
    await service.reaches(id, Phase.completed);
    await service.clearCompleted();
    expect(service.items, isEmpty);
    expect(files.listSync(), hasLength(1));
  });

  test('continues after the app was closed', () async {
    final root = await tempDir();
    final (:service, :files, support: _) = await openService(root: root);
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(5000, 'a.bin')),
    );
    await service.updateSettings({'maxRetries': 8});
    await service.reaches(id, Phase.downloading);
    await until(() => service.item(id)!.info.chunks.isNotEmpty);
    await service.shutdown();
    server.release();

    final (service: next, files: _, support: _) = await openService(root: root);
    expect(next.settings.maxRetries, 8);
    expect(next.settings.mcpToken, service.settings.mcpToken);
    expect(next.phase(id), Phase.paused);
    await next.start(id);
    await next.reaches(id, Phase.completed);
    expect(File('${files.path}/a.bin').lengthSync(), 5000);
  });

  test('a failure is described and can be retried', () async {
    final (:service, files: _, support: _) = await openService();
    final (:id, existed: _) = await service.add(
      AddRequest(url: server.url(1, 'x').replaceFirst('/1/', '/none/')),
    );
    await service.reaches(id, Phase.failed);
    expect(service.item(id)!.info.error, startsWith('HTTP 404'));
    expect(service.phase(id).canStart, isTrue);
  });

  test('the qualities of a video playlist can be chosen', () async {
    final root = await tempDir();
    final (:service, :files, support: _) = await openService(root: root);
    final (:id, existed: _) = await service.add(
      AddRequest(
        url: await servePlaylist(),
        settings: const {'filename': 'Holiday.ts'},
      ),
    );
    await service.reaches(id, Phase.completed);
    final streams = service.item(id)!.info.streams;
    expect(streams.values, ['Holiday 1280x720.ts', 'Holiday 640x360.ts']);
    expect(service.items, hasLength(3));
    await expectLater(service.openFile(id), requestError('choose a quality'));

    final high = streams.keys.first;
    await service.start(high);
    await service.reaches(high, Phase.completed);
    expect(File('${files.path}/Holiday 1280x720.ts').existsSync(), isTrue);

    await service.shutdown();
    final (service: next, files: _, support: _) = await openService(root: root);
    expect(next.item(id)!.info.streams, streams);
  });

  test('download windows get the same picture as the main window', () async {
    final (:service, files: _, support: _) = await openService();
    server.hold();
    final (:id, existed: _) = await service.add(
      AddRequest(
        url: server.url(5000, 'a'),
        settings: const {
          'metadata': {'k': 'v'},
          'speedLimit': 100000,
        },
      ),
    );
    await service.reaches(id, Phase.downloading);
    final info = service.item(id)!.info;
    expect(
      DownloadInfo.fromJson(
        // As it arrives, after a trip through text.
        jsonRoundTrip(info.toJson()),
      ).toJson().toString(),
      info.toJson().toString(),
    );
  });
}
