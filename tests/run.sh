#!/usr/bin/env bash
# Tests for the scripts and the command: bash tests/run.sh
# Each test makes a scratch repository (and a scratch HOME), so nothing outside the temp directory is touched.
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
pp="$here/skills/pre-pr-review/scripts"
ev="$here/skills/review-eval/scripts"
rl="$here/bin/review-loop"
fails=0; passes=0

pass() { passes=$((passes + 1)); }
fail() { fails=$((fails + 1)); echo "FAIL: $1"; }
# expect <name> <expected-exit> <command...>: the command's exit status, output kept in $out
expect() {
  local name="$1" want="$2"; shift 2
  out="$("$@" 2>&1)"; local got=$?
  if [ "$got" -eq "$want" ]; then pass; else fail "$name: exit $got, wanted $want. Output: $(printf '%s' "$out" | tail -3)"; fi
}
contains() { # contains <name> <text>   (in $out)
  case "$out" in *"$2"*) pass ;; *) fail "$1: output lacks '$2'. Output: $(printf '%s' "$out" | tail -3)" ;; esac
}

newrepo() {
  tmp="$(mktemp -d)"; cd "$tmp" || exit 1
  git init -q -b main; git config user.email t@example.com; git config user.name t
  git config core.autocrlf false
  echo base > a.txt; git add .; git commit -qm base
}

# --- review-gate.sh
newrepo; export REVIEWS_DIR="$tmp/reviews"; mkdir -p "$REVIEWS_DIR"
echo change >> a.txt; git commit -qam change
expect "gate: a bad base ref fails (was: passed)" 2 bash "$pp/review-gate.sh" nope HEAD
contains "gate: says which ref" "'nope'"
expect "gate: a bad tip ref fails" 2 bash "$pp/review-gate.sh" HEAD~1 nope
expect "gate: no report fails" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
printf 'Reviewed-range: %s..%s\nOpen: 0\n' "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" > "$REVIEWS_DIR/r.md"
expect "gate: a covering report passes" 0 bash "$pp/review-gate.sh" HEAD~1 HEAD
printf 'Reviewed-range: %s..%s\nOpen: 2\n' "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" > "$REVIEWS_DIR/r.md"
expect "gate: open findings fail" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
printf 'Reviewed-range: %s..%s\nOpen: 0\n' "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" > "$REVIEWS_DIR/r.md"
REVIEW_REQUIRE_PATHS='^a\.txt$' REVIEW_REQUIRE_LINE=Casing expect "gate: a required line is missing" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
echo "Casing: checked" >> "$REVIEWS_DIR/r.md"
REVIEW_REQUIRE_PATHS='^a\.txt$' REVIEW_REQUIRE_LINE=Casing expect "gate: the required line is there" 0 bash "$pp/review-gate.sh" HEAD~1 HEAD
# several required lines from a REVIEW.gate file
printf 'Reviewed-range: %s..%s\nOpen: 0\nCasing: checked\n' "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" > "$REVIEWS_DIR/r.md"
printf '# comment\nCasing ## ^a\\.txt$\nSpec ## ^a\\.txt$\n' > "$tmp/REVIEW.gate"
REVIEW_GATE_FILE="$tmp/REVIEW.gate" expect "gate: a second required line (Spec) is missing" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
contains "gate: names the missing line" "'Spec: checked'"
if printf '%s' "$out" | grep -q "'Casing: checked'"; then fail "gate: the Casing line is there and must not be reported"; else pass; fi
echo "Spec: n/a, nothing in this change implements a spec" >> "$REVIEWS_DIR/r.md"
REVIEW_GATE_FILE="$tmp/REVIEW.gate" expect "gate: both required lines present" 0 bash "$pp/review-gate.sh" HEAD~1 HEAD
printf 'Casing without a separator\n' > "$tmp/bad.gate"
REVIEW_GATE_FILE="$tmp/bad.gate" expect "gate: a malformed gate file is refused" 2 bash "$pp/review-gate.sh" HEAD~1 HEAD
printf 'Spec ## ^other/\n' > "$tmp/other.gate"
REVIEW_GATE_FILE="$tmp/other.gate" expect "gate: a required line only applies to its paths" 0 bash "$pp/review-gate.sh" HEAD~1 HEAD
REVIEW_WAIVE="because" expect "gate: a waiver passes" 0 bash "$pp/review-gate.sh" nope HEAD
# a commit that only changes reports needs no report of its own (else a report for it needs a commit, for ever)
newrepo; unset REVIEWS_DIR; mkdir -p reviews
echo change >> a.txt; git commit -qam change
printf 'Reviewed-range: %s..%s\nOpen: 0\n' "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" > reviews/r.md
git add reviews; git commit -qm "report"
expect "gate: a report-only commit is left out" 0 bash "$pp/review-gate.sh" HEAD~2 HEAD
contains "gate: says it left one out" "1 commit(s) that only change reports in reviews left out"
echo more >> reviews/r.md; echo more >> a.txt; git commit -qam "report and code"
expect "gate: a commit with code besides a report still needs one" 1 bash "$pp/review-gate.sh" HEAD~3 HEAD
git commit -q --allow-empty -m empty
expect "gate: an empty commit is not taken for a report-only one" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
mkdir -p reviewsX; echo x > reviewsX/n.md; git add reviewsX; git commit -qm "a folder that only starts like it"
expect "gate: a folder whose name starts like reviews is not the reports folder" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
echo x > reviews/run.sh; git add reviews; git commit -qm "a script among the reports"
expect "gate: a script in the reports folder still needs a review" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
echo x > reviews/score.tsv; echo '{}' > reviews/threads-ledger.json; echo x > "reviews/rév.md"; git add reviews; git commit -qm "scores, ledger, a report with an accent"
expect "gate: the score log, the ledger and a non-ASCII report name are left out" 0 bash "$pp/review-gate.sh" HEAD~1 HEAD
# only a reports folder inside the repository, below its top, leaves commits out
echo y > reviews/s.md; git add reviews; git commit -qm "another report"
REVIEWS_DIR="$PWD" expect "gate: a reports folder at the top of the repository leaves nothing out" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
mkdir -p "$tmp/outside"
REVIEWS_DIR="$tmp/outside" expect "gate: a reports folder outside the repository leaves nothing out" 1 bash "$pp/review-gate.sh" HEAD~1 HEAD
unset REVIEWS_DIR

# --- diff-sweeps.sh
newrepo
printf 'int f(json j) { return 1; }\n' > a.cpp; git add .; git commit -qm one
printf 'std::string g(json j) { return j.value("x", std::string()); }\n' >> a.cpp; git commit -qam two
expect "sweeps: a bad ref fails (was: 0 questions)" 2 bash "$pp/diff-sweeps.sh" nope HEAD
expect "sweeps: finds a typed accessor on an added line" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
contains "sweeps: the hit is named" "a.cpp:2"
printf '<<<<<<< x\nfoo\n>>>>>>> y\n' > "with space.txt"; git add .; git commit -qm marker
expect "sweeps: a conflict marker in a file with a space in its name (was: missed)" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
contains "sweeps: the marker is found" "with space.txt"
# a normal sweep is capped, a high-priority one (name starting with !) is not and is listed first
for k in aa bb cc dd ee; do printf 'x = j["%s"].get<int>();\n' "$k" >> a.cpp; done
for k in aa bb cc dd ee; do printf 'y = j.value("%s", 0);\n' "$k" >> a.cpp; done
git commit -qam many
DIFF_SWEEPS_MAX=2 expect "sweeps: a normal sweep is capped" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
contains "sweeps: the rest of a capped sweep is counted" "... 5 hits"
if [ "$(printf '%s' "$out" | awk '/^\[json-default-accessor\]|^\[!json-default-accessor\]/{f=1;next} /^\[/{f=0} f && /a\.cpp:/' | wc -l | tr -d ' ')" = "5" ]; then pass; else fail "sweeps: a high-priority sweep shows all five hits even with DIFF_SWEEPS_MAX=2"; fi
contains "sweeps: a high-priority sweep is marked" "[!json-default-accessor]"
first="$(printf '%s' "$out" | grep -n '^\[' | head -1)"
case "$first" in *'[!'*) pass ;; *) fail "sweeps: high-priority sweeps come first (first header: $first)" ;; esac
DIFF_SWEEPS_MAX=0 expect "sweeps: 0 means no cap" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
if printf '%s' "$out" | grep -q "\.\.\. 5 hits"; then fail "sweeps: with no cap nothing is elided"; else pass; fi
git reset -q --hard HEAD~1
printf 'x = j.value("k", 0);\n' >> a.cpp; git commit -qam "github format"
DIFF_SWEEPS_FORMAT=github expect "sweeps: the github format prints a warning per hit on its file and line" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
contains "sweeps: a workflow command with file, line and title" "::warning file=a.cpp,line="
case "$out" in *"[!json-default-accessor]"*) fail "sweeps: the github format must not print the text report" ;; *) pass ;; esac
git reset -q --hard HEAD~1
DIFF_SWEEPS_STRICT=1 expect "sweeps: strict mode fails on a hit" 1 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
printf '%s\n' \
  'void h(json p) {' \
  '    std::string f = p.contains("focus") && p["focus"].is_string() ? p["focus"].get<std::string>() : std::string();' \
  '    WriteJsonFile(path, doc);' \
  '    for (const auto& x : p["items"]) use(x);' \
  '    bool ok = WriteJsonFile(path, doc);' \
  '}' >> a.cpp
git commit -qam "patterns for the cpp sweeps"
expect "sweeps: the new patterns run" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD
contains "sweeps: a wrong type becoming the default is named" "wrong-type-becomes-default] "
contains "sweeps: a dropped write result is named" "ignored-write-result] "
contains "sweeps: a loop over a client member is named" "[loop-over-client-member]"
if printf '%s' "$out" | awk '/ignored-write-result\]/{f=1;next} /^\[/{f=0} f' | grep -q "WriteJsonFile"; then pass; else fail "sweeps: the dropped write is listed under ignored-write-result"; fi
if printf '%s' "$out" | awk '/ignored-write-result\]/{f=1;next} /^\[/{f=0} f' | grep -q "bool ok = WriteJsonFile"; then fail "sweeps: a write whose result is kept is not a hit"; else pass; fi
git reset -q --hard HEAD~1
printf 'one ## *.txt ## foo ## why\nbad line\n' > own.sweeps
expect "sweeps: an own sweep file, a malformed line is reported" 0 bash "$pp/diff-sweeps.sh" HEAD~1 HEAD own.sweeps
contains "sweeps: malformed line named" "not 'name ## globs ## regex ## why'"

# --- review-score.sh
newrepo; export REVIEWS_DIR="$tmp/reviews"
expect "score: add" 0 bash "$pp/review-score.sh" add 1 pr1 6 2 1
expect "score: a non-number is refused" 2 bash "$pp/review-score.sh" add 1 pr1 x 2 1
expect "score: show" 0 bash "$pp/review-score.sh" show
contains "score: recall 75%" "recall 75%"
unset REVIEWS_DIR

# --- eval scripts (Node)
if command -v node >/dev/null 2>&1; then
newrepo; export EVALS_DIR="$tmp/evals"
echo two >> a.txt; git commit -qam two
expect "eval: new case" 0 node "$ev/eval-case.mjs" new c1 HEAD~1 HEAD "test"
expect "eval: the same id twice is refused" 2 node "$ev/eval-case.mjs" new c1 HEAD~1 HEAD
expect "eval: the tip must descend from the base" 2 node "$ev/eval-case.mjs" new c2 HEAD HEAD~1
printf 'F1 | a.txt:1 | state | one\nF2 | a.txt:2 | claim | two\n' >> "$EVALS_DIR/c1/case.md"
expect "eval: list" 0 node "$ev/eval-case.mjs" list
contains "eval: the example line is not counted, the two findings are" "2 findings"
expect "eval: record a finding" 0 node "$ev/eval-record.mjs" finding v1 c1 F1 found
expect "eval: a finding that is not in the case is refused" 2 node "$ev/eval-record.mjs" finding v1 c1 F9 found
expect "eval: record the other as missed" 0 node "$ev/eval-record.mjs" finding v1 c1 F2 missed
expect "eval: record an extra" 0 node "$ev/eval-record.mjs" extra v1 c1 rejected
expect "eval: report" 0 node "$ev/eval-report.mjs"
contains "eval: recall 50%" "recall 50%"
contains "eval: noise 50% (1 rejected of 2 reported)" "noise 50%"
contains "eval: recall per class, the found one" "state: recall 100%, found 1/1"
contains "eval: recall per class, the missed one" "claim: recall 0%, found 0/1"
if node "$ev/eval-report.mjs" 2>&1 | grep -q '^cost '; then fail "eval: no cost line before a cost is recorded"; else pass; fi
expect "eval: a cost must be a whole number" 2 node "$ev/eval-record.mjs" cost v1 c1 lots
expect "eval: record a cost" 0 node "$ev/eval-record.mjs" cost v1 c1 200000 sonnet
expect "eval: report with a cost" 0 node "$ev/eval-report.mjs"
contains "eval: tokens per case and the model" "200000 tokens over 1 case(s), 200000 per case (sonnet)"
contains "eval: recall per 100k tokens (50% over 200000)" "25.0 points per 100k tokens"
contains "eval: the latest run lists a caught finding with its text" "Found    c1 F1"
contains "eval: the latest run lists a missed finding" "Missed   c1 F2"
contains "eval: the counts behind the percentage" "1 of 2 findings caught (a small set: one finding is 50 points)"
# eval find: from a fix back to the change that brought the bug in
  back="$tmp"; backev="$EVALS_DIR"; newrepo; export EVALS_DIR="$tmp/evals"
  find_() { node "$ev/eval-find.mjs" "$@"; }
  mkdir src; printf 'int one() {\n  return 1;\n}\n' > src/a.c; git add .; git commit -qm "Add one"
  expect "find: a history with no fixes" 0 find_
  contains "find: says there are none" "0  fixes and reverts looked at"
  git checkout -qb feature; printf 'int two() {\n  return 3;\n}\n' > src/b.c; git add .; git commit -qm "Add two"
  printf 'int half() {\n  return 9;\n}\n' > src/c.c; git add .; git commit -qm "Add half"
  sed -i 's/return 9/return 5/' src/c.c; git commit -qam "Fix half before it lands"
  ftip="$(git rev-parse HEAD)"; git checkout -q main
  printf 'int four() {\n  return 4;\n}\n' > src/d.c; git add .; git commit -qm "Add four"; fbase="$(git rev-parse HEAD~1)"; four="$(git rev-parse HEAD)"
  git merge -q --no-ff -m "Merge pull request #7 from x/feature" -m "Two and half" feature
  sed -i 's/return 3/return 2/' src/b.c; git commit -qam "Fix two returning three"
  printf 'int bad() {\n  return 0;\n}\n' > src/e.c; git add .; git commit -qm "Add bad (#8)"; bad="$(git rev-parse HEAD)"
  git revert --no-edit HEAD >/dev/null
  git mv src/d.c src/f.c; git commit -qm "Move four"; moved="$(git rev-parse HEAD)"
  echo x >> a.txt; git commit -qam "Fix a typo in the text"
  expect "find: fixes and reverts" 0 find_
  contains "find: three looked at, the typo is not a bug" "3  fixes and reverts looked at"
  contains "find: the counts add up" "0  not traced"
  contains "find: a bug fixed inside its own merge is left out" "1  fixed inside the change"
  contains "find: the cause is the whole merged change, with its title" "#7  Two and half"
  contains "find: the range is the side branch, from where it forked" "eval case new pr-7 $(echo "$fbase" | cut -c1-10) $(echo "$ftip" | cut -c1-10)"
  contains "find: a revert names its cause" "eval case new pr-8 $(git rev-parse "$bad^" | cut -c1-10) $(echo "$bad" | cut -c1-10)"
  expect "find: --json" 0 find_ --json
  if printf '%s' "$out" | node -e 'const j=JSON.parse(require("fs").readFileSync(0,"utf8")); process.exit(j.fixes===3&&j.candidates.length===2&&j.fixed_before_landing===1?0:1)'; then pass; else fail "find: --json has the same counts"; fi
  expect "find: the suggested case can be made" 0 node "$ev/eval-case.mjs" new pr-7 "$fbase" "$ftip"
  expect "find: again" 0 find_
  contains "find: says what is in the set already" "already case pr-7"
  expect "find: healthy changes like a case" 0 find_ --healthy-for pr-7
  contains "find: suggests the change nobody had to fix" "eval case new --healthy sha-$(echo "$four" | cut -c1-9)"
  if printf '%s' "$out" | grep -q "new --healthy pr-8"; then fail "find: a reverted change is not healthy"; else pass; fi
  if printf '%s' "$out" | grep -q "new --healthy sha-$(echo "$moved" | cut -c1-9)"; then fail "find: a file that only moved has no changed lines"; else pass; fi
  expect "find: healthy changes like a commit, before the case is saved" 0 find_ --healthy-for "$ftip"
  expect "find: an unknown case" 2 find_ --healthy-for nope
  expect "find: an unknown ref" 2 find_ --branch nope
  expect "find: a bad limit" 2 find_ --limit many
  expect "find: through review-loop" 0 bash "$rl" eval find --limit 1
  contains "find: --limit, and says there are more" "1  fixes and reverts looked at (there are more: --limit)"
  if [ -z "$(git status --porcelain | grep -v evals)" ]; then pass; else fail "find: changes nothing"; fi
  rm -rf "$tmp"; tmp="$back"; export EVALS_DIR="$backev"; cd "$tmp" || exit 1
# healthy cases: noise on a change with no known bug, and a quiet run is a result of its own
expect "eval: new healthy case" 0 node "$ev/eval-case.mjs" new --healthy h1 HEAD~1 HEAD "PR 7, rename a page"
expect "eval: second healthy case" 0 node "$ev/eval-case.mjs" new --healthy h2 HEAD~1 HEAD "PR 8"
expect "eval: list with healthy cases" 0 node "$ev/eval-case.mjs" list
contains "eval: list says healthy" "healthy"
expect "eval: quiet is refused on a case with findings" 2 node "$ev/eval-record.mjs" quiet v2 c1
expect "eval: a finding is refused on a healthy case" 2 node "$ev/eval-record.mjs" finding v2 h1 F1 missed
expect "eval: record v2 F1" 0 node "$ev/eval-record.mjs" finding v2 c1 F1 found
expect "eval: record v2 F2" 0 node "$ev/eval-record.mjs" finding v2 c1 F2 partial
expect "eval: record quiet" 0 node "$ev/eval-record.mjs" quiet v2 h1
expect "eval: quiet twice is refused" 2 node "$ev/eval-record.mjs" quiet v2 h1
expect "eval: an extra after quiet is refused" 2 node "$ev/eval-record.mjs" extra v2 h1 rejected
for note in "wrong lock claim" "style" "style again"; do expect "eval: noise on a healthy case" 0 node "$ev/eval-record.mjs" extra v2 h2 rejected "$note"; done
expect "eval: quiet after an extra is refused" 2 node "$ev/eval-record.mjs" quiet v2 h2
expect "eval: cost of v2" 0 node "$ev/eval-record.mjs" cost v2 c1 100000
expect "eval: report one run" 0 node "$ev/eval-report.mjs" run v2
contains "eval: a quiet case is listed with its source" "Quiet    h1  PR 7, rename a page"
contains "eval: noise is listed with its note" "Noise    h2  wrong lock claim"
contains "eval: comments per healthy change" "1.5 rejected comments per change, 1 of 2 without any"
contains "eval: healthy comments stay out of the noise percentage" "noise 0%: 0 of 2 comments rejected"
contains "eval: recall counts a partial as half" "recall 75% (strict 50%): 1 of 2 findings caught, 1 in part"
contains "eval: quiet rows are not findings in the cost line" "recall 75% = 75.0 points per 100k tokens"
esc="$(printf '\033')"
if node "$ev/eval-report.mjs" run v2 | grep -q "$esc"; then fail "eval: no colours in a pipe"; else pass; fi
if env -u NO_COLOR FORCE_COLOR=1 node "$ev/eval-report.mjs" run v2 | grep -qF "${esc}[32mFound   ${esc}[0m c1 F1"; then pass; else fail "eval: FORCE_COLOR colours the verdict and keeps the columns"; fi
if NO_COLOR=1 FORCE_COLOR=1 node "$ev/eval-report.mjs" run v2 | grep -q "$esc"; then fail "eval: NO_COLOR wins"; else pass; fi
if node "$ev/eval-report.mjs" run v2 | grep -q 'v1'; then fail "eval: report run v2 leaves v1 out"; else pass; fi
expect "eval: an unknown run is refused" 2 node "$ev/eval-report.mjs" run nope
expect "eval: record v3 quiet on h2" 0 node "$ev/eval-record.mjs" quiet v3 h2
expect "eval: report with a run of healthy cases only" 0 node "$ev/eval-report.mjs" run v3
contains "eval: a run with no findings has no recall, only the healthy line" "0.0 rejected comments per change, 1 of 1 without any"
expect "eval: diff v1 v2" 0 node "$ev/eval-report.mjs" diff v1 v2
contains "eval: diff shows the changed finding" "c1 F2: missed -> partial"
expect "eval: diff v2 v3" 0 node "$ev/eval-report.mjs" diff v2 v3
contains "eval: diff shows a healthy case that went quiet" "h2 (healthy): 3 rejected -> quiet"
printf '# R\n- keep this\n- drop this case:c1\n' > "$tmp/REVIEW.md"
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: blind checkout" 0 node "$ev/eval-blind.mjs" c1 "$tmp/blind"
if [ -f "$tmp/blind/REVIEW.md" ] && grep -q "keep this" "$tmp/blind/REVIEW.md" && ! grep -q "drop this" "$tmp/blind/REVIEW.md" && [ ! -e "$tmp/blind/evals" ]; then pass; else fail "eval: the blind REVIEW.md keeps the other lines, drops the case's, and has no evals dir"; fi
# --reuse: the same worktree moved to the case's tip again, with what the last reviewer left removed
echo junk > "$tmp/blind/left-behind.txt"; echo dirty >> "$tmp/blind/a.txt"
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: an existing dest is refused without --reuse" 2 node "$ev/eval-blind.mjs" c1 "$tmp/blind"
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: --reuse a blind worktree" 0 node "$ev/eval-blind.mjs" --reuse c1 "$tmp/blind"
contains "eval: --reuse says so" "reused the worktree"
if [ ! -e "$tmp/blind/left-behind.txt" ] && ! grep -q dirty "$tmp/blind/a.txt" && grep -q "keep this" "$tmp/blind/REVIEW.md" && [ -f "$tmp/blind/.review-loop/.blind-worktree" ] && [ ! -e "$tmp/blind/evals" ]; then pass; else fail "eval: --reuse removes leftovers, resets tracked files, writes REVIEW.md again and keeps the marker"; fi
mkdir -p "$tmp/notblind"; echo keep > "$tmp/notblind/x"
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: --reuse refuses a directory it did not make" 2 node "$ev/eval-blind.mjs" --reuse c1 "$tmp/notblind"
if [ -f "$tmp/notblind/x" ]; then pass; else fail "eval: --reuse leaves a foreign directory alone"; fi
rm -rf "$tmp/notblind"
git worktree remove --force "$tmp/blind" 2>/dev/null
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: --reuse with no dest yet makes one" 0 node "$ev/eval-blind.mjs" --reuse c1 "$tmp/blind"
git worktree remove --force "$tmp/blind" 2>/dev/null
# archive mode, and a group tag in a case
printf 'Groups: g1\n' >> "$EVALS_DIR/c1/case.md"
printf '# R\n- keep this\n- drop one case:c1\n- drop two case:g1\n- keep three case:c10\n' > "$tmp/REVIEW.md"
REVIEW_FILE="$tmp/REVIEW.md" expect "eval: archive blind export" 0 node "$ev/eval-blind.mjs" --archive c1 "$tmp/arch"
if [ -f "$tmp/arch/range.diff" ] && [ -f "$tmp/arch/changed-files.txt" ] && [ -f "$tmp/arch/_skill/SKILL.md" ] && [ -f "$tmp/arch/_sweep-hits.txt" ] && [ ! -e "$tmp/arch/.git" ] && [ ! -e "$tmp/arch/evals" ]; then pass; else fail "eval: an archive has the patch, the file list, the skill text and the sweep hits, and no history"; fi
if grep -q "keep this" "$tmp/arch/REVIEW.md" && grep -q "keep three" "$tmp/arch/REVIEW.md" && ! grep -q "drop one" "$tmp/arch/REVIEW.md" && ! grep -q "drop two" "$tmp/arch/REVIEW.md"; then pass; else fail "eval: case tags and group tags are dropped, a longer id that merely starts with the case id (c10) is kept"; fi
unset EVALS_DIR
# everything the eval scripts print, return and write over a fixed set of steps (first recorded from their bash versions)
expect "eval: the same as recorded in tests/eval-golden.txt" 0 node "$here/tests/eval-golden.mjs"
# through the command: notes and sources are text, also when they look like a path (Git Bash would rewrite /api/x for node)
newrepo; echo two >> a.txt; git commit -qam two
expect "eval: case through review-loop" 0 bash "$rl" eval case new c1 HEAD~1 HEAD "/incidents/7"
echo 'F1 | a.txt:2 | state | two' >> evals/c1/case.md
expect "eval: record through review-loop" 0 bash "$rl" eval record finding v1 c1 F1 found "/api/x was named"
expect "eval: extra through review-loop" 0 bash "$rl" eval record extra v1 c1 rejected "/etc:/usr is fine"
if grep -qF 'Source: /incidents/7' evals/c1/case.md && grep -qF "$(printf 'found\t/api/x was named')" evals/runs.tsv; then pass; else fail "eval: a note that looks like a path stays as typed: $(cat evals/runs.tsv)"; fi
expect "eval: report through review-loop" 0 bash "$rl" eval report
contains "eval: the note is in the report" "Noise    c1 extra  /etc:/usr is fine"
expect "eval: blind through review-loop" 0 bash "$rl" eval blind c1 "$tmp/b1"
if [ -f "$tmp/b1/a.txt" ]; then pass; else fail "eval: the blind checkout is where it was asked for"; fi
nonode="$tmp/nonode"; mkdir "$nonode"   # a PATH with the usual tools and no node
for t in bash git cat dirname readlink pwd env sed tr ls wc; do p="$(command -v "$t")" && printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" > "$nonode/$t" && chmod +x "$nonode/$t"; done
out="$(PATH="$nonode" "$BASH" "$rl" eval report 2>&1)"; got=$?
if [ "$got" -eq 2 ]; then pass; else fail "eval: without node it stops with exit 2, got $got: $out"; fi
contains "eval: and says what is missing" "review-loop eval report: node is needed"
else echo "skip: eval scripts (no node)"; fi

# --- review threads: the fetcher (PowerShell, test mode) and threads.mjs (Node)
thr="$here/skills/retro/scripts"
if command -v node >/dev/null 2>&1; then
  newrepo
  A="$(git rev-parse HEAD)"; echo change >> a.txt; git commit -qam change; B="$(git rev-parse HEAD)"
  node_json() { # id resolved outdated path line author body commit
    printf '{"id":"%s","isResolved":%s,"isOutdated":%s,"path":"%s","line":%s,"originalLine":%s,"startLine":null,"originalStartLine":null,"comments":{"nodes":[{"databaseId":1,"body":"%s","author":{"login":"%s"},"createdAt":"2026-10-01T00:00:00Z","commit":{"oid":"%s"},"originalCommit":{"oid":"%s"},"replyTo":null}]}}' "$1" "$2" "$3" "$4" "$5" "$5" "$7" "$6" "$8" "$8"
  }
  {
    printf '{"pulls":[{"number":7,"title":"Seven","user":{"login":"alice"},"head":{"ref":"feat","sha":"%s"},"base":{"ref":"main","sha":"%s"}},' "$B" "$A"
    printf '{"number":8,"title":"Eight","user":{"login":"bob"},"head":{"ref":"other","sha":"%s"},"base":{"ref":"main","sha":"%s"}}],"threads":{' "$B" "$A"
    printf '"7":[%s,%s,%s],' "$(node_json T-open-1111 false false a.txt 1 copilot-pull-request-reviewer 'This throws on a wrong type. Check it first.' "$B")" \
      "$(node_json T-done-2222 true false a.txt 1 copilot-pull-request-reviewer 'Already resolved one.' "$B")" \
      "$(node_json T-human-3333 false true b.txt 40 riju 'Why is this guard missing on the other path?' "$B")"
    printf '"8":[%s]}}' "$(node_json T-bob-4444 false false c.txt 9 copilot-pull-request-reviewer 'Another one.' "$B")"
  } > "$tmp/response.json"
  expect "threads: the fetcher converts a response (test mode), one author" 0 node "$thr/fetch-threads.mjs" --repo o/r --author alice --response-file "$tmp/response.json" --out "$tmp/t1.jsonl"
  if [ "$(wc -l < "$tmp/t1.jsonl" | tr -d ' ')" = "2" ] && grep -q '"status":"outdated"' "$tmp/t1.jsonl" && grep -q "\"commit_reviewed\":\"$B\"" "$tmp/t1.jsonl"; then pass; else fail "threads: two threads for alice, resolved one left out, status and reviewed commit present"; fi
  expect "threads: --all-threads keeps resolved ones" 0 node "$thr/fetch-threads.mjs" --repo o/r --all-threads --response-file "$tmp/response.json" --out "$tmp/t2.jsonl"
  if [ "$(wc -l < "$tmp/t2.jsonl" | tr -d ' ')" = "4" ]; then pass; else fail "threads: all four threads with -AllThreads and no author filter"; fi
  expect "threads: --repo is required and validated" 2 node "$thr/fetch-threads.mjs" --repo nonsense --response-file "$tmp/response.json" --out "$tmp/x.jsonl"
  expect "threads: --repo missing" 2 node "$thr/fetch-threads.mjs" --out "$tmp/y.jsonl"
  expect "threads: the fetcher reports progress on stderr" 0 node "$thr/fetch-threads.mjs" --repo o/r --response-file "$tmp/response.json" --out "$tmp/p.jsonl"
  contains "threads: a progress line per pull request" "[1/2] #7 feat: 3 thread(s) on the pull request"
  contains "threads: and how many were kept" "kept 2"
  expect "threads: --quiet silences the progress" 0 node "$thr/fetch-threads.mjs" --repo o/r --response-file "$tmp/response.json" --out "$tmp/q.jsonl" --quiet
  case "$out" in *"[1/"*) fail "threads: --quiet still printed progress" ;; *) pass ;; esac
  out="$(timeout 60 node "$here/tests/fake-proxy-check.mjs" "$thr/fetch-threads.mjs" 2>&1)"
  contains "threads: the fetcher asks the proxy to CONNECT" "CONNECT api.github.com:443"
  contains "threads: and then talks TLS through the tunnel, not straight to GitHub (was: dialled GitHub directly)" "TLS HANDSHAKE THROUGH THE TUNNEL: yes"

  # top-level comments: review bodies and conversation comments become threads with no path; the author's own, bots and empty bodies don't
  sed 's/}}$//' "$tmp/response.json" > "$tmp/response-top.json"
  cat >> "$tmp/response-top.json" <<JSON
},"toplevel":{"7":{
  "reviews":[{"id":"PRR_1","body":"Please split this into two PRs.","state":"CHANGES_REQUESTED","author":{"login":"riju"},"submittedAt":"2026-10-02T00:00:00Z","commit":{"oid":"$A"}},
             {"id":"PRR_2","body":"","state":"APPROVED","author":{"login":"riju"},"submittedAt":"2026-10-03T00:00:00Z","commit":{"oid":"$B"}},
             {"id":"PRR_3","body":"Copilot reviewed 2 files.","state":"COMMENTED","author":{"login":"copilot-pull-request-reviewer"},"submittedAt":"2026-10-02T00:00:00Z","commit":{"oid":"$B"}}],
  "comments":[{"id":"IC_1","body":"Does this need a spec change first?","author":{"login":"dana"},"createdAt":"2026-10-05T00:00:00Z"},
              {"id":"IC_2","body":"Thanks, done.","author":{"login":"alice"},"createdAt":"2026-10-06T00:00:00Z"},
              {"id":"IC_3","body":"Preview built.","author":{"login":"pr-preview[bot]"},"createdAt":"2026-10-06T00:00:00Z"}],
  "commits":[{"commit":{"oid":"$A","committedDate":"2026-09-30T00:00:00Z"}},{"commit":{"oid":"$B","committedDate":"2026-10-04T00:00:00Z"}}]}}}
JSON
  expect "threads: top-level comments are exported" 0 node "$thr/fetch-threads.mjs" --repo o/r --author alice --response-file "$tmp/response-top.json" --out "$tmp/top.jsonl"
  contains "threads: and counted in the progress" "plus 2 top-level comment(s)"
  if [ "$(wc -l < "$tmp/top.jsonl" | tr -d ' ')" = 4 ]; then pass; else fail "threads: two line threads and two top-level comments. Got: $(cat "$tmp/top.jsonl")"; fi
  if grep -q '"thread_id":"PRR_1","kind":"review","status":"open","path":"".*"commit_reviewed":"'"$A"'".*"body":"\[CHANGES_REQUESTED\] Please split' "$tmp/top.jsonl"; then pass; else fail "threads: a review body, with its state and the commit it was made on"; fi
  if grep -q '"thread_id":"IC_1","kind":"conversation".*"commit_reviewed":"'"$B"'".*"author":"dana"' "$tmp/top.jsonl"; then pass; else fail "threads: a conversation comment, on the last commit before it"; fi
  if grep -q 'PRR_2\|PRR_3\|IC_2\|IC_3' "$tmp/top.jsonl"; then fail "threads: an empty review, a bot or the author's own comment was exported"; else pass; fi
  expect "threads: --no-top-level leaves them out" 0 node "$thr/fetch-threads.mjs" --repo o/r --author alice --response-file "$tmp/response-top.json" --out "$tmp/notop.jsonl" --no-top-level
  if [ "$(wc -l < "$tmp/notop.jsonl" | tr -d ' ')" = 2 ]; then pass; else fail "threads: --no-top-level exports only the line threads"; fi
  expect "threads: a top-level comment goes into the ledger" 0 node "$thr/threads.mjs" ingest "$tmp/top.jsonl" --ledger "$tmp/topledger.json"
  expect "threads: and is listed as about the whole change" 0 node "$thr/threads.mjs" list --ledger "$tmp/topledger.json"
  contains "threads: no file, no line" "(whole change)"

  # the Gerrit exporter: one change at patchset 2 with three threads (fixture shape from the Gerrit REST documentation)
  cat > "$tmp/gerrit.json" <<'JSON'
)]}'
{ "changes": [ { "project": "devtools/devtools-frontend", "_number": 4242, "subject": "Fix the panel", "branch": "main", "topic": "panel",
    "owner": { "username": "alice", "email": "alice@example.com" }, "current_revision": "bbbb",
    "revisions": { "aaaa": { "_number": 1 }, "bbbb": { "_number": 2, "commit": { "parents": [ { "commit": "0000" } ] } } } } ],
  "comments": { "4242": {
    "front_end/panel.ts": [
      { "id": "c1", "patch_set": 1, "line": 10, "message": "This leaks the listener.", "unresolved": true, "updated": "2026-11-01 10:00:00.000000000", "author": { "username": "bob" } },
      { "id": "c2", "patch_set": 1, "in_reply_to": "c1", "message": "Will fix.", "unresolved": true, "updated": "2026-11-01 11:00:00.000000000", "author": { "username": "alice" } },
      { "id": "c3", "patch_set": 2, "line": 20, "range": { "start_line": 18, "end_line": 20 }, "commit_id": "bbbb", "message": "Off by one.", "unresolved": true, "updated": "2026-11-02 09:00:00.000000000", "author": { "name": "Carol" } },
      { "id": "c4", "patch_set": 2, "in_reply_to": "c3", "message": "Done", "unresolved": false, "updated": "2026-11-02 10:00:00.000000000", "author": { "username": "alice" } } ],
    "/PATCHSET_LEVEL": [
      { "id": "c5", "patch_set": 2, "message": "Needs a test.", "unresolved": true, "updated": "2026-11-02 12:00:00.000000000", "author": { "username": "bob" } } ] } } }
JSON
  expect "gerrit: --gerrit is required" 2 node "$thr/fetch-gerrit.mjs" --query x --response-file "$tmp/gerrit.json" --out "$tmp/g0.jsonl"
  expect "gerrit: --query is required" 2 node "$thr/fetch-gerrit.mjs" --gerrit example.com --response-file "$tmp/gerrit.json" --out "$tmp/g0.jsonl"
  expect "gerrit: unresolved threads" 0 node "$thr/fetch-gerrit.mjs" --gerrit example.com --query x --response-file "$tmp/gerrit.json" --out "$tmp/g1.jsonl"
  if [ "$(wc -l < "$tmp/g1.jsonl" | tr -d ' ')" = 2 ]; then pass; else fail "gerrit: two unresolved threads (the resolved one is left out). Got: $(cat "$tmp/g1.jsonl")"; fi
  if grep -q '"thread_id":"gerrit:example.com:c1".*"status":"outdated".*"path":"front_end/panel.ts","line":10.*"commit_reviewed":"aaaa".*"author":"bob"' "$tmp/g1.jsonl"; then pass; else fail "gerrit: a thread on an older patchset is outdated, and reviewed on that patchset's commit"; fi
  if grep -q '"thread_id":"gerrit:example.com:c1".*"Will fix."' "$tmp/g1.jsonl"; then pass; else fail "gerrit: the reply is in the thread"; fi
  if grep -q '"thread_id":"gerrit:example.com:c5".*"status":"open","path":""' "$tmp/g1.jsonl"; then pass; else fail "gerrit: a patchset-level comment is open with no path"; fi
  if grep -q '"repo":"devtools/devtools-frontend","pr":4242,"pr_title":"Fix the panel","pr_author":"alice","branch":"panel","base_ref":"main","head_sha":"bbbb","base_sha":"0000"' "$tmp/g1.jsonl"; then pass; else fail "gerrit: the change fields"; fi
  expect "gerrit: --all-threads" 0 node "$thr/fetch-gerrit.mjs" --gerrit example.com --query x --all-threads --response-file "$tmp/gerrit.json" --out "$tmp/g2.jsonl"
  if grep -q '"thread_id":"gerrit:example.com:c3".*"status":"resolved".*"line":20,"start_line":18.*"author":"Carol"' "$tmp/g2.jsonl"; then pass; else fail "gerrit: a thread whose last comment is resolved is resolved, with its range"; fi
  expect "gerrit: the ledger takes the export" 0 node "$thr/threads.mjs" ingest "$tmp/g2.jsonl" --ledger "$tmp/gledger.json"
  contains "gerrit: three new threads in the ledger" "3 new"

  # change messages: what people write in the Reply box; Gerrit's own messages, the owner's, bots and bare votes are left out
  sed 's/"current_revision": "bbbb",/"current_revision": "bbbb", "messages": [\
      { "id": "m1", "tag": "autogenerated:gerrit:newPatchSet", "message": "Uploaded patch set 2.", "_revision_number": 2, "date": "2026-11-02 08:00:00.000000000", "author": { "username": "alice" } },\
      { "id": "m2", "message": "Patch Set 1: Code-Review-1\\n\\nThis belongs in the model, not the view.", "_revision_number": 1, "date": "2026-11-01 12:00:00.000000000", "author": { "username": "dave" } },\
      { "id": "m3", "message": "Patch Set 2:\\n\\n(2 comments)", "_revision_number": 2, "date": "2026-11-02 12:00:00.000000000", "author": { "username": "bob" } },\
      { "id": "m4", "message": "Patch Set 2:\\n\\nDone, PTAL.", "_revision_number": 2, "date": "2026-11-02 13:00:00.000000000", "author": { "username": "alice" } },\
      { "id": "m5", "message": "Patch Set 2: Commit-Queue+1\\n\\nDry run failed.", "_revision_number": 2, "date": "2026-11-02 14:00:00.000000000", "author": { "name": "Chromium LUCI CQ", "tags": [ "SERVICE_USER" ] } } ],/' "$tmp/gerrit.json" > "$tmp/gerrit-msg.json"
  expect "gerrit: change messages are exported" 0 node "$thr/fetch-gerrit.mjs" --gerrit example.com --query x --response-file "$tmp/gerrit-msg.json" --out "$tmp/gm.jsonl"
  if grep -q '"thread_id":"gerrit:example.com:msg:m2","kind":"conversation","status":"open","path":"".*"commit_reviewed":"aaaa","author":"dave".*"body":"\[Code-Review-1\] This belongs in the model' "$tmp/gm.jsonl"; then pass; else fail "gerrit: a Reply-box message with its vote, on its patchset's commit. Got: $(grep msg "$tmp/gm.jsonl")"; fi
  if [ "$(grep -c ':msg:' "$tmp/gm.jsonl")" = 1 ]; then pass; else fail "gerrit: only the one message (no autogenerated, bare-comment-count, owner or service-account messages)"; fi
  expect "gerrit: --no-top-level leaves them out" 0 node "$thr/fetch-gerrit.mjs" --gerrit example.com --query x --response-file "$tmp/gerrit-msg.json" --out "$tmp/gm2.jsonl" --no-top-level
  if grep -q ':msg:' "$tmp/gm2.jsonl"; then fail "gerrit: --no-top-level still exported a change message"; else pass; fi
  out="$(GERRIT_USER=x GERRIT_PASSWORD=x timeout 60 node "$here/tests/fake-proxy-check.mjs" "$thr/fetch-gerrit.mjs" --gerrit gerrit.example.com --query x 2>&1)"
  contains "gerrit: the exporter goes through the proxy too" "CONNECT gerrit.example.com:443"
  contains "gerrit: and talks TLS through the tunnel" "TLS HANDSHAKE THROUGH THE TUNNEL: yes"

  export THREADS_LEDGER="$tmp/ledger.json" REVIEWS_DIR="$tmp/reviews"; mkdir -p "$REVIEWS_DIR"
  # the older markdown export (Windows line endings) is read into the same records
  printf '| [#5](https://github.com/o/r/pull/5) | `feat` | `main` | `abc1234` ("base subject") | `def5678` | PASSED | +1 / -0 | Title five |\r\n\r\n### F1 - PR #5 - A title\r\n\r\n- **PR / branch:** feat (PR #5)\r\n- **Commit reviewed:** abc1234abc1234abc1234abc1234abc1234abc12\r\n- **File:** src/a.cpp\r\n- **Line(s):** 10-12\r\n- **Author:** copilot-pull-request-reviewer\r\n- **Status:** open\r\n- **Thread:** PRRT_abc123\r\n- **Comment (verbatim):**\r\n> First line of the comment.\r\n>\r\n> Second paragraph.\r\n- **Code at that location:**\r\n  ```cpp\r\n  int x;\r\n  ```\r\n' > "$tmp/export.md"
  expect "threads: import-md" 0 node "$thr/threads.mjs" import-md "$tmp/export.md" --out "$tmp/md.jsonl"
  if grep -q '"thread_id":"PRRT_abc123"' "$tmp/md.jsonl" && grep -q '"path":"src/a.cpp"' "$tmp/md.jsonl" && grep -q '"line":12' "$tmp/md.jsonl" && grep -q '"base_sha":"abc1234"' "$tmp/md.jsonl" && grep -q 'Second paragraph' "$tmp/md.jsonl" && grep -q '"repo":"o/r"' "$tmp/md.jsonl"; then pass; else fail "threads: import-md reads the thread id, path, last line, base from the table, the whole comment and the repo"; fi
  expect "threads: ingest" 0 node "$thr/threads.mjs" ingest "$tmp/t1.jsonl"
  contains "threads: two new threads" "2 new"
  expect "threads: status ingests and lists what is undecided, per pull request" 0 node "$thr/threads.mjs" status "$tmp/t1.jsonl"
  contains "threads: status groups by pull request" "#7:"
  contains "threads: status says what to do next" "triage"
  expect "threads: ingesting the same export again adds nothing" 0 node "$thr/threads.mjs" ingest "$tmp/t1.jsonl"
  contains "threads: nothing new the second time" "0 new"
  rm -f "$THREADS_LEDGER"
  expect "threads: sync fetches and ingests in one step" 0 bash "$rl" threads sync --repo o/r --author alice --response-file "$tmp/response.json" --quiet
  contains "threads: sync put the threads in the ledger" "new"
  grep 3333 "$tmp/t1.jsonl" > "$tmp/one.jsonl"
  expect "threads: --full marks threads missing from a complete export as gone" 0 node "$thr/threads.mjs" ingest "$tmp/one.jsonl" --full
  contains "threads: one thread is no longer exported" "1 no longer exported"
  expect "threads: it comes back when it is exported again" 0 node "$thr/threads.mjs" ingest "$tmp/t1.jsonl"
  printf '# Review of x\nReviewed-range: a..b\nOpen: 0\n\n## F1  a.txt:3  [state]  confirmed\n' > "$REVIEWS_DIR/r.md"
  expect "threads: worksheet" 0 node "$thr/threads.mjs" worksheet
  contains "threads: a human comment is marked" "(human)"
  contains "threads: a nearby report entry is a hint" "r.md F1"
  contains "threads: the other thread is a candidate miss" "1 have none"
  expect "threads: a verdict needs a known value" 2 node "$thr/threads.mjs" verdict 1111 maybe
  expect "threads: record a verdict by a piece of the id" 0 node "$thr/threads.mjs" verdict 1111 fixed --commit "$B" --note "done"
  expect "threads: an ambiguous or unknown id is refused" 2 node "$thr/threads.mjs" verdict nothing-like-it fixed
  printf '3333	rejected	-	not a bug here
# a comment line
1111	fixed	%s	done again
' "$B" > "$tmp/batch.tsv"
  expect "threads: a batch of verdicts is recorded" 0 node "$thr/threads.mjs" verdict --batch "$tmp/batch.tsv"
  contains "threads: the batch says how many" "2 decision(s) recorded"
  expect "threads: list by verdict shows the batch decision" 0 node "$thr/threads.mjs" list --verdict rejected
  contains "threads: one thread was rejected by the batch" "1 thread(s)"
  printf '1111	deferred
nothing-like-it	fixed
' > "$tmp/badbatch.tsv"
  expect "threads: a batch with an unknown id is refused" 2 node "$thr/threads.mjs" verdict --batch "$tmp/badbatch.tsv"
  expect "threads: and applied nothing" 0 node "$thr/threads.mjs" list --verdict deferred
  contains "threads: no thread was deferred by the refused batch" "0 thread(s)"
  printf '1111	maybe
' > "$tmp/badbatch2.tsv"
  expect "threads: a batch with an unknown verdict is refused" 2 node "$thr/threads.mjs" verdict --batch "$tmp/badbatch2.tsv"
  printf '3333\tnew\n' > "$tmp/reset.tsv"
  expect "threads: a batch can put a thread back to undecided (and leaves the other tests as they were)" 0 node "$thr/threads.mjs" verdict --batch "$tmp/reset.tsv"
  expect "threads: list by verdict" 0 node "$thr/threads.mjs" list --verdict fixed
  contains "threads: one fixed thread listed" "1 thread(s)"
  expect "threads: cases from verified threads" 0 node "$thr/threads.mjs" cases --evals "$tmp/ev" --repo-dir "$tmp" --prefix t-
  case_dir="$(ls -d "$tmp"/ev/t-7-* 2>/dev/null | head -1)"
  if [ -n "$case_dir" ] && grep -q "^Range: $A\.\.$B$" "$case_dir/case.md" && grep -q '^F1 | a.txt:1 | ? | This throws on a wrong type.' "$case_dir/case.md" && ! grep -q "Already resolved" "$case_dir/case.md" && ! grep -q "b.txt" "$case_dir/case.md"; then pass; else fail "threads: a case with the range base..reviewed commit and only the verified finding (not the resolved one, not the undecided one)"; fi
  expect "threads: an existing case is not overwritten" 0 node "$thr/threads.mjs" cases --evals "$tmp/ev" --repo-dir "$tmp" --prefix t-
  contains "threads: the existing case is skipped" "exists"

  # comments no export carries (an email, a chat, a meeting), added by the triage skill
  ml="$tmp/manual-ledger.json"
  printf '{"body":"Put this in the model, not the view.","author":"an OWNER","path":"a.txt","line":1,"commit":"%s","base":"%s","source":"email"}\n{"body":"Needs a design doc first.","author":"dana","source":"meeting","verdict":"deferred","note":"after the offsite"}\n' "$B" "$A" > "$tmp/add.jsonl"
  expect "threads: add takes comments from a file" 0 node "$thr/threads.mjs" add "$tmp/add.jsonl" --ledger "$ml"
  contains "threads: add says how many" "2 comment(s) added"
  if node -e 'const l=require(process.argv[1]);const v=Object.entries(l);const m=v.find(([k,e])=>e.source==="email");const d=v.find(([k,e])=>e.source==="meeting");process.exit(m&&m[0].startsWith("manual:")&&m[1].manual&&m[1].commit_reviewed===process.argv[2]&&m[1].base_sha===process.argv[3]&&m[1].verdict==="new"&&d&&d[1].verdict==="deferred"&&d[1].note==="after the offsite"&&d[1].commit_reviewed.length===40?0:1)' "$ml" "$B" "$A"; then pass; else fail "threads: add stores the place, the commits, the source and a confirmed verdict (commit defaults to HEAD)"; fi
  expect "threads: adding the same comments again changes nothing" 0 node "$thr/threads.mjs" add "$tmp/add.jsonl" --ledger "$ml"
  contains "threads: both already there" "0 comment(s) added, 2 already there"
  printf '{"body":"ok","author":"x"}\n{"body":"","author":"y"}\n' > "$tmp/add-bad.jsonl"
  expect "threads: a comment without text is refused" 2 node "$thr/threads.mjs" add "$tmp/add-bad.jsonl" --ledger "$ml"
  printf '{"body":"ok","author":"x"}\n{"body":"b","author":"y","commit":"no-such-commit"}\n' > "$tmp/add-bad2.jsonl"
  expect "threads: an unknown commit is refused" 2 node "$thr/threads.mjs" add "$tmp/add-bad2.jsonl" --ledger "$ml"
  expect "threads: and nothing of a refused file was added" 0 node "$thr/threads.mjs" list --ledger "$ml"
  contains "threads: still two" "2 thread(s)"
  expect "threads: a full export does not mark added comments gone" 0 node "$thr/threads.mjs" ingest "$tmp/t1.jsonl" --full --ledger "$ml"
  contains "threads: nothing gone" "0 no longer exported"
  expect "threads: the worksheet shows where an added comment came from" 0 node "$thr/threads.mjs" worksheet --ledger "$ml"
  contains "threads: its source instead of a pull request" "(email)"
  node "$thr/threads.mjs" verdict "$(node -e 'const l=require(process.argv[1]);console.log(Object.keys(l).find(k=>l[k].source==="email"))' "$ml")" fixed --commit "$B" --ledger "$ml" >/dev/null
  expect "threads: a fixed added comment becomes a case" 0 node "$thr/threads.mjs" cases --evals "$tmp/ev-manual" --repo-dir "$tmp" --ledger "$ml"
  if grep -q "added by hand" "$tmp"/ev-manual/thr-manual-*/case.md 2>/dev/null && grep -q '^F1 | a.txt:1 | ? | Put this in the model' "$tmp"/ev-manual/thr-manual-*/case.md; then pass; else fail "threads: a case from an added comment, named thr-manual-<commit>"; fi
  unset THREADS_LEDGER REVIEWS_DIR
else
  echo "skipping the threads tests: node is needed"
fi

# --- install.sh and the command
newrepo; home="$tmp/home"; mkdir -p "$home"
HOME="$home" expect "install: both targets, command" 0 bash "$here/install.sh" --for all
for d in .claude/skills .copilot/skills; do
  if [ -f "$home/$d/pre-pr-review/SKILL.md" ] && [ -f "$home/$d/review-eval/SKILL.md" ]; then pass; else fail "install: skills in $d"; fi
done
if [ -x "$home/.local/bin/review-loop" ]; then pass; else fail "install: the command is executable"; fi
expect "command: version" 0 env HOME="$home" bash "$home/.local/bin/review-loop" version
expect "command: init" 0 env HOME="$home" bash "$rl" init --vscode
for f in REVIEW.md REVIEW.sweeps REVIEW.gate .review-loop.env .vscode/tasks.json; do
  if [ -e "$tmp/$f" ]; then pass; else fail "init: created $f"; fi
done
echo mine > REVIEW.md
expect "command: init does not overwrite" 0 env HOME="$home" bash "$rl" init --vscode
if [ "$(cat REVIEW.md)" = "mine" ]; then pass; else fail "init: REVIEW.md was overwritten"; fi
if [ -e .vscode/review-loop.tasks.json ]; then pass; else fail "init: a second --vscode writes the tasks beside an existing tasks.json"; fi
expect "command: doctor" 0 env HOME="$home" bash "$rl" doctor
expect "command: help ends with the configuration, not code" 0 env HOME="$home" bash "$rl" help
case "$out" in *"set -u"*) fail "help: the output includes a line of code" ;; *) pass ;; esac
expect "command: an unknown command" 2 env HOME="$home" bash "$rl" nonsense
expect "command: sweeps, a bad ref" 2 env HOME="$home" bash "$rl" sweeps nope HEAD
expect "command: threads, an unknown subcommand" 2 env HOME="$home" bash "$rl" threads nonsense
expect "command: threads fetch needs --repo" 2 env HOME="$home" bash "$rl" threads fetch --out "$tmp/none.jsonl"
HOME="$home" expect "install: uninstall" 0 bash "$here/install.sh" --for all --uninstall
if [ ! -e "$home/.claude/skills/pre-pr-review" ] && [ ! -e "$home/.local/bin/review-loop" ]; then pass; else fail "uninstall: everything removed"; fi
# --- the installer puts the launcher folder on the PATH only when asked (scratch HOME; the Windows user PATH is never touched here)
home2="$tmp/home2"; mkdir -p "$home2"
HOME="$home2" REVIEW_LOOP_SKIP_WINDOWS_PATH=1 expect "install: --add-to-path edits the profile" 0 bash "$here/install.sh" --add-to-path
contains "install: it says where it added the line" "added to $home2/.bashrc"
HOME="$home2" REVIEW_LOOP_SKIP_WINDOWS_PATH=1 expect "install: a second run does not add it again" 0 bash "$here/install.sh" --add-to-path
if [ "$(grep -c '# review-loop' "$home2/.bashrc")" = "1" ]; then pass; else fail "install: the profile line is there exactly once"; fi
home3="$tmp/home3"; mkdir -p "$home3"
HOME="$home3" expect "install: --no-path never touches a profile" 0 bash "$here/install.sh" --no-path
if [ ! -e "$home3/.bashrc" ]; then pass; else fail "install: --no-path left a profile behind"; fi
HOME="$tmp/home4" expect "install: with no terminal and no flag it does not ask or edit" 0 bash "$here/install.sh"
if [ ! -e "$tmp/home4/.bashrc" ]; then pass; else fail "install: it edited a profile without being asked"; fi

# --- the plugin manifest and VERSION agree
if [ "$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$here/.claude-plugin/plugin.json")" = "$(tr -d '[:space:]' < "$here/VERSION")" ]; then pass; else fail "plugin.json version must equal VERSION"; fi

# --- every skill is well formed: the name matches the folder (VS Code requires it), a description, a file for every reference named
for d in "$here"/skills/*/; do
  n="$(basename "$d")"
  if [ "$(sed -n 's/^name:[[:space:]]*//p' "$d/SKILL.md" | head -1)" = "$n" ]; then pass; else fail "skill $n: the name in SKILL.md must equal the folder name"; fi
  if sed -n '1,/^---$/p;' "$d/SKILL.md" | grep -q '^description: .\{40,\}'; then pass; else fail "skill $n: needs a description of some length"; fi
  for ref in $(grep -o 'references/[A-Za-z0-9._-]*\.md' "$d/SKILL.md" | sort -u); do
    if [ -f "$d/$ref" ]; then pass; else fail "skill $n: SKILL.md names $ref, which does not exist"; fi
  done
done

# --- the multipass table assigns every lens and sweep to a reader
table="$here/skills/pre-pr-review/references/multipass.md"
lens_text="$(grep -E '^\| [1234]\.' "$table" | sed -E 's/;.*//; s/^\|[^|]*\|//')"
sweep_text="$(grep -E '^\| [123]\.' "$table" | sed -E 's/^[^;]*;//')"
for n in $(seq 1 19); do
  if printf '%s\n' "$lens_text" | grep -Eq "(^|[^0-9])$n([^0-9]|$)"; then pass; else fail "multipass: lens $n belongs to no reader"; fi
done
for n in $(seq 1 12); do
  if printf '%s\n' "$sweep_text" | grep -Eq "(^|[^0-9])$n([^0-9]|$)"; then pass; else fail "multipass: sweep $n belongs to no reader"; fi
done

# --- review-depth.sh
newrepo; unset REVIEW_GATE_FILE REVIEW_GUARD_PATHS DEPTH_SMALL_LINES
mkdir -p docs src/auth tests; echo x > docs/a.md; echo x > tests/a_test.cpp; echo x > src/main.cpp; echo x > src/auth/login.cpp; git add .; git commit -qm files
d() { bash "$pp/review-depth.sh" "$@"; }
echo more >> docs/a.md; echo more >> tests/a_test.cpp; git commit -qam docs-and-tests
expect "depth: documentation and tests only is single" 0 d HEAD~1 HEAD
contains "depth: says single" "depth: single"
contains "depth: suggests a cheaper model for it" "haiku or sonnet"
echo more >> src/main.cpp; git commit -qam small
expect "depth: a small code change" 0 d HEAD~1 HEAD
contains "depth: a small code change is single" "depth: single"
seq 1 100 >> src/main.cpp; git commit -qam big
expect "depth: a larger code change" 0 d HEAD~1 HEAD
contains "depth: a larger code change is multipass" "depth: multipass"
DEPTH_SMALL_LINES=500 expect "depth: the limit is configurable" 0 d HEAD~1 HEAD
contains "depth: under a raised limit it is single" "depth: single"
echo one >> src/auth/login.cpp; git commit -qam guarded
REVIEW_GUARD_PATHS='^src/auth/' expect "depth: a guard path" 0 d HEAD~1 HEAD
contains "depth: one line under a guard path is multipass" "depth: multipass"
contains "depth: names the guarded file" "src/auth/login.cpp"
printf 'Casing ## ^src/auth/\n' > "$tmp/REVIEW.gate"
REVIEW_GATE_FILE="$tmp/REVIEW.gate" expect "depth: a path pattern of REVIEW.gate is a guard" 0 d HEAD~1 HEAD
contains "depth: from REVIEW.gate" "depth: multipass"
expect "depth: a bad ref fails" 2 d nope HEAD

# --- per-directory rules (review-rules.sh) and the private .review-loop/ folder
newrepo; unset REVIEW_GATE_FILE REVIEW_GUARD_PATHS REVIEW_FILE REVIEW_TREE REVIEWS_DIR EVALS_DIR
home="$tmp/home"; mkdir -p "$home"
mkdir -p comp/a/b other; echo x > comp/a/b/x.c; echo x > other/y.c; echo x > comp/a/login.c; echo x > other/login.c
printf '# Root rules\n- root line\n' > REVIEW.md
printf '# comp/a rules\n- committed a line\n' > comp/a/REVIEW.md
git add .; git commit -qm files
r() { bash "$pp/review-rules.sh" "$@"; }
echo more >> comp/a/b/x.c; git commit -qam deep
mkdir -p "$tmp/tree/comp/a/b"; printf -- '- private b line\n' > "$tmp/tree/comp/a/b/REVIEW.md"
REVIEW_TREE="$tmp/tree" expect "rules: a change deep in comp/a/b" 0 r HEAD~1 HEAD
contains "rules: the root file" "root line"
contains "rules: the committed directory file" "committed a line"
contains "rules: the private tree file" "private b line"
case "$out" in *"root line"*"committed a line"*"private b line"*) pass ;; *) fail "rules: root first, then from the top down" ;; esac
echo more >> other/y.c; git commit -qam other
REVIEW_TREE="$tmp/tree" expect "rules: a change elsewhere" 0 r HEAD~1 HEAD
case "$out" in *"committed a line"*|*"private b line"*) fail "rules: comp/a's rules apply only under comp/a" ;; *) pass ;; esac
REVIEW_TREE="$tmp/tree" expect "rules: files" 0 r files HEAD~2 HEAD~1
if [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 3 ]; then pass; else fail "rules: three files apply to the deep change. Got: $out"; fi
expect "rules: a bad ref" 2 r nope HEAD
# a directory's REVIEW.gate matches paths below that directory
mkdir -p "$tmp/tree/comp/a"; printf 'Auth ## ^login\\.c$\n' > "$tmp/tree/comp/a/REVIEW.gate"
printf 'comp/a/login.c\nother/login.c\ncomp/a/b/login.c\n' > "$tmp/paths"
out="$(REVIEW_TREE="$tmp/tree" r guards < "$tmp/paths")"
if [ "$out" = "$(printf 'Auth\tcomp/a/login.c')" ]; then pass; else fail "rules: a directory's guard matches relative to it, and only under it. Got: $out"; fi
echo one >> comp/a/login.c; git commit -qam guarded
REVIEW_TREE="$tmp/tree" expect "depth: a guard from a directory's REVIEW.gate" 0 bash "$pp/review-depth.sh" HEAD~1 HEAD
contains "depth: per-directory guard makes it multipass" "depth: multipass"
echo one >> other/login.c; git commit -qam unguarded
REVIEW_TREE="$tmp/tree" expect "depth: the same file name elsewhere" 0 bash "$pp/review-depth.sh" HEAD~1 HEAD
contains "depth: not a guard outside the directory" "depth: single"
mkdir -p "$tmp/reviews"
printf 'Reviewed-range: %s..%s\nOpen: 0\n' "$(git rev-parse HEAD~3)" "$(git rev-parse HEAD)" > "$tmp/reviews/r.md"
REVIEW_TREE="$tmp/tree" REVIEWS_DIR="$tmp/reviews" expect "gate: a per-directory required line is missing" 1 bash "$pp/review-gate.sh" HEAD~3 HEAD
contains "gate: names the line" "'Auth: checked'"
contains "gate: names the directory" "under comp/a/"
echo "Auth: checked" >> "$tmp/reviews/r.md"
REVIEW_TREE="$tmp/tree" REVIEWS_DIR="$tmp/reviews" expect "gate: the per-directory line is there" 0 bash "$pp/review-gate.sh" HEAD~3 HEAD
printf 'Auth without separator\n' > "$tmp/tree/comp/a/REVIEW.gate"
REVIEW_TREE="$tmp/tree" REVIEWS_DIR="$tmp/reviews" expect "gate: a malformed directory gate file is refused" 2 bash "$pp/review-gate.sh" HEAD~3 HEAD
rm -rf "$tmp/tree" "$tmp/reviews" "$tmp/paths"

# init --private: a hidden folder git ignores in this clone only
git rm -q REVIEW.md; git commit -qm "no root REVIEW.md"
expect "private: init --private" 0 env HOME="$home" bash "$rl" init --private
for f in .review-loop/REVIEW.md .review-loop/REVIEW.sweeps .review-loop/REVIEW.gate .review-loop/reviews .review-loop/tree; do
  if [ -e "$tmp/$f" ]; then pass; else fail "private: created $f"; fi
done
if [ -z "$(git status --porcelain)" ]; then pass; else fail "private: git status stays clean. Got: $(git status --porcelain)"; fi
if grep -qx '/.review-loop/' .git/info/exclude; then pass; else fail "private: the exclude line is in .git/info/exclude"; fi
expect "private: init --private twice" 0 env HOME="$home" bash "$rl" init --private
if [ "$(grep -cx '/.review-loop/' .git/info/exclude)" = 1 ]; then pass; else fail "private: the exclude line is added once"; fi
expect "private: --private and --vscode together are refused" 2 env HOME="$home" bash "$rl" init --private --vscode
out="$(env HOME="$home" bash "$rl" doctor 2>&1)"   # no skills in this scratch HOME, so doctor exits 1: only its lines are checked
contains "private: doctor names the folder" "/.review-loop"
contains "private: doctor checks it is ignored" "ok         git ignores it"
contains "private: doctor checks nothing is tracked" "ok         nothing in it is tracked"
contains "private: doctor uses the private REVIEW.md" "/.review-loop/REVIEW.md)"
cp .git/info/exclude "$tmp/exclude.bak"; grep -vx '/.review-loop/' "$tmp/exclude.bak" > .git/info/exclude
out="$(env HOME="$home" bash "$rl" doctor 2>&1)"
contains "private: doctor says when git would commit the folder" "MISSING    git ignores it"
cp "$tmp/exclude.bak" .git/info/exclude
printf -- '- private root line\n' >> .review-loop/REVIEW.md
mkdir -p .review-loop/tree/comp/a; printf -- '- private a line\n' > .review-loop/tree/comp/a/REVIEW.md
expect "private: rules through the command" 0 env HOME="$home" bash "$rl" rules HEAD~3 HEAD~2
contains "private: the private root file" "private root line"
contains "private: the private tree, found without settings" "private a line"
expect "private: score writes into the private folder" 0 env HOME="$home" bash "$rl" score add 1 x 1 0 0
if [ -f .review-loop/reviews/score.tsv ] && [ ! -e reviews ]; then pass; else fail "private: score.tsv is in .review-loop/reviews"; fi
# from a linked worktree, the main checkout's private folder is used
git worktree add -q --detach "$tmp/wt" HEAD
out="$(cd "$tmp/wt" && env HOME="$home" bash "$rl" rules HEAD~3 HEAD~2 2>&1)"
contains "private: a worktree finds the main checkout's folder" "private a line"
git worktree remove --force "$tmp/wt"
# a blind run gets the merged rules and an empty private folder of its own
if command -v node >/dev/null 2>&1; then
mkdir -p .review-loop/evals
printf -- '- keep me\n- leak case:c1\n' >> .review-loop/tree/comp/a/REVIEW.md
expect "private: eval case" 0 env HOME="$home" bash "$rl" eval case new c1 HEAD~3 HEAD~2
expect "private: blind run" 0 env HOME="$home" bash "$rl" eval blind c1 "$tmp/blind"
if grep -q "keep me" "$tmp/blind/REVIEW.md" && grep -q "private root line" "$tmp/blind/REVIEW.md" && ! grep -q "leak" "$tmp/blind/REVIEW.md"; then pass; else fail "private: the blind REVIEW.md merges root and tree and drops the case's lines"; fi
if [ -d "$tmp/blind/.review-loop" ]; then pass; else fail "private: a blind worktree gets its own .review-loop/"; fi
(cd "$tmp/blind" && env HOME="$home" bash "$rl" doctor) > "$tmp/blind-doctor" 2>&1
if grep -q "private folder .*/blind/.review-loop" "$tmp/blind-doctor" && ! grep -q "eval case" "$tmp/blind-doctor"; then pass; else fail "private: inside a blind worktree the main checkout's folder (and its evals) is not used. Got: $(cat "$tmp/blind-doctor")"; fi
git worktree remove --force "$tmp/blind"
else echo "skip: private blind run (no node)"; fi

# --- stale rules: a private rule file left behind by a move, a guard that matches nothing
newrepo
mkdir -p comp/old; echo x > comp/old/f.c; git add .; git commit -qm old
mkdir -p "$tmp/tree/comp/old" "$tmp/tree/comp"; printf -- '- old rule\n' > "$tmp/tree/comp/old/REVIEW.md"
printf 'Live ## \\.c$\nDead ## ^nothing/\n' > "$tmp/tree/comp/REVIEW.gate"
out="$(REVIEW_TREE="$tmp/tree" bash "$pp/review-rules.sh" stale 2>&1)"; st=$?
if [ "$st" -eq 1 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ]; then pass; else fail "stale: before the move only the dead guard is stale (exit $st). Got: $out"; fi
contains "stale: names the dead guard" 'guard "Dead" matches no tracked file'
git mv comp/old comp/new; git commit -qm move
out="$(REVIEW_TREE="$tmp/tree" bash "$pp/review-rules.sh" stale dirs 2>&1)"; st=$?
if [ "$st" -eq 1 ]; then pass; else fail "stale: a moved directory is found (exit $st)"; fi
contains "stale: names the gone directory" "no tracked directory comp/old"
contains "stale: says where it went" "moved to comp/new?"
case "$out" in *Dead*) fail "stale dirs: does not look at guards" ;; *) pass ;; esac
mkdir -p "$tmp/tree/comp/new"; mv "$tmp/tree/comp/old/REVIEW.md" "$tmp/tree/comp/new/"; rmdir "$tmp/tree/comp/old"
printf 'Live ## \\.c$\n' > "$tmp/tree/comp/REVIEW.gate"
REVIEW_TREE="$tmp/tree" expect "stale: nothing once the file follows the move" 0 bash "$pp/review-rules.sh" stale
mkdir -p .review-loop; mv "$tmp/tree" .review-loop/tree; echo '/.review-loop/' >> .git/info/exclude
mkdir -p .review-loop/tree/gone; echo r > .review-loop/tree/gone/REVIEW.md
out="$(env HOME="$home" bash "$rl" doctor 2>&1)"
contains "stale: doctor reports it" "STALE    "
contains "stale: doctor names the directory" "no tracked directory gone"

# --- the skills themselves: what the Agent Skills specification and skill linters (such as waza's `check`) look at
for sd in "$here"/skills/*/; do
  s="$(basename "$sd")"; f="$sd/SKILL.md"
  name="$(sed -n 's/^name: *//p' "$f" | head -1 | tr -d '
')"
  desc="$(sed -n 's/^description: *//p' "$f" | head -1 | tr -d '
')"
  if [ "$name" = "$s" ] && printf '%s' "$name" | grep -Eq '^[a-z0-9]+(-[a-z0-9]+)*$' && [ "${#name}" -le 64 ]; then pass; else fail "skill $s: name '$name' must be lowercase letters, digits and single hyphens, at most 64 characters, and equal the folder name"; fi
  if [ -n "$desc" ] && [ "${#desc}" -le 1024 ]; then pass; else fail "skill $s: description must be 1 to 1024 characters (it is ${#desc})"; fi
  if [ "$(wc -l < "$f" | tr -d ' ')" -le 500 ]; then pass; else fail "skill $s: SKILL.md is over 500 lines; move detail into references/"; fi
  # every references/ or scripts/ file a skill names must exist inside that skill (a script of another skill is reached through the review-loop command)
  missing=""
  for m in $(grep -rhoE '(^|[^A-Za-z0-9_./-])(references|scripts)/[A-Za-z0-9_./-]+\.(md|sh|mjs)' "$sd" --include='*.md' | sed -E 's/^[^rs]*//' | sort -u); do
    [ -e "$sd/$m" ] || missing="$missing $m"
  done
  if [ -z "$missing" ]; then pass; else fail "skill $s: names files that are not in the skill:$missing"; fi
done

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
