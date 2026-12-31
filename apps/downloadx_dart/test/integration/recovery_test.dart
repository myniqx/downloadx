import 'dart:typed_data';

import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import '../known_bugs/support.dart';

const _cdn = 'https://cdn.test/f';

Uint8List _bytes(int length, int seed) =>
    Uint8List.fromList([for (var i = 0; i < length; i += 1) (i + seed) % 256]);

Future<Harness> _slow() =>
    Harness.create(targetChunkCount: 1, io: TestIo(writeDelayMs: 10));

void main() {
  group('recovery from failed chunks', () {
    test('refreshes an expired link mid-transfer and keeps the progress',
        () async {
      final h = await Harness.create(targetChunkCount: 1);
      final body = deterministicBytes(300);
      h.io.fetcher.route(urlA, MockRoute(body: body, etag: '"v1"'));
      for (final n in [1, 2, 3]) {
        h.io.fetcher
            .route('$_cdn?sig=$n', MockRoute(body: body, etag: '"v1"'));
      }
      var probes = 0;
      final starts = <String>[];
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method == 'HEAD') {
          probes += 1;
          return CustomResponse(res, url: '$_cdn?sig=$probes');
        }
        // Each link serves 100 bytes, drops, then answers 403.
        final start = rangeStart(init);
        if (start >= probes * 100) return CustomResponse(res, status: 403);
        starts.add('${url.substring(url.length - 1)}@$start');
        return CustomResponse(res,
            body: Stream.value(body.sublist(start, probes * 100)));
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], body);
      expect(starts, ['1@0', '2@100', '3@200']);
    });

    test('gives up when a refreshed link is rejected as well', () async {
      final h = await Harness.create(targetChunkCount: 1);
      h.io.fetcher.route(
          urlA, MockRoute(body: deterministicBytes(50), finalUrl: _cdn));
      h.io.fetcher.route(
          _cdn,
          MockRoute(
              body: deterministicBytes(50), failTimes: 999, failStatus: 403));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.error);
      expect(h.io.fetcher.requests.where((r) => r.url == _cdn), hasLength(2));
    });

    test('restarts without ranges when the server compresses anyway', () async {
      final h = await Harness.create();
      final body = deterministicBytes(400);
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(90)));
      // Size headers describe the compressed form, the body arrives decoded.
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method == 'HEAD') return res;
        return CustomResponse(res,
            status: 200,
            headers: {'content-encoding': 'gzip', 'content-range': null},
            body: Stream.value(body));
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], body);
      expect(d.logs.map((e) => e.code), contains('encoding.fallback'));
    });

    test('starts over when the resource changes mid-transfer', () async {
      final h = await Harness.create(targetChunkCount: 1);
      final old = deterministicBytes(200);
      final next = _bytes(200, 9);
      var etag = '"v1"';
      var requests = 0;
      h.io.fetcher.route(urlA, MockRoute(body: old, etag: etag));
      h.io.fetchHook = (url, init, proceed) async {
        if (init?.method == 'HEAD') return proceed();
        requests += 1;
        if (requests == 1) {
          final res = await proceed();
          etag = '"v2"';
          h.io.fetcher.route(urlA, MockRoute(body: next, etag: etag));
          return CustomResponse(res, body: Stream.value(old.sublist(0, 80)));
        }
        if (init?.headers?['If-Range'] == etag) return proceed();
        // A stale validator gets the full new body, like a real server.
        return h.io.fetcher.call(url, const FetchInit(method: 'GET'));
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], next);
    });
  });

  group('manager lifecycle', () {
    test('pause() inside the first state change stops the run', () async {
      final h = await Harness.create();
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(200)));
      final d = await h.manager.addUrl(urlA);
      final dispose = d.emitter.onType<StateChangeEvent>((_) => d.pause());
      await d.start();
      expect(d.state, DownloadState.paused);

      dispose();
      await d.start();
      expect(d.state, DownloadState.completed);
    });

    test('pause() withdraws a start() still waiting for the old run', () async {
      final h = await _slow();
      h.io.fetcher.route(
          urlA, MockRoute(body: deterministicBytes(200), streamChunkSize: 50));
      final d = await h.manager.addUrl(urlA);
      final run = d.start();
      await waitFor(() => d.downloadedBytes >= 50, '50 bytes');
      d.pause();
      final again = d.start();
      d.pause();
      await Future.wait([run, again]);
      await sleep(50);
      expect(d.state, DownloadState.paused);
    });

    test('an url can be added again while its old entry is being cleared',
        () async {
      final h = await _slow();
      h.io.fetcher.route(
          urlA, MockRoute(body: deterministicBytes(200), streamChunkSize: 50));
      final old = await h.manager.addUrl(urlA);
      await pauseAfter(old, 50);
      final cleared = h.manager.clear(old.id);
      final fresh = await h.manager.addUrl(urlA);
      await cleared;
      expect(fresh, isNot(same(old)));
      await fresh.start();
      expect(fresh.state, DownloadState.completed);
      expect(h.manager.list(), [fresh]);
    });

    test('retry and chunking setters are live, and override drops own values',
        () async {
      final m = DownloadX(DownloadXConfig(io: MockIo(), targetPath: '/d'));
      final own = await m.addUrl(urlA,
          DownloadOptions(maxRetries: 9, chunkMode: ChunkMode.single));
      final follower = await m.addUrl('https://example.com/other.bin');
      m
        ..setChunkMode(ChunkMode.single)
        ..setMaxRetries(2)
        ..setRetryDelay(5)
        ..setRetryBackoff(3)
        ..setRequestTimeout(1234);
      expect(
          m.getConfig(),
          allOf([
            containsPair('chunkMode', 'single'),
            containsPair('maxRetries', 2),
            containsPair('retryDelay', 5),
            containsPair('retryBackoff', 3),
            containsPair('requestTimeout', 1234),
          ]));
      expect([
        follower.maxRetries,
        follower.retryDelay,
        follower.requestTimeout
      ], [2, 5, 1234]);
      expect(own.maxRetries, 9);

      m.setMaxRetries(4, override: true);
      expect(own.maxRetries, 4);
      own.setRetryDelay(77);
      expect([own.retryDelay, own.meta.retryDelay], [77, 77]);
      own.setRetryDelay(null);
      expect(own.retryDelay, 5);
      own.setChunkMode(null);
      m.setChunkMode(null);
      expect(own.chunkMode, ChunkMode.auto);
    });

    test('setters write into a config copy and show up in getConfig()', () {
      final config = DownloadXConfig(
          io: MockIo(), targetPath: '/downloads', headers: {'A': '1'});
      final m = DownloadX(config)
        ..setHeaders({'B': '2', 'A': null})
        ..setSpeedLimit(10)
        ..setTargetChunkCount(7)
        ..setMinChunkSize(99)
        ..setJournal(true)
        ..setMaxParallel(5)
        ..setTargetPath('/other');
      expect(
          m.getConfig(),
          allOf([
            containsPair('headers', {'B': '2'}),
            containsPair('speedLimit', 10),
            containsPair('targetChunkCount', 7),
            containsPair('minChunkSize', 99),
            containsPair('journal', true),
            containsPair('maxParallel', 5),
            containsPair('targetPath', '/other'),
            containsPair('chunkMode', 'auto'),
          ]));
      expect(config.headers, {'A': '1'});
      m.clearHeaders();
      expect(m.headers, isEmpty);
      expect(() => m.setMaxParallel(0), throwsArgumentError);
    });
  });
}
