import { Chunk } from './chunk.js';
import { findSplitCandidate, planChunks } from './chunkScheduler.js';
import {
  PERSIST_EVERY_TICKS,
  PROGRESS_INTERVAL_MS,
  STALL_RECOVERY_MS,
  TEMP_EXT,
  UNKNOWN_SIZE_LENGTH,
} from './constants.js';
import { TypedEventEmitter } from './events.js';
import { claimTarget, moveFile, type ClaimedTarget } from './files.js';
import { HlsSession, planParts, type HlsPart } from './hls/session.js';
import {
  applyProbeToMeta,
  canResumeAgainst,
  createEmptyMeta,
  deleteMeta,
  deleteLog,
  dehydrateState,
  persistLogs,
  persistMeta,
  updateMeta,
  type PersistedLogEntry,
} from './meta.js';
import { renderLog, type LogCode } from './key2log.js';
import { probeUrl } from './probe.js';
import { redactHeaders } from './request.js';
import { withRetry } from './retry.js';
import { AggregateSpeed } from './speedTracker.js';
import { Throttle } from './throttle.js';
import type {
  ChunkMode,
  ChunkSnapshot,
  DlxContext,
  DownloadDescription,
  DownloadEventMap,
  DownloadOptions,
  DownloadState,
  GlobalConfig,
  InjectedFunctions,
  LogEntry,
  LogEventPayload,
  MetaFile,
  ProbeResult,
} from './types.js';

/** What a run already tried in order to recover from failed chunks. */
interface RecoveryState {
  rangeFallbackDone: boolean;
  resourceRestartDone: boolean;
  /** Bytes on disk at the last link refresh; -1 before the first one. */
  refreshedAt: number;
}

export class Download implements GlobalConfig {
  readonly id: string;
  readonly emitter = new TypedEventEmitter<DownloadEventMap>();
  readonly options: DownloadOptions;
  private readonly _context: DlxContext;

  private _state: DownloadState = 'idle';
  private _probe: ProbeResult | null = null;
  private _meta: MetaFile;
  private chunks: Chunk[] = [];
  private readonly aggregate = new AggregateSpeed();
  private throttle: Throttle;

  private runningPromise: Promise<void> | null = null;
  private pauseRequested = false;
  private cancelRequested = false;
  private progressTimer: ReturnType<typeof setInterval> | null = null;
  private startedAt = 0;
  /** When the last run ended; null while one is transferring. */
  private endedAt: number | null = null;
  private chunkSeq = 0;
  /** Aborts requests of the current run that don't belong to a chunk. */
  private runAbort: AbortController | null = null;
  /** A start() that arrived while the previous run was still winding down. */
  private restartRequested = false;
  private disposed = false;
  /** Tail of the save chain; saves never overlap. */
  private saveChain: Promise<void> = Promise.resolve();
  /** Save that is waiting for its turn and will pick up all changes so far. */
  private pendingSave: Promise<void> | null = null;
  private savedLogCount = 0;
  private readonly stalledSince = new Map<string, number>();
  private readonly _logs: PersistedLogEntry[] = [];

  // ---------------------------------------------------------------------------
  // GlobalConfig implementation — delegates to _global, with per-download
  // meta overrides for fields that support them.
  // ---------------------------------------------------------------------------

  get io(): InjectedFunctions { return this._context.io; }
  get cachePath(): string { return this._context.cachePath; }
  get maxParallel(): number { return this._context.maxParallel; }
  get speedLimit(): number { return this._meta.speedLimit ?? this._context.speedLimit; }
  get sharedThrottle(): GlobalConfig['sharedThrottle'] { return this._context.sharedThrottle; }

  get maxRetries(): number { return this._meta.maxRetries ?? this._context.maxRetries; }
  get retryDelay(): number { return this._meta.retryDelay ?? this._context.retryDelay; }
  get retryBackoff(): number { return this._meta.retryBackoff ?? this._context.retryBackoff; }
  get speedSampleWindow(): number { return this._context.speedSampleWindow; }
  get requestTimeout(): number { return this._context.requestTimeout; }
  get headers(): Record<string, string> {
    if (this._meta.headers === null) return this._context.headers;
    return { ...this._context.headers, ...this._meta.headers };
  }

  get chunkMode(): ChunkMode {
    return this._meta.chunkMode ?? this._context.chunkMode;
  }
  get targetChunkCount(): number {
    return this._meta.targetChunkCount ?? this._context.targetChunkCount;
  }
  get targetPath(): string {
    return this._meta.targetPath ?? this._context.targetPath;
  }
  get minChunkSize(): number {
    return this._meta.minChunkSize ?? this._context.minChunkSize;
  }
  get journal(): boolean {
    return this._meta.journal ?? this._context.journal;
  }

  // ---------------------------------------------------------------------------

  /** Where the file comes from; see {@link setUrl}. */
  get url(): string {
    return this._meta.url;
  }

  static fromMeta(meta: MetaFile, context: DlxContext, logs: PersistedLogEntry[] = []): Download {
    return new Download(meta.id, meta.url, {}, context, meta, logs);
  }

  constructor(
    id: string,
    url: string,
    options: DownloadOptions,
    context: DlxContext,
    initialMeta?: MetaFile,
    initialLogs: PersistedLogEntry[] = [],
  ) {
    this.id = id;
    this.options = options;
    this._context = context;
    this.throttle = new Throttle(options.speedLimit ?? 0);
    this._logs.push(...initialLogs);
    this.savedLogCount = initialLogs.length;
    if (initialMeta !== undefined) {
      this._meta = initialMeta;
      if (initialMeta.speedLimit !== null) this.throttle.setCapacity(initialMeta.speedLimit);
      this._state = dehydrateState(initialMeta.state);
      initialMeta.state = this._state;
    } else {
      this._meta = createEmptyMeta({ id, url });
      if (options.filename !== undefined) this._meta.filename = options.filename;
      if (options.targetPath !== undefined) this._meta.targetPath = options.targetPath;
      if (options.speedLimit !== undefined) this._meta.speedLimit = options.speedLimit;
      if (options.minChunkSize !== undefined) this._meta.minChunkSize = options.minChunkSize;
      if (options.journal !== undefined) this._meta.journal = options.journal;
      if (options.description !== undefined) this._meta.description = options.description;
      if (options.targetChunkCount !== undefined) {
        this._meta.targetChunkCount = options.targetChunkCount;
      }
      if (options.chunkMode !== undefined) this._meta.chunkMode = options.chunkMode;
      if (options.maxRetries !== undefined) this._meta.maxRetries = options.maxRetries;
      if (options.retryDelay !== undefined) this._meta.retryDelay = options.retryDelay;
      if (options.retryBackoff !== undefined) this._meta.retryBackoff = options.retryBackoff;
      // Copies, so later changes don't leak into the caller's objects.
      if (options.metadata !== undefined) this._meta.metadata = { ...options.metadata };
      if (options.headers !== undefined) this._meta.headers = { ...options.headers };
      const loggable =
        options.headers === undefined
          ? options
          : { ...options, headers: redactHeaders(options.headers) };
      this.addLog({ code: 'download.created', params: { url, options: JSON.stringify(loggable) } });
    }
    this.emitter.on('chunkLifecycle', (payload) => {
      if (
        payload.status === 'completed' ||
        payload.status === 'failed' ||
        payload.status === 'reassigned'
      ) {
        this.aggregate.remove(payload.chunkId);
      }
    });
  }

  get state(): DownloadState {
    return this._state;
  }

  get probe(): ProbeResult | null {
    return this._probe;
  }

  get meta(): MetaFile {
    return this._meta;
  }

  get totalBytes(): number | null {
    return this._probe?.totalSize ?? this._meta.totalSize;
  }

  get downloadedBytes(): number {
    if (this.chunks.length === 0) {
      let sum = 0;
      for (const c of this._meta.chunks) sum += c.downloadedBytes;
      return sum;
    }
    let sum = 0;
    for (const c of this.chunks) sum += c.downloadedBytes;
    return sum;
  }

  get filename(): string {
    return this._meta.filename ?? this._probe?.filename ?? `download-${this.id}`;
  }

  get targetFilePath(): string {
    return this.io.joinPath(this.targetPath, this.filename);
  }

  get partFilePath(): string {
    return this.io.joinPath(this.cachePath, `${this.id}${TEMP_EXT}`);
  }

  get logs(): readonly PersistedLogEntry[] {
    return this._logs;
  }

  get renderedLogs(): readonly { timestamp: number; level: 'info' | 'warn' | 'error'; message: string }[] {
    return this._logs.map((e) => ({
      timestamp: e.timestamp,
      level: e.level ?? 'info',
      message: renderLog(e.code, e.params),
    }));
  }

  addLog(entry: LogEntry): void {
    const level = entry.level ?? 'info';
    const timestamp = Date.now();
    const message = renderLog(entry.code, entry.params);
    this._logs.push({ ...entry, level, timestamp });
    this.emitter.emit('log', { downloadId: this.id, timestamp, level, message });
    this.journalWrite({ downloadId: this.id, timestamp, level, message });
  }

  /** True from start() until the run has fully ended, including pausing. */
  get isRunning(): boolean {
    return this.runningPromise !== null;
  }

  /** True while a pause or cancel is taking effect. */
  get isStopping(): boolean {
    return this.isRunning && this.pauseRequested;
  }

  /** Resolves when the current run (if any) has ended. */
  whenIdle(): Promise<void> {
    return this.runningPromise ?? Promise.resolve();
  }

  /**
   * Start (or resume) the download. Returns a promise that resolves on
   * finish/pause/error. Called while a pause is still taking effect, it starts
   * again as soon as the old run has ended.
   */
  start(): Promise<void> {
    if (this._state === 'completed' || this.disposed) return Promise.resolve();

    if (this.runningPromise !== null) {
      if (!this.pauseRequested) return this.runningPromise;
      this.restartRequested = true;
      return this.runningPromise.then(() =>
        this.restartRequested || this.isRunning ? this.start() : undefined,
      );
    }

    this.pauseRequested = false;
    this.cancelRequested = false;
    this.restartRequested = false;
    this._meta.errorMessage = null;
    const { signal } = (this.runAbort = new AbortController());
    // Set before the run starts: its first events may already call pause().
    let begin!: () => void;
    const run = new Promise<void>((resolve, reject) => {
      begin = () => {
        this.execute(signal)
          .finally(() => {
            this.runningPromise = null;
          })
          .then(resolve, reject);
      };
    });
    this.runningPromise = run;
    begin();
    return run;
  }

  pause(): void {
    this.restartRequested = false;
    if (!this.isRunning) return;
    this.pauseRequested = true;
    this.stopRun();
  }

  cancel(): void {
    this.restartRequested = false;
    if (!this.isRunning) return;
    this.cancelRequested = true;
    this.pauseRequested = true;
    this.stopRun();
  }

  private stopRun(): void {
    this.runAbort?.abort();
    for (const c of this.chunks) c.pause();
  }

  /**
   * Delete the downloaded file and its meta sidecar. Also cancels if running.
   * After clear() the Download object should be considered disposed.
   */
  async clear(): Promise<void> {
    this.disposed = true;
    this.cancel();
    await this.whenIdle().catch(() => undefined);
    // An unfinished save would bring the files back.
    await this.saveChain;
    await this.safeUnlink(this.partFilePath);
    await deleteMeta(this.io, {
      dir: this.cachePath,
      id: this.id,
    }).catch(() => undefined);
    await deleteLog(this.io, { dir: this.cachePath, id: this.id }).catch(() => undefined);
    await this.safeUnlink(this.journalPath());
    // HLS writes segments to {cachePath}/{id}-hls/ — clean up the directory.
    if (this._probe?.isHls === true || this._meta.isHls) {
      const session = this.hlsSession();
      await session.cleanup(session.segDir());
    }
  }

  /** Change the speed limit mid-download. 0 = unlimited. null clears the per-download override. */
  setSpeedLimit(bytesPerSec: number | null): void {
    const old = this._meta.speedLimit;
    const effective = bytesPerSec ?? 0;
    this.throttle.setCapacity(effective);
    this._meta.speedLimit = bytesPerSec;
    this.addLog({ code: 'config.speedLimit', params: { old: old ?? 0, new: bytesPerSec ?? 0, scope: '' } });
    this.save();
  }

  /** Upper bound on live chunks; takes effect on the next split decision. */
  setTargetChunkCount(n: number | null): void {
    const old = this._meta.targetChunkCount;
    this._meta.targetChunkCount = n;
    this.addLog({ code: 'config.targetChunkCount', params: { old: old ?? 0, new: n ?? 0, scope: '' } });
    this.save();
  }

  /** Override the target directory for this download's final file. null clears the override. */
  setTargetPath(path: string | null): void {
    const old = this._meta.targetPath;
    this._meta.targetPath = path;
    this.addLog({ code: 'config.targetPath', params: { old: old ?? '', new: path ?? '', scope: ' (overridden)' } });
    this.save();
  }

  /** Minimum bytes remaining before a chunk can be split; takes effect on the next split decision. */
  setMinChunkSize(bytes: number | null): void {
    const old = this._meta.minChunkSize;
    this._meta.minChunkSize = bytes;
    this.addLog({ code: 'config.minChunkSize', params: { old: old ?? 0, new: bytes ?? 0, scope: '' } });
    this.save();
  }

  /** Toggle NDJSON journal writing; takes effect on the next diagnostic event. */
  setJournal(enabled: boolean | null): void {
    const old = this._meta.journal;
    this._meta.journal = enabled;
    this.addLog({ code: 'config.journal', params: { old: String(old ?? false), new: String(enabled ?? false), scope: '' } });
    this.save();
  }

  /** Chunking strategy; `single` stops further splits. `null` follows the manager again. */
  setChunkMode(value: ChunkMode | null): void {
    const old = this._meta.chunkMode;
    this._meta.chunkMode = value;
    this.addLog({ code: 'config.chunkMode', params: { old: old ?? 'global', new: value ?? 'global' } });
    this.save();
  }

  /** Retries per request before it fails; takes effect on the next failure. `null` follows the manager again. */
  setMaxRetries(value: number | null): void {
    const old = this._meta.maxRetries;
    this._meta.maxRetries = value;
    this.addLog({ code: 'config.maxRetries', params: { old: old ?? 'global', new: value ?? 'global' } });
    this.save();
  }

  /** Base delay (ms) between retries; takes effect on the next request. `null` follows the manager again. */
  setRetryDelay(value: number | null): void {
    const old = this._meta.retryDelay;
    this._meta.retryDelay = value;
    this.addLog({ code: 'config.retryDelay', params: { old: old ?? 'global', new: value ?? 'global' } });
    this.save();
  }

  /** Multiplier applied to the delay after every retry. `null` follows the manager again. */
  setRetryBackoff(value: number | null): void {
    const old = this._meta.retryBackoff;
    this._meta.retryBackoff = value;
    this.addLog({ code: 'config.retryBackoff', params: { old: old ?? 'global', new: value ?? 'global' } });
    this.save();
  }

  /**
   * Continue from another address of the same file, for example when a signed
   * link has expired. The next `start()` keeps the progress if the server
   * describes the same file there, and starts over otherwise. Throws while
   * running and after completion.
   */
  setUrl(url: string): void {
    if (this.isRunning) throw new Error('Pause the download to change its url');
    if (this._state === 'completed') throw new Error('The download is already complete');
    const old = this._meta.url;
    this._meta.url = url;
    this._meta.finalUrl = null;
    this.addLog({ code: 'config.url', params: { old, new: url } });
    this.save();
  }

  /** Override the filename. null clears the override (falls back to probe then URL). */
  setFilename(name: string | null): void {
    const old = this._meta.filename;
    this._meta.filename = name;
    this.addLog({ code: 'config.filename', params: { old: old ?? '', new: name ?? '' } });
    this.save();
  }

  /** Set or clear the free-form description. */
  setDescription(text: string | null): void {
    const old = this._meta.description;
    this._meta.description = text;
    this.addLog({ code: 'config.description', params: { old: old ?? '', new: text ?? '' } });
    this.save();
  }

  /**
   * Merge key/value pairs into per-download metadata. null clears all metadata.
   * To remove a single key, pass { key: null } — null values are deleted from the map.
   */
  setMetadata(patch: Record<string, string | null> | null): void {
    if (patch === null) {
      this._meta.metadata = null;
      this.addLog({ code: 'config.metadata', params: { patch: 'cleared' } });
      this.save();
      return;
    }
    const current = { ...this._meta.metadata };
    for (const [k, v] of Object.entries(patch)) {
      if (v === null) delete current[k];
      else current[k] = v;
    }
    this._meta.metadata = Object.keys(current).length > 0 ? current : null;
    this.addLog({ code: 'config.metadata', params: { patch: JSON.stringify(patch) } });
    this.save();
  }

  /**
   * Merge HTTP headers into per-download headers (merged on top of global).
   * null clears the local override entirely (reverts to global headers).
   * To remove a single header, pass { Key: null } — null values are deleted.
   */
  setHeaders(patch: Record<string, string | null> | null): void {
    if (patch === null) {
      this._meta.headers = null;
      this.addLog({ code: 'config.headers', params: { patch: 'cleared' } });
      this.save();
      return;
    }
    const current = { ...this._meta.headers };
    for (const [k, v] of Object.entries(patch)) {
      if (v === null) delete current[k];
      else current[k] = v;
    }
    this._meta.headers = Object.keys(current).length > 0 ? current : null;
    this.addLog({
      code: 'config.headers',
      params: { patch: JSON.stringify(redactHeaders(patch)) },
    });
    this.save();
  }

  /**
   * Pre-allocate the part file to its final size. Requires `io.truncate` and
   * a known total size; silently no-ops otherwise. Called automatically at
   * download start, exposed for callers that want to allocate earlier.
   */
  async alloc(): Promise<void> {
    const truncate = this.io.truncate;
    const total = this._probe?.totalSize ?? null;
    if (truncate === undefined || total === null || total <= 0) return;
    try {
      await truncate(this.partFilePath, total);
      this.addLog({ code: 'alloc.completed', params: { bytes: total } });
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      this.addLog({ level: 'warn', code: 'alloc.failed', params: { message } });
    }
  }

  getChunkSnapshots(): ChunkSnapshot[] {
    return this.chunks.map((c) => c.snapshot());
  }

  /** Compact machine-readable status report (see {@link DownloadDescription}). */
  describe(): DownloadDescription {
    const total = this.totalBytes;
    const downloaded = this.downloadedBytes;
    const speed = this.aggregate.totalSpeed;
    const snaps = this.getChunkSnapshots();
    const live = snaps.filter((s) => s.status !== 'completed' && s.status !== 'reassigned');

    // HLS: percent/ETA are segment-based since total bytes are unknown.
    if (this.isSegmentMode) {
      const totalSegments = snaps.length;
      const doneSegments = snaps.filter(
        (s) => s.status === 'completed' || s.status === 'reassigned',
      ).length;
      const elapsed = this.elapsedMs;
      return {
        id: this.id,
        url: this.url,
        filename: this.filename,
        targetPath: this.meta.targetPath,
        addedAt: this.meta.addedAt,
        completedAt: this.meta.completedAt,
        errorMessage: this.meta.errorMessage,
        description: this.meta.description,
        metadata: this.meta.metadata,
        state: this._state,
        totalBytes: null,
        downloadedBytes: downloaded,
        percent: totalSegments > 0 ? Math.round((doneSegments / totalSegments) * 1000) / 10 : null,
        totalSpeedBps: Math.round(speed),
        etaMs:
          doneSegments > 0 && doneSegments < totalSegments
            ? Math.round((elapsed / doneSegments) * (totalSegments - doneSegments))
            : null,
        elapsedMs: elapsed,
        activeChunks: snaps.filter((s) => s.status === 'downloading').length,
        totalChunks: totalSegments,
        chunks: live.map((s) => ({
          id: s.id,
          status: s.status,
          quality: s.quality,
          offset: s.offset,
          length: s.length,
          downloadedBytes: s.downloadedBytes,
          retries: s.retries,
        })),
        recentIssues: this._logs.filter((e) => e.level === 'warn' || e.level === 'error').slice(-10).map((e) => ({ timestamp: e.timestamp, level: e.level as 'warn' | 'error', message: renderLog(e.code, e.params) })),
        hlsSegmentsDone: doneSegments,
        hlsTotalSegments: totalSegments,
      };
    }

    return {
      id: this.id,
      url: this.url,
      filename: this.filename,
      targetPath: this.meta.targetPath,
      addedAt: this.meta.addedAt,
      completedAt: this.meta.completedAt,
      errorMessage: this.meta.errorMessage,
      description: this.meta.description,
      metadata: this.meta.metadata,
      state: this._state,
      totalBytes: total,
      downloadedBytes: downloaded,
      percent: total !== null && total > 0 ? Math.round((downloaded / total) * 1000) / 10 : null,
      totalSpeedBps: Math.round(speed),
      etaMs: total !== null && speed > 0 ? Math.round(((total - downloaded) / speed) * 1000) : null,
      elapsedMs: this.elapsedMs,
      activeChunks: snaps.filter((s) => s.status === 'downloading').length,
      totalChunks: snaps.length,
      chunks: live.map((s) => ({
        id: s.id,
        status: s.status,
        quality: s.quality,
        offset: s.offset,
        length: s.length,
        downloadedBytes: s.downloadedBytes,
        retries: s.retries,
      })),
      recentIssues: this._logs.filter((e) => e.level === 'warn' || e.level === 'error').slice(-10).map((e) => ({ timestamp: e.timestamp, level: e.level as 'warn' | 'error', message: renderLog(e.code, e.params) })),
    };
  }

  /**
   * Human/LLM-friendly one-screen summary of {@link describe}. Stable line
   * format, no ANSI codes — safe to paste into a prompt or a log.
   */
  describeText(): string {
    const d = this.describe();
    const lines: string[] = [];
    const size =
      d.totalBytes === null
        ? 'unknown size'
        : `${formatBytes(d.downloadedBytes)} / ${formatBytes(d.totalBytes)}`;
    const pct = d.percent === null ? '' : ` (${d.percent}%)`;
    lines.push(`${d.filename} [${d.state}] ${size}${pct}`);
    if (d.state === 'downloading') {
      const eta = d.etaMs === null ? 'unknown' : formatDuration(d.etaMs);
      lines.push(
        `speed ${formatBytes(d.totalSpeedBps)}/s, ETA ${eta}, chunks ${d.activeChunks} active / ${d.totalChunks} total`,
      );
    }
    for (const c of d.chunks) {
      const chunkPct =
        c.length > 0 && c.length !== Number.MAX_SAFE_INTEGER
          ? `${Math.round((c.downloadedBytes / c.length) * 100)}%`
          : formatBytes(c.downloadedBytes);
      const retries = c.retries > 0 ? `, retries ${c.retries}` : '';
      lines.push(`  ${c.id}: ${c.status}/${c.quality} ${chunkPct}${retries}`);
    }
    for (const issue of d.recentIssues.slice(-3)) {
      lines.push(`  ${issue.level}: ${issue.message}`);
    }
    return lines.join('\n');
  }

  private async execute(signal: AbortSignal): Promise<void> {
    try {
      this.setState('probing');
      let probe = await this.runProbe(signal);
      // Keep the last good probe if this one was interrupted.
      this._probe = probe;
      if (await this.settleIfStopped()) return;

      if (probe.isHls) {
        await this.runHls(signal);
        return;
      }

      await this.ensureTargetDirs();
      await this.prepareChunks(probe);
      if (await this.settleIfStopped()) return;

      if (probe.totalSize === 0) {
        // Nothing to request, but finalize needs a file to move.
        await this.io.writeFile(this.partFilePath, new Uint8Array(0));
        await this.finalize();
        return;
      }
      if (this.isAllComplete()) {
        await this.finalize();
        return;
      }

      this.setState('downloading');
      const recovery: RecoveryState = {
        rangeFallbackDone: false,
        resourceRestartDone: false,
        refreshedAt: -1,
      };
      for (;;) {
        await this.alloc();
        await this.driveChunks();
        if (await this.settleIfStopped()) return;
        const failed = this.chunks.find((c) => c.status === 'failed');
        if (failed === undefined) break;
        const recovered = await this.recover(probe, recovery, signal);
        if (await this.settleIfStopped()) return;
        if (recovered === null) throw failureOf(failed);
        probe = recovered;
      }
      await this.finalize();
    } catch (err) {
      if (await this.settleIfStopped()) return;
      await this.failWith(err instanceof Error ? err : new Error(String(err)));
    } finally {
      this.stopProgressTimer();
      this.aggregate.clear();
      this.endedAt = Date.now();
    }
  }

  /** Handles a pause or cancel request. Returns true when the run must end. */
  private async settleIfStopped(): Promise<boolean> {
    if (!this.pauseRequested && !this.cancelRequested) return false;
    this.stopProgressTimer();
    this.setState(this.cancelRequested ? 'cancelled' : 'paused');
    await this.persist().catch(() => undefined);
    return true;
  }

  private async failWith(error: Error): Promise<void> {
    this.stopProgressTimer();
    this._meta.errorMessage = error.message;
    this.setState('error');
    this.emitter.emit('error', { downloadId: this.id, error, fatal: true });
    await this.persist().catch(() => undefined);
  }

  private async runProbe(signal: AbortSignal): Promise<ProbeResult> {
    this.addLog({ code: 'probe.started', params: { url: this.url } });
    try {
      const probe = await withRetry(
        () =>
          probeUrl({
            fetch: this.io.fetch,
            url: this.url,
            headers: this.headers,
            signal,
            timeoutMs: this.requestTimeout,
            ...(this._meta.filename !== null ? { filenameHint: this._meta.filename } : {}),
          }),
        {
          maxRetries: this.maxRetries,
          retryDelay: this.retryDelay,
          retryBackoff: this.retryBackoff,
          signal,
        },
      );
      this.addLog({
        code: 'probe.completed',
        params: {
          size: probe.totalSize ?? -1,
          ranges: probe.acceptsRanges ? 'yes' : 'no',
          filename: probe.filename,
        },
      });
      return probe;
    } catch (err) {
      if (!signal.aborted) {
        const message = err instanceof Error ? err.message : String(err);
        this.addLog({ level: 'error', code: 'probe.error', params: { message } });
      }
      throw err;
    }
  }

  /**
   * Reacts to failed chunks the download itself can fix. Returns the probe to
   * continue with, or null when the failure is final.
   */
  private async recover(
    probe: ProbeResult,
    state: RecoveryState,
    signal: AbortSignal,
  ): Promise<ProbeResult | null> {
    const codes = new Set(
      this.chunks.filter((c) => c.status === 'failed').map((c) => c.failureCode),
    );

    if (codes.has('content-encoded')) {
      // Decoded size is unknown: stream the whole body from the start.
      this.addLog({ level: 'warn', code: 'encoding.fallback' });
      return this.adoptProbe({ ...probe, acceptsRanges: false, totalSize: null }, true);
    }

    if (codes.has('range-not-honored')) {
      if (!state.resourceRestartDone) {
        const fresh = await this.runProbe(signal);
        if (!canResumeAgainst(this._meta, fresh)) {
          state.resourceRestartDone = true;
          return this.adoptProbe(fresh, true, 'resource.changed');
        }
      }
      if (state.rangeFallbackDone) return null;
      state.rangeFallbackDone = true;
      this.addLog({ level: 'warn', code: 'range.fallback' });
      return this.adoptProbe({ ...probe, acceptsRanges: false }, true);
    }

    // A rejected redirect target is often an expired signed URL. Requesting
    // another one is worth it as long as every round gets further.
    const refreshable = probe.finalUrl !== this.url && this.downloadedBytes > state.refreshedAt;
    if (codes.has('link-rejected') && refreshable) {
      state.refreshedAt = this.downloadedBytes;
      this.addLog({ level: 'warn', code: 'link.refresh' });
      return this.adoptProbe(await this.runProbe(signal), false);
    }
    return null;
  }

  private async adoptProbe(
    probe: ProbeResult,
    forceFresh: boolean,
    logCode?: LogCode,
  ): Promise<ProbeResult> {
    if (logCode !== undefined) this.addLog({ level: 'warn', code: logCode });
    this._probe = probe;
    this._meta.chunks = this.getChunkSnapshots();
    await this.prepareChunks(probe, forceFresh);
    return probe;
  }

  private async ensureTargetDirs(): Promise<void> {
    await this.io.mkdir(this.targetPath);
    if (this.cachePath !== this.targetPath) {
      await this.io.mkdir(this.cachePath);
    }
  }

  /**
   * Builds this run's chunks. Progress from an earlier run is kept only when
   * the probe describes the same resource and the part file really holds the
   * recorded bytes; otherwise everything is planned from scratch.
   */
  private async prepareChunks(probe: ProbeResult, forceFresh = false): Promise<void> {
    const resumable = !forceFresh && (await this.canResume(probe));
    if (!resumable) {
      if (!forceFresh && this._meta.chunks.some((c) => c.downloadedBytes > 0)) {
        this.addLog({ level: 'warn', code: 'resource.changed' });
      }
      await this.safeUnlink(this.partFilePath);
    }
    applyProbeToMeta(this._meta, probe, resumable ? this._meta.chunks : this.planSnapshots(probe));
    this.chunks = this._meta.chunks.map((snap) => this.buildChunk(snap, probe));
    this.chunkSeq = Math.max(this.chunkSeq, this.chunks.length);
    await this.persist();
  }

  private async canResume(probe: ProbeResult): Promise<boolean> {
    const chunks = this._meta.chunks;
    if (chunks.length === 0 || chunks.some((c) => c.isSegment === true)) return false;
    if (!canResumeAgainst(this._meta, probe)) return false;
    // Several chunks can't be fetched without range requests.
    if (chunks.length > 1 && !probe.acceptsRanges) return false;

    const written = Math.max(
      ...chunks.map((c) => (c.downloadedBytes > 0 ? c.offset + c.downloadedBytes : 0)),
    );
    if (written === 0) return true;
    if (!(await this.io.exists(this.partFilePath))) return false;
    if (this.io.fileSize === undefined) return true;
    const size = await this.io.fileSize(this.partFilePath).catch(() => 0);
    return size >= written && (probe.totalSize === null || size <= probe.totalSize);
  }

  private planSnapshots(probe: ProbeResult): ChunkSnapshot[] {
    // Unknown total size: a single open-ended chunk that streams until EOF.
    const plans =
      probe.totalSize === null
        ? [{ offset: 0, length: UNKNOWN_SIZE_LENGTH, downloadedBytes: 0 }]
        : planChunks({
            totalSize: probe.totalSize,
            targetChunkCount:
              this.chunkMode === 'single' || !probe.acceptsRanges ? 1 : this.targetChunkCount,
            minChunkSize: this.minChunkSize,
          });
    return plans.map((plan, i) => ({
      id: `${this.id}-c${i}`,
      ...plan,
      status: 'pending',
      quality: 'good',
      retries: 0,
    }));
  }

  private buildChunk(snap: ChunkSnapshot, probe: ProbeResult): Chunk {
    // Segment chunks (HLS) download their own URI into their own file and are
    // never split. Only #EXT-X-BYTERANGE segments need range requests.
    const isSegment = snap.isSegment === true;
    return new Chunk({
      id: snap.id,
      downloadId: this.id,
      url: isSegment ? (snap.uri ?? this.url) : probe.finalUrl,
      originUrl: this.url,
      targetFilePath: isSegment ? (snap.targetFilePath ?? this.partFilePath) : this.partFilePath,
      offset: snap.offset,
      length: snap.length,
      initialDownloadedBytes: snap.downloadedBytes,
      acceptsRanges: isSegment ? snap.remoteOffset !== undefined : probe.acceptsRanges,
      ...(isSegment ? { isSegment: true } : {}),
      ...(isSegment && snap.uri !== undefined ? { uri: snap.uri } : {}),
      ...(isSegment && snap.durationSec !== undefined ? { durationSec: snap.durationSec } : {}),
      ...(isSegment && snap.remoteOffset !== undefined ? { remoteOffset: snap.remoteOffset } : {}),
      // The probe's validators describe the playlist, not its segments.
      etag: isSegment ? null : probe.etag,
      lastModified: isSegment ? null : probe.lastModified,
      global: this,
      emitter: this.emitter,
      throttle: async (bytes, signal) => {
        await this.sharedThrottle.consume(bytes, signal);
        await this.throttle.consume(bytes, signal);
      },
      medianSpeedRef: () => this.aggregate.medianWindowedSpeed(),
    });
  }

  /** Runs all unfinished chunks; returns once none is running any more. */
  private async driveChunks(): Promise<void> {
    if (this.pauseRequested || this.cancelRequested) return;
    const runners = new Map<string, Promise<void>>();

    const launch = (chunk: Chunk): void => {
      this.aggregate.add(chunk.id, chunk.speedTracker);
      runners.set(chunk.id, chunk.run());
    };

    // A playlist can have hundreds of segments, so cap how many run at once.
    // Normal downloads launch every planned chunk immediately; the dynamic
    // splitter grows them up to targetChunkCount.
    const segmentMode = this.isSegmentMode;
    const launchPending = (): void => {
      const concurrency = segmentMode ? Math.max(1, this.targetChunkCount) : Infinity;
      for (const c of this.chunks) {
        if (runners.size >= concurrency) break;
        if (c.status === 'pending' && !runners.has(c.id)) launch(c);
      }
    };

    this.startProgressTimer();
    launchPending();

    while (runners.size > 0) {
      const entries = Array.from(runners.entries());
      await Promise.race(entries.map(([, p]) => p));
      for (const [id, p] of entries) {
        if (await raceSettled(p)) runners.delete(id);
      }

      if (this.pauseRequested || this.cancelRequested) {
        await Promise.allSettled(runners.values());
        break;
      }

      const added = segmentMode ? null : this.splitChunk();
      if (added !== null) launch(added);
      launchPending();

      await this.persist().catch(() => undefined);
    }
    this.stopProgressTimer();
  }

  /** Hands half of the slowest chunk's remaining range to a new chunk. */
  private splitChunk(): Chunk | null {
    const probe = this._probe;
    if (probe === null || !probe.acceptsRanges || probe.totalSize === null) return null;
    if (this.chunkMode === 'single' || this.chunks.some((c) => c.status === 'failed')) return null;
    const candidate = findSplitCandidate({
      activeChunks: this.chunks.filter(
        (c) => c.status !== 'completed' && c.status !== 'failed' && c.status !== 'reassigned',
      ),
      maxChunks: this.targetChunkCount,
      minChunkSize: this.minChunkSize,
      trigger: 'completed-reassign',
    });
    if (candidate === null) return null;

    const { offset, length } = candidate.newRange;
    const chunk = this.buildChunk(
      {
        id: `${this.id}-c${this.chunkSeq}`,
        offset,
        length,
        downloadedBytes: 0,
        status: 'pending',
        quality: 'good',
        retries: 0,
      },
      probe,
    );
    this.chunkSeq += 1;
    this.chunks.push(chunk);
    this.addLog({
      code: 'chunk.split',
      params: {
        source: candidate.chunk.id,
        id: chunk.id,
        offset,
        end: offset + length,
        length,
      },
    });
    this.emitter.emit('chunkSplit', {
      downloadId: this.id,
      sourceChunkId: candidate.chunk.id,
      newChunkId: chunk.id,
      splitOffset: offset,
      reason: candidate.reason,
    });
    return chunk;
  }

  /**
   * HLS download via the unified chunk pipeline. Each segment is an isSegment
   * Chunk written to its own file; segments download through driveChunks (with
   * concurrency capped at targetChunkCount), then are concatenated into the
   * final output. The playlist is re-resolved every run so resume picks up
   * fresh segment URIs and skips already-downloaded segment files.
   */
  private async runHls(signal: AbortSignal): Promise<void> {
    const probe = this._probe;
    if (probe === null) throw new Error('Probe missing — unreachable');
    const session = this.hlsSession();
    await this.ensureTargetDirs();
    const resolution = await session.resolve(this.url, { signal });
    if (await this.settleIfStopped()) return;

    if (resolution.type === 'multi-stream') {
      const count = resolution.streams.length;
      this.addLog({ code: 'hls.multi-stream', params: { count } });
      await session.registerStreams(resolution.streams, this.filename, this.targetFilePath, {
        url: this.url,
        headers: this._meta.headers ?? {},
      });
      this.addLog({ code: 'hls.streams-registered', params: { count } });
      this._meta.completedAt = Date.now();
      this.setState('completed');
      await this.persist().catch(() => undefined);
      return;
    }

    await this.io.mkdir(session.segDir());
    const snapshots = await this.planSegments(session, planParts(resolution.playlist));
    this.addLog({
      code: 'hls.segments-planned',
      params: {
        total: snapshots.length,
        done: snapshots.filter((s) => s.status === 'completed').length,
      },
    });
    applyProbeToMeta(this._meta, probe, snapshots);
    this.chunks = snapshots.map((snap) => this.buildChunk(snap, probe));
    await this.persist();
    if (await this.settleIfStopped()) return;

    this.setState('downloading');
    await this.driveChunks();
    if (await this.settleIfStopped()) return;
    const failed = this.chunks.find((c) => c.status === 'failed');
    if (failed !== undefined) throw failureOf(failed);

    // All segments downloaded — concat into the final output and clean up.
    const segmentPaths = this.chunks.map((_, i) => session.segPath(i));
    const target = await this.claimOutput();
    try {
      this.addLog({
        code: 'hls.concat-started',
        params: { segments: segmentPaths.length, output: target.path },
      });
      await session.concat(segmentPaths, target.path);
    } catch (err) {
      // Don't leave a truncated video that looks finished.
      await this.safeUnlink(target.path);
      throw err;
    } finally {
      target.release();
    }
    this._meta.filename = target.filename;
    await session.cleanup(session.segDir());
    this.addLog({ code: 'hls.concat-completed', params: { output: target.path } });
    await this.complete();
  }

  /** One snapshot per part; parts already on disk are marked completed. */
  private async planSegments(session: HlsSession, parts: HlsPart[]): Promise<ChunkSnapshot[]> {
    const previous = this._meta.chunks;
    const samePlaylist = previous.length === parts.length;
    const snapshots: ChunkSnapshot[] = [];
    for (const [i, part] of parts.entries()) {
      const path = session.segPath(i);
      const before = samePlaylist ? previous[i] : undefined;
      const done = before !== undefined && (await this.isSegmentDone(before, part, path));
      if (!done) await this.safeUnlink(path);
      snapshots.push({
        id: `${this.id}-c${i}`,
        offset: 0,
        length: done ? before.length : (part.byteRange?.length ?? UNKNOWN_SIZE_LENGTH),
        downloadedBytes: done ? before.downloadedBytes : 0,
        status: done ? 'completed' : 'pending',
        quality: 'good',
        retries: 0,
        isSegment: true,
        targetFilePath: path,
        uri: part.uri,
        durationSec: part.durationSec,
        ...(part.byteRange === null ? {} : { remoteOffset: part.byteRange.offset }),
      });
    }
    return snapshots;
  }

  /** The file alone proves nothing: it may be a partially written segment. */
  private async isSegmentDone(before: ChunkSnapshot, part: HlsPart, path: string): Promise<boolean> {
    if (before.isSegment !== true || before.status !== 'completed') return false;
    // Signed query strings change between runs, the path does not.
    if (withoutQuery(before.uri ?? '') !== withoutQuery(part.uri)) return false;
    if (before.remoteOffset !== part.byteRange?.offset) return false;
    if (!(await this.io.exists(path))) return false;
    if (this.io.fileSize === undefined) return true;
    return (await this.io.fileSize(path).catch(() => -1)) === before.downloadedBytes;
  }

  private async finalize(): Promise<void> {
    const expected = this.totalBytes;
    const fileSize = this.io.fileSize;
    if (expected !== null && expected > 0 && fileSize !== undefined) {
      const actual = await fileSize(this.partFilePath).catch(() => null);
      if (actual !== null && actual !== expected) {
        this.addLog({ level: 'error', code: 'finalize.size-mismatch', params: { expected, actual } });
        throw new Error(
          `size mismatch after download: expected ${expected} bytes, found ${actual}`,
        );
      }
    }
    // The target path may have changed since the run started.
    await this.ensureTargetDirs();
    const target = await this.claimOutput();
    try {
      await moveFile(this.io, this.partFilePath, target.path);
    } finally {
      target.release();
    }
    this._meta.filename = target.filename;
    this.addLog({ code: 'finalize.completed', params: { path: target.path } });
    await this.complete();
  }

  private async claimOutput(): Promise<ClaimedTarget> {
    const wanted = this.filename;
    const target = await claimTarget(this.io, this.targetPath, wanted);
    if (target.filename !== wanted) {
      this.addLog({
        level: 'warn',
        code: 'finalize.renamed',
        params: { wanted, filename: target.filename },
      });
    }
    return target;
  }

  private async complete(): Promise<void> {
    const bytes = this.downloadedBytes;
    this.endedAt = Date.now();
    this._meta.completedAt = this.endedAt;
    this.setState('completed');
    this.addLog({
      code: 'download.completed',
      params: { bytes, duration: formatDuration(this.elapsedMs) },
    });
    await this.persist().catch(() => undefined);
    this.emitter.emit('completed', {
      downloadId: this.id,
      filename: this.filename,
      totalBytes: bytes,
      durationMs: this.elapsedMs,
    });
  }

  private hlsSession(): HlsSession {
    return new HlsSession(this.id, this._context, this);
  }

  private get elapsedMs(): number {
    return this.startedAt === 0 ? 0 : (this.endedAt ?? Date.now()) - this.startedAt;
  }

  private isAllComplete(): boolean {
    if (this.chunks.length === 0) return false;
    return this.chunks.every((c) => c.status === 'completed' || c.status === 'reassigned');
  }

  private setState(next: DownloadState): void {
    if (this._state === next) return;
    const prev = this._state;
    this._state = next;
    this._meta.state = dehydrateState(next);
    if (next === 'downloading') {
      this.startedAt = Date.now();
      this.endedAt = null;
    }
    this.emitter.emit('stateChange', {
      downloadId: this.id,
      previous: prev,
      current: next,
    });
    if (next === 'downloading') {
      this.addLog({ code: this.downloadedBytes > 0 ? 'download.resumed' : 'download.started' });
    } else if (next === 'paused') {
      this.addLog({ code: 'download.paused' });
    } else if (next === 'cancelled') {
      this.addLog({ code: 'download.cancelled' });
    } else if (next === 'error') {
      this.addLog({ level: 'error', code: 'download.error', params: { message: this._meta.errorMessage ?? 'unknown error' } });
    }
  }

  private startProgressTimer(): void {
    if (this.progressTimer !== null) return;
    let ticks = 0;
    this.progressTimer = setInterval(() => {
      ticks += 1;
      this.emitProgress();
      this.recoverStalledChunks();
      // Bounds how much a crash can lose on long-running chunks.
      if (ticks % PERSIST_EVERY_TICKS === 0) this.save();
    }, PROGRESS_INTERVAL_MS);
  }

  private recoverStalledChunks(): void {
    const now = Date.now();
    for (const c of this.chunks) {
      if (c.status === 'downloading' && c.quality === 'stalled') {
        const since = this.stalledSince.get(c.id);
        if (since === undefined) {
          this.stalledSince.set(c.id, now);
        } else if (now - since >= STALL_RECOVERY_MS) {
          this.stalledSince.delete(c.id);
          this.addLog({ level: 'warn', code: 'chunk.stall', params: { id: c.id, duration: now - since } });
          c.restart('stalled');
        }
      } else {
        this.stalledSince.delete(c.id);
      }
    }
  }

  private stopProgressTimer(): void {
    if (this.progressTimer !== null) {
      clearInterval(this.progressTimer);
      this.progressTimer = null;
    }
    this.emitProgress();
  }

  /** True when this download is running in HLS segment mode. */
  private get isSegmentMode(): boolean {
    return this.chunks.length > 0 && this.chunks.some((c) => c.isSegment);
  }

  private emitProgress(): void {
    const downloaded = this.downloadedBytes;
    const speed = this.aggregate.totalSpeed;

    if (this.isSegmentMode) {
      // HLS: progress is segment-based, not byte-based (total size unknown).
      const totalSegments = this.chunks.length;
      const doneSegments = this.chunks.filter(
        (c) => c.status === 'completed' || c.status === 'reassigned',
      ).length;
      // ETA = remaining segments × average elapsed per completed segment.
      const elapsed = this.elapsedMs;
      const etaMs =
        doneSegments > 0 && doneSegments < totalSegments
          ? Math.round((elapsed / doneSegments) * (totalSegments - doneSegments))
          : null;
      this.emitter.emit('progress', {
        downloadId: this.id,
        totalBytes: null,
        downloadedBytes: downloaded,
        totalSpeed: speed,
        activeChunks: this.chunks.filter((c) => c.status === 'downloading').length,
        percent: totalSegments > 0 ? (doneSegments / totalSegments) * 100 : null,
        etaMs,
        hlsSegmentsDone: doneSegments,
        hlsTotalSegments: totalSegments,
      });
      return;
    }

    const total = this.totalBytes;
    this.emitter.emit('progress', {
      downloadId: this.id,
      totalBytes: total,
      downloadedBytes: downloaded,
      totalSpeed: speed,
      activeChunks: this.chunks.filter((c) => c.status === 'downloading').length,
      percent: total !== null && total > 0 ? (downloaded / total) * 100 : null,
      etaMs:
        total !== null && speed > 0 && total >= downloaded
          ? Math.round(((total - downloaded) / speed) * 1000)
          : null,
    });
  }

  private journalPath(): string {
    return this.io.joinPath(this.cachePath, `${this.id}.downloadx.log`);
  }

  private journalWrite(entry: LogEventPayload): void {
    if (!this.journal) return;
    const append = this.io.appendFile;
    if (append === undefined) return;
    const line = new TextEncoder().encode(`${JSON.stringify(entry)}\n`);
    void append(this.journalPath(), line).catch(() => undefined);
  }

  /**
   * Writes the meta sidecar and log. Calls are serialised, and those made
   * while another save is running share a single follow-up save.
   */
  persist(): Promise<void> {
    if (this.pendingSave !== null) return this.pendingSave;
    const save = this.saveChain.then(() => {
      this.pendingSave = null;
      return this.disposed ? undefined : this.writeSidecars();
    });
    this.pendingSave = save;
    this.saveChain = save.catch(() => undefined);
    return save;
  }

  /** Fire-and-forget {@link persist}; the next save retries a failed one. */
  private save(): void {
    this.persist().catch(() => undefined);
  }

  private async writeSidecars(): Promise<void> {
    const locator = { dir: this.cachePath, id: this.id };
    updateMeta(this._meta, {
      state: dehydrateState(this._state),
      chunks: this.chunks.length > 0 ? this.getChunkSnapshots() : this._meta.chunks,
    });
    await persistMeta(this.io, locator, this._meta);
    const count = this._logs.length;
    if (count === this.savedLogCount) return;
    try {
      await persistLogs(this.io, locator, this._logs);
      this.savedLogCount = count;
    } catch {
      /* the log is informational; retried with the next save */
    }
  }

  private async safeUnlink(path: string): Promise<void> {
    try {
      if (await this.io.exists(path)) await this.io.unlink(path);
    } catch {
      /* ignore */
    }
  }
}

function formatBytes(n: number): string {
  if (n >= 1e9) return `${(n / 1e9).toFixed(2)} GB`;
  if (n >= 1e6) return `${(n / 1e6).toFixed(1)} MB`;
  if (n >= 1e3) return `${(n / 1e3).toFixed(1)} KB`;
  return `${Math.round(n)} B`;
}

function formatDuration(ms: number): string {
  const secs = Math.round(ms / 1000);
  if (secs < 60) return `${secs}s`;
  const mins = Math.floor(secs / 60);
  if (mins < 60) return `${mins}m ${secs % 60}s`;
  return `${Math.floor(mins / 60)}h ${mins % 60}m`;
}

/**
 * Returns `true` when the given promise has settled (resolved or rejected).
 * Never throws — reflects the outcome so the caller can keep driving.
 */
async function raceSettled(p: Promise<void>): Promise<boolean> {
  let settled = false;
  await Promise.race([
    p.then(
      () => {
        settled = true;
      },
      () => {
        settled = true;
      },
    ),
    Promise.resolve(),
  ]);
  return settled;
}

function failureOf(chunk: Chunk): Error {
  return chunk.failure ?? new Error(chunk.lastError ?? `chunk ${chunk.id} failed`);
}

function withoutQuery(url: string): string {
  return url.replace(/[?#].*$/, '');
}
