import '../config.dart';
import '../files.dart';
import '../io.dart';
import '../request.dart';
import '../retry.dart';
import '../types.dart';
import 'parser.dart';
import 'types.dart';

/// Resolved media playlist — segments ready to be planned as chunks.
class HlsMediaResolution {
  /// The parsed media playlist.
  final HlsMediaPlaylist playlist;

  /// Creates an [HlsMediaResolution].
  HlsMediaResolution(this.playlist);
}

/// Returned when a master playlist has multiple streams — the caller should
/// register each as a child download; no segments are downloaded in this case.
class HlsMultiStreamResult {
  /// The available variant streams.
  final List<HlsStream> streams;

  /// Creates an [HlsMultiStreamResult].
  HlsMultiStreamResult({required this.streams});
}

/// One file to download for the final output: a segment or an init section.
class HlsPart {
  /// Absolute URI of the part.
  final String uri;

  /// Byte range within [uri], or null for the full resource.
  final HlsByteRange? byteRange;

  /// Playback duration in seconds; 0 for init sections.
  final double durationSec;

  /// Creates an [HlsPart].
  const HlsPart(
      {required this.uri, required this.byteRange, required this.durationSec});
}

/// Lists the parts in output order, inserting each new `#EXT-X-MAP` section.
List<HlsPart> planParts(HlsMediaPlaylist playlist) {
  final parts = <HlsPart>[];
  (String, int?, int?)? currentMap;
  for (final segment in playlist.segments) {
    final map = segment.map;
    final mapKey = map == null
        ? null
        : (map.uri, map.byteRange?.offset, map.byteRange?.length);
    if (map != null && mapKey != currentMap) {
      parts.add(
          HlsPart(uri: map.uri, byteRange: map.byteRange, durationSec: 0));
    }
    currentMap = mapKey;
    parts.add(HlsPart(
      uri: segment.uri,
      byteRange: segment.byteRange,
      durationSec: segment.durationSec,
    ));
  }
  return parts;
}

final _segmentFile = RegExp(r'^seg-\d+\.ts$');

/// HLS playlist resolver + segment concatenator. Downloading is no longer the
/// session's job — each segment is downloaded as an `isSegment` Chunk by the
/// owning Download. The session only resolves playlists, registers child
/// downloads for multi-stream masters, concatenates segment files, and cleans
/// them up.
class HlsSession {
  /// Download identifier (used for temp segment directory naming).
  final String id;

  /// Manager context providing I/O, config, and the ability to register streams.
  final DlxContext context;

  /// Request settings; a Download passes its own overrides.
  final DownloadConfig config;

  /// Creates an [HlsSession]. [config] defaults to [context].
  HlsSession({required this.id, required this.context, DownloadConfig? config})
      : config = config ?? context;

  // ---- playlist resolution -------------------------------------------------

  /// Fetch and parse the playlist at [url].
  /// - media playlist → [HlsMediaResolution]
  /// - master with >1 stream → [HlsMultiStreamResult]
  /// - master with 1 stream → resolves that stream's media playlist
  /// Throws on live (no #EXT-X-ENDLIST) and on encrypted streams.
  Future<Object> resolve(String url, {CancelToken? signal}) async {
    final master = await _fetchPlaylist(url, url, signal);
    final result = parsePlaylist(master.text, master.url);

    if (result is HlsMediaResult) {
      return HlsMediaResolution(_assertSupported(result.playlist));
    }

    final streams = (result as HlsMasterResult).playlist.streams;
    if (streams.isEmpty) throw Exception('HLS master playlist has no streams');

    if (streams.length > 1) return HlsMultiStreamResult(streams: streams);

    // Single stream — resolve directly.
    final media = await _fetchPlaylist(streams[0].uri, url, signal);
    final mediaResult = parsePlaylist(media.text, media.url);
    if (mediaResult is! HlsMediaResult) {
      throw Exception('Expected media playlist, got another master playlist');
    }
    return HlsMediaResolution(_assertSupported(mediaResult.playlist));
  }

  /// Register each stream of a multi-stream master as a separate idle download.
  /// [headers] were configured for [sourceUrl] and are passed on to the
  /// children; credentials only when they stay on the same host.
  Future<void> registerStreams(
    List<HlsStream> streams,
    String baseFilename,
    String outputPath, {
    String? sourceUrl,
    Map<String, String>? headers,
  }) async {
    final (:stem, :ext) = splitExtension(baseFilename);
    final dir = dirname(outputPath);

    for (var i = 0; i < streams.length; i++) {
      final stream = streams[i];
      final resolution = stream.resolution;
      final String qualifier;
      // Comes from the server and ends up in a filename, so check its shape.
      if (resolution != null && RegExp(r'^\d+x\d+$').hasMatch(resolution)) {
        qualifier = resolution;
      } else if (stream.bandwidth > 0) {
        qualifier = '${(stream.bandwidth / 1000).round()}kbps';
      } else {
        qualifier = 'stream-${i + 1}';
      }
      await context.addUrl(
        stream.uri,
        DownloadOptions(
          filename: '$stem $qualifier${ext.isEmpty ? '.ts' : ext}',
          targetPath: dir,
          autoStart: false,
          headers: headers == null || sourceUrl == null
              ? null
              : headersFor(stream.uri, sourceUrl, headers),
        ),
      );
    }
  }

  /// Directory where this download's segment files live.
  String segDir() => context.io.joinPath([context.cachePath, '$id-hls']);

  /// Local file path for segment [index].
  String segPath(int index) =>
      context.io.joinPath([segDir(), 'seg-${index.toString().padLeft(6, '0')}.ts']);

  // ---- concat --------------------------------------------------------------

  /// Concatenate ordered segment files into [output]. Uses io.concatSegments
  /// (e.g. ffmpeg) when available, otherwise a binary append fallback.
  Future<void> concat(List<String> segments, String output) async {
    final io = context.io;
    if (io.concatSegments != null) {
      await io.concatSegments!(segments, output);
      return;
    }
    // Binary concat fallback: one segment in memory at a time.
    await io.writeFile(output, const []);
    var offset = 0;
    for (final segment in segments) {
      final bytes = await io.readFile(segment);
      if (bytes.isNotEmpty) await io.writeChunk(output, offset, bytes);
      offset += bytes.length;
    }
  }

  // ---- helpers -------------------------------------------------------------

  /// Returns the playlist with its post-redirect URL, the base for its URIs.
  Future<({String text, String url})> _fetchPlaylist(
      String url, String origin, CancelToken? signal) {
    final headers = {
      'Accept': 'application/vnd.apple.mpegurl, application/x-mpegurl, */*',
      ...headersFor(url, origin, config.headers),
    };
    return withRetry(
      (_) => withTimeout(
        (token, touch) async {
          final res = await abortable(
            config.io.fetch(url, FetchInit(headers: headers, signal: token)),
            token,
            onLate: releaseBody,
          );
          if (!res.ok) {
            releaseBody(res);
            throw HttpStatusError.from(
                res, 'Failed to fetch playlist: HTTP ${res.status} $url');
          }
          touch();
          final finalUrl = res.url;
          return (
            text: await res.text(),
            url: finalUrl == null || finalUrl.isEmpty ? url : finalUrl,
          );
        },
        signal: signal,
        timeoutMs: config.requestTimeout,
      ),
      RetryOptions(
        maxRetries: config.maxRetries,
        retryDelay: config.retryDelay,
        retryBackoff: config.retryBackoff,
        signal: signal,
      ),
    );
  }

  /// Best-effort removal of all segment files in [segDir]; gaps in the
  /// numbering are fine.
  Future<void> cleanup(String segDir) async {
    final io = context.io;
    List<String> names;
    try {
      names = await io.listDir(segDir);
    } catch (_) {
      return;
    }
    for (final name in names) {
      if (_segmentFile.hasMatch(name)) {
        await safeUnlink(io, io.joinPath([segDir, name]));
      }
    }
  }
}

HlsMediaPlaylist _assertSupported(HlsMediaPlaylist playlist) {
  if (playlist.isLive) throw Exception('Live HLS streams are not supported');
  // Saving ciphertext as a finished video would be worse than failing.
  final encryption = playlist.encryption;
  if (encryption != null) {
    throw Exception('Encrypted HLS streams are not supported ($encryption)');
  }
  return playlist;
}
