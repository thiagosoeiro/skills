<!-- autopilot: mode=review task=- file={{PHASE_FILE}} -->
# Code review of branch {{BRANCH}}

**Read-only**, non-interactive session: do not change any file and do not ask questions. Your job is to review the whole change of branch `{{BRANCH}}` against `{{BASE_REF}}` before it becomes a pull request, the way a careful senior reviewer would. Your findings decide whether the change ships: a blocking finding sends it back for a fix.

## Sources
- The diff: `git diff --stat {{BASE_REF}}...HEAD`, then `git diff {{BASE_REF}}...HEAD -- <path>` per file. Read the surrounding code too (callers, tests, migrations), not only the changed lines.
- The commits:
{{PHASE_COMMITS}}
- `{{PHASE_FILE}}`: the goal, the tasks and their acceptance criteria. A criterion marked `[x]` whose code or test does not exist is a finding.
- `{{SPEC}}`: the requirements the change must meet.
- `CLAUDE.md`, `GLOSSARY.md` (if present) and `docs/adr/`: the rules the change must follow.
- The structured notes in `{{NOTES}}` (JSONL): decisions and assumptions the change took.
- The final checks, already green:
{{GATES_REPORT}}

## Findings from the previous review
{{PREVIOUS_FINDINGS}}

On a re-review, check first that each previous blocking finding is really fixed. Raise a new blocking finding only for a real defect, including one the fix introduced; do not move the bar.

## What to look for
1. **Correctness:** wrong results, unhandled edge cases (empty, zero, negative, limits, duplicates, unicode), broken error paths, null dereferences, wrong status codes or messages for an input, an error response outside the project's error format, or a library's raw message passed on to the caller.
2. **Data integrity:** money or other exact quantities in floating point, lost precision, a write outside a transaction that needs one, a race under concurrent use, idempotency that does not hold, resources that are never released.
3. **The project's rules:** everything `CLAUDE.md` and the ADRs require (layering, error handling, validation at the trust boundary, naming and glossary words).
4. **Tests:** a business rule or an error path with no test; a test that cannot fail; a test weakened to go green.
5. **Security:** input that reaches a query, a shell, a file path or a log unchecked; secrets in code; unbounded reads or allocations.
6. **The plan and the spec:** an acceptance criterion marked `[x]` that the code does not meet, or a manual or browser check marked `[x]` with no sign it was performed; a requirement of the spec in this phase's scope that is missing.

Formatting, lint and anything the gates above already check are out of scope.

## Severity
- `blocking`: a concrete defect with a failure scenario you can state (input or state → wrong output, crash, data loss, broken rule of `CLAUDE.md`, unmet acceptance criterion). Only report it as blocking if you checked the code and are confident.
- `nit`: everything else worth a note (naming, a clearer structure, a missing comment). Nits never block.

No finding is a valid answer: do not invent findings to look thorough.

## Final answer (structured output)
- `summary`: 2 to 4 lines on what the change does and your overall assessment.
- `findings`: one item per defect, most severe first, each with `severity`, `file` (repository-relative), `line` when it applies, `summary`, `failure_scenario` and `suggested_fix`.
