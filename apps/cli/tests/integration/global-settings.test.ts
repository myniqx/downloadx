import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

import { describe, expect, it } from 'vitest';

import { GLOBAL_SETTINGS, SETTINGS } from '../../src/shared/settings.ts';
import { createTestEnv } from '../helpers/env.ts';
import { defaultOf, PLAIN, SAMPLES, values } from '../helpers/settings.ts';

describe('global settings', () => {
  it('start with the defaults', async () => {
    const env = await createTestEnv();
    expect(await values(env)).toMatchObject({
      ...Object.fromEntries(PLAIN.map((s) => [s.name, defaultOf(s.name)])),
      targetPath: env.downloadsDir,
      headers: {},
    });
    expect(Object.keys(await values(env)).sort()).toEqual(GLOBAL_SETTINGS.map((s) => s.name).sort());
  });

  it('are all kept across a daemon restart', async () => {
    const env = await createTestEnv();
    for (const s of PLAIN) await env.dx('set', s.name, SAMPLES[s.name]!.raw);
    await env.dx('set', 'headers.X-Test', 'hello');
    await env.dx('stop');
    expect(await values(env)).toEqual({
      ...Object.fromEntries(PLAIN.map((s) => [s.name, SAMPLES[s.name]!.value])),
      headers: { 'X-Test': 'hello' },
    });
  });

  it('go back to the default with null', async () => {
    const env = await createTestEnv();
    for (const s of PLAIN.filter((p) => p.name !== 'targetPath')) {
      await env.dx('set', s.name, SAMPLES[s.name]!.raw);
      const { value } = await env.json<{ value: unknown }>('set', s.name, 'null');
      expect(value, s.name).toBe(defaultOf(s.name));
    }
  });

  it('reject unknown names, bad values and settings of a single download', async () => {
    const env = await createTestEnv();
    expect(await env.fail('set', 'nope', '1')).toMatchObject({ exit: 2, code: 'invalid_value' });
    expect(await env.fail('set', 'maxParallel', '0')).toMatchObject({ exit: 2, code: 'invalid_value' });
    for (const s of SETTINGS.filter((d) => d.scope === 'download')) {
      expect(await env.fail('set', s.name, 'x')).toMatchObject({ exit: 2, hint: 'Add --id <#|id>' });
    }
  });

  it('a broken config file is reported, not overwritten', async () => {
    const env = await createTestEnv();
    await writeFile(join(env.workingDir, 'config.json'), '{ broken');
    const path = join(env.workingDir, 'config.json');
    expect((await env.fail('list')).message).toContain('config.json is not valid JSON');
    expect(await readFile(path, 'utf8')).toBe('{ broken');
  });
});
