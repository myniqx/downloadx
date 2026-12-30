import { existsSync } from 'node:fs';

import { describe, expect, it } from 'vitest';

import type { DownloadDetails, DownloadInfo } from '../../src/ipc.ts';
import { createTestEnv } from '../helpers/env.ts';
import { startServer } from '../helpers/server.ts';
import { until } from '../helpers/until.ts';

type Added = DownloadInfo & { created: boolean };

describe('entries', () => {
  it('cancel keeps the entry, clear removes it', async () => {
    const [env, server] = [await createTestEnv(), await startServer(2_000_000)];
    await env.dx('add', server.url('slow/a.bin'));
    await until(env, ([d]) => d!.state === 'downloading');
    expect((await env.json('cancel', '1'))[0]?.state).toBe('cancelled');
    expect(await env.fail('clear', '1')).toMatchObject({ exit: 2, code: 'confirmation_required' });
    expect(await env.json('clear', '1', '--force')).toHaveLength(1);
    expect(await env.json('list')).toEqual([]);
  });

  it('clear --completed keeps the files and the unfinished entries', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.dx('add', server.url('idle'), '--no-start');
    const [done] = await env.json<Added[]>('add', server.url('done.bin'), '--wait');
    await env.dx('clear', '--completed');
    expect((await env.json('list')).map((d) => d.state)).toEqual(['idle']);
    expect(existsSync(done!.filePath!)).toBe(true);
  });

  it('restart keeps settings, id and position', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.dx('add', server.url('a'), '--id', 'first', '--headers.X-Key', 'k', '--description', 'note',
      '--speedLimit', '9mb', '--wait');
    await env.dx('add', server.url('b'), '--wait');
    expect(await env.fail('restart', '1')).toMatchObject({ code: 'confirmation_required' });
    server.requests.length = 0;
    const [d] = await env.json('restart', '1', '--force', '--wait');
    expect(d).toMatchObject({ index: 1, id: 'first', state: 'completed', description: 'note' });
    expect(server.requests.every((r) => r.headers['x-key'] === 'k')).toBe(true);
    expect(await env.json('get', 'speedLimit', '--id', 'first')).toEqual({ speedLimit: 9 * 1024 * 1024 });
  });

  it('downloads are found by index, id and unique prefix', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.dx('add', server.url('a'), '--id', 'alpha-1', '--no-start');
    await env.dx('add', server.url('b'), '--id', 'alpha-2', '--no-start');
    for (const ref of ['2', '#2', 'alpha-2']) {
      expect(await env.json<DownloadDetails>('status', ref)).toMatchObject({ id: 'alpha-2', index: 2 });
    }
    expect((await env.fail('status', 'alpha')).message).toContain('matches 2 downloads');
    expect(await env.fail('status', '9')).toMatchObject({ exit: 3, code: 'not_found' });
    expect(await env.fail('pause')).toMatchObject({ exit: 2, code: 'usage' });
  });
});
