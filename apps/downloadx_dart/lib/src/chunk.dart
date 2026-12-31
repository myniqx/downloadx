import 'dart:async';
import 'dart:typed_data';

import 'config.dart';
import 'constants.dart';
import 'events.dart';
import 'io.dart';
import 'request.dart';
import 'retry.dart';
import 'speed_tracker.dart';
import 'types.dart';

/// The request was answered with the full body instead of the requested range.
const String failureRangeNotHonored = 'range-not-honored';

/// The response was compressed, so sizes can't be trusted.
const String failureContentEncoded = 'content-encoded';

/// The URL itself was refused, possibly because the link expired.
const String failureLinkRejected = 'link-rejected';

const _linkRejectedStatus = {401, 403, 404, 410};

/// Ends a stalled attempt so the request is issued again.
class _StallRestart extends TransientAbort {
  const _StallRestart(super.message);
}

/// Immutable configuration passed to a [Chunk] at construction.
class ChunkParams {
  /// Unique identifier for this chunk.
  final String id;

  /// Identifier of the parent download.
  final String downloadId;

  /// The URL to fetch bytes from.
  final String url;

  /// URL the headers were configured for; other hosts don't get credentials.
  /// Defaults to [url].
  final String? originUrl;

  /// Absolute path of the in-progress `.part` file.
  final String targetFilePath;

  /// Byte offset within the file where this chunk begins.
  final int offset;

  /// Position in the remote resource, when it differs from [offset].
  final int? remoteOffset;

  /// Number of bytes this chunk is responsible for.
  final int length;

  /// Bytes already written from a previous session (resume).
  final int initialDownloadedBytes;
  final bool acceptsRanges;

  /// Validators sent as `If-Range` so a changed resource can't be spliced.
  final String? etag;
  final String? lastModified;

  /// Live reference to download config — values read per-retry, not snapshotted.
  final DownloadConfig global;

  /// HLS segment mode. A segment chunk downloads a whole segment file from byte
  /// 0 into its own [targetFilePath] (offset is always 0), is never split, and
  /// — when the segment size is unknown — streams until EOF. Retry, throttle,
  /// speed tracking and resume all behave exactly as for a normal chunk.
  final bool isSegment;

  /// HLS segment: resolved source segment URI (for snapshot persistence).
  final String? uri;

  /// HLS segment: segment duration in seconds (from #EXTINF), for ETA.
  final double? durationSec;
  final EventEmitter emitter;

  /// Optional throttle hook — called with bytes-just-read before write.
  final Future<void> Function(int bytes, CancelToken? signal)? throttle;

  /// Reference speed for quality classification (bytes/sec).
  final double Function() medianSpeedRef;

  /// Clock, overridable for deterministic tests.
  final int Function()? now;

  /// Creates a [ChunkParams].
  const ChunkParams({
    required this.id,
    required this.downloadId,
    required this.url,
    this.originUrl,
    required this.targetFilePath,
    required this.offset,
    this.remoteOffset,
    required this.length,
    required this.initialDownloadedBytes,
    required this.acceptsRanges,
    this.etag,
    this.lastModified,
    required this.global,
    this.isSegment = false,
    this.uri,
    this.durationSec,
    required this.emitter,
    this.throttle,
    required this.medianSpeedRef,
    this.now,
  });
}

/// A single byte range being downloaded. Chunks are independent; a Download
/// owns many and orchestrates splits/reassignments.
///
/// Each chunk issues one HTTP request per `run()` attempt, streams the body
/// writing to `targetFilePath` at `offset + progress`, emits progress /
/// lifecycle / quality events, and supports abort via [pause]. Chunks are NOT
/// reused — a fresh instance is constructed for every attempt.
class Chunk {
  final String id;
  final String downloadId;
  final int offset;
  int _length;

  ChunkStatus _status = ChunkStatus.pending;
  int _downloadedBytes;
  ChunkQuality _quality = ChunkQuality.good;
  int _retries = 0;
  String? _lastError;

  /// Set when the failure carries scheduling meaning for the Download.
  String? _failureCode;
  Object? _failure;

  final SpeedTracker _tracker;

  /// Aborts the current request; the retry loop may issue another one.
  CancelToken? _attemptAbort;

  /// Aborts the whole run, including the wait between two attempts.
  CancelToken? _runAbort;
  final ChunkParams _params;

  Chunk(this._params)
      : id = _params.id,
        downloadId = _params.downloadId,
        offset = _params.offset,
        _length = _params.length,
        _downloadedBytes = _params.initialDownloadedBytes,
        _tracker = SpeedTracker(_params.global.speedSampleWindow, _params.now) {
    if (_length > 0 && _downloadedBytes >= _length) {
      _status = ChunkStatus.completed;
    }
  }

  /// Current byte length of this chunk (may shrink when the tail is split off).
  int get length => _length;

  /// Current lifecycle state.
  ChunkStatus get status => _status;

  /// Bytes written to disk so far (including any resumed progress).
  int get downloadedBytes => _downloadedBytes;

  /// Bytes still to download, clamped to zero.
  int get remainingBytes => (_length - _downloadedBytes).clamp(0, _length);

  /// Qualitative health classification updated after each write.
  ChunkQuality get quality => _quality;

  /// Live speed tracker for this chunk.
  SpeedTracker get speedTracker => _tracker;

  /// Why the chunk failed, when the Download can do something about it: one of
  /// [failureRangeNotHonored], [failureContentEncoded], [failureLinkRejected].
  String? get failureCode => _failureCode;

  /// The error behind a `failed` status.
  Object? get failure => _failure;

  /// True for HLS segment chunks — never split, written from byte 0.
  bool get isSegment => _params.isSegment;

  /// Human-readable description of the last error, or null.
  String? get lastError => _lastError;

  /// Returns an immutable snapshot of the current chunk state for persistence.
  ChunkSnapshot snapshot() => ChunkSnapshot(
        id: id,
        offset: offset,
        length: _length,
        downloadedBytes: _downloadedBytes,
        status: _status,
        quality: _quality,
        retries: _retries,
        lastError: _lastError,
        // Segment chunks carry extra fields so they can be rebuilt on resume.
        isSegment: _params.isSegment ? true : null,
        targetFilePath: _params.isSegment ? _params.targetFilePath : null,
        uri: _params.isSegment ? _params.uri : null,
        durationSec: _params.isSegment ? _params.durationSec : null,
        remoteOffset: _params.isSegment ? _params.remoteOffset : null,
      );

  /// Shrink this chunk so the tail portion can be given to another chunk.
  /// Returns the byte range removed, or null if too close to completion.
  ByteRange? truncateTail(int minRemaining) {
    // Segment chunks map 1:1 to a segment file and are never split.
    if (isSegment) return null;
    final remaining = remainingBytes;
    if (remaining < minRemaining * 2) return null;
    // Cut the unclaimed half — leave at least `minRemaining` for ourselves.
    final keepFromEnd = remaining ~/ 2;
    final newLength = _length - keepFromEnd;
    final removedOffset = offset + newLength;
    final removedLength = keepFromEnd;
    _length = newLength;
    return ByteRange(offset: removedOffset, length: removedLength);
  }

  /// Fires abort; resume is possible if `run()` is called again afterwards.
  void pause() {
    if (_status == ChunkStatus.completed || _status == ChunkStatus.failed) {
      return;
    }
    _setStatus(ChunkStatus.paused);
    _abortRun();
  }

  /// Permanent stop — status becomes `failed` with reason.
  void fail(String reason) {
    _lastError = reason;
    _setStatus(ChunkStatus.failed);
    _abortRun();
  }

  /// Marks this chunk as reassigned (its range was moved to another chunk).
  void markReassigned() {
    _setStatus(ChunkStatus.reassigned);
    _abortRun();
  }

  void _abortRun() {
    _runAbort?.cancel();
    _attemptAbort?.cancel();
  }

  /// Aborts the current attempt so the retry loop reissues the request from the
  /// bytes already written. Used for stall recovery. It only uses up a retry
  /// when the previous restart brought no progress.
  void restart(String reason) {
    if (_status != ChunkStatus.downloading) return;
    _attemptAbort?.cancel(_StallRestart('restart: $reason'));
  }

  /// Runs the download. Completes when the chunk finishes, fails permanently,
  /// or is paused / reassigned (status reflects the reason).
  Future<void> run() async {
    if (_status == ChunkStatus.completed) return;
    if (_downloadedBytes >= _length) {
      _setStatus(ChunkStatus.completed);
      return;
    }

    _setStatus(ChunkStatus.downloading);
    _params.global.addLog(code: 'chunk.initialized', params: {
      'id': id,
      'offset': offset,
      'end': offset + _length,
    });

    final run = CancelToken();
    _runAbort = run;
    _failureCode = null;
    _failure = null;
    // High-water mark: a restart from byte 0 only counts as progress once it
    // gets further than any attempt before it.
    var furthest = _downloadedBytes;
    bool madeProgress() {
      if (_downloadedBytes <= furthest) return false;
      furthest = _downloadedBytes;
      return true;
    }

    var restarted = false;

    try {
      await withRetry<void>(
        (attempt) async {
          while (true) {
            try {
              return await _executeOnce();
            } on _StallRestart {
              final free = madeProgress() || !restarted;
              if (!free || _status != ChunkStatus.downloading) rethrow;
              restarted = true;
              _retries += 1;
            }
          }
        },
        RetryOptions(
          maxRetries: _params.global.maxRetries,
          retryDelay: _params.global.retryDelay,
          retryBackoff: _params.global.retryBackoff,
          signal: run,
          madeProgress: madeProgress,
          onRetry: (info) {
            _retries += 1;
            _lastError = _toMessage(info.error);
            _params.global.addLog(
              level: DiagnosticLevel.warn,
              code: 'chunk.retry',
              params: {
                'id': id,
                'attempt': info.attempt,
                'message': _lastError,
                'delayMs': info.delayMs,
              },
            );
          },
        ),
      );
      if (_status == ChunkStatus.downloading) {
        _params.global.addLog(
            code: 'chunk.completed',
            params: {'id': id, 'bytes': _downloadedBytes});
        _setStatus(ChunkStatus.completed);
      }
    } catch (err) {
      // pause(), fail() and markReassigned() already set the final status.
      if (_status != ChunkStatus.downloading) return;
      _failureCode = _failureCodeOf(err);
      _failure = err;
      _lastError = _toMessage(err);
      _params.global.addLog(
        level: DiagnosticLevel.error,
        code: 'chunk.failed',
        params: {'id': id, 'message': _lastError},
      );
      _setStatus(ChunkStatus.failed);
      _params.emitter.emit(
          ErrorEvent(downloadId, chunkId: id, error: err, fatal: false));
    }
  }

  Future<void> _executeOnce() async {
    final controller = CancelToken();
    _attemptAbort = controller;

    // Servers without range support always send the body from byte zero, so
    // partial progress cannot be resumed — discard it before re-requesting,
    // otherwise start-of-file bytes get written into the middle of the file.
    if (!_params.acceptsRanges && _downloadedBytes > 0) {
      _params.global.addLog(
        level: DiagnosticLevel.warn,
        code: 'chunk.no-range-restart',
        params: {'id': id, 'discarded': _downloadedBytes},
      );
      _downloadedBytes = 0;
      // The new body may be shorter; don't leave the tail of the old one.
      if (_length == unknownSizeLength) {
        await _params.global.io.unlink(_params.targetFilePath);
      }
    }

    // Idle timer: armed only while waiting on the network, so slow disks or
    // throttle waits can't trip it, and long downloads run as long as data
    // keeps arriving.
    Timer? idleTimer;
    void clearIdle() {
      idleTimer?.cancel();
      idleTimer = null;
    }

    void armIdle() {
      final ms = _params.global.requestTimeout;
      clearIdle();
      idleTimer = Timer(Duration(milliseconds: ms), () {
        controller.cancel(
            TransientAbort('idle timeout: no data received for ${ms}ms'));
      });
    }

    try {
      final remoteOffset = _params.remoteOffset ?? offset;
      final rangeStart = remoteOffset + _downloadedBytes;
      final headers = <String, String>{
        // Compressed bytes can't be addressed by offset.
        'Accept-Encoding': 'identity',
        ...headersFor(_params.url, _params.originUrl ?? _params.url,
            _params.global.headers),
      };
      var rangeSent = false;
      final openEnded = _length == unknownSizeLength;
      if (_params.acceptsRanges) {
        headers['Range'] = openEnded
            ? 'bytes=$rangeStart-'
            : 'bytes=$rangeStart-${remoteOffset + _length - 1}';
        rangeSent = true;
        final validator = rangeValidator(_params.etag, _params.lastModified);
        if (validator != null) headers['If-Range'] = validator;
      }
      _params.global.addLog(code: 'chunk.fetch.started', params: {
        'id': id,
        'url': _params.url,
        'range': headers['Range'] ?? 'none',
      });
      armIdle();
      final res = await abortable(
        _params.global.io.fetch(
          _params.url,
          FetchInit(method: 'GET', headers: headers, signal: controller),
        ),
        controller,
        onLate: releaseBody,
      );
      clearIdle();
      if (!res.ok) {
        releaseBody(res);
        throw HttpStatusError.from(res);
      }
      // A 200 on a ranged request means the server (or an If-Range mismatch)
      // ignored the range — consuming it would write the whole file at this
      // chunk's offset. The only safe 200 is an open-ended request from 0,
      // where the full body is byte-identical to what we asked for.
      if (rangeSent && res.status != 206 && !(openEnded && rangeStart == 0)) {
        releaseBody(res);
        throw RangeNotHonoredError();
      }
      final sentFrom = _contentRangeStart(res);
      if (rangeSent &&
          res.status == 206 &&
          sentFrom != null &&
          sentFrom != rangeStart) {
        releaseBody(res);
        throw RangeNotHonoredError();
      }
      final encoding = _contentEncoding(res);
      if (encoding != null && !openEnded) {
        releaseBody(res);
        throw ContentEncodedError(res.status, encoding);
      }
      await _consumeBody(res, controller, armIdle, clearIdle);
    } finally {
      clearIdle();
    }
  }

  /// Reads the body to its end and verifies that nothing is missing.
  Future<void> _consumeBody(
    FetchResponse res,
    CancelToken signal,
    void Function() armIdle,
    void Function() clearIdle,
  ) async {
    final startedAt = _downloadedBytes;
    await _streamBody(res, signal, armIdle, clearIdle);
    if (_status != ChunkStatus.downloading) return;

    if (_length != unknownSizeLength) {
      if (_downloadedBytes < _length) {
        throw IncompleteBodyError(_downloadedBytes, _length);
      }
      return;
    }
    // Open-ended: the response itself is the only source for the expected size.
    final received = _downloadedBytes - startedAt;
    final declared =
        int.tryParse(res.headers.get('content-length')?.trim() ?? '');
    if (_contentEncoding(res) == null &&
        declared != null &&
        received < declared) {
      throw IncompleteBodyError(received, declared);
    }
    // An empty body writes nothing, but the file must still exist.
    if (_downloadedBytes == 0) {
      await _params.global.io.writeFile(_params.targetFilePath, Uint8List(0));
    }
    // The size is known now; record it so a resume sees a finished chunk.
    _length = _downloadedBytes;
  }

  Future<void> _streamBody(
    FetchResponse res,
    CancelToken signal,
    void Function() armIdle,
    void Function() clearIdle,
  ) async {
    final body = res.body;
    if (body == null) {
      // No stream — read whole body. Acceptable fallback for tiny chunks.
      armIdle();
      final all = await abortable(res.bytes(), signal);
      clearIdle();
      final buf = _clampToRemaining(_asUint8(all));
      if (buf.isNotEmpty) await _writeBytes(buf);
      return;
    }
    final iterator = StreamIterator<List<int>>(body);
    try {
      while (true) {
        armIdle();
        final has = await abortable(iterator.moveNext(), signal);
        clearIdle();
        if (!has) break;
        final value = iterator.current;
        if (value.isEmpty) continue;
        // Never write past our end: a split may have shrunk `_length` while
        // this stream was in flight, and a misbehaving server may send more
        // than the requested range.
        final slice = _clampToRemaining(_asUint8(value));
        if (slice.isNotEmpty) {
          final throttle = _params.throttle;
          if (throttle != null) await throttle(slice.length, signal);
          await _writeBytes(slice);
        }
        // Stop once our (possibly shrunk) range is fully written, or when
        // status flipped during an await (pause / reassign).
        if (_downloadedBytes >= _length || _status != ChunkStatus.downloading) {
          return;
        }
      }
    } finally {
      // No-op at EOF; otherwise frees the connection without waiting for it.
      unawaited(Future<void>.sync(() => iterator.cancel()).catchError((_) {}));
    }
  }

  /// Slice [buf] so the write cannot exceed this chunk's current length.
  Uint8List _clampToRemaining(Uint8List buf) {
    final remaining = _length - _downloadedBytes;
    if (remaining <= 0) return Uint8List(0);
    return buf.length > remaining
        ? Uint8List.sublistView(buf, 0, remaining)
        : buf;
  }

  Future<void> _writeBytes(Uint8List buf) async {
    final writeOffset = offset + _downloadedBytes;
    await _params.global.io
        .writeChunk(_params.targetFilePath, writeOffset, buf);
    _downloadedBytes += buf.length;
    _tracker.record(buf.length);
    _updateQuality();
    _params.emitter.emit(_chunkProgressEvent());
    _params.emitter.emit(_chunkQualityEvent());
  }

  void _updateQuality() {
    if (!_tracker.hasWarmedUp(qualityWarmupMs)) {
      _quality = ChunkQuality.good;
      return;
    }
    final median = _params.medianSpeedRef();
    final mine = _tracker.windowedSpeed;
    if (median <= 0 || mine <= 0) {
      _quality = ChunkQuality.good;
      return;
    }
    final ratio = mine / median;
    if (ratio < qualityStalledRatio) {
      _quality = ChunkQuality.stalled;
    } else if (ratio < qualityPoorRatio) {
      _quality = ChunkQuality.poor;
    } else {
      _quality = ChunkQuality.good;
    }
  }

  ChunkProgressEvent _chunkProgressEvent() => ChunkProgressEvent(
        downloadId,
        chunkId: id,
        offset: offset,
        length: _length,
        downloadedBytes: _downloadedBytes,
        instantSpeed: _tracker.instantSpeed,
        windowedSpeed: _tracker.windowedSpeed,
        quality: _quality,
      );

  ChunkQualityEvent _chunkQualityEvent() => ChunkQualityEvent(
        downloadId,
        chunkId: id,
        offset: offset,
        length: _length,
        downloadedBytes: _downloadedBytes,
        instantSpeed: _tracker.instantSpeed,
        windowedSpeed: _tracker.windowedSpeed,
        quality: _quality,
      );

  void _setStatus(ChunkStatus next) {
    if (_status == next) return;
    _status = next;
    _params.emitter
        .emit(ChunkLifecycleEvent(downloadId, chunkId: id, status: next));
  }
}

/// Validator for `If-Range`. Weak ETags are not allowed there (RFC 9110
/// §13.1.5) — a server would answer every ranged request with the full body.
String? rangeValidator(String? etag, String? lastModified) =>
    etag != null && !etag.startsWith('W/') ? etag : lastModified;

/// First byte position a 206 claims to contain, when it says so.
int? _contentRangeStart(FetchResponse res) {
  final match = RegExp(r'^\s*bytes\s+(\d+)-', caseSensitive: false)
      .firstMatch(res.headers.get('content-range') ?? '');
  return match == null ? null : int.tryParse(match.group(1)!);
}

String? _contentEncoding(FetchResponse res) {
  final encoding =
      res.headers.get('content-encoding')?.trim().toLowerCase() ?? '';
  return encoding.isEmpty || encoding == 'identity' ? null : encoding;
}

String? _failureCodeOf(Object err) {
  if (err is RangeNotHonoredError) return failureRangeNotHonored;
  if (err is ContentEncodedError) return failureContentEncoded;
  if (err is HttpStatusError && _linkRejectedStatus.contains(err.status)) {
    return failureLinkRejected;
  }
  return null;
}

Uint8List _asUint8(List<int> data) =>
    data is Uint8List ? data : Uint8List.fromList(data);

String _toMessage(Object err) {
  if (err is HttpStatusError) return err.message;
  if (err is AbortError) return err.message;
  if (err is TransientAbort) return err.message;
  return err.toString();
}
