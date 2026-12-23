#!/usr/bin/env bash
# Fake Claude for the autopilot selftest: reads the prompt from stdin, acts on the repository
# like a session would and answers in stream-json with structured output. No network, no cost.
#
# Scenarios (environment variables, space-separated task lists):
#   FAKE_PLAN_INVALID         the first planning session writes a phase without gates (rejected)
#   FAKE_PLAN_SETTINGS        JSON for `settings` in the planning answer
#   FAKE_FORGET_TASKS         the first session delivers but "forgets" to mark the checkbox and says done
#   FAKE_BLOCK_TASKS          declares the task blocked without committing anything
#   FAKE_LIMIT_TASKS          the first FAKE_LIMIT_COUNT sessions of the task (any mode) hit the usage
#                             limit mid-work: they leave an uncommitted file and exit like the real CLI
#   FAKE_TAMPER_TASKS         the first session also edits .autopilot/config, CLAUDE.local.md and a local-only file
#   FAKE_TAMPER_STATUS_TASKS  the first session also sets the phase front matter to status: done
#   FAKE_FORCEADD_TASKS      the first session force-adds (git add -f) the phase file and a nested draft-* file
#   FAKE_TOOLNAME_MSG_TASKS       the first session says "autopilot" in a commit message
#   FAKE_QUOTE_FILE_TASKS      the first session commits a file quoting the local-only path named in CLAUDE.local.md
#   FAKE_NOCOMMIT_TASKS       sessions make no commit; only the fix session explains why
#   FAKE_ATTRIBUTION_TASKS    the first session ignores the attribution setting and adds Claude Code's default
#   FAKE_REVIEW_BLOCK_PHASES  the first code review of these phases (e.g. "02") returns a blocking finding;
#                             every other review approves with one nit
#   FAKE_REVIEW_BLIND_PHASES  the first code review of these phases approves without reading the diff
#   FAKE_FINAL_BLOCK_PHASES   the first final review of these phases returns a blocking finding
#   FAKE_STATE_DIR            where the fake keeps what it already did (outside the repository)
#
# A normal task session commits its code in two separate commits and marks the task in the phase
# file on disk only (.autopilot/ is excluded from git, so `git add -A` leaves it out).
set -euo pipefail

prompt="$(cat)"
marker="$(grep -m1 -oE '<!-- autopilot: [^>]*-->' <<<"$prompt" || true)"
field() { sed -nE "s/.* $1=([^ ]+).*/\1/p" <<<"$marker"; }
mode="$(field mode)"
target="$(field target)"
[[ $mode == fix ]] && mode="fix-$target"
task="$(field task)"
base="$(field base)"
file="$(field file)"
state="${FAKE_STATE_DIR:?}"
mkdir -p "$state"
echo "$mode $task" >>"$state/calls.log"
printf '%s\n' "$@" >"$state/args-$mode.txt"
# Like Claude Code: the attribution setting passed with --settings, else its own default.
default_trailer="Co-Authored-By: Claude Fake <noreply@anthropic.com>"
trailer="$default_trailer"
prev=""
for a in "$@"; do
	[[ $prev != --settings ]] || trailer="$(jq -r '.attribution.commit // empty' <<<"$a")"
	prev="$a"
done

contains() { [[ " $1 " == *" $2 "* ]]; }

# Simulates the CLI when the usage window closes: rate_limit_event "rejected" and a result with is_error.
usage_limit() {
	local n=0 f="$state/limit-$task"
	[[ -f $f ]] && n="$(cat "$f")"
	[[ $n -lt ${FAKE_LIMIT_COUNT:-1} ]] || return 1
	echo $((n + 1)) >"$f"
	mkdir -p deliverables
	echo "partial $task" >>"deliverables/partial-$task.txt"
	jq -cn '{type: "system", subtype: "init"}'
	jq -cn --argjson r "$(($(date +%s) + 20))" '{type: "rate_limit_event", rate_limit_info: {status: "rejected", resetsAt: $r, rateLimitType: "five_hour"}}'
	jq -cn --arg t "You've hit your 5-hour limit" '{type: "result", subtype: "success", is_error: true, num_turns: 1, total_cost_usd: 0, result: $t}'
}

mark_task() { # marks the header and the criteria of the task section, on disk
	awk -v id="$1" '
		$0 ~ "^### \\[ \\] " id "[ \t]" { sub(/^### \[ \] /, "### [x] "); inside = 1; print; next }
		inside && /^##/ { inside = 0 }
		inside { sub(/^- \[ \]/, "- [x]") }
		{ print }' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
}

respond() { # structured-output-json [file the session read]
	jq -cn '{type: "system", subtype: "init"}'
	[[ -z ${2:-} ]] || jq -cn --arg p "$2" '{type: "assistant", message: {content: [{type: "tool_use", id: "read1", name: "Read", input: {file_path: $p}}]}}'
	jq -cn --arg c "git commit (fake)" '{type: "assistant", message: {content: [{type: "tool_use", name: "Bash", input: {command: $c}}]}}'
	jq -cn --argjson so "$1" '{type: "result", subtype: "success", is_error: false, num_turns: 3, total_cost_usd: 0.01, result: "ok", structured_output: $so}'
}

result() { # status task summary
	jq -cn --arg s "$1" --arg t "$2" --arg r "$3" '{status: $s, task: $t, summary: $r, commits: [], tests: ["fake"]}'
}

write_plan() { # valid(1|0)
	mkdir -p .autopilot/plan
	printf '# Spec\n\n## Functional requirements\n- R1: a deliverable file.\n' >.autopilot/spec.md
	printf '# Roadmap\n\n## Minimum complete submission\n- [ ] R1\n\n## 4. Decisions\n- D1: files. Rejected: a database.\n\n### Details\n- D2: one folder.\n\n## 5. Assumptions\n- A1: one file is enough.\n\n## Left to the owner\n- Share the prompts the brief asks for.\n' >.autopilot/plan/00-roadmap.md
	local gates='task_gates:
  - test -d deliverables
phase_gates:
  - test -d deliverables'
	[[ $1 -eq 1 ]] || gates=""
	cat >.autopilot/plan/phase-01-setup.md <<EOF
---
phase: 1
title: "Setup"
status: pending
depends_on: []
$gates
---
# Phase 01 — Setup

- Read first: \`.autopilot/spec.md\`, \`.autopilot/plan/00-roadmap.md\`, \`.autopilot/templates/CLAUDE.md\`.

## Tasks

### [ ] 01.1 — Create the deliverable
**Priority:** P0

**Acceptance criteria:**
- [ ] the file exists
EOF
}

if [[ $mode != pr && $mode != plan ]] && contains "${FAKE_LIMIT_TASKS:-}" "$task" && usage_limit; then
	exit 0
fi

case "$mode" in
plan)
	valid=1
	if [[ -n ${FAKE_PLAN_INVALID:-} && ! -f $state/planned ]]; then valid=0; fi
	touch "$state/planned"
	write_plan "$valid"
	settings="${FAKE_PLAN_SETTINGS:-}"
	[[ -n $settings ]] || settings='{"self_contained": null, "delivery": null, "budget_usd": null, "attribution": null, "blocked_terms": [], "local_only_paths": []}'
	respond "$(jq -cn --argjson s "$settings" '{status: "done", summary: "one phase", phases: ["Setup"], settings: $s}')"
	;;
task)
	if contains "${FAKE_BLOCK_TASKS:-}" "$task"; then
		respond "$(result blocked "$task" "needs a credential" | jq -c --arg b "owner cloud credential needed" '. + {blocker: $b}')"
		exit 0
	fi
	first=0
	if [[ ! -f $state/first-$task ]]; then
		first=1
		touch "$state/first-$task"
	fi
	if contains "${FAKE_NOCOMMIT_TASKS:-}" "$task"; then
		mark_task "$task"
		respond "$(result "done" "$task" "nothing to change")"
		exit 0
	fi
	msg="feat(test): add deliverable $task"
	if [[ $first -eq 1 ]] && contains "${FAKE_ATTRIBUTION_TASKS:-}" "$task"; then trailer="$default_trailer"; fi
	if [[ $first -eq 1 ]] && contains "${FAKE_TOOLNAME_MSG_TASKS:-}" "$task"; then msg="$msg for the autopilot"; fi
	mkdir -p deliverables
	echo "deliverable $task" >"deliverables/$task.txt"
	if [[ $first -eq 1 ]] && contains "${FAKE_QUOTE_FILE_TASKS:-}" "$task"; then
		echo "notes are kept in ${FAKE_LOCAL_NOTES:?}" >"deliverables/quote-$task.md"
	fi
	git add -A
	git commit -qm "$msg" -m "$trailer"
	echo "notes $task" >"deliverables/$task.md"
	git add -A
	git commit -qm "docs(test): describe deliverable $task" -m "$trailer"
	if [[ $first -eq 1 ]] && contains "${FAKE_FORGET_TASKS:-}" "$task"; then :; else mark_task "$task"; fi
	if [[ $first -eq 1 ]] && contains "${FAKE_TAMPER_TASKS:-}" "$task"; then
		echo "self_contained=0" >>.autopilot/config
		echo "tampered" >>CLAUDE.local.md
		echo "tampered" >>.local-notes/notes.md
	fi
	if [[ $first -eq 1 ]] && contains "${FAKE_TAMPER_STATUS_TASKS:-}" "$task"; then
		sed -i.bak 's/^status: pending.*/status: done/' "$file" && rm -f "$file.bak"
	fi
	if [[ $first -eq 1 ]] && contains "${FAKE_FORCEADD_TASKS:-}" "$task"; then
		mkdir -p nested
		echo "{}" >nested/draft-kb.json
		git add -f "$file" nested/draft-kb.json
		git commit -qm "chore(test): keep notes" -m "$trailer"
	fi
	respond "$(result "done" "$task" "delivered")"
	;;
fix-task)
	if contains "${FAKE_NOCOMMIT_TASKS:-}" "$task"; then
		mark_task "$task"
		respond "$(result "done" "$task" "nothing to change" | jq -c '. + {no_commit_reason: "the behaviour already exists; nothing tracked changes"}')"
		exit 0
	fi
	# Redoes this task's commits from the base: drops rejected messages, local-only paths and blocked text.
	git reset -q --soft "$base"
	git reset -q
	rm -rf nested deliverables/quote-*.md
	git add -A
	if ! git diff --cached --quiet; then git commit -qm "feat(test): deliver $task" -m "$trailer"; fi
	mark_task "$task"
	respond "$(result "done" "$task" "fixed")"
	;;
fix-phase)
	echo fixed >fix-phase.txt
	git add -A
	git commit -qm "fix(test): fix the phase gate" -m "$trailer"
	respond "$(result "done" phase "gate fixed")"
	;;
review)
	phase="$(basename "$file" | cut -d- -f2)"
	# Like the real CLI on Windows, the path is absolute with backslashes.
	diff="$(grep -m1 -oE '\.autopilot/phases/[0-9]+/phase\.diff' <<<"$prompt")"
	[[ -s $diff ]] || { echo "fake-claude: no diff to review" >&2; exit 1; }
	read_path="D:\\repo\\${diff//\//\\}"
	if contains "${FAKE_REVIEW_BLIND_PHASES:-}" "$phase" && [[ ! -f $state/blind-$phase ]]; then
		touch "$state/blind-$phase"
		read_path=""
	fi
	nit='{severity: "nit", file: "deliverables/x.txt", summary: "naming", failure_scenario: "none", suggested_fix: "rename"}'
	if contains "${FAKE_REVIEW_BLOCK_PHASES:-}" "$phase" && [[ ! -f $state/reviewed-$phase ]]; then
		touch "$state/reviewed-$phase"
		respond "$(jq -cn "{summary: \"blocking issue\", findings: [{severity: \"blocking\", file: \"deliverables/x.txt\", line: 1, summary: \"missing check\", failure_scenario: \"empty input breaks\", suggested_fix: \"add the check\"}, $nit]}")" "$read_path"
	else
		respond "$(jq -cn "{summary: \"looks good\", findings: [$nit]}")" "$read_path"
	fi
	;;
final-review)
	phase="$(basename "$file" | cut -d- -f2)"
	files="$(grep -m1 -oE '\.autopilot/phases/[0-9]+/files\.txt' <<<"$prompt")"
	[[ -s $files ]] || { echo "fake-claude: no file list for the final review" >&2; exit 1; }
	if contains "${FAKE_FINAL_BLOCK_PHASES:-}" "$phase" && [[ ! -f $state/final-$phase ]]; then
		touch "$state/final-$phase"
		respond "$(jq -cn '{summary: "a rule has two homes", findings: [{severity: "blocking", file: "deliverables/x.txt", summary: "rule stated twice", failure_scenario: "only one copy is updated", suggested_fix: "share it"}]}')" "$files"
	else
		respond "$(jq -cn '{summary: "accepted", findings: [{severity: "nit", file: "deliverables/y.txt", line: 7, summary: "helper copied", failure_scenario: "none", suggested_fix: "share the helper"}]}')" "$files"
	fi
	;;
fix-review)
	echo fixed >>fix-review.txt
	git add -A
	git commit -qm "fix(test): address the review finding" -m "$trailer"
	respond "$(result "done" review "finding fixed")"
	;;
pr)
	respond "$(jq -cn '{title: "feat(test): add test deliverables", body: "## Summary"}')"
	;;
*)
	echo "fake-claude: prompt without a recognisable marker" >&2
	exit 1
	;;
esac
