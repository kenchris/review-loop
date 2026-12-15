#!/usr/bin/env node
// Create and list eval cases: a past change plus the findings that were raised on it.
//
//   eval-case.mjs new [--healthy] <id> <base> <tip> [source]   create evals/<id>/case.md for the range <base>..<tip>;
//                                                 --healthy: a change with no known bug, where every wrong comment is noise
//   eval-case.mjs list                            one line per case: id, range, number of findings (or "healthy")
//
// <tip> is the change as it was reviewed, BEFORE any finding was fixed. <source> says where the findings came from
// (an outside reviewer, an incident, an audit). Cases live in $EVALS_DIR (default: <repository root>/evals).
// Fill in the Findings section by hand; the format is in skills/review-eval/SKILL.md.
import fs from 'node:fs';
import { caseFile, caseIds, evalsDir, git, readCase, stop, today } from './eval-lib.mjs';

const dir = evalsDir();
const [command, ...args] = process.argv.slice(2);

if (command === 'new') {
  const healthy = args[0] === '--healthy';
  if (healthy) args.shift();
  if (args.length < 3) stop('usage: eval-case.mjs new [--healthy] <id> <base> <tip> [source]');
  const [id, baseRef, tipRef, source = ''] = args;
  if (!/^[A-Za-z0-9._-]+$/.test(id)) stop('id must be letters, digits, . _ -');
  const base = git(['rev-parse', '--verify', `${baseRef}^{commit}`]).out, tip = git(['rev-parse', '--verify', `${tipRef}^{commit}`]).out;
  if (git(['merge-base', '--is-ancestor', base, tip], { check: false }).status !== 0) stop(`${baseRef} is not an ancestor of ${tipRef}`);
  if (fs.existsSync(`${dir}/${id}`)) stop(`case ${id} exists`);
  const file = caseFile(dir, id);
  fs.mkdirSync(`${dir}/${id}`, { recursive: true });
  fs.writeFileSync(file, [`Case: ${id}`, `Range: ${base}..${tip}`, `Source: ${source}`, `Date: ${today()}`,
    ...(healthy ? ['Kind: healthy', 'Checked: '] : ['', 'Findings (one per line: id | path:line | class | the defect, in a sentence):', '',
      '# F1 | path/to/file:123 | state | what is wrong and what input or state shows it']), ''].join('\n'));
  console.log(`created ${file} (${healthy ? 'say on the Checked line what you looked at to call it healthy: later fixes, reverts'
    : 'add the findings below the heading, one per line, no leading #'})`);
} else if (command === 'list') {
  for (const id of caseIds(dir)) {
    const c = readCase(dir, id);
    console.log(`${c.name}\t${c.range.slice(0, 21)}...\t${c.healthy ? 'healthy' : `${c.findings.length} findings`}`);
  }
} else stop('usage: eval-case.mjs new|list');
