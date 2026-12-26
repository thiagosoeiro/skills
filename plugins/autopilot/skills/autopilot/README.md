# /autopilot

**Give it a brief. Get back reviewed, tested, merged pull requests, one phase at a time.**

```text
/autopilot ~/Downloads/payments-api-spec.pdf
```

`/autopilot` reads the brief, writes a spec and a phased plan, then works through it with one fresh Claude Code session per task. A plain bash script checks each session's result before it moves on: commits, tests, gates, checkboxes, local-only paths and file integrity. Before every pull request, a read-only reviewer goes over the whole phase. It runs in the background, survives usage limits and crashes, and stops at a budget you set.

- [Quick start](#quick-start)
- [Why this one](#why-this-one)
- [How it compares](#how-it-compares)
- [Real runs](#real-runs)
- [How it works](#how-it-works)
- [Briefs](#briefs)
- [Commands and flags](#commands-and-flags)
- [Local-only files](#local-only-files)
- [When it stops](#when-it-stops)
- [Requirements](#requirements)
- [Limits](#limits)

## Quick start

```text
/plugin marketplace add thiagosoeiro/skills
/plugin install autopilot@thiagosoeiro
```

Open Claude Code in an empty folder (or an existing repository) and hand it a brief:

```text
/autopilot:autopilot ~/Downloads/booking-api-requirements.docx
```

Plugin skills are namespaced, so the plugin's command is `/autopilot:autopilot`. If you copy the skill folder into `~/.claude/skills/autopilot` instead (see [Requirements](#requirements)), the command is plain `/autopilot`. That shorter form is used below.

The skill starts the loop in the background and returns right away. Follow it with `tail -f .autopilot/console.log` or `/autopilot --status`. When it finishes, `main` holds the work, merged one reviewed phase at a time.

## Why this one

Most "Claude in a loop" tools share one weakness: **the model decides when it is done.** It writes the code, runs the tests if it remembers to, and reports success. `/autopilot` turns that around. Every session ends by *claiming* a result, and a deterministic script then *verifies* it.

**1. The model never grades its own work.** After every session the script checks, with code:
- the branch and the history: nothing rewritten below the task's base, and no stray branch switches;
- a clean working tree, and at least one commit, or a stated reason for having none;
- Conventional Commits on every message, and the expected author;
- the task's checkbox and every acceptance criterion marked in the plan;
- the task gates (your `make check`, `npm run check`, whatever the plan names), run again by the script;
- no local-only path committed, and no blocked term written into anything tracked;
- the integrity of its own files, hashed before and after the session and restored if touched.

A session that says "done" and fails any of these gets a fix session with the exact failure list, up to 3 attempts.

**2. Zero-context sessions.** Each task runs in a new `claude -p` process that starts empty and exits when the task ends. Nothing carries over in a growing context window, so there is no context rot and no drift from repeated summaries. Continuity lives where engineers keep it: in git, in the plan, and in short structured notes from earlier sessions.

**3. A plan before any code.** One planning session turns the brief into `spec.md`, with requirements numbered `R1…`, and a phased plan. Each task has a deliverable and acceptance criteria you can check. The planner first writes down the *minimum complete submission* and runs every part through a KISS/YAGNI filter. The filter cuts features, not structure: the plan also follows a short set of [design rules](prompts/design-rules.md), such as one home per business rule and use cases kept apart from HTTP. Whatever it cuts goes to a "deferred" list in the README with its reason, so scope is never added or dropped without a record. Phase 1 always sets up the conventions (`CLAUDE.md`, linter, formatter) and a single check command, so the gates work from the first task. When the brief is an **assessment** (a take-home, a coding challenge), the run stops here: `REPORT.md` shows each decision with the options it rejected, and nothing is built until you resume, because you are the one who will have to defend them.

**4. A code review before every pull request.** Once a phase is green, a **read-only** session reviews the whole diff against the spec, the plan's acceptance criteria and your `CLAUDE.md`. It looks for correctness, data integrity, design, missing tests and security issues, and reports each finding with a concrete failure scenario. The script hands it the diff as a file and discards the verdict of a review that never read it. A *blocking* finding sends the work back to a fix session, then the gates and the review run again. Before the last delivery, a **final review** reads the whole repository, because a rule written in phase 1 and written again in phase 3 shows in neither diff alone. Nits never block, but the final report lists them all, and "no findings" is a valid answer.

**5. Sessions cannot change their own rules.** The planner cannot commit. Task sessions cannot push, merge, rebase, switch branches, `git add -f` or call `gh`. If a session edits the loop's config, the brief, `CLAUDE.local.md` or a local-only file, a hash check catches it and the file is restored. Plan state (`status:`, `pr:`) belongs to the script alone.

**6. Local-only files stay local.** Whatever your `.git/info/exclude` lists counts as local-only. It can never be committed, and the sessions are denied read and write access to it. If your `CLAUDE.local.md` mentions a folder outside the repository, nothing tracked may quote that path. `--self-contained` goes further: the delivered repository references only what it contains, with no "autopilot", plan or loop internals in commits, files or PR text. It also writes no AI-usage document: if the brief asks for one, the plan leaves it to you and the final report reminds you. Details in [Local-only files](#local-only-files).

**7. Built for unattended runs.**
- Usage limit: it waits for the exact reset time, and the wait does not count as an attempt.
- Crash or reboot mid-task: run it again and it resumes the half-done work.
- Disk filling up: it prunes Docker caches first.
- Budget: a dollar cap, US$ 25 by default, checked before every session.
- Platforms: Windows (Git Bash), macOS (not checked by CI) and Linux. The run is detached, so closing Claude Code does not stop it.

**8. A clear reason for every stop.** Each stop has an exit code and a `.autopilot/REPORT.md` that says what happened and how to resume. A blocker only you can solve is code 2, such as a paid account or a business decision. Code 3 means attempts ran out, 4 delivery failed, 5 the budget is spent and 6 the disk is full.

## How it compares

The neighbours below are good tools, each built for a different spot. The tables come from their source and docs as of 26 December 2026; none of them was run for this, and several change quickly (corrections welcome). How to read the cells:

- ✅ the tool's own code, or the platform it runs on, does it by default.
- **optional**: it is there, behind a flag, a setting or a template.
- **prompted**: the model is asked to do it, and no code checks that it did.
- ❌ not found in the source or the docs, or ruled out by them. "Not found" is not proof that it is missing.

### Loops you start and leave running

| | `/autopilot` | Ralph loop (`while :; do claude -p …`) | [`ralph-loop`](https://github.com/anthropics/claude-plugins-official/tree/main/plugins/ralph-loop) plugin (was `ralph-wiggum`) | [Continuous Claude](https://github.com/AnandChowdhary/continuous-claude) | [ralphex](https://github.com/umputun/ralphex) | [ralph-starter](https://github.com/rubenmarcus/ralph-starter) |
|---|---|---|---|---|---|---|
| Fresh context per unit of work | ✅ per task | ✅ per iteration | ❌ one session, re-fed by a hook | ✅ per iteration | ✅ per task | ✅ per iteration |
| Plan written before coding, with acceptance criteria | ✅ | your `PROMPT.md` / plan file | your prompt | your prompt | ✅ plan file, yours or drafted with `--plan`; criteria not enforced | plan from the spec or the model; criteria optional |
| Who decides the work is done | **the script**, by checks | the model | the model (completion promise) or an iteration cap | CI and reviews for each merge; the model or a limit for the project | the model; the binary refuses while plan boxes are open | the model or the plan's checkboxes, vetoed by failed checks |
| Gates re-run outside the session | ✅ every task and phase | ❌ | ❌ | CI on the PR | prompted: [the agent runs them](https://github.com/umputun/ralphex/blob/e8b5920abd0234fc280961eba0e84014e1a27452/pkg/config/defaults/prompts/task.txt#L35-L37) | partly: lint and build; [tests are left out in the default auto mode](https://github.com/rubenmarcus/ralph-starter/blob/ee9c7946c386bb9cecc4001a052e29ffa53f8f9a/src/loop/executor.ts#L568-L574) |
| Code review before merge | ✅ read-only session; blocking findings loop back | ❌ | ❌ | optional: a reviewer session that edits the code itself | ✅ several review agents, plus Codex if installed; findings loop back | optional: a model call on the diff; errors loop back |
| Tamper checks on its own rules and state | ✅ hash + restore | ❌ | ❌ | ❌ | ❌ | ❌ |
| Local-only paths and blocked terms | ✅ exclude-driven, deny rules, self-contained mode | ❌ | ❌ | ❌ | ❌ | ❌ |
| Branch → PR → CI → merge | ✅ per phase (or local merge) | ❌ | ❌ | ✅ per iteration | branch only | optional: branch and PR; no CI wait or merge |
| Waits out usage limits | ✅ until the reset time | ❌ | ❌ | partly: a reset time it can parse, else 5 minutes | optional: a fixed wait (`--wait`) | ❌ stops |
| Spend cap | ✅ US$ 25 by default, checked before every session | ❌ | iterations only | optional: `--max-cost`, checked between iterations | iterations only | optional: `--max-cost`, on an estimated cost |
| Picks up after a crash | ✅ resumes the half-done task | start it again | ❌ | start it again; the notes file remains | ✅ re-run it: first unticked task | start it again; the plan's checkboxes remain |
| Isolation | ❌ no container; auto permission mode with deny rules | yours to add | ❌ your session | optional worktree | optional worktree or Docker | worktrees in parallel modes only |
| Parallel work | ❌ one task at a time | ❌ | ❌ | by hand, one worktree per terminal | several plans, one worktree each | optional: parallel tasks, or agents competing on one task |
| Agents | Claude Code | any | Claude Code | Claude Code, Codex | Claude Code, Codex; others through wrappers | Claude Code, Codex, Cursor, OpenCode and more |
| Takes work from | a brief: PDF, DOCX, Markdown or text | your prompt | your prompt | your prompt | a Markdown plan | a prompt, file or URL, GitHub, Linear, Notion, Figma |
| Form and licence | Claude Code plugin or bash script, MIT | a shell one-liner | Claude Code plugin, Apache-2.0 | bash CLI, MIT | Go CLI with a web dashboard, MIT | Node CLI, MIT |

### Orchestrators, toolkits and trackers

| | `/autopilot` | [Claude Code workflows](https://code.claude.com/docs/en/workflows) | [Maestro](https://github.com/RunMaestro/Maestro) (Auto Run) | [Sandcastle](https://github.com/mattpocock/sandcastle) | [Cyrus](https://github.com/cyrusagents/cyrus) | [Symphony](https://github.com/openai/symphony) (OpenAI) | [shiploop](https://github.com/anshss/shiploop) (anshss) | [Task Master](https://github.com/eyaltoledano/claude-task-master) |
|---|---|---|---|---|---|---|---|---|
| Fresh context per unit of work | ✅ per task | ✅ per agent | ✅ per task or per document | ✅ per iteration | per issue; follow-ups resume the session | per run on an issue, up to 20 turns | ✅ per work item | ✅ per iteration in `loop` |
| Plan written before coding, with acceptance criteria | ✅ | you script it | a checklist, yours or from its wizard; criteria not enforced | ❌ planner templates only pick issues | criteria come from the issue | prompted: the agent writes them in the ticket | ✅ a written proposal is required for each item | ✅ (PRD → tasks) |
| Who decides the work is done | **the script**, by checks | your script, from what its agents report | the model ticks the box | the model (completion marker) | the model | the ticket's state, moved by the model and by you | the worker reports; scripts check its PR | you, or the model in `loop` |
| Gates re-run outside the session | ✅ every task and phase | ❌ the script has no shell; an agent must run them | prompted | optional: your code can run them in the sandbox | prompted | prompted | optional: CI in auto-merge mode, a command after the merge | prompted |
| Code review before merge | ✅ read-only session; blocking findings loop back | you script it | optional: yours in the app, or an agent set off by a new PR | optional: 2 of 5 templates; the reviewer edits the code | prompted self-review; your PR comments go back to the agent | prompted: your approval in the tracker | yours, on the PR | ❌ |
| Tamper checks on its own rules and state | ✅ hash + restore | ❌ | ❌ | partly: git config and hooks are read-only in local containers | ❌ | ❌ | ❌ | ❌ |
| Local-only paths and blocked terms | ✅ exclude-driven, deny rules, self-contained mode | ❌ | ❌ | ❌ | ❌ | ❌ | partly: refuses untracked files the worker did not name | ❌ |
| Branch → PR → CI → merge | ✅ per phase (or local merge) | you script it, through agents | optional: worktree branch and PR; no CI wait or merge | branch and local merge | branch by code, PR prompted; CI fixes optional; you merge | prompted: the agent opens the PR and merges it after your approval | branch and PR; you merge (auto-merge optional) | optional: branch and commits |
| Waits out usage limits | ✅ until the reset time | ✅ in an interactive session, twice per run; not with `claude -p` | ✅ in the desktop app: resends until it goes through | ❌ stops | ❌ reports it | ❌ general retries only | ❌ | ❌ |
| Spend cap | ✅ US$ 25 by default, checked before every session | ❌ up to 1,000 agents per run | ❌ | optional: per iteration, Claude only | ❌ | ❌ | ❌ | iterations only |
| Picks up after a crash | ✅ resumes the half-done task | relaunch it from the resumed session; finished agents are usually reused | after a confirmed quit; a crash is not documented | by hand, from the session id | the session is kept; continue it from the issue | polls the tracker again and reuses the workspace | the worktree is kept; you dispatch again | the task status is kept |
| Isolation | ❌ no container; auto permission mode with deny rules | optional worktree per agent | optional worktree; full permissions | ✅ Docker, Podman, OS or cloud sandboxes | ✅ worktree per issue, tool allowlist | ✅ directory per issue, Codex sandbox | ✅ worktree per item | optional: Docker (`loop --sandbox`) |
| Parallel work | ❌ one task at a time | ✅ up to 16 agents at once by default | ✅ many agents; one task at a time within a run | ✅ from your code | ✅ one session per issue | ✅ 10 issues by default | partly: one worktree per item, but its docs disagree on parallel dispatch | ❌ |
| Agents | Claude Code | Claude Code | Claude Code, Codex, OpenCode and 4 more | Claude Code, Codex, Cursor, Copilot and 3 more | Claude Code, Codex, Cursor, Gemini, OpenCode | Codex | Claude Code | many editors through MCP; `loop` runs Claude Code |
| Takes work from | a brief: PDF, DOCX, Markdown or text | your prompt or a saved script | Markdown checklists, goals, schedules, GitHub events | your prompt or code; GitHub Issues, Beads | Linear, GitHub, GitLab, Slack, Plane, Zulip | Linear, GitHub, Jira, Asana, GitLab | a ticket file | a PRD |
| Form and licence | Claude Code plugin or bash script, MIT | built into Claude Code, proprietary | desktop app and CLI, AGPL-3.0 | TypeScript library and CLI, MIT | self-hosted service, Apache-2.0; paid hosting | spec and Elixir prototype, Apache-2.0 | Claude Code plugin, Apache-2.0 | CLI and MCP server, MIT with Commons Clause |

Two names to keep apart: Maestro has a feature of its own called Symphony, unrelated to OpenAI's, and [`claude-shiploop`](https://github.com/BechsteinDigital/claude-shiploop) is a different project from shiploop.

**Where the others are better:**
- A **Ralph loop** is ten lines you fully understand, and works with any agent.
- **`ralph-loop`** keeps working memory inside one session, which helps exploratory work where nobody can write the acceptance criteria up front.
- **Continuous Claude** fits an existing repository with an endless stream of small improvements better than a phased plan does.
- **ralphex** has the deeper review: several specialised agents and a second vendor's model. You can also pause it and edit the plan mid-run.
- **ralph-starter** starts from where the spec already lives, such as Figma, Notion or Linear.
- **Claude Code workflows** need no install and suit wide parallel work: audits, migrations, research.
- **Maestro** is the one to pick for supervising many agents and repositories from one app.
- **Sandcastle** gives you real sandboxes and the pieces to build your own pipeline in TypeScript.
- **Cyrus** works where the team already does: it takes the issue, reports back on it and answers comments on the PR.
- **Symphony** keeps a whole ticket queue moving in parallel, if you use Codex and accept a prototype.
- **shiploop** handles a product spread over several repositories, with you at the terminal steering the workers.
- **Task Master** is the better fit when **you** drive each task interactively in your editor.

`/autopilot` aims at a narrower case: a scoped piece of work you would hand to a senior engineer and expect back finished, reviewed and merged. If you need parallel work, a container or an agent other than Claude Code, pick one of the others.

## Real runs

**A Go + PostgreSQL REST service**, built by the predecessor of this script with the same verification loop but before the code review step existed:
- 7 phases, 23 tasks, 31 sessions, **US$ 17.66** in total;
- about 9 hours of wall-clock time overnight. The machine went down mid-task once, and the run resumed the half-done work with one command;
- the result: a layered Go service with integration tests against a real database, exact money arithmetic, idempotent writes, a coverage gate of 90% or more, Docker with a one-command start, ADRs and an OpenAPI description;
- 8 merged pull requests; the loop waits for CI to go green before every merge.

More runs will be added here as they finish, with their numbers.

## How it works

```text
brief ──► planning session ──► spec.md + plan/ ──► validate (by code; a bad plan goes back to the planner)
                                                        │
          ┌──────────────────────── for each phase ◄────┘
          │   branch feature/phase-NN-…
          │   for each task:   fresh session → commits + checkbox → verify (by code) → task gates
          │                    └─ any failure → fix session with the exact failure list (3 attempts)
          │   phase gates ─► read-only code review ─► blocking findings → fix → gates → review again
          │   last phase only: final review of the whole repository, with the same fix loop
          │   commit a copy of spec.md + plan/ to docs/plan/ (unless self-contained)
          │   push ─► PR ─► wait for CI (red → fix session) ─► merge (or a local merge without a remote)
          └──────────────────────────────────────────────────────────────────────────────► next phase
```

Everything the loop keeps lives in `.autopilot/`, which git never sees:

| Path | What |
|---|---|
| `input/` | the brief, as given |
| `spec.md` | the normalized requirements (`R1…`, `N1…`) |
| `plan/00-roadmap.md` | scope, decisions, assumptions, definition of done |
| `plan/phase-NN-*.md` | one file per phase: tasks, acceptance criteria, gates |
| `phases/NN/` | prompts, session logs (JSONL), gate logs, review reports, notes |
| `console.log`, `autopilot.log` | what the background run printed; the loop's own log |
| `REPORT.md` | why the last run stopped and how to resume; for a plan, its decisions; for a finished run, the open nits |
| `config` | the settings of this run |

The plan is also backed up outside the repository after every task (`~/.autopilot-backups/<repo>`).

Unless the run is self-contained, the repository gets its own copy: when a phase is delivered, the loop commits `spec.md` and every plan file to `docs/plan/`, with an index and with the paths between them made relative, so a reviewer can read how the work was planned and which criteria each task met. The planner is told the copy is public. Before committing, the copy is checked against the blocked terms, and a hit stops the run (code 4) instead of publishing it. To turn self-contained mode on in a project that already has `docs/plan/`, remove the folder first; otherwise the preflight refuses the repository for naming the tooling.

The same goes for `docs/ai-usage.md`: unless the run is self-contained, the last phase writes it from a template, with a README section that links it. It says how the loop built the project, links every prompt at the release tag, and gives the owner's role: the settings chosen, each stop for an owner decision (the loop logs both in `.autopilot/owner-log.md`) and, when the repository's owner wrote the skill, that too. A run that delivers everything writes `.autopilot/REPORT.md` with what is left to you, such as adding to that document what you check after the run.

## Briefs

A brief can be the requirements themselves, or a short note that points to them and sets a few options in plain words. The planner reads every file the brief names.

```text
/autopilot ~/Downloads/inventory-service-spec.pdf
/autopilot ~/Downloads/booking-api-requirements.docx
/autopilot ~/Desktop/brief.md
/autopilot "Build a URL shortener: Go REST API with PostgreSQL, React (TypeScript) frontend. Create
short links with optional expiry, redirect, count visits. Validate input, unit and integration tests,
README with setup and API examples, Docker."
```

A brief with settings:

```markdown
# Goal
Implement the requirements in `~/Downloads/requirements.pdf`.

- Language: Python 3.12. Libraries: FastAPI, SQLAlchemy, pytest.
- Store every timestamp in UTC.
- Keep the tooling out of the delivered repository (self-contained).
- Never commit `notes/` or anything that mentions Acme.
```

The planner turns those last lines into settings: self-contained on, `notes/` local-only, and "Acme" a blocked term. Flags on the command line win over the brief.

## Commands and flags

| In Claude Code | What it does |
|---|---|
| `/autopilot <brief> [flags]` | plan, then run in the background |
| `/autopilot --status` | the run state, the phases with their tasks, and the cost so far |
| `/autopilot --resume [flags]` | continue after a stop (or after `--plan-only`) |
| `/autopilot --stop` | stop after the current step; `--resume` picks up from there |

| Flag | Default | Meaning |
|---|---|---|
| `--budget USD` | 25 | total spend cap for the run, checked before every session (`0` = no cap) |
| `--self-contained` / `--no-self-contained` | off | the delivered repository references only what it contains (the spec and plan are not published to `docs/plan/`) |
| `--local` | local only if there is no remote | merge each phase locally instead of push → PR → CI → merge |
| `--plan-only` / `--no-plan-only` | stops only for an assessment | stop after planning so you can read and edit the plan |
| `--exclude PATTERN` | | one more local-only path (gitignore syntax), repeatable |
| `--block-term TERM` | | a term nothing tracked may contain, repeatable |
| `--no-attribution` | off | no AI co-author trailer on any commit and no footer on pull requests; also a flag of `--resume` |
| `--model M`, `--effort E` | your defaults | model and effort of the sessions |
| `--no-merge` | | open the PR, wait for CI, and stop for a human review |
| `--skip-p1` | | cut tasks the plan marked `P1` (nice to have) |

Without Claude Code, the same script works from any terminal: `bash <skill>/scripts/autopilot.sh start <brief>`, then `run`, `status`, `next` (a dry run that shows the next prompt), `validate` and `stop`. Run it with `help` for every option and environment variable.

**Several GitHub accounts?** When the remote's owner is logged in to `gh`, the loop uses that account's token, whatever account is active; otherwise it uses the active one. `next` shows which. Set `AUTOPILOT_GH_ACCOUNT=owner` to require the owner's token and to refuse to start when your git identity belongs to a different account, or set it to a login to use that account.

**Attribution.** `AUTOPILOT_COMMIT_TRAILER` and `AUTOPILOT_PR_FOOTER` govern every commit and pull request of the run, the sessions' included: the loop passes the trailer to Claude Code as its attribution setting and rejects a commit that carries any other AI attribution when the trailer is empty. Set either to an empty value, or use `--no-attribution` (or say so in the brief) for none. A value set in the environment wins over the flag.

## Local-only files

| What | Rule |
|---|---|
| Everything in `.git/info/exclude`, plus `.autopilot/` and `CLAUDE.local.md` | never committed (checked on every task and again before every push); the sessions are denied read and write access |
| `CLAUDE.local.md` | read by the sessions (Claude Code loads it), read-only (hash check); absolute paths it names outside the repository must never appear in tracked files, commit messages or PRs |
| `--block-term` terms, and those the brief names | must never appear in tracked files, commit messages or PRs |
| `--self-contained` | adds "autopilot" (and wording about the loop's plan and state) to the blocked terms, so the repository documents the project rather than the tool that built it; the spec and plan are not published to `docs/plan/`, and no AI-usage document is written (a disclosure the brief asks for is left to you) |

Local-only paths go in `.git/info/exclude`, not `.gitignore`: they belong to your machine, not to the project, so they do not belong in a file the project commits.

## When it stops

| Code | Meaning | What to do |
|---|---|---|
| 0 | all requested phases done, or the plan waits for your approval | `REPORT.md` says which; read `main`, or `--resume` |
| 1 | a precondition failed (dirty tree, missing tool…) | the message names it |
| 2 | a session declared a blocker only you can solve | `REPORT.md`, fix, `--resume` |
| 3 | attempts exhausted on a task, gate or review | `REPORT.md`, fix by hand or edit the plan, `--resume` |
| 4 | push, PR, CI or merge failed | `REPORT.md`, `--resume` |
| 5 | budget reached | `--resume --budget <more>` |
| 6 | disk below the minimum | free space, `--resume` |

## Requirements

- [Claude Code](https://code.claude.com) logged in, plus `git`, `jq` and bash 4.4 or newer. macOS: `brew install bash coreutils jq`. Windows: Git Bash.
- `gh` logged in, only for pull requests. Without a remote, every phase merges locally.
- Docker only if the project's gates need it.

To install without the plugin system, copy the folder:

```bash
git clone https://github.com/thiagosoeiro/skills
cp -R skills/plugins/autopilot/skills/autopilot ~/.claude/skills/autopilot
```

## Limits

- **It costs money.** A small project runs from a few dollars to about US$ 20. The budget cap counts the cost Claude Code reports and is checked before every session, so the last session can go past it.
- **It follows the brief.** Product judgment it cannot make becomes a recorded assumption in the roadmap and the README. Read those first.
- **Checks prove what they check.** The gates and the review raise the floor a long way, but they are not a substitute for reading the result. `--no-merge` keeps a human on every PR.
- **Interactive UI work** is verified by tests and builds. A session may also drive a browser, but only if your own Claude Code setup gives it one.
- **Sessions inherit your user-level Claude Code setup.** That includes your global `CLAUDE.md`, skills, hooks and permissions, just like any `claude` you start yourself. MCP servers are switched off. If your setup lets Claude drive a logged-in browser or reach accounts, the sessions can too.

## Testing the skill itself

```bash
bash tests/selftest.sh
```

The selftest runs the whole loop in temporary repositories against a fake Claude. It covers planning, every rejection path, resumes, usage limits, rebases, the local-only guards and the detached start. It needs no network and costs nothing. CI runs it on Ubuntu, together with shellcheck; macOS is not checked by CI (see [ADR 0001](../../../../docs/adr/0001-macos-out-of-ci.md)).
