import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import '../known_bugs/support.dart';

const oldUrl = 'https://x.test/f.bin?signature=old';
const newUrl = 'https://x.test/f.bin?signature=new';

// Matches addressAndQueue.test.ts of the TS suite.
void main() {
  group('setUrl', () {
    test('keeps the progress when the new address has the same file', () async {
      final h = await Harness.create(
          io: TestIo(writeDelayMs: 2), targetChunkCount: 1);
      final body = deterministicBytes(4000);
      for (final url in [oldUrl, newUrl]) {
        h.io.fetcher.route(
            url, MockRoute(body: body, etag: '"1"', streamChunkSize: 100));
      }
      final d = await h.manager.addUrl(oldUrl);
      await pauseAfter(d, 500);
      final before = d.downloadedBytes;
      d.setUrl(newUrl);
      expect(d.url, newUrl);
      expect(d.downloadedBytes, before);
      await d.start();
      expect(d.state, DownloadState.completed);
      final get = h.io.fetcher.requests
          .lastWhere((r) => r.url == newUrl && r.method == 'GET');
      expect(get.headers['Range'], startsWith('bytes=$before-'));
      expect(h.io.files[d.targetFilePath], body);
    });

    test('starts over when the new address has another file', () async {
      final h = await Harness.create(
          io: TestIo(writeDelayMs: 2), targetChunkCount: 1);
      h.io.fetcher.route(oldUrl,
          MockRoute(body: deterministicBytes(4000), streamChunkSize: 100));
      final body = deterministicBytes(3000);
      h.io.fetcher.route(newUrl, MockRoute(body: body, streamChunkSize: 100));
      final d = await h.manager.addUrl(oldUrl);
      await pauseAfter(d, 500);
      d.setUrl(newUrl);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], body);
    });

    test('is refused while running and after completion', () async {
      final h = await Harness.create(targetChunkCount: 1);
      delayFetch(h.io, 20);
      h.io.fetcher.route(oldUrl, MockRoute(body: deterministicBytes(200)));
      final d = await h.manager.addUrl(oldUrl);
      final run = d.start();
      expect(() => d.setUrl(newUrl), throwsStateError);
      await run;
      expect(() => d.setUrl(newUrl), throwsStateError);
      expect(d.url, oldUrl);
    });

    test('survives a restart, and the old address can be added again',
        () async {
      final h = await Harness.create();
      final d = await h.manager.addUrl(oldUrl);
      d.setUrl(newUrl);
      await d.persist();
      final restarted = await restart(h.io);
      expect(restarted[d.id]?.url, newUrl);
      final again = await restarted.addUrl(oldUrl);
      expect(again.id, isNot(d.id));
      expect(again.url, oldUrl);
      expect(await restarted.addUrl(oldUrl), same(again));
    });
  });

  test('moveInQueue changes which download runs next', () async {
    final h = await Harness.create(maxParallel: 1);
    delayFetch(h.io, 10);
    final ids = <String, String>{};
    for (final n in ['a', 'b', 'c', 'd']) {
      final url = 'https://x.test/$n';
      h.io.fetcher.route(url, MockRoute(body: deterministicBytes(100)));
      ids[n] = (await h.manager.addUrl(url)).id;
    }
    final finished = <String>[];
    h.manager.emitter
        .onType<CompletedEvent>((e) => finished.add(e.downloadId));
    for (final n in ['a', 'b', 'c', 'd']) {
      await h.manager.start(ids[n]);
    }
    expect(h.manager.queued, [ids['b'], ids['c'], ids['d']]);
    expect(h.manager.moveInQueue(ids['d']!, 0), isTrue);
    expect(h.manager.moveInQueue(ids['b']!, 99), isTrue);
    expect(h.manager.moveInQueue(ids['a']!, 0), isFalse);
    expect(h.manager.queued, [ids['d'], ids['c'], ids['b']]);
    await waitFor(() => finished.length == 4, 'completion');
    expect(finished, [ids['a'], ids['d'], ids['c'], ids['b']]);
  });
}
