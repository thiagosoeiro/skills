---
name: autopilot
description: Turn a brief (a PDF, DOCX, Markdown or text file, or the requirements pasted inline) into a finished project built phase by phase by a deterministic loop of zero-context Claude Code sessions, each verified by code (tests, gates, code review, commit and local-only path guards) before it merges. Use when the user runs /autopilot, or asks to build a whole project, a requirements document or a spec end to end, autonomously or overnight. Also resumes, reports on or stops a run.
argument-hint: "<brief file or text> [--self-contained] [--local] [--budget USD] [--plan-only | --no-plan-only] [--exclude PATTERN] [--block-term TERM] | --resume | --status | --stop"
disable-model-invocation: true
allowed-tools: Bash, Read, Write
---

# /autopilot

You are the launcher. The work itself is done by `scripts/autopilot.sh`, a deterministic loop that plans once and then runs one zero-context `claude -p` session per task, verifying every claim by code. Do not plan, write code or review here: start the loop, report how to follow it, and stop.

The script is `${CLAUDE_SKILL_DIR}/scripts/autopilot.sh`. Run it with `bash`, from the **target directory**: the current working directory, unless the user named another one (then `cd` there first). Arguments received: `$ARGUMENTS`

## 1. Pick the command

| The user gave | Run |
|---|---|
| `--status`, or asked how the run is going | `bash "${CLAUDE_SKILL_DIR}/scripts/autopilot.sh" status`, then show the last 30 lines of `.autopilot/console.log`. If `.autopilot/REPORT.md` says the plan waits for approval, show its decisions, each with the options it rejected, and ask whether to resume or change something |
| `--stop` | `bash "${CLAUDE_SKILL_DIR}/scripts/autopilot.sh" stop` |
| `--resume` (with optional run flags such as `--budget 40`) | `bash "${CLAUDE_SKILL_DIR}/scripts/autopilot.sh" run --detach <flags>` |
| a brief | section 2 |
| nothing | ask for the brief: a file path, or the requirements as text |

## 2. Start from a brief

1. **The brief.** If the first argument is the path of an existing file, pass that path as is (quoted). Otherwise the text is the brief: write it verbatim with the Write tool to `.autopilot/input/brief.md` in the target directory, and pass that path. Never summarize or rewrite a brief: the planner reads the original.
2. **The flags** the user gave go through unchanged: `--self-contained`, `--no-self-contained`, `--local`, `--budget USD`, `--no-attribution`, `--plan-only`, `--no-plan-only`, `--exclude PATTERN`, `--block-term TERM`, `--model M`, `--effort E`, `--no-merge`, `--skip-p1`.
3. **Run:**
   ```bash
   bash "${CLAUDE_SKILL_DIR}/scripts/autopilot.sh" start "<brief path>" <flags>
   ```
   It prepares the repository (an empty directory becomes a git repository with an initial commit), saves the brief and the settings in `.autopilot/` (excluded from git) and starts the loop **in the background**, so it outlives this session. It prints the pid and the commands to follow it.
4. **If it fails**, show the error line as it came. The usual causes are fixed by the user, not by you: no `claude`, `jq` or `gh` on PATH; `git user.email` unset; a dirty working tree; an existing plan (then offer `--resume`, or deleting `.autopilot/` to start over); `gh` not logged in while the repository has a GitHub remote (offer `--local`).

## 3. Report, then stop

Tell the user, briefly:
- that the run is going in the background, with its pid;
- how to follow it: `tail -f .autopilot/console.log`, `/autopilot --status`, `/autopilot --stop`, `/autopilot --resume`;
- what happens next: one planning session writes `.autopilot/spec.md` and `.autopilot/plan/`; then each phase gets a branch, its tasks, the gates, a read-only code review and a pull request (or a local merge when there is no remote), with a final review of the whole repository before the last one; the run stops at the budget (US$ 25 unless set) or when every phase is done;
- that a brief for an assessment (a take-home, a coding challenge) stops after planning: `.autopilot/REPORT.md` then holds the decisions to approve, and `--resume` continues;
- that `.autopilot/REPORT.md` explains any stop, and lists the reviews' open nits when the run finishes (exit code 2 = a blocker only they can solve, 3 = attempts exhausted, 4 = delivery, 5 = budget, 6 = disk).

Do not poll the run or wait for it unless the user asks. The loop is designed to run without you.
