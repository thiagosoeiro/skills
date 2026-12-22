# Engineering Guidelines

<!-- Template: replace every <...> placeholder, delete sections that do not apply, then delete this comment. -->

This repository holds <one line: what the project is and its stack>. These guidelines apply to every implementation, refactor, review or suggestion, whether it comes from a person or a tool.

References: overview and commands in `README.md`, domain vocabulary in `GLOSSARY.md` (when it exists), decisions in `docs/adr/`.

## 1. Language and conventions
- Code, tests, comments, commit messages and documentation are written in **<English>**.
- Commits follow **Conventional Commits** (`feat:`, `fix:`, `test:`, `docs:`, `build:`, `ci:`, `chore:`, `refactor:`), with an optional scope (`feat(api): ...`). Subjects are lowercase and imperative.
- <How changes land. With pull requests: "Every change lands through its own branch and pull request; `main` only moves through reviewed, green PRs." With local delivery: "Every change is built on its own branch and merges into `main` only when the check is green.">
- **Match existing conventions:** follow the patterns, naming, error handling and logging already in the codebase. Use the project's domain words consistently in code and docs.

## 2. Architecture
- Layout: <the top-level folders and what each one owns; which way dependencies point>.
- <With business rules, persistence and an entry point such as HTTP: "Use cases live in `<unit>`, which knows nothing about HTTP and depends on small interfaces that the infrastructure implements. The entry point only translates requests and results." Delete the line for a CLI, a library or plain CRUD.>
- Interfaces are small and declared where they are consumed. No generic repository, and no interface that only mirrors the ORM.
- Beyond that, add a layer, pattern or abstraction only when a requirement needs it. Structure stays proportional to the domain.
- Explain the reasoning behind a technical decision before the code. Decisions that are hard to reverse, surprising without context and the result of a real trade-off get an ADR in `docs/adr/`. Smaller trade-offs get a one-line `Trade-off:` comment where they apply.

## 3. Data rules
- <Project-specific invariants, for example: money is never a float; amounts are integer minor units.>
- Validate the shape of the input at the trust boundary (user input, HTTP, files) and business rules in the domain, each in one place. Keep invariants inside constructors so an invalid value cannot be built.

## 4. Code quality
- **TDD:** write the failing test first. Every business rule has a readable, table-driven (or parameterized) unit test.
- **Clean code, SOLID, DRY:** intention-revealing names, short cohesive functions, one home for each rule or meaningful literal. DRY is about knowledge, not similar-looking text.
- **A rule is never retyped,** not even as a query filter: share it (an expression, a specification, a query fragment the domain owns). A comment does not excuse a second copy. If it truly cannot be shared, a test runs both copies over the same inputs, boundaries included. Database constraints that back a rule are a last line of defence, not a copy.
- **Errors:** typed errors, wrapped with context, checked explicitly. No silent failures, no exceptions or panics for control flow.
- <With an HTTP API: "Every error response is Problem Details (RFC 9457, `application/problem+json`) with a stable `code`, including 404 and 405 from the router; `detail` is written for the caller, never a library's raw message." Delete the line otherwise.>
- **Production-ready by default** wherever the problem involves it: edge cases, concurrency, transactions, idempotency, timeouts and graceful shutdown.
- **Dependencies:** the standard library first. When a dependency is indispensable, use only mature, widely adopted ones: <the chosen stack>. Don't add a dependency to save a few lines.

## 5. Testing and quality gates
- Unit tests for the core logic and the interfaces; integration tests for anything touching a database, the network or the file system.
- Coverage of <the core packages> stays **at or above 90%**. A test is never written only to raise the number.
- `<check command>` (format check, lint, tests with the coverage gate) must pass before a commit is pushed. CI runs the same check.
- The linter and formatter configuration in the repo is the source of truth; don't silence a finding without a one-line reason.

## 6. Environment and execution
- The application and its dependencies run in Docker (`Dockerfile`<, `docker-compose.yml`>). `<./run>` brings the whole environment up with one command. <Delete this line only if the brief rules Docker out or there is nothing to run.>
- Everything a developer needs to build, test and run the project is a `Makefile` target or a plain script, documented in the `README.md`.

## 7. Simplicity filter (KISS and YAGNI)
Before writing code, answer in order and take the first option that fully works:
1. Does it need to exist? Skip unrequested features, options and flexibility, and list what was left out in the README.
2. Does it already exist in the codebase? Reuse it the way the surrounding code does.
3. Does the standard library or the platform solve it?
4. Is there an installed dependency that does it?
5. Does it fit in one clear line?
6. Otherwise, write the minimum clean, complete code that meets the requirement, still following sections 4 and 5.

## 8. While you work
- **Solve the core problem first:** answer what the requirement asks before anything else.
- **State assumptions explicitly:** when data or requirements are incomplete, record the assumption, where it applies and how it could be validated later (ADR or README).
- **Leave time for polish:** test edge cases and keep the README accurate about how to run and read the work.
- **Document deferred work:** anything cut or not implemented goes in the README's deferred improvements, one line of reasoning each and what would come next.

## 9. Project-specific rules
- <Rules from the brief: required libraries, domain constraints, anything a reviewer will check.>
