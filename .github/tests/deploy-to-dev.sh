#!/bin/bash
# Checks the reusable deploy-to-dev.yml outside GitHub: runs its gate, merge,
# build and report steps against scratch git repositories with a stubbed gh,
# and its path matcher. EVENT=labeled|synchronize, as in the workflow.
# Usage: .github/tests/deploy-to-dev.sh  (needs git, yq, python3)
# shellcheck disable=SC2164,SC2015,SC2016  # scratch dirs just created; && || chains report; backticks are Markdown
set -u
WF="${1:-$(dirname "$0")/../workflows/deploy-to-dev.yml}"
WF="$(cd "$(dirname "$WF")" && pwd)/$(basename "$WF")"
D=$(mktemp -d); fail=0
export EVENT=labeled DEPLOY_CODE PREV_FAILED=false PR=1 DEV_LABELS=on-develop
DEPLOY_CODE=$(yq -r '.on.workflow_call.inputs.deploy-code-paths.default' "$WF")
yq -r '.jobs.deploy-to-dev.steps[] | select(.id == "merge") | .run' "$WF" > "$D/merge.sh"
yq -r '.jobs.deploy-to-dev.steps[] | select(.id == "gate") | .run' "$WF" > "$D/gate.sh"
# touches() and its python, pulled out of the run step
yq -r '.jobs.deploy-to-dev.steps[] | select(.id == "run") | .run' "$WF" | awk '/^touches\(\)/{p=1} p{print} p&&/^}$/{exit}' > "$D/touches.sh"
check() { if [ "$1" = "$2" ]; then echo "PASS $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
setup() {
  rm -rf "$D/o" "$D/w"; git init -q -b main "$D/o"; cd "$D/o"; git config user.email t@t; git config user.name t; git config core.hooksPath /dev/null
  echo base > a; git add a; git commit -qm base; git branch develop
  git checkout -q -b feat; echo f > f; git add f; git commit -qm feat
  git checkout -q develop; echo d > d; git add d; git commit -qm dev
  git clone -q -b develop "$D/o" "$D/w"; cd "$D/w"; git config user.email t@t; git config user.name t; git config core.hooksPath .git/hooks
  git -C "$D/o" checkout -q main
}
merge() { : > "$D/out"; rm -f "$D/c.md"; (cd "$D/w" && HEAD_SHA=$(git -C "$D/o" rev-parse "${FEAT:-feat}") BRANCH=feat BASE=main GITHUB_OUTPUT="$D/out" RUNNER_TEMP="$D" bash -e "$D/merge.sh" >/dev/null 2>&1); grep '^result=' "$D/out" | cut -d= -f2; }
setup; check "$(merge)" merged "new branch merges"
check "$(git -C "$D/o" rev-parse develop^2)" "$(git -C "$D/o" rev-parse feat)" "develop pushed with a --no-ff merge commit"
check "$(git -C "$D/o" rev-parse develop^1)" "$(grep '^before=' "$D/out" | cut -d= -f2)" "HEAD^ is the previous develop"
check "$(merge)" present "relabel of a merged commit is a retry"
setup; (cd "$D/o"; git checkout -q feat; echo x > d; git add d; git commit -qm c; git checkout -q main); check "$(merge)" conflict "conflict detected"
grep -q '^- `d`$' "$D/comment.md" && echo "PASS conflict comment lists the file" || { echo "FAIL conflict comment"; cat "$D/comment.md"; fail=1; }
check "$(git -C "$D/o" rev-parse develop)" "$(git -C "$D/w" rev-parse origin/develop)" "conflict pushes nothing"
setup; (cd "$D/o"; git checkout -q feat; mkdir -p .github/workflows; echo x > .github/workflows/x.yml; git add .; git commit -qm wf; git checkout -q main); before=$(git -C "$D/o" rev-parse develop)
check "$(merge)" workflows "workflow change refused"; check "$(git -C "$D/o" rev-parse develop)" "$before" "workflow change pushes nothing"
grep -q 'this PR changes' "$D/comment.md" && echo "PASS own workflow change named as the PR's" || { echo "FAIL own workflow comment"; fail=1; }
# A code-only branch cut from main, while develop lacks a workflow main has.
setup; (cd "$D/o"; mkdir -p .github/workflows; echo x > .github/workflows/new.yml; git add .; git commit -qm wf-on-main; git checkout -q -b feat2; echo c > code; git add code; git commit -qm code; git checkout -q main)
check "$(FEAT=feat2 merge)" workflows "inherited workflow change refused"
grep -q 'is behind `main`' "$D/comment.md" && echo "PASS inherited workflow change says develop is behind" || { echo "FAIL inherited comment"; cat "$D/comment.md"; fail=1; }
# develop reset to an ancestor between fetch and push: the lease refuses, the
# retry merges onto the reset develop, and the dropped commit stays dropped.
setup; (cd "$D/w"; mkdir -p .git/hooks; cat > .git/hooks/post-merge <<'H'
#!/bin/bash
d=$(git config remote.origin.url); if [ ! -f "$d/.reset" ]; then touch "$d/.reset"; git -C "$d" branch -qf develop develop^; fi
H
chmod +x .git/hooks/post-merge)
check "$(merge)" merged "push after a develop reset retried"
git -C "$D/o" log --format=%s develop | grep -qx dev && { echo "FAIL reset commit came back"; fail=1; } || echo "PASS reset commit stays dropped"
# develop moves between fetch and push: simulate with a pre-push hook that advances origin once
setup; (cd "$D/w"; mkdir -p .git/hooks; cat > .git/hooks/pre-push <<'H'
#!/bin/bash
d=$(git config remote.origin.url); if [ ! -f "$d/.moved" ]; then touch "$d/.moved"; git -C "$d" checkout -q develop; echo r > "$d/r"; git -C "$d" add r; git -C "$d" commit -qm race; git -C "$d" checkout -q main; exit 1; fi
H
chmod +x .git/hooks/pre-push)
check "$(merge)" merged "push race retried"; git -C "$D/o" log --format=%s develop | grep -q race && echo "PASS race commit kept" || { echo "FAIL race commit lost"; fail=1; }
# Pushes to a labeled pull request (EVENT=synchronize).
sync() { EVENT=synchronize merge; }
dev() { git -C "$D/o" rev-parse develop; }
commit_on() { # branch path [message]: commit a file on a branch of the origin
  (cd "$D/o"; git checkout -q "$1"; mkdir -p "$(dirname "$2")"; echo "$RANDOM" > "$2"; git add "$2"; git commit -qm "${3:-change}"; git checkout -q main)
}
setup; check "$(sync)" merged "push with a new commit merges"
check "$(sync)" unchanged "push already on develop: nothing to do"
grep -q '^before=' "$D/out" && { echo "FAIL unchanged push must not report a merge"; fail=1; } || echo "PASS unchanged push reports no merge"
check "$(merge)" present "a fresh label after a synced push still redeploys"
setup; merge > /dev/null; (cd "$D/o"; git checkout -q feat; git commit -q --amend -m reworded; git checkout -q main); before=$(dev)
check "$(sync)" recorded "rebase with no content change is recorded, not built"
check "$(git -C "$D/o" rev-parse develop^1)" "$before" "recorded merge is pushed on top of develop"
check "$(git -C "$D/o" rev-parse 'develop^{tree}')" "$(git -C "$D/o" rev-parse "$before^{tree}")" "recorded merge changes no file"
for f in .github/workflows/x.yml .github/actions/a/action.yml scripts/deploy.sh sub/Makefile build/rules.mk scripts/dé.sh '.github/actions/q"x/action.yml'; do
  setup; merge > /dev/null; commit_on feat "$f" deploy-change; commit_on feat later.txt normal-after; before=$(dev)
  check "$(sync)" deploy_code "push touching $f (in an earlier commit) is not synced"
  check "$(dev)" "$before" "develop untouched after $f"
done
grep -qF -- '- `.github/actions/q"x/action.yml`' "$D/comment.md" && echo "PASS deploy-code comment lists the raw file name" || { echo "FAIL deploy-code comment"; cat "$D/comment.md"; fail=1; }
grep -q 'was not synced' "$D/comment.md" && echo "PASS deploy-code comment says not synced" || { echo "FAIL deploy-code wording"; fail=1; }
setup; merge > /dev/null; commit_on feat scripts/deploy.sh; check "$(merge)" merged "a fresh label deploys a deploy-code change"
setup; merge > /dev/null; commit_on feat src/Makefile.go; check "$(sync)" merged "a Makefile.go is not deploy code"
setup; merge > /dev/null; commit_on feat .github/workflows/x.yml
check "$(DEPLOY_CODE='' sync)" workflows "empty deploy-code-paths: workflow change still refused"
setup; merge > /dev/null; commit_on feat d; check "$(sync)" conflict "push with a conflict"
grep -q 'and push: the push deploys again' "$D/comment.md" && echo "PASS conflict comment says a push retries" || { echo "FAIL conflict wording"; fail=1; }

# After a failed build (develop-ci-failed), a push retries even with nothing new.
setup; merge > /dev/null; (cd "$D/o"; git checkout -q feat; git commit -q --allow-empty -m retry; git checkout -q main)
check "$(PREV_FAILED=true sync)" merged "empty push after a failed build is built, not recorded"
setup; merge > /dev/null; check "$(PREV_FAILED=true sync)" present "push already on develop after a failed build retries"
# A push that drops a commit develop already has: synced, with a warning.
setup; commit_on feat f2 second; merge > /dev/null
(cd "$D/o"; git checkout -q feat; git reset -q --hard HEAD^; echo 3 > f3; git add f3; git commit -qm third; git checkout -q main)
check "$(sync)" merged "push dropping a deployed commit still syncs"
grep -q ' second$' "$D/dropped.md" && echo "PASS dropped commit is named" || { echo "FAIL dropped warning"; cat "$D/dropped.md" 2>/dev/null; fail=1; }
setup; commit_on feat f2 second; merge > /dev/null; rm -f "$D/dropped.md"
(cd "$D/o"; git checkout -q feat; git commit -q --amend -m second-reworded; git checkout -q main)
sync > /dev/null; [ -s "$D/dropped.md" ] && { echo "FAIL a reworded commit is not dropped"; fail=1; } || echo "PASS reworded commit raises no warning"
setup; rm -f "$D/dropped.md"; check "$(sync)" merged "first push of a branch never on develop works"
[ -s "$D/dropped.md" ] && { echo "FAIL no warning expected"; fail=1; } || echo "PASS no warning for a branch never on develop"
# A deployed commit is dropped after a later push was refused (its tip never
# reached develop): still reported, from the merged heads, not the last tip.
setup; commit_on feat a.txt deployed-A; merge > /dev/null; commit_on feat scripts/x.sh blocked-B
check "$(sync)" deploy_code "push touching deploy code refused"; rm -f "$D/dropped.md"
(cd "$D/o"; git checkout -q feat; git reset -q --hard main; echo n > n.txt; git add n.txt; git commit -qm new-C; git checkout -q main)
check "$(sync)" merged "replacement branch syncs"
grep -q ' deployed-A$' "$D/dropped.md" && ! grep -q 'blocked-B' "$D/dropped.md" && echo "PASS deployed commit behind a refused tip is reported, the undeployed one is not" || { echo "FAIL refused-tip case"; cat "$D/dropped.md" 2>/dev/null; fail=1; }
# Another PR's commit, brought in by merging develop into the branch, is not
# this PR's to revert.
setup; (cd "$D/o"; git checkout -q develop; echo x > other.txt; git add other.txt; git commit -qm other-PR-X; git checkout -q feat; git merge -q --no-edit develop; git checkout -q main); (cd "$D/w"; git fetch -q)
merge > /dev/null; rm -f "$D/dropped.md"
(cd "$D/o"; git checkout -q feat; git reset -q --hard main; echo f > f; git add f; git commit -qm feat-clean; git checkout -q main)
sync > /dev/null; grep -q 'other-PR-X' "$D/dropped.md" 2>/dev/null && { echo "FAIL another PR's commit listed"; cat "$D/dropped.md"; fail=1; } || echo "PASS another PR's commit is not listed"
# A dropped merge that carries its own conflict resolution is reported.
setup; (cd "$D/o"; git checkout -q feat; git merge -q --no-commit develop; echo resolved-by-hand > d; git add d; git commit -qm "merge develop with a fix"; git checkout -q main); (cd "$D/w"; git fetch -q)
merge > /dev/null; rm -f "$D/dropped.md"
(cd "$D/o"; git checkout -q feat; git reset -q --hard main; echo f > f; git add f; git commit -qm feat-clean; git checkout -q main)
sync > /dev/null; grep -q 'merge develop with a fix' "$D/dropped.md" 2>/dev/null && echo "PASS dropped merge resolution is reported" || { echo "FAIL dropped merge resolution"; cat "$D/dropped.md" 2>/dev/null; fail=1; }

# gate
gate() { : > "$D/out"; HEAD_REPO=$1 GITHUB_REPOSITORY=o/r SENDER=$2 SENDER_TYPE=$3 GITHUB_OUTPUT="$D/out" RUNNER_TEMP="$D" PATH="$D/bin:$PATH" bash -e "$D/gate.sh" >/dev/null 2>&1; grep '^ok=' "$D/out" | cut -d= -f2; }
mkdir -p "$D/bin"; cat > "$D/bin/gh" <<'G'
#!/bin/bash
# events: "<label> <login>" lines, oldest first; permissions: PERM, or triage for "triager".
case "$*" in
  *issues/*/events*) [ -n "$EVENTS_FAIL" ] && exit 1; printf '%b\n' "${EVENTS-deploy-to-dev alice\non-develop github-actions[bot]}" ;;
  *collaborators/triager/*) echo triage ;;
  *) echo "${PERM:-write}" ;;
esac
G
chmod +x "$D/bin/gh"
check "$(gate o/r alice User)" true "write user from same repo passes"
check "$(gate fork/r alice User)" false "fork refused"
check "$(gate o/r devin-ai-integration[bot] Bot)" false "bot refused"
check "$(PERM=triage gate o/r bob User)" false "triage refused"
check "$(PERM="read" gate o/r bob User)" false "read refused"
check "$(EVENT=synchronize HEAD_SHA=0123456789abcdef gate o/r devin-ai-integration[bot] Bot)" false "bot push refused"
grep -q '^⏸️ Push `0123456789ab` was not synced' "$D/comment.md" && echo "PASS refused push comment" || { echo "FAIL refused push comment"; cat "$D/comment.md"; fail=1; }
check "$(EVENT=synchronize PERM=read HEAD_SHA=0123456789abcdef gate o/r bob User)" false "read-only push refused"
check "$(EVENT=synchronize gate o/r alice User)" true "write push passes"
check "$(EVENT=synchronize DEV_LABELS=on-develop EVENTS='on-develop triager' gate o/r alice User)" false "push on a dev label added by triage refused"
grep -q 'added by `triager`' "$D/comment.md" && echo "PASS triage label comment names who" || { echo "FAIL triage label comment"; cat "$D/comment.md"; fail=1; }
check "$(EVENT=synchronize DEV_LABELS=on-develop EVENTS='on-develop triager\non-develop github-actions[bot]' gate o/r alice User)" true "newest dev label from the workflow passes"
check "$(EVENT=synchronize DEV_LABELS=develop-ci-failed EVENTS='develop-ci-failed bob\non-develop triager' gate o/r alice User)" true "a removed label's labeler is ignored"
check "$(EVENT=synchronize DEV_LABELS=on-develop EVENTS='' gate o/r alice User)" false "no label history fails closed"
check "$(EVENT=synchronize EVENTS_FAIL=1 gate o/r alice User)" false "an unreadable label history fails closed"
# path matcher
pt() { printf '%s\n' $1 > "$D/paths"; printf '%s\n' $2 > "$D/ch"; (export RESULT=merged PREV_FAILED=false RUNNER_TEMP="$D"; yq() { cat "$D/paths"; }; source "$D/touches.sh"; cp "$D/ch" "$D/changed.txt"; touches x && echo yes || echo no); }
check "$(pt '**.go Dockerfile' 'cmd/a/b.go')" yes "** glob matches nested go"
check "$(pt '**.go Dockerfile' 'README.md')" no "unrelated file skipped"
check "$(pt 'Dockerfile' 'sub/Dockerfile')" no "root-only pattern"
check "$(pt 'envoy/** config/**' 'envoy/x/y.yaml')" yes "dir/** matches deep"
check "$(pt 'src/** !src/docs/**' 'src/docs/a.md')" no "negation excludes"
check "$(pt 'src/** !src/docs/**' 'src/docs/a.md src/main.rs')" yes "negation keeps others"
check "$(pt '' 'anything')" yes "no paths means always"
check "$(pt 'src/v[0-9].go' 'src/v2.go')" yes "character class matches"
check "$(pt 'src/v[0-9].go' 'src/vx.go')" no "character class excludes"
check "$(pt 'src/v[!0-9].go' 'src/vx.go')" yes "negated character class"
check "$(pt '*.jsx?' 'a.js')" yes "? makes the preceding character optional"
check "$(pt '*.jsx?' 'a.jsx')" yes "? still matches the character"
check "$(pt '*.jsx?' 'a.jsxx')" no "? matches at most one"
check "$(pt 'v1+.txt' 'v111.txt')" yes "+ repeats the preceding character"
check "$(pt 'v1+.txt' 'v.txt')" no "+ needs at least one"

# Build step, with gh stubbed.
yq -r '.jobs.deploy-to-dev.steps[] | select(.id == "run") | .run' "$WF" > "$D/run.sh"
rm -rf "${D:?}/bin" "${D:?}/w"; mkdir -p "$D/bin" "$D/w/.github/workflows"; cd "$D/w"; git init -q; git config core.hooksPath /dev/null; git config user.email t@t; git config user.name t
printf 'on:\n  push:\n    paths: ["src/**"]\n' > .github/workflows/a.yml
printf 'on:\n  push:\n    branches: [develop]\n' > .github/workflows/c.yml
echo x > README; git add .; git commit -qm base; B=$(git rev-parse HEAD)
mkdir src; echo y > src/m.go; git add .; git commit -qm change; S=$(git rev-parse HEAD)
printf '#!/bin/bash\nexit 0\n' > "$D/bin/sleep"
cat > "$D/bin/gh" <<G
#!/bin/bash
echo "\$*" >> "$D/calls"
case "\$*" in
  "run list --workflow "*" --limit 1 "*) echo 100 ;;
  "workflow run b.yml "*) touch "$D/dispatched" ;;
  "workflow run "*) exit 0 ;;
  "run list --workflow "*"databaseId > "*) echo "101 $S" ;;
  "run view 101 --json event "*) echo "\${EV101:-workflow_dispatch}" ;;
  "run view 101 "*) echo "completed \${C101:-success}" ;;
  "run view 201 "*) echo "completed success" ;;
  "api repos/o/r/actions/runs/101 "*) echo 2026-01-01T00:00:00Z ;;
  # LATE=1: b.yml has no run until this workflow dispatches it.
  "api repos/o/r/actions/workflows/b.yml/runs"*) if [ -n "\${LATE:-}" ] && [ ! -f "$D/dispatched" ]; then echo; else echo "\${DOWN-201}"; fi ;;
  "api repos/o/r/compare/"*) echo ahead ;;
  *) echo "unexpected: \$*" >&2; exit 1 ;;
esac
G
chmod +x "$D/bin/"*
run() { rm -f "$D/out" "$D/calls" "$D/comment.md" "$D/dispatched"; (PATH="$D/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_OUTPUT="$D/out" RUNNER_TEMP="$D" RESULT=${RESULT:-merged} PREV_FAILED=${PREV_FAILED:-false} BEFORE=$B SHA=$S BRANCH=feat HEAD_SHA=$S RUN_URL=u DEV_WORKFLOWS="$1" bash -e "$D/run.sh" >/dev/null 2>"$D/err"); grep '^ok=' "$D/out" | cut -d= -f2; }
check "$(run 'a.yml > b.yml')" true "dispatch + follow downstream succeeds"
grep -q '`b.yml` | \[201\]' "$D/comment.md" && echo "PASS downstream row" || { echo "FAIL downstream row"; cat "$D/comment.md"; fail=1; }
grep -q 'workflows/b.yml/runs?per_page' "$D/calls" && echo "PASS downstream also finds dispatched runs (no event filter)" || { echo "FAIL downstream filters on event"; fail=1; }
echo 'raise SystemExit("planted re.py ran")' > re.py
run 'a.yml > b.yml' > /dev/null
grep -q 'workflow run a.yml' "$D/calls" && echo "PASS a re.py in the merged tree is not imported" || { echo "FAIL planted re.py ran"; fail=1; }
rm -f re.py
grep -q 'workflow run b.yml' "$D/calls" && { echo "FAIL > dispatched the downstream"; fail=1; } || echo "PASS > leaves the downstream to the upstream"
check "$(LATE=1 run 'a.yml then b.yml')" true "then: dispatch the downstream after a green upstream"
grep -q 'workflow run b.yml --ref develop -f upstream_run=101' "$D/calls" && echo "PASS then dispatches the downstream with the upstream run" || { echo "FAIL then dispatch"; cat "$D/calls"; fail=1; }
grep -q '`b.yml` | \[201\]' "$D/comment.md" && echo "PASS then downstream row" || { echo "FAIL then downstream row"; cat "$D/comment.md"; fail=1; }
check "$(EV101=push run 'a.yml then b.yml')" true "then: a push-started upstream fires workflow_run itself"
grep -q 'workflow run b.yml' "$D/calls" && { echo "FAIL then dispatched after a push run"; fail=1; } || echo "PASS then does not dispatch twice after a push run"
check "$(DOWN=201 run 'a.yml then b.yml')" true "then: a downstream already started for this run is followed"
grep -q 'workflow run b.yml' "$D/calls" && { echo "FAIL then dispatched a downstream that already exists"; fail=1; } || echo "PASS then does not dispatch twice for a shared build"
check "$(C101=failure run 'a.yml then b.yml')" false "then: upstream failure fails"
grep -q 'workflow run b.yml' "$D/calls" && { echo "FAIL then dispatched after a failure"; fail=1; } || echo "PASS then does not dispatch after a failure"
check "$(run 'c.yml -f job=all then b.yml')" true "then with dispatch inputs"
grep -q 'workflow run c.yml --ref develop -f job=all$' "$D/calls" && echo "PASS then keeps the upstream inputs apart" || { echo "FAIL then inputs"; cat "$D/calls"; fail=1; }
check "$(C101=failure run 'a.yml > b.yml')" false "upstream failure fails"
check "$(DOWN='' run 'a.yml > b.yml')" false "missing downstream fails closed"
printf 'on:\n  push:\n    paths: ["docs/**"]\n' > .github/workflows/a.yml
check "$(run 'a.yml')" true "untouched paths: skipped, not a failure"
grep -q 'skipped' "$D/comment.md" && ! grep -q 'workflow run' "$D/calls" && echo "PASS skipped workflow not dispatched" || { echo "FAIL skip"; fail=1; }
check "$(PREV_FAILED=true run 'a.yml')" true "push after a failed build runs untouched workflows"
grep -q 'workflow run a.yml' "$D/calls" && echo "PASS failed build retried on the next push" || { echo "FAIL failed build not retried"; fail=1; }
check "$(RESULT=present run 'a.yml')" true "relabel retry dispatches even untouched"
grep -q 'workflow run a.yml' "$D/calls" && echo "PASS retry dispatched" || { echo "FAIL retry"; fail=1; }
check "$(run '
  c.yml
')" true "blank lines and indentation tolerated"
check "$(run 'c.yml -f job=all')" true "dispatch inputs"
grep -q 'workflow run c.yml --ref develop -f job=all' "$D/calls" && echo "PASS dispatch inputs passed" || { echo "FAIL dispatch inputs"; cat "$D/calls"; fail=1; }
# A move out of a watched path counts as a change there (--no-renames).
printf 'on:\n  push:\n    paths: ["src/**"]\n' > .github/workflows/a.yml; git add .; git commit -qm paths; B=$(git rev-parse HEAD)
mkdir -p archive; git mv src/m.go archive/m.go; git commit -qm move; S=$(git rev-parse HEAD)
check "$(run 'a.yml')" true "move out of a watched path"
grep -q 'workflow run a.yml' "$D/calls" && echo "PASS move out of a watched path dispatches" || { echo "FAIL move not dispatched"; fail=1; }

# Report step: comment and labels per outcome, with gh stubbed.
yq -r '.jobs.deploy-to-dev.steps[] | select(.id == "report") | .run' "$WF" > "$D/report.sh"
printf '#!/bin/bash\necho "$*" >> "%s/calls"\n' "$D" > "$D/bin/gh"; chmod +x "$D/bin/gh"
report() { # event gate_ok result run_ok -> exit code; gh calls in $D/calls
  rm -f "$D/calls" "$D/dropped.md"; echo body > "$D/comment.md"; touch "$D/calls"
  (PATH="$D/bin:$PATH" PR=1 HEAD_SHA=abc EVENT=$1 GATE_OK=$2 RESULT=$3 RUN_OK=$4 THIS_RUN=u RUNNER_TEMP="$D" GITHUB_STEP_SUMMARY=/dev/null bash -e "$D/report.sh" >/dev/null 2>&1); echo $?
}
labels() { grep -o -- '--[a-z]*-label [a-z-]*' "$D/calls" | paste -sd, -; }
check "$(report labeled true merged true)" 0 "success passes"
check "$(labels)" "--add-label on-develop,--remove-label deploy-to-dev,--remove-label develop-ci-failed" "success: on-develop added before the others go"
check "$(report synchronize true merged false)" 1 "failed build fails"
check "$(labels)" "--add-label develop-ci-failed,--remove-label deploy-to-dev,--remove-label on-develop" "failed build: develop-ci-failed keeps pushes syncing"
check "$(report synchronize true conflict '')" 1 "conflict fails"
check "$(labels)" "--add-label develop-ci-failed,--remove-label deploy-to-dev,--remove-label on-develop" "conflict: next push retries"
check "$(report labeled true workflows '')" 1 "workflow change fails"
check "$(labels)" "--remove-label deploy-to-dev,--remove-label on-develop" "workflow change: no dev label left"
check "$(report labeled false '' '')" 1 "refused label fails"
check "$(labels)" "--remove-label deploy-to-dev" "refused label: only deploy-to-dev removed"
check "$(report synchronize false '' '')" 0 "refused push does not fail the run"
check "$(labels)" "" "refused push: labels untouched"
grep -q 'pr comment' "$D/calls" && echo "PASS refused push comments" || { echo "FAIL refused push comment"; fail=1; }
check "$(report synchronize true deploy_code '')" 0 "deploy-code push does not fail the run"
check "$(labels)" "" "deploy-code push: labels untouched"
check "$(echo warn > "$D/dropped.md.keep"; (PATH="$D/bin:$PATH" PR=1 HEAD_SHA=abc EVENT=synchronize GATE_OK=true RESULT=unchanged RUN_OK="" THIS_RUN=u RUNNER_TEMP="$D" GITHUB_STEP_SUMMARY=/dev/null bash -c 'mv "$RUNNER_TEMP/dropped.md.keep" "$RUNNER_TEMP/dropped.md"; rm -f "$RUNNER_TEMP/calls"; bash -e "$RUNNER_TEMP/report.sh"' >/dev/null 2>&1); grep -c 'pr comment' "$D/calls")" 1 "dropped-commit warning is posted even when nothing is deployed"
rm -f "$D/dropped.md"
for r in unchanged recorded; do
  check "$(report synchronize true $r '')" 0 "$r push passes"
  check "$(wc -l < "$D/calls" | tr -d ' ')" 0 "$r push: no comment, no label"
done
# A broken yq or python3 must not read as "no paths touched" (that would skip a build).
tc() { printf 'src/**\n' > "$D/paths"; printf 'src/a.go\n' > "$D/changed.txt"; (export RESULT=merged PREV_FAILED=false RUNNER_TEMP="$D"; eval "$1"; source "$D/touches.sh"; touches x; echo $?); }
check "$(tc 'yq() { cat "$D/paths"; }')" 0 "touches: matching path is 0"
check "$(tc 'yq() { return 1; }')" 2 "touches: yq failure is 2, not a skip"
check "$(tc 'yq() { cat "$D/paths"; }; python3() { return 127; }')" 2 "touches: missing python3 is 2, not a skip"
check "$(yq -r '.jobs.deploy-to-dev.steps[1].run' "$WF" | grep -c 'for t in git gh jq yq python3')" 1 "second step checks the runner tools"
# The install step: with gh and yq already on PATH it downloads nothing.
yq -r '.jobs.deploy-to-dev.steps[0].run' "$WF" > "$D/install.sh"
inst() { (export RUNNER_TEMP="$D/it" GITHUB_PATH="$D/gp" $(yq -r '.jobs.deploy-to-dev.steps[0].env | to_entries | .[] | .key + "=" + .value' "$WF" | tr '\n' ' '); mkdir -p "$RUNNER_TEMP"; curl() { echo CURL >> "$D/curls"; return 1; }; export -f curl; bash -e "$D/install.sh" >/dev/null 2>&1; echo $?); }
: > "$D/curls"; check "$(inst)" 0 "install: tools present, step passes"; check "$(wc -l < "$D/curls" | tr -d ' ')" 0 "install: tools present, nothing downloaded"
# Pinned checksums: 64 hex chars each.
check "$(yq -r '.jobs.deploy-to-dev.steps[0].env | to_entries | .[] | select(.key | test("SHA256")) | .value' "$WF" | grep -cE '^[0-9a-f]{64}$')" 4 "install: 4 pinned sha256 checksums"

# The runner is the caller's choice, GitHub-hosted unless it says otherwise.
check "$(yq -r '.on.workflow_call.inputs.runs-on.default' "$WF")" ubuntu-latest "runs-on input defaults to ubuntu-latest"
check "$(yq -r '.jobs.deploy-to-dev.runs-on' "$WF")" '${{ inputs.runs-on }}' "job runs on the runs-on input"
rm -rf "$D"
[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks FAILED."; exit 1; }
