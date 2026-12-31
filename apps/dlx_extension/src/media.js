// What counts as a download and what to call it. No extension APIs in here.

const DEFAULT_EXTENSIONS = [
  'mp4', 'mkv', 'avi', 'mov', 'webm', 'flv', 'wmv', 'm4v', 'ts', 'm3u8',
  'mp3', 'flac', 'aac', 'wav', 'ogg', 'opus', 'm4a',
  'zip', 'gz', 'tar', 'rar', '7z', 'bz2', 'xz', 'zst',
  'iso', 'dmg', 'img', 'pkg', 'exe', 'msi', 'deb', 'rpm', 'apk',
  'pdf', 'epub', 'mobi', 'djvu', 'torrent',
];

const DOWNLOAD_TYPES = [
  'video/', 'audio/', 'application/octet-stream',
  'application/zip', 'application/x-rar', 'application/x-7z',
  'application/pdf', 'application/x-bittorrent',
];

let extensions = new Set(DEFAULT_EXTENSIONS);

/** Uses the file types from the app's settings. */
export function setFileExtensions(list) {
  extensions = new Set(list.map((e) => e.toLowerCase()));
}

export function fileExtensions() {
  return [...extensions];
}

export function extensionOf(url) {
  try {
    const name = new URL(url).pathname.split('/').pop();
    return /\.(\w+)$/.exec(name)?.[1].toLowerCase() ?? '';
  } catch {
    return '';
  }
}

export const isWebUrl = (url) => /^https?:\/\//i.test(url ?? '');

export const hasDownloadExtension = (url) => extensions.has(extensionOf(url));

// Pieces of an HLS stream; the master playlist is the one to download.
// seg-1-v1-a1.ts, 00001.ts, chunk-0001.ts
const HLS_SEGMENT = /\/(seg-\d|chunk-\d|\d{3,})\b.*\.ts(\?|$)/i;
// index-v1-a1.m3u8, chunklist_b800000.m3u8
const HLS_SUBLIST = /\/(index-|chunklist|media_\d)/i;

const headerOf = (headers, name) =>
  headers?.find((h) => h.name.toLowerCase() === name)?.value ?? '';

export function isDownloadable(url, responseHeaders) {
  if (HLS_SEGMENT.test(url)) return false;
  if (extensionOf(url) === 'm3u8' && HLS_SUBLIST.test(url)) return false;
  if (hasDownloadExtension(url)) return true;
  const type = headerOf(responseHeaders, 'content-type').toLowerCase();
  if (DOWNLOAD_TYPES.some((t) => type.startsWith(t))) return true;
  return /^\s*attachment/i.test(headerOf(responseHeaders, 'content-disposition'));
}

function decode(text) {
  try {
    return decodeURIComponent(text);
  } catch {
    return text; // a stray % is not worth losing the download over
  }
}

export function nameFromUrl(url) {
  try {
    return decode(new URL(url).pathname.split('/').pop()) || null;
  } catch {
    return null;
  }
}

export const typeFromHeaders = (responseHeaders) =>
  headerOf(responseHeaders, 'content-type').toLowerCase() || null;

/** The name the server gives a file in Content-Disposition, if it does. */
export function nameFromHeaders(responseHeaders) {
  const value = headerOf(responseHeaders, 'content-disposition');
  const extended = /filename\*\s*=\s*[\w-]*'[^']*'([^;]+)/i.exec(value);
  if (extended) return decode(extended[1].trim());
  const plain = /filename\s*=\s*(?:"([^"]*)"|([^;]+))/i.exec(value);
  return (plain?.[1] ?? plain?.[2])?.trim() || null;
}

export function sizeFromHeaders(responseHeaders) {
  // A partial response says how large the whole file is.
  const total = /\/(\d+)$/.exec(headerOf(responseHeaders, 'content-range'))?.[1];
  const size = parseInt(total ?? headerOf(responseHeaders, 'content-length'), 10);
  return Number.isNaN(size) ? null : size;
}

/**
 * Where dlx could get a download that Chrome has begun, best address first, or
 * nothing if it should stay in Chrome. [posted] holds the addresses that were
 * requested with a form, which can't be repeated.
 */
export function takeOverUrls(download, posted) {
  // Private windows leave no traces, a list in another program would be one.
  if (download.incognito || download.byExtensionId) return [];
  const { url, finalUrl, filename } = download;
  const type = /\.(\w+)$/.exec(filename ?? '')?.[1].toLowerCase() ?? extensionOf(finalUrl ?? url);
  if (!extensions.has(type)) return [];
  // The first address outlives a redirect to a link that expires.
  return [...new Set([url, finalUrl])].filter((u) => isWebUrl(u) && !posted.has(u));
}

const GENERIC_NAME = /^(master|index|playlist|stream|video|audio|media|hls)(\.\w+)?$/i;

/** "Holiday - VideoSite" → "Holiday" */
export function cleanTitle(title) {
  return title?.split(/\s[|\-–—]\s/)[0].trim() || null;
}

/**
 * The file name to ask for, or undefined to leave it to the server. Many
 * players use the same name for every video; the page's title is better then.
 */
export function chooseFilename({ url, serverName, pageTitle }) {
  if (serverName) return serverName;
  const name = nameFromUrl(url);
  const title = cleanTitle(pageTitle);
  if (!title || (name && !GENERIC_NAME.test(name))) return undefined;
  const extension = extensionOf(url);
  if (!extension) return undefined;
  return `${title}.${extension === 'm3u8' ? 'ts' : extension}`;
}
