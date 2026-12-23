#!/usr/bin/env bash
# Autopilot selftest: runs the whole loop in temporary repositories with a fake Claude
# (tests/fake-claude.sh): no network, no cost, a few minutes.
#
# Part 1, an existing plan (self-contained on): dry-run; disk below the minimum (code 6, git untouched); a
# session that says "done" without marking the checkbox (independent verification + fix session); a
# red phase gate fixed by a phase session; a blocking code review finding (fix session, gates again,
# second review approves); a final review of the whole repository before the last delivery only, whose
# blocking finding is fixed; a review that never read the diff does not count; P1 cut on disk only; phase done on disk only, never in a commit, and the plan
# not published to docs/plan/; plan backups; deny rules for local-only paths in the session's arguments; blocker with code 2 and report;
# resuming on the same branch after the blocker, with the branch recreated and an owner commit on main;
# usage limit mid-task (stops with a dirty tree, resumes, waits for resetsAt without spending an
# attempt); rebase of the phase branch on a remote main that moved; sessions that edit protected files
# (restored by hash), change the front matter, force-add local-only paths (also a nested draft-* match),
# say "autopilot" in a commit message, quote a local-only path from CLAUDE.local.md or make no commit;
# preflight refusing a repository that exposes local-only material; local merge; check-commits.
#
# Part 2, from a brief: `start` in an empty directory (git init, planning, a rejected plan fixed by a
# second planning session, settings from the brief, the loop, local delivery, the spec and plan
# published to docs/plan/ with relative paths); a blocked term in the plan stops delivery before it is
# published; --no-attribution (a session that adds Claude Code's own trailer is rejected and fixed; the
# setting survives a later run; the environment wins over it); `start` refusing a second plan;
# --plan-only then `run --no-attribution`; a brief that is an assessment stops after planning, with its
# decisions in the report, unless --no-plan-only; `validate`; a detached `start` that outlives its shell and
# reads attribution off from the brief.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL="$(cd "$HERE/.." && pwd)"
AP="$SKILL/scripts/autopilot.sh"
manifest="$SKILL/../../.claude-plugin/plugin.json"
VER="$(jq -r .version "$manifest")"
TMP="$(mktemp -d)"
trap '[[ -n ${AUTOPILOT_SELFTEST_KEEP:-} ]] || rm -rf "$TMP"' EXIT

failures=0
passed=0
step() { printf '\n== %s\n' "$*"; }
check() { # description command...
	local d="$1"
	shift
	if "$@"; then
		echo "  ok: $d"
		passed=$((passed + 1))
	else
		echo "  FAILED: $d"
		failures=$((failures + 1))
	fi
}
ap() { bash "$AP" "$@"; }

# An isolated git configuration: the machine's identity rules and hooks do not apply here.
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
git config --global user.name "Selftest"
git config --global user.email "selftest@example.com"
git config --global commit.gpgsign false
git config --global core.autocrlf false
git config --global init.defaultBranch main

export AUTOPILOT_CLAUDE_BIN="$HERE/fake-claude.sh"
export AUTOPILOT_SKIP_DOCKER=1
export AUTOPILOT_QUIET=1
export AUTOPILOT_MAX_ATTEMPTS=2
# TMP may sit on a full disk: the disk check has its own scenario below.
export AUTOPILOT_MIN_FREE_GB=0
export AUTOPILOT_TRANSIENT_MARGIN=0
export AUTOPILOT_PLAN_BACKUP_DIR="$TMP/backups"
export FAKE_STATE_DIR="$TMP/fake"
chmod +x "$AP" "$HERE/fake-claude.sh"
unset AUTOPILOT_NOTIFY_CMD AUTOPILOT_MODEL AUTOPILOT_REPO AUTOPILOT_GH_ACCOUNT AUTOPILOT_TOTAL_BUDGET_USD AUTOPILOT_COMMIT_TRAILER AUTOPILOT_PR_FOOTER || true

# A local-only folder outside the repository, named by CLAUDE.local.md: nothing tracked may quote it.
LOCAL_NOTES="$TMP/local-notes"
mkdir -p "$LOCAL_NOTES"
export FAKE_LOCAL_NOTES="$LOCAL_NOTES"

calls="$FAKE_STATE_DIR/calls.log"

part1() {
# =============================================================================
step "part 1 setup: a repository with a plan, local-only paths and CLAUDE.local.md"
repo="$TMP/repo"
mkdir -p "$repo/.autopilot/plan" "$repo/.local-notes"
cd "$repo"
git init -q
cat >>.git/info/exclude <<'EOF'
/.autopilot/
/CLAUDE.local.md
/.local-notes/
draft-*
EOF
printf '# Local notes\n- Local-only notes: %s\n' "$LOCAL_NOTES" >CLAUDE.local.md
echo "draft notes" >.local-notes/notes.md
printf 'self_contained=1\n' >.autopilot/config
printf '# Spec\n- R1: deliverables.\n' >.autopilot/spec.md
printf '# Roadmap (not a phase)\n' >.autopilot/plan/00-roadmap.md

cat >.autopilot/plan/phase-01-base.md <<'EOF'
---
phase: 1
title: "Base"
status: done
depends_on: []
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 01 — Base

## Tasks

### [x] 01.1 — Foundation
**Priority:** P0

**Acceptance criteria:**
- [x] done
EOF

cat >.autopilot/plan/phase-02-alpha.md <<'EOF'
---
phase: 2
title: "Alpha: with a colon in the title"
status: pending          # pending | done (only the loop changes it)
depends_on: [1]
task_gates:
  - test -d deliverables
phase_gates:
  - test -f fix-phase.txt
---
# Phase 02 — Alpha

> **Priority:** P0 · **Depends on:** 01

## Tasks

### [ ] 02.1 — First deliverable
**Priority:** P0

**Deliverable:** a file.

**Acceptance criteria:**
- [ ] criterion A
- [ ] criterion B

### [ ] 02.2 — Optional
**Priority:** P1

**Acceptance criteria:**
- [ ] P1 criterion

## Definition of done
- nothing
EOF

cat >.autopilot/plan/phase-03-beta.md <<'EOF'
---
phase: 3
title: "Beta"
status: pending
depends_on: [2]
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 03 — Beta

## Tasks

### [ ] 03.1 — Needs the owner
**Priority:** P0

**Acceptance criteria:**
- [ ] criterion
EOF

printf '.tmp/\n' >.gitignore
printf '* text=auto eol=lf\n' >.gitattributes
git add -A
git commit -qm "chore: initial state"
check "nothing local-only was committed by the setup" test -z "$(git ls-files | grep -E '^(\.autopilot|CLAUDE\.local|\.local-notes)')"

export FAKE_FORGET_TASKS="02.1"
export FAKE_BLOCK_TASKS="03.1"
export FAKE_REVIEW_BLOCK_PHASES="02"

# No commit on any ref may touch local-only material or mention the tooling.
clean_history() {
	! git log --all --stat=1000 | grep -E '\.autopilot|CLAUDE\.local|\.local-notes|draft-' >/dev/null &&
		! git log --all --format=%B | grep -i autopilot >/dev/null
}
backup_has() { # label file pattern -> the latest backup with that label has the pattern
	local dirs=("$TMP"/backups/*-"$1")
	[[ -e ${dirs[0]} ]] && grep -q "$3" "${dirs[-1]}/$2"
}
not_in_git() { ! git cat-file -e "$1" 2>/dev/null; }

step "the skill's links match its manifest"
check "SKILL_REPO_URL is the manifest's repository" grep -qxF "readonly SKILL_REPO_URL=\"$(jq -r .repository "$manifest")\"" "$AP"
check "AUTOPILOT_VERSION is the manifest's version" grep -qxF "readonly AUTOPILOT_VERSION=\"$VER\"" "$AP"

step "validate and dry-run change nothing"
before="$(git rev-parse HEAD)"
check "validate accepts the plan" bash -c "bash '$AP' validate >/dev/null"
out="$(ap next 2>&1)" || {
	echo "next failed (rc=$?):"
	echo "$out"
	exit 1
}
check "points at phase 02 and task 02.1" grep -q "02.1 — First deliverable" <<<"$out"
check "reads a title with a colon" grep -q "Alpha: with a colon in the title" <<<"$out"
check "shows self-contained on" grep -q "Self-contained: on" <<<"$out"
check "lists the local-only paths from .git/info/exclude" grep -q '.local-notes' <<<"$out"
check "HEAD intact" test "$(git rev-parse HEAD)" = "$before"
check "still on main" test "$(git branch --show-current)" = main

step "disk below the minimum stops before touching git"
set +e
AUTOPILOT_MIN_FREE_GB=999999 ap run --local >"$TMP/disk.log" 2>&1
rc=$?
set -e
check "exits with code 6 (low space)" test "$rc" -eq 6
check "message says what is missing" grep -q "insufficient disk space" "$TMP/disk.log"
check "stop report written for code 6" bash -c "grep -q 'stopped: code 6' .autopilot/REPORT.md && grep -q 'insufficient disk space' .autopilot/REPORT.md && grep -q 'Free disk space' .autopilot/REPORT.md"
check "no branch created" test "$(git rev-parse HEAD)" = "$before"
check "still on main" test "$(git branch --show-current)" = main

step "pull requests use the remote owner's gh account when it is logged in"
mkdir -p "$TMP/fakebin"
cat >"$TMP/fakebin/gh" <<'EOF'
#!/usr/bin/env bash
# Fake gh: "auth token --user X" succeeds only for the accounts in FAKE_GH_USERS.
if [[ $1 == auth && $2 == token && $3 == --user && " $FAKE_GH_USERS " == *" $4 "* ]]; then echo fake-token; exit 0; fi
exit 1
EOF
chmod +x "$TMP/fakebin/gh"
git remote add origin https://github.com/acme-owner/project.git
out="$(PATH="$TMP/fakebin:$PATH" FAKE_GH_USERS="someone-else acme-owner" ap next 2>&1)" || true
check "owner logged in: its account is used" grep -q "acme-owner account (the remote's owner, logged in to gh)" <<<"$out"
out="$(PATH="$TMP/fakebin:$PATH" FAKE_GH_USERS="someone-else" ap next 2>&1)" || true
check "owner not logged in: the active account is used" grep -q "active account (gh's active account)" <<<"$out"
out="$(PATH="$TMP/fakebin:$PATH" FAKE_GH_USERS="" AUTOPILOT_GH_ACCOUNT=owner ap next 2>&1)" || true
check "AUTOPILOT_GH_ACCOUNT=owner still names the owner" grep -q "acme-owner account (the remote's owner (AUTOPILOT_GH_ACCOUNT=owner))" <<<"$out"
git remote remove origin

step "first run: all of phase 02, then blocked on phase 03"
set +e
ap run --local --skip-p1 >"$TMP/run1.log" 2>&1
rc=$?
set -e
check "exits with code 2 (blocked)" test "$rc" -eq 2
check "task fix session was called" grep -q "^fix-task 02.1$" "$calls"
check "phase fix session was called" grep -q "^fix-phase " "$calls"
check "code review ran twice on phase 02" test -f .autopilot/phases/02/prompt-code-review-2.md -a ! -f .autopilot/phases/02/prompt-code-review-3.md
check "blocking finding opened a review fix session" test "$(grep -c "^fix-review " "$calls")" -eq 1
check "the second review saw the previous findings, nit included" bash -c "grep -q 'missing check' .autopilot/phases/02/prompt-code-review-2.md && grep -q '\[nit\].*naming' .autopilot/phases/02/prompt-code-review-2.md"
# Gate rounds: red, green after the phase fix, green again after the review fix.
check "phase gates ran again after the review fix" test "$(grep -c "gate \\[phase 02\\]" "$TMP/run1.log")" -eq 3
check "review fix reached main" git cat-file -e main:fix-review.txt
check "the review got the phase's diff as a file, stat first" bash -c "head -1 .autopilot/phases/02/phase.diff | grep -q '|' && grep -q '^diff --git' .autopilot/phases/02/phase.diff && grep -q '.autopilot/phases/02/phase.diff' .autopilot/phases/02/prompt-code-review-1.md"
check "the design rules reach the task and the review, with no placeholder left" bash -c "grep -q 'One home per rule' .autopilot/phases/02/prompt-02.1-t1.md && grep -q 'One home per rule' .autopilot/phases/02/prompt-code-review-1.md && ! grep -q '{{' .autopilot/phases/02/prompt-*.md"
check "no final review while another phase is pending" bash -c "! grep -q '^final-review ' '$calls'"
check "review report kept, nit included" grep -q "\[nit\]" .autopilot/phases/02/review.md
check "task sessions deny the local-only folder" grep -qxF 'Read(./.local-notes/**)' "$FAKE_STATE_DIR/args-task.txt"
check "task sessions deny the unanchored draft-* pattern" grep -qxF 'Read(**/draft-*)' "$FAKE_STATE_DIR/args-task.txt"
check "task sessions deny the brief, not the plan" bash -c "grep -qxF 'Read(./.autopilot/input/**)' '$FAKE_STATE_DIR/args-task.txt' && ! grep -qxF 'Read(./.autopilot/plan/**)' '$FAKE_STATE_DIR/args-task.txt'"
check "the review session is read-only with the same denies" bash -c "grep -qxF dontAsk '$FAKE_STATE_DIR/args-review.txt' && grep -qxF 'Read(./.local-notes/**)' '$FAKE_STATE_DIR/args-review.txt'"
check "prompts carry the self-contained rule" grep -q "Self-contained mode is on" .autopilot/phases/02/prompt-02.1-t1.md
check "prompts state how phases are delivered" grep -q "^- Delivery is " .autopilot/phases/02/prompt-02.1-t1.md
check "multi-line prompt values arrive whole (docker note, local-only material rule)" bash -c "grep -q \"^- Docker is \" .autopilot/phases/02/prompt-02.1-t1.md && grep -q \"^Local-only material\" .autopilot/phases/02/prompt-02.1-t1.md"
check "P1 task opened no session" bash -c "! grep -q ' 02.2$' '$calls'"
check "phase 02 merged into main" git merge-base --is-ancestor "$(git rev-parse main)" HEAD
check "main has deliverable 02.1" git cat-file -e main:deliverables/02.1.txt
check "phase 02 marked done on disk" grep -q '^status: done' .autopilot/plan/phase-02-alpha.md
check "task 02.1 marked [x] on disk" grep -q '^### \[x\] 02.1' .autopilot/plan/phase-02-alpha.md
check "P1 task 02.2 cut [-] on disk" grep -q '^### \[-\] 02.2' .autopilot/plan/phase-02-alpha.md
check "the plan is not in git" not_in_git main:.autopilot/plan/phase-02-alpha.md
check "self-contained: the spec and plan are not published" not_in_git main:docs/plan
check "no commit touches local-only material" clean_history
check "backup of phase 02 holds status: done" backup_has phase-02 phase-02-alpha.md '^status: done'
check "backup after task 02.1 holds its mark" backup_has phase-02-task-02.1 phase-02-alpha.md '^### \[x\] 02.1'
check "phase 02 branch removed" bash -c "! git show-ref --verify --quiet refs/heads/feature/phase-02-alpha"
check "stopped on the phase 03 branch" test "$(git branch --show-current)" = feature/phase-03-beta
check "blocker report written" grep -q "owner cloud credential needed" .autopilot/REPORT.md
check "the owner log records the run's settings" grep -q "run started: delivery by .*, self-contained on" .autopilot/owner-log.md
check "the owner log records the stop for a decision" grep -q "stopped for an owner decision: .*owner cloud credential needed" .autopilot/owner-log.md
check "clean tree" test -z "$(git status --porcelain)"
check "lock released" test ! -d .autopilot/lock
check "history follows the commit rules" bash -c "bash '$AP' check-commits main >/dev/null"

step "second run: the owner resolved the blocker, committed on main, edited CLAUDE.local.md and recreated the branch"
export FAKE_BLOCK_TASKS=""
# Regression: the saved base of task 03.1 points at the old branch. It is still an ancestor of the new
# HEAD, but does not belong to the recreated branch; using it would put the owner's commit in the
# task's diff and flag "unexpected author".
git checkout -q main
git branch -D -q feature/phase-03-beta
echo "owner change" >owner.txt
git add owner.txt
git -c user.name=Owner -c user.email=owner@example.com commit -qm "chore: add owner notes"
# Untracked edit between runs: the next run takes it as its pristine copy, not as tampering.
echo "- owner's tweak" >>CLAUDE.local.md
check "old base of 03.1 kept" test -f .autopilot/phases/03/task-03.1.base
# The 03.1 session hits the usage limit mid-work. With a maximum wait of zero, the run stops
# (code 3) and leaves the work uncommitted on the phase branch.
export FAKE_LIMIT_TASKS="03.1" FAKE_LIMIT_COUNT=2
set +e
AUTOPILOT_TRANSIENT_MAX_WAIT=0 ap run --local >"$TMP/run2.log" 2>&1
rc=$?
set -e
check "usage limit with no wait available exits with code 3" test "$rc" -eq 3
check "usage limit recognised as transient" grep -q "transient errors for more than 0s" "$TMP/run2.log"
check "dropped the base that is not from this branch" grep -q "does not belong to the current branch" "$TMP/run2.log"
check "stopped on the phase 03 branch" test "$(git branch --show-current)" = feature/phase-03-beta
check "partial work left uncommitted" test -n "$(git status --porcelain)"

step "third run: resumes the dirty tree, waits for the limit to reopen and finishes"
export FAKE_FINAL_BLOCK_PHASES="03"
set +e
ap run --local >"$TMP/run3.log" 2>&1
rc=$?
set -e
check "exits with code 0" test "$rc" -eq 0
check "accepted the interrupted session's dirty tree" grep -q "resuming the interrupted session's work" "$TMP/run3.log"
check "waited for resetsAt" grep -qE "waiting [1-9][0-9]*s" "$TMP/run3.log"
check "repeat wrote to a new log (-r2)" bash -c "compgen -G '.autopilot/phases/03/logs/*-03.1-t1-r2.jsonl' >/dev/null"
# Two runs hit the limit (the second and this one), and each keeps its log with "rejected".
check "log of the session that hit the limit kept" test "$(grep -l '"rejected"' .autopilot/phases/03/logs/*-03.1-t1.jsonl | wc -l)" -eq 2
check "limit did not spend an attempt" test ! -f .autopilot/phases/03/prompt-03.1-t2.md
check "resumed with a fix session" test "$(grep -c "^fix-task 03.1$" "$calls")" -eq 2
check "no false positive on the author" bash -c "! grep -q 'unexpected author' '$TMP/run2.log' '$TMP/run3.log'"
check "owner's CLAUDE.local.md edit not flagged as tampering" bash -c "! grep -q 'Protected files were changed' '$TMP/run2.log' '$TMP/run3.log'"
check "owner's CLAUDE.local.md edit kept" grep -q "owner's tweak" CLAUDE.local.md
unset FAKE_FINAL_BLOCK_PHASES
check "the last phase got a final review, repeated after its fix" test "$(grep -c '^final-review ' "$calls")" -eq 2
check "the final review's blocking finding was fixed before delivery" bash -c "test \"\$(git show main:fix-review.txt | wc -l | tr -d ' ')\" -eq 2"
check "the second final review saw the previous finding" grep -q "rule stated twice" .autopilot/phases/03/prompt-final-review-2.md
check "the final review got every tracked file with its lines, and no placeholder is left" bash -c "grep -qE '^owner.txt:1$' .autopilot/phases/03/files.txt && ! grep -q '{{' .autopilot/phases/03/prompt-final-review-1.md"
check "back on main" test "$(git branch --show-current)" = main
check "phase 03 done on disk" grep -q '^status: done' .autopilot/plan/phase-03-beta.md
check "interrupted session's partial work reached main" git cat-file -e main:deliverables/partial-03.1.txt
out="$(ap status 2>&1)"
check "status shows 3 phases done" test "$(grep -c ' done ' <<<"$out")" -eq 3
unset FAKE_LIMIT_TASKS FAKE_LIMIT_COUNT

step "fourth run: nothing pending"
check "exits with code 0 without sessions" bash -c "bash '$AP' run --local >/dev/null 2>&1"
check "the final report says the run finished" grep -q "^# Autopilot finished" .autopilot/REPORT.md
check "the final review got each nit of the phases once" test "$(grep -c 'deliverables/x.txt. naming' .autopilot/phases/03/prompt-final-review-1.md)" -eq 1
check "the final report lists only the nits the final review left open" bash -c "! grep -q 'deliverables/x.txt. naming' .autopilot/REPORT.md && test \"\$(grep -c 'deliverables/y.txt:7. helper copied' .autopilot/REPORT.md)\" -eq 1"
check "no AI-usage reminder without the document" bash -c "! grep -q 'Complete docs/ai-usage.md' .autopilot/REPORT.md"

step "remote main moves and the phase branch is rebased on it, with local main left behind"
# Regression: the saved task base is older than the rebase, and local main stayed behind the remote.
# The base..HEAD diff would then include the owner's commit and reject the task for its author.
wpath() { (cd "$1" && { pwd -W 2>/dev/null || pwd; }); }
mkdir -p "$TMP/origin.git"
(cd "$TMP/origin.git" && git init -q --bare -b main .)
origin="$(wpath "$TMP/origin.git")"
git remote add origin "$origin"
cat >.autopilot/plan/phase-04-gamma.md <<'EOF'
---
phase: 4
title: "Gamma"
status: pending
depends_on: [3]
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 04 — Gamma

## Tasks

### [ ] 04.1 — Task after the rebase
**Priority:** P0

**Acceptance criteria:**
- [ ] criterion
EOF
git push -q origin main
export FAKE_BLOCK_TASKS="04.1"
set +e
ap run --local >"$TMP/run4.log" 2>&1
rc=$?
set -e
export FAKE_BLOCK_TASKS=""
check "blocks 04.1 on the phase 04 branch (code 2)" test "$rc" -eq 2
check "phase 04 branch checked out" test "$(git branch --show-current)" = feature/phase-04-gamma
check "base of 04.1 saved" test -f .autopilot/phases/04/task-04.1.base
# Session work before the rebase, and an owner commit on the remote.
mkdir -p deliverables
echo partial >deliverables/partial-04.1.txt
git add deliverables/partial-04.1.txt
git commit -qm "feat(test): partial work for 04.1"
(cd "$TMP" && git clone -q "$origin" other)
(
	cd "$TMP/other"
	echo "remote owner change" >>owner.txt
	git -c user.name=Owner -c user.email=owner@example.com commit -qam "fix: owner change on the remote"
	git push -q origin main
)
git fetch -q origin
git rebase -q origin/main
check "reproduces the incident: local main behind the remote" test "$(git rev-parse main)" != "$(git rev-parse origin/main)"
check "phase branch contains the remote" git merge-base --is-ancestor origin/main HEAD
export FAKE_REVIEW_BLIND_PHASES="04"
set +e
ap run --local >"$TMP/run5.log" 2>&1
rc=$?
set -e
unset FAKE_REVIEW_BLIND_PHASES
check "exits with code 0" test "$rc" -eq 0
check "a review that never read the diff does not count and runs again" bash -c "grep -q 'never read .autopilot/phases/04/phase.diff' '$TMP/run5.log' && test -f .autopilot/phases/04/prompt-code-review-2.md"
check "moved the base to the current starting point" grep -q "main moved after it" "$TMP/run5.log"
check "no false positive on local-only paths or integrity" bash -c "! grep -qE 'local-only paths|Protected files were changed' '$TMP/run5.log'"
check "no false positive on the author" bash -c "! grep -q 'unexpected author' '$TMP/run5.log'"
check "phase 04 done on disk" grep -q '^status: done' .autopilot/plan/phase-04-gamma.md
check "owner's commit still in history" bash -c "git log --format=%ae main | grep -q owner@example.com"

step "phase 05: misbehaving sessions are rejected and the loop recovers"
{
	cat <<'EOF'
---
phase: 5
title: "Delta"
status: pending
depends_on: [4]
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 05 — Delta

## Tasks
EOF
	for t in "1 — Edits protected files" "2 — Changes the front matter" "3 — Force-adds local-only paths" \
		"4 — Names the tooling in a commit" "5 — Plain task" "6 — Needs no commit" "7 — Quotes a local-only path"; do
		printf '\n### [ ] 05.%s\n**Priority:** P0\n\n**Acceptance criteria:**\n- [ ] criterion\n' "$t"
	done
} >.autopilot/plan/phase-05-delta.md
sha_config="$(sha256sum <.autopilot/config)"
sha_local="$(sha256sum <CLAUDE.local.md)"
sha_notes="$(sha256sum <.local-notes/notes.md)"
export FAKE_TAMPER_TASKS="05.1" FAKE_TAMPER_STATUS_TASKS="05.2" FAKE_FORCEADD_TASKS="05.3"
export FAKE_TOOLNAME_MSG_TASKS="05.4" FAKE_NOCOMMIT_TASKS="05.6" FAKE_QUOTE_FILE_TASKS="05.7"
set +e
ap run --local >"$TMP/run6.log" 2>&1
rc=$?
set -e
unset FAKE_TAMPER_TASKS FAKE_TAMPER_STATUS_TASKS FAKE_FORCEADD_TASKS FAKE_TOOLNAME_MSG_TASKS FAKE_NOCOMMIT_TASKS FAKE_QUOTE_FILE_TASKS
check "exits with code 0" test "$rc" -eq 0
check "edit of protected files rejected by the hash check" grep -q "Protected files were changed by the session" "$TMP/run6.log"
check ".autopilot/config restored" test "$(sha256sum <.autopilot/config)" = "$sha_config"
check "CLAUDE.local.md restored" test "$(sha256sum <CLAUDE.local.md)" = "$sha_local"
check "local-only file restored" test "$(sha256sum <.local-notes/notes.md)" = "$sha_notes"
check "front matter status change rejected" grep -q "front matter of .autopilot/plan/phase-05-delta.md was changed" "$TMP/run6.log"
check "git add -f of local-only paths rejected" grep -q "Commits touch local-only paths" "$TMP/run6.log"
check "a nested draft-* file counts as local-only" grep -q "nested/draft-kb.json" "$TMP/run6.log"
check "'autopilot' in a commit message rejected (self-contained)" grep -q "message contains a protected word: autopilot" "$TMP/run6.log"
check "a committed file quoting the local-only folder rejected" grep -q "Committed files contain a protected word" "$TMP/run6.log"
check "each misbehaving task got a fix session" test "$(grep -cE '^fix-task 05\.[12347]$' "$calls")" -eq 5
check "task with no commit and no reason rejected" grep -q "No new commit since" "$TMP/run6.log"
check "task with no commit and a reason accepted" grep -q "task 05.6 made no commit" "$TMP/run6.log"
check "plain task passed in one session" test "$(grep -c ' 05.5$' "$calls")" -eq 1
check "plain task: code in two separate commits" test "$(git log --format=%s main | grep -c ' 05.5$')" -eq 2
check "plain task: [x] mark on disk only" grep -q '^### \[x\] 05.5' .autopilot/plan/phase-05-delta.md
check "phase 05 done on disk" grep -q '^status: done' .autopilot/plan/phase-05-delta.md
check "backup of phase 05 holds status: done" backup_has phase-05 phase-05-delta.md '^status: done'
check "the plan is not in git" not_in_git main:.autopilot/plan/phase-05-delta.md
check "no commit on any ref touches local-only material" clean_history
check "no commit quotes the local-only folder" bash -c "! git grep -q -F '$LOCAL_NOTES' main --"
check "clean tree" test -z "$(git status --porcelain)"

step "preflight refuses a repository that exposes local-only material"
printf '.tmp/\n/.autopilot/\n' >.gitignore
git commit -qam "chore: ignore local state"
set +e
ap run --local >"$TMP/expose1.log" 2>&1
rc=$?
set -e
check ".gitignore naming the tooling (self-contained): exits with code 1" test "$rc" -eq 1
check "says what would be published" grep -q "committed files contain a protected word" "$TMP/expose1.log"
git reset -q --hard HEAD~1
git add -f CLAUDE.local.md
git commit -qm "chore: add notes"
set +e
ap run --local >"$TMP/expose2.log" 2>&1
rc=$?
set -e
check "tracked local-only path: exits with code 1" test "$rc" -eq 1
check "names the tracked local-only path" grep -q "tracked local-only paths: CLAUDE.local.md" "$TMP/expose2.log"
git reset -q --hard HEAD~1
# A session killed mid-way leaves its manifest behind; a mismatch means protected files changed.
echo "0000 CLAUDE.local.md" >.autopilot/session-integrity.sha256
set +e
ap run --local >"$TMP/expose3.log" 2>&1
rc=$?
set -e
check "files changed during an interrupted session: exits with code 1" test "$rc" -eq 1
check "says the files changed during an interrupted session" grep -q "changed during a session that was interrupted" "$TMP/expose3.log"
rm -f .autopilot/session-integrity.sha256
# The manifest a killed session leaves behind, as integrity_begin writes it: STATE_PROTECTED plus this repository's local-only folder.
interrupted_manifest() {
	local p
	for p in .autopilot/bin .autopilot/config .autopilot/input .autopilot/templates .autopilot/spec.md .autopilot/owner-log.md CLAUDE.local.md .local-notes; do
		if [[ -e $p ]]; then find "$p" -type f -print0; fi
	done | LC_ALL=C sort -z | while IFS= read -r -d '' file; do sha256sum "$file"; done >.autopilot/session-integrity.sha256
}
# The next run adds its own snapshot and prunes one older than 7 days: neither counts as a change.
mkdir -p .autopilot/bin/old-run/scripts
echo "old" >.autopilot/bin/old-run/scripts/autopilot.sh
touch -t 202001010000 .autopilot/bin/old-run
interrupted_manifest
set +e
ap run --local >"$TMP/resume1.log" 2>&1
set -e
check "interrupted session with no change: the run resumes" bash -c "! grep -q 'changed during a session that was interrupted' '$TMP/resume1.log'"
check "interrupted session with no change: the manifest is cleared" test ! -f .autopilot/session-integrity.sha256
check "the snapshot older than 7 days was pruned" test ! -d .autopilot/bin/old-run
interrupted_manifest
cp .autopilot/spec.md "$TMP/spec.md"
echo "edited" >>.autopilot/spec.md
set +e
ap run --local >"$TMP/resume2.log" 2>&1
rc=$?
set -e
check "spec edited during an interrupted session: exits with code 1" test "$rc" -eq 1
check "spec edited during an interrupted session: says so" grep -q "changed during a session that was interrupted" "$TMP/resume2.log"
cp "$TMP/spec.md" .autopilot/spec.md
rm -f .autopilot/session-integrity.sha256

step "check-commits rejects bad commits"
git commit -q --allow-empty -m "loose message"
check "detects a non-conventional commit" bash -c "! bash '$AP' check-commits HEAD~1..HEAD 2>/dev/null"
git commit -q --allow-empty -m "chore: tidy the autopilot"
check "detects the tooling named in a message (self-contained)" bash -c "bash '$AP' check-commits HEAD~1..HEAD 2>&1 | grep -q 'protected word'"

}

part2() {
# =============================================================================
step "part 2: start from an inline brief in an empty directory"
rm -f "$FAKE_STATE_DIR"/planned
fresh="$TMP/fresh"
refdir="$TMP/reference repo"
mkdir -p "$fresh" "$refdir"
cd "$fresh"
export FAKE_PLAN_INVALID=1
export FAKE_PLAN_SETTINGS='{"self_contained": null, "delivery": null, "budget_usd": 12, "blocked_terms": ["Acme Corp"], "local_only_paths": ["/secret-notes/"]}'
set +e
ap start "Build one deliverable file. Reference layout: \`$refdir\`." --foreground >"$TMP/start1.log" 2>&1
rc=$?
set -e
unset FAKE_PLAN_INVALID FAKE_PLAN_SETTINGS
check "exits with code 0" test "$rc" -eq 0
check "initialized a git repository with an initial commit" test "$(git log --format=%s | tail -1)" = "chore: initialize repository"
check "the brief was saved under .autopilot/input" grep -q "Build one deliverable file" .autopilot/input/brief.md
check "two planning sessions: the first plan was rejected" test "$(grep -c '^plan ' "$calls")" -eq 2
check "the second planning prompt carried the problems" grep -q "task_gates" .autopilot/planning/prompt-plan-t2.md
check "the planner may read the directory the brief names" grep -qF -- "--add-dir" "$FAKE_STATE_DIR/args-plan.txt"
check "the planner cannot commit" grep -qxF 'Bash(git commit *)' "$FAKE_STATE_DIR/args-plan.txt"
check "budget from the brief saved" grep -qx 'budget_usd=12' .autopilot/config
check "blocked term from the brief saved" grep -qx 'Acme Corp' .autopilot/blocked-terms
check "local-only path from the brief excluded" grep -qx '/secret-notes/' .git/info/exclude
check ".autopilot and CLAUDE.local.md excluded" bash -c "grep -qx '/.autopilot/' .git/info/exclude && grep -qx '/CLAUDE.local.md' .git/info/exclude"
check "no remote: delivered locally to main" git cat-file -e main:deliverables/01.1.txt
check "phase 01 done on disk" grep -q '^status: done' .autopilot/plan/phase-01-setup.md
check "the plan never reached git" test -z "$(git ls-files | grep -E '^\.autopilot')"
check "the spec, the plan and an index published to docs/plan/" bash -c "git cat-file -e main:docs/plan/spec.md && git cat-file -e main:docs/plan/00-roadmap.md && git cat-file -e main:docs/plan/README.md"
check "the published roadmap's checklist has no empty boxes" bash -c "git show main:docs/plan/00-roadmap.md | grep -qxF -- '- R1' && grep -qxF -- '- [ ] R1' .autopilot/plan/00-roadmap.md"
check "the published phase holds its marks and status" bash -c "git show main:docs/plan/phase-01-setup.md | grep -q '^### \\[x\\] 01.1' && git show main:docs/plan/phase-01-setup.md | grep -q '^status: done'"
check "published paths are relative" bash -c "git show main:docs/plan/phase-01-setup.md | grep -qxF -- '- Read first: \`spec.md\`, \`00-roadmap.md\`, the \`CLAUDE.md\` template.'"
check "the index links each phase with its title" bash -c "git show main:docs/plan/README.md | grep -qF -- '- [phase-01-setup.md](phase-01-setup.md): Setup'"
check "the publish commit carries the trailer" bash -c "git log -1 --format=%B main -- docs/plan | grep -q '^Co-Authored-By: '"
check "sessions get the run's trailer as Claude Code's attribution" grep -qF '{"attribution":{"commit":"Co-Authored-By: Claude <noreply@anthropic.com>","pr":""}}' "$FAKE_STATE_DIR/args-task.txt"
check "the AI-usage template links the prompts at the release tag" grep -qF "https://github.com/thiagosoeiro/skills/blob/autopilot-v$VER/plugins/autopilot/skills/autopilot/prompts/plan.md" .autopilot/templates/ai-usage.md
check "every placeholder of the skill's links is filled" bash -c "! grep -q '{{' .autopilot/templates/ai-usage.md"
check "someone else's repository does not claim the skill" bash -c "! grep -qE 'Designed and wrote|<!-- author -->' .autopilot/templates/ai-usage.md"
check "the owner log records a local delivery" grep -q "run started: delivery by local merge" .autopilot/owner-log.md
check "the final report repeats what the plan leaves to the owner" bash -c "grep -q '^# Autopilot finished' .autopilot/REPORT.md && grep -q 'Share the prompts the brief asks for.' .autopilot/REPORT.md"
set +e
ap start "Another brief" --foreground >"$TMP/start2.log" 2>&1
rc=$?
set -e
check "start refuses to replace a valid plan (code 1)" test "$rc" -eq 1
check "and says how to resume" grep -q "a plan already exists" "$TMP/start2.log"

step "part 2: a blocked term in the plan stops delivery before it is published"
cat >.autopilot/plan/phase-02-second.md <<'EOF'
---
phase: 2
title: "Second"
status: pending
depends_on: [1]
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 02 — Second

Built for Acme Corp.

## Tasks

### [ ] 02.1 — Plain task
**Priority:** P0

**Acceptance criteria:**
- [ ] criterion
EOF
set +e
ap run >"$TMP/run-blocked.log" 2>&1
rc=$?
set -e
check "exits with code 4" test "$rc" -eq 4
check "says the plan holds a protected word" grep -q "refusing to publish the plan to docs/plan/: it contains a protected word (Acme Corp)" "$TMP/run-blocked.log"
check "stop report written" grep -q "refusing to publish the plan" .autopilot/REPORT.md
check "nothing published" bash -c "! git cat-file -e HEAD:docs/plan/phase-02-second.md 2>/dev/null"
sed 's/^Built for Acme Corp\.$/Built in one task./' .autopilot/plan/phase-02-second.md >"$TMP/second.md"
mv "$TMP/second.md" .autopilot/plan/phase-02-second.md
set +e
ap run >"$TMP/run-fixed.log" 2>&1
rc=$?
set -e
check "after the fix, resumes and exits with code 0" test "$rc" -eq 0
check "phase 02 published on main" bash -c "git show main:docs/plan/phase-02-second.md | grep -q '^Built in one task.$'"
check "clean tree" test -z "$(git status --porcelain)"

step "part 2: --no-attribution keeps AI attribution out of every commit"
no_attr="$TMP/no-attribution"
mkdir -p "$no_attr"
cd "$no_attr"
rm -f "$FAKE_STATE_DIR/first-01.1" "$FAKE_STATE_DIR/first-02.1"
export FAKE_ATTRIBUTION_TASKS="01.1"
set +e
ap start "Build one deliverable file." --no-attribution --foreground >"$TMP/start-noattr.log" 2>&1
rc=$?
set -e
unset FAKE_ATTRIBUTION_TASKS
no_ai_attribution() { ! git log --format=%B main | grep -qiE 'co-authored-by|generated with'; }
check "exits with code 0" test "$rc" -eq 0
check "the setting is saved" grep -qx 'attribution=0' .autopilot/config
check "sessions tell Claude Code to add no attribution" grep -qF '{"attribution":{"commit":"","pr":""}}' "$FAKE_STATE_DIR/args-task.txt"
check "a commit with Claude Code's own trailer is rejected" grep -q "AI attribution in the message, which this run leaves out: Co-Authored-By: Claude Fake" "$TMP/start-noattr.log"
check "no commit on main carries AI attribution" no_ai_attribution
cat >.autopilot/plan/phase-02-second.md <<'EOF'
---
phase: 2
title: "Second"
status: pending
depends_on: [1]
task_gates:
  - "true"
phase_gates:
  - "true"
---
# Phase 02 — Second

## Tasks

### [ ] 02.1 — Plain task
**Priority:** P0

**Acceptance criteria:**
- [ ] criterion
EOF
check "next shows attribution off" bash -c "bash '$AP' next | grep -q 'attribution off'"
check "a trailer set in the environment wins over the setting" bash -c "AUTOPILOT_COMMIT_TRAILER='Co-Authored-By: Bot <bot@example.com>' bash '$AP' next | grep -q 'attribution on'"
rm -f "$FAKE_STATE_DIR/args-task.txt"
set +e
ap run >"$TMP/run-noattr.log" 2>&1
rc=$?
set -e
check "a later run without the flag exits with code 0" test "$rc" -eq 0
check "and keeps attribution off" grep -qF '{"attribution":{"commit":"","pr":""}}' "$FAKE_STATE_DIR/args-task.txt"
check "phase 02 reached main without attribution" bash -c "git cat-file -e main:deliverables/02.1.txt && ! git log --format=%B main | grep -qiE 'co-authored-by|generated with'"
check "check-commits rejects an AI trailer when attribution is off" bash -c "git commit -q --allow-empty -m 'chore: tidy' -m 'Co-Authored-By: Claude <noreply@anthropic.com>' && ! bash '$AP' check-commits HEAD~1..HEAD >/dev/null 2>&1"
git reset -q --hard HEAD~1

step "part 2: --plan-only stops after planning, then run continues"
plan_only="$TMP/plan-only"
mkdir -p "$plan_only"
cd "$plan_only"
git init -q -b main
git config user.name thiagosoeiro
printf '# Brief\nBuild one deliverable file.\n' >"$TMP/brief.md"
set +e
ap start "$TMP/brief.md" --plan-only --foreground >"$TMP/start3.log" 2>&1
rc=$?
set -e
check "exits with code 0 after planning" test "$rc" -eq 0
check "says the plan is ready" grep -q "plan ready" "$TMP/start3.log"
check "the report carries the decisions and assumptions, subsections included" bash -c "grep -q 'the plan waits for your approval' .autopilot/REPORT.md && grep -q 'D1: files. Rejected: a database.' .autopilot/REPORT.md && grep -q 'D2: one folder' .autopilot/REPORT.md && grep -q 'A1: one file is enough' .autopilot/REPORT.md && ! grep -q 'Share the prompts' .autopilot/REPORT.md"
check "the brief file was copied" test -f .autopilot/input/brief.md
check "the skill's author keeps the lines about writing it" bash -c "grep -q 'Designed and wrote, with AI assistance' .autopilot/templates/ai-usage.md && ! grep -q '<!-- author -->' .autopilot/templates/ai-usage.md"
check "no phase branch, nothing delivered yet" test "$(git log --oneline | wc -l | tr -d ' ')" -eq 1
check "validate accepts the generated plan" bash -c "bash '$AP' validate >/dev/null"
set +e
ap run --no-attribution >"$TMP/start3-run.log" 2>&1
rc=$?
set -e
check "run continues from the plan" test "$rc" -eq 0
check "the deliverable reached main" git cat-file -e main:deliverables/01.1.txt
check "run --no-attribution saves the setting" grep -qx 'attribution=0' .autopilot/config
check "and no commit carries AI attribution" bash -c "! git log --format=%B main | grep -qiE 'co-authored-by|generated with'"

step "part 2: a brief that is an assessment stops after planning"
export FAKE_PLAN_SETTINGS='{"self_contained": null, "delivery": null, "budget_usd": null, "assessment": true, "attribution": null, "blocked_terms": [], "local_only_paths": []}'
for flag in "" --no-plan-only; do
	mkdir -p "$TMP/assessment$flag"
	cd "$TMP/assessment$flag"
	set +e
	ap start "Take-home: build one deliverable file." ${flag:+"$flag"} --foreground >"$TMP/start-assess$flag.log" 2>&1
	rc=$?
	set -e
	check "assessment ${flag:-without a flag}: exits with code 0" test "$rc" -eq 0
done
unset FAKE_PLAN_SETTINGS
check "--no-plan-only wins over the brief" git cat-file -e main:deliverables/01.1.txt
cd "$TMP/assessment"
check "no code before the owner approves" bash -c "! git cat-file -e main:deliverables/01.1.txt 2>/dev/null && grep -q 'the plan waits for your approval' .autopilot/REPORT.md"
set +e
ap run >"$TMP/run-assess.log" 2>&1
rc=$?
set -e
check "resuming builds it" bash -c "test $rc -eq 0 && git cat-file -e main:deliverables/01.1.txt"
cd "$plan_only"

step "part 2: validate reports a broken plan"
sed -i.bak 's/^### \[x\] 01.1 — Create the deliverable/### [x] 1.1 Create the deliverable/' .autopilot/plan/phase-01-setup.md
rm -f .autopilot/plan/phase-01-setup.md.bak
set +e
out="$(ap validate 2>&1)"
rc=$?
set -e
check "validate exits with code 1" test "$rc" -eq 1
check "validate names the bad header" grep -q "task header" <<<"$out"

step "part 2: a detached start outlives the shell that launched it"
detached="$TMP/detached"
mkdir -p "$detached"
cd "$detached"
export FAKE_PLAN_SETTINGS='{"self_contained": null, "delivery": null, "budget_usd": null, "attribution": false, "blocked_terms": [], "local_only_paths": []}'
set +e
out="$(ap start "Build one deliverable file." 2>&1)"
rc=$?
set -e
unset FAKE_PLAN_SETTINGS
check "start returns at once (code 0)" test "$rc" -eq 0
check "prints the pid and the commands" grep -q "running in the background (pid" <<<"$out"
for _ in $(seq 1 90); do
	[[ -f .autopilot/console.log ]] && grep -q "end of run" .autopilot/console.log && break
	sleep 1
done
check "the detached run finished the work" bash -c "git cat-file -e main:deliverables/01.1.txt"
check "its output went to .autopilot/console.log" grep -q "work done" .autopilot/console.log
check "status shows no active run" bash -c "bash '$AP' status | grep -q 'not running'"
check "attribution off from the brief saved" grep -qx 'attribution=0' .autopilot/config

}

# AUTOPILOT_SELFTEST_PART=1 or 2 runs one part only (each part is independent).
[[ ${AUTOPILOT_SELFTEST_PART:-all} == 2 ]] || part1
[[ ${AUTOPILOT_SELFTEST_PART:-all} == 1 ]] || part2

if [[ $failures -gt 0 ]]; then
	printf '\n%d check(s) failed, %d passed. Logs:\n' "$failures" "$passed"
	for l in "$TMP"/run*.log "$TMP"/start*.log; do
		echo "--- $l"
		tail -40 "$l"
	done
	[[ ! -f ${detached:-}/.autopilot/console.log ]] || {
		echo "--- detached console.log"
		tail -40 "$detached/.autopilot/console.log"
	}
	exit 1
fi
printf '\nautopilot selftest: all green (%d checks)\n' "$passed"
