import 'dart:convert';

import 'package:downloadx/downloadx.dart';
import 'package:test/test.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';
import 'support.dart';

final _separator = RegExp(r'[/\\]');

// Known bugs — see README.md in this directory. IDs match the TS suite.
void main() {
  group('known bugs — security', () {
    test('SEC-01 Content-Disposition cannot escape the target directory',
        () async {
      final h = await Harness.create();
      h.io.fetcher.route(
          urlA,
          MockRoute(
              body: deterministicBytes(10),
              contentDisposition: 'attachment; filename="../../etc/evil"'));
      final d = await h.manager.addUrl(urlA);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(d.filename, isNot(contains(_separator)));
    });

    test('SEC-02 an encoded URL segment cannot escape the target directory',
        () async {
      final h = await Harness.create();
      const url = 'https://x.test/..%2f..%5cevil';
      h.io.fetcher.route(url, MockRoute(body: deterministicBytes(10)));
      final d = await h.manager.addUrl(url);
      await d.start();
      expect(d.state, DownloadState.completed);
      expect(d.filename, isNot(contains(_separator)));
    });

    test('SEC-03 credentials are not forwarded to a redirected foreign host',
        () async {
      final h = await Harness.create();
      const cdn = 'https://cdn.other/f';
      h.io.fetcher
          .route(urlA, MockRoute(body: deterministicBytes(200), finalUrl: cdn));
      h.io.fetcher.route(cdn, MockRoute(body: deterministicBytes(200)));
      final d = await h.manager.addUrl(
          urlA,
          const DownloadOptions(headers: {
            'Authorization': 'secret',
            'Cookie': 'sid=1',
            'X-Plain': 'ok',
          }));
      await d.start();
      expect(d.state, DownloadState.completed);
      final leaked = h.io.fetcher.requests
          .where((r) => r.url == cdn)
          .expand((r) => r.headers.keys)
          .where((k) => ['authorization', 'cookie'].contains(k.toLowerCase()));
      expect(leaked, isEmpty);
    });

    test('SEC-04 header secrets never reach the persistent log', () async {
      final h = await Harness.create();
      final d = await h.manager
          .addUrl(urlA, DownloadOptions(headers: {'Cookie': 'top-secret'}));
      d.setHeaders({'Authorization': 'top-secret'});
      final stored = jsonEncode(d.logs.map((e) => e.toJson()).toList());
      expect('$stored ${d.renderedLogs}', isNot(contains('top-secret')));
    });
  });
}
