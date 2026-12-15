---
name: review-eval
description: Measure how well the self-review works, and whether a change to its lenses, prompts or model helped. Keeps a set of past findings as test cases, runs the reviewer blind on them, and records recall and noise. Use after outside review of a change, before and after editing the review skill, and every few rounds as a hold-out. Not for reviewing a change (use `pre-pr-review`) and not for deciding review threads (use `triage`).
license: Apache-2.0
argument-hint: "[nothing: guided | new-case | run <case> | report | diff <runA> <runB>]"
disable-model-invocation: true
---

# Review eval

A list of past findings is not learning: it makes the next review longer, not better. This skill makes the reviewer answer to its own history. Every finding that outside reviewers (people, bots, incident reviews) raised on a change becomes a test case; the reviewer is run blind on the change as it was before the fix; what it found and missed is recorded. Whenever the lenses, prompts or model change, the reviewer is rescored against the whole set, and the change is kept only if recall did not fall and noise did not rise.

Two numbers matter, and both are needed: **recall** (of the real problems, how many the review reported) and **noise** (of what the review reported, how much was wrong or not worth a comment). Recall can always be raised by reporting more; noise is what that costs the author, and an author that is an agent pays for each nit with another commit and another cycle.

## With no argument: the guided flow

Look at where the set stands, say it in a sentence, and take the next step with the owner. `review-loop eval case list` gives the cases and `review-loop eval report` the runs. With an argument, do what it says instead.

1. **No cases yet: build a small set.** Say that you'll look for past bugs in git to test the reviewer on, then follow "Finding cases in the history" below. Stop at three bugs you could confirm in the code and find a healthy change for each (`--healthy-for <tip commit>`, since nothing is saved yet). Show one table: the change, bug or healthy, the defect in a sentence with `path:line`, and the fix it came from (for a healthy one, what you checked). Ask once whether to save it, and save only what the owner agreed to. Fewer than three is fine; never pad the set with a bug you couldn't confirm. If git has none, offer the review threads (`review-loop threads cases`) or a bug the owner remembers.
2. **Cases without a result: offer a run.** Ask one question that has everything in it: which cases, how many readers and which model, and the cost. Take the cost from earlier runs (the `cost` lines of the report, tokens per case times the cases). With no earlier run, say you don't know yet and offer one bug and one healthy change first to find out. Start nothing before a yes. Then do "Running a case" for each, with one `<run>` label for all of them.
3. **After a run: show the result and recommend one next step.** Print the report's listing and its recall, noise and healthy lines as they are, in a code block. Quote its numbers and don't work out your own. Then pick the first that fits, and say why in a sentence:
   - a case of the set has no result in this run (compare with `eval case list`, the report doesn't name them): finish the run before you conclude anything, and say what the rest will cost;
   - fewer than about ten bugs: add more cases, since one finding moves recall by ten points or more;
   - only one run so far: run the same set once more with nothing changed, to see how far the scores move by luck;
   - one class is missed on two or more cases: propose one change for it, a sweep if it can be searched for, else a line in `REVIEW.md`. Show the exact text, and change nothing before a yes;
   - healthy changes get rejected comments of the same kind: propose one change that stops that kind;
   - none of these: say the reviewer does well on this set and stop.
4. **After a change to the reviewer: compare.** Run the same cases under a new label and show `review-loop eval report diff <old> <new>`. Recommend keeping the change only if findings were gained, none lost, and the healthy changes got no noisier. A gain no larger than the difference between the two unchanged runs is luck until it repeats. A gain only on the case the change was written from doesn't count.

One step per turn: end with the recommended step as a question and let the owner choose.

## The eval set

One directory per case under `evals/` (or `$EVALS_DIR`): `evals/<id>/case.md`.

```
Case: <id>
Range: <full sha of base>..<full sha of tip>     # the change as it was reviewed, before any finding was fixed
Source: <outside reviewer | incident | audit, with a link or a number>
Date: <yyyy-mm-dd>
Groups: <optional: tags of the round or batch this case belongs to, space separated>

Findings (one per line: id | path:line | class | the defect, in a sentence):

F1 | src/session/store.cpp:212 | state | a damaged metadata file is read as "no metadata", so the next write replaces it
F2 | src/api/params.cpp:88 | validation | a non-string `model_id` is treated as absent
```

Rules for a good case:

- The tip is a real commit that still exists (keep a tag or branch for it, or the case cannot be rerun).
- Every finding was **verified** by a person who knows the code: where the bug is and that it is a bug. A wrong outside comment is not a finding; record it in the Source line as rejected so nobody adds it later.
- A finding says what input or state breaks what, not "this looks risky".
- Incidents and reverts are the best cases: they are the bugs that really cost something. Add the change that caused the incident, the fix-forward, and where the bug was.

The scripts named below run with `node` (18 or newer), or as `review-loop eval case|record|report|blind|find`. Use the command when there is one: in Git Bash on Windows a note that starts with `/` reaches a script run directly as a Windows path.

`scripts/eval-case.mjs new <id> <base> <tip> [source]` creates the file; `eval-case.mjs list` lists the cases.

**Finding cases in the history.** `node scripts/eval-find.mjs` (or `review-loop eval find`; needs node, makes no model call) lists fixes and reverts and traces each to the change that seems to have brought the bug in, with the `case new` command for it. `--since`, `--limit` and `--path <dir>` narrow it on a big repository. What it prints is a lead, since blame also points at commits that only moved a line. For each one you want:

1. Read the fix, then the change at its tip and its base. Keep it only if the bug is there at the tip, isn't at the base, and a real caller reaches it. When the first suspect only moved the code, look at the next (the `or:` lines).
2. Drop what no reviewer could have seen in the diff: an outage, a dependency bump, a revert for product reasons. Skip the changes it marks as large.
3. Show the owner the list (change, defect in a sentence, the fix) and save what they agree to. Three bugs and three healthy changes are enough for a first run.

**Healthy cases.** Add changes with no known bug too, about one for each case with findings and of like size, area and age. `eval-case.mjs new --healthy <id> <base> <tip> [source]` writes `Kind: healthy` and no findings section. On these, each comment that turns out wrong is noise, which is a fairer measure than the extras on a buggy change. `eval-find.mjs --healthy-for <case id | commit>` suggests up to three (give the tip commit while the case isn't saved yet) and lists the later fixes to the same files. Before calling one healthy, look at the later commits to the same files: a change that was fixed or reverted afterwards is a case with a finding. Write what you looked at on the `Checked:` line. Never tell the reviewer which kind a case is.

## Running a case (the hold-out)

1. `scripts/eval-blind.mjs [--archive | --reuse] <id> <dest>` sets up the change at `<dest>`, with today's review rules for the range merged into one `REVIEW.md` (the root file and every directory's, as `review-loop rules` prints them), without `evals/` and without the lines tagged `case:<id>`, or `case:<group>` for a group on the case's `Groups:` line (tag a class line in `REVIEW.md` when it was written because of that case, or because of the round the case came from: a reviewer that can read it has been told the answer). It uses today's rules, wherever they are kept (the repository, `.review-loop/` or `$REVIEW_FILE` and `$REVIEW_TREE`), since an old tip has none or older ones, and prints the instructions for the reviewer. A worktree also gets an empty `.review-loop/`, so `review-loop` run inside it does not reach the main checkout's private folder and its evals. By default `<dest>` is a detached worktree, which shares the repository's object store, so "no history after the tip" is a rule the reviewer is told. With `--archive` it is a plain tree with no history, plus `range.diff`, `changed-files.txt`, the skill text in `_skill/` and every mechanical sweep hit in `_sweep-hits.txt`: use that for a strict run. On a big repository, give every case of a run the same `<dest>` with `--reuse`: the worktree made for the first case is moved to the next tip in place (`checkout --force`, `clean -ffdx`), so git rewrites only the files that differ instead of checking the whole tree out again. It only reuses a worktree it made itself, and whatever the last reviewer left there is removed.
2. Run the `pre-pr-review` skill (multipass if that is what is being measured) in `<dest>` with those instructions. Use a fresh reader with nothing else in its context: a reader that has seen the findings proves nothing. Say which model and how many readers before launching.
3. Compare the report with the case, finding by finding. Record each: `scripts/eval-record.mjs finding <run> <case> <Fn> found|partial|missed [note]`. **found**: the report names the same defect at the same place, or the same bug at another line. **partial**: the same line with part of the defect, an example that can't happen in the real code, or the opposite conclusion. Run or trace the report's example before you call it found. **missed**: not reported.
4. Go through what the report found that is **not** in the case. Confirm each in the code. `eval-record.mjs extra <run> <case> real|rejected [note]`. **real**: correct and worth fixing. When it is a bug nobody had found, add it to the case as a new finding with a note, after verifying. **rejected**: wrong, or correct but not worth a comment. It is noise and counts against the reviewer. On a healthy case every comment is an extra; when there was none, record `eval-record.mjs quiet <run> <case>`, or the good result is not counted. A healthy case where a real extra is a bug is not healthy: make it a case with that finding. A correct remark about a stale docstring or a missing test doesn't change what the case is.
5. Record what each run cost: `scripts/eval-record.mjs cost <run> <case> <tokens> [model]` (the tokens the readers and the verify step used, added up from what the agent reports; record one for every case of the run). `scripts/eval-report.mjs` then lists the latest run finding by finding (Found, Partial or Missed with the defect, Quiet or Noise for the healthy cases; `eval-report.mjs run <run>` does the same for another run), and prints recall (strict and with partials) and noise per run and per case, rejected comments per healthy change, and tokens per case and recall per 100k tokens, so a cheaper model or fewer readers is judged on what it costs per finding. Remove the worktree when the run is over: `git worktree remove --force <dest>`.

`<run>` labels what was being measured: a date, or the version of the lenses (`lenses-v3`).

## Changing the reviewer

Before editing the lenses, sweeps or prompts: run the set once and keep the run label. After editing: run again under a new label, then `eval-report.mjs diff <old> <new>`. It lists the findings whose verdict changed, and the healthy cases that got quieter or noisier. Keep the edit if findings moved from missed to found and none moved the other way, and noise did not rise; otherwise it did not help, whatever it felt like. Never score on the cases a change was written from: the lines that came from a case carry its tag precisely so the blind run can drop them.

## Cost

A run is a full multipass review of the change. Do not run the whole set on every edit: run the cases that share the class you touched, and the whole set every few rounds. Use the cheapest model that can read code for the readers, three at most.

## What the set tells you

- Recall by class (the "by class" lines of `eval-report.mjs`, from the class field of each finding in the cases) shows which lens is weak: if state and ordering bugs inside one function are missed on every case, the answer is a sweep or a narrower reader, not a longer list.
- A class that is missed on two cases that were written months apart is the next script or lint rule (see `pre-pr-review`, "Keep it learning").
- Noise by lens shows which lenses are too loose to keep.
- A case the reviewer has found every time for five runs can leave the routine set (keep it for the full run).

See `references/method.md` for the choices behind this and for pitfalls.
