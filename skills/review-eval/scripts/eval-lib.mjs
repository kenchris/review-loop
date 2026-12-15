// What the eval scripts share: where the set is, reading a case, and talking to git. Node and git only, no packages.
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

// Ends the script the way its callers expect: the reason on stdout, exit 2.
export function stop(message, code = 2) { console.log(message); process.exit(code); }

// git, with its own error text passed on. A failure ends the script with git's exit code, unless the caller wants to look at it.
export function git(args, { cwd, check = true } = {}) {
  const r = spawnSync('git', args, { cwd, encoding: 'utf8', maxBuffer: 2 ** 30, windowsHide: true, stdio: ['ignore', 'pipe', check ? 'inherit' : 'ignore'] });
  if (r.error) stop(`git ${args[0]}: ${r.error.message}`);
  if (check && r.status !== 0) process.exit(r.status ?? 1);
  return { status: r.status, out: r.stdout.trimEnd() };
}

export const repoTop = () => git(['rev-parse', '--show-toplevel']).out;
export const evalsDir = () => process.env.EVALS_DIR || `${repoTop()}/evals`;

export function today() {   // the local date, yyyy-mm-dd
  const d = new Date(), two = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`;
}

// False for anything that isn't there. On Linux and macOS a path below a file (runs.tsv/case.md) is an error of its own, hence the try.
function isFile(f) { try { return fs.statSync(f).isFile(); } catch { return false; } }
export const caseFile = (dir, id) => `${dir}/${id}/case.md`;

// Every directory of the set that has a case.md, in byte order so that a list is the same on every machine.
export function caseIds(dir) {
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir).filter((id) => !id.startsWith('.') && isFile(caseFile(dir, id))).sort(byBytes);
}
export const byBytes = (a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b));

// A case: its header lines and its findings ("F1 | path:line | class | the defect", where the defect may hold a | of its own).
export function readCase(dir, id) {
  const f = caseFile(dir, id);
  if (!isFile(f)) return null;
  const lines = fs.readFileSync(f, 'utf8').split(/\r?\n/);
  const header = (name) => lines.find((l) => l.startsWith(`${name}:`))?.slice(name.length + 1).trim() ?? '';
  const tidy = (s = '') => s.replaceAll('\t', ' ').trim();
  const findings = lines.filter((l) => /^F[0-9]+ \|/.test(l)).map((l) => {
    const [fid, place, cls, ...text] = l.split('|');
    return { id: tidy(fid), place: tidy(place), cls: tidy(cls), text: tidy(text.join('|')) };
  });
  return { id, name: header('Case'), range: header('Range'), source: tidy(header('Source')), groups: header('Groups'),
    healthy: lines.some((l) => /^Kind:\s*healthy\s*$/.test(l)), findings };
}

// The rows of runs.tsv or costs.tsv, without the header line.
export function readRows(file) {
  return fs.readFileSync(file, 'utf8').split(/\r?\n/).slice(1).filter((l) => l !== '').map((l) => l.split('\t'));
}
