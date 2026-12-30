import {
  appendFile,
  copyFile,
  mkdir,
  open,
  readFile,
  readdir,
  rename,
  stat,
  truncate,
  unlink,
  writeFile,
  type FileHandle,
} from 'node:fs/promises';
import { join } from 'node:path';

import type { InjectedFunctions } from '@downloadx/core';

// Open for random-access writing without ever truncating: 'r+' needs the file
// to exist, 'wx' creates it atomically (and fails instead of truncating when a
// concurrent chunk won the creation race — fall back to 'r+').
async function openRw(p: string): Promise<FileHandle> {
  try {
    return await open(p, 'r+');
  } catch {
    try {
      return await open(p, 'wx');
    } catch {
      return open(p, 'r+');
    }
  }
}

/** Node only says "fetch failed"; the useful part (DNS, refused, TLS) is in the cause. */
function explainFetchError(err: unknown): never {
  if (err instanceof TypeError && err.cause instanceof Error) {
    const { message, code } = err.cause as NodeJS.ErrnoException;
    err.message = `${err.message}: ${message || (code ?? 'unknown reason')}`;
  }
  throw err;
}

export function createNodeIo(): InjectedFunctions {
  return {
    fetch: (url, init) => fetch(url, init).catch(explainFetchError),
    mkdir: async (p) => {
      await mkdir(p, { recursive: true });
    },
    exists: async (p) => {
      try {
        await stat(p);
        return true;
      } catch {
        return false;
      }
    },
    readFile: async (p) => new Uint8Array(await readFile(p)),
    writeFile: (p, buf) => writeFile(p, buf),
    writeChunk: async (p, offset, buf) => {
      const fh = await openRw(p);
      try {
        // A single write() may store fewer bytes than asked for.
        let done = 0;
        while (done < buf.length) {
          const { bytesWritten } = await fh.write(buf, done, buf.length - done, offset + done);
          done += bytesWritten;
        }
      } finally {
        await fh.close();
      }
    },
    rename,
    unlink: async (p) => {
      await unlink(p).catch(() => undefined);
    },
    joinPath: join,
    listDir: (p) => readdir(p).catch(() => []),
    truncate: async (p, size) => {
      await (await openRw(p)).close();
      await truncate(p, size);
    },
    appendFile: (p, buf) => appendFile(p, buf),
    fileSize: async (p) => (await stat(p)).size,
    copyFile: (from, to) => copyFile(from, to),
  };
}
