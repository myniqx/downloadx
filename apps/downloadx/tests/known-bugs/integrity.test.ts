import http from 'node:http';
import type { AddressInfo } from 'node:net';
import zlib from 'node:zlib';
import { describe, expect, it } from 'vitest';

import { createDownloadX } from '../../src/index.js';
import { makeBytes } from '../helpers/fixtures.js';
import { URL_A, bodyGets, interceptFetch, pauseAfter, setup, sleep, slowWrites } from './helpers.js';

// Known bugs — see README.md in this directory. IDs match the Dart suite.
describe('known bugs — file integrity', () => {
  it('INT-01 a body that ends early is never reported as completed', async () => {
    const h = setup({ targetChunkCount: 1 });
    const body = makeBytes(200);
    h.fetch.route(URL_A, { body });
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      if (init?.method === 'HEAD') return res;
      // The server never gets past byte 120, no matter where a request starts.
      const start = Number(/bytes=(\d+)/.exec(init?.headers?.['Range'] ?? '')?.[1] ?? 0);
      return { ...res, body: new Response(body.slice(start, Math.max(start, 120))).body };
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(bodyGets(h)).toBeGreaterThan(0);
    expect(d.state).toBe('error');
  });

  it('INT-02 resume re-downloads everything when the part file is gone', async () => {
    const h = setup({ targetChunkCount: 1 });
    const body = makeBytes(200);
    h.fetch.route(URL_A, { body, etag: '"v1"', streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    const d = await h.manager.addUrl(URL_A);
    await pauseAfter(d, 50);
    await h.fs.unlink(d.partFilePath);

    const restored = (await createDownloadX(h.config)).get(d.id)!;
    await restored.start();
    expect(restored.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
  });

  it('INT-03 a resource that grew while paused is not cut at the old size', async () => {
    const h = setup({ targetChunkCount: 1 });
    const grown = makeBytes(300, 7);
    let etag = '"v1"';
    h.fetch.route(URL_A, { body: makeBytes(200), etag, streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    // Honour If-Range like a real server: a stale validator gets a full 200.
    interceptFetch(h, async (_url, init, proceed) => {
      const validator = init?.headers?.['If-Range'];
      if (init === undefined || validator === undefined || validator === etag) return proceed();
      const { Range: _range, ...headers } = init.headers ?? {};
      return proceed({ ...init, headers });
    });
    const d = await h.manager.addUrl(URL_A);
    await pauseAfter(d, 50);
    etag = '"v2"';
    h.fetch.updateRoute(URL_A, { body: grown, etag });
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(grown);
  });

  it('INT-04 a content-encoded response is not cut at its compressed size', async () => {
    const h = setup();
    const text = Buffer.from('hello world '.repeat(500));
    const gz = zlib.gzipSync(text);
    const server = http.createServer((req, res) => {
      const useGzip = String(req.headers['accept-encoding'] ?? '').includes('gzip');
      const payload = useGzip ? gz : text;
      res.writeHead(200, {
        'content-length': payload.length,
        ...(useGzip ? { 'content-encoding': 'gzip' } : {}),
      });
      res.end(req.method === 'HEAD' ? undefined : payload);
    });
    await new Promise<void>((r) => server.listen(0, '127.0.0.1', r));
    try {
      h.io.fetch = globalThis.fetch as typeof h.io.fetch;
      const { port } = server.address() as AddressInfo;
      const d = await h.manager.addUrl(`http://127.0.0.1:${port}/t.txt`);
      await d.start();
      expect(d.state).toBe('completed');
      expect(h.fs.peek('/dl/t.txt')?.length).toBe(text.length);
    } finally {
      server.closeAllConnections();
      server.close();
    }
  });

  it('INT-05 progress is persisted while a chunk is still running', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(5_000), streamChunks: Array<number>(50).fill(100) });
    slowWrites(h, 100);
    const d = await h.manager.addUrl(URL_A);
    const run = d.start();
    await sleep(2_500);
    // A second manager sees exactly what a crashed process would find on disk.
    const afterCrash = (await createDownloadX(h.config)).get(d.id)!;
    const recovered = afterCrash.downloadedBytes;
    d.pause();
    await run;
    expect(d.downloadedBytes).toBeGreaterThan(0);
    expect(recovered).toBeGreaterThan(0);
  });

  it('INT-06 two downloads with the same filename do not overwrite each other', async () => {
    const h = setup();
    const bodies = [makeBytes(40, 3), makeBytes(40, 9)];
    for (const [i, body] of bodies.entries()) {
      h.fetch.route(`https://x.test/${i}/f.bin`, { body });
      await (await h.manager.addUrl(`https://x.test/${i}/f.bin`)).start();
    }
    const outputs = h.fs.listFiles().filter((f) => !f.endsWith('.json'));
    expect(outputs).toHaveLength(2);
    expect(h.fs.peek('/dl/f.bin')).toEqual(bodies[0]);
  });

  it('INT-07 finalize falls back to a copy when rename crosses devices', async () => {
    const h = setup({ cachePath: '/cache' });
    const body = makeBytes(200);
    h.fetch.route(URL_A, { body });
    const rename = h.io.rename;
    h.io.rename = async (from, to) => {
      if (from.startsWith('/cache/') && to.startsWith('/dl/')) {
        throw Object.assign(new Error('EXDEV: cross-device link not permitted'), { code: 'EXDEV' });
      }
      await rename(from, to);
    };
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek('/dl/f.bin')).toEqual(body);
    expect(h.fs.hasFile(d.partFilePath)).toBe(false);
  });
});
