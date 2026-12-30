import { readFile } from 'node:fs/promises';

import { describe, expect, it } from 'vitest';

import type { DownloadInfo } from '../../src/ipc.ts';
import { createTestEnv } from '../helpers/env.ts';
import { startServer } from '../helpers/server.ts';
import { until } from '../helpers/until.ts';

type Added = DownloadInfo & { created: boolean };

describe('running downloads', () => {
  it('maxParallel is respected, the rest is queued and starts later', async () => {
    const [env, server] = [await createTestEnv(), await startServer(100_000)];
    await env.dx('set', 'maxParallel', '1');
    const added = await env.json<Added[]>('add', server.url('slow/a'), server.url('slow/b'), server.url('slow/c'));
    expect(added.slice(1).map((d) => d.state)).toEqual(['queued', 'queued']);
    const paused = await env.json('pause', '3');
    expect(paused[0]?.state).toBe('idle');
    const done = await env.json('wait', '1', '2');
    expect(done.map((d) => d.state)).toEqual(['completed', 'completed']);
    expect((await env.json('list'))[2]?.state).toBe('idle');
  });

  it('pause, resume after a daemon restart, and finish with the right content', async () => {
    const [env, server] = [await createTestEnv(), await startServer(1_000_000)];
    await env.dx('add', server.url('slow/a.bin'));
    await until(env, ([d]) => d!.downloadedBytes > 0);
    const [paused] = await env.json('pause', '1');
    expect(paused?.state).toBe('paused');
    expect(await env.json('stop')).toEqual({ stopped: true, unfinished: 1 });
    expect((await env.json('list'))[0]!.downloadedBytes).toBe(paused!.downloadedBytes);
    const [d] = await env.json('resume', '--state', 'paused', '--wait');
    expect(server.body.equals(await readFile(d!.filePath!))).toBe(true);
  });

  it('stop pauses running downloads without losing progress', async () => {
    const [env, server] = [await createTestEnv(), await startServer(2_000_000)];
    await env.dx('add', server.url('slow/a.bin'));
    const [before] = await until(env, ([d]) => d!.downloadedBytes > 0);
    await env.dx('stop');
    const [after] = await env.json('list');
    expect(after?.state).toBe('paused');
    expect(after!.downloadedBytes).toBeGreaterThanOrEqual(before!.downloadedBytes);
  });
});
