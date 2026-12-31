import 'dart:io' show HttpServer, gzip;
import 'dart:math' show max;

import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import 'support.dart';

/// Real network, in-memory disk.
class _RealFetchIo extends MockIo {
  final _native = NativeIo();
  @override
  Future<FetchResponse> fetch(String url, [FetchInit? init]) =>
      _native.fetch(url, init);
}

// Known bugs — see README.md in this directory. IDs match the TS suite.
void main() {
  group('known bugs — file integrity', () {
    test('INT-01 a body that ends early is never reported as completed',
        () async {
      final h = await Harness.create(targetChunkCount: 1);
      final body = deterministicBytes(200);
      h.io.fetcher.route(urlA, MockRoute(body: body));
      h.io.fetchHook = (url, init, proceed) async {
        final res = await proceed();
        if (init?.method == 'HEAD') return res;
        // The server never gets past byte 120, no matter where a request
        // starts.
        final start = rangeStart(init);
        return CustomResponse(res,
            body: Stream.value(body.sublist(start, max(start, 120))));
      };
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(bodyGets(h.io), greaterThan(0));
      expect(d.state, DownloadState.error);
    });

    test('INT-02 resume re-downloads everything when the part file is gone',
        () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 10));
      final body = deterministicBytes(200);
      h.io.fetcher.route(urlA, MockRoute(body: body, etag: '"v1"'));
      final d = await h.manager.addUrl(urlA);
      await pauseAfter(d, 48);
      h.io.files.remove(d.partFilePath);

      final restored = (await restart(h.io))[d.id]!;
      await restored.start();
      expect(restored.state, DownloadState.completed);
      expect(h.io.files['/downloads/f.bin'], body);
    });

    test('INT-03 a resource that grew while paused is not cut at the old size',
        () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 10));
      final grown = deterministicBytes(300);
      final route = MockRoute(body: deterministicBytes(200), etag: '"v1"');
      h.io.fetcher.route(urlA, route);
      // Honour If-Range like a real server: a stale validator gets a full 200.
      h.io.fetchHook = (url, init, proceed) async {
        final validator = init?.headers?['If-Range'];
        route.ignoreRange = validator != null && validator != route.etag;
        return proceed();
      };
      final d = await h.manager.addUrl(urlA);
      await pauseAfter(d, 48);
      route
        ..body = grown
        ..etag = '"v2"';
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files['/downloads/f.bin'], grown);
    });

    // Green in Dart (NativeIo asks for identity); red in TypeScript.
    test('INT-04 a content-encoded response is not cut at its compressed size',
        () async {
      final text = 'hello world ' * 500;
      final gz = gzip.encode(text.codeUnits);
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) {
        final useGzip =
            (req.headers.value('accept-encoding') ?? '').contains('gzip');
        final payload = useGzip ? gz : text.codeUnits;
        if (useGzip) req.response.headers.set('content-encoding', 'gzip');
        req.response.contentLength = payload.length;
        if (req.method != 'HEAD') req.response.add(payload);
        req.response.close();
      });
      addTearDown(() => server.close(force: true));
      final h = await Harness.create(io: _RealFetchIo());
      final d = await h.manager.addUrl('http://127.0.0.1:${server.port}/t.txt');
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files['/downloads/t.txt']?.length, text.length);
    });

    test('INT-05 progress is persisted while a chunk is still running',
        () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 100));
      h.io.fetcher.route(urlA,
          MockRoute(body: deterministicBytes(5000), streamChunkSize: 100));
      final d = await h.manager.addUrl(urlA);
      final run = d.start();
      await sleep(2500);
      // A second manager sees exactly what a crashed process finds on disk.
      final recovered = (await restart(h.io))[d.id]!.downloadedBytes;
      d.pause();
      await run;
      expect(d.downloadedBytes, greaterThan(0));
      expect(recovered, greaterThan(0));
    });

    test(
        'INT-06 two downloads with the same filename do not overwrite each '
        'other', () async {
      final h = await Harness.create();
      final bodies = [deterministicBytes(40), deterministicBytes(50)];
      for (var i = 0; i < 2; i += 1) {
        final url = 'https://x.test/$i/f.bin';
        h.io.fetcher.route(url, MockRoute(body: bodies[i]));
        await (await h.manager.addUrl(url)).start();
      }
      final outputs = h.io.files.keys.where((f) => f.startsWith('/downloads/'));
      expect(outputs, hasLength(2));
      expect(h.io.files['/downloads/f.bin'], bodies[0]);
    });

    test('INT-07 finalize falls back to a copy when rename crosses devices',
        () async {
      final io = TestIo(onRename: (from, to) {
        if (from.startsWith('/cache/') && to.startsWith('/downloads/')) {
          throw Exception('EXDEV: cross-device link not permitted');
        }
      });
      final h = await Harness.create(io: io);
      final body = deterministicBytes(200);
      io.fetcher.route(urlA, MockRoute(body: body));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(io.files['/downloads/f.bin'], body);
      expect(io.files.containsKey(d.partFilePath), isFalse);
    });
  });
}
