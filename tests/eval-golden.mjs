#!/usr/bin/env node
// Runs the eval scripts through a fixed set of steps in a scratch repository and compares everything they print, return and
// write with tests/eval-golden.txt.
//
//   node tests/eval-golden.mjs                 compare; prints the first difference, exit 1 when there is one
//   node tests/eval-golden.mjs --update        write the file anew, after a change of output that was meant (read the diff)
//   node tests/eval-golden.mjs --scripts <dir> --print [--full]    what the scripts in another directory do (.sh or .mjs)
//
// The file was first recorded from the bash versions of these scripts, so that the Node versions had something to match.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const flag = (f) => argv.includes(f);
const scripts = path.resolve(flag('--scripts') ? argv[argv.indexOf('--scripts') + 1] : path.join(here, '../skills/review-eval/scripts'));
const golden = path.join(here, 'eval-golden.txt');

const slash = (p) => p.replaceAll('\\', '/');
const root = slash(fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'eval-golden-'))));
const repo = `${root}/repo`, evals = `${root}/set`;
const env = { ...process.env, LC_ALL: 'C', GIT_CONFIG_GLOBAL: `${root}/gitconfig`, GIT_CONFIG_NOSYSTEM: '1', GIT_CEILING_DIRECTORIES: root,
  GIT_AUTHOR_DATE: '2026-01-02T03:04:05Z', GIT_COMMITTER_DATE: '2026-01-02T03:04:05Z' };
for (const k of ['EVALS_DIR', 'REVIEW_FILE', 'REVIEW_TREE', 'REVIEW_SWEEPS', 'REVIEW_LOOP_DIR', 'REVIEW_LOOP_HOME', 'NO_COLOR', 'FORCE_COLOR', 'GIT_DIR', 'GIT_WORK_TREE']) delete env[k];
fs.writeFileSync(`${root}/gitconfig`, '[user]\n\tname = t\n\temail = t@example.com\n[core]\n\tautocrlf = false\n\tabbrev = 12\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n');

const call = (cmd, args, o = {}) => spawnSync(cmd, args, { cwd: repo, env, encoding: 'utf8', windowsHide: true, ...o });
const git = (...args) => {
  const r = call('git', args);
  if (r.status !== 0) throw new Error(`git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
let bash = 'bash';
if (process.platform === 'win32') {   // on the PATH it may be WSL's
  for (let d = spawnSync('git', ['--exec-path'], { encoding: 'utf8' }).stdout.trim(), i = 0; i < 5; i++, d = path.dirname(d)) if (fs.existsSync(`${d}/bin/bash.exe`)) { bash = `${d}/bin/bash.exe`; break; }
}

const out = [];
const now = new Date(), today = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
const clean = (s) => s.replaceAll('\r\n', '\n').replaceAll(root, '<ROOT>').replaceAll(today, '<TODAY>').replace(/eval-(\w+)\.(sh|mjs)/g, 'eval-$1')
  .replaceAll('\x1b', '<ESC>').split('\n').filter((l) => !/^(fatal|error|hint|Preparing|HEAD is now)\b/.test(l)).join('\n');   // git's own words change between versions
const put = (title, s) => { const c = clean(s); out.push(`${title}${c ? '\n' + c.replace(/\n$/, '').split('\n').map((l) => `  | ${l}`).join('\n') : ''}`); };
function step(name, args, o = {}) {
  const js = `${scripts}/eval-${name}.mjs`, isJs = fs.existsSync(js);
  const r = call(isJs ? process.execPath : bash, [isJs ? js : slash(`${scripts}/eval-${name}.sh`), ...args], { cwd: o.cwd || repo, env: { ...env, EVALS_DIR: evals, ...o.env } });
  put(`$ ${o.env ? Object.entries(o.env).map(([k, v]) => `${k}=${v}`).join(' ').replaceAll(root, '<ROOT>') + ' ' : ''}${name} ${args.map((a) => (/[^\w./~^:=-]/.test(a) || a === '' ? JSON.stringify(a) : a)).join(' ').replaceAll(root, '<ROOT>')}\n  exit ${r.status}`, '');
  if (r.stdout) put('  stdout', r.stdout);
  if (clean(r.stderr).trim()) put('  stderr', r.stderr);
}
const file = (f) => put(`file ${f.replaceAll(root, '<ROOT>')}`, fs.existsSync(f) ? fs.readFileSync(f, 'utf8') || '(empty)' : '(not there)');
const write = (f, s) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, s); };
const head = (s) => out.push(`\n=== ${s}`);

try {
  fs.mkdirSync(repo);
  git('init', '-q');
  write(`${repo}/src/a.c`, 'int one() { return 1; }\n'); write(`${repo}/evals/old/case.md`, 'Case: old\n');
  git('add', '.'); git('commit', '-qm', 'one');
  write(`${repo}/src/a.c`, 'int one() { return 2; }\n'); write(`${repo}/src/deep/b.c`, 'int b(char *p) { catch (...) {} return atoi(p); }\n');
  git('add', '.'); git('commit', '-qm', 'two');
  git('rm', '-qr', 'evals'); git('commit', '-qm', 'three');
  git('checkout', '-qb', 'side', 'HEAD~2'); write(`${repo}/c.c`, 'int c;\n'); git('add', '.'); git('commit', '-qm', 'side'); git('checkout', '-q', 'main');

  head('cases');
  step('case', []); step('case', ['nope']);
  step('case', ['list']);
  step('report', []); step('report', ['run', 'x']);
  step('case', ['new', 'a', 'HEAD~1']); step('case', ['new', '--healthy', 'a', 'HEAD~1']);
  step('case', ['new', 'bad id', 'HEAD~1', 'HEAD']); step('case', ['new', '', 'HEAD~1', 'HEAD']); step('case', ['new', 'a/b', 'HEAD~1', 'HEAD']);
  step('case', ['new', 'a', 'nope', 'HEAD']); step('case', ['new', 'a', 'HEAD~1', 'nope']);
  step('case', ['new', 'a', 'side', 'HEAD']);
  step('case', ['new', 'pay', 'HEAD~2', 'HEAD~1', 'PR 12, "quoted" & $HOME | pipe']); file(`${evals}/pay/case.md`);
  step('case', ['new', 'pay', 'HEAD~2', 'HEAD~1']);
  step('case', ['new', 'x.y-z_1', 'HEAD~1', 'HEAD']);
  step('case', ['new', '--healthy', 'calm', 'HEAD~1', 'HEAD', 'PR 13']); file(`${evals}/calm/case.md`);
  step('case', ['new', '--healthy', 'loud', 'HEAD~1', 'HEAD']);
  fs.appendFileSync(`${evals}/pay/case.md`, ['F1 | src/a.c:1 | state | the retry sends a new key | and charges twice', 'F2 |src/a.c:2|  claim  |\tthe export drops the last row  ', 'F3 | src/deep/b.c:1', 'F4 | src/deep/b.c:9 | | no class here', 'F10 | src/a.c:7 | state | ten', 'F5|no space', ' F6 | x:1 | state | indented', ''].join('\n'));
  fs.appendFileSync(`${evals}/x.y-z_1/case.md`, 'F1 | src/a.c:1 | claim | dots in the id\n');
  write(`${evals}/windows/case.md`, 'Case: windows\r\nRange: aaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbb\r\nSource: a crlf file \r\nKind: healthy\r\n');
  write(`${evals}/.hidden/case.md`, 'Case: hidden\nRange: a..b\n'); write(`${evals}/empty/notes.txt`, 'no case here\n'); write(`${evals}/bare/case.md`, 'nothing in it\n');
  step('case', ['list']);

  head('records');
  step('record', []); step('record', ['nope', 'v1', 'pay']); file(`${evals}/runs.tsv`);
  step('report', []);
  step('record', ['finding', 'v1', 'pay', 'F1']); step('record', ['finding', 'v1', 'pay', 'F1', 'maybe']); step('record', ['finding', 'v1', 'pay', 'F9', 'found']);
  step('record', ['finding', 'v1', 'pay', 'F', 'found']); step('record', ['finding', 'v1', 'nope', 'F1', 'found']); step('record', ['finding', 'v1', 'calm', 'F1', 'found']);
  step('record', ['extra', 'v1', 'pay']); step('record', ['extra', 'v1', 'pay', 'maybe']);
  step('record', ['quiet', 'v1']); step('record', ['quiet', 'v1', 'pay']); step('record', ['quiet', 'v1', 'nope']);
  step('record', ['cost', 'v1', 'pay']); step('record', ['cost', 'v1', 'pay', 'lots']); step('record', ['cost', 'v1', 'pay', '-5']); step('record', ['cost', 'v1', 'pay', '1.5']); step('record', ['cost', 'v1', 'pay', '']);
  step('record', ['finding', 'v1', 'pay', 'F1', 'found', '/api/x & "this" \\ that 100%']); step('record', ['finding', 'v1', 'pay', 'F2', 'missed']);
  step('record', ['finding', 'v1', 'pay', 'F3', 'partial']); step('record', ['finding', 'v1', 'pay', 'F4', 'missed']); step('record', ['finding', 'v1', 'pay', 'F10', 'missed']);
  step('record', ['finding', 'v1', 'x.y-z_1', 'F1', 'missed']);
  step('record', ['extra', 'v1', 'pay', 'rejected', 'says the lock is missing']); step('record', ['extra', 'v1', 'pay', 'real']); step('record', ['extra', 'v1', 'calm', 'rejected', 'naming']);
  step('record', ['quiet', 'v1', 'calm']); step('record', ['quiet', 'v1', 'loud', 'nothing at all']); step('record', ['quiet', 'v1', 'loud']); step('record', ['extra', 'v1', 'loud', 'rejected']);
  file(`${evals}/runs.tsv`);

  head('reports');
  step('report', []); step('report', ['nope']); step('report', ['run']); step('report', ['run', 'nope']); step('report', ['run', 'v1', 'v2']); step('report', ['diff', 'v1']);
  step('record', ['cost', 'v1', 'pay', '123457', 'sonnet', 'a note']); step('record', ['cost', 'v1', 'calm', '50000']); step('record', ['cost', 'v0', 'pay', '0', 'other']);
  file(`${evals}/costs.tsv`);
  step('report', []);
  for (const [f, v] of [['F1', 'found'], ['F2', 'found'], ['F3', 'missed'], ['F4', 'partial']]) step('record', ['finding', 'v 2', 'pay', f, v]);
  step('record', ['finding', 'v 2', 'x.y-z_1', 'F1', 'missed']);
  step('record', ['quiet', 'v 2', 'calm']); step('record', ['extra', 'v 2', 'loud', 'rejected', 'one']); step('record', ['extra', 'v 2', 'loud', 'rejected']); step('record', ['extra', 'v 2', 'loud', 'real', 'a true one']);
  step('record', ['quiet', 'v 2', 'windows']); step('record', ['cost', 'v 2', 'pay', '200000', 'haiku']);
  step('report', []); step('report', ['run', 'v1']); step('report', ['run', 'v 2'], { env: { FORCE_COLOR: '1' } });
  step('report', ['run', 'v1'], { env: { FORCE_COLOR: '0' } }); step('report', ['run', 'v1'], { env: { FORCE_COLOR: '1', NO_COLOR: '1' } });
  step('report', ['diff', 'v1', 'v 2']); step('report', ['diff', 'v 2', 'v1']); step('report', ['diff', 'v1', 'v1']); step('report', ['diff', 'v1', 'nope']);
  // eighths and quarters land on an exact half: printf rounds those to the even number, toFixed rounds them up
  for (const [set, nf] of [['eight', 8], ['forty', 40], ['nineteen', 19], ['twenty', 20]]) {
    const d = `${root}/${set}`;
    write(`${d}/c/case.md`, `Case: c\nRange: a..b\n${Array.from({ length: nf }, (_, i) => `F${i + 1} | f:${i} | k${i % 3} | t\n`).join('')}`);
    let rows = 'date\trun\tcase\tfinding\tverdict\tnote\n';
    for (let k = 1; k <= 8; k++) {
      for (let i = 1; i <= nf; i++) rows += `d\tr${k}\tc\tF${i}\t${i <= k ? 'found' : i === k + 1 && k % 2 ? 'partial' : 'missed'}\t\n`;
      for (let i = 0; i < 4; i++) rows += `d\tr${k}\th${i}\t${i < k % 4 ? 'extra\trejected' : 'quiet\tquiet'}\t\n`;
    }
    write(`${d}/runs.tsv`, rows);
    write(`${d}/costs.tsv`, 'date\trun\tcase\ttokens\tmodel\tnote\n' + Array.from({ length: 8 }, (_, k) => `d\tr${k + 1}\tc\t${(k + 1) * 80000}\t\t\n`).join(''));
    step('report', nf === 19 || nf === 20 ? ['run', 'r1'] : [], { env: { EVALS_DIR: d } });   // below 20 findings a set is small
  }

  head('without EVALS_DIR');
  step('case', ['new', 'here', 'HEAD~1', 'HEAD'], { env: { EVALS_DIR: '' }, cwd: `${repo}/src` });
  step('case', ['list'], { env: { EVALS_DIR: '' }, cwd: `${repo}/src` }); step('record', ['cost', 'v1', 'here', '5'], { env: { EVALS_DIR: '' } }); step('report', [], { env: { EVALS_DIR: '' } });
  step('case', ['list'], { env: { EVALS_DIR: '' }, cwd: root }); step('record', ['quiet', 'a', 'b'], { env: { EVALS_DIR: '' }, cwd: root });
  fs.rmSync(`${repo}/evals`, { recursive: true });

  head('blind');
  const b = (n) => `${root}/blind-${n}`;
  const listing = (d) => put(`files in ${d.replaceAll(root, '<ROOT>')}`, git('-C', d, 'ls-files', '--others', '--cached').split('\n').sort().join('\n') || '(none)');
  step('blind', []); step('blind', ['pay']); step('blind', ['nope', b('x')]); step('blind', ['--archive', 'pay']);
  step('blind', ['pay', b('plain')]); listing(b('plain')); file(`${b('plain')}/REVIEW.md`); file(`${b('plain')}/evals`);
  step('blind', ['pay', b('plain')]); step('blind', ['--archive', 'pay', b('plain')]);
  write(`${repo}/REVIEW.md`, '# Rules\nkeep this\ntold by case:pay\ncase:pay-2 is another case\n(case:pay) in brackets\nround case:r26, gone\ncase:r261 stays\ncafé case:other\nx.y: case:xAy-z_1 stays, the dot is a dot\nlast line, no newline');
  write(`${repo}/src/REVIEW.md`, '# Source rules\nno atoi\ntagged case:r27\n');
  git('add', '.'); git('commit', '-qm', 'rules');
  fs.writeFileSync(`${evals}/pay/case.md`, fs.readFileSync(`${evals}/pay/case.md`, 'utf8').replace(/^Date:.*$/m, '$&\nGroups: r26  r27'));
  step('blind', ['pay', b('rules')]); file(`${b('rules')}/REVIEW.md`);
  write(`${b('rules')}/left.txt`, 'by the last reviewer\n');
  step('blind', ['--reuse', 'x.y-z_1', b('rules')]); listing(b('rules')); file(`${b('rules')}/REVIEW.md`);
  step('blind', ['--reuse', 'pay', b('new')]); listing(b('new'));
  fs.mkdirSync(b('mine')); step('blind', ['--reuse', 'pay', b('mine')]);
  fs.mkdirSync(`${root}/other`); call('git', ['init', '-q'], { cwd: `${root}/other` }); write(`${root}/other/.review-loop/.blind-worktree`, '');
  step('blind', ['--reuse', 'pay', `${root}/other`]);
  write(`${root}/tree/gone/REVIEW.md`, 'rules of a moved directory\n'); write(`${root}/tree/src/deep/REVIEW.md`, 'deep rule\n');
  step('blind', ['--archive', 'pay', b('arch')], { env: { REVIEW_TREE: `${root}/tree` } });
  put('entries', fs.readdirSync(b('arch')).sort().join('\n')); put('skill', fs.readdirSync(`${b('arch')}/_skill`).sort().join('\n'));
  for (const f of ['REVIEW.md', 'range.diff', 'changed-files.txt', 'src/deep/b.c']) file(`${b('arch')}/${f}`);
  put('sweep hits are there', String(fs.statSync(`${b('arch')}/_sweep-hits.txt`).size > 0)); if (flag('--full')) file(`${b('arch')}/_sweep-hits.txt`);
  put('the repository is as it was', git('status', '--porcelain') || '(clean)');
} finally {
  try { for (const l of git('worktree', 'list', '--porcelain').split('\n').filter((x) => x.startsWith('worktree ')).slice(1)) git('worktree', 'remove', '--force', l.slice(9)); } catch { /* the directory goes anyway */ }
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 5 });
}

const text = out.join('\n') + '\n';
if (flag('--print')) process.stdout.write(text);
else if (flag('--update')) { fs.writeFileSync(golden, text); console.log(`wrote ${golden}`); }
else {
  const want = fs.readFileSync(golden, 'utf8').replaceAll('\r\n', '\n').split('\n'), got = text.split('\n');
  const i = got.findIndex((l, n) => l !== want[n]);
  if (i < 0 && want.length === got.length) console.log(`same as recorded (${out.filter((l) => l.startsWith('$ ')).length} steps)`);
  else {
    const n = i < 0 ? got.length - 1 : i;
    console.log(`differs from tests/eval-golden.txt at line ${n + 1}:`);
    for (let j = Math.max(0, n - 4); j < n; j++) console.log(`    ${want[j]}`);
    console.log(`  - ${want[n]}\n  + ${got[n]}`);
    process.exitCode = 1;
  }
}
