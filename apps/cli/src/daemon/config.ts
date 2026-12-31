import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { dirname } from 'node:path';

import { DEFAULT_CONFIG as CORE_DEFAULTS, type DownloadX, type DownloadXConfig } from '@downloadx/core';

import { CACHE_DIR, CONFIG_FILE, DOWNLOADS_DIR } from '../constants.ts';
import { GLOBAL_SETTINGS } from '../shared/settings.ts';

export type DaemonConfig = Omit<DownloadXConfig, 'io'>;

export const DEFAULT_CONFIG = {
  ...CORE_DEFAULTS,
  targetPath: DOWNLOADS_DIR,
  cachePath: CACHE_DIR,
  journal: true,
} satisfies DaemonConfig;

export async function loadConfig(): Promise<DaemonConfig> {
  let raw: string;
  try {
    raw = await readFile(CONFIG_FILE, 'utf8');
  } catch {
    return { ...DEFAULT_CONFIG };
  }
  // A broken file must not be silently replaced by the defaults on the next `set`.
  try {
    return { ...DEFAULT_CONFIG, ...(JSON.parse(raw) as Partial<DaemonConfig>) };
  } catch (err) {
    throw new Error(`${CONFIG_FILE} is not valid JSON`, { cause: err });
  }
}

export function readGlobalSettings(manager: DownloadX): Record<string, unknown> {
  return Object.fromEntries(GLOBAL_SETTINGS.map((s) => [s.name, s.getGlobal?.(manager)]));
}

let saving: Promise<void> = Promise.resolve();

export function saveConfig(manager: DownloadX): Promise<void> {
  saving = saving.catch(() => undefined).then(async () => {
    const temp = `${CONFIG_FILE}.tmp`;
    await mkdir(dirname(CONFIG_FILE), { recursive: true });
    // Global headers may hold credentials.
    const json = JSON.stringify(readGlobalSettings(manager), null, 2);
    await writeFile(temp, json, { encoding: 'utf8', mode: 0o600 });
    await rename(temp, CONFIG_FILE);
  });
  return saving;
}
