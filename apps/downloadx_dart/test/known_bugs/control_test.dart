import 'dart:async';

import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import 'support.dart';

// Known bugs — see README.md in this directory. IDs match the TS suite.
void main() {
  group('known bugs — lifecycle and network control', () {
    test('CTL-01 throttle serves a request larger than its capacity', () async {
      final throttle = Throttle(1000);
      final served = await settlesWithin(throttle.consume(1500), 2500);
      if (!served) throttle.setCapacity(0); // stop its endless refill timer
      expect(served, isTrue);
    });

    test('CTL-02 start() after an error retries the failed chunks', () async {
      final h = await Harness.create(maxRetries: 0, targetChunkCount: 1);
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(100), failTimes: 1));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.error);
      await d.start();
      expect(d.state, DownloadState.completed);
    });

    test('CTL-03 pause() during probing prevents the body download', () async {
      final h = await Harness.create();
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(400)));
      delayFetch(h.io, 30);
      final d = await h.manager.addUrl(urlA);
      final run = d.start();
      await sleep(5);
      expect(d.state, DownloadState.probing);
      d.pause();
      await run;
      expect(d.state, DownloadState.paused);
      expect(bodyGets(h.io), 0);
    });

    test('CTL-04 cancel() interrupts a hanging probe', () async {
      final h = await Harness.create();
      h.io.fetchHook =
          (url, init, proceed) => Completer<FetchResponse>().future;
      final d = await h.manager.addUrl(urlA);
      final run = d.start();
      await sleep(5);
      d.cancel();
      expect(await settlesWithin(run, 500), isTrue);
      expect(d.state, DownloadState.cancelled);
    });

    test('CTL-05 requestTimeout applies to the probe', () async {
      final h = await Harness.create(requestTimeout: 50, maxRetries: 0);
      h.io.fetchHook =
          (url, init, proceed) => Completer<FetchResponse>().future;
      final d = await h.manager.addUrl(urlA);
      expect(await settlesWithin(d.start(), 1000), isTrue);
      expect(d.state, DownloadState.error);
    });

    test('CTL-06 pause() during a retry backoff takes effect immediately',
        () async {
      final h = await Harness.create(retryDelay: 1500, targetChunkCount: 1);
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(100), failTimes: 1));
      final d = await h.manager.addUrl(urlA);
      final run = d.start();
      await waitFor(() => bodyGets(h.io) == 1, 'first failing GET');
      await sleep(20);
      d.pause();
      expect(await settlesWithin(run, 400), isTrue);
    });

    test('CTL-07 start() right after pause() resumes the download', () async {
      final h = await Harness.create(targetChunkCount: 1);
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(200)));
      delayFetch(h.io, 20);
      final d = await h.manager.addUrl(urlA);
      await h.manager.start(d.id);
      await waitFor(() => d.state == DownloadState.downloading, 'downloading');
      h.manager.pause(d.id);
      await h.manager.start(d.id);
      await sleep(500);
      expect(d.state, DownloadState.completed);
    });

    test('CTL-08 maxParallel also holds when resuming probed downloads',
        () async {
      final h = await Harness.create(maxParallel: 1, targetChunkCount: 1);
      delayFetch(h.io, 30);
      for (final n in ['a', 'b', 'c']) {
        final url = 'https://x.test/$n';
        h.io.fetcher.route(url, MockRoute(body: deterministicBytes(200)));
        final d = await h.manager.addUrl(url);
        final run = d.start();
        await waitFor(
            () => d.state == DownloadState.downloading, 'downloading');
        d.pause();
        await run;
      }
      var active = 0;
      var peak = 0;
      h.manager.emitter.onType<StateChangeEvent>((e) {
        if (e.current == DownloadState.downloading) active += 1;
        if (e.previous == DownloadState.downloading) active -= 1;
        if (active > peak) peak = active;
      });
      for (final d in h.manager.list()) {
        await h.manager.start(d.id);
      }
      await waitFor(
          () =>
              h.manager.list().every((d) => d.state == DownloadState.completed),
          'completion');
      expect(peak, 1);
    });

    test('CTL-09 clear() of everything does not launch queued downloads',
        () async {
      final h = await Harness.create(maxParallel: 1);
      delayFetch(h.io, 30);
      for (final n in ['a', 'b']) {
        h.io.fetcher.route(
            'https://x.test/$n', MockRoute(body: deterministicBytes(200)));
        await h.manager.addUrl('https://x.test/$n');
      }
      await h.manager.start();
      await sleep(45);
      await h.manager.clear();
      await sleep(300);
      expect(h.io.fetcher.requests.where((r) => r.url.endsWith('/b')), isEmpty);
      expect(h.io.files.keys, isEmpty);
    });

    test('CTL-10 the retry budget resets once a chunk makes progress',
        () async {
      final h = await Harness.create(maxRetries: 2, targetChunkCount: 1);
      final body = deterministicBytes(1000);
      // Every connection delivers 200 bytes, then drops.
      h.io.fetcher.route(
          urlA,
          MockRoute(
              body: body,
              streamChunkSize: 100,
              failStreamTimes: 4,
              failStreamAfterBytes: 200));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files['/downloads/f.bin'], body);
    });

    test('CTL-11 a transient failure during the probe is retried', () async {
      final h = await Harness.create();
      // No HEAD size, so the probe depends on the GET that fails once.
      h.io.fetcher.route(
          urlA,
          MockRoute(
              body: deterministicBytes(40),
              headWithoutLength: true,
              failTimes: 1));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
    });

    test('CTL-12 the body of a rejected response is released', () async {
      final h = await Harness.create(maxRetries: 0, targetChunkCount: 1);
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(50)));
      var released = false;
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method == 'HEAD') return res;
        init?.signal?.onCancel(() => released = true);
        final body = StreamController<List<int>>(onCancel: () {
          released = true;
        });
        return CustomResponse(res, status: 503, body: body.stream);
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.error);
      expect(released, isTrue);
    });

    test('CTL-13 Retry-After delays the next attempt', () async {
      final h = await Harness.create(targetChunkCount: 1);
      h.io.fetcher.route(
          urlA,
          MockRoute(
              body: deterministicBytes(50), failTimes: 1, failStatus: 429));
      final clock = Stopwatch()..start();
      final attempts = <int>[];
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method == 'GET') attempts.add(clock.elapsedMilliseconds);
        return res.status == 429
            ? CustomResponse(res, headers: {'retry-after': '1'})
            : res;
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(attempts, hasLength(2));
      expect(attempts[1] - attempts[0], greaterThanOrEqualTo(900));
    });

    test('CTL-14 an expired redirect target is refreshed by probing again',
        () async {
      final h = await Harness.create(targetChunkCount: 1);
      h.io.fetcher.route(urlA, MockRoute(body: deterministicBytes(50)));
      h.io.fetcher.route(
          'https://cdn.test/f?sig=1',
          MockRoute(
              body: deterministicBytes(50), failTimes: 999, failStatus: 403));
      h.io.fetcher.route(
          'https://cdn.test/f?sig=2', MockRoute(body: deterministicBytes(50)));
      var probes = 0;
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (url != urlA || init?.method != 'HEAD') return res;
        probes += 1;
        return CustomResponse(res,
            url: 'https://cdn.test/f?sig=${probes > 1 ? 2 : 1}');
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      // Refreshing automatically or on the next explicit start() are both fine.
      if (d.state != DownloadState.completed) await d.start();
      expect(d.state, DownloadState.completed);
    });

    test('CTL-15 stall restarts do not use up the retry budget', () async {
      final body = deterministicBytes(300);
      final io = MockIo();
      final h = await Harness.create(io: io, maxRetries: 0);
      final d = await h.manager.addUrl(urlA);
      io.fetcher.route(urlA, MockRoute(body: body));
      // Every response delivers 100 bytes, then goes silent.
      io.fetchHook = (url, init, proceed) async {
        final start = rangeStart(init);
        final stream = StreamController<List<int>>();
        stream.add(body.sublist(start, start + 100));
        if (start + 100 >= body.length) unawaited(stream.close());
        return CustomResponse(await proceed(), body: stream.stream);
      };
      final chunk = Chunk(ChunkParams(
        id: 'c0',
        downloadId: 'd',
        url: urlA,
        targetFilePath: '/downloads/f.part',
        offset: 0,
        length: body.length,
        initialDownloadedBytes: 0,
        acceptsRanges: true,
        global: d,
        emitter: EventEmitter(),
        medianSpeedRef: () => 0,
      ));
      final run = chunk.run();
      for (final bytes in [100, 200]) {
        await waitFor(() => chunk.downloadedBytes == bytes, '$bytes bytes');
        chunk.restart('stalled');
      }
      expect(await settlesWithin(run, 1000), isTrue);
      expect(chunk.status, ChunkStatus.completed);
      expect(io.files['/downloads/f.part'], body);
    });

    test('CTL-16 the full body sent instead of a range is released', () async {
      final h = await Harness.create();
      final body = deterministicBytes(400);
      h.io.fetcher.route(urlA, MockRoute(body: body));
      var ignored = 0;
      var released = 0;
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method != 'GET' || init?.headers?['Range'] == null) {
          return res;
        }
        ignored += 1;
        final stream = StreamController<List<int>>(onCancel: () => released += 1);
        return CustomResponse(res, status: 200, body: stream.stream);
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], body);
      expect(ignored, greaterThan(0));
      expect(released, ignored);
    });
  });
}
