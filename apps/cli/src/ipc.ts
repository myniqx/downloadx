import type { Socket } from 'node:net';

import type {
  ChunkLifecyclePayload,
  ChunkProgressPayload,
  ChunkSplitPayload,
  DownloadCompletedPayload,
  DownloadDescription,
  DownloadErrorPayload,
  DownloadEventMap,
  DownloadProgressPayload,
  DownloadState,
  DownloadStatePayload,
  ProbeResult,
} from '@downloadx/core';

import { IPC_DELIMITER } from './constants.ts';
import type { ErrorCode } from './shared/errors.ts';

// ---------------------------------------------------------------------------
// Data
// ---------------------------------------------------------------------------

/** One download as the CLI reports it. */
export interface DownloadInfo extends Omit<
  DownloadDescription,
  'state' | 'chunks' | 'recentIssues' | 'targetPath'
> {
  /** 1-based position in `list`; accepted wherever a download is expected. */
  index: number;
  /** Core state, plus `queued` while waiting for a free `maxParallel` slot. */
  state: DownloadState | 'queued';
  /** Absolute path of the finished file; null for a playlist that was split up. */
  filePath: string | null;
  /** Qualities registered from an HLS master playlist. Each one is a download. */
  streams?: Array<{ index: number; id: string; filename: string | null }>;
}

export interface DownloadDetails
  extends DownloadInfo, Pick<DownloadDescription, 'chunks' | 'recentIssues'> {}

export interface DaemonInfo {
  version: string;
  /** This and the rest are missing from daemons before 0.4. */
  pid?: number;
  uptimeMs: number;
  dataDir: string;
  cacheDir: string;
  configFile: string;
  logFile: string;
  downloads: number;
  active: number;
}

export interface LogLine {
  timestamp: number;
  level: 'info' | 'warn' | 'error';
  message: string;
}

// ---------------------------------------------------------------------------
// Commands: request parameters and result of each one
// ---------------------------------------------------------------------------

/** Downloads a command works on; `'all'` or a list of indexes, ids, id prefixes. */
export type Targets = 'all' | string[];

export interface Commands {
  ping: { req: object; res: DaemonInfo };
  add: {
    req: { url: string; id?: string; start: boolean; settings: Record<string, string> };
    res: { created: boolean; download: DownloadInfo };
  };
  probe: { req: { url: string; headers: Record<string, string> }; res: ProbeResult };
  list: { req: object; res: DownloadInfo[] };
  /** Looks downloads up without changing them. */
  find: { req: { targets: Targets }; res: DownloadInfo[] };
  status: { req: { target: string }; res: DownloadDetails };
  logs: { req: { target: string }; res: LogLine[] };
  pause: { req: { targets: Targets }; res: DownloadInfo[] };
  resume: { req: { targets: Targets }; res: DownloadInfo[] };
  restart: { req: { targets: Targets }; res: DownloadInfo[] };
  cancel: { req: { targets: Targets }; res: DownloadInfo[] };
  clear: { req: { targets: Targets }; res: DownloadInfo[] };
  /** Answers once none of the downloads is running or queued any more. */
  wait: {
    req: { targets: Targets; timeoutMs: number };
    res: { timedOut: boolean; downloads: DownloadInfo[] };
  };
  watch: { req: object; res: null };
  set: {
    req: { key: string; value: string; target?: string; override: boolean };
    res: { key: string; value: unknown };
  };
  get: { req: { key?: string; target?: string }; res: Record<string, unknown> };
  /** Resolves to the number of unfinished downloads that were left behind. */
  shutdown: { req: object; res: { unfinished: number } };
}

export type CommandName = keyof Commands;
export type IpcRequest = { [K in CommandName]: { cmd: K } & Commands[K]['req'] }[CommandName];

export type IpcResponse<T = unknown> =
  | { ok: true; data: T }
  // `error` stays a plain string: that is what clients before 0.4 print.
  | { ok: false; error: string; code: ErrorCode; hint?: string | undefined };

// ---------------------------------------------------------------------------
// Events (pushed to watch subscribers)
// ---------------------------------------------------------------------------

export type IpcEvent =
  | ({ event: 'added' } & { downloadId: string })
  | ({ event: 'removed' } & { downloadId: string })
  | ({ event: 'progress' } & DownloadProgressPayload)
  | ({ event: 'stateChange' } & DownloadStatePayload)
  | ({ event: 'completed' } & DownloadCompletedPayload)
  | ({ event: 'error'; message: string } & Omit<DownloadErrorPayload, 'error'>)
  | ({ event: 'log' } & DownloadEventMap['log'])
  | ({ event: 'chunkProgress' } & ChunkProgressPayload)
  | ({ event: 'chunkLifecycle' } & ChunkLifecyclePayload)
  | ({ event: 'chunkSplit' } & ChunkSplitPayload)
  | ({ event: 'chunkQuality' } & ChunkProgressPayload);

export const EVENT_NAMES = [
  'added',
  'removed',
  'progress',
  'stateChange',
  'completed',
  'error',
  'log',
  'chunkProgress',
  'chunkLifecycle',
  'chunkSplit',
  'chunkQuality',
] as const satisfies readonly IpcEvent['event'][];

// ---------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------

export function writeMessage(socket: Socket, message: object): void {
  if (socket.writable) socket.write(JSON.stringify(message) + IPC_DELIMITER);
}

export function readMessages(socket: Socket, onLine: (line: string) => void): void {
  // Decode on the stream: a character may be split between two packets.
  socket.setEncoding('utf8');
  let buffer = '';
  socket.on('data', (chunk) => {
    buffer += String(chunk);
    const lines = buffer.split(IPC_DELIMITER);
    buffer = lines.pop() ?? '';
    for (const line of lines) if (line.trim() !== '') onLine(line);
  });
}
