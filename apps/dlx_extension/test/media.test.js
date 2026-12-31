import assert from 'node:assert/strict';
import test from 'node:test';

import * as media from '../src/media.js';

const headers = (h) => Object.entries(h).map(([name, value]) => ({ name, value }));

test('recognises downloads by address, type or disposition', () => {
  const yes = (url, h = {}) => assert.ok(media.isDownloadable(url, headers(h)), url);
  const no = (url, h = {}) => assert.ok(!media.isDownloadable(url, headers(h)), url);
  yes('https://h/a.zip?token=1');
  yes('https://h/get', { 'Content-Type': 'application/zip' });
  yes('https://h/get', { 'Content-Disposition': 'attachment' });
  yes('https://h/live/master.m3u8');
  no('https://h/page', { 'Content-Type': 'text/html' });
  no('https://h/pic.png', { 'Content-Type': 'image/png' });
  no('https://h/live/seg-1-v1.ts');
  no('https://h/live/index-v1-a1.m3u8');
  no('https://h/zip', { 'Content-Disposition': 'inline; filename="attachment"' });
});

test('file types come from the app', () => {
  const before = media.fileExtensions();
  media.setFileExtensions(['ABC']);
  assert.ok(media.hasDownloadExtension('https://h/x.abc'));
  assert.ok(!media.hasDownloadExtension('https://h/x.zip'));
  media.setFileExtensions(before);
});

test('takes over only downloads that dlx can repeat', () => {
  const file = { url: 'https://h/get', finalUrl: 'https://cdn/x?sig=1', filename: 'a.ZIP' };
  const urls = (changes, posted = []) =>
    media.takeOverUrls({ ...file, ...changes }, new Set(posted));
  assert.deepEqual(urls({}), ['https://h/get', 'https://cdn/x?sig=1']);
  assert.deepEqual(urls({ finalUrl: file.url }), ['https://h/get']);
  assert.deepEqual(urls({}, ['https://h/get']), ['https://cdn/x?sig=1']);
  assert.deepEqual(urls({ filename: 'a.html' }), []);
  assert.deepEqual(urls({ filename: '', finalUrl: 'https://h/b.zip' }).length, 2);
  assert.deepEqual(urls({ url: 'blob:https://h/1', finalUrl: 'blob:https://h/1' }), []);
  assert.deepEqual(urls({ incognito: true }), []);
  assert.deepEqual(urls({ byExtensionId: 'other' }), []);
});

test('reads the name the server gives', () => {
  const name = (v) => media.nameFromHeaders(headers({ 'content-disposition': v }));
  assert.equal(name('attachment; filename="a; b.zip"'), 'a; b.zip');
  assert.equal(name('attachment; filename=plain.zip; size=3'), 'plain.zip');
  assert.equal(name(`attachment; filename="x.zip"; filename*=UTF-8''%C3%B6%20l.zip`), 'ö l.zip');
  assert.equal(name('attachment; filename="100%.zip"'), '100%.zip');
  assert.equal(name('attachment'), null);
});

test('size of the whole file, also from a partial response', () => {
  assert.equal(media.sizeFromHeaders(headers({ 'content-length': '10' })), 10);
  assert.equal(
    media.sizeFromHeaders(headers({ 'content-length': '10', 'content-range': 'bytes 0-9/500' })),
    500,
  );
  assert.equal(media.sizeFromHeaders([]), null);
});

test('leaves the name to the server unless it says nothing', () => {
  const choose = (url, pageTitle, serverName) =>
    media.chooseFilename({ url, pageTitle, serverName });
  assert.equal(choose('https://h/report.pdf', 'Reports'), undefined);
  assert.equal(choose('https://h/get?id=3', 'Reports'), undefined);
  assert.equal(choose('https://h/get?id=3', 'Reports', 'r.pdf'), 'r.pdf');
  assert.equal(choose('https://h/v/master.m3u8', 'Holiday - VideoSite'), 'Holiday.ts');
  assert.equal(choose('https://h/v/video.mp4', 'Holiday | VideoSite'), 'Holiday.mp4');
  assert.equal(choose('https://h/v/video.mp4', undefined), undefined);
});

test('a broken address does not throw', () => {
  assert.equal(media.nameFromUrl('https://h/%E0%A4%A.zip'), '%E0%A4%A.zip');
  assert.equal(media.nameFromUrl('nonsense'), null);
  assert.equal(media.extensionOf('nonsense'), '');
  assert.ok(!media.isWebUrl('blob:https://h/1'));
});
