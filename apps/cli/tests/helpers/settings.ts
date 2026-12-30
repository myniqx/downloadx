import { DEFAULT_CONFIG } from '../../src/daemon/config.ts';
import { SETTINGS } from '../../src/shared/settings.ts';
import type { TestEnv } from './env.ts';

export type Values = Record<string, unknown>;

/** Raw text and parsed value of a non-default setting, plus a second value. */
export const SAMPLES: Record<string, { raw: string; value: unknown; other: string }> = {
  targetPath: { raw: '/tmp/dx-custom', value: '/tmp/dx-custom', other: '/tmp/dx-other' },
  speedLimit: { raw: '1mb', value: 1024 * 1024, other: '2mb' },
  maxParallel: { raw: '8', value: 8, other: '6' },
  targetChunkCount: { raw: '6', value: 6, other: '7' },
  minChunkSize: { raw: '512kb', value: 512 * 1024, other: '2mb' },
  chunkMode: { raw: 'single', value: 'single', other: 'auto' },
  maxRetries: { raw: '9', value: 9, other: '2' },
  retryDelay: { raw: '2s', value: 2000, other: '3s' },
  retryBackoff: { raw: '1.5', value: 1.5, other: '3' },
  requestTimeout: { raw: '1m', value: 60_000, other: '10s' },
  journal: { raw: 'false', value: false, other: 'true' },
};
export const PLAIN = SETTINGS.filter((s) => s.type !== 'map' && s.scope !== 'download');
export const SHARED = PLAIN.filter((s) => s.scope === 'both');

export const values = (env: TestEnv, ...args: string[]): Promise<Values> => env.json<Values>('get', ...args);

export function defaultOf(name: string): unknown {
  return DEFAULT_CONFIG[name as keyof typeof DEFAULT_CONFIG];
}
