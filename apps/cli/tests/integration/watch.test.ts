import { createInterface } from 'node:readline';

import { describe, expect, it } from 'vitest';

import type { DownloadDetails, LogLine } from '../../src/ipc.ts';
import { createTestEnv } from '../helpers/env.ts';
import { startServer } from '../helpers/server.ts';

describe('watching', () => {
  it('logs tell why a download failed', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.run(['add', server.url('missing'), '--wait']);
    const lines = await env.json<LogLine[]>('logs', '1', '--level', 'error');
    expect(lines.length).toBeGreaterThan(0);
    expect(lines.every((l) => l.level === 'error')).toBe(true);
    expect((await env.json<DownloadDetails>('status', '1')).recentIssues.length).toBeGreaterThan(0);
  });

  it('a connection error names its reason', async () => {
    const env = await createTestEnv();
    const { message } = await env.fail('add', 'http://127.0.0.1:9/x', '--maxRetries', '0', '--wait');
    expect(message).toMatch(/fetch failed: .+/);
  });

  it('watch --json streams the chosen events, also for downloads added later', async () => {
    const [env, server] = [await createTestEnv(), await startServer()];
    await env.dx('list');
    const child = env.spawn('watch', '--json', '--events', 'added,log,completed');
    const seen = new Set<string>();
    const completed = new Promise<void>((resolve) => {
      createInterface({ input: child.stdout! }).on('line', (line) => {
        const { event } = JSON.parse(line) as { event: string };
        seen.add(event);
        if (event === 'completed') resolve();
      });
    });
    // The stream has no "ready" line; the daemon needs a moment to register it.
    await new Promise((r) => setTimeout(r, 1000));
    await env.dx('add', server.url('a'));
    await completed;
    expect([...seen].sort()).toEqual(['added', 'completed', 'log']);
    expect(await env.fail('watch', '--events', 'nope')).toMatchObject({ exit: 2 });
  });
});
