import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:downloadx/downloadx.dart';

import '../helpers/harness.dart';
import '../helpers/mock_io.dart';

const urlA = 'https://x.test/f.bin';
const playlistUrl = 'https://x.test/v.m3u8';

Future<void> sleep(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> waitFor(bool Function() cond, String what,
    {int timeoutMs = 2000}) async {
  final watch = Stopwatch()..start();
  while (!cond()) {
    if (watch.elapsedMilliseconds > timeoutMs) {
      throw StateError('setup: timed out waiting for $what');
    }
    await sleep(1);
  }
}

/// True when [f] settles (with a value or an error) within [ms].
Future<bool> settlesWithin(Future<void> f, int ms) => Future.any([
      f.then((_) => true, onError: (_) => true),
      sleep(ms).then((_) => false),
    ]);

/// [MockIo] with hooks for slow disks, failing renames and Windows paths.
class TestIo extends MockIo {
  TestIo({this.writeDelayMs = 0, this.windowsPaths = false, this.onRename});

  final int writeDelayMs;
  final bool windowsPaths;
  final void Function(String from, String to)? onRename;

  @override
  Future<void> writeChunk(String path, int offset, List<int> buffer) async {
    if (writeDelayMs > 0) await sleep(writeDelayMs);
    await super.writeChunk(path, offset, buffer);
  }

  @override
  Future<void> rename(String from, String to) async {
    onRename?.call(from, to);
    await super.rename(from, to);
  }

  @override
  String joinPath(List<String> segments) =>
      windowsPaths ? segments.join(r'\') : super.joinPath(segments);
}

/// Response with a caller-supplied stream or patched headers/url.
class CustomResponse implements FetchResponse {
  CustomResponse(this._inner,
      {int? status,
      Map<String, String?> headers = const {},
      String? url,
      Stream<List<int>>? body})
      : status = status ?? _inner.status,
        url = url ?? _inner.url,
        _body = body {
    _inner.headers.forEach((value, name) => _headers.set(name, value));
    final kept = <String, String>{};
    _headers.forEach((value, name) => kept[name] = value);
    headers.forEach((name, value) =>
        value == null ? kept.remove(name) : kept[name] = value);
    _headers = MapFetchHeaders(kept);
  }

  final FetchResponse _inner;
  final Stream<List<int>>? _body;
  MapFetchHeaders _headers = MapFetchHeaders();

  @override
  final int status;
  @override
  final String? url;
  @override
  String get statusText => _inner.statusText;
  @override
  bool get ok => status >= 200 && status < 300;
  @override
  FetchHeaders get headers => _headers;
  @override
  Stream<List<int>>? get body => _body ?? _inner.body;
  @override
  Future<List<int>> bytes() => _inner.bytes();
  @override
  Future<String> text() => _inner.text();
}

void routePlaylist(MockIo io, String url, List<String> lines,
    {int failTimes = 0}) {
  io.fetcher.route(
      url,
      MockRoute(
        body: Uint8List.fromList(
            utf8.encode(['#EXTM3U', ...lines, ''].join('\n'))),
        contentType: 'application/vnd.apple.mpegurl',
        acceptsRanges: false,
        failTimes: failTimes,
      ));
}

/// Adds latency to every request.
void delayFetch(MockIo io, int ms) {
  io.fetchHook = (url, init, proceed) async {
    await sleep(ms);
    return proceed();
  };
}

/// Starts, waits until at least [bytes] are written, then pauses.
Future<void> pauseAfter(Download d, int bytes) async {
  final run = d.start();
  await waitFor(() => d.downloadedBytes >= bytes, '$bytes bytes');
  d.pause();
  await run;
}

/// First byte asked for by a request's `Range` header; 0 without one.
int rangeStart(FetchInit? init) => int.parse(
    RegExp(r'bytes=(\d+)').firstMatch(init?.headers?['Range'] ?? '')?.group(1) ??
        '0');

int bodyGets(MockIo io) =>
    io.fetcher.requests.where((r) => r.method == 'GET').length;

/// Loads the same cache directory the way a freshly started process would.
Future<DownloadX> restart(MockIo io) async =>
    (await Harness.create(io: io, targetChunkCount: 1)).manager;
