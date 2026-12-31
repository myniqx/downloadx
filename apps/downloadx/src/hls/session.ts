import { dirname, splitExtension } from '../files.js';
import { abortable, headersFor, releaseBody, withTimeout } from '../request.js';
import { HttpStatusError, withRetry } from '../retry.js';
import type { DlxContext, DownloadConfig } from '../types.js';
import { parsePlaylist } from './parser.js';
import type { HlsByteRange, HlsMediaPlaylist, HlsStream } from './types.js';

/** Resolved media playlist — segments ready to be planned as chunks. */
export interface HlsMediaResolution {
  type: 'media';
  playlist: HlsMediaPlaylist;
}

/** Returned when a master playlist has multiple streams — caller should present
 *  the list to the user; no segments are downloaded in this case. */
export interface HlsMultiStreamResult {
  type: 'multi-stream';
  streams: HlsStream[];
}

export type HlsResolution = HlsMediaResolution | HlsMultiStreamResult;

export interface HlsRequestOptions {
  signal?: AbortSignal;
}

/** One file to download for the final output: a segment or an init section. */
export interface HlsPart {
  uri: string;
  byteRange: HlsByteRange | null;
  durationSec: number;
}

/** Lists the parts in output order, inserting each new #EXT-X-MAP section. */
export function planParts(playlist: HlsMediaPlaylist): HlsPart[] {
  const parts: HlsPart[] = [];
  let currentMap: string | null = null;
  for (const segment of playlist.segments) {
    const map = segment.map ?? null;
    const mapKey = map === null ? null : JSON.stringify(map);
    if (map !== null && mapKey !== currentMap) {
      parts.push({ uri: map.uri, byteRange: map.byteRange, durationSec: 0 });
    }
    currentMap = mapKey;
    parts.push({
      uri: segment.uri,
      byteRange: segment.byteRange,
      durationSec: segment.durationSec,
    });
  }
  return parts;
}

const SEGMENT_FILE = /^seg-\d+\.ts$/;

/**
 * HLS playlist resolver + segment concatenator. Downloading is no longer the
 * session's job — each segment is downloaded as an `isSegment` Chunk by the
 * owning Download. The session only:
 *   - resolves a playlist URL into a media playlist or a multi-stream list,
 *   - registers child downloads for multi-stream master playlists,
 *   - concatenates downloaded segment files into the final output,
 *   - cleans up segment files.
 */
export class HlsSession {
  constructor(
    private readonly id: string,
    private readonly context: DlxContext,
    /** Request settings; a Download passes its own overrides. */
    private readonly config: DownloadConfig = context,
  ) {}

  // ---- playlist resolution -------------------------------------------------

  /** Fetch and parse the playlist at `url`.
   *  - media playlist → { type: 'media', playlist }
   *  - master with >1 stream → { type: 'multi-stream', streams }
   *  - master with 1 stream → resolves that stream's media playlist
   *  Throws on live (no #EXT-X-ENDLIST) and on encrypted streams. */
  async resolve(url: string, options: HlsRequestOptions = {}): Promise<HlsResolution> {
    const master = await this.fetchPlaylist(url, url, options);
    const result = parsePlaylist(master.text, master.url);

    if (result.type === 'media') {
      return { type: 'media', playlist: assertSupported(result.playlist) };
    }

    const streams = result.playlist.streams;
    if (streams.length === 0) throw new Error('HLS master playlist has no streams');

    if (streams.length > 1) {
      return { type: 'multi-stream', streams };
    }

    // Single stream — resolve directly.
    const media = await this.fetchPlaylist(streams[0]!.uri, url, options);
    const mediaResult = parsePlaylist(media.text, media.url);
    if (mediaResult.type !== 'media') {
      throw new Error('Expected media playlist, got another master playlist');
    }
    return { type: 'media', playlist: assertSupported(mediaResult.playlist) };
  }

  /** Register each stream of a multi-stream master as a separate idle download. */
  async registerStreams(
    streams: HlsStream[],
    baseFilename: string,
    outputPath: string,
    source?: { url: string; headers: Record<string, string> },
  ): Promise<void> {
    const { stem, ext } = splitExtension(baseFilename);
    const dir = dirname(outputPath);

    for (let i = 0; i < streams.length; i++) {
      const stream = streams[i]!;
      const qualifier =
        // Comes from the server and ends up in a filename, so check its shape.
        (/^\d+x\d+$/.test(stream.resolution ?? '') ? stream.resolution : null) ??
        (stream.bandwidth ? `${Math.round(stream.bandwidth / 1000)}kbps` : null) ??
        `stream-${i + 1}`;
      const filename = `${stem} ${qualifier}${ext === '' ? '.ts' : ext}`;
      await this.context.addUrl(stream.uri, {
        filename,
        targetPath: dir,
        autoStart: false,
        ...(source === undefined
          ? {}
          : { headers: headersFor(stream.uri, source.url, source.headers) }),
      });
    }
  }

  /** Directory where this download's segment files live. */
  segDir(): string {
    return this.context.io.joinPath(this.context.cachePath, `${this.id}-hls`);
  }

  /** Local file path for segment `index`. */
  segPath(index: number): string {
    return this.context.io.joinPath(this.segDir(), `seg-${String(index).padStart(6, '0')}.ts`);
  }

  // ---- concat --------------------------------------------------------------

  /** Concatenate ordered segment files into `output`. Uses io.concatSegments
   *  (e.g. ffmpeg) when available, otherwise a binary append fallback. */
  async concat(segments: string[], output: string): Promise<void> {
    const io = this.context.io;
    if (io.concatSegments) {
      await io.concatSegments(segments, output);
      return;
    }
    // Binary concat fallback: one segment in memory at a time.
    await io.writeFile(output, new Uint8Array(0));
    let offset = 0;
    for (const segment of segments) {
      const bytes = await io.readFile(segment);
      if (bytes.byteLength > 0) await io.writeChunk(output, offset, bytes);
      offset += bytes.byteLength;
    }
  }

  // ---- helpers -------------------------------------------------------------

  /** Returns the playlist with its post-redirect URL, the base for its URIs. */
  private fetchPlaylist(
    url: string,
    origin: string,
    options: HlsRequestOptions,
  ): Promise<{ text: string; url: string }> {
    const { io, requestTimeout, maxRetries, retryDelay, retryBackoff } = this.config;
    const headers = {
      Accept: 'application/vnd.apple.mpegurl, application/x-mpegurl, */*',
      ...headersFor(url, origin, this.config.headers),
    };
    const attempt = (): Promise<{ text: string; url: string }> =>
      withTimeout(
        async (signal, touch) => {
          const res = await abortable(io.fetch(url, { headers, signal }), signal, releaseBody);
          if (!res.ok) {
            releaseBody(res);
            throw HttpStatusError.from(res, `Failed to fetch playlist: HTTP ${res.status} ${url}`);
          }
          touch();
          const finalUrl = res.url !== undefined && res.url.length > 0 ? res.url : url;
          return { text: await res.text(), url: finalUrl };
        },
        { signal: options.signal, timeoutMs: requestTimeout },
      );
    return withRetry(attempt, {
      maxRetries,
      retryDelay,
      retryBackoff,
      ...(options.signal === undefined ? {} : { signal: options.signal }),
    });
  }

  /** Best-effort removal of all segment files; gaps in the numbering are fine. */
  async cleanup(segDir: string): Promise<void> {
    const io = this.context.io;
    const names = await io.listDir(segDir).catch((): string[] => []);
    for (const name of names) {
      if (SEGMENT_FILE.test(name)) {
        await io.unlink(io.joinPath(segDir, name)).catch(() => undefined);
      }
    }
  }
}

function assertSupported(playlist: HlsMediaPlaylist): HlsMediaPlaylist {
  if (playlist.isLive) throw new Error('Live HLS streams are not supported');
  // Saving ciphertext as a finished video would be worse than failing.
  const encryption = playlist.encryption ?? null;
  if (encryption !== null) {
    throw new Error(`Encrypted HLS streams are not supported (${encryption})`);
  }
  return playlist;
}
