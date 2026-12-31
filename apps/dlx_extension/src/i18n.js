// The texts people see. A new language is a file in languages/ and a line here.

import en from './languages/en.js';
import tr from './languages/tr.js';

export const LANGUAGES = { en, tr };

/** The best match for codes such as "tr" or "tr-TR", in order of preference. */
export function pickLanguage(...wanted) {
  for (const code of wanted) {
    const base = code?.toLowerCase().split(/[-_]/)[0];
    if (Object.hasOwn(LANGUAGES, base ?? '')) return base;
  }
  return 'en';
}

let current = pickLanguage(globalThis.navigator?.language);

export const language = () => current;

/** Without a [code] the browser's language counts. */
export function setLanguage(code) {
  current = pickLanguage(code, globalThis.navigator?.language);
}

export function t(key, values = {}) {
  return LANGUAGES[current][key].replace(/\{(\w+)\}/g, (_, name) => values[name]);
}
