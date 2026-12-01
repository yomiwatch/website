import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { run } from './release-to-versions.mjs';

const base = () => ({
  stable: { version: '0.1.0', date: '2026-11-01', notes: 'https://example.test/v0.1.0', highlights: ['old'] },
  prerelease: { version: '0.2.0-rc.1', date: '2026-12-01', notes: 'https://example.test/v0.2.0-rc.1', highlights: [] },
  tv: { minServerApiLevel: 1, planned: null },
  connect: { minServerApiLevel: 1, planned: { minServerApiLevel: 2, from: '2028-03-01' } },
});

function setup(initial, release) {
  const file = join(mkdtempSync(join(tmpdir(), 'versions-')), 'versions.json');
  writeFileSync(file, JSON.stringify(initial, null, 2) + '\n');
  const calls = [];
  const gh = (tag) => { calls.push(tag); return release; };
  return { file, gh, calls };
}

const body = [
  'Intro text.', '', '## Highlights', '',
  '- First **bold** thing with [a link](https://x.test)',
  '* Second `code` thing', '- Third', '- Fourth', '- Fifth', '- Sixth', '',
  '## Other', '- not included',
].join('\n');

test('takes the highlights', () => {
  const { file, gh, calls } = setup(base(), {
    tagName: 'v0.2.0', publishedAt: '2027-01-10T23:30:00Z', isPrerelease: false,
    url: 'https://github.com/yomiwatch/yomi-server/releases/tag/v0.2.0', body,
  });
  run('v0.2.0', { file, gh });
  assert.deepEqual(calls, ['v0.2.0']);
  const text = readFileSync(file, 'utf8');
  assert.ok(text.endsWith('}\n'));
  const v = JSON.parse(text);
  assert.deepEqual(v.stable, {
    version: '0.2.0', date: '2027-01-10',
    notes: 'https://github.com/yomiwatch/yomi-server/releases/tag/v0.2.0',
    highlights: ['First bold thing with a link', 'Second code thing', 'Third', 'Fourth', 'Fifth'],
  });
});

test('stable clears an older prerelease', () => {
  const rel = (tag, pre) => ({ tagName: tag, publishedAt: '2027-01-10T00:00:00Z', isPrerelease: pre, url: 'u', body: '' });
  let t = setup(base(), rel('v0.2.0', false));
  run('v0.2.0', t);
  assert.equal(JSON.parse(readFileSync(t.file, 'utf8')).prerelease, null);
  // a newer prerelease stays
  const b = base(); b.prerelease.version = '0.3.0-rc.1';
  t = setup(b, rel('v0.2.0', false));
  run('v0.2.0', t);
  assert.equal(JSON.parse(readFileSync(t.file, 'utf8')).prerelease.version, '0.3.0-rc.1');
  // a prerelease goes into prerelease and leaves stable alone
  t = setup(base(), rel('v0.3.0-rc.1', true));
  run('v0.3.0-rc.1', t);
  const v = JSON.parse(readFileSync(t.file, 'utf8'));
  assert.equal(v.prerelease.version, '0.3.0-rc.1');
  assert.equal(v.stable.version, '0.1.0');
  assert.deepEqual(v.prerelease.highlights, []);
});

test('keeps tv and connect', () => {
  const t = setup(base(), { tagName: 'v0.2.0', publishedAt: '2027-01-10T00:00:00Z', isPrerelease: false, url: 'u', body });
  run('v0.2.0', t);
  const v = JSON.parse(readFileSync(t.file, 'utf8'));
  assert.deepEqual(v.tv, base().tv);
  assert.deepEqual(v.connect, base().connect);
});

test('does not replace a newer release with an older one', () => {
  const rel = (tag, pre) => ({ tagName: tag, publishedAt: '2027-02-01T00:00:00Z', isPrerelease: pre, url: 'u', body: '' });
  let t = setup(base(), rel('v0.0.9', false));
  run('v0.0.9', t);
  assert.deepEqual(JSON.parse(readFileSync(t.file, 'utf8')), base());
  t = setup(base(), rel('v0.2.0-beta.3', true));
  run('v0.2.0-beta.3', t);
  assert.deepEqual(JSON.parse(readFileSync(t.file, 'utf8')), base());
  // a late prerelease of a version that is already stable
  t = setup(base(), rel('v0.1.0-rc.9', true));
  run('v0.1.0-rc.9', t);
  assert.deepEqual(JSON.parse(readFileSync(t.file, 'utf8')), base());
  // the same version again is rewritten
  t = setup(base(), rel('v0.1.0', false));
  run('v0.1.0', t);
  assert.deepEqual(JSON.parse(readFileSync(t.file, 'utf8')).stable.highlights, []);
});

test('keeps underscores inside words', () => {
  const t = setup(base(), { tagName: 'v0.2.0', publishedAt: '2027-01-10T00:00:00Z', isPrerelease: false, url: 'u',
    body: '## Highlights\n- Raised `max_open_files` and _emphasis_ and __strong__ in snake_case_name\n' });
  run('v0.2.0', t);
  assert.deepEqual(JSON.parse(readFileSync(t.file, 'utf8')).stable.highlights,
    ['Raised max_open_files and emphasis and strong in snake_case_name']);
});
