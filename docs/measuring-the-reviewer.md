# Measuring the reviewer

You changed a line in `REVIEW.md`, or switched to a cheaper model. Did the review get better or worse? This guide answers that with your own past bugs: run the reviewer on changes that shipped a bug, without telling it, and count what it catches. Run it on healthy changes too and count what it complains about for no reason.

`/review-eval` in the agent does the reviewing and spends allowance. The `review-loop eval` commands are scripts that call no model. They need `node` 18 or newer, and `eval blind` needs bash too.

## The short way

    /review-eval

With nothing after it, it looks at what you have and offers the next step. The first time it looks for three past bugs and three healthy changes and shows them to you before it saves any. Then it tells you what a run will cost, if it has an earlier run to go by, and asks before it starts. After a run you get the result and one suggestion for what to do next.

The rest of this page is the same thing step by step, for when you want to do a part yourself.

## 1. Find past bugs

    review-loop eval find

It goes through the fixes and reverts in your git history, newest first, and traces each one back to the change that seems to have brought the bug in:

      15  fixes and reverts looked at (there are more: --limit)
       0  fixed inside the change that had the bug, left out
       2  not traced
      13  traced, to 13 change(s)

    #1196  Improved the logic of conflict handling in AnonymizerEngine (#1196)  (2024-01-09, 4 file(s))
      fixed by 2523c7b74a  fix(anonymizer): stop REMOVE_INTERSECTIONS from leaving flagged text in clear (#2331)
        why: 4 line(s) the fix changed came from it
      review-loop eval case new pr-1196 ca7772ce49 629c5dcdab "fixed by 2523c7b74a"

That example is from [presidio](https://github.com/microsoft/presidio). Nothing is saved or changed.

| Option | What it does |
|---|---|
| `--limit <n>` | how many fixes to trace, 30 if you don't say |
| `--since <date>` | only fixes from then on, for example `--since 2026-06-01` |
| `--path <dir>` | only fixes that touch this directory. Use it on a big repository |
| `--branch <ref>` | another branch than the one you're on |
| `--json` | the same as JSON, with the fixes it couldn't trace |

**Check every one before you save it.** A revert or a `Fixes:` line names the commit. Everything else is `git blame`, and blame also points at a commit that only moved the line. Open the change and make sure the bug is there after it and wasn't there before. If the first suspect is wrong, the `or:` lines have the next ones. Leave out dependency bumps, outages and anything a reviewer couldn't have seen in the diff.

It finds fixes by their commit message, so one that doesn't say fix, revert or regression is missed. It can't see that several commits were one pull request if they were rebased onto the branch.

You can also get cases from review comments: see [learning from reviews](learning-from-reviews.md).

## 2. Save a case

Run the command it printed, then add the bug to the file it created, one line per bug:

    F1 | src/retry.js:88 | state | the retry sends a new key, so a card is charged twice

That's an id, the place, a class of your choosing and what goes wrong. The report groups recall by class.

## 3. Add healthy changes

A reviewer that complains about everything catches every bug. To see that, you need changes with nothing wrong in them, about as many as you have bugs:

    review-loop eval find --healthy-for pr-1196

Give it a case, or the tip commit of a change you haven't saved. It suggests up to three changes of like size, close in time and in the same directories if it can, that no later fix was traced to. It lists later fixes to the same files. Read those before you decide, since a change nobody has fixed yet can still have a bug. It takes around 20 seconds on a repository with a few thousand commits.

Save it with the command it prints (`eval case new --healthy ...`) and write on the `Checked:` line what you looked at.

Three bugs and three healthy changes are enough to start. `review-loop eval case list` shows the set.

## 4. Run the reviewer

In the agent:

    /review-eval run pr-1196

The reviewer gets the change as it was, without the findings and without rules that were written because of that bug. Each case costs a full review. The agent compares the report with the case and records the result under a label for the run, such as `lenses-v3`. These are the commands it uses, if you want to record by hand:

    review-loop eval record finding lenses-v3 pr-1196 F1 found      or partial, or missed
    review-loop eval record extra lenses-v3 pr-1252 rejected "why"  a comment that was wrong or not worth making (real if it was right)
    review-loop eval record quiet lenses-v3 pr-1252                 a healthy change with no comments at all
    review-loop eval record cost lenses-v3 pr-1196 200000 sonnet    tokens used

Don't skip `quiet`. Without it a good result looks the same as a case you never ran.

## 5. Read the report

    review-loop eval report

The latest run is listed line by line, earlier ones as numbers. `eval report run <run>` lists another one.

    run v2: 2 findings, found 1, partial 0, missed 1, extras real 0 rejected 1
      changes with known bugs:
        Found    pay F1  src/retry.js:88  the retry sends a new key, so a card is charged twice
        Missed   pay F2  src/csv.js:12  the export drops the last row
        Noise    pay extra  says the lock is missing, it is taken by the caller
      healthy changes:
        Quiet    h1  PR 1488, rename billing page
        Noise    h2  naming nit
      recall 50% (strict 50%): 1 of 2 findings caught (a small set: one finding is 50 points)
      noise 50%: 1 of 2 comments rejected
      healthy changes: 0.5 rejected comments per change, 1 of 2 without any

- **recall** is how many of the known bugs it caught. A partial counts as half, and strict leaves partials out.
- **noise** is how many of its comments on the buggy changes were wrong.
- **healthy changes** are counted apart, so a run from before you had any still compares with a new one.

The verdicts have colours in a terminal. `NO_COLOR=1` turns them off and `FORCE_COLOR=1` turns them on in a pipe.

## 6. Change something and compare

Run the same cases again under a new label, then:

    review-loop eval report diff lenses-v3 lenses-v4

You get the findings whose verdict changed and the healthy changes that got quieter or noisier. Keep the change if it caught more, lost nothing and didn't get noisier.

Scores move a bit by luck. Run once more with nothing changed to see how much, before you believe a small gain. And don't judge a rule on the bug it was written for.

## Where it's kept

Cases are in `evals/<id>/case.md`, results in `evals/runs.tsv` and costs in `evals/costs.tsv`. With `review-loop init --private` they're under `.review-loop/evals/`, outside the project. They describe bugs in your code, so think about that before you commit them to a public repository.

The case format and the reasons behind the method are in [the skill](../skills/review-eval/SKILL.md) and its [method notes](../skills/review-eval/references/method.md).
