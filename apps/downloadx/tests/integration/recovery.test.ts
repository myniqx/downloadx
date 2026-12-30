import { describe, expect, it } from 'vitest';

import { makeBytes } from '../helpers/fixtures.js';
import {
  URL_A, interceptFetch, pauseAfter, setup, sleep, slowWrites, waitFor, withHeaders,
} from '../known-bugs/helpers.js';

const CDN = 'https://cdn.test/f';

describe('recovery from failed chunks', () => {
  it('refreshes an expired link in the middle of a transfer and keeps the progress', async () => {
    const h = setup({ targetChunkCount: 1 });
    const body = makeBytes(300);
    h.fetch.route(URL_A, { body, etag: '"v1"' });
    for (const n of [1, 2, 3]) h.fetch.route(`${CDN}?sig=${n}`, { body, etag: '"v1"' });
    let probes = 0;
    const starts: string[] = [];
    interceptFetch(h, async (url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'HEAD') {
        probes += 1;
        return { ...res, url: `${CDN}?sig=${probes}` };
      }
      // Each link serves 100 bytes, drops, then answers 403.
      const start = Number(/bytes=(\d+)/.exec(init?.headers?.['Range'] ?? '')?.[1]);
      if (start >= probes * 100) return { ...res, status: 403, ok: false, body: null };
      starts.push(`${url.slice(-1)}@${start}`);
      return { ...res, body: new Response(body.slice(start, probes * 100)).body };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
    expect(starts).toEqual(['1@0', '2@100', '3@200']);
  });

  it('gives up when a refreshed link is rejected as well', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(50) });
    h.fetch.route(CDN, { body: makeBytes(50), failTimes: 999, failStatus: 403 });
    interceptFetch(h, async (_url, _init, proceed) => ({ ...(await proceed()), url: CDN }));
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('error');
    expect(h.fetch.calls.filter((c) => c.url === CDN)).toHaveLength(2);
  });

  it('restarts without ranges when the server compresses anyway', async () => {
    const h = setup();
    const body = makeBytes(400);
    h.fetch.route(URL_A, { body: makeBytes(90) });
    // Size headers describe the compressed form, the body arrives decoded.
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'HEAD') return res;
      const encoded = withHeaders(res, { 'content-encoding': 'gzip', 'content-range': null });
      return { ...encoded, status: 200, body: new Response(body.slice()).body };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
    expect(d.logs.map((e) => e.code)).toContain('encoding.fallback');
  });

  it('starts over when the resource changes in the middle of a transfer', async () => {
    const h = setup({ targetChunkCount: 1, retryDelay: 1 });
    const next = makeBytes(200, 9);
    let etag = '"v1"';
    let requests = 0;
    h.fetch.route(URL_A, { body: makeBytes(200), etag });
    interceptFetch(h, async (_url, init, proceed) => {
      if (init?.method === 'HEAD') return proceed();
      requests += 1;
      if (requests === 1) {
        const res = await proceed();
        etag = '"v2"';
        h.fetch.updateRoute(URL_A, { body: next, etag });
        return { ...res, body: new Response(makeBytes(200).slice(0, 80)).body };
      }
      if (init?.headers?.['If-Range'] === etag) return proceed();
      return proceed({ ...init, headers: {} });
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(next);
  });
});

describe('manager lifecycle', () => {
  it('pause() inside the first state change stops the run', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(200) });
    const d = await h.manager.addUrl(URL_A);
    const dispose = d.emitter.on('stateChange', () => d.pause());
    await d.start();
    expect(d.state).toBe('paused');

    dispose();
    await d.start();
    expect(d.state).toBe('completed');
  });

  it('pause() withdraws a start() that is still waiting for the old run', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(200), streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    const d = await h.manager.addUrl(URL_A);
    const run = d.start();
    await waitFor(() => d.downloadedBytes >= 50, '50 bytes');
    d.pause();
    const again = d.start();
    d.pause();
    await Promise.all([run, again]);
    await sleep(50);
    expect(d.state).toBe('paused');
  });

  it('an url can be added again while its old entry is being cleared', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(200), streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    const old = await h.manager.addUrl(URL_A);
    await pauseAfter(old, 50);
    const cleared = h.manager.clear(old.id);
    const fresh = await h.manager.addUrl(URL_A);
    await cleared;
    expect(fresh).not.toBe(old);
    await fresh.start();
    expect(fresh.state).toBe('completed');
    expect(h.manager.list()).toEqual([fresh]);
  });

  it('retry and chunking setters are live, and override drops per-download values', async () => {
    const h = setup();
    const m = h.manager;
    const own = await m.addUrl(URL_A, { maxRetries: 9, chunkMode: 'single' });
    const follower = await m.addUrl('https://example.com/other.bin');
    m.setChunkMode('single');
    m.setMaxRetries(2);
    m.setRetryDelay(5);
    m.setRetryBackoff(3);
    m.setRequestTimeout(1234);
    expect(m.getConfig()).toMatchObject({
      chunkMode: 'single', maxRetries: 2, retryDelay: 5, retryBackoff: 3, requestTimeout: 1234,
    });
    expect([follower.maxRetries, follower.retryDelay, follower.requestTimeout]).toEqual([2, 5, 1234]);
    expect(own.maxRetries).toBe(9);

    m.setMaxRetries(4, true);
    expect(own.maxRetries).toBe(4);
    own.setRetryDelay(77);
    expect([own.retryDelay, own.meta.retryDelay]).toEqual([77, 77]);
    own.setRetryDelay(null);
    expect(own.retryDelay).toBe(5);
    own.setChunkMode(null);
    m.setChunkMode(null);
    expect(own.chunkMode).toBe('auto');
  });

  it('setters write into the config copy and are visible in getConfig()', () => {
    const h = setup({ headers: { A: '1' } });
    const m = h.manager;
    m.setHeaders({ B: '2', A: null });
    m.setSpeedLimit(10);
    m.setTargetChunkCount(7);
    m.setMinChunkSize(99);
    m.setJournal(true);
    m.setMaxParallel(5);
    m.setTargetPath('/other');
    expect(m.getConfig()).toMatchObject({
      headers: { B: '2' }, speedLimit: 10, targetChunkCount: 7, minChunkSize: 99,
      journal: true, maxParallel: 5, targetPath: '/other', chunkMode: 'auto',
    });
    expect(h.config.headers).toEqual({ A: '1' });
    m.setHeaders(null);
    expect(m.headers).toEqual({});
    expect(() => m.setMaxParallel(0)).toThrow();
  });
});
