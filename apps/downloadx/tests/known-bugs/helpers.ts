import { DownloadX } from '../../src/index.js';
import type { Download } from '../../src/index.js';
import type { FetchInit, FetchResponse } from '../../src/types.js';
import { makeHarness, type HarnessOverrides, type TestHarness } from '../helpers/config.js';

export const URL_A = 'https://x.test/f.bin';
export const PLAYLIST = 'https://x.test/v.m3u8';

export const sleep = (ms: number): Promise<void> => new Promise((r) => setTimeout(r, ms));

export async function waitFor(cond: () => boolean, what: string, timeoutMs = 2_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!cond()) {
    if (Date.now() > deadline) throw new Error(`setup: timed out waiting for ${what}`);
    await sleep(1);
  }
}

/** 'done' when `p` settles within `ms`, otherwise 'timeout'. */
export function settlesWithin(p: Promise<unknown>, ms: number): Promise<'done' | 'timeout'> {
  return Promise.race([
    p.then(() => 'done' as const, () => 'done' as const),
    sleep(ms).then(() => 'timeout' as const),
  ]);
}

export function setup(overrides: HarnessOverrides = {}): TestHarness & { manager: DownloadX } {
  const h = makeHarness(overrides);
  return { ...h, manager: new DownloadX(h.config) };
}

type Proceed = (init?: FetchInit) => Promise<FetchResponse>;

/** Wraps the injected fetch; `proceed` performs the original mock request. */
export function interceptFetch(
  h: TestHarness,
  fn: (url: string, init: FetchInit | undefined, proceed: Proceed) => Promise<FetchResponse>,
): void {
  const original = h.io.fetch;
  h.io.fetch = (input, init) =>
    fn(String(input), init, (override) => original(input, override ?? init));
}

/** Slows disk writes down so a test can pause in the middle of a transfer. */
export function slowWrites(h: TestHarness, ms: number): void {
  const original = h.io.writeChunk;
  h.io.writeChunk = async (path, offset, buf) => {
    await sleep(ms);
    await original(path, offset, buf);
  };
}

export function routePlaylist(h: TestHarness, url: string, lines: string[]): void {
  h.fetch.route(url, {
    body: new TextEncoder().encode(['#EXTM3U', ...lines, ''].join('\n')),
    contentType: 'application/vnd.apple.mpegurl',
    acceptsRanges: false,
  });
}

/** Starts, waits until at least `bytes` are written, then pauses. */
export async function pauseAfter(d: Download, bytes: number): Promise<void> {
  const run = d.start();
  await waitFor(() => d.downloadedBytes >= bytes, `${bytes} bytes`);
  d.pause();
  await run;
}

export function bodyGets(h: TestHarness): number {
  return h.fetch.calls.filter((c) => c.init?.method === 'GET').length;
}

export function withHeaders(res: FetchResponse, patch: Record<string, string | null>): FetchResponse {
  return {
    ...res,
    headers: {
      get: (n) => (n.toLowerCase() in patch ? patch[n.toLowerCase()]! : res.headers.get(n)),
      has: (n) => (n.toLowerCase() in patch ? patch[n.toLowerCase()] !== null : res.headers.has(n)),
      forEach: (cb) => res.headers.forEach(cb),
    },
  };
}
