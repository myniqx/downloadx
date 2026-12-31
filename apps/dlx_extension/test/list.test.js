import assert from 'node:assert/strict';
import test from 'node:test';

import { categoryOf, countCategories, fold, matcher } from '../src/list.js';

test('sorts downloads by type', () => {
  const type = (item) => categoryOf({ url: 'https://h/get', ...item });
  assert.equal(type({ isHls: true }), 'video');
  assert.equal(type({ url: 'https://h/a.PDF?x=1' }), 'document');
  assert.equal(type({ url: 'https://h/a.php', serverName: 'song.mp3' }), 'audio');
  assert.equal(type({ mime: 'video/mp4' }), 'video');
  assert.equal(type({ mime: 'application/zip' }), 'archive');
  assert.equal(type({ url: 'https://h/setup.exe', mime: 'application/octet-stream' }), 'program');
  assert.equal(type({}), 'other');
});

test('searches all words, whatever the case and accents', () => {
  const entry = { text: fold('İstanbul Gezisi 2.mp4 https://h/x'), category: 'video' };
  assert.ok(matcher('istanbul GEZISI', '')(entry));
  assert.ok(matcher('gezısı', 'video')(entry));
  assert.ok(!matcher('istanbul ankara', '')(entry));
  assert.ok(!matcher('', 'audio')(entry));
  assert.ok(matcher('  ', '')(entry));
});

test('counts only the types that occur, in a fixed order', () => {
  const entries = ['other', 'video', 'other'].map((category) => ({ category }));
  assert.deepEqual(countCategories(entries), [['video', 1], ['other', 2]]);
});
