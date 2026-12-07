#!/usr/bin/env bash
# Set up a blind run of the reviewer on an eval case.
#
#   eval-blind.sh [--archive] <id> <dest>
#
# Without --archive: checks out the case's tip (the change before any finding was fixed) as a detached worktree at <dest>.
# With --archive: exports the tip as a plain tree with no git history (stricter: the reviewer cannot look at later commits), plus
#   range.diff (the patch of the range), changed-files.txt, _skill/ (the review skill's text and class list, to read from inside
#   the tree), and _sweep-hits.txt (the mechanical sweeps over the range, every hit listed).
# Either way <dest> has no evals directory, and a REVIEW.md: today's rules for the case's range (review-rules.sh: the root
# REVIEW.md or $REVIEW_FILE, then every directory's REVIEW.md on the way to a changed file, from the checkout and from
# $REVIEW_TREE) with every line removed that carries the tag "case:<id>", or "case:<group>" for a group the case lists on its
# "Groups:" line (a line the repo wrote down because of that very change, or of its round, would give the answer away).
# A worktree also gets an empty .review-loop/, so review-loop run inside it does not fall back to the main checkout's private
# folder (and its evals).
# Prints the instructions to hand to the reviewer.
# Remove a worktree afterwards with: git worktree remove --force <dest>   (an archive is just a directory)
set -eu
archive=0
if [ "${1:-}" = "--archive" ]; then archive=1; shift; fi
[ $# -eq 2 ] || { echo "usage: eval-blind.sh [--archive] <id> <dest>"; exit 2; }
id="$1"; dest="$2"
here="$(cd "$(dirname "$0")" && pwd)"
top="$(git rev-parse --show-toplevel)"
dir="${EVALS_DIR:-$top/evals}"
case_file="$dir/$id/case.md"
[ -f "$case_file" ] || { echo "no such case: $id"; exit 2; }
range="$(sed -n 's/^Range:[[:space:]]*//p' "$case_file" | head -1)"
base="${range%%..*}"; tip="${range##*..}"
groups="$(sed -n 's/^Groups:[[:space:]]*//p' "$case_file" | head -1)"
[ ! -e "$dest" ] || { echo "$dest exists"; exit 2; }

if [ "$archive" -eq 1 ]; then
  mkdir -p "$dest"
  git archive "$tip" | tar -x -C "$dest"
  git diff "$base..$tip" > "$dest/range.diff"
  git diff --name-only "$base..$tip" > "$dest/changed-files.txt"
  mkdir -p "$dest/_skill"
  cp "$here/../../pre-pr-review/SKILL.md" "$dest/_skill/SKILL.md"
  cp "$here/../../pre-pr-review/references/classes.md" "$dest/_skill/classes.md"
  sweeps=("$here/../../pre-pr-review/scripts/sweeps/"*.sweeps)
  own="${REVIEW_SWEEPS:-$top/REVIEW.sweeps}"
  [ -f "$own" ] && sweeps+=("$own")
  DIFF_SWEEPS_MAX=0 bash "$here/../../pre-pr-review/scripts/diff-sweeps.sh" "$base" "$tip" "${sweeps[@]}" > "$dest/_sweep-hits.txt" 2>&1 || true
else
  git worktree add -q --detach "$dest" "$tip"
  mkdir -p "$dest/.review-loop"
fi
rm -rf "$dest/evals"

# Today's rules are what the reviewer would have now, so those are what it gets: an old tip has none, or older ones. Lines tagged
# with this case, or a group of it, are left out.
bash "$here/../../pre-pr-review/scripts/review-rules.sh" "$base" "$tip" > "$dest/REVIEW.md.all" || { rm -f "$dest/REVIEW.md.all"; exit 2; }
if [ -s "$dest/REVIEW.md.all" ]; then
  mv "$dest/REVIEW.md.all" "$dest/REVIEW.md"
  dropped=0
  for tag in "$id" $groups; do
    n="$(grep -c "case:$tag\([^A-Za-z0-9._-]\|\$\)" "$dest/REVIEW.md" || true)"
    dropped=$((dropped + n))
    grep -v "case:$tag\([^A-Za-z0-9._-]\|\$\)" "$dest/REVIEW.md" > "$dest/REVIEW.md.blind" || true
    mv "$dest/REVIEW.md.blind" "$dest/REVIEW.md"
  done
  echo "REVIEW.md: $(bash "$here/../../pre-pr-review/scripts/review-rules.sh" files "$base" "$tip" | wc -l | tr -d ' ') rule file(s) merged, $dropped line(s) left out (tags: $id $groups)" >&2
else
  rm -f "$dest/REVIEW.md.all" "$dest/REVIEW.md"
  echo "no REVIEW.md applies to the range: the reviewer gets the skills only" >&2
fi

cat <<EOF
Blind review of the change $base..$tip, at $dest.

Rules for the reviewer:
- Work read-only in $dest. Do not edit, commit or post anything.
- Review the range with the pre-pr-review skill (multipass if you were asked to).
- Do not read anything outside $dest, do not look at history after $tip (no later commits, no other branches, no pull request
  discussion), and do not look for an evals directory.
- Write the report in the pre-pr-review format, and list what you read in full and what you skimmed.
EOF
