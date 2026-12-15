#!/usr/bin/env node
// Record how a run of the reviewer did on an eval case.
//
//   eval-record.mjs finding <run> <case> <Fn> found|partial|missed [note]
//   eval-record.mjs extra   <run> <case> real|rejected [note]
//   eval-record.mjs quiet   <run> <case> [note]                     a healthy case on which the reviewer reported nothing
//   eval-record.mjs cost    <run> <case> <tokens> [model] [note]    what the run of that case cost (to $EVALS_DIR/costs.tsv)
//
// <run> labels one run of the reviewer (a date, or the version of the lenses it used). For each finding of the case,
// record whether the report had it (found), had part of it or the same line with the opposite conclusion (partial), or not (missed).
// Findings in the report that are not in the case are "extras": real if you confirm them in the code, rejected if they are wrong or noise.
// On a healthy case ("Kind: healthy") every comment is an extra, and no comment at all is recorded as quiet: without that row
// a good result would look the same as a case that was never run.
// Writes to $EVALS_DIR/runs.tsv (default: <repository root>/evals/runs.tsv).
import fs from 'node:fs';
import { evalsDir, readCase, readRows, stop, today } from './eval-lib.mjs';

const dir = evalsDir();
const runs = `${dir}/runs.tsv`, costs = `${dir}/costs.tsv`;
fs.mkdirSync(dir, { recursive: true });
const start = (file, header) => { if (!fs.existsSync(file)) fs.writeFileSync(file, header.join('\t') + '\n'); };
start(runs, ['date', 'run', 'case', 'finding', 'verdict', 'note']);

const add = (file, ...cells) => fs.appendFileSync(file, [today(), ...cells].join('\t') + '\n');
const need = (n, usage) => { if (args.length < n) stop(`usage: eval-record.mjs ${usage}`); };
const recorded = (run, id, what) => readRows(runs).some((r) => r[1] === run && r[2] === id && r[3] === what);

const [command, ...args] = process.argv.slice(2);
const [run, id] = args;
if (command === 'finding') {
  need(4, 'finding <run> <case> <Fn> found|partial|missed [note]');
  const [, , finding, verdict, note = ''] = args;
  if (!['found', 'partial', 'missed'].includes(verdict)) stop('verdict is found, partial or missed');
  const c = readCase(dir, id);
  if (c?.healthy) stop(`case ${id} is healthy, so it has no findings: record quiet, or an extra for each comment`);
  if (!c?.findings.some((f) => f.id === finding)) stop(`case ${id} has no finding ${finding}`);
  add(runs, run, id, finding, verdict, note);
} else if (command === 'extra') {
  need(3, 'extra <run> <case> real|rejected [note]');
  const [, , verdict, note = ''] = args;
  if (!['real', 'rejected'].includes(verdict)) stop('verdict is real or rejected');
  if (recorded(run, id, 'quiet')) stop(`run ${run} has case ${id} as quiet: remove that row from ${runs} first`);
  add(runs, run, id, 'extra', verdict, note);
} else if (command === 'quiet') {
  need(2, 'quiet <run> <case> [note]');
  if (!readCase(dir, id)?.healthy) stop(`case ${id} is not a healthy case (no 'Kind: healthy' line): record its findings as missed`);
  if (recorded(run, id, 'quiet')) stop(`run ${run} has case ${id} as quiet already`);
  if (recorded(run, id, 'extra')) stop(`run ${run} has comments on case ${id}, so it was not quiet`);
  add(runs, run, id, 'quiet', 'quiet', args[2] ?? '');
} else if (command === 'cost') {
  need(3, 'cost <run> <case> <tokens> [model] [note]');
  const [, , tokens, model = '', note = ''] = args;
  if (!/^[0-9]+$/.test(tokens)) stop('tokens is a whole number (all readers and the verify step added up)');
  start(costs, ['date', 'run', 'case', 'tokens', 'model', 'note']);
  add(costs, run, id, tokens, model, note);
} else stop('usage: eval-record.mjs finding|extra|quiet|cost');
