// Writes one GitHub release of yomi-server into public/versions.json, the file
// that only servers read (the update check). The tv and connect entries are the
// minimum server API level those clients need; this script never touches them.
//   node scripts/release-to-versions.mjs <tag>
// Needs the gh CLI (GH_TOKEN in CI). The gh call is injectable for tests.
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const REPO = 'yomiwatch/yomi-server';
const FILE = fileURLToPath(new URL('../public/versions.json', import.meta.url));

function ghRelease(tag) {
  const out = execFileSync('gh', ['release', 'view', tag, '--repo', REPO,
    '--json', 'tagName,publishedAt,isPrerelease,url,body'], { encoding: 'utf8' });
  return JSON.parse(out);
}

const plain = (s) => s
  .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
  .replace(/(^|\W)(__|_)(?=\S)(.+?)\2(?=\W|$)/g, '$1$3')
  .replace(/(\*\*|\*|`)/g, '')
  .replace(/\s+/g, ' ')
  .trim();

export function parseHighlights(body) {
  const lines = String(body ?? '').split(/\r?\n/);
  const start = lines.findIndex((l) => /^##\s+highlights\s*$/i.test(l.trim()));
  if (start < 0) return [];
  const items = [];
  for (const line of lines.slice(start + 1)) {
    if (/^#{1,6}\s/.test(line)) break;
    const m = /^\s*[-*+]\s+(.*)$/.exec(line);
    if (m && plain(m[1])) items.push(plain(m[1]));
    if (items.length === 5) break;
  }
  return items;
}

// Semver precedence: returns <0, 0, >0.
export function compare(a, b) {
  const split = (v) => {
    const [core, pre] = v.replace(/^v/, '').split('-');
    return { core: core.split('.').map(Number), pre: pre ? pre.split('.') : null };
  };
  const x = split(a), y = split(b);
  for (let i = 0; i < 3; i++) {
    if (x.core[i] !== y.core[i]) return x.core[i] - y.core[i];
  }
  if (!x.pre && !y.pre) return 0;
  if (!x.pre) return 1;
  if (!y.pre) return -1;
  for (let i = 0; i < Math.max(x.pre.length, y.pre.length); i++) {
    const p = x.pre[i], q = y.pre[i];
    if (p === undefined) return -1;
    if (q === undefined) return 1;
    const pn = /^\d+$/.test(p), qn = /^\d+$/.test(q);
    if (pn && qn) { if (+p !== +q) return +p - +q; }
    else if (pn) return -1;
    else if (qn) return 1;
    else if (p !== q) return p < q ? -1 : 1;
  }
  return 0;
}

export function run(tag, { file = FILE, gh = ghRelease } = {}) {
  const rel = gh(tag);
  const entry = {
    version: rel.tagName.replace(/^v/, ''),
    date: new Date(rel.publishedAt).toISOString().slice(0, 10),
    notes: rel.url,
    highlights: parseHighlights(rel.body),
  };
  const v = JSON.parse(readFileSync(file, 'utf8'));
  const channel = rel.isPrerelease ? 'prerelease' : 'stable';
  const current = v[channel];
  if (current && compare(current.version, entry.version) > 0) {
    console.log(`${channel} is already ${current.version}, newer than ${entry.version}; not changed`);
    return;
  }
  if (rel.isPrerelease && v.stable && compare(v.stable.version, entry.version) >= 0) {
    console.log(`stable is already ${v.stable.version}, not older than prerelease ${entry.version}; not changed`);
    return;
  }
  if (rel.isPrerelease) {
    v.prerelease = entry;
  } else {
    v.stable = entry;
    if (v.prerelease && compare(v.prerelease.version, entry.version) <= 0) v.prerelease = null;
  }
  writeFileSync(file, JSON.stringify(v, null, 2) + '\n');
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const tag = process.argv[2];
  if (!tag) { console.error('usage: release-to-versions.mjs <tag>'); process.exit(2); }
  run(tag);
}
