import { describe, expect, it } from 'vitest';

import { SETTINGS } from '../../src/shared/settings.ts';
import { createTestEnv } from '../helpers/env.ts';
import { SAMPLES, SHARED, values } from '../helpers/settings.ts';

const URL_A = 'http://localhost/file-a.bin';
const URL_B = 'http://localhost/file-b.bin';

describe('settings of one download', () => {
  it('override the global ones, survive a restart, and follow again after null', async () => {
    const env = await createTestEnv();
    await env.dx('add', URL_A, URL_B, '--no-start');
    for (const s of SHARED) {
      await env.dx('set', s.name, SAMPLES[s.name]!.raw, '--id', '1');
      await env.dx('set', s.name, SAMPLES[s.name]!.other);
    }
    await env.dx('stop');
    const [global, own, follower] = [await values(env), await values(env, '--id', '1'), await values(env, '--id', '2')];
    for (const s of SHARED) {
      expect(own[s.name], `own ${s.name}`).toEqual(SAMPLES[s.name]!.value);
      expect(own[s.name], `own ${s.name}`).not.toEqual(global[s.name]);
      expect(follower[s.name], `follower ${s.name}`).toEqual(global[s.name]);
      await env.dx('set', s.name, 'null', '--id', '1');
    }
    const cleared = await values(env, '--id', '1');
    for (const s of SHARED) expect(cleared[s.name], `cleared ${s.name}`).toEqual(global[s.name]);
  });

  it('--override replaces them', async () => {
    const env = await createTestEnv();
    await env.dx('add', URL_A, '--no-start');
    for (const s of SHARED) {
      await env.dx('set', s.name, SAMPLES[s.name]!.other, '--id', '1');
      await env.dx('set', s.name, SAMPLES[s.name]!.raw, '--override');
      expect(await values(env, s.name, '--id', '1'), s.name).toEqual({ [s.name]: SAMPLES[s.name]!.value });
    }
    expect(await env.fail('set', 'maxParallel', '2', '--override')).toMatchObject({ code: 'usage' });
  });

  it('can be given to add, including name, notes and headers', async () => {
    const env = await createTestEnv();
    await env.dx('add', URL_A, '--no-start', '--id', 'mine', '--filename', 'a.bin', '--description', 'note',
      '--metadata.tag', 'x', '--headers.X-Local', '1', '--retryDelay', '3s', '--chunkMode', 'single');
    await env.dx('set', 'headers.X-Global', 'g');
    await env.dx('stop');
    expect(await values(env, '--id', 'mine')).toMatchObject({
      filename: 'a.bin', description: 'note', metadata: { tag: 'x' }, retryDelay: 3000, chunkMode: 'single',
      headers: { 'X-Global': 'g', 'X-Local': '1' },
    });
    await env.dx('set', 'metadata.tag', 'null', '--id', 'mine');
    await env.dx('set', 'headers', 'null', '--id', 'mine');
    expect(await values(env, '--id', 'mine')).toMatchObject({ metadata: {}, headers: { 'X-Global': 'g' } });
  });

  it('exclude the global-only ones', async () => {
    const env = await createTestEnv();
    await env.dx('add', URL_A, '--no-start');
    for (const s of SETTINGS.filter((d) => d.scope === 'global')) {
      const result = await env.fail('set', s.name, SAMPLES[s.name]!.raw, '--id', '1');
      expect(result, s.name).toMatchObject({ exit: 2, hint: 'Leave out --id' });
    }
  });
});
