import type { InjectedFunctions } from './types.js';

const RESERVED_WINDOWS_NAMES = /^(?:con|prn|aux|nul|com\d|lpt\d)(?:\..*)?$/i;

/**
 * Turns a server-supplied name into a plain filename: directories are dropped
 * and characters that are invalid on any major platform are replaced. Returns
 * null when nothing usable is left.
 */
export function sanitizeFilename(name: string): string | null {
  const base = name.split(/[/\\]/).pop() ?? '';
  const cleaned = base
    .replaceAll(/[\p{Cc}<>:"|?*]/gu, '_')
    .trim()
    .replace(/[. ]+$/, '');
  if (cleaned.length === 0) return null;
  return RESERVED_WINDOWS_NAMES.test(cleaned) ? `_${cleaned}` : cleaned;
}

/** Splits `name` into stem and extension; the extension includes its dot. */
export function splitExtension(name: string): { stem: string; ext: string } {
  const dot = name.lastIndexOf('.');
  return dot > 0 ? { stem: name.slice(0, dot), ext: name.slice(dot) } : { stem: name, ext: '' };
}

/** Parent directory of `path`; accepts both `/` and `\` separators. */
export function dirname(path: string): string {
  const idx = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
  if (idx < 0) return '.';
  return idx === 0 ? path.slice(0, 1) : path.slice(0, idx);
}

/** Output paths being written right now, per I/O backend. */
const claimedPaths = new WeakMap<InjectedFunctions, Set<string>>();

export interface ClaimedTarget {
  filename: string;
  path: string;
  release: () => void;
}

/**
 * Picks an output path that neither exists nor is being written by another
 * download, appending ` (1)`, ` (2)`, ... to the name when needed.
 */
export async function claimTarget(
  io: InjectedFunctions,
  dir: string,
  filename: string,
): Promise<ClaimedTarget> {
  const claimed = claimedPaths.get(io) ?? new Set<string>();
  claimedPaths.set(io, claimed);
  const { stem, ext } = splitExtension(filename);
  for (let n = 0; ; n += 1) {
    const candidate = n === 0 ? filename : `${stem} (${n})${ext}`;
    const path = io.joinPath(dir, candidate);
    if (claimed.has(path)) continue;
    // Claim before the async check so two finishing downloads can't both win.
    claimed.add(path);
    let taken = true;
    try {
      taken = await io.exists(path);
    } finally {
      if (taken) claimed.delete(path);
    }
    if (!taken) return { filename: candidate, path, release: () => claimed.delete(path) };
  }
}

/**
 * Moves a file, falling back to copy + delete when `rename` fails (typically
 * because source and target live on different devices).
 */
export async function moveFile(io: InjectedFunctions, from: string, to: string): Promise<void> {
  try {
    await io.rename(from, to);
    return;
  } catch (renameError) {
    if (!(await io.exists(from))) throw renameError;
    try {
      if (io.copyFile !== undefined) await io.copyFile(from, to);
      else await io.writeFile(to, await io.readFile(from));
    } catch {
      await io.unlink(to).catch(() => undefined);
      throw renameError;
    }
  }
  await io.unlink(from).catch(() => undefined);
}
