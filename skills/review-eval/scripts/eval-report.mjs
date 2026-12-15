#!/usr/bin/env node
// Report the recorded runs.
//
//   eval-report.mjs                 recall and noise per run, per case and per class within each run (the class is the third field
//                                   of the finding's line in its case.md); the latest run is listed finding by finding; with costs
//                                   recorded, tokens per case and recall per 100k tokens
//   eval-report.mjs run <run>       one run, listed finding by finding
//   eval-report.mjs diff <runA> <runB>   the findings whose verdict changed between two runs (a lens change that helped or hurt),
//                                   and the healthy cases where the number of rejected comments changed
//
// recall = (found + partial/2) / findings recorded;  strict recall counts only "found".
// noise  = rejected extras / everything the reviewer reported (found + partial + extras), on the cases with known bugs.
// Healthy cases ("Kind: healthy" in case.md) are counted apart: rejected comments per healthy case. They stay out of the noise
// percentage, so that a run from before the set had healthy cases still compares with one from after.
// Findings with no verdict in a run are not counted for that run, nor is a healthy case with neither "quiet" nor an extra;
// record all of a case's findings before comparing runs.
// The verdicts are coloured in a terminal; not in a pipe or with NO_COLOR set. FORCE_COLOR=1 colours them anywhere.
import fs from 'node:fs';
import { byBytes, caseIds, evalsDir, readCase, readRows, stop } from './eval-lib.mjs';

process.stdout.on('error', () => process.exit(0));   // the reader of a pipe went away (| head)

const dir = evalsDir(), runsFile = `${dir}/runs.tsv`, costsFile = `${dir}/costs.tsv`;
if (!fs.existsSync(runsFile)) stop(`no runs recorded (${runsFile})`, 0);

const rows = readRows(runsFile).map(([, run, id, finding, verdict, note = '']) => ({ run, id, finding, verdict, note }));
const cases = new Map(caseIds(dir).map((id) => [id, readCase(dir, id)]));
// The healthy cases, as far as some rows can tell: a case recorded as quiet was healthy then, even if its case.md is gone by now.
const healthyIn = (some) => new Set([...[...cases.values()].filter((c) => c.healthy), ...some.filter((r) => r.finding === 'quiet')].map((x) => x.id));

function print(lines) { if (lines.length) process.stdout.write(lines.join('\n') + '\n'); }

// A number with d decimals, where an exact half goes to the even digit, as printf does: 12.5 is 12 and 0.25 is 0.2. toFixed rounds
// those up, which would move the numbers of old reports.
function fixed(x, d) {
  const exact = x.toFixed(d + 60), cut = exact.length - 60;
  if (!/^50*$/.test(exact.slice(cut))) return x.toFixed(d);
  const down = exact.slice(0, cut).replace(/\.$/, '');
  return Number(down.at(-1)) % 2 === 0 ? down : x.toFixed(d);
}

function paint(word) {
  const padded = word.padEnd(8);   // padded first, so the colour codes do not upset the columns
  const { NO_COLOR, FORCE_COLOR, TERM } = process.env;
  const on = !NO_COLOR && (FORCE_COLOR ? FORCE_COLOR !== '0' : process.stdout.isTTY && TERM !== 'dumb');
  return on ? `\x1b[${{ Missed: 31, Partial: 33, Noise: 33 }[word] ?? 32}m${padded}\x1b[0m` : padded;
}

// found, partial, missed and the extras, for a run or a part of one
const count = () => ({ findings: 0, found: 0, partial: 0, real: 0, rejected: 0 });
function tally(c, verdict) { c.findings++; if (verdict === 'found') c.found++; else if (verdict === 'partial') c.partial++; }
const recall = (c) => (100 * (c.found + c.partial / 2)) / c.findings;
const entry = (map, key, make) => { if (!map.has(key)) map.set(key, make()); return map.get(key); };

function collect(only) {
  const runs = new Map(), wanted = rows.filter((r) => !only || r.run === only), healthy = healthyIn(wanted);
  for (const { run, id, finding, verdict, note } of wanted) {
    const r = entry(runs, run, () => ({ ...count(), perCase: new Map(), perClass: new Map(), listing: [], healthyListing: [],
      healthyCases: new Set(), noisyCases: new Set(), healthyReal: 0, healthyRejected: 0 }));
    const line = (word, what, rest) => `    ${paint(word)} ${what}${rest ? `  ${rest}` : ''}`;
    if (healthy.has(id)) {
      r.healthyCases.add(id);
      if (finding === 'quiet') { r.healthyListing.push(line('Quiet', id, cases.get(id)?.healthy ? cases.get(id).source : '')); continue; }
      if (finding === 'extra') {
        if (verdict === 'real') r.healthyReal++; else { r.healthyRejected++; r.noisyCases.add(id); }
        r.healthyListing.push(line(verdict === 'real' ? 'Real' : 'Noise', id, note));
        continue;
      }
    }
    const perCase = entry(r.perCase, id, count);
    if (finding === 'extra') {
      const kind = verdict === 'real' ? 'real' : 'rejected';
      perCase[kind]++; r[kind]++;
      r.listing.push(line(kind === 'real' ? 'Real' : 'Noise', `${id} extra`, note));
      continue;
    }
    const known = cases.get(id)?.findings.findLast((f) => f.id === finding);
    tally(r, verdict); tally(perCase, verdict); tally(entry(r.perClass, known?.cls || '(no class)', count), verdict);
    r.listing.push(line({ found: 'Found', partial: 'Partial' }[verdict] ?? 'Missed', `${id} ${finding}`,
      known ? known.place + (known.text ? `  ${known.text}` : '') : ''));
  }
  return runs;
}

function report(only) {
  const runs = collect(only), out = [];
  const last = rows.findLast((r) => !only || r.run === only)?.run;   // the latest run, or the one asked for, is listed in full
  for (const [name, r] of runs) {
    out.push(`run ${name}: ${r.findings} findings, found ${r.found}, partial ${r.partial}, missed ${r.findings - r.found - r.partial}, extras real ${r.real} rejected ${r.rejected}`);
    if (name === last) {
      if (r.listing.length) out.push('  changes with known bugs:', ...r.listing);
      if (r.healthyListing.length) out.push('  healthy changes:', ...r.healthyListing);
    }
    if (r.findings > 0) {
      out.push(`  recall ${fixed(recall(r), 0)}% (strict ${fixed((100 * r.found) / r.findings, 0)}%): ${r.found} of ${r.findings} findings caught`
        + (r.partial ? `, ${r.partial} in part` : '')
        + (r.findings < 20 ? ` (a small set: one finding is ${fixed(100 / r.findings, 0)} points)` : ''));
    }
    const comments = r.found + r.partial + r.real + r.rejected;
    if (comments > 0) out.push(`  noise ${fixed((100 * r.rejected) / comments, 0)}%: ${r.rejected} of ${comments} comments rejected`);
    const h = r.healthyCases.size;
    if (h > 0) {
      out.push(`  healthy changes: ${fixed(r.healthyRejected / h, 1)} rejected comments per change, ${h - r.noisyCases.size} of ${h} without any`
        + (r.healthyReal ? `, ${r.healthyReal} correct comment(s) there` : ''));
    }
    if (name !== last) {
      for (const [id, c] of r.perCase) out.push(`    ${id}: found ${c.found}/${c.findings}, partial ${c.partial}, extras real ${c.real} rejected ${c.rejected}`);
    }
    if (r.perClass.size) out.push('  by class (across the cases):');
    for (const [cls, c] of r.perClass) out.push(`    ${cls}: recall ${fixed(recall(c), 0)}%, found ${c.found}/${c.findings}, partial ${c.partial}`);
  }
  return out;
}

// What the runs cost, if costs were recorded (eval-record.mjs cost): tokens per case, and recall per 100k tokens.
function costReport(only) {
  if (!fs.existsSync(costsFile)) return [];
  const costs = new Map(), scores = new Map();
  for (const r of rows) if (r.finding !== 'extra' && r.finding !== 'quiet') tally(entry(scores, r.run, count), r.verdict);
  for (const [, run, , tokens, model = ''] of readRows(costsFile)) {
    if (only && run !== only) continue;
    const c = entry(costs, run, () => ({ tokens: 0, cases: 0, model }));
    c.tokens += Number(tokens) || 0; c.cases++;
  }
  const out = costs.size ? [''] : [];
  for (const [run, c] of costs) {
    const s = scores.get(run);
    out.push(`cost ${run}: ${c.tokens} tokens over ${c.cases} case(s), ${Math.trunc(c.tokens / c.cases)} per case${c.model ? ` (${c.model})` : ''}`
      + (s && c.tokens > 0 ? `, recall ${fixed(recall(s), 0)}% = ${fixed(recall(s) / (c.tokens / 100000), 1)} points per 100k tokens` : ''));
  }
  return out;
}

function diff(a, b) {
  const verdicts = { [a]: new Map(), [b]: new Map() }, noise = { [a]: new Map(), [b]: new Map() };
  for (const r of rows) {
    if (r.run !== a && r.run !== b) continue;
    if (r.finding === 'quiet' || r.finding === 'extra') noise[r.run].set(r.id, (noise[r.run].get(r.id) ?? 0) + (r.verdict === 'rejected' ? 1 : 0));
    else verdicts[r.run].set(`${r.id} ${r.finding}`, r.verdict);
  }
  const out = [], healthy = healthyIn(rows), said = (n) => (n === 0 ? 'quiet' : `${n} rejected`);
  for (const [key, now] of verdicts[b]) {
    const before = verdicts[a].get(key);
    if (before !== now) out.push(`${key}: ${before ?? `(not in ${a})`} -> ${now}`);
  }
  for (const [id, now] of noise[b]) {
    const before = noise[a].get(id);
    if (healthy.has(id) && before !== now) out.push(`${id} (healthy): ${before === undefined ? `(not in ${a})` : said(before)} -> ${said(now)}`);
  }
  return out.sort(byBytes);
}

const [mode, ...names] = process.argv.slice(2);
if (mode === 'diff' && names.length === 2) print(diff(...names));
else if (mode === undefined) print([...report(''), ...costReport('')]);
else if (mode === 'run' && names.length === 1) {
  if (!rows.some((r) => r.run === names[0])) stop(`no run ${names[0]} recorded in ${runsFile}`);
  print([...report(names[0]), ...costReport(names[0])]);
} else stop('usage: eval-report.mjs [run <run> | diff <runA> <runB>]');
