import { describe, expect, it } from 'vitest';

import { HlsSession } from '../../src/hls/session.js';
import type { Download } from '../../src/index.js';
import { makeBytes } from '../helpers/fixtures.js';
import {
  PLAYLIST, interceptFetch, pauseAfter, routePlaylist, settlesWithin, setup, sleep,
  slowWrites,
} from './helpers.js';

const hex = (s: string): Uint8Array => new Uint8Array(Buffer.from(s, 'hex'));
const ENDLIST = '#EXT-X-ENDLIST';

// Known bugs — see README.md in this directory. IDs match the Dart suite.
describe('known bugs — HLS', () => {
  it('HLS-01 a partially downloaded segment is not treated as complete', async () => {
    const h = setup({ targetChunkCount: 1 });
    const segment = makeBytes(200);
    routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', ENDLIST]);
    h.fetch.route('https://x.test/s0.ts', { body: segment, streamChunks: [50, 50, 50, 50] });
    slowWrites(h, 10);
    const d = await h.manager.addUrl(PLAYLIST);
    await pauseAfter(d, 50);
    expect(d.state).toBe('paused');
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek(d.targetFilePath)).toEqual(segment);
  });

  it('HLS-02 EXT-X-BYTERANGE segments download only their own range', async () => {
    const h = setup();
    const media = makeBytes(200);
    routePlaylist(h, PLAYLIST, [
      '#EXTINF:5,', '#EXT-X-BYTERANGE:120@0', 'a.ts',
      '#EXTINF:5,', '#EXT-X-BYTERANGE:80', 'a.ts', ENDLIST,
    ]);
    h.fetch.route('https://x.test/a.ts', { body: media });
    const d = await h.manager.addUrl(PLAYLIST);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek(d.targetFilePath)).toEqual(media);
  });

  it('HLS-03 the EXT-X-MAP init segment is prepended to the output', async () => {
    const h = setup();
    const init = makeBytes(9, 5);
    const segment = makeBytes(64);
    routePlaylist(h, PLAYLIST, ['#EXT-X-MAP:URI="init.mp4"', '#EXTINF:5,', 'a.m4s', ENDLIST]);
    h.fetch.route('https://x.test/init.mp4', { body: init });
    h.fetch.route('https://x.test/a.m4s', { body: segment });
    const d = await h.manager.addUrl(PLAYLIST);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek(d.targetFilePath)).toEqual(new Uint8Array([...init, ...segment]));
  });

  it('HLS-04 AES-128 segments are decrypted, or the download fails clearly', async () => {
    const h = setup();
    routePlaylist(h, PLAYLIST, [
      '#EXT-X-KEY:METHOD=AES-128,URI="k.key",IV=0x0f0e0d0c0b0a09080706050403020100',
      '#EXTINF:5,', 'a.ts', ENDLIST,
    ]);
    h.fetch.route('https://x.test/k.key', { body: hex('000102030405060708090a0b0c0d0e0f') });
    h.fetch.route('https://x.test/a.ts', { body: hex('7c055773ca229d7d0784214f3d53f7159032fd2451812e6d1d38f2fe3bc341bd') });
    const d = await h.manager.addUrl(PLAYLIST);
    await d.start();
    // Rejecting is acceptable; saving ciphertext as a finished file is not.
    if (d.state === 'error') return;
    expect(new TextDecoder().decode(h.fs.peek(d.targetFilePath))).toBe(
      'downloadx-hls-aes-128-plaintext',
    );
  });

  it('HLS-05 the playlist request carries the download headers', async () => {
    const h = setup({ headers: { 'X-Global': 'g' } });
    routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', ENDLIST]);
    h.fetch.route('https://x.test/s0.ts', { body: makeBytes(9) });
    const d = await h.manager.addUrl(PLAYLIST, { headers: { Referer: 'https://page' } });
    await d.start();
    const requests = h.fetch.calls.filter((c) => c.url === PLAYLIST);
    expect(requests.length).toBeGreaterThan(1);
    for (const r of requests) {
      expect(r.init?.headers).toMatchObject({ 'X-Global': 'g', Referer: 'https://page' });
    }
  });

  it('HLS-06 variant downloads inherit the parent headers', async () => {
    const h = setup();
    routePlaylist(h, PLAYLIST, [
      '#EXT-X-STREAM-INF:BANDWIDTH=2000', 'a.m3u8',
      '#EXT-X-STREAM-INF:BANDWIDTH=1000', 'b.m3u8',
    ]);
    const d = await h.manager.addUrl(PLAYLIST, { headers: { Referer: 'https://page' } });
    await d.start();
    const variants = h.manager.list().filter((x) => x.id !== d.id);
    expect(variants).toHaveLength(2);
    expect(variants.map((v) => v.headers['Referer'])).toEqual(['https://page', 'https://page']);
  });

  it('HLS-07 clear() removes segments that finished out of order', async () => {
    const h = setup({ targetChunkCount: 3 });
    routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', '#EXTINF:5,', 's1.ts', ENDLIST]);
    h.fetch.route('https://x.test/s0.ts', { body: makeBytes(9), delayMs: 1_000 });
    h.fetch.route('https://x.test/s1.ts', { body: makeBytes(9) });
    const d = await h.manager.addUrl(PLAYLIST);
    void d.start();
    await sleep(100);
    expect(h.fs.listFiles().some((f) => f.endsWith('seg-000001.ts'))).toBe(true);
    await h.manager.clear(d.id);
    expect(h.fs.listFiles()).toEqual([]);
  });

  it('HLS-08 variants land in the parent target directory with Windows paths', async () => {
    const h = setup({ targetPath: 'C:\\dl' });
    h.io.joinPath = (...segs) => segs.join('\\');
    await new HlsSession('p', h.manager).registerStreams(
      [{ bandwidth: 1000, resolution: null, codecs: null, uri: 'https://x.test/a.m3u8' }],
      'v.m3u8',
      'C:\\dl\\v.m3u8',
    );
    expect(h.manager.list().map((v) => v.targetPath)).toEqual(['C:\\dl']);
  });

  it('HLS-09 relative segments resolve against the redirected playlist URL', async () => {
    const h = setup();
    const segment = makeBytes(9);
    routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', ENDLIST]);
    h.fetch.route('https://cdn.test/deep/s0.ts', { body: segment });
    interceptFetch(h, async (url, _init, proceed) => {
      const res = await proceed();
      return url === PLAYLIST ? { ...res, url: 'https://cdn.test/deep/v.m3u8' } : res;
    });
    // Register the redirect target too: a fix may re-request the final URL.
    routePlaylist(h, 'https://cdn.test/deep/v.m3u8', ['#EXTINF:5,', 's0.ts', ENDLIST]);
    const d = await h.manager.addUrl(PLAYLIST);
    await d.start();
    expect(d.state).toBe('completed');
    expect(h.fs.peek(d.targetFilePath)).toEqual(segment);
  });

  it('HLS-10 a transient playlist failure is retried', async () => {
    const h = setup();
    routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', ENDLIST]);
    h.fetch.updateRoute(PLAYLIST, { failTimes: 1 });
    h.fetch.route('https://x.test/s0.ts', { body: makeBytes(9) });
    const d = await h.manager.addUrl(PLAYLIST);
    await d.start();
    expect(d.state).toBe('completed');
  });

  it('HLS-11 a hanging playlist request honours cancel and requestTimeout', async () => {
    const hang = async (h: ReturnType<typeof setup>): Promise<Download> => {
      routePlaylist(h, PLAYLIST, ['#EXTINF:5,', 's0.ts', ENDLIST]);
      // The probe succeeds; only the playlist body request never answers.
      interceptFetch(h, (_url, init, proceed) =>
        init?.method === 'HEAD' ? proceed() : new Promise(() => undefined));
      return h.manager.addUrl(PLAYLIST);
    };

    const cancelled = await hang(setup());
    const run = cancelled.start();
    await sleep(30);
    cancelled.cancel();
    expect(await settlesWithin(run, 500)).toBe('done');
    expect(cancelled.state).toBe('cancelled');

    const timedOut = await hang(setup({ requestTimeout: 50, maxRetries: 0 }));
    expect(await settlesWithin(timedOut.start(), 1_000)).toBe('done');
    expect(timedOut.state).toBe('error');
  });
});
