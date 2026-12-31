import { sanitizeFilename } from './files.js';
import { releaseBody, withTimeout } from './request.js';
import { HttpStatusError } from './retry.js';
import type { FetchInit, FetchResponse, ProbeResult } from './types.js';

export interface ProbeOptions {
  fetch: (input: string | URL, init?: FetchInit) => Promise<FetchResponse>;
  url: string;
  headers?: Record<string, string>;
  signal?: AbortSignal;
  /** Gives up on a request that produced no response for this long. */
  timeoutMs?: number;
  /** Optional filename override; if given it takes precedence over inference. */
  filenameHint?: string;
}

/**
 * Probes a URL to determine size, range support, validators, and filename.
 *
 * Strategy:
 *   1. Try a HEAD request. Many CDNs respond correctly and it's cheap.
 *   2. If HEAD fails or returns 405/501 or lacks useful headers, fall back to
 *      a `Range: bytes=0-0` GET, which every range-capable server understands.
 *   3. When HEAD gives a size but no `Accept-Ranges`, the same GET decides
 *      whether ranges work — many servers support them without saying so.
 *   4. The GET body is intentionally not consumed — we only need the headers.
 */
export async function probeUrl(opts: ProbeOptions): Promise<ProbeResult> {
  const headResult = await tryHead(opts);
  if (headResult?.usable === true) {
    const result = finalize(opts, headResult);
    if (!headResult.rangesUndeclared || result.isHls || result.totalSize === 0) return result;
    const ranged = await tryRangeGet(opts).catch(() => null);
    throwIfAborted(opts);
    return { ...result, acceptsRanges: ranged?.acceptsRanges ?? false };
  }

  const rangeResult = await tryRangeGet(opts);
  return finalize(opts, rangeResult);
}

interface ProbeRaw {
  status: number;
  finalUrl: string;
  totalSize: number | null;
  acceptsRanges: boolean;
  /** The response had no `Accept-Ranges` header at all. */
  rangesUndeclared: boolean;
  etag: string | null;
  lastModified: string | null;
  contentType: string | null;
  contentDisposition: string | null;
  usable: boolean;
}

async function tryHead(opts: ProbeOptions): Promise<ProbeRaw | null> {
  try {
    const res = await request(opts, 'HEAD', {});
    releaseBody(res);
    if (!res.ok) return { ...extract(opts.url, res), usable: false };
    const raw = extract(opts.url, res);
    // HEAD is trusted only if it tells us the size; otherwise fall through to
    // a ranged GET which forces the origin to commit.
    raw.usable = raw.totalSize !== null;
    return raw;
  } catch {
    // A pause or cancel must not fall through to the GET.
    throwIfAborted(opts);
    return null;
  }
}

function throwIfAborted(opts: ProbeOptions): void {
  opts.signal?.throwIfAborted();
}

function request(
  opts: ProbeOptions,
  method: string,
  extra: Record<string, string>,
): Promise<FetchResponse> {
  // Compressed responses have a size and offsets we can't use.
  const headers = { 'Accept-Encoding': 'identity', ...opts.headers, ...extra };
  return withTimeout(
    (signal) => {
      const init: FetchInit = { method, headers, signal };
      return opts.fetch(opts.url, init);
    },
    { signal: opts.signal, timeoutMs: opts.timeoutMs, onLate: releaseBody },
  );
}

async function tryRangeGet(opts: ProbeOptions): Promise<ProbeRaw> {
  const res = await request(opts, 'GET', { Range: 'bytes=0-0' });
  // Only the headers matter; don't let the body buffer.
  releaseBody(res);
  // Probe must refuse to produce a result for failed responses. 416 is a
  // special case: the server rejected our range but the resource itself is
  // reachable, so treat it as "no range support" rather than a hard failure.
  if (!res.ok && res.status !== 206 && res.status !== 416) {
    throw HttpStatusError.from(res, `probe: HTTP ${res.status} ${res.statusText}`);
  }
  const raw = extract(opts.url, res);
  // The answer to an actual Range request beats whatever the header claims.
  raw.acceptsRanges = res.status === 206 && !isEncoded(res);
  // The body of a 416 is an error page; only `Content-Range: bytes */N` tells the size.
  if (res.status === 416) {
    raw.totalSize = parseContentRangeTotal(res.headers.get('content-range') ?? '');
  }
  raw.usable = true;
  return raw;
}

function isEncoded(res: FetchResponse): boolean {
  const encoding = res.headers.get('content-encoding');
  return encoding !== null && encoding.toLowerCase() !== 'identity';
}

function extract(url: string, res: FetchResponse): ProbeRaw {
  const encoded = isEncoded(res);
  const contentLength = parseIntHeader(res.headers.get('content-length'));
  const contentRange = res.headers.get('content-range');
  const size = contentRange === null ? contentLength : parseContentRangeTotal(contentRange);
  const acceptRanges = res.headers.get('accept-ranges');
  const acceptsRanges = acceptRanges !== null && acceptRanges.toLowerCase().includes('bytes');

  return {
    status: res.status,
    // Post-redirect URL when the fetch implementation exposes it — chunk
    // requests then skip the redirect chain entirely.
    finalUrl: typeof res.url === 'string' && res.url.length > 0 ? res.url : url,
    // `fetch` decodes the body, so an encoded response has no usable size.
    totalSize: encoded ? null : size,
    acceptsRanges: acceptsRanges && !encoded,
    rangesUndeclared: acceptRanges === null,
    etag: res.headers.get('etag'),
    lastModified: res.headers.get('last-modified'),
    contentType: res.headers.get('content-type'),
    contentDisposition: res.headers.get('content-disposition'),
    usable: false,
  };
}

function finalize(opts: ProbeOptions, raw: ProbeRaw): ProbeResult {
  const filename =
    opts.filenameHint ??
    filenameFromDisposition(raw.contentDisposition) ??
    filenameFromUrl(opts.url) ??
    `download-${Date.now()}`;

  const ct = raw.contentType?.toLowerCase() ?? '';
  const isHls =
    ct.includes('mpegurl') ||
    ct.includes('x-m3u8') ||
    (opts.url.split('?')[0] ?? '').toLowerCase().endsWith('.m3u8');

  return {
    url: opts.url,
    finalUrl: raw.finalUrl,
    totalSize: raw.totalSize,
    acceptsRanges: raw.acceptsRanges,
    etag: raw.etag,
    lastModified: raw.lastModified,
    contentType: raw.contentType,
    filename,
    isHls,
  };
}

function parseIntHeader(value: string | null): number | null {
  if (value === null) return null;
  const n = Number.parseInt(value, 10);
  return Number.isFinite(n) && n >= 0 ? n : null;
}

/** Parses the "total" segment of a `Content-Range: bytes 0-0/12345` header. */
function parseContentRangeTotal(value: string): number | null {
  const match = /\/(\d+|\*)$/.exec(value.trim());
  if (!match) return null;
  const total = match[1];
  if (total === undefined || total === '*') return null;
  const n = Number.parseInt(total, 10);
  return Number.isFinite(n) && n >= 0 ? n : null;
}

/**
 * Extracts filename from `Content-Disposition`, honouring RFC 5987 `filename*`.
 * The result is a plain name: path components sent by the server are dropped.
 */
export function filenameFromDisposition(value: string | null): string | null {
  if (value === null) return null;
  // RFC 5987: filename*=UTF-8''encoded — takes precedence.
  const star = /filename\*\s*=\s*(?:UTF-8|utf-8)''([^;]+)/i.exec(value);
  if (star?.[1]) {
    try {
      const decoded = sanitizeFilename(decodeURIComponent(star[1].trim()));
      if (decoded !== null) return decoded;
    } catch {
      /* fall through */
    }
  }
  const plain = /filename\s*=\s*("([^"]+)"|([^;]+))/i.exec(value);
  const picked = plain?.[2] ?? plain?.[3];
  return picked === undefined ? null : sanitizeFilename(picked);
}

/** Last path segment of the URL, URL-decoded. Returns null if not derivable. */
export function filenameFromUrl(url: string): string | null {
  try {
    const parsed = new URL(url);
    const segments = parsed.pathname.split('/').filter((s) => s.length > 0);
    const last = segments[segments.length - 1];
    if (last === undefined) return null;
    return sanitizeFilename(decodeURIComponent(last));
  } catch {
    return null;
  }
}
