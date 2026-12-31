// Hands downloads that Chrome begins over to dlx.

import { takeOverUrls } from './media.js';

const MAX_POSTED = 100;

/**
 * Asks [takeOver] about every download, with the addresses to try. Chrome holds
 * the download meanwhile (up to 15 seconds) and carries on unless it was taken.
 */
export function watchDownloads(takeOver) {
  const posted = new Set();
  chrome.webRequest.onBeforeRequest.addListener(
    ({ method, url }) => {
      posted.delete(url);
      if (method === 'GET') return;
      posted.add(url);
      if (posted.size > MAX_POSTED) posted.delete(posted.values().next().value);
    },
    { urls: ['http://*/*', 'https://*/*'], types: ['main_frame', 'sub_frame'] },
  );

  chrome.downloads.onDeterminingFilename.addListener((download, suggest) => {
    void (async () => {
      const taken = await takeOver(download, () => takeOverUrls(download, posted)).catch(
        () => false,
      );
      if (!taken) return suggest();
      await chrome.downloads.cancel(download.id).catch(() => {});
      await chrome.downloads.erase({ id: download.id });
    })();
    return true;
  });
}
