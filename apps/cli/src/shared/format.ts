import { DxError } from './errors.ts';

const KIB = 1024;

/** Units are binary everywhere, so `3mb` is displayed as `3.0 MB`. */
export function formatBytes(n: number | null): string {
  if (n === null) return '?';
  if (n >= KIB ** 3) return `${(n / KIB ** 3).toFixed(2)} GB`;
  if (n >= KIB ** 2) return `${(n / KIB ** 2).toFixed(1)} MB`;
  if (n >= KIB) return `${(n / KIB).toFixed(1)} KB`;
  return `${Math.round(n)} B`;
}

export function formatDuration(ms: number | null): string {
  if (ms === null) return '?';
  const secs = Math.round(ms / 1000);
  if (secs < 60) return `${secs}s`;
  const mins = Math.floor(secs / 60);
  if (mins < 60) return `${mins}m ${secs % 60}s`;
  return `${Math.floor(mins / 60)}h ${mins % 60}m`;
}

export function parseBytes(raw: string): number {
  const m = /^(\d+(?:\.\d+)?)\s*([kmg]?)(?:i?b)?(?:\/s)?$/i.exec(raw.trim());
  if (!m) {
    throw new DxError('invalid_value', `Invalid size '${raw}'`, 'Examples: 500kb, 3mb, 1.5gb, 1048576');
  }
  const power = { '': 0, k: 1, m: 2, g: 3 }[m[2]!.toLowerCase()] ?? 0;
  return Math.round(Number(m[1]) * KIB ** power);
}

/** Parses `500ms`, `30s`, `5m`, `2h`. A bare number is milliseconds unless a unit is required. */
export function parseDuration(raw: string, unitRequired = false): number {
  const m = /^(\d+(?:\.\d+)?)\s*(ms|s|m|h)?$/i.exec(raw.trim());
  if (!m || (unitRequired && m[2] === undefined && Number(m[1]) !== 0)) {
    throw new DxError('invalid_value', `Invalid duration '${raw}'`, 'Examples: 500ms, 30s, 5m, 2h');
  }
  const unit = { ms: 1, s: 1000, m: 60_000, h: 3_600_000 }[(m[2] ?? 'ms').toLowerCase()] ?? 1;
  return Math.round(Number(m[1]) * unit);
}
