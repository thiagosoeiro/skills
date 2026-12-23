<!-- autopilot: mode=final-review task=- file={{PHASE_FILE}} -->
# Final review of the whole repository

**Read-only**, non-interactive session: do not change any file and do not ask questions. Every phase was built and reviewed one diff at a time. You read the finished repository as a whole, the way a skeptical senior engineer would before accepting it: someone who did not build it, will question its author about it, and will have to change it later. Look for what a review of one diff cannot see. Your findings decide whether the last delivery ships: a blocking finding sends it back for a fix.

## Sources
Read, Grep and Glob are enough for this job; shell commands may be denied.
- `{{FILES}}`: every tracked file with its number of lines. Read it first, with the Read tool: the loop checks that you did and discards a review that did not. Then read the code itself, starting from the domain and the use cases.
- `{{SPEC}}`: the requirements, and the evaluation criteria if the brief states them.
- `{{ROADMAP}}`: the decisions (D) and assumptions (A).
- `CLAUDE.md`, `GLOSSARY.md` (if present), `README.md` and `docs/adr/`.
- The final checks, already green:
{{GATES_REPORT}}

## Findings of the earlier reviews
{{PREVIOUS_FINDINGS}}

On a re-review, check first that each previous blocking finding is really fixed. Raise a new blocking finding only for a real defect, including one the fix introduced; do not move the bar. Judge each previous nit again too, against the code as it is now: list in `findings` every one that still holds, once even if it was reported several times, and leave out the ones that are fixed. The owner gets your list, not the earlier ones.

## What to look for
1. **Every business rule and its homes.** List the business rules the spec and the domain state. For each one, search the whole repository (queries, controllers, services, jobs, UI) for every place that decides it, and check the copies against the design rules:
{{DESIGN_RULES}}
2. **Admitted compromises.** Search for `Trade-off:` and for words such as "restated", "duplicated", "same as", "keep in sync". Judge each one on its merits: a comment that explains a defect does not remove it.
3. **Claims.** What comments, ADRs and the README say about the code ("the single home of", "tests assert the two agree", "backed by a constraint") must be true. Check the code and the tests.
4. **Structure.** Which way the dependencies point, what the entry point knows, where the use cases live. A structure that departs from the design rules needs a decision in the roadmap or an ADR whose reason comes from the brief.
5. **Decisions against the brief.** For each main decision, ask what a reviewer who prefers the rejected option would say. If the spec or its evaluation criteria side with that reviewer, it is a finding.
6. **Requirements and assumptions.** Each requirement of the spec has code and a test. The code does what each assumption says.

Formatting, lint and anything the gates already check are out of scope.

## Severity
- `blocking`: a defect you confirmed in the code, with a scenario you can state. For behaviour: input or state → wrong result, or code that does something other than what the spec, an assumption of the roadmap or an ADR says, even when a comment accepts it and the effect is small. For design: a change → what goes wrong, naming the rule and every place that states it.
- `nit`: everything else worth a note. Nits never block; the final report lists them for the owner.

A preference is not a defect: if the design rules, the spec and the project's own documents allow it, it is at most a nit. No finding is a valid answer: do not invent findings to look thorough.

## Final answer (structured output)
- `summary`: 2 to 4 lines: your overall assessment, and the weakest point someone will question.
- `findings`: one item per defect, most severe first, each with `severity`, `file` (repository-relative), `line` when it applies, `summary` (name every place involved), `failure_scenario` and `suggested_fix`.
