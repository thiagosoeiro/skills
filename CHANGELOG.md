# Changelog

All notable changes to this repository are recorded here. Versions follow [Semantic Versioning](https://semver.org); each skill is versioned on its own.

## skill-updates 0.1.0 — unreleased

- First version. A SessionStart hook checks, at most once a day, every skill in `~/.claude/skills` and every user-scope plugin against its update source: `npx skills` (folder hash against the git tree on GitHub), a uv tool or pip package named like the skill (against PyPI), a plugin marketplace without auto-update (against the version on its default branch, read from Claude Code's own git clone after a `git fetch`, so private marketplaces work with the user's git credentials), or commands in `~/.claude/skill-updates.json`. The report lists updates with the command to apply each, pinned versions, skills with no update source, and checks that failed. It never updates anything. `/skill-updates` runs the check on demand.

## autopilot 0.2.0 — unreleased

- macOS is no longer checked by CI: the macOS runner queue took 5 to 75 minutes for a 2.5-minute selftest. macOS stays supported and its code paths stay in place (see `docs/adr/0001-macos-out-of-ci.md`).
- Attribution covers every commit of the run: sessions get the commit trailer as Claude Code's attribution setting, so an empty `AUTOPILOT_COMMIT_TRAILER` no longer lets Claude Code add its own `Co-Authored-By` line, and a custom trailer is no longer doubled. With the trailer empty, a commit carrying AI attribution is rejected and sent to a fix session. `--no-attribution` (on `start` and `run`, saved for later runs) or the brief turns the trailer and the PR footer off; a value set in the environment still wins.
- A run interrupted mid-session (`autopilot stop`, Ctrl+C, SIGTERM) resumes without deleting `.autopilot/session-integrity.sha256` by hand: the check of the interrupted session ignores the per-run snapshots in `.autopilot/bin/`, which the next run adds and prunes itself. Editing any other protected file still stops the run.
- Pull requests use the `gh` token of the remote's owner whenever that account is logged in to `gh`, so a different active account no longer stops delivery. `next` shows the account. `AUTOPILOT_GH_ACCOUNT=owner` still makes a mismatched git identity an error.
- Every stop with code 2 to 6 writes `.autopilot/REPORT.md`, including delivery, budget, disk and exhausted gates or reviews, which wrote none before.
- Code review: a user flow that cannot be completed, or needs a failed attempt first, is blocking; a test that only asserts a restriction imposed on the user no longer counts as proof that the restriction is right.
- Without `--self-contained`, every delivered repository gets `docs/ai-usage.md` and a README section that link the skill: fixed text on how the loop works, every prompt linked at the release tag, and a Human role section with the owner's settings and decisions (from `.autopilot/owner-log.md`) and, when the owner wrote the skill, that too. With the flag there is no AI-usage document; a disclosure the brief asks for is left to the owner. A run that delivers everything writes `.autopilot/REPORT.md` with what is left to the owner.
- The spec and plan are published: when a phase is delivered, the loop commits a copy to `docs/plan/` with an index and relative paths. Self-contained mode keeps them local; a blocked term in the copy stops the run with code 4.
- Planner defaults: a user interface gets an end-to-end test per main flow, run by a phase gate and CI; static paths answer errors in the API's format; a single-page app's HTML entry page is sent with `Cache-Control: no-cache`.

## autopilot 0.1.0 — 2026-12-14

- First public version, generalized from a loop proven on a Go + PostgreSQL service.
- Planning session: brief (PDF, DOCX, Markdown, text or inline) → `spec.md` + phased plan, validated by code and sent back to the planner when invalid.
- Task loop with zero-context sessions, independent verification, fix sessions, phase gates, read-only code review before each PR, PR → CI → merge or local merge.
- Local-only paths driven by `.git/info/exclude`: commit guards, session deny rules, integrity hashes, blocked terms (from `CLAUDE.local.md`, `--block-term` and the brief) and `--self-contained`.
- Engineering defaults for the planner: decisions weighed against the brief's stated priorities, one-command Docker environment, HTTP errors as Problem Details (RFC 9457), and an AI-usage document from a template when the brief asks for one.
- Detached runs on Windows (Git Bash), macOS and Linux; budget cap; usage-limit waits; resumable after crashes.
