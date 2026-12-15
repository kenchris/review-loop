# Using review-loop without adding files to a project

Use this when you want review-loop on a project that hasn't agreed to it, or that won't take review files in its tree (Chromium, say). Nothing is added to the project. Everything review-loop reads or writes besides the code lives in a hidden `.review-loop/` folder in your clone, and git ignores that folder in your clone only.

It's the same set of files as the normal setup, only somewhere else. Moving in later is a copy (see the end).

## Set up

In the repository:

    review-loop init --private
    review-loop doctor

`init --private` creates:

| In `.review-loop/` | What it is |
|---|---|
| `REVIEW.md` | what failure means here, the guards, what to ignore |
| `REVIEW.sweeps` | your own search rules |
| `REVIEW.gate` | guard paths, and the lines a report must state for them |
| `reviews/` | review reports, `score.tsv`, the threads ledger |
| `tree/` | per-directory rules (see below) |
| `evals/` | eval cases and runs (created when you make the first case) |

It also adds `/.review-loop/` to `.git/info/exclude`. That file works like `.gitignore` but lives inside `.git/`, so it's never committed and the project's own `.gitignore` stays as it is. If git already ignores the folder (through your global excludes file, say), `init` leaves the exclude file alone.

`review-loop doctor` then shows the folder, checks that git ignores it and that nothing in it is tracked, and lists the `REVIEW.md` in use. `git status` in the project should print nothing.

There are no settings to make. Every command looks for `.review-loop/` at the root of the repository it runs in, so each of your repositories has its own folder and nothing is shared between them by accident. From a linked worktree (`git worktree add`), the main checkout's `.review-loop/` is used.

To skip running `init` in every new clone, put one line in your global excludes file and git will ignore the folder everywhere:

    git config --global core.excludesFile      # prints the file, if you have one
    echo '.review-loop/' >> ~/.config/git/ignore

## Per-directory rules

A big repository needs different rules for different parts. Put them in `.review-loop/tree/`, at the path of the directory they're about:

    .review-loop/tree/third_party/blink/renderer/core/inspector/REVIEW.md
    .review-loop/tree/third_party/blink/renderer/core/inspector/REVIEW.gate

The `REVIEW.md` applies to every file below that directory in the checkout. The patterns in that `REVIEW.gate` are matched against paths relative to the directory, so `Protocol ## ^protocol/` there marks `third_party/blink/renderer/core/inspector/protocol/` as a guard.

    review-loop rules origin/main HEAD

prints the rules for a change: `.review-loop/REVIEW.md` first, then each directory's file from the top down, from both the checkout and the private tree. That output is what the reviewer reads. `review-loop depth` and `review-loop gate` read every `REVIEW.gate` the same way, and a blind eval run gets the merged rules with the case's own lines taken out.

The tree copies the checkout's paths, so it doesn't follow a move. When `comp/old/` becomes `comp/new/` upstream, `.review-loop/tree/comp/old/REVIEW.md` applies to nothing and the reviewer goes without it. `review-loop rules stale` lists every private rule file whose directory is gone, with the new place when a rename in history says so, and every guard line that matches no tracked file. `review-loop doctor` runs the same check and a blind eval run warns about the files. Move the file yourself: nothing is moved for you.

## Keeping the folder safe

The folder is ignored, so git won't back it up. `git clean -x` (or `-X`) deletes it, and so does deleting the clone. If the rules and the eval cases matter to you, make the folder its own repository and push it somewhere private:

    git -C .review-loop init
    git -C .review-loop remote add origin <a private repository>

Git treats a repository inside an ignored folder as just more ignored files, so this doesn't touch the project. On a new clone, `git clone <that repository> .review-loop` brings everything back. You still need the exclude line in that clone, so run `review-loop init --private` there too, or set the global excludes line above.

## Settings, if you need them

Every location can still be set by hand. Put shell assignments in `.review-loop/config.env`, or in a file named by `REVIEW_LOOP_CONFIG`:

| Setting | What it is | Default with `.review-loop/` |
|---|---|---|
| `REVIEW_FILE` | the root `REVIEW.md` | `.review-loop/REVIEW.md` |
| `REVIEW_TREE` | the per-directory rules | `.review-loop/tree` |
| `REVIEW_SWEEPS` | your own sweeps | `.review-loop/REVIEW.sweeps` |
| `REVIEW_GATE_FILE` | the root `REVIEW.gate` | `.review-loop/REVIEW.gate` |
| `REVIEWS_DIR` | reports, scores, threads ledger | `.review-loop/reviews` |
| `EVALS_DIR` | eval cases and runs | `.review-loop/evals` |

`REVIEW_LOOP_DIR` points at a private folder outside the clone, laid out the same way. The older setup, a `config.env` outside the clone that `REVIEW_LOOP_CONFIG` or a `.review-loop.env` points at, also still works. Both need a setting per repository, which gets old fast once you have several. The hidden folder doesn't.

A private `REVIEW.md` replaces the project's own root `REVIEW.md` if it has one, the same as setting `REVIEW_FILE`. Copy across what you want to keep. Directory files committed in the project still apply.

## What to know

- **The agent finds the rules through `review-loop`.** The `/pre-pr-review` skill tells it to run `review-loop rules` (and `review-loop doctor` to see the setup). An agent that can't run the command doesn't know about `.review-loop/`. Then tell it in the request: "the review rules are in `.review-loop/`".
- **CI can't see the folder**, so it can't run your private sweeps or the gate. `review-loop gate` still works on your machine, against your private reports.
- **Nothing is shared.** Teammates review with their own folders, and a review report stays in yours. The pull request or CL doesn't carry it.
- **This setup is tested** by `tests/run.sh` in a scratch repository (init, doctor, rules, a worktree, a blind eval run). It has been run on Windows with Git Bash.

## Moving in later

When the team says yes, copy the files to the project root (and the tree's files to their directories), then remove the folder:

    cp .review-loop/REVIEW.md .review-loop/REVIEW.sweeps .review-loop/REVIEW.gate .
    (cd .review-loop/tree && find . -name 'REVIEW.*') | while read -r f; do cp ".review-loop/tree/$f" "$f"; done
    cp -r .review-loop/reviews .
    rm -rf .review-loop

The root and the directories are the default places for all of them, so nothing else changes. Then go on with level 3 of the [README](../README.md): commit a report and make the gate a rule.
