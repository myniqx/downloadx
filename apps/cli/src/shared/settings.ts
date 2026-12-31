import type { ChunkMode, Download, DownloadX } from '@downloadx/core';

import { DxError } from './errors.ts';
import { formatBytes, formatDuration, parseBytes, parseDuration } from './format.ts';

/**
 * The single list of settings. `add` flags, `set`, `get`, the config file and
 * the help are all derived from it, so a setting has the same name everywhere.
 */

export type SettingType =
  | 'size'
  | 'duration'
  | 'integer'
  | 'number'
  | 'boolean'
  | 'enum'
  | 'path'
  | 'text'
  | 'map';

export type SettingScope = 'global' | 'download' | 'both';

export interface SettingDef {
  name: string;
  group: string;
  type: SettingType;
  scope: SettingScope;
  description: string;
  example: string;
  values?: readonly string[];
  min?: number;
  getGlobal?: (m: DownloadX) => unknown;
  setGlobal?: (m: DownloadX, value: never, override: boolean) => void;
  getLocal?: (d: Download) => unknown;
  setLocal?: (d: Download, value: never) => void;
}

type MapPatch = Record<string, string | null> | null;

export const SETTINGS: readonly SettingDef[] = [
  // -- Files ---------------------------------------------------------------
  {
    name: 'targetPath',
    group: 'Files',
    type: 'path',
    scope: 'both',
    description: 'Directory for finished files',
    example: '~/Downloads',
    getGlobal: (m) => m.targetPath,
    setGlobal: (m, v: string, override) => {
      m.setTargetPath(v);
      if (override) for (const d of m.list()) d.setTargetPath(null);
    },
    getLocal: (d) => d.targetPath,
    setLocal: (d, v: string | null) => d.setTargetPath(v),
  },
  {
    name: 'filename',
    group: 'Files',
    type: 'text',
    scope: 'download',
    description: 'Name of the finished file (default: from the server or URL)',
    example: 'video.mp4',
    getLocal: (d) => d.filename,
    setLocal: (d, v: string | null) => d.setFilename(v),
  },
  // -- Speed ---------------------------------------------------------------
  {
    name: 'speedLimit',
    group: 'Speed',
    type: 'size',
    scope: 'both',
    description: 'Max bytes per second, 0 = unlimited. The global limit is shared by all downloads',
    example: '3mb',
    getGlobal: (m) => m.speedLimit,
    setGlobal: (m, v: number | null, override) => {
      m.setSpeedLimit(v);
      if (override) for (const d of m.list()) d.setSpeedLimit(null);
    },
    getLocal: (d) => d.speedLimit,
    setLocal: (d, v: number | null) => d.setSpeedLimit(v),
  },
  {
    name: 'maxParallel',
    group: 'Speed',
    type: 'integer',
    scope: 'global',
    min: 1,
    description: 'Downloads running at the same time; the rest are queued',
    example: '3',
    getGlobal: (m) => m.maxParallel,
    setGlobal: (m, v: number) => m.setMaxParallel(v),
  },
  {
    name: 'targetChunkCount',
    group: 'Speed',
    type: 'integer',
    scope: 'both',
    min: 1,
    description: 'Parallel connections per download',
    example: '8',
    getGlobal: (m) => m.targetChunkCount,
    setGlobal: (m, v: number | null, override) => m.setTargetChunkCount(v, override),
    getLocal: (d) => d.targetChunkCount,
    setLocal: (d, v: number | null) => d.setTargetChunkCount(v),
  },
  {
    name: 'minChunkSize',
    group: 'Speed',
    type: 'size',
    scope: 'both',
    min: 1,
    description: 'Chunks smaller than this are not split further',
    example: '1mb',
    getGlobal: (m) => m.minChunkSize,
    setGlobal: (m, v: number | null, override) => m.setMinChunkSize(v, override),
    getLocal: (d) => d.minChunkSize,
    setLocal: (d, v: number | null) => d.setMinChunkSize(v),
  },
  {
    name: 'chunkMode',
    group: 'Speed',
    type: 'enum',
    scope: 'both',
    values: ['auto', 'single'],
    description: 'auto = parallel chunks, single = one connection',
    example: 'single',
    getGlobal: (m) => m.chunkMode,
    setGlobal: (m, v: ChunkMode | null, override) => m.setChunkMode(v, override),
    getLocal: (d) => d.chunkMode,
    setLocal: (d, v: ChunkMode | null) => d.setChunkMode(v),
  },
  // -- Network -------------------------------------------------------------
  {
    name: 'headers',
    group: 'Network',
    type: 'map',
    scope: 'both',
    description: 'HTTP headers. Per-download headers are added to the global ones',
    example: '"Bearer x"',
    getGlobal: (m) => m.headers,
    setGlobal: (m, v: MapPatch) => m.setHeaders(v),
    getLocal: (d) => d.headers,
    setLocal: (d, v: MapPatch) => d.setHeaders(v),
  },
  {
    name: 'maxRetries',
    group: 'Network',
    type: 'integer',
    scope: 'both',
    min: 0,
    description: 'Failed attempts in a row before giving up',
    example: '5',
    getGlobal: (m) => m.maxRetries,
    setGlobal: (m, v: number | null, override) => m.setMaxRetries(v, override),
    getLocal: (d) => d.maxRetries,
    setLocal: (d, v: number | null) => d.setMaxRetries(v),
  },
  {
    name: 'retryDelay',
    group: 'Network',
    type: 'duration',
    scope: 'both',
    description: 'Wait before the first retry',
    example: '1s',
    getGlobal: (m) => m.retryDelay,
    setGlobal: (m, v: number | null, override) => m.setRetryDelay(v, override),
    getLocal: (d) => d.retryDelay,
    setLocal: (d, v: number | null) => d.setRetryDelay(v),
  },
  {
    name: 'retryBackoff',
    group: 'Network',
    type: 'number',
    scope: 'both',
    min: 1,
    description: 'The wait is multiplied by this after every retry',
    example: '2',
    getGlobal: (m) => m.retryBackoff,
    setGlobal: (m, v: number | null, override) => m.setRetryBackoff(v, override),
    getLocal: (d) => d.retryBackoff,
    setLocal: (d, v: number | null) => d.setRetryBackoff(v),
  },
  {
    name: 'requestTimeout',
    group: 'Network',
    type: 'duration',
    scope: 'global',
    min: 1,
    description: 'Retry a connection that sends no data for this long',
    example: '30s',
    getGlobal: (m) => m.requestTimeout,
    setGlobal: (m, v: number | null) => m.setRequestTimeout(v),
  },
  // -- Notes ---------------------------------------------------------------
  {
    name: 'description',
    group: 'Notes',
    type: 'text',
    scope: 'download',
    description: 'Free-form note',
    example: '"nightly build"',
    getLocal: (d) => d.meta.description,
    setLocal: (d, v: string | null) => d.setDescription(v),
  },
  {
    name: 'metadata',
    group: 'Notes',
    type: 'map',
    scope: 'download',
    description: 'Your own key/value data',
    example: 'work',
    getLocal: (d) => d.meta.metadata ?? {},
    setLocal: (d, v: MapPatch) => d.setMetadata(v),
  },
  {
    name: 'journal',
    group: 'Notes',
    type: 'boolean',
    scope: 'both',
    description: 'Keep an NDJSON event file for each download in the cache directory',
    example: 'false',
    getGlobal: (m) => m.journal,
    setGlobal: (m, v: boolean | null, override) => m.setJournal(v ?? true, override),
    getLocal: (d) => d.journal,
    setLocal: (d, v: boolean | null) => d.setJournal(v),
  },
];

export const GLOBAL_SETTINGS = SETTINGS.filter((s) => s.scope !== 'download');
export const DOWNLOAD_SETTINGS = SETTINGS.filter((s) => s.scope !== 'global');

/** `--speed-limit`, `--speedLimit` and `--speedlimit` are the same name. */
export function normalizeName(name: string): string {
  return name.replace(/[-_]/g, '').toLowerCase();
}

const ALIASES: Record<string, string> = { header: 'headers' };

export function findSetting(
  name: string,
  list: readonly SettingDef[] = SETTINGS,
): SettingDef | undefined {
  const key = normalizeName(name);
  const wanted = normalizeName(ALIASES[key] ?? key);
  return list.find((s) => normalizeName(s.name) === wanted);
}

/** Splits `headers.X-Key` into the setting and the map key. */
export function resolveSetting(
  key: string,
  target: 'global' | 'download',
): { def: SettingDef; subKey: string | undefined } {
  const dot = key.indexOf('.');
  const base = dot === -1 ? key : key.slice(0, dot);
  const subKey = dot === -1 ? undefined : key.slice(dot + 1);
  const def = findSetting(base);
  if (def === undefined) {
    const list = target === 'global' ? GLOBAL_SETTINGS : DOWNLOAD_SETTINGS;
    throw new DxError(
      'invalid_value',
      `Unknown setting '${base}'`,
      `Valid: ${list.map((s) => s.name).join(', ')}`,
    );
  }
  if (target === 'global' && def.scope === 'download') {
    throw new DxError('usage', `'${def.name}' belongs to one download`, 'Add --id <#|id>');
  }
  if (target === 'download' && def.scope === 'global') {
    throw new DxError('usage', `'${def.name}' is a global setting`, 'Leave out --id');
  }
  if (subKey !== undefined && (def.type !== 'map' || subKey === '')) {
    throw new DxError('usage', `'${key}' is not a valid setting name`);
  }
  return { def, subKey };
}

/** Turns command-line text into a typed value. `null` means "back to the default". */
export function parseSetting(def: SettingDef, raw: string, subKey?: string): unknown {
  if (def.type === 'map') return parseMap(def, raw, subKey);
  if (raw === 'null') return null;
  switch (def.type) {
    case 'size':
      return checkMin(def, parseBytes(raw));
    case 'duration':
      return checkMin(def, parseDuration(raw));
    case 'integer':
    case 'number': {
      const n = raw.trim() === '' ? Number.NaN : Number(raw);
      if (!Number.isFinite(n) || (def.type === 'integer' && !Number.isInteger(n))) {
        throw invalid(def, raw, def.type === 'integer' ? 'a whole number' : 'a number');
      }
      return checkMin(def, n);
    }
    case 'boolean':
      if (raw !== 'true' && raw !== 'false') throw invalid(def, raw, 'true or false');
      return raw === 'true';
    case 'enum':
      if (def.values?.includes(raw) !== true) {
        throw invalid(def, raw, `one of ${def.values?.join(', ')}`);
      }
      return raw;
    case 'path':
    case 'text':
      if (raw === '') throw invalid(def, raw, 'non-empty');
      if (def.name === 'filename' && /[/\\]/.test(raw)) {
        throw new DxError('invalid_value', `filename: '${raw}' contains a directory`, 'Use targetPath for the directory');
      }
      return raw;
  }
}

function checkMin(def: SettingDef, n: number): number {
  if (n < (def.min ?? 0)) throw invalid(def, String(n), `at least ${def.min ?? 0}`);
  return n;
}

function invalid(def: SettingDef, raw: string, expected: string): DxError {
  return new DxError('invalid_value', `${def.name}: '${raw}' must be ${expected}`, `Example: ${def.example}`);
}

/** Accepts `key.sub value`, `Name: value`, `name=value` and a JSON object. */
function parseMap(def: SettingDef, raw: string, subKey?: string): MapPatch {
  if (subKey !== undefined) return { [subKey]: raw === 'null' ? null : raw };
  if (raw === 'null') return null;
  if (raw.trimStart().startsWith('{')) {
    let parsed: unknown;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw invalid(def, raw, 'valid JSON');
    }
    const entries = Object.entries(parsed as Record<string, unknown>);
    return Object.fromEntries(entries.map(([k, v]) => [k, v === null ? null : toText(v)]));
  }
  const m = /^([^\s:=]+)\s*(?::\s*|=)(.*)$/s.exec(raw);
  if (!m) {
    throw new DxError(
      'invalid_value',
      `${def.name}: '${raw}' has no key`,
      `Use --${def.name}.<key> <value> or --${def.name} "<key>: <value>"`,
    );
  }
  return { [m[1]!]: m[2] === 'null' ? null : m[2]! };
}

function toText(value: unknown): string {
  return typeof value === 'string' ? value : JSON.stringify(value);
}

/** Human-readable form of a stored value. */
export function formatSetting(def: SettingDef, value: unknown): string {
  if (value === null || value === undefined) return '(not set)';
  if (def.type === 'size') {
    if (def.name === 'speedLimit') {
      return value === 0 ? '0 (unlimited)' : `${toText(value)} (${formatBytes(Number(value))}/s)`;
    }
    return `${toText(value)} (${formatBytes(Number(value))})`;
  }
  if (def.type === 'duration') {
    const ms = Number(value);
    return ms >= 1000 ? `${ms} (${formatDuration(ms)})` : `${ms}ms`;
  }
  return toText(value);
}
