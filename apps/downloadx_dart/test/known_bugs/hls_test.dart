import 'dart:async';
import 'dart:typed_data';

import 'package:downloadx/downloadx.dart';
import 'package:downloadx/src/hls/session.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import 'support.dart';

const _endList = '#EXT-X-ENDLIST';

Uint8List _hex(String s) => Uint8List.fromList([
      for (var i = 0; i < s.length; i += 2)
        int.parse(s.substring(i, i + 2), radix: 16),
    ]);

// Known bugs — see README.md in this directory. IDs match the TS suite.
void main() {
  group('known bugs — HLS', () {
    test('HLS-01 a partially downloaded segment is not treated as complete',
        () async {
      final h = await Harness.create(
          targetChunkCount: 1, io: TestIo(writeDelayMs: 10));
      final segment = deterministicBytes(200);
      routePlaylist(h.io, playlistUrl, ['#EXTINF:5,', 's0.ts', _endList]);
      h.io.fetcher.route('https://x.test/s0.ts', MockRoute(body: segment));
      final d = await h.manager.addUrl(playlistUrl);
      await pauseAfter(d, 48);
      expect(d.state, DownloadState.paused);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], segment);
    });

    test('HLS-02 EXT-X-BYTERANGE segments download only their own range',
        () async {
      final h = await Harness.create();
      final media = deterministicBytes(200);
      routePlaylist(h.io, playlistUrl, [
        '#EXTINF:5,', '#EXT-X-BYTERANGE:120@0', 'a.ts', //
        '#EXTINF:5,', '#EXT-X-BYTERANGE:80', 'a.ts', _endList,
      ]);
      h.io.fetcher.route('https://x.test/a.ts', MockRoute(body: media));
      final d = await h.manager.addUrl(playlistUrl);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], media);
    });

    test('HLS-03 the EXT-X-MAP init segment is prepended to the output',
        () async {
      final h = await Harness.create();
      final init = Uint8List.fromList([9, 8, 7]);
      final segment = deterministicBytes(64);
      routePlaylist(h.io, playlistUrl, [
        '#EXT-X-MAP:URI="init.mp4"', '#EXTINF:5,', 'a.m4s', _endList, //
      ]);
      h.io.fetcher.route('https://x.test/init.mp4', MockRoute(body: init));
      h.io.fetcher.route('https://x.test/a.m4s', MockRoute(body: segment));
      final d = await h.manager.addUrl(playlistUrl);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], [...init, ...segment]);
    });

    test('HLS-04 AES-128 segments are decrypted, or the download fails clearly',
        () async {
      final h = await Harness.create();
      routePlaylist(h.io, playlistUrl, [
        '#EXT-X-KEY:METHOD=AES-128,URI="k.key",IV=0x0f0e0d0c0b0a09080706050403020100',
        '#EXTINF:5,', 'a.ts', _endList, //
      ]);
      h.io.fetcher.route('https://x.test/k.key',
          MockRoute(body: _hex('000102030405060708090a0b0c0d0e0f')));
      h.io.fetcher.route(
          'https://x.test/a.ts',
          MockRoute(
              body: _hex(
                  '7c055773ca229d7d0784214f3d53f7159032fd2451812e6d1d38f2fe3bc341bd')));
      final d = await h.manager.addUrl(playlistUrl);
      await d.start();
      // Rejecting is acceptable; saving ciphertext as a finished file is not.
      if (d.state == DownloadState.error) return;
      expect(String.fromCharCodes(h.io.files[d.targetFilePath]!),
          'downloadx-hls-aes-128-plaintext');
    });

    test('HLS-05 the playlist request carries the download headers', () async {
      final h = await Harness.create();
      h.manager.setHeaders({'X-Global': 'g'});
      routePlaylist(h.io, playlistUrl, ['#EXTINF:5,', 's0.ts', _endList]);
      h.io.fetcher.route(
          'https://x.test/s0.ts', MockRoute(body: deterministicBytes(9)));
      final d = await h.manager.addUrl(playlistUrl,
          const DownloadOptions(headers: {'Referer': 'https://page'}));
      await d.start();
      final requests =
          h.io.fetcher.requests.where((r) => r.url == playlistUrl).toList();
      expect(requests.length, greaterThan(1));
      for (final r in requests) {
        expect(r.headers, containsPair('X-Global', 'g'));
        expect(r.headers, containsPair('Referer', 'https://page'));
      }
    });

    test('HLS-06 variant downloads inherit the parent headers', () async {
      final h = await Harness.create();
      routePlaylist(h.io, playlistUrl, [
        '#EXT-X-STREAM-INF:BANDWIDTH=2000', 'a.m3u8', //
        '#EXT-X-STREAM-INF:BANDWIDTH=1000', 'b.m3u8',
      ]);
      final d = await h.manager.addUrl(playlistUrl,
          const DownloadOptions(headers: {'Referer': 'https://page'}));
      await d.start();
      final variants = h.manager.list().where((x) => x.id != d.id).toList();
      expect(variants, hasLength(2));
      expect(variants.map((v) => v.headers['Referer']),
          ['https://page', 'https://page']);
    });

    test('HLS-07 clear() removes segments that finished out of order',
        () async {
      final h = await Harness.create(targetChunkCount: 3);
      routePlaylist(h.io, playlistUrl,
          ['#EXTINF:5,', 's0.ts', '#EXTINF:5,', 's1.ts', _endList]);
      for (final n in [0, 1]) {
        h.io.fetcher.route(
            'https://x.test/s$n.ts', MockRoute(body: deterministicBytes(9)));
      }
      h.io.fetchHook = (url, init, proceed) async {
        if (url.endsWith('s0.ts')) await sleep(1000);
        return proceed();
      };
      final d = await h.manager.addUrl(playlistUrl);
      final run = d.start();
      await sleep(100);
      expect(h.io.files.keys.any((f) => f.endsWith('seg-000001.ts')), isTrue);
      await h.manager.clear(d.id);
      await run;
      expect(h.io.files.keys, isEmpty);
    });

    test(
        'HLS-08 variants land in the parent target directory with Windows '
        'paths', () async {
      final manager = await createDownloadX(DownloadXConfig(
          io: TestIo(windowsPaths: true), targetPath: r'C:\dl'));
      await HlsSession(id: 'p', context: manager).registerStreams(
        [
          const HlsStream(
              bandwidth: 1000,
              resolution: null,
              codecs: null,
              uri: 'https://x.test/a.m3u8')
        ],
        'v.m3u8',
        r'C:\dl\v.m3u8',
      );
      expect(manager.list().map((v) => v.targetPath), [r'C:\dl']);
    });

    test('HLS-09 relative segments resolve against the redirected playlist URL',
        () async {
      final h = await Harness.create();
      const redirected = 'https://cdn.test/deep/v.m3u8';
      final segment = deterministicBytes(9);
      routePlaylist(h.io, playlistUrl, ['#EXTINF:5,', 's0.ts', _endList]);
      h.io.fetcher.routes[playlistUrl]!.finalUrl = redirected;
      // Register the redirect target too: a fix may re-request the final URL.
      routePlaylist(h.io, redirected, ['#EXTINF:5,', 's0.ts', _endList]);
      h.io.fetcher
          .route('https://cdn.test/deep/s0.ts', MockRoute(body: segment));
      final d = await h.manager.addUrl(playlistUrl);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(h.io.files[d.targetFilePath], segment);
    });

    test('HLS-10 a transient playlist failure is retried', () async {
      final h = await Harness.create();
      routePlaylist(h.io, playlistUrl, ['#EXTINF:5,', 's0.ts', _endList],
          failTimes: 1);
      h.io.fetcher.route(
          'https://x.test/s0.ts', MockRoute(body: deterministicBytes(9)));
      final d = await h.manager.addUrl(playlistUrl);
      await d.start();
      expect(d.state, DownloadState.completed);
    });

    test('HLS-11 a hanging playlist request honours cancel and requestTimeout',
        () async {
      Future<Download> hang(Harness h) {
        routePlaylist(h.io, playlistUrl, ['#EXTINF:5,', 's0.ts', _endList]);
        // The probe succeeds; only the playlist body request never answers.
        h.io.fetchHook = (url, init, proceed) => init?.method == 'HEAD'
            ? proceed()
            : Completer<FetchResponse>().future;
        return h.manager.addUrl(playlistUrl);
      }

      final cancelled = await hang(await Harness.create());
      final run = cancelled.start();
      await sleep(30);
      cancelled.cancel();
      expect(await settlesWithin(run, 500), isTrue);
      expect(cancelled.state, DownloadState.cancelled);

      final timedOut =
          await hang(await Harness.create(requestTimeout: 50, maxRetries: 0));
      expect(await settlesWithin(timedOut.start(), 1000), isTrue);
      expect(timedOut.state, DownloadState.error);
    });
  });
}
