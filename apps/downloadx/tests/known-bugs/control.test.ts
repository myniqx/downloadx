import { describe, expect, it } from 'vitest';

import { Chunk } from '../../src/chunk.js';
import { Throttle, TypedEventEmitter } from '../../src/index.js';
import type { DownloadEventMap } from '../../src/types.js';
import { makeBytes } from '../helpers/fixtures.js';
import {
  URL_A, bodyGets, interceptFetch, settlesWithin, setup, sleep, waitFor, withHeaders,
} from './helpers.js';

// Known bugs — see README.md in this directory. IDs match the Dart suite.
describe('known bugs — lifecycle and network control', () => {
  it('CTL-01 throttle serves a request larger than its capacity', async () => {
    expect(await settlesWithin(new Throttle(1_000).consume(1_500), 2_500)).toBe('done');
  });

  it('CTL-02 start() after an error retries the failed chunks', async () => {
    const h = setup({ maxRetries: 0, targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(100), failTimes: 1 });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('error');
    await d.start();
    expect(d.state).toBe('completed');
  });

  it('CTL-03 pause() during probing prevents the body download', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(400), delayMs: 30 });
    const d = await h.manager.addUrl(URL_A);
    const run = d.start();
    await sleep(5);
    expect(d.state).toBe('probing');
    d.pause();
    await run;
    expect(d.state).toBe('paused');
    expect(bodyGets(h)).toBe(0);
  });

  it('CTL-04 cancel() interrupts a hanging probe', async () => {
    const h = setup();
    h.io.fetch = () => new Promise(() => undefined);
    const d = await h.manager.addUrl(URL_A);
    const run = d.start();
    await sleep(5);
    d.cancel();
    expect(await settlesWithin(run, 500)).toBe('done');
    expect(d.state).toBe('cancelled');
  });

  it('CTL-05 requestTimeout applies to the probe', async () => {
    const h = setup({ requestTimeout: 50, maxRetries: 0 });
    h.io.fetch = () => new Promise(() => undefined);
    const d = await h.manager.addUrl(URL_A);
    expect(await settlesWithin(d.start(), 1_000)).toBe('done');
    expect(d.state).toBe('error');
  });

  it('CTL-06 pause() during a retry backoff takes effect immediately', async () => {
    const h = setup({ retryDelay: 1_500, targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(100), failTimes: 1 });
    const d = await h.manager.addUrl(URL_A);
    const run = d.start();
    await waitFor(() => bodyGets(h) === 1, 'first failing GET');
    await sleep(20);
    d.pause();
    expect(await settlesWithin(run, 400)).toBe('done');
  });

  it('CTL-07 start() right after pause() resumes the download', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(200), delayMs: 20 });
    const d = await h.manager.addUrl(URL_A);
    void h.manager.start(d.id);
    await waitFor(() => d.state === 'downloading', 'downloading');
    h.manager.pause(d.id);
    void h.manager.start(d.id);
    await sleep(500);
    expect(d.state).toBe('completed');
  });

  it('CTL-08 maxParallel also holds when resuming probed downloads', async () => {
    const h = setup({ maxParallel: 1, targetChunkCount: 1 });
    for (const n of ['a', 'b', 'c']) {
      const url = `https://x.test/${n}`;
      h.fetch.route(url, { body: makeBytes(200), delayMs: 30 });
      const d = await h.manager.addUrl(url);
      const run = d.start();
      await waitFor(() => d.state === 'downloading', 'downloading');
      d.pause();
      await run;
    }
    let active = 0;
    let peak = 0;
    h.manager.emitter.on('stateChange', (e) => {
      if (e.current === 'downloading') active += 1;
      if (e.previous === 'downloading') active -= 1;
      peak = Math.max(peak, active);
    });
    for (const d of h.manager.list()) void h.manager.start(d.id);
    await waitFor(() => h.manager.list().every((d) => d.state === 'completed'), 'completion');
    expect(peak).toBe(1);
  });

  it('CTL-09 clear() of everything does not launch queued downloads', async () => {
    const h = setup({ maxParallel: 1 });
    for (const n of ['a', 'b']) {
      h.fetch.route(`https://x.test/${n}`, { body: makeBytes(200), delayMs: 30 });
      await h.manager.addUrl(`https://x.test/${n}`);
    }
    void h.manager.start();
    await sleep(45);
    await h.manager.clear();
    await sleep(300);
    expect(h.fetch.calls.filter((c) => c.url.endsWith('/b'))).toHaveLength(0);
    expect(h.fs.listFiles()).toEqual([]);
  });

  it('CTL-10 the retry budget resets once a chunk makes progress', async () => {
    const h = setup({ targetChunkCount: 1, maxRetries: 2 });
    const body = makeBytes(1_000);
    h.fetch.route(URL_A, { body });
    // Every connection delivers 200 bytes, then drops.
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'HEAD') return res;
      const bytes = new Uint8Array(await res.arrayBuffer());
      let sent = false;
      const stream = new ReadableStream<Uint8Array>({
        pull(c): void {
          if (!sent) {
            sent = true;
            c.enqueue(bytes.slice(0, 200));
          } else if (bytes.length <= 200) c.close();
          else c.error(new Error('ECONNRESET'));
        },
      });
      return { ...res, body: stream };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
  });

  it('CTL-11 a transient failure during the probe is retried', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(40), failTimes: 1, failHeadTimes: 1 });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
  });

  it('CTL-12 the body of a rejected response is released', async () => {
    const h = setup({ maxRetries: 0, targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(50) });
    let released = false;
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'HEAD') return res;
      init?.signal?.addEventListener('abort', () => { released = true; });
      const body = new ReadableStream<Uint8Array>({ cancel(): void { released = true; } });
      return { ...res, status: 503, ok: false, body };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('error');
    expect(released).toBe(true);
  });

  it('CTL-13 Retry-After delays the next attempt', async () => {
    const h = setup({ targetChunkCount: 1, retryDelay: 5 });
    h.fetch.route(URL_A, { body: makeBytes(50), failTimes: 1, failStatus: 429 });
    const attempts: number[] = [];
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'GET') attempts.push(Date.now());
      return res.status === 429 ? withHeaders(res, { 'retry-after': '1' }) : res;
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(attempts).toHaveLength(2);
    expect(attempts[1]! - attempts[0]!).toBeGreaterThanOrEqual(900);
  });

  it('CTL-14 an expired redirect target is refreshed by probing again', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(50) });
    h.fetch.route('https://cdn.test/f?sig=1', { body: makeBytes(50), failTimes: 999, failStatus: 403 });
    h.fetch.route('https://cdn.test/f?sig=2', { body: makeBytes(50) });
    let probes = 0;
    interceptFetch(h, async (url, init, proceed) => {
      const res = await proceed();
      if (url !== URL_A || init?.method !== 'HEAD') return res;
      probes += 1;
      return { ...res, url: `https://cdn.test/f?sig=${Math.min(probes, 2)}` };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    // Refreshing automatically or on the next explicit start() are both fine.
    if (d.state !== 'completed') await d.start();
    expect(d.state).toBe('completed');
  });

  it('CTL-15 stall restarts do not use up the retry budget', async () => {
    const h = setup();
    const body = makeBytes(300);
    // Every response delivers 100 bytes, then goes silent.
    h.io.fetch = async (_url, init) => {
      const start = Number(/bytes=(\d+)/.exec(init?.headers?.['Range'] ?? '')?.[1] ?? 0);
      const stream = new ReadableStream<Uint8Array>({
        start(c): void {
          c.enqueue(body.slice(start, start + 100));
          if (start + 100 >= body.length) c.close();
        },
      });
      const res = new Response(stream, { status: 206 });
      return res;
    };
    const chunk = new Chunk({
      id: 'c0',
      downloadId: 'd',
      url: URL_A,
      targetFilePath: '/dl/f.part',
      offset: 0,
      length: body.length,
      initialDownloadedBytes: 0,
      acceptsRanges: true,
      global: { ...h.global, maxRetries: 0 },
      emitter: new TypedEventEmitter<DownloadEventMap>(),
      medianSpeedRef: () => 0,
    });
    const run = chunk.run();
    for (const bytes of [100, 200]) {
      await waitFor(() => chunk.downloadedBytes === bytes, `${bytes} bytes`);
      chunk.restart('stalled');
    }
    expect(await settlesWithin(run, 1_000)).toBe('done');
    expect(chunk.status).toBe('completed');
    expect(h.fs.peek('/dl/f.part')).toEqual(body);
  });

  it('CTL-16 the full body sent instead of a range is released', async () => {
    const h = setup();
    const body = makeBytes(400);
    h.fetch.route(URL_A, { body });
    let ignored = 0;
    let released = 0;
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      const range = init?.headers?.['Range'];
      if (init?.method !== 'GET' || range === undefined) return res;
      ignored += 1;
      const stream = new ReadableStream<Uint8Array>({ cancel(): void { released += 1; } });
      return { ...res, status: 200, body: stream };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
    expect(ignored).toBeGreaterThan(0);
    expect(released).toBe(ignored);
  });
});
