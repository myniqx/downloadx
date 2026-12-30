import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

import { filenameFromUrl } from '../../src/index.js';
import { URL_A, setup } from './helpers.js';

// Behaviour both cores must share. IDs match the Dart suite; a test may pass
// here and fail there (or the other way round).
describe('core parity', () => {
  it('PAR-01 URL ids are identical in both cores', async () => {
    const h = setup();
    expect((await h.manager.addUrl('https://x.test/f.bin')).id).toBe('0f3809b651147d3c');
    expect((await h.manager.addUrl('https://örnek.com/ş?q=1')).id).toBe('71d812936ddcc7bf');
  });

  it('PAR-02 an encoded percent sign in the URL filename is decoded once', () => {
    expect(filenameFromUrl('https://x.test/100%25.txt')).toBe('100%.txt');
  });

  it('PAR-03 the creation log shows the options that were passed', async () => {
    const d = await setup().manager.addUrl(URL_A, { filename: 'named.bin' });
    expect(d.renderedLogs[0]?.message).toContain('named.bin');
  });

  // TS only: the package promises to run in edge runtimes.
  it('PAR-04 the core imports no Node built-ins', () => {
    const src = new URL('../../src/', import.meta.url);
    const offenders = readdirSync(src, { recursive: true, encoding: 'utf8' })
      .filter((f) => f.endsWith('.ts'))
      .filter((f) => /from\s+['"](node:|path['"]|fs['"])/.test(readFileSync(new URL(f, src), 'utf8')));
    expect(offenders).toEqual([]);
  });
});
