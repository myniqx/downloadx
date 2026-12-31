import { capturedIn, clearCaptured, watchRequests } from './captured.js';
import {
  addDownload, isConnected, send, startConnection, takeOverDownload,
} from './connection.js';
import {
  chooseFilename, cleanTitle, fileExtensions, hasDownloadExtension, isWebUrl, setFileExtensions,
} from './media.js';
import { setLanguage, t } from './i18n.js';
import { loadRules, mayTakeOver, siteOf } from './rules.js';
import { watchDownloads } from './takeover.js';

// ---- Settings from the app --------------------------------------------------

let monitor = true;
let takeOver = true;
let minSize = 0;
let language = null;
let downloads = [];

function applyOptions(options) {
  const { fileExtensions: types, browseMonitor, takeOver: take, takeOverMinSize } = options;
  if (Array.isArray(types)) setFileExtensions(types);
  if (typeof browseMonitor === 'boolean') monitor = browseMonitor;
  if (typeof take === 'boolean') takeOver = take;
  if (typeof takeOverMinSize === 'number') minSize = takeOverMinSize;
  language = options.language ?? null;
  setLanguage(language);
  // Fails before the extension is installed completely.
  chrome.contextMenus.update('download', { title: t('contextMenu') }, () => chrome.runtime.lastError);
}

/** What the popup needs to know of them. */
const popupOptions = () => ({ takeOver, language });

// Kept on disk, so they also hold while the app isn't running.
const ready = chrome.storage.local.get('options').then(({ options }) => {
  applyOptions(options ?? {});
});

startConnection((message) => {
  switch (message.type) {
    case 'handshake':
    case 'options':
      void ready.then(() => {
        applyOptions(message.options);
        void chrome.storage.local.set({ options: message.options });
        tellPopup({ event: 'options', options: popupOptions() });
      });
      break;
    case 'error':
      if (message.id) tellPopup({ event: 'error', id: message.id, error: message.message });
      break;
    case 'progress':
      downloads = message.downloads;
      tellPopup({ event: 'progress', downloads });
      break;
    case 'connected':
    case 'disconnected':
      downloads = [];
      tellPopup({ event: 'connection', connected: isConnected() });
      break;
  }
});

function tellPopup(message) {
  // Fails while the popup is closed.
  chrome.runtime.sendMessage(message).catch(() => {});
}

// ---- Badge ------------------------------------------------------------------

async function updateBadge(tabId) {
  const count = (await capturedIn(tabId)).length;
  await Promise.all([
    chrome.action.setBadgeText({ text: count ? String(count) : '', tabId }),
    chrome.action.setBadgeBackgroundColor({ color: '#2b62e3', tabId }),
    chrome.action.setTitle({ title: 'dlx', tabId }),
  ]).catch(() => {}); // the tab is gone
}

/** For problems that come up while the popup is closed. */
async function flagProblem(tabId, text) {
  await Promise.all([
    chrome.action.setBadgeText({ text: '!', tabId }),
    chrome.action.setBadgeBackgroundColor({ color: '#c62f33', tabId }),
    chrome.action.setTitle({ title: t('problem', { text }), tabId }),
  ]).catch(() => {});
}

watchRequests({
  enabled: () => ready.then(() => monitor),
  onCaptured: updateBadge,
});
chrome.tabs.onActivated.addListener(({ tabId }) => void updateBadge(tabId));

// ---- Adding downloads -------------------------------------------------------

/** What the browser would send, for links it has not requested itself. */
async function browserHeaders(url, page) {
  const cookies = await chrome.cookies.getAll({ url }).catch(() => []);
  return {
    'User-Agent': navigator.userAgent,
    ...(isWebUrl(page) ? { Referer: page } : {}),
    ...(cookies.length
      ? { Cookie: cookies.map((c) => `${c.name}=${c.value}`).join('; ') }
      : {}),
  };
}

async function add(item, { page, openDialog }) {
  if (!isWebUrl(item.url)) return t('pageOnly');
  return addDownload({
    url: item.url,
    openDialog,
    options: {
      filename: chooseFilename(item),
      description: cleanTitle(item.pageTitle) ?? undefined,
      headers: item.headers ?? (await browserHeaders(item.url, page)),
      metadata: { source: 'browser', ...(isWebUrl(page) ? { page } : {}) },
    },
  });
}

/** The site a download belongs to: some pages hide that they are the referrer. */
async function originOf({ referrer, url }) {
  return siteOf(referrer) ?? siteOf((await activeTab().catch(() => null))?.url) ?? siteOf(url);
}

watchDownloads(async (download, urls) => {
  await ready;
  if (!takeOver) return false;
  const allowed = mayTakeOver(await loadRules(), {
    site: await originOf(download),
    size: download.totalBytes,
    minSize,
  });
  if (!allowed) return false;
  const page = download.referrer;
  for (const url of urls()) {
    const error = await takeOverDownload({
      url,
      size: download.totalBytes,
      options: {
        filename: download.filename || undefined,
        headers: await browserHeaders(url, page),
        metadata: { source: 'browser', ...(isWebUrl(page) ? { page } : {}) },
      },
    });
    if (!error) return true;
  }
  return false;
});

// ---- Context menu -----------------------------------------------------------

chrome.runtime.onInstalled.addListener(async () => {
  await ready;
  chrome.contextMenus.create({
    id: 'download',
    title: t('contextMenu'),
    contexts: ['link', 'video', 'audio', 'image'],
  });
});

chrome.contextMenus.onClicked.addListener(async ({ linkUrl, srcUrl }, tab) => {
  // A picture that links to a file: the file is what people are after.
  const url = linkUrl && hasDownloadExtension(linkUrl) ? linkUrl : (srcUrl ?? linkUrl);
  const seen = (await capturedIn(tab.id)).find((item) => item.url === url);
  const error = await add(seen ?? { url, pageTitle: tab.title }, {
    page: tab.url,
    openDialog: true,
  });
  await (error ? flagProblem(tab.id, error) : updateBadge(tab.id));
});

// ---- Requests from the popup ------------------------------------------------

const activeTab = async () =>
  (await chrome.tabs.query({ active: true, currentWindow: true }))[0];

/** Runs in the page. */
function findLinks(types) {
  const links = new Map();
  for (const a of document.querySelectorAll('a[href]')) {
    if (!/^https?:$/.test(a.protocol) || links.has(a.href)) continue;
    const type = /\.(\w+)$/.exec(a.pathname)?.[1].toLowerCase();
    if (!types.includes(type)) continue;
    links.set(a.href, { url: a.href, label: a.textContent.trim().replace(/\s+/g, ' ') });
  }
  return [...links.values()];
}

async function itemsIn(tab) {
  await ready;
  if (!tab) return [];
  const items = await capturedIn(tab.id);
  if (!monitor) return items;
  const seen = new Set(items.map((i) => i.url));
  const [scan] = await chrome.scripting
    .executeScript({ target: { tabId: tab.id }, func: findLinks, args: [fileExtensions()] })
    .catch(() => []); // browser pages can't be scanned
  return [...items, ...(scan?.result ?? []).filter((link) => !seen.has(link.url))];
}

const requests = {
  state: async () => {
    const tab = await activeTab();
    const items = await itemsIn(tab);
    return {
      connected: isConnected(),
      options: popupOptions(),
      site: siteOf(tab?.url),
      downloads,
      items,
    };
  },
  add: async ({ item, openDialog }) => ({
    error: await add(item, { page: (await activeTab())?.url, openDialog }),
  }),
  clear: async () => {
    const tab = await activeTab();
    await clearCaptured(tab.id);
    await updateBadge(tab.id);
    return {};
  },
  pause: async ({ id }) => ({ sent: await send({ action: 'pause', id }) }),
  resume: async ({ id }) => ({ sent: await send({ action: 'resume', id }) }),
  open: async ({ id }) => ({ sent: await send({ action: 'open', id }) }),
  reveal: async ({ id }) => ({ sent: await send({ action: 'show-in-folder', id }) }),
  // Browsers hand such an address to its program and stay on the page.
  start: async () => {
    await chrome.tabs.update((await activeTab()).id, { url: 'dlx://open' });
    return {};
  },
  show: async () => ({ sent: await send({ action: 'show' }) }),
};

chrome.runtime.onMessage.addListener((message, _sender, reply) => {
  const run = requests[message.request];
  if (!run) return false;
  run(message).then(reply, (error) => reply({ error: String(error) }));
  return true;
});
