<!-- autopilot: mode=pr task=- file={{PHASE_FILE}} -->
# Pull request text for branch {{BRANCH}}

**Read-only**, non-interactive session: do not change any file. Your job is to write the title and body of the pull request for branch `{{BRANCH}}` against `{{BASE_BRANCH}}`.

## Sources
Read, Grep and Glob are enough for this job; shell commands may be denied.
- `{{PHASE_FILE}}` (internal context, never cite it): the goal, what was delivered and what is out of scope.
- The commits:
{{PHASE_COMMITS}}
- The diff: `{{DIFF}}`, with the list of changed files at the top. Read it with the Read tool, in ranges when it is long.
- The structured notes in `{{NOTES}}` (JSONL): decisions, assumptions and tests.
- New or changed ADRs in `docs/adr/`.
- The result of the final checks:
{{GATES_REPORT}}

## Audience and wording
The PR must read like an ordinary engineering pull request written by the team. Do not mention a loop, sessions, phases, phase files, task ids or local-only paths ({{LOCAL_ONLY_PATHS}}). The plan appears only as the documents in `docs/plan/`, when a commit updates them. {{BLOCKED_RULE}} Text that breaks this is discarded and replaced with a plain fallback.

## Format
- **Title:** Conventional Commits, `<type>(<scope>): <short lowercase description>`.
- **Body:** Markdown, in this order:
  1. `## Summary`: a paragraph on what the change delivers, with relative links to the ADRs.
  2. `### Changes`: bullets citing real files and components.
  3. `### Decisions and trade-offs`: each decision with the discarded alternative and why, and the ADR link.
  4. `### Assumptions`: only if there are any; reviewers should check them.
  5. `### Validation`: the checks above plus the tests in the notes, with real numbers. Do not invent numbers.
  6. `### Out of scope`.
- Do not include an attribution footer: it is added for you.
- Write only what is in the code and the commits. If the notes and the code disagree, the code wins.
