// Sorting out what was found on a page. No extension APIs in here.

import { extensionOf } from './media.js';

const TYPES = {
  video: 'mp4 mkv avi mov webm flv wmv m4v ts m3u8',
  audio: 'mp3 flac aac wav ogg opus m4a',
  archive: 'zip gz tar rar 7z bz2 xz zst tgz iso img',
  document: 'pdf epub mobi djvu doc docx xls xlsx ppt pptx odt ods txt md csv',
  program: 'exe msi deb rpm apk pkg dmg appimage',
  image: 'jpg jpeg png gif webp svg avif bmp',
};

/** All types, in the order they are offered. */
export const CATEGORIES = [...Object.keys(TYPES), 'other'];

const byExtension = new Map(
  Object.entries(TYPES).flatMap(([type, list]) => list.split(' ').map((e) => [e, type])),
);

export function categoryOf({ url, serverName, mime, isHls }) {
  if (isHls) return 'video';
  const named = /\.(\w+)$/.exec(serverName ?? '')?.[1].toLowerCase();
  const known = byExtension.get(named) ?? byExtension.get(extensionOf(url));
  if (known) return known;
  const kind = /^(video|audio|image)\//.exec(mime ?? '')?.[1];
  if (kind) return kind;
  if (/^application\/(zip|x-rar|x-7z)/.test(mime ?? '')) return 'archive';
  return mime?.startsWith('application/pdf') ? 'document' : 'other';
}

/** Without case and accents, so "istanbul" finds "İstanbul". */
export const fold = (text) =>
  text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replaceAll('ı', 'i');

/** A test for entries with a folded `text` and a `category`. */
export function matcher(query, category) {
  const words = fold(query).split(/\s+/).filter(Boolean);
  return (entry) =>
    (!category || entry.category === category) && words.every((w) => entry.text.includes(w));
}

/** How many entries there are of each type, only the types that occur. */
export function countCategories(entries) {
  const counts = Object.fromEntries(CATEGORIES.map((c) => [c, 0]));
  for (const { category } of entries) counts[category]++;
  return Object.entries(counts).filter(([, count]) => count);
}
