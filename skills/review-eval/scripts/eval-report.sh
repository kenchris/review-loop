#!/usr/bin/env bash
# Report the recorded runs.
#
#   eval-report.sh                  recall and noise per run, per case and per class within each run (the class is the third field
#                                   of the finding's line in its case.md); the latest run is listed finding by finding; with costs
#                                   recorded, tokens per case and recall per 100k tokens
#   eval-report.sh run <run>        one run, listed finding by finding
#   eval-report.sh diff <runA> <runB>   the findings whose verdict changed between two runs (a lens change that helped or hurt),
#                                   and the healthy cases where the number of rejected comments changed
#
# recall = (found + partial/2) / findings recorded;  strict recall counts only "found".
# noise  = rejected extras / everything the reviewer reported (found + partial + extras), on the cases with known bugs.
# Healthy cases ("Kind: healthy" in case.md) are counted apart: rejected comments per healthy case. They stay out of the noise
# percentage, so that a run from before the set had healthy cases still compares with one from after.
# Findings with no verdict in a run are not counted for that run, nor is a healthy case with neither "quiet" nor an extra;
# record all of a case's findings before comparing runs.
# The verdicts are coloured in a terminal; not in a pipe or with NO_COLOR set. FORCE_COLOR=1 colours them anywhere.
set -eu
dir="${EVALS_DIR:-$(git rev-parse --show-toplevel)/evals}"
f="$dir/runs.tsv"
[ -f "$f" ] || { echo "no runs recorded ($f)"; exit 0; }
usage="usage: eval-report.sh [run <run> | diff <runA> <runB>]"

# What the cases say, one row each: "F <case> <Fn> <class> <path:line> <defect>" for a finding, "H <case> <source>" for a
# healthy case. Tab separated, with a header so the file is never empty.
meta="$(mktemp)"; trap 'rm -f "$meta"' EXIT
printf 'kind\tcase\n' > "$meta"
for c in "$dir"/*/case.md; do
  [ -f "$c" ] || continue
  id="$(basename "$(dirname "$c")")"
  awk -v id="$id" '
    function trim(s) { gsub(/\t/, " ", s); gsub(/^[ ]+|[ \r]+$/, "", s); return s }
    /^Source:/ { src = $0; sub(/^Source:/, "", src); src = trim(src) }
    /^Kind:[ \t]*healthy[ \t\r]*$/ { healthy = 1 }
    /^F[0-9]+ \|/ {
      split($0, p, "|"); text = $0
      if (!sub(/^[^|]*\|[^|]*\|[^|]*\|/, "", text)) text = ""   # the defect may hold a | of its own
      print "F\t" id "\t" trim(p[1]) "\t" trim(p[3]) "\t" trim(p[2]) "\t" trim(text)
    }
    END { if (healthy) print "H\t" id "\t" src }' "$c"
done >> "$meta"

mode="${1:-all}"; only=""
case "$mode" in
  diff)
    [ $# -eq 3 ] || { echo "$usage"; exit 2; }
    awk -F'\t' -v a="$2" -v b="$3" '
      FNR == NR { if ($1 == "H") healthy[$2] = 1; next }
      FNR == 1 { next }
      $4 == "quiet" { healthy[$3] = 1 }
      $4 == "quiet" || $4 == "extra" {
        if ($2 == a) { ra[$3] = 1; na[$3] += ($5 == "rejected") }
        if ($2 == b) { rb[$3] = 1; nb[$3] += ($5 == "rejected") }
        next
      }
      { if ($2 == a) va[$3 " " $4] = $5; if ($2 == b) vb[$3 " " $4] = $5 }
      function noise(n) { return n == 0 ? "quiet" : n " rejected" }
      END {
        for (k in vb) if ((k in va) && va[k] != vb[k]) printf "%s: %s -> %s\n", k, va[k], vb[k]
        for (k in vb) if (!(k in va)) printf "%s: (not in %s) -> %s\n", k, a, vb[k]
        for (k in rb) if (k in healthy) {
          if (!(k in ra)) printf "%s (healthy): (not in %s) -> %s\n", k, a, noise(nb[k])
          else if (na[k] != nb[k]) printf "%s (healthy): %s -> %s\n", k, noise(na[k]), noise(nb[k])
        }
      }' "$meta" "$f" | sort
    exit 0 ;;
  run)
    [ $# -eq 2 ] || { echo "$usage"; exit 2; }
    only="$2"
    R="$only" awk -F'\t' 'NR > 1 && $2 == ENVIRON["R"] { ok = 1 } END { exit !ok }' "$f" || { echo "no run $only recorded in $f"; exit 2; } ;;
  all) [ $# -eq 0 ] || { echo "$usage"; exit 2; } ;;
  *) echo "$usage"; exit 2 ;;
esac

color=0
if [ -n "${NO_COLOR:-}" ]; then :
elif [ -n "${FORCE_COLOR:-}" ] && [ "$FORCE_COLOR" != 0 ]; then color=1
elif [ -t 1 ] && [ "${TERM:-}" != dumb ]; then color=1; fi

ONLY="$only" COLOR="$color" awk -F'\t' '
  FNR == NR {
    if ($1 == "F") { cls[$2, $3] = $4; loc[$2, $3] = $5; text[$2, $3] = $6 }
    if ($1 == "H") { healthy[$2] = 1; src[$2] = $3 }
    next
  }
  FNR == 1 { next }
  ENVIRON["ONLY"] != "" && $2 != ENVIRON["ONLY"] { next }
  { row[++rows] = $0; last = $2; if ($4 == "quiet") healthy[$3] = 1 }
  function paint(word, s) {   # s is the word already padded, so the colour codes do not upset the columns
    if (ENVIRON["COLOR"] != 1) return s
    return sprintf("%c[%sm%s%c[0m", 27, (word == "Missed" ? "31" : word == "Partial" || word == "Noise" ? "33" : "32"), s, 27)
  }
  function line(word, what, rest) { return "    " paint(word, sprintf("%-8s", word)) " " what (rest != "" ? "  " rest : "") "\n" }
  END {
    for (i = 1; i <= rows; i++) {
      split(row[i], a, "\t"); run = a[2]; c = a[3]; id = a[4]; v = a[5]; note = a[6]
      if (!(run in seen)) { seen[run] = 1; runs[++nr] = run }
      if (c in healthy) {
        if (!((run, c) in hseen)) { hseen[run, c] = 1; H[run]++ }
        if (id == "quiet") hl[run] = hl[run] line("Quiet", c, src[c])
        else if (id == "extra") {
          if (v == "real") { HR[run]++; hl[run] = hl[run] line("Real", c, note) }
          else { HJ[run]++; if (!((run, c) in hn)) { hn[run, c] = 1; HN[run]++ }; hl[run] = hl[run] line("Noise", c, note) }
        }
        if (id == "quiet" || id == "extra") continue
      }
      if (!((run, c) in cseen)) { cseen[run, c] = 1; nc[run]++; cl[run, nc[run]] = c }
      if (id == "extra") {
        if (v == "real") { xr[run, c]++; XR[run]++; bl[run] = bl[run] line("Real", c " extra", note) }
        else { xj[run, c]++; XJ[run]++; bl[run] = bl[run] line("Noise", c " extra", note) }
        continue
      }
      n[run, c]++; cv[run, c, v]++; N[run]++; F[run] += (v == "found"); P[run] += (v == "partial")
      k = ((c, id) in cls && cls[c, id] != "") ? cls[c, id] : "(no class)"
      if (!((run, k) in kseen)) { kseen[run, k] = 1; nk[run]++; kl[run, nk[run]] = k }
      kn[run, k]++; kf[run, k] += (v == "found"); kp[run, k] += (v == "partial")
      bl[run] = bl[run] line(v == "found" ? "Found" : v == "partial" ? "Partial" : "Missed", c " " id, loc[c, id] (text[c, id] != "" ? "  " text[c, id] : ""))
    }
    for (i = 1; i <= nr; i++) {
      r = runs[i]
      rep = F[r] + P[r] + XR[r] + XJ[r]
      printf "run %s: %d findings, found %d, partial %d, missed %d, extras real %d rejected %d\n", r, N[r], F[r], P[r], N[r] - F[r] - P[r], XR[r], XJ[r]
      if (r == last) {   # the latest run, or the one asked for
        if (bl[r] != "") printf "  changes with known bugs:\n%s", bl[r]
        if (hl[r] != "") printf "  healthy changes:\n%s", hl[r]
      }
      if (N[r] > 0) {
        printf "  recall %.0f%% (strict %.0f%%): %d of %d findings caught", 100 * (F[r] + P[r] / 2) / N[r], 100 * F[r] / N[r], F[r], N[r]
        if (P[r] > 0) printf ", %d in part", P[r]
        if (N[r] < 20) printf " (a small set: one finding is %.0f points)", 100 / N[r]
        print ""
      }
      if (rep > 0) printf "  noise %.0f%%: %d of %d comments rejected\n", 100 * XJ[r] / rep, XJ[r], rep
      if (H[r] > 0) {
        printf "  healthy changes: %.1f rejected comments per change, %d of %d without any", HJ[r] / H[r], H[r] - HN[r], H[r]
        if (HR[r] > 0) printf ", %d correct comment(s) there", HR[r]
        print ""
      }
      if (r != last) for (j = 1; j <= nc[r]; j++) { c = cl[r, j]
        printf "    %s: found %d/%d, partial %d, extras real %d rejected %d\n", c, cv[r, c, "found"], n[r, c], cv[r, c, "partial"], xr[r, c], xj[r, c] }
      if (nk[r] > 0) print "  by class (across the cases):"
      for (j = 1; j <= nk[r]; j++) { k = kl[r, j]
        printf "    %s: recall %.0f%%, found %d/%d, partial %d\n", k, 100 * (kf[r, k] + kp[r, k] / 2) / kn[r, k], kf[r, k], kn[r, k], kp[r, k] }
    }
  }' "$meta" "$f"

# What the runs cost, if costs were recorded (eval-record.sh cost): tokens per case, and recall per 100k tokens.
if [ -f "$dir/costs.tsv" ]; then
  ONLY="$only" awk -F'\t' '
    FNR == NR { if (FNR > 1 && $4 != "extra" && $4 != "quiet") { n[$2]++; fo[$2] += ($5 == "found"); pa[$2] += ($5 == "partial") } next }
    FNR == 1 { next }
    ENVIRON["ONLY"] != "" && $2 != ENVIRON["ONLY"] { next }
    { t[$2] += $4; k[$2]++; if (!($2 in m)) { m[$2] = $5; order[++no] = $2 } }
    END {
      if (no > 0) print ""
      for (i = 1; i <= no; i++) { r = order[i]
        printf "cost %s: %d tokens over %d case(s), %d per case%s", r, t[r], k[r], t[r] / k[r], (m[r] != "" ? " (" m[r] ")" : "")
        if (n[r] > 0 && t[r] > 0) printf ", recall %.0f%% = %.1f points per 100k tokens", 100 * (fo[r] + pa[r] / 2) / n[r], 100 * (fo[r] + pa[r] / 2) / n[r] / (t[r] / 100000)
        print "" }
    }' "$f" "$dir/costs.tsv"
fi
