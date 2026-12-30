import 'dart:async';

import 'package:downloadx/downloadx.dart';
import 'package:downloadx/src/request.dart';
import 'package:downloadx/src/retry.dart' show parseRetryAfter;
import 'package:test/test.dart';

void main() {
  group('headersFor', () {
    const headers = {
      'Authorization': 'a',
      'cookie': 'c',
      'Proxy-Authorization': 'p',
      'Referer': 'r',
    };
    const from = 'https://example.com/file';
    const cases = {
      'https://example.com/other': true,
      'https://cdn.example.com/file': true,
      'https://evil-example.com/file': false,
      'https://example.com.evil.test/file': false,
      'http://example.com/file': false,
      'https://example.com:8443/file': false,
      'not a url': false,
    };
    cases.forEach((target, kept) {
      test('$target keeps credentials: $kept', () {
        expect(headersFor(target, from, headers),
            kept ? headers : {'Referer': 'r'});
      });
    });

    test('allows an upgrade from http to https on the same host', () {
      expect(headersFor('https://a.test/', 'http://a.test/', headers), headers);
    });
  });

  test('redactHeaders keeps names and removals but hides values', () {
    expect(redactHeaders({'Cookie': 'secret', 'Old': null}),
        {'Cookie': '[redacted]', 'Old': null});
  });

  group('abortable / withTimeout', () {
    test('rejects at once and hands a late value to onLate', () async {
      final token = CancelToken();
      final operation = Completer<String>();
      final late = <String>[];
      final result = abortable(operation.future, token, onLate: late.add);
      token.cancel();
      await expectLater(result, throwsA(isA<AbortError>()));
      operation.complete('late');
      await Future<void>.delayed(Duration.zero);
      expect(late, ['late']);
    });

    test('times out an operation that never settles', () async {
      await expectLater(
          withTimeout((_, __) => Completer<void>().future, timeoutMs: 10),
          throwsA(isA<TransientAbort>()));
    });

    test('does not start when already aborted', () async {
      var started = false;
      final token = CancelToken()..cancel();
      await expectLater(
          withTimeout((_, __) async => started = true, signal: token),
          throwsA(isA<AbortError>()));
      expect(started, isFalse);
    });
  });

  group('parseRetryAfter', () {
    const cases = {
      null: null,
      '3': 3000,
      'Thu, 01 Jan 2026 00:00:10 GMT': 10000,
      'Wed, 31 Dec 2025 00:00:00 GMT': 0,
      'soon': null,
    };
    cases.forEach((value, expected) {
      test('$value → $expected', () {
        expect(parseRetryAfter(value, now: () => DateTime.utc(2026)), expected);
      });
    });
  });
}
