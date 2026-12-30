import { existsSync } from 'node:fs';
import { readFile, symlink, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import { join } from 'node:path';

import { describe, expect, it } from 'vitest';

import { CLI, createTestEnv, onCleanup } from '../helpers/env.ts';
import { startServer } from '../helpers/server.ts';

interface Info {
  running: boolean;
  version: string;
  pid: number;
}

describe('daemon', () => {
  it('starts through the symlink npm puts on the PATH', async () => {
    const env = await createTestEnv();
    const bin = join(env.workingDir, 'downloadx');
    await symlink(CLI, bin);
    expect(await env.run(['list'], { cli: [bin] })).toMatchObject({ code: 0, stdout: 'No downloads.' });
  });

  it('info and stop do not start it', async () => {
    const env = await createTestEnv();
    expect(await env.json('stop')).toEqual({ stopped: false, unfinished: 0 });
    expect(await env.json<Info>('info')).toMatchObject({ running: false });
    expect(existsSync(join(env.workingDir, 'daemon.sock'))).toBe(false);
  });

  it('commands started side by side share one daemon', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    const names = ['a', 'b', 'c', 'd', 'e', 'f'];
    await Promise.all(names.map((n) => env.dx('add', server.url(n), '--no-start')));
    expect(await env.json('list')).toHaveLength(names.length);
    const { pid } = await env.json<Info>('info');
    expect(await readFile(join(env.workingDir, 'daemon.pid'), 'utf8')).toBe(String(pid));
  });

  it('replaces the socket a crashed daemon left behind', async () => {
    const env = await createTestEnv();
    const { pid } = (await env.dx('list'), await env.json<Info>('info'));
    process.kill(pid, 'SIGKILL');
    expect(existsSync(join(env.workingDir, 'daemon.sock'))).toBe(true);
    expect(await env.dx('list')).toBe('No downloads.');
  });

  it('exits when idle, but not while a download is running', async () => {
    const [env, server] = [await createTestEnv({ DOWNLOADX_IDLE_MS: '300' }), await startServer(400_000)];
    await env.dx('add', server.url('slow/a'), '--chunkMode', 'single');
    await new Promise((r) => setTimeout(r, 1000));
    expect((await env.json<Info>('info')).running).toBe(true);
    await env.dx('wait', '1');
    await new Promise((r) => setTimeout(r, 1500));
    expect((await env.json<Info>('info')).running).toBe(false);
    expect((await env.json('list'))[0]?.state).toBe('completed');
  });

  it('refuses to talk to a daemon of another version', async () => {
    const env = await createTestEnv();
    const old = createServer((socket) => {
      socket.on('error', () => undefined);
      socket.on('data', () => socket.write('{"ok":false,"error":"Unknown command: ping"}\n'));
    });
    await new Promise<void>((resolve) => {
      old.listen(join(env.workingDir, 'daemon.sock'), resolve);
    });
    onCleanup(() => void old.close());
    expect(await env.fail('list')).toMatchObject({ exit: 6, code: 'daemon_mismatch' });
  });

  it('answers on stdout, reports errors on stderr', async () => {
    const env = await createTestEnv();
    await writeFile(join(env.workingDir, 'x'), '');
    const failed = await env.run(['status', '1']);
    expect(failed).toMatchObject({ code: 3, stdout: '' });
    expect(failed.stderr).toContain('hint:');
    expect(await env.run(['nope'])).toMatchObject({ code: 2, stdout: '' });
    expect((await env.run(['--version'])).code).toBe(0);
  });
});
