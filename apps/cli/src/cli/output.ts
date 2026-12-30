import { existsSync } from 'node:fs';
import { createInterface } from 'node:readline';

import type { DownloadDetails, DownloadInfo } from '../ipc.ts';
import { DxError } from '../shared/errors.ts';
import { formatBytes, formatDuration } from '../shared/format.ts';

const useColor = process.stdout.isTTY && !process.env['NO_COLOR'];

const CODES = {
  reset: 0,
  bold: 1,
  red: 31,
  green: 32,
  yellow: 33,
  blue: 34,
  magenta: 35,
  cyan: 36,
  gray: 90,
  brightRed: 91,
  brightYellow: 93,
  brightCyan: 96,
} as const;

export type Color = keyof typeof CODES;

export function paint(color: Color, text: string): string {
  return useColor ? `\x1b[${CODES[color]}m${text}\x1b[0m` : text;
}

const STATE_COLORS: Record<DownloadInfo['state'], Color> = {
  idle: 'gray',
  queued: 'gray',
  probing: 'blue',
  downloading: 'cyan',
  paused: 'yellow',
  completed: 'green',
  error: 'red',
  cancelled: 'gray',
};

export function paintState(state: DownloadInfo['state'], width = 0): string {
  return paint(STATE_COLORS[state], state.padEnd(width));
}

export function printJson(data: unknown): void {
  console.log(JSON.stringify(data, null, 2));
}

export function displayName(d: DownloadInfo): string {
  return d.filename ?? d.url;
}

/** One line per download, the same in every command. */
export function summaryLine(d: DownloadInfo): string {
  const head = `#${String(d.index).padEnd(3)} ${paintState(d.state, 11)}`;
  if (d.streams !== undefined) {
    const list = d.streams.map((s) => `#${s.index} ${s.filename ?? s.id}`).join(', ');
    return `${head}  ${displayName(d)}  playlist, resume the quality you want: ${list}`;
  }
  if (d.state === 'completed') {
    const gone = d.filePath !== null && !existsSync(d.filePath);
    const mark = gone ? paint('red', '✗ (deleted)') : paint('green', '✓');
    return `${head}  ${formatBytes(d.downloadedBytes).padStart(9)}  ${mark} ${d.filePath ?? displayName(d)}`;
  }
  const percent = d.percent === null ? '' : `${d.percent.toFixed(1)}%`;
  const size = `${formatBytes(d.downloadedBytes)} / ${formatBytes(d.totalBytes)}`;
  const reason = d.errorMessage === null ? '' : `  ${paint('red', d.errorMessage)}`;
  return `${head}  ${percent.padStart(6)}  ${size.padStart(19)}  ${displayName(d)}${reason}`;
}

export function printDownloads(downloads: DownloadInfo[], empty = 'No downloads.'): void {
  if (downloads.length === 0) console.log(empty);
  for (const d of downloads) console.log(summaryLine(d));
}

export function printDetails(d: DownloadDetails): void {
  console.log(summaryLine(d));
  const rows: Array<[string, string | null | undefined]> = [
    ['id', d.id],
    ['url', d.url],
    ['file', d.filePath],
    ['added', new Date(d.addedAt).toISOString()],
    ['completed', d.completedAt === null ? null : new Date(d.completedAt).toISOString()],
    ['speed', d.state === 'downloading' ? `${formatBytes(d.totalSpeedBps)}/s` : null],
    ['eta', d.state === 'downloading' ? formatDuration(d.etaMs) : null],
    ['segments', d.hlsTotalSegments === undefined ? null : `${d.hlsSegmentsDone} / ${d.hlsTotalSegments}`],
    ['chunks', d.state === 'downloading' ? `${d.activeChunks} active / ${d.totalChunks}` : null],
    ['description', d.description],
    ['metadata', d.metadata === null ? null : JSON.stringify(d.metadata)],
  ];
  for (const [label, value] of rows) {
    if (value !== null && value !== undefined) console.log(`  ${label.padEnd(12)} ${value}`);
  }
  const shown = d.chunks.filter((c) => c.status !== 'pending').slice(0, 20);
  for (const c of shown) {
    const known = c.length > 0 && c.length !== Number.MAX_SAFE_INTEGER;
    const done = known
      ? `${Math.round((c.downloadedBytes / c.length) * 100)}%`
      : formatBytes(c.downloadedBytes);
    const retries = c.retries > 0 ? `  retries ${c.retries}` : '';
    console.log(`  chunk ${c.id}  ${c.status}/${c.quality}  ${done}${retries}`);
  }
  for (const issue of d.recentIssues) {
    console.log(`  ${new Date(issue.timestamp).toISOString()}  ${issue.level}  ${issue.message}`);
  }
}

export async function confirm(question: string, json: boolean): Promise<boolean> {
  if (json || !process.stdin.isTTY || !process.stdout.isTTY) {
    throw new DxError('confirmation_required', question, 'Add --force to do it without asking');
  }
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  return new Promise((resolve) => {
    rl.once('close', () => resolve(false));
    rl.question(`${question} Continue? [y/N] `, (answer) => {
      resolve(/^y(es)?$/i.test(answer.trim()));
      rl.close();
    });
  });
}
