import assert from 'node:assert/strict';
import test from 'node:test';

import { LANGUAGES, language, pickLanguage, setLanguage, t } from '../src/i18n.js';

const placeholders = (text) => (text.match(/\{\w+\}/g) ?? []).sort();

test('every language has the same texts and placeholders', () => {
  const { en } = LANGUAGES;
  for (const [code, texts] of Object.entries(LANGUAGES)) {
    assert.deepEqual(Object.keys(texts).sort(), Object.keys(en).sort(), code);
    for (const key of Object.keys(en)) {
      assert.ok(texts[key].trim(), `${code}: ${key}`);
      assert.deepEqual(placeholders(texts[key]), placeholders(en[key]), `${code}: ${key}`);
    }
  }
});

test('finds the language', () => {
  assert.equal(pickLanguage('tr-TR'), 'tr');
  assert.equal(pickLanguage(null, 'TR'), 'tr');
  assert.equal(pickLanguage('xx', 'tr'), 'tr');
  assert.equal(pickLanguage('constructor', undefined), 'en');
});

test('switches and fills in values', () => {
  setLanguage('tr');
  assert.equal(language(), 'tr');
  assert.equal(t('contextMenu'), 'dlx ile indir');
  setLanguage('en');
  assert.equal(t('select', { name: '$& {x}' }), 'Select $& {x}');
});
