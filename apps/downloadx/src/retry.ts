import { MAX_RETRY_AFTER_MS, NON_RETRYABLE_STATUS, RETRYABLE_STATUS } from './constants.js';
import { toAbortError } from './request.js';
import type { FetchResponse } from './types.js';

export interface RetryOptions {
  maxRetries: number;
  /** Base delay in ms for the first retry. */
  retryDelay: number;
  /** Multiplier applied per attempt: delay = retryDelay * backoff^attempt. */
  retryBackoff: number;
  /** Abort signal — when fired, retry loop exits immediately. */
  signal?: AbortSignal;
  /** Sleep implementation — overridable for deterministic tests. */
  sleep?: (ms: number, signal?: AbortSignal) => Promise<void>;
  /** Observer invoked before each retry; useful for logging / events. */
  onRetry?: (info: RetryInfo) => void;
  /**
   * Asked after each transient failure. Returning true restores the full retry
   * budget, so a long transfer isn't killed by a few unrelated drops.
   */
  madeProgress?: () => boolean;
}

export interface RetryInfo {
  attempt: number;
  delayMs: number;
  error: unknown;
}

/**
 * Marker error thrown (or returned from the `execute` callback) to signal that
 * the HTTP response itself reported a failure. The retry loop uses `status`
 * to decide whether the failure is transient or permanent.
 */
export class HttpStatusError extends Error {
  constructor(
    public readonly status: number,
    public readonly statusText: string,
    message?: string,
    /** Delay requested by the server through `Retry-After`. */
    public readonly retryAfterMs?: number,
  ) {
    super(message ?? `HTTP ${status} ${statusText}`);
    this.name = 'HttpStatusError';
  }

  static from(res: FetchResponse, message?: string): HttpStatusError {
    return new HttpStatusError(
      res.status,
      res.statusText,
      message,
      parseRetryAfter(res.headers.get('retry-after')),
    );
  }
}

/** Parses `Retry-After` (delta seconds or an HTTP date) into milliseconds. */
export function parseRetryAfter(
  value: string | null,
  now: () => number = Date.now,
): number | undefined {
  if (value === null) return undefined;
  const trimmed = value.trim();
  if (/^\d+$/.test(trimmed)) return Number(trimmed) * 1000;
  const at = Date.parse(trimmed);
  return Number.isNaN(at) ? undefined : Math.max(0, at - now());
}

/**
 * Thrown when a Range request came back `200 OK` instead of `206 Partial
 * Content` — the server ignored the Range header. Retrying won't help; the
 * download must fall back to a single full-body request. Status 200 is in
 * neither retry set, so the retry loop fails fast.
 */
export class RangeNotHonoredError extends HttpStatusError {
  constructor() {
    super(200, 'OK', 'Server ignored Range header (HTTP 200 instead of 206)');
    this.name = 'RangeNotHonoredError';
  }
}

/**
 * Thrown when a sized request is answered with a `Content-Encoding`. `fetch`
 * hands us decoded bytes, so neither sizes nor offsets can be trusted.
 */
export class ContentEncodedError extends HttpStatusError {
  constructor(status: number, encoding: string) {
    super(status, 'OK', `Server applied Content-Encoding "${encoding}" to a sized request`);
    this.name = 'ContentEncodedError';
  }
}

/** The connection closed cleanly before the promised number of bytes arrived. */
export class IncompleteBodyError extends Error {
  constructor(received: number, expected: number) {
    super(`connection closed early: received ${received} of ${expected} bytes`);
    this.name = 'IncompleteBodyError';
  }
}

/**
 * Runs `execute` with retry-on-failure. Retries only transient errors:
 *
 *   - network errors (anything thrown that is NOT an {@link HttpStatusError})
 *   - HTTP 408/425/429/5xx (see RETRYABLE_STATUS)
 *
 * Permanent errors (4xx other than retryable ones) fail fast — retrying a
 * 404 is wasted bandwidth.
 */
export async function withRetry<T>(
  execute: (attempt: number) => Promise<T>,
  options: RetryOptions,
): Promise<T> {
  const sleep = options.sleep ?? defaultSleep;
  let attempt = 0;

  while (true) {
    if (options.signal?.aborted) {
      throw toAbortError(options.signal.reason);
    }
    try {
      return await execute(attempt);
    } catch (err) {
      if (!isRetryable(err)) throw err;
      if (options.madeProgress?.() === true) attempt = 0;
      if (attempt >= options.maxRetries) throw err;
      const requested = err instanceof HttpStatusError ? (err.retryAfterMs ?? 0) : 0;
      const delayMs = Math.max(
        computeDelay(options, attempt),
        Math.min(requested, MAX_RETRY_AFTER_MS),
      );
      options.onRetry?.({ attempt: attempt + 1, delayMs, error: err });
      await sleep(delayMs, options.signal);
      attempt += 1;
    }
  }
}

function computeDelay(options: RetryOptions, attempt: number): number {
  const base = options.retryDelay;
  const factor = Math.pow(options.retryBackoff, attempt);
  // Full jitter within [base*factor/2, base*factor] so many retriers don't
  // rethunder the origin in lockstep.
  const ceiling = base * factor;
  const floor = ceiling / 2;
  return Math.round(floor + Math.random() * (ceiling - floor));
}

function isRetryable(err: unknown): boolean {
  if (err instanceof HttpStatusError) {
    if (NON_RETRYABLE_STATUS.has(err.status)) return false;
    if (RETRYABLE_STATUS.has(err.status)) return true;
    // Unknown 4xx → treat as permanent; unknown 5xx → retryable.
    return err.status >= 500;
  }
  // AbortError is never retried — the abort was explicit.
  if (isAbortError(err)) return false;
  // Anything else (network, timeout, DNS, TLS) is worth retrying.
  return true;
}

function isAbortError(err: unknown): boolean {
  if (err instanceof Error) {
    if (err.name === 'AbortError') return true;
  }
  return false;
}

function defaultSleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    if (signal?.aborted) {
      reject(toAbortError(signal.reason));
      return;
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener('abort', onAbort);
      resolve();
    }, ms);
    const onAbort = (): void => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
      reject(toAbortError(signal?.reason));
    };
    signal?.addEventListener('abort', onAbort, { once: true });
  });
}
