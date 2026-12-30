import { describe, expect, it } from 'vitest';

import { DownloadX, createDownloadX } from '../../src/index.js';
import { makeBytes } from '../helpers/fixtures.js';
import {
  URL_A, bodyGets, interceptFetch, pauseAfter, settlesWithin, setup, sleep, slowWrites, withHeaders,
} from './helpers.js';

// Known bugs — see README.md in this directory. IDs match the Dart suite.
describe('known bugs — configuration and reporting', () => {
  it('CFG-01 config.speedLimit sets the manager-wide cap', () => {
    expect(setup({ speedLimit: 5_000 }).manager.speedLimit).toBe(5_000);
  });

  it('CFG-02 options.maxRetries overrides the manager value', async () => {
    const h = setup({ maxRetries: 3, targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(50), failTimes: 99 });
    const d = await h.manager.addUrl(URL_A, { maxRetries: 0 });
    await d.start();
    expect(bodyGets(h)).toBe(1);
  });

  it('CFG-03 options.retryDelay overrides the manager value', async () => {
    const h = setup({ retryDelay: 1_500, targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(50), failTimes: 1 });
    const d = await h.manager.addUrl(URL_A, { retryDelay: 1, retryBackoff: 1 });
    expect(await settlesWithin(d.start(), 500)).toBe('done');
  });

  it('CFG-04 config.chunkMode is the default for new downloads', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(400) });
    const d = await new DownloadX({ ...h.config, chunkMode: 'single' }).addUrl(URL_A);
    await d.start();
    expect(d.getChunkSnapshots()).toHaveLength(1);
  });

  it('CFG-05 options.targetChunkCount survives a restart', async () => {
    const h = setup();
    const d = await h.manager.addUrl(URL_A, { targetChunkCount: 9 });
    expect((await createDownloadX(h.config)).get(d.id)?.targetChunkCount).toBe(9);
  });

  it('CFG-06 setTargetChunkCount() wins over the initial option', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(400) });
    const d = await h.manager.addUrl(URL_A, { targetChunkCount: 1 });
    d.setTargetChunkCount(3);
    await d.start();
    expect(d.getChunkSnapshots()).toHaveLength(3);
  });

  it('CFG-07 setter changes on an idle download survive a restart', async () => {
    const h = setup();
    const d = await h.manager.addUrl(URL_A);
    d.setDescription('note');
    await sleep(50);
    expect((await createDownloadX(h.config)).get(d.id)?.meta.description).toBe('note');
  });

  it('CFG-08 setFilename() while paused is kept on resume', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(200), streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    const d = await h.manager.addUrl(URL_A);
    await pauseAfter(d, 50);
    d.setFilename('renamed.bin');
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.listFiles()).toContain('/dl/renamed.bin');
  });

  it('CFG-09 a permanent chunk failure reports errorMessage and a fatal event', async () => {
    const h = setup({ maxRetries: 0 });
    h.fetch.route(URL_A, { body: makeBytes(100), failTimes: 99 });
    const d = await h.manager.addUrl(URL_A);
    let fatal = 0;
    d.emitter.on('error', (e) => { if (e.fatal) fatal += 1; });
    await d.start();
    expect(d.state).toBe('error');
    expect.soft(d.describe().errorMessage ?? '').toContain('503');
    expect(fatal).toBe(1);
  });

  it('CFG-10 a paused download reports zero speed', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(URL_A, { body: makeBytes(400), streamChunks: Array<number>(8).fill(50) });
    slowWrites(h, 10);
    const d = await h.manager.addUrl(URL_A);
    await pauseAfter(d, 150);
    expect(d.describe().totalSpeedBps).toBe(0);
  });

  it('CFG-11 header and metadata maps passed by the caller are not shared', async () => {
    const h = setup();
    const headers = Object.freeze({ A: '1' });
    const metadata = Object.freeze({ k: 'v' });
    const a = await h.manager.addUrl('https://x.test/a', { headers, metadata });
    const b = await h.manager.addUrl('https://x.test/b', { headers, metadata });
    a.setHeaders({ B: '2' });
    a.setMetadata({ z: '1' });
    expect(a.headers).toEqual({ A: '1', B: '2' });
    expect(b.headers).toEqual({ A: '1' });
    expect(b.meta.metadata).toEqual({ k: 'v' });
  });

  it('CFG-12 a weak ETag is not sent as If-Range', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(200), etag: 'W/"a"' });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.state).toBe('completed');
    const validators = h.fetch.calls.map((c) => c.init?.headers?.['If-Range'] ?? '');
    expect(validators.filter((v) => v.startsWith('W/'))).toEqual([]);
  });

  it('CFG-13 range support is detected when HEAD omits Accept-Ranges', async () => {
    const h = setup();
    h.fetch.route(URL_A, { body: makeBytes(400) });
    interceptFetch(h, async (_url, init, proceed) => {
      const res = await proceed();
      return init?.method === 'HEAD' ? withHeaders(res, { 'accept-ranges': null }) : res;
    });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    expect(d.getChunkSnapshots().length).toBeGreaterThan(1);
  });

  it('CFG-14 the error log entry names the real cause', async () => {
    const h = setup({ maxRetries: 0 });
    h.fetch.route(URL_A, { body: makeBytes(100), failTimes: 99 });
    const d = await h.manager.addUrl(URL_A);
    await d.start();
    const entry = d.logs.find((e) => e.code === 'download.error');
    expect(entry?.params?.['message']).toContain('503');
  });
});
