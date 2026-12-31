import { existsSync } from 'node:fs';
import { mkdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';

import { describe, expect, it } from 'vitest';

import type { DownloadInfo } from '../../src/ipc.ts';
import { createTestEnv } from '../helpers/env.ts';
import { startServer } from '../helpers/server.ts';

type Added = DownloadInfo & { created: boolean };

describe('add and wait', () => {
  it('add --wait --json downloads the file and reports where it is', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const [d] = await env.json<Added[]>('add', server.url('file.bin'), '--wait');
    expect(d).toMatchObject({
      created: true, index: 1, state: 'completed', filename: 'file.bin', percent: 100,
      filePath: join(env.downloadsDir, 'file.bin'), errorMessage: null,
    });
    expect(server.body.equals(await readFile(d!.filePath!))).toBe(true);
    expect(d).not.toHaveProperty('chunks');
  });

  it('exits with 4 and still prints the result when a download fails', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const result = await env.run(['add', server.url('ok.bin'), server.url('missing'), '--wait', '--json']);
    expect(result.code).toBe(4);
    const states = (JSON.parse(result.stdout) as Added[]).map((d) => d.state);
    expect(states).toEqual(['completed', 'error']);
    expect(result.stderr).toContain('404');
  });

  it('a timeout exits with 5 and leaves the download running', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    expect(await env.fail('add', server.url('slow/a'), '--wait', '--timeout', '300ms')).toMatchObject({
      exit: 5, code: 'timeout',
    });
    const [d] = await env.json('wait', '1');
    expect(d?.state).toBe('completed');
  });

  it('checks everything before it adds anything', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const ok = server.url('a');
    expect(await env.fail('add', ok, '--timeout', '5s')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', ok, '--wait', '--timeout', '5')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', ok, 'not-a-url')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', 'ftp://example.com/x')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', ok, server.url('b'), '--filename', 'x')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', ok, '--id', '../evil')).toMatchObject({ exit: 2 });
    expect(await env.fail('add', ok, '--id', '7')).toMatchObject({ exit: 2 });
    expect(await env.json('list')).toEqual([]);
  });

  it('a known URL is reported as such, and an id cannot be reused', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.dx('add', server.url('a'), '--id', 'mine', '--wait');
    const [again] = await env.json<Added[]>('add', server.url('a'), '--id', 'mine', '--wait');
    expect(again).toMatchObject({ created: false, state: 'completed' });
    expect(await env.fail('add', server.url('b'), '--id', 'mine')).toMatchObject({ exit: 2 });
  });

  it('a relative targetPath belongs to the directory of the caller', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const cwd = join(env.workingDir, 'here');
    await mkdir(cwd);
    const result = await env.run(['add', server.url('a.bin'), '--targetPath', 'out', '--wait'], { cwd });
    expect(result.code).toBe(0);
    expect(existsSync(join(cwd, 'out', 'a.bin'))).toBe(true);
  });

  it('probe reports the file without adding it', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    expect(await env.json<object>('probe', server.url('a.bin'), '--headers.X-Probe', '1')).toMatchObject({
      totalSize: server.body.length, acceptsRanges: true, filename: 'a.bin', isHls: false,
    });
    expect(server.requests.at(-1)?.headers['x-probe']).toBe('1');
    expect(await env.json('list')).toEqual([]);
  });

  it('a master playlist lists its qualities to choose from', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const [d] = await env.json<Added[]>('add', server.url('master.m3u8'), '--wait');
    expect(d).toMatchObject({ state: 'completed', filePath: null });
    expect(d!.streams).toHaveLength(2);
    expect(await env.dx('list')).toContain('resume the quality you want');
  });
});
