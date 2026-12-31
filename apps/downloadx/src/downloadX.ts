import { DEFAULT_CONFIG } from './constants.js';
import { Download } from './download.js';
import { TypedEventEmitter } from './events.js';
import { listMetaFiles, loadLogs } from './meta.js';
import { Throttle } from './throttle.js';
import type {
  ChunkMode,
  DlxContext,
  DownloadDescription,
  DownloadEventMap,
  DownloadEventName,
  DownloadOptions,
  DownloadXConfig,
  LogEntry,
} from './types.js';

const RELAYED_EVENTS: readonly DownloadEventName[] = [
  'progress',
  'chunkProgress',
  'chunkLifecycle',
  'chunkSplit',
  'chunkQuality',
  'stateChange',
  'error',
  'completed',
  'log',
];

export class DownloadX implements DlxContext {
  readonly emitter = new TypedEventEmitter<DownloadEventMap>();

  private readonly downloads = new Map<string, Download>();
  private readonly unrelay = new Map<string, () => void>();
  private readonly queue: Download[] = [];
  private _maxParallel: number;
  private _targetPath: string;
  private _cachePath: string;
  private readonly baseConfig: DownloadXConfig;
  /**
   * Manager-wide bandwidth cap shared by ALL downloads (capacity 0 =
   * unlimited). Per-download `speedLimit` still applies on top.
   */
  private readonly _sharedThrottle: Throttle;
  /** Removals in progress; re-adding the same id waits for them. */
  private readonly clearing = new Map<string, Promise<void>>();
  /** Running downloads whose end will wake up the queue. */
  private readonly watched = new Set<Download>();

  constructor(config: DownloadXConfig) {
    // Setters change these values, so don't write into the caller's objects.
    this.baseConfig = { ...config, headers: { ...config.headers } };
    this._sharedThrottle = new Throttle(config.speedLimit ?? DEFAULT_CONFIG.speedLimit);
    this._maxParallel = config.maxParallel ?? DEFAULT_CONFIG.maxParallel;
    this._targetPath = config.targetPath;
    this._cachePath = config.cachePath ?? config.targetPath;
  }

  /**
   * Scans `cachePath` for persisted meta files and rebuilds the in-memory
   * download list. Called by {@link createDownloadX}; safe to invoke multiple
   * times — only metas whose id isn't already registered are added.
   */
  async restoreFromCache(): Promise<void> {
    const metas = await listMetaFiles(this.baseConfig.io, this._cachePath);
    for (const meta of metas) {
      if (this.downloads.has(meta.id)) continue;
      const logs = await loadLogs(this.baseConfig.io, { dir: this._cachePath, id: meta.id });
      const download = Download.fromMeta(meta, this, logs);
      const unrelay = download.emitter.pipeTo(this.emitter, RELAYED_EVENTS);
      this.downloads.set(meta.id, download);
      this.unrelay.set(meta.id, unrelay);
    }
  }

  /**
   * Register a new download. Returns the {@link Download} handle for imperative
   * control. Pass `autoStart: true` in options to begin immediately; otherwise
   * call `start()` on the handle or `DownloadX.start(id)`.
   *
   * Persists an early meta sidecar so the download survives a restart even if
   * it never reached the probe stage.
   */
  async addUrl(url: string, options: DownloadOptions = {}): Promise<Download> {
    let id = options.id ?? hashUrl(url);
    await this.clearing.get(id);
    let existing = this.downloads.get(id);
    // The id may belong to a download that has moved on to another address.
    while (options.id === undefined && existing !== undefined && existing.url !== url) {
      id = hashUrl(id);
      await this.clearing.get(id);
      existing = this.downloads.get(id);
    }
    if (existing) return existing;
    const download = new Download(id, url, options, this);
    const unrelay = download.emitter.pipeTo(this.emitter, RELAYED_EVENTS);
    this.downloads.set(id, download);
    this.unrelay.set(id, unrelay);

    await download.persist();

    // TODO: add cli global config autoStart...
    if (options.autoStart === true) {
      void this.start(id);
    }
    return download;
  }

  /** Begin a single download (honours maxParallel — queues if capacity is full). */
  async start(id?: string): Promise<void> {
    if (id === undefined) {
      for (const d of this.downloads.values()) this.enqueue(d);
    } else {
      const d = this.downloads.get(id);
      if (d === undefined) throw new Error(`DownloadX: unknown id ${id}`);
      this.enqueue(d);
    }
    this.pump();
  }

  /** Ids of the downloads waiting for a free slot, next one first. */
  get queued(): string[] {
    return this.queue.map((d) => d.id);
  }

  /**
   * Move a waiting download to `position` in the queue, 0 being next. Returns
   * false when it isn't waiting.
   */
  moveInQueue(id: string, position: number): boolean {
    const from = this.queue.findIndex((d) => d.id === id);
    if (from === -1) return false;
    const [download] = this.queue.splice(from, 1);
    const to = Math.min(Math.max(position, 0), this.queue.length);
    this.queue.splice(to, 0, download!);
    return true;
  }

  /** Pause one (or all, when `id` omitted) downloads. */
  pause(id?: string): void {
    if (id === undefined) {
      this.queue.length = 0;
      for (const d of this.downloads.values()) d.pause();
      return;
    }
    const d = this.downloads.get(id);
    if (d === undefined) return;
    d.pause();
    this.dequeue(d);
  }

  /**
   * Cancel and delete the part file, meta sidecar, and journal for one (or
   * all) downloads. Works on completed downloads too — that's how the caller
   * removes a finished entry from the list.
   */
  async clear(id?: string): Promise<void> {
    if (id === undefined) {
      // Empty the queue first, or finishing runs would launch what's in it.
      this.queue.length = 0;
      await Promise.all(Array.from(this.downloads.keys()).map((key) => this.remove(key)));
      return;
    }
    await (this.clearing.get(id) ?? this.remove(id));
  }

  private remove(id: string): Promise<void> {
    const download = this.downloads.get(id);
    if (download === undefined) return Promise.resolve();
    this.downloads.delete(id);
    this.dequeue(download);
    const unrelay = this.unrelay.get(id);
    this.unrelay.delete(id);
    const removal = download.clear().finally(() => {
      unrelay?.();
      this.clearing.delete(id);
    });
    this.clearing.set(id, removal);
    return removal;
  }

  get(id: string): Download | undefined {
    return this.downloads.get(id);
  }

  list(): Download[] {
    return Array.from(this.downloads.values()).sort((a, b) => a.meta.addedAt - b.meta.addedAt);
  }

  /** Compact status reports for every registered download. */
  describeAll(): DownloadDescription[] {
    return this.list().map((d) => d.describe());
  }

  /** Manager-wide bandwidth cap in bytes/sec shared by all downloads. 0 = unlimited. */
  setSpeedLimit(bytesPerSec: number | null): void {
    this._sharedThrottle.setCapacity(bytesPerSec ?? DEFAULT_CONFIG.speedLimit);
  }

  get speedLimit(): number {
    return this._sharedThrottle.capacityBytesPerSec;
  }

  setMaxParallel(n: number): void {
    if (n < 1) throw new Error('maxParallel must be >= 1');
    this._maxParallel = n;
    this.pump();
  }

  get maxParallel(): number {
    return this._maxParallel;
  }

  setTargetPath(path: string): void {
    this._targetPath = path;
  }

  get targetPath(): string {
    return this._targetPath;
  }

  get cachePath(): string {
    return this._cachePath;
  }

  /** Upper bound on live chunks per download; takes effect on the next split decision.
   *  Only updates downloads that still carry the old global value; pass `override` to force all. */
  setTargetChunkCount(n: number | null, override = false): void {
    const effective = n ?? DEFAULT_CONFIG.targetChunkCount;
    const old = this.baseConfig.targetChunkCount ?? DEFAULT_CONFIG.targetChunkCount;
    this.baseConfig.targetChunkCount = effective;
    for (const dl of this.downloads.values()) {
      if (override || dl.targetChunkCount === old) dl.setTargetChunkCount(effective);
    }
  }

  get targetChunkCount(): number {
    return this.baseConfig.targetChunkCount ?? DEFAULT_CONFIG.targetChunkCount;
  }

  /** Minimum bytes remaining before a chunk can be split; takes effect on the next split decision.
   *  Only updates downloads that still carry the old global value; pass `override` to force all. */
  setMinChunkSize(bytes: number | null, override = false): void {
    const effective = bytes ?? DEFAULT_CONFIG.minChunkSize;
    const old = this.baseConfig.minChunkSize ?? DEFAULT_CONFIG.minChunkSize;
    this.baseConfig.minChunkSize = effective;
    for (const dl of this.downloads.values()) {
      if (override || dl.minChunkSize === old) dl.setMinChunkSize(effective);
    }
  }

  get minChunkSize(): number {
    return this.baseConfig.minChunkSize ?? DEFAULT_CONFIG.minChunkSize;
  }

  /** Toggle NDJSON journal writing; takes effect on the next diagnostic event.
   *  Only updates downloads that still carry the old global value; pass `override` to force all. */
  setJournal(enabled: boolean | null, override = false): void {
    const effective = enabled ?? false;
    const old = this.baseConfig.journal ?? false;
    this.baseConfig.journal = effective;
    for (const dl of this.downloads.values()) {
      if (override || dl.journal === old) dl.setJournal(effective);
    }
  }

  get journal(): boolean {
    return this.baseConfig.journal ?? false;
  }

  get io() {
    return this.baseConfig.io;
  }

  get headers(): Record<string, string> {
    return this.baseConfig.headers ?? {};
  }

  /**
   * Merge HTTP headers into the global headers config.
   * null values remove that header key. Pass null to clear all global headers.
   */
  setHeaders(patch: Record<string, string | null> | null): void {
    if (patch === null) {
      this.baseConfig.headers = {};
      return;
    }
    const current = { ...this.baseConfig.headers };
    for (const [k, v] of Object.entries(patch)) {
      if (v === null) delete current[k];
      else current[k] = v;
    }
    this.baseConfig.headers = current;
  }

  /** Chunking strategy for downloads without their own `chunkMode`. */
  get chunkMode(): ChunkMode {
    return this.baseConfig.chunkMode ?? DEFAULT_CONFIG.chunkMode;
  }

  /** Chunking strategy; `single` stops further splits. `null` restores the default.
   *  Downloads with their own value keep it unless `override` is set. */
  setChunkMode(value: ChunkMode | null, override = false): void {
    this.baseConfig.chunkMode = value ?? DEFAULT_CONFIG.chunkMode;
    if (override) for (const dl of this.downloads.values()) dl.setChunkMode(null);
  }

  /** Retries per request before it fails; takes effect on the next failure. `null` restores the default.
   *  Downloads with their own value keep it unless `override` is set. */
  setMaxRetries(value: number | null, override = false): void {
    this.baseConfig.maxRetries = value ?? DEFAULT_CONFIG.maxRetries;
    if (override) for (const dl of this.downloads.values()) dl.setMaxRetries(null);
  }

  /** Base delay (ms) between retries; takes effect on the next request. `null` restores the default.
   *  Downloads with their own value keep it unless `override` is set. */
  setRetryDelay(value: number | null, override = false): void {
    this.baseConfig.retryDelay = value ?? DEFAULT_CONFIG.retryDelay;
    if (override) for (const dl of this.downloads.values()) dl.setRetryDelay(null);
  }

  /** Multiplier applied to the delay after every retry. `null` restores the default.
   *  Downloads with their own value keep it unless `override` is set. */
  setRetryBackoff(value: number | null, override = false): void {
    this.baseConfig.retryBackoff = value ?? DEFAULT_CONFIG.retryBackoff;
    if (override) for (const dl of this.downloads.values()) dl.setRetryBackoff(null);
  }

  /** Network idle timeout (ms) for all downloads. `null` restores the default. */
  setRequestTimeout(ms: number | null): void {
    this.baseConfig.requestTimeout = ms ?? DEFAULT_CONFIG.requestTimeout;
  }

  get maxRetries(): number {
    return this.baseConfig.maxRetries ?? DEFAULT_CONFIG.maxRetries;
  }

  get retryDelay(): number {
    return this.baseConfig.retryDelay ?? DEFAULT_CONFIG.retryDelay;
  }

  get retryBackoff(): number {
    return this.baseConfig.retryBackoff ?? DEFAULT_CONFIG.retryBackoff;
  }

  get speedSampleWindow(): number {
    return this.baseConfig.speedSampleWindow ?? DEFAULT_CONFIG.speedSampleWindow;
  }

  get requestTimeout(): number {
    return this.baseConfig.requestTimeout ?? DEFAULT_CONFIG.requestTimeout;
  }

  addLog(_entry: LogEntry): void {
    // stub — manager-level context has no single download log
  }

  /** Returns the shared throttle instance used by all downloads. */
  get sharedThrottle() {
    return this._sharedThrottle;
  }

  /** Returns the current effective global config — live values from setters, not the frozen constructor input. */
  getConfig(): Required<Omit<DownloadXConfig, 'io' | 'headers'>> & {
    headers: Record<string, string>;
  } {
    return {
      targetPath: this._targetPath,
      cachePath: this._cachePath,
      maxParallel: this._maxParallel,
      speedLimit: this.sharedThrottle.capacityBytesPerSec,
      targetChunkCount: this.baseConfig.targetChunkCount ?? DEFAULT_CONFIG.targetChunkCount,
      minChunkSize: this.baseConfig.minChunkSize ?? DEFAULT_CONFIG.minChunkSize,
      maxRetries: this.baseConfig.maxRetries ?? DEFAULT_CONFIG.maxRetries,
      retryDelay: this.baseConfig.retryDelay ?? DEFAULT_CONFIG.retryDelay,
      retryBackoff: this.baseConfig.retryBackoff ?? DEFAULT_CONFIG.retryBackoff,
      speedSampleWindow: this.baseConfig.speedSampleWindow ?? DEFAULT_CONFIG.speedSampleWindow,
      requestTimeout: this.baseConfig.requestTimeout ?? DEFAULT_CONFIG.requestTimeout,
      chunkMode: this.baseConfig.chunkMode ?? DEFAULT_CONFIG.chunkMode,
      journal: this.baseConfig.journal ?? false,
      headers: { ...this.baseConfig.headers },
    };
  }

  private enqueue(download: Download): void {
    if (download.state === 'completed') return;
    // A download that is still pausing has to run again afterwards.
    if (download.isRunning && !download.isStopping) return;
    if (!this.queue.includes(download)) this.queue.push(download);
  }

  private dequeue(download: Download): void {
    const idx = this.queue.indexOf(download);
    if (idx !== -1) this.queue.splice(idx, 1);
  }

  /** Starts queued downloads while fewer than `maxParallel` are running. */
  private pump(): void {
    let running = 0;
    for (const d of this.downloads.values()) {
      if (!d.isRunning) continue;
      running += 1;
      this.watch(d);
    }
    while (running < this._maxParallel) {
      const next = this.queue.shift();
      if (next === undefined) break;
      void next.start();
      this.watch(next);
      running += 1;
    }
  }

  /** Pumps the queue once `download` ends, no matter who started it. */
  private watch(download: Download): void {
    if (this.watched.has(download)) return;
    this.watched.add(download);
    void download.whenIdle().then(() => {
      this.watched.delete(download);
      this.pump();
    });
  }
}

/**
 * Build a {@link DownloadX} and rehydrate any persisted downloads found in
 * `cachePath`. Restored downloads are left in their last persisted state (no
 * autostart) — the caller decides what to resume.
 */
export async function createDownloadX(config: DownloadXConfig): Promise<DownloadX> {
  const dx = new DownloadX(config);
  await dx.restoreFromCache();
  return dx;
}

/**
 * Deterministic 16-char id from a URL. Not cryptographically strong — just
 * distinct enough that two different URLs very rarely collide. Uses FNV-1a
 * folded into a hex string so we stay dependency-free (no crypto.subtle in
 * every target runtime).
 */
function hashUrl(url: string): string {
  let h1 = 0x811c9dc5;
  let h2 = 0x01000193;
  for (let i = 0; i < url.length; i += 1) {
    const code = url.charCodeAt(i);
    h1 = Math.imul(h1 ^ code, 0x01000193) >>> 0;
    h2 = Math.imul(h2 + code, 0x85ebca6b) >>> 0;
  }
  return (h1.toString(16).padStart(8, '0') + h2.toString(16).padStart(8, '0')).slice(0, 16);
}
