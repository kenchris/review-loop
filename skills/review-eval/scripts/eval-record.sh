#!/usr/bin/env bash
# Record how a run of the reviewer did on an eval case.
#
#   eval-record.sh finding <run> <case> <Fn> found|partial|missed [note]
#   eval-record.sh extra   <run> <case> real|rejected [note]
#   eval-record.sh quiet   <run> <case> [note]                     a healthy case on which the reviewer reported nothing
#   eval-record.sh cost    <run> <case> <tokens> [model] [note]    what the run of that case cost (to $EVALS_DIR/costs.tsv)
#
# <run> labels one run of the reviewer (a date, or the version of the lenses it used). For each finding of the case,
# record whether the report had it (found), had part of it or the same line with the opposite conclusion (partial), or not (missed).
# Findings in the report that are not in the case are "extras": real if you confirm them in the code, rejected if they are wrong or noise.
# On a healthy case ("Kind: healthy") every comment is an extra, and no comment at all is recorded as quiet: without that row
# a good result would look the same as a case that was never run.
# Writes to $EVALS_DIR/runs.tsv (default: <repository root>/evals/runs.tsv).
set -eu
dir="${EVALS_DIR:-$(git rev-parse --show-toplevel)/evals}"
f="$dir/runs.tsv"
mkdir -p "$dir"
[ -f "$f" ] || printf 'date\trun\tcase\tfinding\tverdict\tnote\n' > "$f"
now="$(date +%Y-%m-%d)"
healthy() { grep -Eq '^Kind:[[:space:]]*healthy[[:space:]]*$' "$dir/$1/case.md" 2>/dev/null; }
has_row() { # run, case, finding: is there such a row already?
  R="$1" C="$2" awk -F'\t' -v k="$3" '$2 == ENVIRON["R"] && $3 == ENVIRON["C"] && $4 == k { hit = 1 } END { exit !hit }' "$f"
}
case "${1:-}" in
  finding)
    [ $# -ge 5 ] || { echo "usage: eval-record.sh finding <run> <case> <Fn> found|partial|missed [note]"; exit 2; }
    case "$5" in found|partial|missed) ;; *) echo "verdict is found, partial or missed"; exit 2 ;; esac
    if healthy "$3"; then echo "case $3 is healthy, so it has no findings: record quiet, or an extra for each comment"; exit 2; fi
    grep -Eq "^$4 \|" "$dir/$3/case.md" 2>/dev/null || { echo "case $3 has no finding $4"; exit 2; }
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$2" "$3" "$4" "$5" "${6:-}" >> "$f" ;;
  extra)
    [ $# -ge 4 ] || { echo "usage: eval-record.sh extra <run> <case> real|rejected [note]"; exit 2; }
    case "$4" in real|rejected) ;; *) echo "verdict is real or rejected"; exit 2 ;; esac
    if has_row "$2" "$3" quiet; then echo "run $2 has case $3 as quiet: remove that row from $f first"; exit 2; fi
    printf '%s\t%s\t%s\textra\t%s\t%s\n' "$now" "$2" "$3" "$4" "${5:-}" >> "$f" ;;
  quiet)
    [ $# -ge 3 ] || { echo "usage: eval-record.sh quiet <run> <case> [note]"; exit 2; }
    healthy "$3" || { echo "case $3 is not a healthy case (no 'Kind: healthy' line): record its findings as missed"; exit 2; }
    if has_row "$2" "$3" quiet; then echo "run $2 has case $3 as quiet already"; exit 2; fi
    if has_row "$2" "$3" extra; then echo "run $2 has comments on case $3, so it was not quiet"; exit 2; fi
    printf '%s\t%s\t%s\tquiet\tquiet\t%s\n' "$now" "$2" "$3" "${4:-}" >> "$f" ;;
  cost)
    [ $# -ge 4 ] || { echo "usage: eval-record.sh cost <run> <case> <tokens> [model] [note]"; exit 2; }
    case "$4" in ''|*[!0-9]*) echo "tokens is a whole number (all readers and the verify step added up)"; exit 2 ;; esac
    c="$dir/costs.tsv"
    [ -f "$c" ] || printf 'date\trun\tcase\ttokens\tmodel\tnote\n' > "$c"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$2" "$3" "$4" "${5:-}" "${6:-}" >> "$c" ;;
  *) echo "usage: eval-record.sh finding|extra|quiet|cost"; exit 2 ;;
esac
