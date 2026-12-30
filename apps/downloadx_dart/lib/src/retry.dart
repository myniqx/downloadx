import 'dart:async';
import 'dart:io' show HttpDate;
import 'dart:math';

import 'constants.dart';
import 'io.dart';

/// Marker error signalling that the HTTP response itself reported a failure.
/// The retry loop uses [status] to decide transient vs permanent.
class HttpStatusError implements Exception {
  final int status;
  final String statusText;
  final String message;

  /// Delay requested by the server through `Retry-After`, in ms.
  final int? retryAfterMs;

  /// Creates an [HttpStatusError] for the given [status] and [statusText].
  HttpStatusError(this.status, this.statusText,
      [String? message, this.retryAfterMs])
      : message = message ?? 'HTTP $status $statusText';

  /// Creates an [HttpStatusError] describing [res].
  HttpStatusError.from(FetchResponse res, [String? message])
      : this(res.status, res.statusText, message,
            parseRetryAfter(res.headers.get('retry-after')));

  @override
  String toString() => message;
}

/// Thrown when a Range request came back `200 OK` instead of `206 Partial
/// Content` — the server ignored the Range header. Retrying won't help; the
/// download falls back to a single full-body request. Status 200 is in neither
/// retry set, so the retry loop fails fast.
class RangeNotHonoredError extends HttpStatusError {
  /// Creates a [RangeNotHonoredError].
  RangeNotHonoredError()
      : super(
            200, 'OK', 'Server ignored Range header (HTTP 200 instead of 206)');
}

/// Thrown when a sized request is answered with a `Content-Encoding`: neither
/// sizes nor offsets of the original file can be trusted then.
class ContentEncodedError extends HttpStatusError {
  /// Creates a [ContentEncodedError] for the given [encoding].
  ContentEncodedError(int status, String encoding)
      : super(status, 'OK',
            'Server applied Content-Encoding "$encoding" to a sized request');
}

/// The connection closed cleanly before the promised number of bytes arrived.
class IncompleteBodyError implements Exception {
  final String message;

  /// Creates an [IncompleteBodyError].
  IncompleteBodyError(int received, int expected)
      : message =
            'connection closed early: received $received of $expected bytes';

  @override
  String toString() => message;
}

/// Parses `Retry-After` (delta seconds or an HTTP date) into milliseconds.
int? parseRetryAfter(String? value, {DateTime Function()? now}) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (RegExp(r'^\d+$').hasMatch(trimmed)) return int.parse(trimmed) * 1000;
  try {
    final wait =
        HttpDate.parse(trimmed).difference((now ?? DateTime.now)());
    return max(0, wait.inMilliseconds);
  } catch (_) {
    return null;
  }
}

/// Passed to [RetryOptions.onRetry] before each retry.
class RetryInfo {
  /// 1-based retry attempt number.
  final int attempt;

  /// Delay that will be waited before the retry fires (ms).
  final int delayMs;

  /// The error that triggered this retry.
  final Object error;

  /// Creates a [RetryInfo].
  const RetryInfo(
      {required this.attempt, required this.delayMs, required this.error});
}

typedef RetrySleep = Future<void> Function(int ms, CancelToken? signal);

/// Configuration for [withRetry].
class RetryOptions {
  /// Maximum number of retry attempts (not counting the initial try).
  final int maxRetries;

  /// Base delay in ms for the first retry.
  final int retryDelay;

  /// Multiplier applied per attempt: delay = retryDelay * backoff^attempt.
  final num retryBackoff;

  /// Abort signal — when fired, the retry loop exits immediately.
  final CancelToken? signal;

  /// Sleep implementation — overridable for deterministic tests.
  final RetrySleep? sleep;

  /// Observer invoked before each retry; useful for logging / events.
  final void Function(RetryInfo info)? onRetry;

  /// Asked after each transient failure. Returning true restores the full retry
  /// budget, so a long transfer isn't killed by a few unrelated drops.
  final bool Function()? madeProgress;

  /// Jitter source — overridable for deterministic tests.
  final Random? random;

  /// Creates a [RetryOptions].
  const RetryOptions({
    required this.maxRetries,
    required this.retryDelay,
    required this.retryBackoff,
    this.signal,
    this.sleep,
    this.onRetry,
    this.madeProgress,
    this.random,
  });
}

/// Runs [execute] with retry-on-failure. Retries only transient errors:
///   - network errors (anything that is NOT an [HttpStatusError] or [AbortError])
///   - HTTP 408/425/429/5xx (see [retryableStatus])
///
/// Permanent errors (4xx other than the retryable ones) and [AbortError]
/// (deliberate pause/cancel) fail fast.
Future<T> withRetry<T>(
  Future<T> Function(int attempt) execute,
  RetryOptions options,
) async {
  final sleep = options.sleep ?? _defaultSleep;
  final rng = options.random ?? Random();
  var attempt = 0;

  while (true) {
    if (options.signal?.isCancelled ?? false) {
      throw options.signal!.reason;
    }
    try {
      return await execute(attempt);
    } catch (err) {
      if (!_isRetryable(err)) rethrow;
      if (options.madeProgress?.call() ?? false) attempt = 0;
      if (attempt >= options.maxRetries) rethrow;
      final requested = err is HttpStatusError ? (err.retryAfterMs ?? 0) : 0;
      final delayMs = max(_computeDelay(options, attempt, rng),
          min(requested, maxRetryAfterMs));
      options.onRetry
          ?.call(RetryInfo(attempt: attempt + 1, delayMs: delayMs, error: err));
      await sleep(delayMs, options.signal);
      attempt += 1;
    }
  }
}

int _computeDelay(RetryOptions options, int attempt, Random rng) {
  final base = options.retryDelay;
  final factor = pow(options.retryBackoff, attempt).toDouble();
  // Full jitter within [base*factor/2, base*factor] so many retriers don't
  // rethunder the origin in lockstep.
  final ceiling = base * factor;
  final floor = ceiling / 2;
  return (floor + rng.nextDouble() * (ceiling - floor)).round();
}

bool _isRetryable(Object err) {
  if (err is HttpStatusError) {
    if (nonRetryableStatus.contains(err.status)) return false;
    if (retryableStatus.contains(err.status)) return true;
    // Unknown 4xx → permanent; unknown 5xx → retryable.
    return err.status >= 500;
  }
  // Deliberate abort (pause/cancel) is never retried.
  if (err is AbortError) return false;
  // Anything else (network, idle timeout, stall restart, DNS, TLS) retries.
  return true;
}

Future<void> _defaultSleep(int ms, CancelToken? signal) {
  if (signal?.isCancelled ?? false) {
    return Future.error(signal!.reason);
  }
  final completer = Completer<void>();
  Timer? timer;
  void Function()? dispose;
  timer = Timer(Duration(milliseconds: ms), () {
    dispose?.call();
    if (!completer.isCompleted) completer.complete();
  });
  if (signal != null) {
    dispose = signal.onCancel(() {
      timer?.cancel();
      if (!completer.isCompleted) completer.completeError(signal.reason);
    });
  }
  return completer.future;
}
