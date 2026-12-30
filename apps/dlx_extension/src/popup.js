import { cleanTitle, nameFromUrl } from './media.js';

const $ = (id) => document.getElementById(id);
const footer = document.querySelector('footer');

const request = (name, data = {}) =>
  chrome.runtime.sendMessage({ request: name, ...data });

/** @type {Map<string, {item: object, row: HTMLElement, error?: string}>} */
const rows = new Map();
/** The same for downloads that don't come from this page. */
const others = new Map();
let downloads = new Map(); // url → download in the app

const LABELS = {
  idle: 'In the list',
  queued: 'Queued',
  connecting: 'Connecting',
  downloading: 'Downloading',
  paused: 'Paused',
  completed: 'Completed',
  failed: 'Failed',
  cancelled: 'Cancelled',
};

const RUNNING = new Set(['queued', 'connecting', 'downloading']);
// What the button offers in the other states; there is nothing to do when done.
const RESUME = { idle: 'Start', paused: 'Resume', failed: 'Try again', cancelled: 'Start again' };

function formatSize(bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let unit = 0;
  for (; bytes >= 1024 && unit < units.length - 1; unit++) bytes /= 1024;
  return `${bytes.toFixed(unit === 0 ? 0 : 1)} ${units[unit]}`;
}

function hostOf(url) {
  return new URL(url).host;
}

function describe(item) {
  return [
    item.isHls ? 'Stream' : null,
    item.size ? formatSize(item.size) : null,
    item.label && item.label !== nameFromUrl(item.url) ? item.label : null,
    hostOf(item.url),
  ]
    .filter(Boolean)
    .join(' · ');
}

// Names come from web pages, so they are only ever set as text.
function createRow(item) {
  const row = $('item').content.cloneNode(true).querySelector('li');
  const name = item.serverName ?? nameFromUrl(item.url);
  row.querySelector('.name').textContent =
    (item.isHls ? cleanTitle(item.pageTitle) : null) ?? name ?? item.url;
  row.title = item.url;
  row.querySelector('.add').onclick = () => {
    const download = downloads.get(item.url);
    if (!download) return add(item.url, false);
    return request(RUNNING.has(download.state) ? 'pause' : 'resume', { id: download.id });
  };
  row.querySelector('.window').onclick = () => add(item.url, true);
  return row;
}

function updateRow({ item, row, error }) {
  const download = downloads.get(item.url);
  const detail = row.querySelector('.detail');
  const bar = row.querySelector('progress');
  const button = row.querySelector('.add');
  row.classList.toggle('failed', !!error || download?.state === 'failed');
  row.classList.toggle('done', download?.state === 'completed');
  button.hidden = download?.state === 'completed';
  button.classList.toggle('primary', !download);
  button.textContent = !download
    ? 'Download'
    : RUNNING.has(download.state)
      ? 'Pause'
      : RESUME[download.state];
  row.querySelector('.window').hidden = !!download && download.state !== 'completed';
  bar.hidden = !download || download.state === 'completed';
  if (download?.percent != null) bar.value = download.percent;
  else bar.removeAttribute('value');
  if (error) {
    detail.textContent = error;
  } else if (download) {
    detail.textContent = [
      LABELS[download.state] ?? download.state,
      download.percent != null && download.state !== 'completed'
        ? `${download.percent.toFixed(1)}%`
        : null,
      download.speed ? `${formatSize(download.speed)}/s` : null,
    ]
      .filter(Boolean)
      .join(' · ');
  } else {
    detail.textContent = describe(item);
  }
}

/** Lists what is under way in the app but wasn't found on this page. */
function updateOthers() {
  for (const [url, { row }] of others) {
    if (downloads.has(url) && !rows.has(url)) continue;
    row.remove();
    others.delete(url);
  }
  for (const { url, filename, state } of [...downloads.values()].reverse()) {
    if (rows.has(url) || others.has(url)) continue;
    if (state !== 'paused' && !RUNNING.has(state)) continue;
    const item = { url, serverName: filename };
    const entry = { item, row: createRow(item) };
    others.set(url, entry);
    $('others').append(entry.row);
  }
  $('others-title').hidden = $('others').hidden = !others.size;
  others.forEach(updateRow);
}

function render() {
  updateOthers();
  rows.forEach(updateRow);
  $('add-all').disabled = [...rows.keys()].every((url) => downloads.has(url));
}

async function add(url, openDialog) {
  const entry = rows.get(url);
  entry.error = undefined;
  const { error } = await request('add', { item: entry.item, openDialog });
  entry.error = error ?? undefined;
  render();
}

function setDownloads(list) {
  // Newest first; of the same address the newest counts.
  downloads = new Map(list.toReversed().map((d) => [d.url, d]));
  render();
}

function showMessage(text) {
  $('message').hidden = !text;
  $('message').textContent = text ?? '';
  $('items').hidden = footer.hidden = !!text;
}

async function load() {
  const state = await request('state');
  $('show').hidden = !state.connected;
  if (!state.connected) {
    $('others-title').hidden = $('others').hidden = true;
    return showMessage('dlx is not running. Start it and it will show up here.');
  }
  rows.clear();
  for (const item of state.items) rows.set(item.url, { item, row: createRow(item) });
  $('items').replaceChildren(...[...rows.values()].map(({ row }) => row));
  setDownloads(state.downloads);
  showMessage(rows.size ? null : 'No downloads found on this page.');
}

$('add-all').onclick = async () => {
  for (const url of rows.keys()) {
    if (!downloads.has(url)) await add(url, false);
  }
};
$('clear').onclick = async () => {
  await request('clear');
  await load();
};
$('show').onclick = async () => {
  await request('show');
  window.close();
};

chrome.runtime.onMessage.addListener((message) => {
  if (message.event === 'progress') setDownloads(message.downloads);
  if (message.event === 'connection') void load();
});

void load();
// Also keeps the worker trying to reach the app while this is open.
setInterval(() => $('show').hidden && void load(), 2000);
