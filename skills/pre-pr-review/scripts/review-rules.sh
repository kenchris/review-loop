#!/usr/bin/env bash
# The review rules that apply to a change: the root REVIEW.md, then every directory's REVIEW.md on the way down to each changed
# file, the way OWNERS files work. A big repository keeps the rules for a component next to it (or in a private mirror tree)
# instead of in one file at the root that nobody can keep current.
#
#   review-rules.sh <base> <tip>          print the rules for the range, root first, then each directory from the top down
#   review-rules.sh files <base> <tip>    only the rule files that apply, one per line
#   review-rules.sh gates                 every guard line of every REVIEW.gate: name, directory, pattern (tab-separated)
#   review-rules.sh guards [<gates>]      read paths on stdin, print "name<TAB>path" for each guard line a path falls under
#   review-rules.sh stale [dirs]          rules that no longer reach any file, one per line ("file<TAB>why"): a rule file in
#                                         $REVIEW_TREE whose directory is gone from the checkout (with where it went, when a
#                                         rename says so), and a guard line whose pattern matches no tracked file. "dirs" does
#                                         only the first, which is quick on any repository. Exit 1 when it finds any.
#
# Where the files are:
#   the root      $REVIEW_FILE (default <root>/REVIEW.md), and $REVIEW_TREE/REVIEW.md
#   a directory   <root>/<dir>/REVIEW.md in the checkout, and $REVIEW_TREE/<dir>/REVIEW.md in a private mirror tree whose
#                 paths copy the checkout's (review-loop sets REVIEW_TREE to .review-loop/tree when that folder exists)
# Guards: $REVIEW_GATE_FILE (default <root>/REVIEW.gate) and every REVIEW.gate in a subdirectory of the checkout or of
# $REVIEW_TREE. Lines are "Name ## ERE". In a directory's file the pattern is matched against the path relative to that
# directory, so third_party/blink/renderer/core/inspector/REVIEW.gate can say "Protocol ## ^protocol/".
# The checkout's files are read from the working tree: the rules of today, also for an older range.
set -eu
top="$(git rev-parse --show-toplevel)"
root_file="${REVIEW_FILE:-$top/REVIEW.md}"
tree="${REVIEW_TREE:-}"
[ -n "$tree" ] && [ ! -d "$tree" ] && tree=""
root_gate="${REVIEW_GATE_FILE:-$top/REVIEW.gate}"
here="$(cd "$(dirname "$0")" && pwd)"

changed() { # the paths of a range, deletions included (their directory's rules still apply)
  git diff --name-only --no-renames "$1...$2" 2>/dev/null || git diff --name-only --no-renames "$1" "$2"
}

# The rule files for a range, root first, then by directory from the top down: "label<TAB>file".
rule_files() {
  git rev-parse --verify -q "$1^{commit}" >/dev/null || { echo "review-rules: not a commit: $1" >&2; exit 2; }
  git rev-parse --verify -q "$2^{commit}" >/dev/null || { echo "review-rules: not a commit: $2" >&2; exit 2; }
  [ -f "$root_file" ] && printf 'REVIEW.md (whole repository)\t%s\n' "$root_file"
  [ -n "$tree" ] && [ -f "$tree/REVIEW.md" ] && printf 'REVIEW.md (whole repository, private)\t%s\n' "$tree/REVIEW.md"
  changed "$1" "$2" | awk '{ n = split($0, p, "/"); d = ""; for (i = 1; i < n; i++) { d = (d == "" ? p[i] : d "/" p[i]); print d } }' |
    LC_ALL=C sort -u | while IFS= read -r d; do
      [ -f "$top/$d/REVIEW.md" ] && printf '%s/REVIEW.md\t%s\n' "$d" "$top/$d/REVIEW.md"
      [ -n "$tree" ] && [ -f "$tree/$d/REVIEW.md" ] && printf '%s/REVIEW.md (private)\t%s\n' "$d" "$tree/$d/REVIEW.md"
    done
  return 0
}

# Every guard line: "name<TAB>dir<TAB>ERE", dir empty for the whole repository.
gates() {
  read_gate() { # file dir
    local line
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      case "$line" in ''|'#'*) continue ;; esac
      case "$line" in
        *' ## '*) printf '%s\t%s\t%s\n' "${line%% ## *}" "$2" "${line#* ## }" ;;
        *) echo "review-rules: $1: not 'Name ## path regex': $line" >&2; return 2 ;;
      esac
    done < "$1"
  }
  [ -f "$root_gate" ] && { read_gate "$root_gate" "" || exit 2; }
  git -C "$top" ls-files -- '*REVIEW.gate' | while IFS= read -r f; do
    case "$f" in */REVIEW.gate) read_gate "$top/$f" "${f%/REVIEW.gate}" || exit 2 ;; esac
  done
  if [ -n "$tree" ]; then
    (cd "$tree" && find . -name REVIEW.gate -type f) | LC_ALL=C sort | while IFS= read -r f; do
      f="${f#./}"
      if [ "$f" = REVIEW.gate ]; then read_gate "$tree/$f" "" || exit 2; else read_gate "$tree/$f" "${f%/REVIEW.gate}" || exit 2; fi
    done
  fi
}

# Where the files of a directory that is gone went: the last commit that deleted something under it, read with rename
# detection over the whole commit (a pathspec would hide the new side of the rename). Prints the new directory, or nothing.
moved_to() {
  local c old new rel
  c="$(git -C "$top" log -1 --format=%H --diff-filter=D -- "$1/" 2>/dev/null)"
  [ -n "$c" ] || return 0
  git -C "$top" show -M --diff-filter=R --name-status --format= "$c" | while IFS=$'\t' read -r _ old new; do
    case "$old" in "$1"/*) ;; *) continue ;; esac
    rel="${old#"$1"/}"
    case "$new" in */"$rel") echo "${new%/"$rel"}"; break ;; esac
  done
}

stale() {
  local found=0 f d to
  if [ -n "$tree" ]; then
    while IFS= read -r f; do
      f="${f#./}"; d="$(dirname "$f")"
      [ "$d" = . ] && continue
      [ -n "$(git -C "$top" ls-files -- "$d/" | head -1)" ] && continue
      to="$(moved_to "$d")"
      printf '%s\tno tracked directory %s in the checkout%s\n' "$tree/$f" "$d" "${to:+ (moved to $to? move the file to $tree/$to/)}"
      found=1
    done < <(cd "$tree" && find . \( -name REVIEW.md -o -name REVIEW.gate \) -type f | LC_ALL=C sort)
  fi
  if [ "${1:-}" != dirs ]; then
    local g name dir re
    g="$(gates)" || exit 2
    while IFS=$'\t' read -r name dir re; do
      [ -n "$name" ] || continue
      if git -C "$top" ls-files -- ${dir:+"$dir/"} | GATE_DIR="$dir" GATE_RE="$re" awk '   # ENVIRON: -v would eat the backslashes
          BEGIN { d = ENVIRON["GATE_DIR"]; re = ENVIRON["GATE_RE"] }
          { p = $0; if (d != "") p = substr(p, length(d) + 2); if (p ~ re) { hit = 1; exit } } END { exit !hit }'; then continue; fi
      printf '%s\tguard "%s" matches no tracked file: %s\n' "${dir:-(root)}/REVIEW.gate" "$name" "$re"
      found=1
    done <<< "$g"
  fi
  return $((found == 0 ? 0 : 1))
}

case "${1:-}" in
  stale)
    stale "${2:-}" ;;
  files)
    [ $# -eq 3 ] || { echo "usage: review-rules.sh files <base> <tip>" >&2; exit 2; }
    rule_files "$2" "$3" | cut -f2 ;;
  gates)
    gates ;;
  guards)
    g="${2:-}"
    if [ -z "$g" ]; then g="$(mktemp)"; trap 'rm -f "$g"' EXIT; gates > "$g"; fi
    awk -F'\t' '
      FNR == NR { n++; name[n] = $1; dir[n] = $2; re[n] = $3; next }
      { path = $0; sub(/\r$/, "", path)
        for (i = 1; i <= n; i++) {
          if (dir[i] == "") rel = path
          else if (index(path, dir[i] "/") == 1) rel = substr(path, length(dir[i]) + 2)
          else continue
          if (rel ~ re[i]) print name[i] "\t" path
        } }' "$g" - ;;
  ""|-h|--help|help)
    sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
  *)
    [ $# -eq 2 ] || { echo "usage: review-rules.sh <base> <tip>   (or: files <base> <tip> | gates | guards)" >&2; exit 2; }
    list="$(rule_files "$1" "$2")" || exit 2
    if [ -z "$list" ]; then echo "review-rules: no REVIEW.md applies to $1..$2 (the reviewer gets the skills only)" >&2; exit 0; fi
    echo "# Review rules for $1..$2"
    echo
    echo "From $(printf '%s\n' "$list" | wc -l | tr -d ' ') file(s), the whole repository first, then each directory from the top down."
    echo "A directory's rules apply to the files under it. Where two disagree, the deeper one wins."
    printf '%s\n' "$list" | while IFS=$'\t' read -r label file; do
      echo
      echo "===== $label ====="
      echo
      sed 's/\r$//' "$file"
    done ;;
esac
