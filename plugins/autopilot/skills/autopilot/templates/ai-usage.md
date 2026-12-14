# AI usage

<!-- Template: used only when the brief asks how AI was used or to share the prompts. Replace every <...>
placeholder with what really happened, then delete this comment. Every sentence must be true and checkable
in the repository or its history: never claim a review, a check or a pull request that did not happen.
In self-contained mode, describe the tooling generically ("an AI coding agent driven by a scripted loop")
and name no tool, file or path of the loop. -->

## Tooling
- <The coding agent and model, and what drove it: one sentence each.>
- <Anything else that wrote or checked code (linters, CI, a browser driven by the agent).>

## Workflow
1. **Planning.** <How the requirements became a written spec and a phased plan, with acceptance criteria per task. Link the copy in [`docs/plan/`](plan/) unless self-contained mode is on.>
2. **One task per session.** <Each task ran in a fresh session with no memory of earlier ones; continuity lived in git and the plan.>
3. **Verification outside the model.** <What was re-checked by code after every task: tests, the check command, commits, acceptance criteria.>
4. **Code review per phase.** <A read-only review of each phase's diff before it landed, and what happened to blocking findings.>
5. **Delivery.** <How each phase reached `main`: pull request and CI, or a local merge. Only what really happened.>

## Prompts
- **Initial prompt:** <the requirements as given, quoted or linked; any personal or private detail removed.>
- **Per-task prompt:** <the shape every task prompt followed (mission, context to read, rules, gates, the definition of done), with one real example, abridged.>
- **Review and fix prompts:** <what the reviewer was asked to look for, and how findings came back as a fix task.>

## What the review caught
- <One or two real findings: the defect, the failing scenario, the fix and its regression test. Write "none" if none.>

## Human role
- <What the person did: wrote the rules and conventions the agent followed, set the priorities, read and approved the result. Only what really happened.>

## Limits
- <What the AI did not verify, or what was verified only by tests (for example the UI by unit tests, not by hand).>
