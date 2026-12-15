#!/usr/bin/env node
// Find past changes for the eval set in the git history. Node and git only, no packages, no model, no network. Changes nothing.
//
//   eval-find.mjs [--limit n] [--since <date>] [--branch <ref>] [--path <dir>] [--json]
//                          fixes and reverts (newest first, 30 unless --limit says otherwise), each traced to the change that
//                          seems to have brought the bug in, with the command that makes it a case
//   eval-find.mjs --healthy-for <case id | commit> [--branch <ref>] [--json]
//                          changes like that one (same directories, size and time) that no later fix or revert points at
//
// How a fix is traced, strongest first: the commit a revert names; a "Fixes: <sha>" line; git blame on the lines the fix removed
// or changed; for a fix that only adds lines, blame on the lines around them. Blame is a lead and no more: the line may only have
// been moved, or the bug may be older. Confirm in the code that the bug is there at the tip and not at the base.
// A bug that was fixed inside the same merged change never got out, so it is left out.
// A change is the merge that brought a commit in (its whole side branch), else the commit itself. A pull request that was rebased
// onto the branch leaves no trace of which commits belong together, so there you get the one commit.
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

const die = (msg) => { console.error('eval find: ' + msg); process.exit(2); };
const usage = 'usage: eval-find.mjs [--limit n] [--since date] [--branch ref] [--path dir] [--json] | --healthy-for <case id | commit>';
const opt = { limit: '30', branch: 'HEAD' };
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i++) {
  const key = argv[i].replace(/^--/, '');
  if (argv[i] === '--json') opt.json = true;
  else if (['--limit', '--since', '--branch', '--path', '--healthy-for'].includes(argv[i])) {
    if (argv[i + 1] === undefined) die(`${argv[i]} needs a value`);
    opt[key] = argv[++i];
  } else die(`unknown argument ${argv[i]}\n${usage}`);
}
const limit = Number(opt.limit);
if (!Number.isInteger(limit) || limit < 1) die('--limit is a whole number above 0');

let top = process.cwd();
function run(args) {
  const r = spawnSync('git', ['-c', 'core.quotePath=false', ...args], { cwd: top, encoding: 'utf8', maxBuffer: 2 ** 30, windowsHide: true });
  if (r.error) die(`git ${args[0]}: ${r.error.message}`);
  return r;
}
function git(...args) {
  const r = run(args);
  if (r.status !== 0) die(`git ${args[0]} failed: ${r.stderr.trim()}`);
  return r.stdout.trimEnd();
}
const tryGit = (...args) => { const r = run(args); return r.status === 0 ? r.stdout.trimEnd() : ''; };
const lines = (s) => (s ? s.split('\n') : []);
const commit = (ref) => tryGit('rev-parse', '--verify', '--quiet', `${ref}^{commit}`);
const isAncestor = (a, b) => run(['merge-base', '--is-ancestor', a, b]).status === 0;
const short = (sha) => sha.slice(0, 10);

const cwd = top;
top = git('rev-parse', '--show-toplevel');
const branch = commit(opt.branch) || die(`no such ref: ${opt.branch}`);
const pathspec = opt.path ? ['--', path.relative(top, path.resolve(cwd, opt.path)).replaceAll('\\', '/') || '.'] : [];
const evals = process.env.EVALS_DIR || path.join(top, 'evals');
const warnings = [];
if (git('rev-parse', '--is-shallow-repository') === 'true') warnings.push('this is a shallow clone: older changes cannot be found (git fetch --unshallow)');

// --- the set so far: tip -> case id
const inSet = new Map();
for (const id of fs.existsSync(evals) ? fs.readdirSync(evals) : []) {
  const f = path.join(evals, id, 'case.md');
  const m = fs.existsSync(f) && fs.readFileSync(f, 'utf8').match(/^Range:\s*\S+?\.\.(\S+)/m);
  if (m) inSet.set(m[1], id);
}

// --- which change a commit belongs to
const mainline = lines(git('rev-list', '--first-parent', branch));   // newest first
const position = new Map(mainline.map((sha, i) => [sha, i]));
const changes = new Map();
function landedBy(sha) {   // the commit on the branch itself that brought sha in: itself, or a merge
  if (position.has(sha)) return sha;
  if (!isAncestor(sha, branch)) return '';
  let lo = 0, hi = mainline.length - 1;   // mainline[lo] has sha; the oldest one that still has it is the merge
  while (lo < hi) {
    const mid = Math.ceil((lo + hi) / 2);
    if (isAncestor(sha, mainline[mid])) lo = mid; else hi = mid - 1;
  }
  return mainline[lo];
}
function changeOf(sha) {
  const landed = landedBy(sha);
  if (!landed) return null;
  if (changes.has(landed)) return changes.get(landed);
  const [subject, when, parentList, body] = git('log', '-1', '--format=%s%x02%ct%x02%P%x02%b', landed).split('\x02');
  const parents = parentList.split(' ').filter(Boolean);
  let change = null;
  if (parents.length > 0) {
    const tip = parents.length === 1 ? landed : parents.slice(1).find((p) => isAncestor(sha, p)) || parents[1];
    const base = parents.length === 1 ? parents[0] : tryGit('merge-base', parents[0], tip);
    if (base && base !== tip) {
      const pr = (subject.match(/^Merge pull request #(\d+)/) || subject.match(/\(#(\d+)\)\s*$/) || [])[1] || '';
      // GitHub's merge commits carry the title of the pull request in the body
      const title = /^Merge pull request #/.test(subject) ? lines(body.trim())[0] || subject : subject;
      const files = lines(git('diff', '--name-only', '--no-renames', base, tip)).length;
      change = { id: pr ? `pr-${pr}` : `sha-${tip.slice(0, 9)}`, pr, title, landed, base, tip, when: Number(when), files, in_set: inSet.get(tip) || '' };
    }
  }
  changes.set(landed, change);
  return change;
}

// --- fixes and reverts
const isRevert = (s) => /^(revert\b|reland\b.*revert)/i.test(s) && !/^revert\^2|^reland/i.test(s);
const isFix = (s) => /\b(fix(es|ed|ing)?|bugfix|hotfix|regression)\b/i.test(s)
  && !/^(docs?|tests?|ci|build|style|chore)\b[^:]*:/i.test(s)
  && !/\bfix(es|ed|ing)?\s+((a|an|the|some|more|broken|failing)\s+)*(typos?|lint\w*|format\w*|spelling|whitespace|indent\w*|comments?|docs?|readme|changelog|flaky|tests?|ci|build)\b/i.test(s);
const notCode = (f) => /(^|\/)(tests?|testdata|__tests__|docs?|third_party|vendor|node_modules|\.github)\//i.test(f)
  || /([._-]test|[._-]spec|_unittest|_browsertest)\.[^/]+$/i.test(f) || /\.(md|txt|rst|lock|snap|svg|png|json)$/i.test(f);

const blameCache = new Map();
function blamed(fix) {
  if (!blameCache.has(fix)) blameCache.set(fix, blame(fix));
  return blameCache.get(fix);
}
function blame(fix) {
  const diff = git('diff', '-U0', '-M', '--no-color', '--no-ext-diff', '--src-prefix=a/', '--dst-prefix=b/', `${fix}^`, fix);
  const changed = new Map(), around = new Map();   // file -> ranges to blame
  let file = '', hunks = 0, left = 0;
  const add = (map, range) => { if (!map.has(file)) map.set(file, []); map.get(file).push(range); };
  for (const l of lines(diff)) {
    if (left > 0) { left--; continue; }   // inside a hunk: a removed line may itself look like a header
    if (l.startsWith('--- ')) { file = l.startsWith('--- a/') ? l.slice(6).replace(/\t$/, '') : ''; continue; }
    const h = l.match(/^@@ -(\d+)(?:,(\d+))? \+\d+(?:,(\d+))? @@/);
    if (!h) continue;
    const start = Number(h[1]), count = h[2] === undefined ? 1 : Number(h[2]);
    left = count + (h[3] === undefined ? 1 : Number(h[3]));
    if (!file || notCode(file) || ++hunks > 60) continue;
    if (count > 0) add(changed, `${start},+${count}`);
    else if (start > 0) add(around, `${start},+1`);
  }
  const weigh = (map) => {
    const weight = new Map();
    for (const [f, ranges] of map) {
      let sha = '';
      for (const l of lines(tryGit('blame', '--porcelain', '-w', '-M', ...ranges.flatMap((r) => ['-L', r]), `${fix}^`, '--', f))) {
        const m = l.match(/^([0-9a-f]{40,64}) \d+ \d+/);
        if (m) sha = m[1];
        // blank lines, lone brackets and comments say nothing about where a bug came from
        else if (l.startsWith('\t') && /\w/.test(l) && !/^\s*(\/\/|\/\*|\*|# )/.test(l)) weight.set(sha, (weight.get(sha) || 0) + 1);
      }
    }
    return [...weight].sort((a, b) => b[1] - a[1]);
  };
  const strong = weigh(changed);
  if (strong.length) return strong.map(([sha, n]) => ({ sha, evidence: `${n} line(s) the fix changed came from it` }));
  return weigh(around).map(([sha]) => ({ sha, evidence: 'the fix only adds lines, next to lines from it (weak)' }));
}

function trace(fix) {
  const named = [];
  for (const m of fix.body.matchAll(/This reverts commit ([0-9a-f]{7,64})/gi)) named.push([m[1], 'the revert names it']);
  for (const m of fix.body.matchAll(/^Fixes: ?([0-9a-f]{7,64})\b/gim)) named.push([m[1], 'a Fixes: line names it']);
  const suspects = named.map(([ref, evidence]) => ({ sha: commit(ref), evidence })).filter((s) => s.sha);
  if (!suspects.length) suspects.push(...blamed(fix.sha));
  const found = new Map();
  let inside = false;
  for (const s of suspects.slice(0, 8)) {
    const change = changeOf(s.sha);
    if (!change) continue;
    if (isAncestor(fix.sha, change.tip)) { inside = true; continue; }
    if (!found.has(change.tip)) found.set(change.tip, { change, evidence: s.evidence });
  }
  return { suspects: [...found.values()].slice(0, 3), inside };
}

const day = (t) => new Date(t * 1000).toISOString().slice(0, 10);
const quote = (s) => `"${s.replace(/["\\$`!]/g, "'")}"`;
const what = (c) => `${c.pr ? `#${c.pr}` : short(c.tip)}  ${c.title}  (${day(c.when)}, ${c.files} file(s))`;

function findBugs() {
  const log = git('log', '--no-merges', '-E', '-i', '--grep=fix|revert|regression', '-n', String(limit * 10), ...(opt.since ? [`--since=${opt.since}`] : []),
    '--format=%H%x02%P%x02%s%x02%b%x01', branch, ...pathspec);
  const all = log.split('\x01').map((r) => r.trim().split('\x02')).filter((r) => r.length === 4 && r[1])
    .map(([sha, , subject, body]) => ({ sha, subject, body })).filter((c) => isRevert(c.subject) || isFix(c.subject));
  const fixes = all.slice(0, limit);
  const byCause = new Map(), untraced = [];
  let inside = 0;
  fixes.forEach((fix, i) => {
    if (process.stderr.isTTY) process.stderr.write(`\rtracing ${i + 1} of ${fixes.length}`);
    const t = trace(fix);
    const entry = { sha: fix.sha, subject: fix.subject, revert: isRevert(fix.subject) };
    if (!t.suspects.length) { if (t.inside) inside++; else untraced.push(entry); return; }
    const [first, ...others] = t.suspects;
    if (!byCause.has(first.change.tip)) byCause.set(first.change.tip, { change: first.change, fixes: [] });
    byCause.get(first.change.tip).fixes.push({ ...entry, evidence: first.evidence, others: others.map((o) => ({ ...o.change, evidence: o.evidence })) });
  });
  if (process.stderr.isTTY) process.stderr.write('\r\x1b[K');
  const candidates = [...byCause.values()];
  if (opt.json) return console.log(JSON.stringify({ warnings, fixes: fixes.length, fixed_before_landing: inside, candidates, untraced }, null, 2));
  for (const w of warnings) console.log(`warning: ${w}`);
  const traced = candidates.reduce((n, c) => n + c.fixes.length, 0);
  console.log(`${String(fixes.length).padStart(4)}  fixes and reverts looked at${all.length > limit ? ' (there are more: --limit)' : ''}`);
  console.log(`${String(inside).padStart(4)}  fixed inside the change that had the bug, left out`);
  console.log(`${String(untraced.length).padStart(4)}  not traced`);
  console.log(`${String(traced).padStart(4)}  traced, to ${candidates.length} change(s)`);
  if (!candidates.length) return;
  console.log('\nThese are leads. Before saving one, confirm in the code that the bug is at the tip and not at the base.');
  for (const { change, fixes: list } of candidates) {
    console.log(`\n${what(change)}`);
    for (const f of list) {
      console.log(`  ${f.revert ? 'reverted by' : 'fixed by'} ${short(f.sha)}  ${f.subject}`);
      console.log(`    why: ${f.evidence}`);
      for (const o of f.others) console.log(`    or:  ${o.pr ? `#${o.pr}` : short(o.tip)}  ${o.title}`);
    }
    if (change.files > 60) console.log('  large: a review of it costs a lot and says little about one bug; a smaller change is a better case');
    if (change.in_set) console.log(`  already case ${change.in_set}`);
    else console.log(`  review-loop eval case new ${change.id} ${short(change.base)} ${short(change.tip)} ${quote(`fixed by ${list.map((f) => short(f.sha)).join(', ')}`)}`);
  }
}

function findHealthy(target) {
  const caseFile = path.join(evals, target, 'case.md');
  const range = fs.existsSync(caseFile) && fs.readFileSync(caseFile, 'utf8').match(/^Range:\s*\S+?\.\.(\S+)/m);
  const sha = commit(range ? range[1] : target) || die(`no such case or commit: ${target}`);
  const like = changeOf(sha) || die(`${target} is not in ${opt.branch}, or has no parent`);
  const at = position.get(like.landed);
  const newest = mainline[Math.max(0, at - 150)];
  const log = git('log', '--first-parent', '-m', '-M', '--numstat', '-n', '301', '--format=%x01%H%x02%s%x02', newest);
  const around = log.split('\x01').slice(1).map((r) => {
    const [id, subject, stat] = r.split('\x02');
    const files = [], code = [];
    let size = 0;
    for (const l of lines(stat.trim())) {
      const [plus, minus, name] = l.split('\t');
      // a rename is "dir/{old => new}/file" or "old => new": keep the new path, and count only the lines it changed
      const f = name.replace(/\{.* => (.*)\}/, '$1').replace(/^.* => /, '').replace(/\/\//g, '/');
      files.push(f);
      if (!notCode(f)) { code.push(f); size += (Number(plus) || 0) + (Number(minus) || 0); }
    }
    return { sha: id, subject, files, code, size };
  });
  const self = around.find((c) => c.sha === like.landed);
  const dirs = new Set((self.code.length ? self.code : self.files).map((f) => path.posix.dirname(f)));
  const ranked = around.filter((c) => c !== self && c.size > 0 && !isFix(c.subject) && !isRevert(c.subject))
    .map((c) => ({ ...c, near: c.code.some((f) => dirs.has(path.posix.dirname(f))), ratio: Math.abs(Math.log((c.size + 1) / (self.size + 1))) }))
    .filter((c) => c.ratio <= Math.log(5))   // a 3-line change is no match for a 60-line one
    .sort((a, b) => b.near - a.near || a.ratio - b.ratio);
  const picks = [];
  for (const c of ranked.slice(0, 12)) {
    const change = changeOf(c.sha);
    if (!change || change.in_set || isFix(change.title) || isRevert(change.title)) continue;   // a merge's title says more than its subject
    // Named by a later commit: reverted, relanded or fixed. Either way it is not a healthy change.
    const names = [c.sha, change.tip].map((s) => `--grep=${s.slice(0, 12)}`);
    if (tryGit('log', '-1', '-F', ...names, '--format=%H', `${c.sha}..${branch}`)) continue;
    const later = lines(git('log', '--no-merges', '--format=%H%x02%s', `${c.sha}..${branch}`, '--', ...c.code.slice(0, 50)))
      .map((l) => l.split('\x02')).filter(([, s]) => isFix(s) || isRevert(s)).map(([id, subject]) => ({ sha: id, subject }));
    // a later fix that blame leads back to this change means it had the bug
    if (later.slice(0, 10).some((f) => blamed(f.sha).some((b) => changeOf(b.sha)?.tip === change.tip))) continue;
    picks.push({ ...change, lines: c.size, same_directory: c.near, ratio: c.ratio, later_fixes: later });
  }
  picks.sort((a, b) => b.same_directory - a.same_directory || a.later_fixes.length - b.later_fixes.length || a.ratio - b.ratio);
  const best = picks.slice(0, 3);
  if (opt.json) return console.log(JSON.stringify({ warnings, like, healthy: best }, null, 2));
  for (const w of warnings) console.log(`warning: ${w}`);
  console.log(`Like ${what(like)}, ${self.size} line(s) of code:`);
  if (!best.length) return console.log('\nnone found near it that no later fix points at');
  console.log('No later fix or revert was traced to these. That is not proof: read the change, and the later fixes listed, before saving one.');
  for (const c of best) {
    console.log(`\n${what(c)}, ${c.lines} line(s) of code${c.same_directory ? '' : ', in other directories'}`);
    for (const f of c.later_fixes.slice(0, 5)) console.log(`  later fix in the same files: ${short(f.sha)}  ${f.subject}`);
    if (c.later_fixes.length > 5) console.log(`  and ${c.later_fixes.length - 5} more`);
    console.log(`  review-loop eval case new --healthy ${c.id} ${short(c.base)} ${short(c.tip)} ${quote(c.title)}`);
  }
}

if (opt['healthy-for']) findHealthy(opt['healthy-for']); else findBugs();
