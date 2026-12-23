# AI usage

<!-- Template for docs/ai-usage.md, written in the last phase when self-contained mode is off. Keep the fixed
text as it is; replace every <...> with what really happened, then delete these comments. Every sentence must
be true and checkable in the repository, its history or its CI; where there is nothing real to say, write
"none". Never list the protected words, personal details or private links.
The owner's settings and every stop for an owner decision are in the run log (.autopilot/owner-log.md).
The README gets a short section that links this document:

## How this was built
Built with [autopilot]({{SKILL_URL}}), a Claude Code skill by [{{SKILL_AUTHOR}}](https://github.com/{{SKILL_AUTHOR}}) that turns a brief into reviewed, tested, merged pull requests. How it was done, with every prompt: [docs/ai-usage.md](docs/ai-usage.md).
-->

<One paragraph: what the brief allowed or asked about AI, and that this document shows how the code was produced and every prompt used.>

## How it was built
This repository was built by [autopilot]({{SKILL_URL}}), a Claude Code skill by [{{SKILL_AUTHOR}}](https://github.com/{{SKILL_AUTHOR}}): give it a brief, get back reviewed, tested, merged pull requests. It is a deterministic loop of zero-context Claude Code sessions in which every claim the agent makes is verified by code, not taken on its word.

- **A plan before any code.** The brief became a numbered spec and a phased plan with acceptance criteria per task, published in [`docs/plan/`](plan/).
- **One task per session.** Each task ran in a fresh session with no memory of the others; continuity lived in git and in the plan.
- **Verified by the loop, not by the model.** After every task the loop itself ran <the check command>, checked that the commits exist, the tree is clean and every acceptance criterion is marked, and rejected the task otherwise.
- **Reviewed before it lands.** A read-only code review of each phase's diff comes before its delivery, and blocking findings go back to a fix session. A final review of the whole repository is the last check before the last delivery. Both reviews of the last phase come after this document, so it cannot report their results.
- **Delivered like a team would.** <N phases: N pull requests merged after green CI, or N local merges.>
- **Private material stays private.** Local notes, the loop's state and protected words can never reach a commit, a file or a pull request.

## Tooling
- **Coding agent:** <Claude Code and the model, as far as the history shows it.>
- **Driver:** [autopilot {{SKILL_VERSION}}]({{SKILL_TREE}}), as above.
- **Checks that are not the model:** <linters, formatters, tests, coverage gates and CI; link the workflow file.>

## Workflow
1. **Planning.** <How the brief became the spec (requirement ids) and the phases, and where the plan's decisions reached the code and docs (ADRs, README assumptions, `CLAUDE.md`).>
2. **One task per session.** <What continuity looked like here: commits, their bodies, the plan's checkboxes.>
3. **Verification outside the model.** <The task and phase gates this repository used.>
4. **Code review per phase.** <What happened to blocking findings, if any.>
5. **Delivery.** <How each phase reached `main`, with an example branch. Only what really happened.>

## Prompts
- **Initial prompt:** <the brief, quoted, with personal or private details removed.>
- **Per-task prompt:** <its shape, with one real example, abridged, with the loop's own paths replaced by descriptions.>
- **All prompt templates**, at the version that built this repository: [planning]({{SKILL_BLOB}}/prompts/plan.md), [task]({{SKILL_BLOB}}/prompts/task.md), [code review]({{SKILL_BLOB}}/prompts/review.md), [final review]({{SKILL_BLOB}}/prompts/final-review.md), [fix]({{SKILL_BLOB}}/prompts/fix.md) and [pull request]({{SKILL_BLOB}}/prompts/pr.md). The loop fills their placeholders before each session.

## What the review caught
- <One or two real findings: the defect, the failing scenario, the fix and its regression test. Write "none" if none.>

## Human role
- **Designed and wrote, with AI assistance, the [autopilot]({{SKILL_URL}}) skill that built this repository:** the workflow (spec → phased plan → one zero-context session per task → verification by code → per-phase review → delivery), every prompt the loop sends, and the guards that keep private material out of the repository. <!-- author -->
- **Set the engineering standard.** The rules in [`CLAUDE.md`](../CLAUDE.md) start from the skill's template, which the owner wrote: <three or four rules this repository visibly follows, each with where to see it>. <!-- author -->
- **Framed the run:** provided the brief and the repository, and chose the settings: <delivery and budget from the run log; protected words are counted, never listed>.
- **Made the calls only a person could make:** <each stop for an owner decision in the run log and what changed after it, or "the loop never needed one">.
- <The owner's own commits during the run (no agent trailer), if any, and what they did. Otherwise delete this line.>
- **Owns the result:** the commits are authored under the owner's account, which delivers to `main`.
- <"No code was written by hand: apart from <...>, every commit carries the agent's co-author trailer." Only if the history proves it; otherwise delete this line.>

## Limits
- <What the AI did not verify, or what was verified only by tests (for example the UI by unit tests, not by hand).>
