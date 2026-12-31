import 'dart:convert';
import 'dart:io' show HttpServer;

import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import 'support.dart';

// Behaviour both cores must share. IDs match the TS suite; a test may pass
// here and fail there (or the other way round).
void main() {
  group('core parity', () {
    test('PAR-01 URL ids are identical in both cores', () async {
      final m = (await Harness.create()).manager;
      expect((await m.addUrl('https://x.test/f.bin')).id, '0f3809b651147d3c');
      expect(
          (await m.addUrl('https://örnek.com/ş?q=1')).id, '71d812936ddcc7bf');
    });

    test('PAR-02 an encoded percent sign in the URL filename is decoded once',
        () {
      expect(filenameFromUrl('https://x.test/100%25.txt'), '100%.txt');
    });

    test('PAR-03 the creation log shows the options that were passed',
        () async {
      final h = await Harness.create();
      final d = await h.manager
          .addUrl(urlA, const DownloadOptions(filename: 'named.bin'));
      expect(d.renderedLogs.first.message, contains('named.bin'));
    });

    // Dart only: WHATWG fetch already decodes text() as UTF-8 in TypeScript.
    test('PAR-05 NativeIo text() decodes UTF-8', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        req.response.add(utf8.encode('bölüm-ş.ts'));
        req.response.close();
      });
      final res = await NativeIo().fetch('http://127.0.0.1:${server.port}/');
      expect(await res.text(), 'bölüm-ş.ts');
    });
  });
}
