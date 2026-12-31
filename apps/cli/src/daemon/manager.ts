import {
  createDownloadX,
  probeUrl,
  type Download,
  type DownloadOptions,
  type DownloadX,
  type ProbeResult,
} from '@downloadx/core';

import type { DownloadDetails, DownloadInfo, IpcEvent, Targets } from '../ipc.ts';
import { DxError } from '../shared/errors.ts';
import {
  DOWNLOAD_SETTINGS,

  parseSetting,
  resolveSetting,
} from '../shared/settings.ts';
import { readGlobalSettings, saveConfig, type DaemonConfig } from './config.ts';
import { createNodeIo } from './io.ts';

/** Metadata key that links a stream of an HLS master playlist to its playlist. */
const STREAM_OF = 'streamOf';
const WAIT_POLL_MS = 100;

type EventSink = (event: IpcEvent) => void;

/** Wraps the core manager with what the command line needs on top of it. */
export class DaemonManager {
  private readonly sinks = new Set<EventSink>();
  /** Started downloads that wait for a free `maxParallel` slot. */
  private readonly queued = new Set<string>();
  /** Ids seen so far; anything else was registered by the core itself. */
  private readonly known = new Set<string>();

  private constructor(private readonly dx: DownloadX) {
    for (const d of dx.list()) this.known.add(d.id);
    this.relayEvents();
  }

  static async create(config: DaemonConfig): Promise<DaemonManager> {
    return new DaemonManager(await createDownloadX({ ...config, io: createNodeIo() }));
  }

  // ---- lookup --------------------------------------------------------------

  /** Finds a download by id, 1-based index (`2`, `#2`) or unique id prefix. */
  find(ref: string): Download {
    const all = this.dx.list();
    const exact = all.find((d) => d.id === ref);
    if (exact !== undefined) return exact;
    const index = /^#?(\d+)$/.exec(ref);
    const byIndex = index === null ? undefined : all[Number(index[1]) - 1];
    if (byIndex !== undefined) return byIndex;
    const matches = ref === '' || ref.startsWith('#') ? [] : all.filter((d) => d.id.startsWith(ref));
    if (matches.length > 1) {
      throw new DxError('not_found', `'${ref}' matches ${matches.length} downloads`, 'Use more characters of the id');
    }
    if (matches[0] === undefined) {
      throw new DxError('not_found', `No download matching '${ref}'`, "Run 'downloadx list' to see them");
    }
    return matches[0];
  }

  select(targets: Targets): Download[] {
    if (targets === 'all') return this.dx.list();
    return [...new Set(targets.map((ref) => this.find(ref)))];
  }

  info(d: Download, all: Download[] = this.dx.list()): DownloadInfo {
    const { chunks: _c, recentIssues: _r, targetPath: _t, ...rest } = d.describe();
    const streams = all.flatMap((s, i) =>
      s.meta.metadata?.[STREAM_OF] === d.id
        ? [{ index: i + 1, id: s.id, filename: s.meta.filename }]
        : [],
    );
    return {
      index: all.indexOf(d) + 1,
      ...rest,
      // Before the first contact with the server the core only has a placeholder.
      filename: d.meta.filename ?? d.probe?.filename ?? null,
      state: this.queued.has(d.id) ? 'queued' : rest.state,
      filePath: streams.length > 0 ? null : d.targetFilePath,
      ...(streams.length > 0 ? { streams } : {}),
    };
  }

  infos(downloads: Download[] = this.dx.list()): DownloadInfo[] {
    const all = this.dx.list();
    return downloads.map((d) => this.info(d, all));
  }

  details(ref: string): DownloadDetails {
    const d = this.find(ref);
    const { chunks, recentIssues } = d.describe();
    return { ...this.info(d), chunks, recentIssues };
  }

  get activeCount(): number {
    return this.dx.list().filter((d) => this.isActive(d)).length;
  }

  private isActive(d: Download): boolean {
    return d.isRunning || this.queued.has(d.id);
  }

  // ---- commands ------------------------------------------------------------

  async add(
    url: string,
    settings: Record<string, string>,
    opts: { id?: string; start: boolean },
  ): Promise<{ created: boolean; download: DownloadInfo }> {
    assertHttpUrl(url);
    if (opts.id !== undefined) assertId(opts.id);
    const options = parseOptions(settings);
    const before = new Set(this.dx.list());
    const d = await this.dx.addUrl(url, {
      ...options,
      ...(opts.id === undefined ? {} : { id: opts.id }),
    });
    const created = !before.has(d);
    if (!created && d.url !== url) {
      throw new DxError('invalid_value', `The id '${d.id}' belongs to another download`, 'Choose another --id');
    }
    if (created) {
      this.known.add(d.id);
      this.emit({ event: 'added', downloadId: d.id });
    }
    if (opts.start) this.start(d);
    return { created, download: this.info(d) };
  }

  probe(url: string, headers: Record<string, string>): Promise<ProbeResult> {
    assertHttpUrl(url);
    return probeUrl({
      fetch: this.dx.io.fetch,
      url,
      headers: { ...this.dx.headers, ...headers },
      timeoutMs: this.dx.requestTimeout,
    });
  }

  resume(targets: Targets): DownloadInfo[] {
    const downloads = this.select(targets);
    for (const d of downloads) this.start(d);
    return this.infos(downloads);
  }

  async pause(targets: Targets): Promise<DownloadInfo[]> {
    return this.stop(this.select(targets), (d) => d.pause());
  }

  async cancel(targets: Targets): Promise<DownloadInfo[]> {
    return this.stop(this.select(targets), (d) => d.cancel());
  }

  /** Downloads everything again; settings, notes and list position are kept. */
  async restart(targets: Targets): Promise<DownloadInfo[]> {
    const fresh = await Promise.all(
      this.select(targets).map(async (old) => {
        const { meta } = old;
        const options = optionsFromMeta(old);
        this.queued.delete(old.id);
        await this.dx.clear(old.id);
        const d = await this.dx.addUrl(old.url, options);
        // `list` sorts by this, and indexes must not shift under the user.
        Object.assign(d.meta, { addedAt: meta.addedAt });
        await d.persist();
        return d;
      }),
    );
    for (const d of fresh) this.start(d);
    return this.infos(fresh);
  }

  /** Returns what was removed. Finished files are left alone. */
  async clear(targets: Targets): Promise<DownloadInfo[]> {
    const downloads = this.select(targets);
    const removed = this.infos(downloads);
    await Promise.all(
      downloads.map(async (d) => {
        this.queued.delete(d.id);
        await this.dx.clear(d.id);
        this.known.delete(d.id);
        this.emit({ event: 'removed', downloadId: d.id });
      }),
    );
    return removed;
  }

  /** Waits until all targets have ended, `timeoutMs` passed (0 = never) or `signal` fired. */
  async wait(
    targets: Targets,
    timeoutMs: number,
    signal: AbortSignal,
  ): Promise<{ timedOut: boolean; downloads: DownloadInfo[] }> {
    const downloads = this.select(targets);
    const deadline = timeoutMs > 0 ? Date.now() + timeoutMs : Infinity;
    const registered = (d: Download): boolean => this.dx.get(d.id) === d;
    while (downloads.some((d) => registered(d) && this.isActive(d))) {
      if (signal.aborted) break;
      if (Date.now() >= deadline) {
        return { timedOut: true, downloads: this.infos(downloads.filter(registered)) };
      }
      await new Promise((r) => setTimeout(r, WAIT_POLL_MS));
    }
    return { timedOut: false, downloads: this.infos(downloads.filter(registered)) };
  }

  /** Pauses everything, so the state on disk is complete before the process exits. */
  async shutdown(): Promise<number> {
    const all = this.dx.list();
    await this.stop(all, (d) => d.pause());
    await Promise.all(all.map((d) => d.persist().catch(() => undefined)));
    return all.filter((d) => d.state !== 'completed').length;
  }

  // ---- settings ------------------------------------------------------------

  async set(
    key: string,
    raw: string,
    opts: { target?: string; override: boolean },
  ): Promise<{ key: string; value: unknown }> {
    if (opts.target !== undefined) {
      const d = this.find(opts.target);
      const { def, subKey } = resolveSetting(key, 'download');
      def.setLocal?.(d, parseSetting(def, raw, subKey) as never);
      await d.persist();
      return { key: def.name, value: def.getLocal?.(d) };
    }
    const { def, subKey } = resolveSetting(key, 'global');
    if (opts.override && (def.scope !== 'both' || def.type === 'map')) {
      throw new DxError('usage', `--override does not apply to '${def.name}'`);
    }
    let value = parseSetting(def, raw, subKey);
    if (value === null && def.name === 'maxParallel') value = 3;
    if (value === null && def.name === 'targetPath') {
      throw new DxError('invalid_value', 'The global targetPath cannot be empty');
    }
    def.setGlobal?.(this.dx, value as never, opts.override);
    await saveConfig(this.dx);
    return { key: def.name, value: def.getGlobal?.(this.dx) };
  }

  get(key?: string, target?: string): Record<string, unknown> {
    if (target !== undefined) {
      const d = this.find(target);
      const defs = key === undefined ? DOWNLOAD_SETTINGS : [resolveSetting(key, 'download').def];
      return Object.fromEntries(defs.map((s) => [s.name, s.getLocal?.(d)]));
    }
    if (key === undefined) return readGlobalSettings(this.dx);
    const { def } = resolveSetting(key, 'global');
    return { [def.name]: def.getGlobal?.(this.dx) };
  }

  // ---- events --------------------------------------------------------------

  subscribe(sink: EventSink): () => void {
    this.sinks.add(sink);
    return () => this.sinks.delete(sink);
  }

  private emit(event: IpcEvent): void {
    for (const sink of this.sinks) sink(event);
  }

  private relayEvents(): void {
    const { emitter } = this.dx;
    emitter.on('stateChange', (p) => {
      if (p.current === 'probing') this.queued.delete(p.downloadId);
      if (p.current === 'completed') this.adoptStreams(p.downloadId);
      this.emit({ event: 'stateChange', ...p });
    });
    emitter.on('error', ({ error, ...p }) => {
      this.emit({ event: 'error', ...p, message: error.message });
    });
    emitter.on('progress', (p) => this.emit({ event: 'progress', ...p }));
    emitter.on('completed', (p) => this.emit({ event: 'completed', ...p }));
    emitter.on('log', (p) => this.emit({ event: 'log', ...p }));
    emitter.on('chunkProgress', (p) => this.emit({ event: 'chunkProgress', ...p }));
    emitter.on('chunkLifecycle', (p) => this.emit({ event: 'chunkLifecycle', ...p }));
    emitter.on('chunkSplit', (p) => this.emit({ event: 'chunkSplit', ...p }));
    emitter.on('chunkQuality', (p) => this.emit({ event: 'chunkQuality', ...p }));
  }

  /** A master playlist "completes" by registering one download per quality. */
  private adoptStreams(parentId: string): void {
    for (const d of this.dx.list()) {
      if (this.known.has(d.id)) continue;
      this.known.add(d.id);
      d.setMetadata({ [STREAM_OF]: parentId });
      this.emit({ event: 'added', downloadId: d.id });
    }
  }

  // ---- running -------------------------------------------------------------

  /** Goes through the core queue, which is what enforces `maxParallel`. */
  private start(d: Download): void {
    if (d.state === 'completed') return;
    // Before start(): a free slot makes it run, and leave the queue, right away.
    if (!d.isRunning || d.isStopping) this.queued.add(d.id);
    void this.dx.start(d.id);
  }

  private async stop(
    downloads: Download[],
    halt: (d: Download) => void,
  ): Promise<DownloadInfo[]> {
    // Queued ones first: a slot freed by the others must not start them.
    for (const d of downloads) {
      this.queued.delete(d.id);
      if (!d.isRunning) this.dx.pause(d.id);
    }
    for (const d of downloads) {
      halt(d);
      this.dx.pause(d.id);
    }
    await Promise.all(downloads.map((d) => d.whenIdle().catch(() => undefined)));
    return this.infos(downloads.filter((d) => this.dx.get(d.id) === d));
  }
}

function assertHttpUrl(url: string): void {
  if (URL.canParse(url) && /^https?:$/.test(new URL(url).protocol)) return;
  throw new DxError('invalid_value', `'${url}' is not an http(s) URL`);
}

/** The id becomes part of file names and must not look like a list index. */
function assertId(id: string): void {
  if (/^\w[\w.-]{0,63}$/.test(id) && !/^\d+$/.test(id) && id !== 'all') return;
  throw new DxError(
    'invalid_value',
    `'${id}' cannot be used as an id`,
    'Use letters, digits, ".", "_" and "-"; not only digits',
  );
}

function parseOptions(settings: Record<string, string>): DownloadOptions {
  const options: Record<string, unknown> = {};
  for (const [key, raw] of Object.entries(settings)) {
    const { def, subKey } = resolveSetting(key, 'download');
    const value = parseSetting(def, raw, subKey);
    // Nothing to clear on a new download: null means "use the global value".
    if (value === null) continue;
    if (def.type !== 'map') {
      options[def.name] = value;
      continue;
    }
    const entries = Object.entries(value as Record<string, string | null>);
    options[def.name] = {
      ...(options[def.name] as Record<string, string> | undefined),
      ...Object.fromEntries(entries.filter(([, v]) => v !== null)),
    };
  }
  return options;
}

function optionsFromMeta(d: Download): DownloadOptions {
  const { meta } = d;
  const values: Partial<Record<keyof DownloadOptions, unknown>> = {
    id: d.id,
    filename: meta.filename,
    targetPath: meta.targetPath,
    chunkMode: meta.chunkMode,
    targetChunkCount: meta.targetChunkCount,
    speedLimit: meta.speedLimit,
    minChunkSize: meta.minChunkSize,
    journal: meta.journal,
    maxRetries: meta.maxRetries,
    retryDelay: meta.retryDelay,
    retryBackoff: meta.retryBackoff,
    headers: meta.headers,
    description: meta.description,
    metadata: meta.metadata,
  };
  return Object.fromEntries(Object.entries(values).filter(([, v]) => v !== null));
}
