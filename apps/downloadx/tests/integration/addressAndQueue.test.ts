import { describe, expect, it } from 'vitest';
import { createDownloadX } from '../../src/index.js';
import { makeBytes } from '../helpers/fixtures.js';
import { pauseAfter, setup, slowWrites, waitFor } from '../known-bugs/helpers.js';

const OLD = 'https://x.test/f.bin?signature=old';
const NEW = 'https://x.test/f.bin?signature=new';

const CHUNKS = Array<number>(40).fill(100);

describe('setUrl', () => {
  it('keeps the progress when the new address has the same file', async () => {
    const h = setup({ targetChunkCount: 1 });
    slowWrites(h, 2);
    const body = makeBytes(4_000);
    h.fetch.route(OLD, { body, etag: '"1"', streamChunks: CHUNKS });
    h.fetch.route(NEW, { body, etag: '"1"', streamChunks: CHUNKS });
    const d = await h.manager.addUrl(OLD);
    await pauseAfter(d, 500);
    const before = d.downloadedBytes;
    d.setUrl(NEW);
    expect(d.url).toBe(NEW);
    expect(d.downloadedBytes).toBe(before);
    await d.start();
    expect(d.state).toBe('completed');
    const get = h.fetch.calls.filter((c) => c.url === NEW && c.init?.method === 'GET').at(-1);
    expect(new Headers(get?.init?.headers as Record<string, string>).get('range')).toMatch(
      new RegExp(`^bytes=${before}-`),
    );
    expect(h.fs.peek(d.targetFilePath)).toEqual(body);
  });

  it('starts over when the new address has another file', async () => {
    const h = setup({ targetChunkCount: 1 });
    slowWrites(h, 2);
    h.fetch.route(OLD, { body: makeBytes(4_000), streamChunks: CHUNKS });
    const body = makeBytes(3_000);
    h.fetch.route(NEW, { body, streamChunks: CHUNKS });
    const d = await h.manager.addUrl(OLD);
    await pauseAfter(d, 500);
    d.setUrl(NEW);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek(d.targetFilePath)).toEqual(body);
  });

  it('is refused while running and after completion', async () => {
    const h = setup({ targetChunkCount: 1 });
    h.fetch.route(OLD, { body: makeBytes(200), delayMs: 20 });
    const d = await h.manager.addUrl(OLD);
    const run = d.start();
    expect(() => d.setUrl(NEW)).toThrow();
    await run;
    expect(() => d.setUrl(NEW)).toThrow();
    expect(d.url).toBe(OLD);
  });

  it('survives a restart, and the old address can be added again', async () => {
    const h = setup();
    const d = await h.manager.addUrl(OLD);
    d.setUrl(NEW);
    await d.persist();
    const restarted = await createDownloadX(h.config);
    expect(restarted.get(d.id)?.url).toBe(NEW);
    const again = await restarted.addUrl(OLD);
    expect(again.id).not.toBe(d.id);
    expect(again.url).toBe(OLD);
    expect(await restarted.addUrl(OLD)).toBe(again);
  });
});

describe('moveInQueue', () => {
  it('changes which download runs next', async () => {
    const h = setup({ maxParallel: 1 });
    const ids: Record<string, string> = {};
    for (const n of ['a', 'b', 'c', 'd']) {
      h.fetch.route(`https://x.test/${n}`, { body: makeBytes(100), delayMs: 10 });
      ids[n] = (await h.manager.addUrl(`https://x.test/${n}`)).id;
    }
    const finished: string[] = [];
    h.manager.emitter.on('completed', (e) => finished.push(e.downloadId));
    for (const n of ['a', 'b', 'c', 'd']) await h.manager.start(ids[n]);
    expect(h.manager.queued).toEqual([ids.b, ids.c, ids.d]);
    expect(h.manager.moveInQueue(ids.d!, 0)).toBe(true);
    expect(h.manager.moveInQueue(ids.b!, 99)).toBe(true);
    expect(h.manager.moveInQueue(ids.a!, 0)).toBe(false);
    expect(h.manager.queued).toEqual([ids.d, ids.c, ids.b]);
    await waitFor(() => finished.length === 4, 'completion');
    expect(finished).toEqual([ids.a, ids.d, ids.c, ids.b]);
  });
});
