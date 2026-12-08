#!/usr/bin/env node
// Export the comment threads of Gerrit changes to threads.jsonl, the same format fetch-threads.mjs writes for GitHub, so that
// threads.mjs (ingest, worksheet, cases) works on Gerrit reviews unchanged. Node 18+, no packages.
//
//   fetch-gerrit.mjs --gerrit host --query "<Gerrit search>" [--out threads.jsonl] [--all-threads] [--limit n]
//                    [--cookies file] [--response-file f.json]
//
//   --gerrit         the review host, e.g. chromium-review.googlesource.com (required)
//   --query          a Gerrit search, e.g. "owner:self status:open" or "project:devtools/devtools-frontend status:merged
//                    reviewer:someone after:2026-06-01" (required: there is no default)
//   --out            output file (default threads.jsonl)
//   --all-threads    include resolved threads (default: unresolved ones only). For eval cases from merged changes you want this:
//                    on a merged change nearly every thread is resolved.
//   --limit          at most this many changes (default 200)
//   --cookies        a .gitcookies file to sign in with (default ~/.gitcookies when it has an entry for the host)
//   --no-top-level   leave out the change messages (see below)
//   --response-file  test mode: { "changes": [ <ChangeInfo, with "messages"> ], "comments": { "<change number>": { "<path>": [ <CommentInfo> ] } } }
//
// Sign-in: GERRIT_USER and GERRIT_PASSWORD (an HTTP password from the host's settings page), else the .gitcookies entry for the
// host, else anonymous (enough for public changes on chromium-review). Signed in, the requests go to /a/... as Gerrit wants.
// Behind a proxy set HTTPS_PROXY (and NO_PROXY), as for the GitHub fetcher.
//
// What it reads: GET /changes/?q=... with ALL_REVISIONS, CURRENT_COMMIT and MESSAGES, then GET /changes/<project>~<number>/comments,
// which returns the published comments of every patchset (the web UI shows one patchset at a time; the API does not).
// A thread is a root comment and the replies that point to it through in_reply_to. Its status is the "unresolved" flag of its
// last comment: unresolved on the current patchset is "open", unresolved on an older patchset is "outdated", else "resolved".
// commit_reviewed is the commit of the patchset the root comment was written on: the code the reviewer saw.
// Change messages, the text people write in the Reply box, become threads too (kind "conversation", empty path): that is where
// pushback on the change as a whole usually goes. Gerrit's own messages, the owner's, bots' and bare votes are left out.
// Not read: robot comments (/robotcomments) and drafts.
//
// NOT YET RUN AGAINST A LIVE GERRIT. It follows the REST documentation and is tested against a recorded shape only; the first
// real run is the test. If a field comes back different, fix it here and in the test fixture in tests/run.sh.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { request, viaProxy } from './https-request.mjs';

const argv = process.argv.slice(2);
const opt = {};
for (let i = 0; i < argv.length; i++) {
  if (!argv[i].startsWith('--')) { console.error(`fetch-gerrit: unexpected argument '${argv[i]}'`); process.exit(2); }
  const k = argv[i].slice(2);
  opt[k] = argv[i + 1] !== undefined && !argv[i + 1].startsWith('--') ? argv[++i] : true;
}
const die = (msg, code = 2) => { console.error('fetch-gerrit: ' + msg); process.exit(code); };
const started = Date.now();
const log = (msg) => { if (!opt.quiet) console.error(msg); };
const val = (k) => (opt[k] && opt[k] !== true ? String(opt[k]) : '');
const host = val('gerrit').replace(/^https?:\/\//, '').replace(/\/+$/, '');
if (!host || /[\s/]/.test(host)) die('--gerrit <host> is required, e.g. --gerrit chromium-review.googlesource.com');
const query = val('query');
if (!query) die('--query "<Gerrit search>" is required, e.g. --query "owner:self status:open"');
const out = val('out') || 'threads.jsonl';
const limit = val('limit') ? Number(val('limit')) : 200;
if (!Number.isInteger(limit) || limit < 1) die('--limit is a whole number above 0');

// Gerrit prefixes every JSON answer with )]}' against cross-site script inclusion.
const parse = (text) => JSON.parse(text.replace(/^﻿/, '').replace(/^\)\]\}'[^\n]*\n?/, ''));

// A .gitcookies line: domain, include-subdomains flag, path, secure, expiry, name, value (tab-separated, Netscape format).
function cookieFor(file) {
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch { return ''; }
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.replace(/^#HttpOnly_/, '');
    if (!line || line.startsWith('#')) continue;
    const f = line.split('\t');
    if (f.length < 7) continue;
    const domain = f[0];
    const match = domain === host || (domain.startsWith('.') && (host.endsWith(domain) || host === domain.slice(1)));
    if (match) return `${f[5]}=${f[6]}`;
  }
  return '';
}

function auth() {
  const user = process.env.GERRIT_USER, pass = process.env.GERRIT_PASSWORD;
  if (user && pass) { log('sign-in: GERRIT_USER and GERRIT_PASSWORD'); return { prefix: '/a', headers: { Authorization: 'Basic ' + Buffer.from(`${user}:${pass}`).toString('base64') } }; }
  const file = val('cookies') || path.join(os.homedir(), '.gitcookies');
  const cookie = cookieFor(file);
  if (cookie) { log(`sign-in: cookie for ${host} from ${file}`); return { prefix: '/a', headers: { Cookie: cookie } }; }
  if (val('cookies')) die(`${file} has no cookie for ${host}`);
  log('sign-in: none (anonymous: public changes only)');
  return { prefix: '', headers: {} };
}

async function get(a, urlPath) {
  const res = await request('GET', host, a.prefix + urlPath, { Accept: 'application/json', ...a.headers });
  if (res.status < 200 || res.status >= 300) {
    const hint = res.status === 401 || res.status === 403 ? ' (sign in: GERRIT_USER and GERRIT_PASSWORD, or --cookies)' : '';
    throw new Error(`${host} answered ${res.status} for GET ${urlPath}${hint}: ${res.body.slice(0, 200)}`);
  }
  return parse(res.body);
}

async function changes(a) {
  const all = [];
  for (let start = 0; all.length < limit; ) {
    const n = Math.min(100, limit - all.length);
    const batch = await get(a, `/changes/?q=${encodeURIComponent(query)}&n=${n}&S=${start}&o=ALL_REVISIONS&o=CURRENT_COMMIT&o=DETAILED_ACCOUNTS&o=MESSAGES`);
    all.push(...batch);
    start += batch.length;
    log(`changes: ${all.length} so far`);
    if (batch.length === 0 || !batch[batch.length - 1]._more_changes) break;
  }
  return all.slice(0, limit);
}

const who = (a) => (a && (a.username || a.name || a.email || (a._account_id !== undefined ? String(a._account_id) : ''))) || '';

// The threads of one change, as threads.jsonl records.
function threadsOf(ch, byPath) {
  const shaOf = {};
  for (const [sha, rev] of Object.entries(ch.revisions || {})) shaOf[rev._number] = sha;
  const current = ch.current_revision || '';
  const currentPs = current && ch.revisions && ch.revisions[current] ? ch.revisions[current]._number : null;
  const commit = current && ch.revisions && ch.revisions[current] && ch.revisions[current].commit;
  const baseSha = commit && commit.parents && commit.parents[0] ? commit.parents[0].commit : '';

  const all = [];
  for (const [p, list] of Object.entries(byPath || {})) for (const c of list || []) all.push({ ...c, path: c.path || p });
  const byId = new Map(all.map((c) => [c.id, c]));
  const rootOf = (c) => {
    const seen = new Set();
    while (c.in_reply_to && byId.has(c.in_reply_to) && !seen.has(c.id)) { seen.add(c.id); c = byId.get(c.in_reply_to); }
    return c;
  };
  const groups = new Map();
  for (const c of all) {
    const r = rootOf(c);
    if (!groups.has(r.id)) groups.set(r.id, []);
    groups.get(r.id).push(c);
  }
  const rows = [];
  for (const [rootId, list] of groups) {
    list.sort((x, y) => String(x.updated || '').localeCompare(String(y.updated || '')));
    const root = byId.get(rootId);
    const last = list[list.length - 1];
    const status = last.unresolved ? (currentPs !== null && root.patch_set !== currentPs ? 'outdated' : 'open') : 'resolved';
    const commitOf = (c) => c.commit_id || shaOf[c.patch_set] || '';
    const line = root.line || (root.range && root.range.end_line) || null;
    rows.push({
      repo: ch.project || '',
      pr: ch._number,
      pr_title: ch.subject || '',
      pr_author: who(ch.owner),
      branch: ch.topic || '',
      base_ref: ch.branch || '',
      head_sha: current,
      base_sha: baseSha,
      thread_id: `gerrit:${host}:${rootId}`,
      status,
      path: root.path === '/PATCHSET_LEVEL' ? '' : root.path || '',
      line,
      start_line: (root.range && root.range.start_line) || line,
      commit_reviewed: commitOf(root),
      author: who(root.author),
      created_at: root.updated || '',
      body: root.message || '',
      comments: list.map((c) => ({ id: c.id, author: who(c.author), body: c.message || '', created_at: c.updated || '', commit: commitOf(c) })),
    });
  }
  if (!opt['no-top-level']) rows.push(...messagesOf(ch, shaOf, baseSha, current));
  return rows;
}

// The change messages people wrote in the Reply box: pushback on the change as a whole usually lands there, not on a line.
// Left out: messages Gerrit writes itself (tag "autogenerated:..."), the owner's own (mostly answers), service accounts and
// bots, and messages that are only votes or "(3 comments)". The "Patch Set N: Code-Review-1" line is kept as a prefix when
// it carries a vote, since a -1 or -2 is the pushback.
function messagesOf(ch, shaOf, baseSha, current) {
  const rows = [];
  for (const m of ch.messages || []) {
    if (!m || String(m.tag || '').startsWith('autogenerated:')) continue;
    const author = m.real_author || m.author || {};
    if (!author || who(author) === who(ch.owner)) continue;
    if ((author.tags || []).includes('SERVICE_USER') || /bot\b|\[bot\]/i.test(`${author.name || ''} ${author.username || ''} ${author.email || ''}`)) continue;
    const lines = String(m.message || '').split('\n');
    let vote = '';
    if (/^Patch Set \d+:/.test(lines[0] || '')) vote = lines.shift().replace(/^Patch Set \d+:\s*/, '').trim();
    const text = lines.filter((l) => !/^\(\d+ (inline )?comments?\)$/.test(l.trim())).join('\n').trim();
    if (!text) continue;
    const ps = m._revision_number;
    const commit = shaOf[ps] || current;
    rows.push({
      repo: ch.project || '', pr: ch._number, pr_title: ch.subject || '', pr_author: who(ch.owner), branch: ch.topic || '',
      base_ref: ch.branch || '', head_sha: current, base_sha: baseSha, thread_id: `gerrit:${host}:msg:${m.id}`, kind: 'conversation',
      status: 'open', path: '', line: null, start_line: null, commit_reviewed: commit, author: who(author), created_at: m.date || '',
      body: /[-+]\d/.test(vote) ? `[${vote}] ${text}` : text,
      comments: [{ id: m.id, author: who(author), body: text, created_at: m.date || '', commit }],
    });
  }
  return rows;
}

async function main() {
  let list, commentsFor;
  if (val('response-file')) {
    const fixture = parse(fs.readFileSync(val('response-file'), 'utf8'));
    list = (fixture.changes || []).slice(0, limit);
    commentsFor = async (ch) => (fixture.comments && fixture.comments[String(ch._number)]) || {};
  } else {
    const px = viaProxy(host);
    log(`gerrit: ${host}; query: ${query}; proxy: ${px ? px.hostname + ':' + (px.port || 80) : 'none (set HTTPS_PROXY if the host needs one)'}`);
    const a = auth();
    list = await changes(a);
    commentsFor = (ch) => get(a, `/changes/${encodeURIComponent(`${ch.project}~${ch._number}`)}/comments`);
  }
  log(`${list.length} change(s); reading their comments`);
  const lines = [];
  let done = 0;
  for (const ch of list) {
    const rows = threadsOf(ch, await commentsFor(ch));
    const kept = rows.filter((r) => opt['all-threads'] || r.status !== 'resolved');
    done++;
    log(`[${done}/${list.length}] ${ch._number} ${ch.subject || ''}: ${rows.length} thread(s), kept ${kept.length}`);
    for (const r of kept) lines.push(JSON.stringify(r));
  }
  fs.writeFileSync(out, lines.length ? lines.join('\n') + '\n' : '');
  console.log(`${lines.length} thread(s) from ${list.length} change(s) -> ${out} (${((Date.now() - started) / 1000).toFixed(1)} s)`);
}

main().catch((e) => die(e.message, 1));
