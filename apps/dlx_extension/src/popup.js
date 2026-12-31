import { language, setLanguage, t } from './i18n.js';
import { categoryOf, countCategories, fold, matcher } from './list.js';
import { cleanTitle, nameFromUrl } from './media.js';
import { changeRules, isPaused, loadRules, pauseFor, setSite } from './rules.js';

const $ = (id) => document.getElementById(id);
const footer = document.querySelector('footer');

// Shorter lists are quicker to read than to search.
const MANY = 6;

const request = (name, data = {}) =>
  chrome.runtime.sendMessage({ request: name, ...data });

/**
 * @type {Map<string, {
 *   item: object, row: HTMLElement, category: string, text: string,
 *   error?: string, shown?: string
 * }>}
 */
const rows = new Map();
/** The same for downloads that don't come from this page. */
const others = new Map();
let downloads = new Map(); // url → download in the app
const selected = new Set(); // urls
let options = { takeOver: true, language: null };
let site = null;

const RUNNING = new Set(['queued', 'connecting', 'downloading']);
// What the button offers in the other states.
const RESUME = { idle: 'start', paused: 'resume', failed: 'tryAgain', cancelled: 'startAgain' };

/** Fills in the texts that are always the same. */
function translate(root) {
  for (const el of root.querySelectorAll('[data-t]')) el.textContent = t(el.dataset.t);
  for (const el of root.querySelectorAll('[data-t-title]')) el.title = t(el.dataset.tTitle);
  for (const el of root.querySelectorAll('[data-t-label]')) el.ariaLabel = t(el.dataset.tLabel);
  for (const el of root.querySelectorAll('[data-t-placeholder]')) {
    el.placeholder = t(el.dataset.tPlaceholder);
  }
}

function applyOptions(changed) {
  options = changed;
  setLanguage(options.language);
  document.documentElement.lang = language();
  translate(document);
  translate($('item').content);
}

const formatNumber = (value, digits) =>
  value.toLocaleString(language(), { minimumFractionDigits: digits, maximumFractionDigits: digits });

function formatSize(bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let unit = 0;
  for (; bytes >= 1024 && unit < units.length - 1; unit++) bytes /= 1024;
  return `${formatNumber(bytes, unit === 0 ? 0 : 1)} ${units[unit]}`;
}

function hostOf(url) {
  return new URL(url).host;
}

function describe(item) {
  return [
    item.isHls ? t('stream') : null,
    item.size ? formatSize(item.size) : null,
    item.label && item.label !== nameFromUrl(item.url) ? item.label : null,
    hostOf(item.url),
  ]
    .filter(Boolean)
    .join(' · ');
}

// ---- Rows -------------------------------------------------------------------

// Names come from web pages, so they are only ever set as text.
function createEntry(item) {
  const row = $('item').content.cloneNode(true).querySelector('li');
  const name =
    (item.isHls ? cleanTitle(item.pageTitle) : null) ??
    item.serverName ?? nameFromUrl(item.url) ?? item.url;
  const entry = {
    item,
    row,
    category: categoryOf(item),
    text: fold([name, item.label ?? '', item.url].join(' ')),
  };
  row.querySelector('.name').textContent = name;
  row.title = item.url;
  /** Asks the app, which answers only if something goes wrong. */
  const control = (what) => {
    entry.error = undefined;
    updateRow(entry);
    void request(what, { id: downloads.get(item.url).id });
  };
  row.querySelector('.add').onclick = () => {
    const download = downloads.get(item.url);
    if (!download) return add([item.url], false);
    control(RUNNING.has(download.state) ? 'pause' : 'resume');
  };
  row.querySelector('.window').onclick = () => add([item.url], true);
  row.querySelector('.open').onclick = () => control('open');
  row.querySelector('.reveal').onclick = () => control('reveal');
  const pick = row.querySelector('.pick');
  pick.ariaLabel = t('select', { name });
  pick.onchange = () => {
    if (pick.checked) selected.add(item.url);
    else selected.delete(item.url);
    updateFooter();
  };
  return entry;
}

function updateRow(entry) {
  const { item, row, error } = entry;
  const download = downloads.get(item.url);
  // Most rows are the same as before when progress comes in.
  const shown = JSON.stringify([error, download, language()]);
  if (entry.shown === shown) return;
  entry.shown = shown;
  const done = download?.state === 'completed';
  const canOpen = done && !!download.canOpen;
  const detail = row.querySelector('.detail');
  const bar = row.querySelector('progress');
  const button = row.querySelector('.add');
  row.classList.toggle('failed', !!error || download?.state === 'failed');
  row.classList.toggle('done', done && !error);
  button.hidden = done;
  button.classList.toggle('primary', !download);
  button.textContent = t(
    !download ? 'download' : RUNNING.has(download.state) ? 'pause' : (RESUME[download.state] ?? 'resume'),
  );
  row.querySelector('.window').hidden = !!download;
  row.querySelector('.open').hidden = row.querySelector('.reveal').hidden = !canOpen;
  row.querySelector('.pick').disabled = !!download;
  bar.hidden = !download || done;
  if (download?.percent != null) bar.value = download.percent;
  else bar.removeAttribute('value');
  if (error) {
    detail.textContent = error;
  } else if (download) {
    const size = download.totalBytes ?? item.size;
    detail.textContent = [
      t(download.state),
      download.percent != null && !done ? `${formatNumber(download.percent, 1)}%` : null,
      size ? formatSize(size) : null,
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
    const entry = createEntry({ url, serverName: filename });
    others.set(url, entry);
    $('others').append(entry.row);
  }
  $('others-title').hidden = $('others').hidden = !others.size;
  others.forEach(updateRow);
}

// ---- Searching and selecting ------------------------------------------------

const isNew = (url) => !downloads.has(url);
const visible = () => [...rows].filter(([, { row }]) => !row.hidden).map(([url]) => url);

function updateTypes() {
  const counts = countCategories(rows.values());
  const choice = (value, text) => Object.assign(document.createElement('option'), { value, text });
  const before = $('type').value;
  $('type').replaceChildren(
    choice('', t('allTypes', { count: rows.size })),
    ...counts.map(([type, count]) => choice(type, t('typeCount', { type: t(type), count }))),
  );
  $('type').value = counts.some(([type]) => type === before) ? before : '';
  $('type').hidden = counts.length < 2;
}

function filter() {
  const many = rows.size >= MANY;
  const matches = many ? matcher($('search').value, $('type').value) : () => true;
  for (const entry of rows.values()) entry.row.hidden = !matches(entry);
  if (rows.size) setText($('message'), visible().length ? '' : t('noMatch'));
  updateFooter();
}

/** The addresses the button in the footer downloads, and its name. */
function wanted() {
  for (const url of selected) if (!rows.has(url) || !isNew(url)) selected.delete(url);
  if (selected.size) return { urls: [...selected], key: 'downloadSelected' };
  const shown = visible();
  return {
    urls: shown.filter(isNew),
    key: shown.length < rows.size ? 'downloadShown' : 'downloadAll',
  };
}

function updateFooter() {
  const { urls, key } = wanted();
  $('add-all').disabled = !urls.length;
  $('add-all').textContent = t(key, { count: urls.length });
  const choices = visible().filter(isNew);
  const count = choices.filter((url) => selected.has(url)).length;
  $('select-all').disabled = !choices.length;
  $('select-all').checked = count > 0 && count === choices.length;
  $('select-all').indeterminate = count > 0 && count < choices.length;
  for (const [url, { row }] of rows) row.querySelector('.pick').checked = selected.has(url);
}

$('search').oninput = $('type').onchange = filter;
$('select-all').onchange = () => {
  for (const url of visible().filter(isNew)) {
    if ($('select-all').checked) selected.add(url);
    else selected.delete(url);
  }
  updateFooter();
};
$('add-all').onclick = () => add(wanted().urls, false);

// ---- Taking over downloads --------------------------------------------------

let pauseEnd = null;

async function updateTakeOver() {
  const rules = await loadRules();
  const paused = isPaused(rules);
  const { until } = rules.pause ?? {};
  const active = options.takeOver && !paused;
  $('site-line').hidden = !active || !site;
  $('site').checked = !rules.sites.includes(site);
  $('site-text').textContent = t('takeOverSite', { site });
  $('pause').hidden = !active;
  if (!active) showPauseChoices(false);
  $('end-pause').hidden = !options.takeOver || !paused;
  const time = until
    ? new Date(until).toLocaleTimeString(language(), { timeStyle: 'short' })
    : null;
  setText(
    $('take-over-note'),
    !options.takeOver
      ? t('takeOverOff')
      : !paused ? '' : time ? t('pausedUntil', { time }) : t('pausedOpen'),
  );
  clearTimeout(pauseEnd);
  if (paused && until) pauseEnd = setTimeout(updateTakeOver, until - Date.now());
}

function showPauseChoices(open) {
  $('pause-choices').hidden = !open;
  $('pause').ariaExpanded = String(open);
}

async function setPause(pause) {
  await changeRules(() => ({ pause }));
  await updateTakeOver();
  // The button that was pressed is gone.
  $(pause ? 'end-pause' : 'pause').focus();
}

$('site').onchange = () => setSite(site, $('site').checked);
$('pause').onclick = () => showPauseChoices($('pause-choices').hidden);
$('pause-hour').onclick = () => setPause(pauseFor(1));
$('pause-open').onclick = () => setPause(pauseFor(null));
$('end-pause').onclick = () => setPause(null);

// ---- Everything together ----------------------------------------------------

function setText(element, text) {
  element.hidden = !text;
  element.textContent = text;
}

function render() {
  updateOthers();
  rows.forEach(updateRow);
  updateFooter();
}

/** In turn: the app keeps them in the order they arrive. */
async function add(urls, openDialog) {
  for (const url of urls) {
    const entry = rows.get(url);
    if (!entry) continue; // cleared meanwhile
    entry.error = undefined;
    const { error } = await request('add', { item: entry.item, openDialog });
    entry.error = error ?? undefined;
    selected.delete(url);
    updateRow(entry);
  }
  render();
}

function setDownloads(list) {
  // Newest first; of the same address the newest counts.
  downloads = new Map(list.toReversed().map((d) => [d.url, d]));
  render();
}

async function load() {
  const state = await request('state');
  applyOptions(state.options);
  site = state.site;
  const { connected } = state;
  $('show').hidden = $('take-over').hidden = !connected;
  $('start').hidden = connected;
  if (!connected) {
    for (const id of ['tools', 'items', 'others-title', 'others']) $(id).hidden = true;
    footer.hidden = true;
    return setText($('message'), t('notRunning'));
  }
  await updateTakeOver();
  rows.clear();
  others.clear();
  $('others').replaceChildren();
  for (const item of state.items) rows.set(item.url, createEntry(item));
  $('items').replaceChildren(...[...rows.values()].map(({ row }) => row));
  const many = rows.size >= MANY;
  $('tools').hidden = $('select-line').hidden = !many;
  $('items').classList.toggle('selectable', many);
  $('items').hidden = footer.hidden = !rows.size;
  setText($('message'), rows.size ? '' : t('nothingFound'));
  updateTypes();
  filter();
  setDownloads(state.downloads);
}

$('clear').onclick = async () => {
  await request('clear');
  await load();
};
$('show').onclick = async () => {
  await request('show');
  window.close();
};
$('start-app').onclick = () => request('start');

chrome.runtime.onMessage.addListener((message) => {
  switch (message.event) {
    case 'progress':
      return setDownloads(message.downloads);
    case 'connection':
    case 'options':
      return void load();
    case 'error':
      for (const entry of [...rows.values(), ...others.values()]) {
        if (downloads.get(entry.item.url)?.id !== message.id) continue;
        entry.error = message.error;
        updateRow(entry);
      }
  }
});

chrome.storage.local.get('options').then(({ options: stored }) => {
  applyOptions({ ...options, ...stored });
  if ($('items').hidden && $('start').hidden) setText($('message'), t('looking'));
  void load();
  // Also keeps the worker trying to reach the app while this is open.
  setInterval(() => $('show').hidden && void load(), 2000);
});
