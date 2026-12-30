import { describe, expect, it } from 'vitest';

import { abortable, headersFor, redactHeaders, withTimeout } from '../../src/request.js';
import { parseRetryAfter } from '../../src/retry.js';

describe('headersFor', () => {
  const headers = { Authorization: 'a', cookie: 'c', 'Proxy-Authorization': 'p', Referer: 'r' };
  const from = 'https://example.com/file';

  it.each([
    ['https://example.com/other', true],
    ['https://cdn.example.com/file', true],
    ['https://evil-example.com/file', false],
    ['https://example.com.evil.test/file', false],
    ['http://example.com/file', false],
    ['https://example.com:8443/file', false],
    ['not a url', false],
  ])('%s keeps credentials: %s', (target, kept) => {
    expect(headersFor(target, from, headers)).toEqual(kept ? headers : { Referer: 'r' });
  });

  it('allows an upgrade from http to https on the same host', () => {
    expect(headersFor('https://a.test/', 'http://a.test/', headers)).toEqual(headers);
  });
});

describe('redactHeaders', () => {
  it('keeps names and removals but hides values', () => {
    expect(redactHeaders({ Cookie: 'secret', Old: null })).toEqual({
      Cookie: '[redacted]',
      Old: null,
    });
  });
});

describe('abortable / withTimeout', () => {
  it('rejects at once and hands a late value to onLate', async () => {
    const controller = new AbortController();
    let finish: (value: string) => void = () => undefined;
    const late: string[] = [];
    const p = abortable(
      new Promise<string>((resolve) => { finish = resolve; }),
      controller.signal,
      (value) => late.push(value),
    );
    controller.abort();
    await expect(p).rejects.toThrow();
    finish('late');
    await Promise.resolve();
    expect(late).toEqual(['late']);
  });

  it('times out an operation that never settles', async () => {
    await expect(
      withTimeout(() => new Promise<void>(() => undefined), { timeoutMs: 10 }),
    ).rejects.toThrow('timeout');
  });

  it('does not start when already aborted', async () => {
    let started = false;
    await expect(
      withTimeout(async () => { started = true; }, { signal: AbortSignal.abort() }),
    ).rejects.toThrow();
    expect(started).toBe(false);
  });
});

describe('parseRetryAfter', () => {
  const now = (): number => Date.parse('2026-01-01T00:00:00Z');

  it.each([
    [null, undefined],
    ['3', 3_000],
    ['Thu, 01 Jan 2026 00:00:10 GMT', 10_000],
    ['Wed, 31 Dec 2025 00:00:00 GMT', 0],
    ['soon', undefined],
  ])('%j → %j', (value, expected) => {
    expect(parseRetryAfter(value, now)).toBe(expected);
  });
});
