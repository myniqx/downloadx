import type { FetchResponse } from './types.js';

/**
 * Settles with `promise`, or rejects with the abort reason as soon as `signal`
 * fires — even when the underlying operation ignores the signal and never
 * settles. A value that arrives after the abort is handed to `onLate` so its
 * resources can be released.
 */
export function abortable<T>(
  promise: Promise<T>,
  signal: AbortSignal,
  onLate?: (value: T) => void,
): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    let settled = false;
    const onAbort = (): void => {
      settled = true;
      reject(toAbortError(signal.reason));
    };
    if (signal.aborted) onAbort();
    else signal.addEventListener('abort', onAbort, { once: true });
    promise.then(
      (value) => {
        signal.removeEventListener('abort', onAbort);
        if (settled) onLate?.(value);
        else resolve(value);
      },
      (err: unknown) => {
        signal.removeEventListener('abort', onAbort);
        if (!settled) reject(err instanceof Error ? err : new Error(String(err)));
      },
    );
  });
}

export interface TimeoutOptions<T> {
  /** Aborts the operation from outside (pause / cancel). */
  signal?: AbortSignal | undefined;
  /** Max time without a `touch()`; undefined disables the timeout. */
  timeoutMs?: number | undefined;
  onLate?: (value: T) => void;
}

/**
 * Runs `operation` with a signal that fires on outside abort or when no
 * progress is reported through `touch` for `timeoutMs`.
 */
export async function withTimeout<T>(
  operation: (signal: AbortSignal, touch: () => void) => Promise<T>,
  options: TimeoutOptions<T>,
): Promise<T> {
  const { signal: parent, timeoutMs } = options;
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const touch = (): void => {
    if (timeoutMs === undefined) return;
    clearTimeout(timer);
    timer = setTimeout(() => {
      controller.abort(new Error(`request timeout: no response for ${timeoutMs}ms`));
    }, timeoutMs);
  };
  const onParentAbort = (): void => controller.abort(parent?.reason);
  if (parent?.aborted === true) throw toAbortError(parent.reason);
  parent?.addEventListener('abort', onParentAbort, { once: true });
  touch();
  try {
    return await abortable(operation(controller.signal, touch), controller.signal, options.onLate);
  } finally {
    clearTimeout(timer);
    parent?.removeEventListener('abort', onParentAbort);
  }
}

/** Frees the connection behind a response whose body will not be read. */
export function releaseBody(res: FetchResponse): void {
  try {
    void res.body?.cancel().catch(() => undefined);
  } catch {
    /* best effort */
  }
}

export function toAbortError(reason: unknown): Error {
  if (reason instanceof Error) return reason;
  const err = new Error('Aborted');
  err.name = 'AbortError';
  return err;
}

const CREDENTIAL_HEADERS = new Set(['authorization', 'cookie', 'proxy-authorization']);

/**
 * Headers that may be sent to `target` when they were configured for `origin`.
 * Credentials are dropped once a redirect or playlist points at another host;
 * the same host (including an http → https upgrade) and its subdomains keep them.
 */
export function headersFor(
  target: string,
  origin: string,
  headers: Record<string, string>,
): Record<string, string> {
  if (sharesCredentials(target, origin)) return { ...headers };
  return Object.fromEntries(
    Object.entries(headers).filter(([name]) => !CREDENTIAL_HEADERS.has(name.toLowerCase())),
  );
}

function sharesCredentials(target: string, origin: string): boolean {
  try {
    const to = new URL(target);
    const from = new URL(origin);
    if (to.origin === from.origin) return true;
    // Never downgrade: credentials meant for https must not travel over http.
    if (to.protocol !== 'https:' && to.protocol !== from.protocol) return false;
    const defaultPorts = to.port === '' && from.port === '';
    if (!defaultPorts) return false;
    return to.hostname === from.hostname || to.hostname.endsWith(`.${from.hostname}`);
  } catch {
    return false;
  }
}

/** Copy of `headers` that is safe to log: names are kept, values are not. */
export function redactHeaders(
  headers: Record<string, string | null>,
): Record<string, string | null> {
  return Object.fromEntries(
    Object.entries(headers).map(([name, value]) => [name, value === null ? null : '[redacted]']),
  );
}
