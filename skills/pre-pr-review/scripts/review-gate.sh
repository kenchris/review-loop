#!/usr/bin/env bash
# Gate: every commit of a change must be covered by a saved review report with no open finding.
#
#   review-gate.sh <base-ref> <ref> [<ref> ...]
#
# Reports are the files written by the multipass mode (references/multipass.md), one per reviewed range, in $REVIEWS_DIR
# (default: <repository root>/reviews). Each has
#   Reviewed-range: <base sha>..<tip sha>
#   Open: <n>
# The union of the ranges of the reports with "Open: 0" must contain every commit in <base-ref>..<ref> for each ref given.
# A report with Open above 0 that covers a needed commit fails the gate. Exit 1 on any failure, 2 when a ref is not a commit.
#
# Required lines: a repo can demand a stated check when a commit touches some paths (an API surface, a spec, a migration, a
# security boundary). One per line in $REVIEW_GATE_FILE (default <repository root>/REVIEW.gate), or in a REVIEW.gate in a
# subdirectory (of the checkout or of a private mirror tree, $REVIEW_TREE), where the pattern matches the path below that directory:
#   Name ## ERE of paths
# e.g.  Casing ## ^src/api/       Spec ## ^src/protocol/
# A commit that touches matching paths must also be covered by a report with a line "<Name>: checked ..." or "<Name>: n/a <reason>".
# (The older pair REVIEW_REQUIRE_PATHS + REVIEW_REQUIRE_LINE still works and counts as one more line.)
#
# Report-only commits: a commit that changes nothing but files in the reports folder (when that folder is inside the
# repository) needs no report of its own, since a report for it would need a commit too, and so on for ever. It is
# left out and counted; its reports are read like any others. Only the files review-loop keeps there count: *.md, score.tsv
# and threads-ledger.json. Anything else in that folder, a script for example, needs a review.
#
# Waiver: REVIEW_WAIVE="reason" prints the reason and passes. It is a decision for whoever owns the change; say so where the change is handed over.
set -u
base="${1:?usage: review-gate.sh <base-ref> <ref> [<ref> ...]}"; shift
top="$(git rev-parse --show-toplevel)"
dir="${REVIEWS_DIR:-$top/reviews}"

if [ -n "${REVIEW_WAIVE:-}" ]; then
  echo "review gate WAIVED: $REVIEW_WAIVE"
  exit 0
fi

for ref in "$base" "$@"; do
  git rev-parse --verify --quiet "$ref^{commit}" >/dev/null || { echo "review gate: '$ref' is not a commit in this repository" >&2; exit 2; }
done

# Required lines: every guard line of every REVIEW.gate (the root one and one per directory, see review-rules.sh), plus the
# older pair. One requirement per name: "Casing" in two directories is one line a report must state.
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
bash "$here/review-rules.sh" gates > "$tmp/gates" || { echo "review gate: fix the REVIEW.gate line above" >&2; exit 2; }
if [ -n "${REVIEW_REQUIRE_PATHS:-}" ] && [ -n "${REVIEW_REQUIRE_LINE:-}" ]; then
  printf '%s\t\t%s\n' "$REVIEW_REQUIRE_LINE" "$REVIEW_REQUIRE_PATHS" >> "$tmp/gates"
fi
req_name=()
while IFS= read -r n; do req_name+=("$n"); done < <(cut -f1 "$tmp/gates" | awk '!seen[$0]++')
nreq=${#req_name[@]}

need="$tmp/need"; have="$tmp/have"
: > "$have"
i=0; while [ "$i" -lt "$nreq" ]; do : > "$tmp/have_$i"; i=$((i + 1)); done

for r in "$@"; do git rev-list "$base..$r" 2>/dev/null; done | sort -u > "$need"

# Leave out the commits that only add or change reports.
reports_only=0
real_top="$(cd "$top" && pwd -P)"
real_dir="$(cd "$dir" 2>/dev/null && pwd -P || true)"
case "$real_dir" in
  "$real_top"/*)
    rel="${real_dir#"$real_top"/}/"
    : > "$tmp/kept"
    while read -r c; do
      files=$(git -c core.quotePath=false diff-tree --no-commit-id --name-only -r --root "$c" 2>/dev/null)
      # Every file is one of ours under the reports folder (the folder is compared as text, not as a pattern).
      if [ -n "$files" ] && printf '%s\n' "$files" | awk -v p="$rel" '
           { f = substr($0, length(p) + 1) }
           index($0, p) != 1 || (f !~ /\.md$/ && f != "score.tsv" && f != "threads-ledger.json") { other = 1 }
           END { exit other }'; then
        reports_only=$((reports_only + 1))
      else
        echo "$c" >> "$tmp/kept"
      fi
    done < "$need"
    mv "$tmp/kept" "$need"
    ;;
esac
[ "$reports_only" -gt 0 ] && echo "review gate: $reports_only commit(s) that only change reports in ${rel%/} left out"
[ -s "$need" ] || { echo "review gate: no commits to cover"; exit 0; }

bad=0
shopt -s nullglob
for f in "$dir"/*.md; do
  range=$(sed -n 's/^Reviewed-range:[[:space:]]*//p' "$f" | head -1)
  open=$(sed -n 's/^Open:[[:space:]]*//p' "$f" | head -1)
  [ -n "$range" ] || continue
  if [ "${open:-x}" != "0" ]; then
    # only a problem if this report covers something we need
    if git rev-list "$range" 2>/dev/null | sort -u | comm -12 - "$need" | grep -q .; then
      echo "FAIL $(basename "$f"): Open: ${open:-missing} (must be 0)"; bad=1
    fi
    continue
  fi
  git rev-list "$range" 2>/dev/null >> "$have" || echo "warning: $(basename "$f"): range not found: $range"
  i=0
  while [ "$i" -lt "$nreq" ]; do
    if grep -Eqi "^${req_name[$i]}:[[:space:]]*(checked|n/a)" "$f"; then git rev-list "$range" 2>/dev/null >> "$tmp/have_$i"; fi
    i=$((i + 1))
  done
done
sort -u "$have" -o "$have"

missing=$(comm -23 "$need" "$have")
if [ -n "$missing" ]; then
  echo "FAIL: $(printf '%s\n' "$missing" | wc -l | tr -d ' ') commit(s) are in no review report with Open: 0, for example:"
  printf '%s\n' "$missing" | head -5 | while read -r c; do git log -1 --format='  %h %s' "$c"; done
  bad=1
fi

# Which commits need which line: the guard names each commit's paths fall under.
while read -r c; do
  git diff-tree --no-commit-id --name-only -r --root "$c" 2>/dev/null | bash "$here/review-rules.sh" guards "$tmp/gates" |
    cut -f1 | sort -u | while IFS= read -r n; do printf '%s\t%s\n' "$n" "$c"; done
done < "$need" > "$tmp/needs"
i=0
while [ "$i" -lt "$nreq" ]; do
  name="${req_name[$i]}"
  awk -F'\t' -v n="$name" '$1 == n { print $2 }' "$tmp/needs" | sort -u > "$tmp/need_$i"
  sort -u "$tmp/have_$i" -o "$tmp/have_$i"
  short=$(comm -23 "$tmp/need_$i" "$tmp/have_$i")
  if [ -n "$short" ]; then
    where="$(awk -F'\t' -v n="$name" '$1 == n { printf "%s%s", (k++ ? ", " : ""), ($2 == "" ? $3 : $3 " under " $2 "/") }' "$tmp/gates")"
    echo "FAIL: $(printf '%s\n' "$short" | wc -l | tr -d ' ') commit(s) touch paths matching $where but no covering report has a '$name: checked' (or '$name: n/a <reason>') line, for example:"
    printf '%s\n' "$short" | head -5 | while read -r c; do git log -1 --format='  %h %s' "$c"; done
    bad=1
  fi
  i=$((i + 1))
done

if [ "$bad" -eq 0 ]; then
  echo "review gate: all $(wc -l < "$need" | tr -d ' ') commit(s) covered by reports"
else
  echo "STOP: run the multipass review and fix or explain every finding"
fi
exit "$bad"
