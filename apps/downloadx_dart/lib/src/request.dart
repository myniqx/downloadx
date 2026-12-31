import 'dart:async';

import 'io.dart';

/// Completes with [future], or throws [token]'s reason as soon as it is
/// cancelled — even when the underlying operation ignores the token and never
/// settles. A value that arrives afterwards is handed to [onLate] so its
/// resources can be released.
Future<T> abortable<T>(Future<T> future, CancelToken token,
    {void Function(T value)? onLate}) {
  final completer = Completer<T>();
  final dispose = token.onCancel(() {
    if (!completer.isCompleted) completer.completeError(token.reason);
  });
  future.then((value) {
    dispose();
    if (completer.isCompleted) {
      onLate?.call(value);
    } else {
      completer.complete(value);
    }
  }, onError: (Object error, StackTrace stack) {
    dispose();
    if (!completer.isCompleted) completer.completeError(error, stack);
  });
  return completer.future;
}

/// Runs [operation] with a token that is cancelled together with [signal], or
/// when no progress is reported through `touch` for [timeoutMs].
Future<T> withTimeout<T>(
  Future<T> Function(CancelToken signal, void Function() touch) operation, {
  CancelToken? signal,
  int? timeoutMs,
  void Function(T value)? onLate,
}) async {
  if (signal != null && signal.isCancelled) throw signal.reason;
  final token = CancelToken();
  Timer? timer;
  void touch() {
    if (timeoutMs == null) return;
    timer?.cancel();
    timer = Timer(Duration(milliseconds: timeoutMs), () {
      token.cancel(
          TransientAbort('request timeout: no response for ${timeoutMs}ms'));
    });
  }

  final dispose = signal?.onCancel(() => token.cancel(signal.reason));
  touch();
  try {
    return await abortable(operation(token, touch), token, onLate: onLate);
  } finally {
    timer?.cancel();
    dispose?.call();
  }
}

/// Frees the connection behind a response whose body will not be read.
void releaseBody(FetchResponse res) {
  try {
    final subscription = res.body?.listen((_) {}, onError: (_) {});
    subscription?.cancel().catchError((_) {});
  } catch (_) {
    /* best effort */
  }
}

const _credentialHeaders = {'authorization', 'cookie', 'proxy-authorization'};

/// Headers that may be sent to [target] when they were configured for
/// [origin]. Credentials are dropped once a redirect or playlist points at
/// another host; the same host (including an http → https upgrade) and its
/// subdomains keep them.
Map<String, String> headersFor(
    String target, String origin, Map<String, String> headers) {
  if (_sharesCredentials(target, origin)) return {...headers};
  return {
    for (final entry in headers.entries)
      if (!_credentialHeaders.contains(entry.key.toLowerCase()))
        entry.key: entry.value,
  };
}

bool _sharesCredentials(String target, String origin) {
  final to = Uri.tryParse(target);
  final from = Uri.tryParse(origin);
  if (to == null || from == null || to.host.isEmpty) return false;
  if (to.scheme == from.scheme && to.host == from.host && to.port == from.port) {
    return true;
  }
  // Never downgrade: credentials meant for https must not travel over http.
  if (to.scheme != 'https' && to.scheme != from.scheme) return false;
  if (!_hasDefaultPort(to) || !_hasDefaultPort(from)) return false;
  return to.host == from.host || to.host.endsWith('.${from.host}');
}

bool _hasDefaultPort(Uri uri) => uri.port == (uri.scheme == 'https' ? 443 : 80);

/// Copy of [headers] that is safe to log: names are kept, values are not.
Map<String, String?> redactHeaders(Map<String, String?> headers) =>
    headers.map((name, value) =>
        MapEntry(name, value == null ? null : '[redacted]'));
