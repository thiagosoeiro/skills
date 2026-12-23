# Changelog

All notable changes to this repository are recorded here. Versions follow [Semantic Versioning](https://semver.org); each skill is versioned on its own.

## skill-updates 0.3.1 — unreleased

- A catalog entry that cannot read a version now says why: its command is not on the PATH the check runs with, or it ran and printed no version, in which case the catalog may be outdated and the message points to a plugin update or to `current` and `latest` in `~/.claude/skill-updates.json`. Both cases used to read "could not read its installed version".
- A catalog entry's `current` is always the tool's own version command; reading the version from a file in the skill is gone. An installer that left an old file behind would have shown a false update forever with no error. No shipped entry used a file.

## skill-updates 0.3.0 — unreleased

- A marketplace that auto-updates but whose last successful update is over 7 days old, and older than the previous check, is reported under **Check failures** with `claude plugin marketplace update <marketplace>` to see why. Claude Code's background update fails silently when git needs a prompt, so its plugins went stale with nothing reported. A marketplace with no `lastUpdated` is a check failure too.

## skill-updates 0.2.1 — unreleased

- The Composio CLI's installed version is read from `composio --version`. Since 0.6.7 its installer no longer writes `.composio-release-tag` in the skill, so every check reported "could not read its installed version".

## skill-updates 0.2.0 — unreleased

- The hook also gives the report to Claude as session context, with a note to mention it briefly in the first reply and never run its commands unasked. Interfaces that drop a hook's on-screen message, such as Orca's chat, now show the report through Claude. Nothing is sent when there is nothing to report.
- Versions read from registries, release tags, marketplaces and config commands are accepted only as plain version strings (letters, digits, `. + - _`, up to 40 characters); anything else is a check failure and its text is dropped, so a crafted version cannot carry instructions to Claude. Control characters are removed from the whole report. A version a command prints followed by punctuation (`0.6.4,`) is now read without it.

## skill-updates 0.1.0 — unreleased

- First version. A SessionStart hook reports which skills in `~/.claude/skills` and which user-scope plugins have a newer version upstream, each with the command that applies it, plus pinned versions, skills with no update source and checks that failed. It never updates anything. `/skill-updates` runs the check on demand and can propose config entries for unchecked skills, written only after the user approves them.
- Update sources: the user's config (`~/.claude/skill-updates.json`), a declarative catalog of known tools shipped with the plugin (`known-tools.json`: Composio CLI, graphify, Browser Use), the `npx skills` lock (folder hash against the git tree on GitHub), a uv tool or pip package named like the skill (against PyPI, respecting pins and range constraints), and a git clone. Plugins are compared with their marketplace, read from Claude Code's own clone after a non-interactive `git fetch`, so private and non-GitHub marketplaces work; unversioned plugins are compared by commit.
- Checks again when the day changes, when something installed changes, or an hour after a check that could not reach a source; otherwise the last report is shown at once. A 40-second budget, a lock between sessions (taken over when stale), one line when offline, GitHub's rate limit named, corrupt or old-format files reported without stopping the rest.

## autopilot 0.3.1 — unreleased

- The final report lists only the nits still open, each once. Every review now gets the earlier nits and lists again the ones that still hold; the final review does it for the whole run. Before, the report added up the nits of every review: one real run listed 19, of which 6 were still open.
- `docs/ai-usage.md` no longer says the final review already ran: the document is written before the reviews of the last phase, and now says so.
- The published roadmap shows its "Minimum complete submission" as a plain list. Nothing marked its checkboxes, so a finished project looked unfinished in `docs/plan/`.

## autopilot 0.3.0 — unreleased

- The reviews get the phase's diff as a file (`.autopilot/phases/NN/phase.diff`), and so does the session that writes the pull request. Before, they ran `git diff` themselves, and a user hook that rewrites commands (such as rtk's) put it outside the read-only allowlist: every review of a run approved its phase without seeing the change. A review that never read the file now has no verdict and runs again.
- Design rules shared by the planner, the tasks and the reviews (`prompts/design-rules.md`): one home per business rule, use cases apart from the entry point and behind small interfaces, each validation in its place. A `Trade-off:` comment no longer excuses a rule written twice.
- A review can block on design, not only on behaviour: a business rule with a second home, a use case in the entry point, a dependency that points the wrong way. Code that contradicts an assumption of the roadmap blocks too, until the code or the assumption is corrected.
- A final review of the whole repository runs before the last delivery, with the same fix loop.
- A brief that is an assessment (a take-home, a coding challenge) stops after planning, with the decisions, the rejected options and the assumptions in `.autopilot/REPORT.md`. `--no-plan-only` skips the stop; `--plan-only` writes the same report.
- The report of a finished run lists every nit the reviews left open.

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
