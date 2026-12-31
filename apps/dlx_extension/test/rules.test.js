import assert from 'node:assert/strict';
import test from 'node:test';

import { isPaused, mayTakeOver, pauseFor, siteOf } from '../src/rules.js';

const none = { sites: [], pause: null };

test('a site is the host of a web page', () => {
  assert.equal(siteOf('https://www.Example.com:8080/a?b'), 'example.com');
  assert.equal(siteOf('https://docs.example.com/'), 'docs.example.com');
  assert.equal(siteOf('chrome://extensions'), null);
  assert.equal(siteOf(''), null);
  assert.equal(siteOf(undefined), null);
  assert.equal(siteOf('https://'), null);
});

test('leaves excluded sites and small files to the browser', () => {
  const file = { site: 'a.com', size: 500, minSize: 1000 };
  assert.ok(!mayTakeOver(none, file));
  assert.ok(mayTakeOver(none, { ...file, size: 1000 }));
  assert.ok(mayTakeOver(none, { ...file, minSize: 0 }));
  for (const size of [-1, 0, undefined]) assert.ok(mayTakeOver(none, { ...file, size }));
  assert.ok(!mayTakeOver({ ...none, sites: ['a.com'] }, { ...file, size: 5000 }));
  assert.ok(mayTakeOver({ ...none, sites: ['b.com'] }, { ...file, size: 5000 }));
});

test('a pause ends by itself, or never', () => {
  const hour = { ...none, pause: pauseFor(1, 1000) };
  assert.ok(isPaused(hour, 1000));
  assert.ok(!mayTakeOver(hour, { now: 3_600_999 }));
  assert.ok(mayTakeOver(hour, { now: 3_601_000 }));
  assert.ok(isPaused({ ...none, pause: pauseFor(null) }, Number.MAX_SAFE_INTEGER));
  assert.ok(!isPaused(none));
});
