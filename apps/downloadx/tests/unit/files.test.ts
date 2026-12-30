import { describe, expect, it } from 'vitest';

import { claimTarget, dirname, moveFile, sanitizeFilename, splitExtension } from '../../src/files.js';
import { makeHarness } from '../helpers/config.js';

describe('sanitizeFilename', () => {
  it.each([
    ['report.pdf', 'report.pdf'],
    ['../../etc/passwd', 'passwd'],
    ['C:\\temp\\a.txt', 'a.txt'],
    ['a:b?.txt', 'a_b_.txt'],
    ['line\nbreak.txt', 'line_break.txt'],
    ['trailing. . ', 'trailing'],
    ['.gitignore', '.gitignore'],
    ['CON.txt', '_CON.txt'],
    ['örnek dosya.txt', 'örnek dosya.txt'],
  ])('%j → %j', (input, expected) => {
    expect(sanitizeFilename(input)).toBe(expected);
  });

  it.each(['', '..', '.', 'dir/', '  '])('rejects %j', (input) => {
    expect(sanitizeFilename(input)).toBeNull();
  });
});

describe('path helpers', () => {
  it('splits names and directories', () => {
    expect(splitExtension('a.tar.gz')).toEqual({ stem: 'a.tar', ext: '.gz' });
    expect(splitExtension('.env')).toEqual({ stem: '.env', ext: '' });
    expect(dirname('/a/b.txt')).toBe('/a');
    expect(dirname('/b.txt')).toBe('/');
    expect(dirname('C:\\dl\\b.txt')).toBe('C:\\dl');
    expect(dirname('b.txt')).toBe('.');
  });
});

describe('claimTarget', () => {
  it('avoids existing files and names claimed by a parallel download', async () => {
    const { io, fs } = makeHarness();
    await fs.writeFile('/dl/a.txt', new Uint8Array(1));
    const [first, second] = await Promise.all([
      claimTarget(io, '/dl', 'a.txt'),
      claimTarget(io, '/dl', 'a.txt'),
    ]);
    expect([first.filename, second.filename].sort()).toEqual(['a (1).txt', 'a (2).txt']);

    first.release();
    second.release();
    expect((await claimTarget(io, '/dl', 'a.txt')).filename).toBe('a (1).txt');
  });
});

describe('moveFile', () => {
  const failingRename = async (): Promise<void> => {
    throw new Error('EXDEV');
  };

  it.each([true, false])('copies when rename fails (copyFile available: %s)', async (hasCopy) => {
    const { io, fs } = makeHarness();
    const { copyFile, ...rest } = io;
    await fs.writeFile('/a', new Uint8Array([1, 2]));
    await moveFile(
      { ...rest, rename: failingRename, ...(hasCopy && copyFile ? { copyFile } : {}) },
      '/a',
      '/b',
    );
    expect(fs.peek('/b')).toEqual(new Uint8Array([1, 2]));
    expect(fs.hasFile('/a')).toBe(false);
  });

  it('keeps the source and leaves no partial target when the copy fails', async () => {
    const { io, fs } = makeHarness();
    await fs.writeFile('/a', new Uint8Array([1, 2]));
    const copyFile = async (_from: string, to: string): Promise<void> => {
      await fs.writeFile(to, new Uint8Array([1]));
      throw new Error('disk full');
    };
    await expect(
      moveFile({ ...io, rename: failingRename, copyFile }, '/a', '/b'),
    ).rejects.toThrow('EXDEV');
    expect(fs.listFiles()).toEqual(['/a']);
  });
});
