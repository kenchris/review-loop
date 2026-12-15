#!/usr/bin/env node
// Set up a blind run of the reviewer on an eval case.
//
//   eval-blind.mjs [--archive | --reuse] <id> <dest>
//
// Without --archive: checks out the case's tip (the change before any finding was fixed) as a detached worktree at <dest>.
// With --archive: exports the tip as a plain tree with no git history (stricter: the reviewer cannot look at later commits), plus
//   range.diff (the patch of the range), changed-files.txt, _skill/ (the review skill's text and class list, to read from inside
//   the tree), and _sweep-hits.txt (the mechanical sweeps over the range, every hit listed).
// Either way <dest> has no evals directory, and a REVIEW.md: today's rules for the case's range (review-rules.sh: the root
// REVIEW.md or $REVIEW_FILE, then every directory's REVIEW.md on the way to a changed file, from the checkout and from
// $REVIEW_TREE) with every line removed that carries the tag "case:<id>", or "case:<group>" for a group the case lists on its
// "Groups:" line (a line the repo wrote down because of that very change, or of its round, would give the answer away).
// A worktree also gets an empty .review-loop/, so review-loop run inside it does not fall back to the main checkout's private
// folder (and its evals).
// With --reuse: when <dest> is a blind worktree this script made earlier (of this repository), it is moved to the new tip in
//   place (checkout --force, clean -ffdx) instead of made again: git rewrites only the files that differ, which on a big
//   repository is the difference between seconds and many minutes per case. Whatever the last reviewer left there is removed.
//   When <dest> does not exist yet it is made as usual.
// Prints the instructions to hand to the reviewer.
// Remove a worktree afterwards with: git worktree remove --force <dest>   (an archive is just a directory)
//
// The rules and the sweeps are bash scripts of the pre-pr-review skill, so this one needs bash too.
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { evalsDir, git, readCase, repoTop, stop } from './eval-lib.mjs';

const args = process.argv.slice(2);
const archive = args[0] === '--archive', reuse = args[0] === '--reuse';
if (archive || reuse) args.shift();
if (args.length !== 2) stop('usage: eval-blind.mjs [--archive | --reuse] <id> <dest>');
const [id, dest] = args;

const review = path.join(path.dirname(fileURLToPath(import.meta.url)), '../../pre-pr-review').replaceAll('\\', '/');
const top = repoTop();
const evalCase = readCase(evalsDir(), id) ?? stop(`no such case: ${id}`);
const { range } = evalCase;
const base = range.split('..')[0], tip = range.slice(range.lastIndexOf('..') + 2);
const marker = '.review-loop/.blind-worktree';   // left in every blind worktree, so --reuse never cleans a directory it did not make
const exists = fs.existsSync(dest);

// In PowerShell the bash on the PATH can be WSL's, which sees other paths. Git for Windows has its own, a few levels above git's programs.
function findBash() {
  if (process.platform !== 'win32') return 'bash';
  let d = git(['--exec-path']).out;
  for (; d !== path.dirname(d); d = path.dirname(d)) if (fs.existsSync(path.join(d, 'bin', 'bash.exe'))) return path.join(d, 'bin', 'bash.exe');
  return 'bash';
}
const bashPath = findBash();
// Bytes in, bytes out: a rule file may be in any encoding.
function bash(bashArgs, { stderr = 'inherit', env = {} } = {}) {
  const r = spawnSync(bashPath, bashArgs, { env: { ...process.env, ...env }, maxBuffer: 2 ** 30, windowsHide: true, stdio: ['ignore', 'pipe', stderr] });
  if (r.error) stop(`bash: ${r.error.message}`);
  return r;
}
const rules = (...a) => [`${review}/scripts/review-rules.sh`, ...a];

if (exists) {
  if (!reuse) stop(`${dest} exists (--reuse moves a blind worktree made earlier to the new tip)`);
  if (!fs.existsSync(`${dest}/${marker}`)) stop(`${dest} is not a blind worktree made by eval-blind: not reusing it`);
  const gitDir = (cwd) => fs.realpathSync.native(path.resolve(cwd, git(['rev-parse', '--git-common-dir'], { cwd }).out));
  if (gitDir(dest) !== gitDir('.')) stop(`${dest} is a worktree of another repository: not reusing it`);
}

if (archive) {
  fs.mkdirSync(dest, { recursive: true });
  const r = bash(['-c', 'set -o pipefail; git archive "$1" | tar -x -C "$2"', 'bash', tip, dest.replaceAll('\\', '/')]);
  if (r.status !== 0) stop(`could not export ${tip} to ${dest}`);
  git(['diff', `--output=${path.resolve(dest, 'range.diff')}`, `${base}..${tip}`]);
  git(['diff', '--name-only', `--output=${path.resolve(dest, 'changed-files.txt')}`, `${base}..${tip}`]);
  fs.mkdirSync(`${dest}/_skill`, { recursive: true });
  fs.copyFileSync(`${review}/SKILL.md`, `${dest}/_skill/SKILL.md`);
  fs.copyFileSync(`${review}/references/classes.md`, `${dest}/_skill/classes.md`);
  const sweeps = fs.readdirSync(`${review}/scripts/sweeps`).filter((f) => f.endsWith('.sweeps')).sort().map((f) => `${review}/scripts/sweeps/${f}`);
  const own = process.env.REVIEW_SWEEPS || `${top}/REVIEW.sweeps`;
  if (fs.existsSync(own)) sweeps.push(own);
  const hits = bash(['-c', 'exec bash "$@" 2>&1', 'bash', `${review}/scripts/diff-sweeps.sh`, base, tip, ...sweeps], { env: { DIFF_SWEEPS_MAX: '0' } });
  fs.writeFileSync(`${dest}/_sweep-hits.txt`, hits.stdout);
} else {
  if (exists) {
    git(['checkout', '-q', '--force', '--detach', tip], { cwd: dest });
    git(['clean', '-q', '-ffdx'], { cwd: dest });
  } else git(['worktree', 'add', '-q', '--detach', dest, tip]);
  fs.mkdirSync(`${dest}/.review-loop`, { recursive: true });
  fs.writeFileSync(`${dest}/${marker}`, '');
  if (exists) console.error(`reused the worktree at ${dest}, now at ${tip}`);
}
fs.rmSync(`${dest}/evals`, { recursive: true, force: true });

// Today's rules are what the reviewer would have now, so those are what it gets: an old tip has none, or older ones. Lines tagged
// with this case, or a group of it, are left out.
const merged = bash(rules(base, tip));
if (merged.status !== 0) process.exit(2);
if (merged.stdout.length > 0) {
  const tags = [id, ...evalCase.groups.split(/\s+/).filter(Boolean)];
  const asBytes = (s) => Buffer.from(s, 'utf8').toString('latin1').replace(/[\\^$.*+?()[\]{}|]/g, '\\$&');
  const tagged = new RegExp(`case:(?:${tags.map(asBytes).join('|')})(?:[^A-Za-z0-9._-]|$)`);
  const lines = merged.stdout.toString('latin1').replace(/\n$/, '').split('\n'), kept = lines.filter((l) => !tagged.test(l));
  fs.writeFileSync(`${dest}/REVIEW.md`, Buffer.from(kept.map((l) => l + '\n').join(''), 'latin1'));
  const files = bash(rules('files', base, tip)).stdout.toString().split('\n').length - 1;
  console.error(`REVIEW.md: ${files} rule file(s) merged, ${lines.length - kept.length} line(s) left out (tags: ${tags.join(' ')})`);
} else {
  fs.rmSync(`${dest}/REVIEW.md`, { force: true });
  console.error('no REVIEW.md applies to the range: the reviewer gets the skills only');
}

// A private rule file left behind by a move applies to nothing, so the reviewer goes without it and nobody notices.
const stale = bash(rules('stale', 'dirs'), { stderr: 'ignore' }).stdout.toString().split('\n').filter(Boolean);
if (stale.length) {
  console.error(`warning: ${stale.length} private rule file(s) sit in directories that are gone from the checkout, so they reach no file:`);
  for (const l of stale) console.error(`  ${l.replace('\t', ': ')}`);
}

console.log(`Blind review of the change ${base}..${tip}, at ${dest}.

Rules for the reviewer:
- Work read-only in ${dest}. Do not edit, commit or post anything.
- Review the range with the pre-pr-review skill (multipass if you were asked to).
- Do not read anything outside ${dest}, do not look at history after ${tip} (no later commits, no other branches, no pull request
  discussion), and do not look for an evals directory.
- Write the report in the pre-pr-review format, and list what you read in full and what you skimmed.`);
