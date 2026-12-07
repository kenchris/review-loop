# Learning from review threads on GitHub and Gerrit

The retro needs the outside findings of a round. When they are review threads on open pull requests, three small tools get them into a form the retro and the eval can use. Node 18+ is the only requirement; the rest of review-loop is bash and git.

```
where GitHub is reachable                 anywhere (offline)
fetch-threads.mjs  ->  threads.jsonl  ->  threads.mjs ingest  ->  ledger
                                           threads.mjs worksheet -> retro
                                           threads.mjs verdict   -> (a decision per thread)
                                           threads.mjs cases     -> eval cases
```

With the command: `review-loop threads fetch|ingest|list|verdict|worksheet|cases`.

## 1. Fetch (a machine that can reach GitHub)

    node fetch-threads.mjs --repo owner/name [--author login] [--out threads.jsonl] [--all-threads]

- `--repo` is required; there is no default repository, organisation or author.
- The token is `GH_TOKEN` or `GITHUB_TOKEN`, else the one git holds for github.com (`git credential fill`). No `gh` CLI is needed.
- Behind a proxy set `HTTPS_PROXY` (and `NO_PROXY`). Node's built-in fetch ignores proxy settings, so the script tunnels through an HTTP proxy itself with `CONNECT`. A system-wide proxy that is not in the environment is not read: copy it into `HTTPS_PROXY`.
- Default: unresolved and outdated threads of open pull requests. `--all-threads` adds resolved ones.
- Progress goes to stderr: the repository, the proxy in use (host and port only), where the token came from, then one line per pull request (`[3/12] #898 branch: 5 thread(s)`, and how many were kept) and the elapsed time. `--quiet` turns it off. A request that gets no answer for 30 seconds fails with a message that names the route it used (the proxy, or a direct connection), so a blocked connection does not just hang.
- Not tested against the live API (only against a recorded response with `--response-file`, which is also how to try the converter without a network). The first live run is the test; the GraphQL query is the `reviewThreads` query from the exporter this replaces.

### Gerrit

    node fetch-gerrit.mjs --gerrit chromium-review.googlesource.com --query "owner:self status:open" [--all-threads] [--out threads.jsonl]

or `review-loop threads fetch --gerrit <host> --query "..."` (and `sync` the same way). `--query` is any Gerrit search and has no default. For eval cases from merged changes use something like `"project:devtools/devtools-frontend status:merged after:2026-06-01"` with `--all-threads`, since almost every thread on a merged change is resolved.

- It reads `/changes/<project>~<number>/comments`, which returns the published comments of every patchset. The web UI shows one patchset at a time, but the export has the whole review.
- A thread is a root comment plus the replies that point to it with `in_reply_to`. Its status comes from the `unresolved` flag of its last comment: `open` on the current patchset, `outdated` on an older one, else `resolved`. `commit_reviewed` is the commit of the root comment's patchset. A patchset-level comment has an empty `path`.
- `thread_id` is `gerrit:<host>:<root comment id>`. `pr` is the change number, `branch` the topic, `base_ref` the target branch.
- Sign-in: `GERRIT_USER` and `GERRIT_PASSWORD` (an HTTP password), else the host's cookie in `~/.gitcookies` (or `--cookies <file>`), else anonymous, which is enough for public changes.
- Not read: robot comments, drafts, and change messages that aren't file or patchset comments.
- `threads cases` needs `commit_reviewed` in your clone, and a normal clone doesn't fetch patchsets. Fetch the ones you want first: `git fetch origin refs/changes/<last two digits>/<change>/<patchset>` (for change 4242 patchset 3, `refs/changes/42/4242/3`). A case made from the last patchset of a merged change works without it only when that patchset is the commit that landed.
- Not yet run against a live Gerrit. It follows the REST documentation and is tested against a recorded shape (`--response-file`). The first real run is the test.

### The export (`threads.jsonl`, one JSON object per line)

| Field | Meaning |
|---|---|
| `repo`, `pr`, `pr_title`, `pr_author`, `branch`, `base_ref` | where the thread is |
| `head_sha`, `base_sha` | the pull request's head and base at fetch time |
| `thread_id` | GitHub's id (or `gerrit:<host>:<comment id>`), the key of the ledger |
| `status` | `open`, `outdated` (the code moved) or `resolved` |
| `path`, `line`, `start_line` | where the comment is |
| `commit_reviewed` | the commit the first comment was written on: the code the reviewer saw |
| `author`, `created_at`, `body` | the first comment |
| `comments` | every comment of the thread (`id`, `author`, `body`, `created_at`, `commit`) |

## 2. The ledger

`threads.mjs ingest threads.jsonl` adds the threads it has not seen, updates the status of known ones, and marks threads that are no longer exported. Pass `--full` when the export is the complete set of open threads (the default fetch): everything missing from it is then marked gone at once; without it a thread first seen today is kept. The ledger is `$THREADS_LEDGER`, `--ledger`, or `$REVIEWS_DIR/threads-ledger.json`. Each thread has a verdict:

| Verdict | Meaning |
|---|---|
| `new` | not decided yet |
| `fixed` | confirmed in the code and fixed (record the fixing commit with `--commit`) |
| `rejected` | the outside comment was wrong or does not apply (say why with `--note`) |
| `caught` | the self-review had already reported it |
| `missed` | real, and the self-review did not report it |
| `deferred` | real, decided not now |

`threads.mjs verdict <piece of the id> <verdict> [--commit sha] [--note text]` records one. `threads.mjs verdict --batch <file.tsv>` records many: one decision per line, `<id piece>` TAB `<verdict>` TAB `<commit or ->` TAB `<note or ->`; every line is checked first and nothing is written if one is wrong. The `triage` skill uses it. Because the ledger remembers, a later export shows only what is new, and a round does not start from 100 undecided threads.

## 3. The worksheet and the cases

- `threads.mjs import-md <export.md>` reads the older markdown export (the one with ` [--reports reviews]` lists the undecided and missed threads. Each row shows a self-review report entry within 15 lines of the comment, if there is one: a hint that it was caught, never a verdict. Human comments are marked: they usually carry design-level points.
- `threads.mjs cases --evals <dir> [--prefix p] [--group g] [--repo-dir d] [--tag]` writes an eval case for every pull request and reviewed commit that has threads with the verdict `fixed`: the tip is the commit reviewed, the base is the merge base with the pull request's base. Threads with the verdict `rejected` become comments in the case, never findings. Commits that are not in the repository are skipped with a message. `--tag` tags each tip `eval/<id>` so a history rewrite cannot take it. Only verified threads become findings: that is the rule that keeps a wrong comment from entering the eval.

## What goes where

The export, the ledger and the cases hold review comments and code from the repository. Keep them with the repository's private notes. This tool and its scripts hold none of it.
