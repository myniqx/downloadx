// When downloads stay in the browser although the app would take them over.

/** @typedef {{sites: string[], pause: {until: number | null} | null}} Rules */

const EMPTY = { sites: [], pause: null };
const HOUR_MS = 60 * 60 * 1000;

/** The host of a web page, or null for anything else. */
export function siteOf(url) {
  if (!/^https?:/i.test(url ?? '') || !URL.canParse(url)) return null;
  return new URL(url).hostname.replace(/^www\./, '');
}

/** A pause without an end lasts until the user turns it off. */
export const isPaused = ({ pause }, now = Date.now()) =>
  !!pause && (pause.until === null || now < pause.until);

export const pauseFor = (hours, now = Date.now()) => ({
  until: hours === null ? null : now + hours * HOUR_MS,
});

/** [size] is unknown when it isn't positive; dlx takes those over. */
export function mayTakeOver(rules, { site, size, minSize = 0, now }) {
  if (isPaused(rules, now) || rules.sites.includes(site)) return false;
  return !(size > 0 && size < minSize);
}

export async function loadRules() {
  return { ...EMPTY, ...(await chrome.storage.local.get('rules')).rules };
}

/** @param {(rules: Rules) => Partial<Rules>} change */
export async function changeRules(change) {
  const rules = await loadRules();
  await chrome.storage.local.set({ rules: { ...rules, ...change(rules) } });
}

export const setSite = (site, allowed) =>
  changeRules(({ sites }) => ({
    sites: [...sites.filter((s) => s !== site), ...(allowed ? [] : [site])],
  }));
