import type {
  HlsByteRange,
  HlsInitSection,
  HlsMasterPlaylist,
  HlsMediaPlaylist,
  HlsSegment,
  HlsStream,
} from './types.js';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function resolveUrl(base: string, ref: string): string {
  if (/^https?:\/\//i.test(ref)) return ref;
  return new URL(ref, base).href;
}

function attrMap(attrLine: string): Map<string, string> {
  const map = new Map<string, string>();
  // Matches KEY=VALUE or KEY="VALUE WITH SPACES"
  const re = /([A-Z0-9_-]+)=("(?:[^"\\]|\\.)*"|[^,]+)/g;
  for (const [, key = '', value = ''] of attrLine.matchAll(re)) {
    map.set(key, value.replaceAll(/^"|"$/g, ''));
  }
  return map;
}

/** Parses `<length>[@<offset>]`; without an offset the range starts at `next`. */
function parseByteRange(value: string, next: number): HlsByteRange {
  const [length = '', offset] = value.split('@');
  return {
    length: Number.parseInt(length, 10),
    offset: offset === undefined ? next : Number.parseInt(offset, 10),
  };
}

function isMasterPlaylist(text: string): boolean {
  return text.includes('#EXT-X-STREAM-INF');
}

// ---------------------------------------------------------------------------
// Master playlist parser
// ---------------------------------------------------------------------------

export function parseMasterPlaylist(text: string, baseUrl: string): HlsMasterPlaylist {
  const lines = text.split(/\r?\n/);
  const streams: HlsStream[] = [];
  let pending: Map<string, string> | null = null;

  for (const raw of lines) {
    const line = raw.trim();
    if (!line || line === '#EXTM3U') continue;

    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      pending = attrMap(line.slice('#EXT-X-STREAM-INF:'.length));
      continue;
    }

    if (pending !== null && !line.startsWith('#')) {
      streams.push({
        bandwidth: parseInt(pending.get('BANDWIDTH') ?? '0', 10),
        resolution: pending.get('RESOLUTION') ?? null,
        codecs: pending.get('CODECS') ?? null,
        uri: resolveUrl(baseUrl, line),
      });
      pending = null;
    }
  }

  streams.sort((a, b) => b.bandwidth - a.bandwidth);
  return { streams };
}

// ---------------------------------------------------------------------------
// Media playlist parser
// ---------------------------------------------------------------------------

export function parseMediaPlaylist(text: string, baseUrl: string): HlsMediaPlaylist {
  const lines = text.split(/\r?\n/);
  const segments: HlsSegment[] = [];
  let targetDuration = 0;
  let totalDurationSec = 0;
  let isLive = true;
  // Null until an #EXTINF was seen; 0 is a valid duration.
  let pendingDuration: number | null = null;
  let pendingByteRange: HlsByteRange | null = null;
  let byteRangeOffset = 0;
  let map: HlsInitSection | null = null;
  let encryption: string | null = null;

  for (const raw of lines) {
    const line = raw.trim();
    if (!line) continue;

    if (line === '#EXTM3U') continue;

    if (line.startsWith('#EXT-X-TARGETDURATION:')) {
      targetDuration = parseInt(line.slice('#EXT-X-TARGETDURATION:'.length), 10);
      continue;
    }

    if (line === '#EXT-X-ENDLIST') {
      isLive = false;
      continue;
    }

    if (line.startsWith('#EXTINF:')) {
      // #EXTINF:<duration>[,<title>]
      const val = line.slice('#EXTINF:'.length).split(',')[0] ?? '0';
      const duration = Number.parseFloat(val);
      pendingDuration = Number.isFinite(duration) ? duration : 0;
      continue;
    }

    if (line.startsWith('#EXT-X-BYTERANGE:')) {
      // #EXT-X-BYTERANGE:<length>[@<offset>]
      pendingByteRange = parseByteRange(line.slice('#EXT-X-BYTERANGE:'.length), byteRangeOffset);
      byteRangeOffset = pendingByteRange.offset + pendingByteRange.length;
      continue;
    }

    if (line.startsWith('#EXT-X-MAP:')) {
      const attrs = attrMap(line.slice('#EXT-X-MAP:'.length));
      const uri = attrs.get('URI');
      const range = attrs.get('BYTERANGE');
      map =
        uri === undefined
          ? null
          : {
              uri: resolveUrl(baseUrl, uri),
              byteRange: range === undefined ? null : parseByteRange(range, 0),
            };
      continue;
    }

    if (line.startsWith('#EXT-X-KEY:')) {
      const method = attrMap(line.slice('#EXT-X-KEY:'.length)).get('METHOD') ?? 'NONE';
      if (method !== 'NONE') encryption ??= method;
      continue;
    }

    if (line.startsWith('#')) continue; // unknown tag

    // URI line
    if (pendingDuration !== null) {
      segments.push({
        uri: resolveUrl(baseUrl, line),
        durationSec: pendingDuration,
        byteRange: pendingByteRange,
        map,
      });
      totalDurationSec += pendingDuration;
      pendingDuration = null;
      pendingByteRange = null;
    }
  }

  return { segments, totalDurationSec, targetDuration, isLive, encryption };
}

// ---------------------------------------------------------------------------
// Auto-detect and parse
// ---------------------------------------------------------------------------

export function parsePlaylist(
  text: string,
  baseUrl: string,
): { type: 'master'; playlist: HlsMasterPlaylist } | { type: 'media'; playlist: HlsMediaPlaylist } {
  if (isMasterPlaylist(text)) {
    return { type: 'master', playlist: parseMasterPlaylist(text, baseUrl) };
  }
  return { type: 'media', playlist: parseMediaPlaylist(text, baseUrl) };
}

export function selectBestStream(master: HlsMasterPlaylist): HlsStream | null {
  return master.streams[0] ?? null;
}
