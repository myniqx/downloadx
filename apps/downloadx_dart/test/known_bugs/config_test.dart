import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import 'support.dart';

// Known bugs — see README.md in this directory. IDs match the TS suite.
void main() {
  group('known bugs — configuration and reporting', () {
    // Green in Dart; red in TypeScript.
    test('CFG-01 config.speedLimit sets the manager-wide cap', () async {
      expect((await Harness.create(speedLimit: 5000)).manager.speedLimit, 5000);
    });

    test('CFG-02 options.maxRetries overrides the manager value', () async {
      final h = await Harness.create(maxRetries: 3, targetChunkCount: 1);
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(50), failTimes: 99));
      final d =
          await h.manager.addUrl(urlA, const DownloadOptions(maxRetries: 0));
      await d.start();
      expect(bodyGets(h.io), 1);
    });

    test('CFG-03 options.retryDelay overrides the manager value', () async {
      final h = await Harness.create(retryDelay: 1500, targetChunkCount: 1);
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(50), failTimes: 1));
      final d = await h.manager
          .addUrl(urlA, const DownloadOptions(retryDelay: 1, retryBackoff: 1));
      expect(await settlesWithin(d.start(), 500), isTrue);
    });

    test('CFG-04 config.chunkMode is the default for new downloads', () async {
      final io = MockIo();
      io.fetcher.route(urlA, MockRoute(body: deterministicBytes(400)));
      final manager = await createDownloadX(DownloadXConfig(
          io: io,
          targetPath: '/downloads',
          minChunkSize: 16,
          chunkMode: ChunkMode.single));
      final d = await manager.addUrl(urlA);
      await d.start();
      expect(d.getChunkSnapshots(), hasLength(1));
    });

    test('CFG-05 options.targetChunkCount survives a restart', () async {
      final h = await Harness.create();
      final d = await h.manager
          .addUrl(urlA, const DownloadOptions(targetChunkCount: 9));
      expect((await restart(h.io))[d.id]?.targetChunkCount, 9);
    });

    test('CFG-06 setTargetChunkCount() wins over the initial option', () async {
      final h = await Harness.create();
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(400)));
      final d = await h.manager
          .addUrl(urlA, const DownloadOptions(targetChunkCount: 1));
      d.setTargetChunkCount(3);
      await d.start();
      expect(d.getChunkSnapshots(), hasLength(3));
    });

    test('CFG-07 setter changes on an idle download survive a restart',
        () async {
      final h = await Harness.create();
      final d = await h.manager.addUrl(urlA);
      d.setDescription('note');
      await sleep(50);
      expect((await restart(h.io))[d.id]?.meta.description, 'note');
    });

    test('CFG-08 setFilename() while paused is kept on resume', () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 10));
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(200)));
      final d = await h.manager.addUrl(urlA);
      await pauseAfter(d, 48);
      d.setFilename('renamed.bin');
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files.keys, contains('/downloads/renamed.bin'));
    });

    test(
        'CFG-09 a permanent chunk failure reports errorMessage and a fatal '
        'event', () async {
      final h = await Harness.create(maxRetries: 0);
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(400), failTimes: 99));
      final d = await h.manager.addUrl(urlA);
      var fatal = 0;
      d.emitter.onType<ErrorEvent>((e) {
        if (e.fatal) fatal += 1;
      });
      await d.start();
      expect(d.state, DownloadState.error);
      expect([d.describe().errorMessage, fatal], [contains('503'), 1]);
    });

    test('CFG-10 a paused download reports zero speed', () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 10));
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(400)));
      final d = await h.manager.addUrl(urlA);
      await pauseAfter(d, 96);
      expect(d.describe().totalSpeedBps, 0);
    });

    test('CFG-11 header and metadata maps passed by the caller are not shared',
        () async {
      final h = await Harness.create();
      const options =
          DownloadOptions(headers: {'A': '1'}, metadata: {'k': 'v'});
      final a = await h.manager.addUrl('https://x.test/a', options);
      final b = await h.manager.addUrl('https://x.test/b', options);
      a.setHeaders({'B': '2'});
      a.setMetadata({'z': '1'});
      expect(a.headers, {'A': '1', 'B': '2'});
      expect(b.headers, {'A': '1'});
      expect(b.meta.metadata, {'k': 'v'});
    });

    test('CFG-12 a weak ETag is not sent as If-Range', () async {
      final h = await Harness.create();
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(200), etag: 'W/"a"'));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      final validators =
          h.io.fetcher.requests.map((r) => r.headers['If-Range'] ?? '');
      expect(validators.where((v) => v.startsWith('W/')), isEmpty);
    });

    test('CFG-13 range support is detected when HEAD omits Accept-Ranges',
        () async {
      final h = await Harness.create();
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(400)));
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        return init?.method == 'HEAD'
            ? CustomResponse(res, headers: {'accept-ranges': null})
            : res;
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.getChunkSnapshots().length, greaterThan(1));
    });

    test('CFG-14 the error log entry names the real cause', () async {
      final h = await Harness.create(maxRetries: 0);
      h.io.fetcher.route(
          urlA, MockRoute(body: deterministicBytes(100), failTimes: 99));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      final entry = d.logs.firstWhere((e) => e.code == 'download.error');
      expect(entry.params?['message'], contains('503'));
    });
  });
}
