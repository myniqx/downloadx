// Downloads seen in the network traffic of each tab.

import {
  extensionOf, isDownloadable, nameFromHeaders, sizeFromHeaders, typeFromHeaders,
} from './media.js';

// Sites that need a login need these from the browser as well.
const FORWARDED_HEADERS = new Set(['cookie', 'referer', 'authorization', 'user-agent', 'origin']);

// Kept in memory-only storage too: Chrome stops the worker when it is idle.
const captured = new Map(); // tab id → Map(url → item)
const key = (tabId) => `captured:${tabId}`;
const restored = chrome.storage.session.get(null).then((stored) => {
  for (const [name, items] of Object.entries(stored)) {
    if (!name.startsWith('captured:')) continue;
    captured.set(Number(name.slice(9)), new Map(items.map((i) => [i.url, i])));
  }
});

export async function capturedIn(tabId) {
  await restored;
  return [...(captured.get(tabId)?.values() ?? [])];
}

export async function clearCaptured(tabId) {
  await restored;
  captured.delete(tabId);
  await chrome.storage.session.remove(key(tabId));
}

async function remember(item, tabId) {
  await restored;
  const items = captured.get(tabId) ?? new Map();
  captured.set(tabId, items);
  if (items.has(item.url)) return false;
  items.set(item.url, item);
  await chrome.storage.session.set({ [key(tabId)]: [...items.values()] });
  return true;
}

/** Calls [onCaptured] with the tab id for every new download. */
export function watchRequests({ enabled, onCaptured }) {
  const urls = ['http://*/*', 'https://*/*'];
  const requestHeaders = new Map(); // request id → headers

  chrome.webRequest.onSendHeaders.addListener(
    (request) => {
      if (request.method !== 'GET' || request.tabId < 0) return;
      requestHeaders.set(request.requestId, request.requestHeaders ?? []);
    },
    { urls },
    ['extraHeaders', 'requestHeaders'],
  );

  chrome.webRequest.onHeadersReceived.addListener(
    (response) => {
      const sent = requestHeaders.get(response.requestId);
      if (!sent) return;
      requestHeaders.delete(response.requestId);
      const { url, tabId, statusCode, responseHeaders } = response;
      if (statusCode >= 300 || !isDownloadable(url, responseHeaders)) return;
      void (async () => {
        if (!(await enabled())) return;
        const tab = await chrome.tabs.get(tabId).catch(() => null);
        const item = {
          url,
          serverName: nameFromHeaders(responseHeaders),
          size: sizeFromHeaders(responseHeaders),
          mime: typeFromHeaders(responseHeaders),
          pageTitle: tab?.title ?? null,
          isHls: extensionOf(url) === 'm3u8',
          headers: Object.fromEntries(
            sent
              .filter((h) => FORWARDED_HEADERS.has(h.name.toLowerCase()))
              .map((h) => [h.name, h.value]),
          ),
        };
        if (await remember(item, tabId)) onCaptured(tabId);
      })();
    },
    { urls },
    ['extraHeaders', 'responseHeaders'],
  );

  chrome.webRequest.onErrorOccurred.addListener(
    ({ requestId }) => requestHeaders.delete(requestId),
    { urls },
  );
  chrome.tabs.onRemoved.addListener((tabId) => void clearCaptured(tabId));
}
