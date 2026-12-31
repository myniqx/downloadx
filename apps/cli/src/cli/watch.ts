import { EVENT_NAMES, type DownloadInfo, type IpcEvent } from '../ipc.ts';
import { DxError } from '../shared/errors.ts';
import { formatBytes, formatDuration } from '../shared/format.ts';
import { openWatchStream, request } from './client.ts';
import type { Context } from './commands.ts';
import { displayName, paint, paintState, type Color } from './output.ts';

const CLEAR_SCREEN = '\x1b[2J\x1b[H';
const HIDE_CURSOR = '\x1b[?25l';
const SHOW_CURSOR = '\x1b[?25h';
const RENDER_INTERVAL_MS = 200;

const CHUNK_COLORS: readonly Color[] = [
  'cyan',
  'yellow',
  'magenta',
  'green',
  'blue',
  'brightRed',
  'brightCyan',
  'brightYellow',
];

interface ChunkView {
  offset: number;
  length: number;
  downloadedBytes: number;
  speed: number;
  quality: string;
  color: Color;
}

interface DownloadView {
  info: DownloadInfo;
  chunks: Map<string, ChunkView>;
  colorSeq: number;
}

export async function runWatch(ctx: Context & { ids: string[] | null }): Promise<void> {
  const { args, json } = ctx;
  const watched = ctx.ids === null ? null : new Set(ctx.ids);
  const wanted = (event: IpcEvent): boolean => watched === null || watched.has(event.downloadId);

  if (json) {
    const names = args.value('events')?.split(',').map((n) => n.trim());
    const unknown = names?.find((n) => !(EVENT_NAMES as readonly string[]).includes(n));
    if (unknown !== undefined) {
      throw new DxError('invalid_value', `Unknown event '${unknown}'`, `Valid: ${EVENT_NAMES.join(', ')}`);
    }
    return stream((event) => {
      if (wanted(event) && names?.includes(event.event) !== false) console.log(JSON.stringify(event));
    });
  }
  if (args.has('events')) throw new DxError('usage', '--events needs --json');
  if (args.has('simple') || !process.stdout.isTTY) {
    return stream((event) => {
      const line = wanted(event) ? simpleLine(event) : null;
      if (line !== null) console.log(`[${event.downloadId.slice(0, 8)}] ${line}`);
    });
  }
  return fullScreen(watched, wanted);
}

/** Resolves on Ctrl+C; fails when the daemon goes away. */
function stream(onEvent: (event: IpcEvent) => void): Promise<void> {
  return new Promise((resolve, reject) => {
    const close = openWatchStream(onEvent, () => reject(new DxError('error', 'The daemon was stopped')));
    process.once('SIGINT', () => {
      close();
      resolve();
    });
  });
}

function simpleLine(event: IpcEvent): string | null {
  switch (event.event) {
    case 'progress':
      return `${event.percent?.toFixed(1) ?? '?'}% @ ${formatBytes(event.totalSpeed)}/s`;
    case 'completed':
      return `Completed: ${event.filename} (${formatBytes(event.totalBytes)})`;
    case 'stateChange':
      return `${event.previous} → ${event.current}`;
    case 'error':
      return `Error: ${event.message}`;
    case 'added':
      return 'Added';
    case 'removed':
      return 'Removed';
    default:
      return null;
  }
}

async function fullScreen(
  watched: Set<string> | null,
  wanted: (event: IpcEvent) => boolean,
): Promise<void> {
  const views = new Map<string, DownloadView>();
  // Progress comes with the events; states like `queued` only with the list.
  const refresh = async (): Promise<void> => {
    const list = await request('list', {});
    const current = list.filter((d) => watched === null || watched.has(d.id));
    const alive = new Set(current.map((d) => d.id));
    for (const id of views.keys()) if (!alive.has(id)) views.delete(id);
    for (const info of current) {
      const view = views.get(info.id);
      if (view === undefined) views.set(info.id, { info, chunks: new Map(), colorSeq: 0 });
      else view.info = info;
    }
  };
  await refresh();

  const draw = (): void => {
    process.stdout.write(render([...views.values()], process.stdout.columns ?? 80));
  };
  process.stdout.write(HIDE_CURSOR);
  process.stdout.on('resize', draw);
  draw();
  const timer = setInterval(draw, RENDER_INTERVAL_MS);
  try {
    await stream((event) => {
      if (!wanted(event)) return;
      if (event.event === 'added' || event.event === 'removed' || event.event === 'stateChange') {
        void refresh().catch(() => undefined);
      }
      const view = views.get(event.downloadId);
      if (view !== undefined) applyEvent(view, event);
    });
  } finally {
    clearInterval(timer);
    process.stdout.off('resize', draw);
    process.stdout.write(`${SHOW_CURSOR}\n`);
  }
}

function applyEvent(view: DownloadView, event: IpcEvent): void {
  switch (event.event) {
    case 'progress':
      Object.assign(view.info, {
        downloadedBytes: event.downloadedBytes,
        totalBytes: event.totalBytes,
        totalSpeedBps: event.totalSpeed,
        percent: event.percent,
        etaMs: event.etaMs,
        ...(event.hlsTotalSegments === undefined
          ? {}
          : { hlsSegmentsDone: event.hlsSegmentsDone, hlsTotalSegments: event.hlsTotalSegments }),
      });
      break;
    case 'chunkProgress':
      view.chunks.set(event.chunkId, {
        offset: event.offset,
        length: event.length,
        downloadedBytes: event.downloadedBytes,
        speed: event.windowedSpeed,
        quality: event.quality,
        color:
          view.chunks.get(event.chunkId)?.color ??
          CHUNK_COLORS[view.colorSeq++ % CHUNK_COLORS.length]!,
      });
      break;
    case 'chunkLifecycle':
      if (event.status === 'completed' || event.status === 'reassigned') {
        view.chunks.delete(event.chunkId);
      }
      break;
    case 'stateChange':
      if (event.current !== 'downloading') view.chunks.clear();
      break;
    default:
      break;
  }
}

function render(views: DownloadView[], width: number): string {
  const lines = [`${CLEAR_SCREEN}${paint('bold', 'downloadx watch')}  ${new Date().toLocaleTimeString()}`, ''];
  if (views.length === 0) lines.push(paint('gray', 'No downloads.'));
  for (const view of views) {
    const { info } = view;
    lines.push(`#${info.index}  ${paint('bold', displayName(info))}  ${paintState(info.state)}`);
    const segments =
      info.hlsTotalSegments === undefined
        ? ''
        : `  ${info.hlsSegmentsDone} / ${info.hlsTotalSegments} segments`;
    const percent = info.percent === null ? '' : `${info.percent.toFixed(1)}%`;
    const size = `${formatBytes(info.downloadedBytes)} / ${formatBytes(info.totalBytes)}`;
    const live =
      info.state === 'downloading'
        ? `  ↓ ${formatBytes(info.totalSpeedBps)}/s  ETA ${formatDuration(info.etaMs)}`
        : '';
    lines.push(`  ${percent.padStart(6)}  ${size}${segments}${live}`);
    if (info.errorMessage !== null) lines.push(`  ${paint('red', info.errorMessage)}`);
    if (info.state === 'downloading') {
      lines.push(`  [${bar(view, Math.max(20, width - 4))}]`);
      const legend = [...view.chunks.values()].slice(0, 16).map((c, i) => {
        const quality = c.quality === 'good' ? '' : ` (${c.quality})`;
        return `${paint(c.color, '█')} c${i + 1} ${formatBytes(c.speed)}/s${quality}`;
      });
      if (legend.length > 0) lines.push(`  ${legend.join('  ')}`);
    }
    lines.push('');
  }
  lines.push(paint('gray', 'Ctrl+C closes this view; downloads continue in the background'));
  return lines.join('\n');
}

function bar({ info, chunks }: DownloadView, width: number): string {
  // Segment chunks all start at offset 0, so only the total can be drawn.
  if (info.hlsTotalSegments !== undefined || info.totalBytes === null) {
    const filled = Math.min(width, Math.round(((info.percent ?? 0) / 100) * width));
    return paint('magenta', '█'.repeat(filled)) + paint('gray', '░'.repeat(width - filled));
  }
  const total = info.totalBytes;
  const cell = (bytes: number): number => Math.floor((bytes / total) * width);
  // Finished chunks are no longer reported; whatever has no chunk is done.
  const cells = Array.from({ length: width }, () => (chunks.size === 0 ? '·' : paint('green', '█')));
  for (const c of chunks.values()) {
    const end = Math.min(cell(c.offset + c.length), width);
    for (let i = cell(c.offset); i < end; i += 1) {
      cells[i] = paint(c.color, i < cell(c.offset + c.downloadedBytes) ? '█' : '░');
    }
  }
  return cells.join('');
}
