#!/usr/bin/env node
// Export the review threads of a repository's open pull requests to threads.jsonl (one thread per line). Node 18+, no packages.
//
//   fetch-threads.mjs --repo owner/name [--author login] [--out threads.jsonl] [--all-threads] [--response-file f.json]
//
// Run it on a machine that can reach GitHub, then read the result anywhere with threads.mjs.
//   --repo           owner/name, required (there is no default)
//   --author         only pull requests opened by this login (default: all)
//   --out            output file (default threads.jsonl)
//   --all-threads    include resolved threads (default: unresolved and outdated ones only)
//   --no-top-level   leave out the top-level comments (see below)
//   --response-file  test mode: read the pull request list and the thread nodes from a JSON file of the shape
//                    { "pulls": [ <REST pull objects> ], "threads": { "<number>": [ <GraphQL reviewThreads nodes> ] },
//                      "toplevel": { "<number>": { "comments": [...], "reviews": [...], "commits": [...] } } }
//                    instead of calling GitHub
//
// Besides the threads on lines of code it exports the top-level comments, where pushback about the change as a whole usually
// goes: the text of each submitted review ("Request changes: split this up") and each comment in the conversation. Each one
// becomes a thread of its own with an empty path and kind "review" or "conversation". Left out: empty review bodies, comments
// by the pull request's author (mostly answers), and bots (their summaries say what they already said on the lines).
// A review names the commit it was made on. A conversation comment does not, so commit_reviewed is the last commit of the
// pull request dated before the comment: a good guess, wrong after a rebase that rewrote the dates.
//
// The token is $GH_TOKEN or $GITHUB_TOKEN, else the one git already holds for github.com (`git credential fill`); no gh CLI is needed.
// Behind a proxy set HTTPS_PROXY (and NO_PROXY): Node's own fetch ignores proxy settings, so this script tunnels through the proxy itself.
//
// One output line per thread:
//   { repo, pr, pr_title, pr_author, branch, base_ref, head_sha, base_sha, thread_id, status (open|outdated|resolved), path, line,
//     start_line, commit_reviewed, author, created_at, body, comments: [ { id, author, body, created_at, commit } ] }
// commit_reviewed is the commit the first comment was written on (originalCommit): the code the reviewer saw.
import fs from 'node:fs';
import { request, viaProxy } from './https-request.mjs';
import { execFileSync } from 'node:child_process';

const argv = process.argv.slice(2);
const opt = {};
for (let i = 0; i < argv.length; i++) {
  if (!argv[i].startsWith('--')) { console.error(`fetch-threads: unexpected argument '${argv[i]}'`); process.exit(2); }
  const k = argv[i].slice(2);
  opt[k] = argv[i + 1] !== undefined && !argv[i + 1].startsWith('--') ? argv[++i] : true;
}
const die = (msg, code = 2) => { console.error('fetch-threads: ' + msg); process.exit(code); };
const started = Date.now();
const log = (msg) => { if (!opt.quiet) console.error(msg); };   // progress goes to stderr; --quiet turns it off
const repo = opt.repo === true ? '' : opt.repo;
if (!repo || !/^[^/\s]+\/[^/\s]+$/.test(repo)) die('--repo owner/name is required');
const [owner, name] = repo.split('/');
const out = opt.out && opt.out !== true ? opt.out : 'threads.jsonl';

function token() {
  const t = process.env.GH_TOKEN || process.env.GITHUB_TOKEN;
  if (t) { log('token: from the environment'); return t.trim(); }
  try {
    const cred = execFileSync('git', ['credential', 'fill'], { input: 'protocol=https\nhost=github.com\n\n', encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'] });
    const line = cred.split('\n').find((l) => l.startsWith('password='));
    if (line) { log('token: from git credential fill'); return line.slice('password='.length).trim(); }
  } catch { /* fall through */ }
  return die('no GitHub token: set GH_TOKEN, or sign in so that git credential fill returns one', 1);
}

async function api(method, urlPath, body, tok) {
  const res = await request(method, 'api.github.com', urlPath,
    { Authorization: `Bearer ${tok}`, Accept: 'application/vnd.github+json', ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body ? JSON.stringify(body) : undefined);
  if (res.status < 200 || res.status >= 300) throw new Error(`GitHub answered ${res.status} for ${method} ${urlPath}: ${res.body.slice(0, 200)}`);
  return JSON.parse(res.body);
}

async function openPulls(tok) {
  const all = [];
  for (let page = 1; ; page++) {
    const batch = await api('GET', `/repos/${repo}/pulls?state=open&per_page=100&page=${page}`, null, tok);
    all.push(...batch);
    log(`open pull requests: page ${page}, ${all.length} so far`);
    if (batch.length < 100) return all;
  }
}

const QUERY = `query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id isResolved isOutdated path line originalLine startLine originalStartLine diffSide
          comments(first: 50) {
            nodes { databaseId body author { login } createdAt commit { oid } originalCommit { oid } replyTo { databaseId } }
          }
        }
      }
    }
  }
}`;

const TOP_QUERY = `query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      comments(first: 100) { nodes { id body author { login } createdAt } }
      reviews(first: 100) { nodes { id body state author { login } submittedAt commit { oid } } }
      commits(last: 100) { nodes { commit { oid committedDate } } }
    }
  }
}`;

async function topLevelOf(number, tok) {
  const res = await api('POST', '/graphql', { query: TOP_QUERY, variables: { owner, name, number } }, tok);
  if (res.errors) throw new Error('GraphQL: ' + JSON.stringify(res.errors));
  const pr = res.data.repository.pullRequest;
  return { comments: pr.comments.nodes, reviews: pr.reviews.nodes, commits: pr.commits.nodes };
}

const isBot = (login) => /\[bot\]$|^copilot/i.test(login || '');

// The top-level comments of one pull request as thread lines (see the top of the file for what is left out).
function topLevelLines(pr, top, base) {
  const prAuthor = (pr.user || {}).login || '';
  const commits = (top.commits || []).map((n) => n.commit || n).filter((c) => c && c.oid)
    .sort((a, b) => String(a.committedDate).localeCompare(String(b.committedDate)));
  const commitAt = (when) => {
    let hit = '';
    for (const c of commits) if (!when || String(c.committedDate) <= String(when)) hit = c.oid;
    return hit || (commits[0] || {}).oid || '';
  };
  const items = [
    ...(top.reviews || []).map((r) => ({ kind: 'review', id: r.id, body: r.body, author: (r.author || {}).login, at: r.submittedAt, commit: (r.commit || {}).oid || commitAt(r.submittedAt), state: r.state })),
    ...(top.comments || []).map((c) => ({ kind: 'conversation', id: c.id, body: c.body, author: (c.author || {}).login, at: c.createdAt, commit: commitAt(c.createdAt) })),
  ];
  return items
    .filter((t) => String(t.body || '').trim() && t.author && t.author !== prAuthor && !isBot(t.author))
    .map((t) => ({
      ...base, thread_id: t.id, kind: t.kind, status: 'open', path: '', line: null, start_line: null, commit_reviewed: t.commit,
      author: t.author, created_at: t.at || '', body: t.kind === 'review' && t.state && t.state !== 'COMMENTED' ? `[${t.state}] ${t.body}` : t.body,
      comments: [{ id: t.id, author: t.author, body: t.body, created_at: t.at || '', commit: t.commit }],
    }));
}

async function threadsOf(number, tok) {
  const nodes = [];
  let after = null;
  for (;;) {
    const res = await api('POST', '/graphql', { query: QUERY, variables: { owner, name, number, after } }, tok);
    if (res.errors) throw new Error('GraphQL: ' + JSON.stringify(res.errors));
    const block = res.data.repository.pullRequest.reviewThreads;
    nodes.push(...block.nodes);
    if (!block.pageInfo.hasNextPage) return nodes;
    after = block.pageInfo.endCursor;
  }
}

async function main() {
  let pulls, threadsFor, topFor, tok = null;
  if (opt['response-file'] && opt['response-file'] !== true) {
    const fixture = JSON.parse(fs.readFileSync(opt['response-file'], 'utf8').replace(/^﻿/, ''));
    pulls = fixture.pulls || [];
    threadsFor = async (n) => (fixture.threads && fixture.threads[String(n)]) || [];
    topFor = async (n) => (fixture.toplevel && fixture.toplevel[String(n)]) || {};
  } else {
    const px = viaProxy('api.github.com');
    log(`repository: ${repo}; proxy: ${px ? px.hostname + ':' + (px.port || 80) : 'none (set HTTPS_PROXY if GitHub needs one)'}`);
    tok = token();
    log('asking api.github.com for the open pull requests...');
    pulls = await openPulls(tok);
    threadsFor = (n) => threadsOf(n, tok);
    topFor = (n) => topLevelOf(n, tok);
  }
  const lines = [];
  const mine = pulls.filter((pr) => !(opt.author && opt.author !== true) || (pr.user || {}).login === opt.author);
  log(`${pulls.length} open pull request(s)${mine.length !== pulls.length ? `, ${mine.length} by ${opt.author}` : ''}; reading their review threads`);
  let done = 0;
  for (const pr of mine) {
    const before = lines.length;
    const all = await threadsFor(pr.number);
    done++;
    log(`[${done}/${mine.length}] #${pr.number} ${(pr.head || {}).ref || ''}: ${all.length} thread(s) on the pull request`);
    for (const t of all) {
      if (!t || (!opt['all-threads'] && t.isResolved)) continue;
      const comments = (t.comments && t.comments.nodes) || [];
      if (comments.length === 0) continue;
      const root = comments[0];
      const commitOf = (c) => (c.originalCommit && c.originalCommit.oid) || (c.commit && c.commit.oid) || '';
      const line = t.line || t.originalLine || null;
      lines.push(JSON.stringify({
        repo,
        pr: pr.number,
        pr_title: pr.title || '',
        pr_author: (pr.user || {}).login || '',
        branch: (pr.head || {}).ref || '',
        base_ref: (pr.base || {}).ref || '',
        head_sha: (pr.head || {}).sha || '',
        base_sha: (pr.base || {}).sha || '',
        thread_id: t.id,
        status: t.isResolved ? 'resolved' : t.isOutdated ? 'outdated' : 'open',
        path: t.path || '',
        line,
        start_line: t.startLine || t.originalStartLine || line,
        commit_reviewed: commitOf(root),
        author: (root.author || {}).login || '',
        created_at: root.createdAt || '',
        body: root.body || '',
        comments: comments.map((c) => ({ id: c.databaseId, author: (c.author || {}).login || '', body: c.body || '', created_at: c.createdAt || '', commit: commitOf(c) })),
      }));
    }
    let top = 0;
    if (!opt['no-top-level']) {
      const base = {
        repo, pr: pr.number, pr_title: pr.title || '', pr_author: (pr.user || {}).login || '', branch: (pr.head || {}).ref || '',
        base_ref: (pr.base || {}).ref || '', head_sha: (pr.head || {}).sha || '', base_sha: (pr.base || {}).sha || '',
      };
      for (const t of topLevelLines(pr, await topFor(pr.number), base)) { lines.push(JSON.stringify(t)); top++; }
    }
    log(`      kept ${lines.length - before - top} (${opt['all-threads'] ? 'all threads' : 'unresolved and outdated only'}), plus ${top} top-level comment(s)`);
  }
  fs.writeFileSync(out, lines.length ? lines.join('\n') + '\n' : '');
  console.log(`${lines.length} thread(s) from ${mine.length} open pull request(s) -> ${out} (${((Date.now() - started) / 1000).toFixed(1)} s)`);
}

main().catch((e) => die(e.message, 1));
