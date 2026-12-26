# Glossary

The words the skills in this repository use, so the code, the prompts and the docs say the same thing.

## Autopilot

**Brief**:
What the user hands over: the requirements themselves, or a note that points to them and states settings in plain words.
_Avoid_: prompt, input, request

**Spec**:
The requirements normalized from the brief into numbered, testable items, kept in `.autopilot/spec.md`. The loop reads the spec, never the brief.
_Avoid_: requirements doc, PRD

**Plan**:
The roadmap plus the phase files that turn the spec into ordered, verifiable work.
_Avoid_: backlog, todo list

**Phase**:
A slice of the plan that becomes one branch and one pull request and leaves the project working.
_Avoid_: milestone, sprint, epic

**Task**:
A unit of a phase small enough for one session to finish, test and commit, with a deliverable and acceptance criteria.
_Avoid_: ticket, step, story

**Acceptance criterion**:
A checkable statement a task must satisfy before it counts as done.
_Avoid_: requirement (that word belongs to the spec)

**Gate**:
A command whose exit code decides whether a task or a phase may proceed.
_Avoid_: check (too loose), test (a gate may run more than tests)

**Session**:
One `claude -p` process that starts with zero context, does one job and exits.
_Avoid_: agent, iteration, run

**Run**:
One invocation of the loop, from start until it finishes or stops.
_Avoid_: session, job

**Fix session**:
A session opened with the exact list of what the verification rejected, to repair it.
_Avoid_: retry (a retry repeats; a fix session gets the failures)

**Code review**:
A read-only session that reviews a whole phase's diff before its pull request. Its blocking findings send the work back to a fix session.
_Avoid_: audit, QA

**Final review**:
A read-only session that reviews the whole repository, not one diff, before the last delivery. It sees what a **Code review** cannot, such as a rule written in one phase and written again in another.
_Avoid_: acceptance, sign-off

**Nit**:
A review finding that does not block the delivery. The report of a finished run lists every one for the owner.
_Avoid_: warning, suggestion

**Design rules**:
The structural rules the planner, the tasks and both reviews share: one home per business rule, use cases apart from the entry point, each validation in its place.
_Avoid_: best practices, architecture guidelines

**Assessment**:
A brief whose result will be judged as a sample of the owner's engineering, such as a take-home. The run stops after planning so the owner approves the decisions they will defend.
_Avoid_: test, challenge

**Blocked term**:
A string that nothing tracked, no commit message and no pull request may contain.
_Avoid_: secret (secrets are a different problem)

**Blocker**:
An impediment only the owner can remove, such as a credential, a paid or irreversible action, or a business decision. It stops the run with code 2.
_Avoid_: error, failure

**Delivery**:
Getting a finished phase into the base branch, either through push, pull request, CI and merge, or through a local merge.
_Avoid_: deploy, release

**Local-only path**:
A path that must never be committed: everything `.git/info/exclude` lists, plus `.autopilot/` and `CLAUDE.local.md`.
_Avoid_: ignored file (a `.gitignore` entry is shared with the project; a local-only path is not)

**Protected file**:
A local file no session may change: the spec, the settings, the brief, the snapshots, the owner log and `CLAUDE.local.md`.
_Avoid_: local-only path (a local-only path must not be committed; a protected file must not be edited)

**Pristine copy**:
The copy of the protected files taken when a run starts, from which they are restored after a session changes them.
_Avoid_: backup

**Snapshot**:
The copy of the skill a run executes from, so that nothing changes the code in the middle of the run.
_Avoid_: bin, build

**Published plan**:
The copy of the spec and plan committed to `docs/plan/` with each delivery, so a reviewer can read what the project was built from. Not made in self-contained mode.
_Avoid_: plan export, docs copy

**Attribution**:
The lines that credit the AI on commits (the trailer) and on pull requests (the footer). The owner sets them; empty means none anywhere in the run, whoever makes the commit.
_Avoid_: signature, co-author line

**Self-contained**:
A mode in which the delivered repository references only what it contains: no mention of the loop, its plan or its state in anything tracked, and no AI-usage document. An AI disclosure the brief asks for is left to the owner.
_Avoid_: hidden mode

## Skill updates

**Update source**:
Where an installed skill or plugin gets its newer versions from, and what the check compares it against: the user's config, the **Catalog**, the `npx skills` lock, a uv tool, a pip package, a git clone or a plugin marketplace.
_Avoid_: origin, upstream, provider

**Pin**:
A version fixed by the installer's own record, such as a uv receipt's `==1.0.8`. A pinned skill is reported, never offered an update.
_Avoid_: lock (the `npx skills` lock records where a skill came from, not a fixed version)

**Catalog**:
The list of known tools shipped inside the plugin, telling where each one's installed and latest versions are read and how its skill is refreshed. Declarative: it names files, commands and registries, and runs no shell.
_Avoid_: registry (that word is for PyPI, npm and GitHub releases), database

**Catalog drift**:
A tool has changed how it records or reports its version, so its **Catalog** entry can no longer read it. It shows on every machine until a new plugin version ships with the entry fixed.
_Avoid_: broken install (that is a problem on one machine; drift is a problem in the catalog)

**Stalled auto-update**:
A marketplace set to auto-update whose last successful update is older than the threshold, though Claude Code has been started since. Its plugins go stale without a word, so the **Report** lists it as a check failure.
_Avoid_: stale marketplace (staleness is a plugin's state; here the update mechanism itself has stopped)

**Report**:
What the check finds: updates available, each **Pin** with a newer release, skills with no **Update source**, and check failures. Shown to the user at session start and also given to the agent as context, so it reaches the user even where the interface hides the first. Empty when there is nothing to say.
_Avoid_: notification, alert

## Repository

**Comparison refresh**:
Reading again, every quarter, the tools that autopilot's README is compared with, and correcting the tables, their date and the recorded commits together. An issue asks for it; nothing changes the tables on its own.
_Avoid_: comparison review (a review judges a phase's code), update
